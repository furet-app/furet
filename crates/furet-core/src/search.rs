//! Fuzzy search under one folder. A parallel walk streams what it finds into the search while
//! queries are matched against everything found so far: matching 400k paths takes a few
//! milliseconds, so every keystroke matches them all again.
//!
//! Ranking is for a file manager, not a code editor: an atom found in the item's name beats one
//! found only in its folders, a name equal to the atom beats both, and whatever sits in build
//! output or dependency folders (`node_modules`, `target`...) comes after everything else.

use std::collections::VecDeque;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, RwLock};
use std::thread;

use crate::fuzzy::{self, Atom, Pattern};

/// Bonus for an atom found in the name rather than only in the folders above it.
const NAME_BONUS: i32 = 32;
/// Bonus for a name, extension aside, equal to an atom.
const EXACT_NAME_BONUS: i32 = 24;

/// Build output and dependencies: searched, but ranked after everything else.
const NOISE: &[&str] = &[
  "node_modules",
  "target",
  "build",
  "dist",
  "DerivedData",
  ".build",
  "Pods",
  "__pycache__",
  ".next",
  ".venv",
  "venv",
];

/// Folders that are documents (apps, bundles, Xcode projects...): found, but not searched into,
/// like Finder. Without UTType here, the common ones by extension.
#[cfg(target_os = "macos")]
const PACKAGES: &[&str] = &[
  "app",
  "appex",
  "bundle",
  "framework",
  "xcframework",
  "plugin",
  "kext",
  "xpc",
  "qlgenerator",
  "mdimporter",
  "prefpane",
  "saver",
  "dsym",
  "xcodeproj",
  "xcworkspace",
  "xcarchive",
  "xcresult",
  "playground",
  "docarchive",
  "mlmodelc",
  "photoslibrary",
  "musiclibrary",
  "tvlibrary",
  "imovielibrary",
  "fcpbundle",
  "logicx",
  "band",
  "rtfd",
  "pages",
  "numbers",
  "key",
  "scptd",
  "sparsebundle",
  "pkg",
];
#[cfg(not(target_os = "macos"))]
const PACKAGES: &[&str] = &[];

#[derive(Debug, Clone, Copy, Default)]
pub struct Options {
  pub show_hidden: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Progress {
  /// Items found so far.
  pub found: usize,
  /// The walk is over: finished or cancelled.
  pub done: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Matches {
  /// The best matches, best first.
  pub paths: Vec<PathBuf>,
  /// How many items matched in all.
  pub total: usize,
}

/// One item found, by its path relative to the search root.
pub(crate) struct Candidate {
  pub(crate) path: Box<str>,
  /// Where the name starts in `path`.
  name_at: u32,
  /// 1 inside build output or dependencies.
  pub(crate) tier: u8,
  /// A regular file: the only items whose contents are searched.
  pub(crate) is_file: bool,
}

struct Job {
  dir: PathBuf,
  relative: String,
  tier: u8,
}

#[derive(Default)]
struct Queue {
  /// Noise folders wait until everything else was read, so good matches come first.
  normal: Vec<Job>,
  noise: VecDeque<Job>,
  busy: usize,
  done: bool,
}

pub(crate) struct Shared {
  pub(crate) found: RwLock<Vec<Candidate>>,
  queue: Mutex<Queue>,
  pub(crate) changed: Condvar,
  cancelled: AtomicBool,
  options: Options,
  /// Folders on other volumes are found but not searched into, like `find -xdev`.
  device: Option<u64>,
}

/// A search under one folder. The walk stops when this is dropped.
pub struct Search {
  root: PathBuf,
  shared: Arc<Shared>,
  last: Mutex<Option<Narrowing>>,
}

/// The last query's matches. Typing more only removes matches, so the next query, when it
/// extends this one, only checks these and what the walk found since.
struct Narrowing {
  query: String,
  found: usize,
  hits: Vec<u32>,
}

impl Search {
  pub fn start(root: &Path, options: Options) -> io::Result<Self> {
    let metadata = fs::metadata(root)?;
    if !metadata.is_dir() {
      return Err(io::Error::new(io::ErrorKind::NotADirectory, "not a folder"));
    }
    let shared = Arc::new(Shared {
      found: RwLock::new(Vec::new()),
      queue: Mutex::new(Queue {
        normal: vec![Job {
          dir: root.to_path_buf(),
          relative: String::new(),
          tier: 0,
        }],
        ..Queue::default()
      }),
      changed: Condvar::new(),
      cancelled: AtomicBool::new(false),
      options,
      device: device(&metadata),
    });
    let workers = thread::available_parallelism().map_or(4, |n| n.get()).min(8);
    for _ in 0..workers {
      let shared = shared.clone();
      thread::Builder::new()
        .name("furet-search".into())
        .spawn(move || walk(&shared))?;
    }
    Ok(Self {
      root: root.to_path_buf(),
      shared,
      last: Mutex::new(None),
    })
  }

  pub fn root(&self) -> &Path {
    &self.root
  }

  pub(crate) fn shared(&self) -> &Arc<Shared> {
    &self.shared
  }

  pub fn progress(&self) -> Progress {
    let done = self.shared.lock_queue().done;
    Progress {
      found: read(&self.shared.found).len(),
      done,
    }
  }

  /// Blocks until the walk is over.
  pub fn wait(&self) {
    let mut queue = self.shared.lock_queue();
    while !queue.done {
      queue = self.shared.changed.wait(queue).unwrap_or_else(|e| e.into_inner());
    }
  }

  pub fn cancel(&self) {
    self.shared.cancelled.store(true, Ordering::Relaxed);
    // Under the lock, so a worker can't miss the wake-up between its check and its wait.
    self.shared.wake();
  }

  /// The `limit` best matches for `query` among what was found so far.
  pub fn matches(&self, query: &str, limit: usize) -> Matches {
    let pattern = Pattern::new(query);
    if pattern.is_empty() {
      return Matches {
        paths: Vec::new(),
        total: 0,
      };
    }
    let found = read(&self.shared.found);
    let mut last = self.last.lock().unwrap_or_else(|e| e.into_inner());
    let indices: Vec<u32> = match last.take() {
      Some(previous) if query.starts_with(&previous.query) => {
        let mut indices = previous.hits;
        indices.extend(previous.found as u32..found.len() as u32);
        indices
      }
      _ => (0..found.len() as u32).collect(),
    };
    let threads = thread::available_parallelism().map_or(4, |n| n.get());
    let chunk = indices.len().div_ceil(threads).max(4096);
    let mut hits: Vec<(u32, u8, i32)> = thread::scope(|scope| {
      let workers: Vec<_> = indices
        .chunks(chunk)
        .map(|indices| {
          let (pattern, found) = (&pattern, &found);
          scope.spawn(move || {
            indices
              .iter()
              .filter_map(|&i| {
                let candidate = &found[i as usize];
                rank(candidate, pattern).map(|score| (i, candidate.tier, score))
              })
              .collect::<Vec<_>>()
          })
        })
        .collect();
      workers.into_iter().flat_map(|w| w.join().unwrap_or_default()).collect()
    });
    let total = hits.len();
    *last = Some(Narrowing {
      query: query.to_owned(),
      found: found.len(),
      hits: hits.iter().map(|h| h.0).collect(),
    });
    drop(last);
    let order =
      |a: &(u32, u8, i32), b: &(u32, u8, i32)| compare((&found[a.0 as usize], a.2), (&found[b.0 as usize], b.2));
    if hits.len() > limit && limit > 0 {
      hits.select_nth_unstable_by(limit - 1, order);
      hits.truncate(limit);
    }
    hits.sort_unstable_by(order);
    let paths = hits
      .iter()
      .map(|h| self.root.join(&*found[h.0 as usize].path))
      .collect();
    Matches { paths, total }
  }
}

/// Best first: outside build output, higher score, shorter name, shorter path.
fn compare((a, score_a): (&Candidate, i32), (b, score_b): (&Candidate, i32)) -> std::cmp::Ordering {
  a.tier
    .cmp(&b.tier)
    .then(score_b.cmp(&score_a))
    .then((a.path.len() - a.name_at as usize).cmp(&(b.path.len() - b.name_at as usize)))
    .then(a.path.len().cmp(&b.path.len()))
    .then(a.path.cmp(&b.path))
}

/// The `limit` best of `paths` under `root` for `query`, ranked like a search's matches: for
/// items found another way (Spotlight). An empty query keeps them all, by name. Items outside
/// `root`, and hidden ones unless `show_hidden`, are left out.
pub fn rank_paths(root: &Path, paths: &[PathBuf], query: &str, limit: usize, show_hidden: bool) -> Matches {
  let pattern = Pattern::new(query);
  let mut hits: Vec<(Candidate, i32)> = paths
    .iter()
    .filter_map(|path| {
      let relative = path.strip_prefix(root).ok()?.to_str()?;
      let mut folders = relative.split('/').collect::<Vec<_>>();
      let name = folders.pop().filter(|name| !name.is_empty())?;
      if !show_hidden && (name.starts_with('.') || folders.iter().any(|f| f.starts_with('.'))) {
        return None;
      }
      let candidate = Candidate {
        name_at: (relative.len() - name.len()) as u32,
        path: relative.into(),
        tier: u8::from(folders.iter().any(|f| NOISE.contains(f))),
        is_file: false,
      };
      let score = if pattern.is_empty() {
        Some(0)
      } else {
        rank(&candidate, &pattern)
      };
      score.map(|score| (candidate, score))
    })
    .collect();
  let total = hits.len();
  let order = |(a, score_a): &(Candidate, i32), (b, score_b): &(Candidate, i32)| {
    if pattern.is_empty() {
      let (name_a, name_b) = (&a.path[a.name_at as usize..], &b.path[b.name_at as usize..]);
      a.tier
        .cmp(&b.tier)
        .then(name_a.to_lowercase().cmp(&name_b.to_lowercase()))
        .then(a.path.cmp(&b.path))
    } else {
      compare((a, *score_a), (b, *score_b))
    }
  };
  if hits.len() > limit && limit > 0 {
    hits.select_nth_unstable_by(limit - 1, order);
    hits.truncate(limit);
  }
  hits.sort_unstable_by(order);
  Matches {
    paths: hits.iter().map(|(candidate, _)| root.join(&*candidate.path)).collect(),
    total,
  }
}

impl Drop for Search {
  fn drop(&mut self) {
    self.cancel();
  }
}

impl Shared {
  fn lock_queue(&self) -> MutexGuard<'_, Queue> {
    self.queue.lock().unwrap_or_else(|e| e.into_inner())
  }

  /// The item at `index` once the walk found it; None when the walk ends before.
  pub(crate) fn wait_for<T>(&self, index: usize, cancelled: &AtomicBool, f: impl Fn(&Candidate) -> T) -> Option<T> {
    loop {
      if let Some(candidate) = read(&self.found).get(index) {
        return Some(f(candidate));
      }
      let queue = self.lock_queue();
      // Read again under the lock: the walk notifies under it after adding what it found.
      if read(&self.found).len() > index {
        continue;
      }
      if queue.done || cancelled.load(Ordering::Relaxed) {
        return None;
      }
      drop(self.changed.wait(queue).unwrap_or_else(|e| e.into_inner()));
    }
  }

  /// Wakes whoever waits for the walk.
  pub(crate) fn wake(&self) {
    let _queue = self.lock_queue();
    self.changed.notify_all();
  }
}

pub(crate) fn read(found: &RwLock<Vec<Candidate>>) -> std::sync::RwLockReadGuard<'_, Vec<Candidate>> {
  found.read().unwrap_or_else(|e| e.into_inner())
}

fn rank(candidate: &Candidate, pattern: &Pattern) -> Option<i32> {
  score(&candidate.path, candidate.name_at as usize, pattern)
}

/// How well `path`, whose name starts at `name_at`, matches every atom; None if one is missing.
pub(crate) fn score(path: &str, name_at: usize, pattern: &Pattern) -> Option<i32> {
  let several = pattern.atoms().len() > 1;
  let mut total = 0;
  for atom in pattern.atoms() {
    total += score_atom(path, name_at, atom, several)?.0;
  }
  Some(total)
}

/// The chars of `path` that `score` matched, as indices, in order.
pub(crate) fn positions(path: &str, name_at: usize, pattern: &Pattern) -> Vec<usize> {
  let several = pattern.atoms().len() > 1;
  let name_chars = path[..name_at].chars().count();
  let mut found: Vec<usize> = pattern
    .atoms()
    .iter()
    .filter_map(|atom| match score_atom(path, name_at, atom, several)? {
      (_, true) => Some(
        fuzzy::positions(&path[name_at..], atom)?
          .into_iter()
          .map(|i| i + name_chars)
          .collect(),
      ),
      (_, false) => fuzzy::positions(path, atom),
    })
    .flatten()
    .collect();
  found.sort_unstable();
  found.dedup();
  found
}

/// One atom's score, and whether it matched in the name rather than across the whole path.
fn score_atom(path: &str, name_at: usize, atom: &Atom, several: bool) -> Option<(i32, bool)> {
  let name = &path[name_at..];
  let stem = match name.rfind('.') {
    Some(dot) if dot > 0 => &name[..dot],
    _ => name,
  };
  let in_name =
    fuzzy::score(name, atom).map(|score| score + NAME_BONUS + if atom.equals(stem) { EXACT_NAME_BONUS } else { 0 });
  // With several words, a folder named like one ("furet store") counts like a name that
  // matches. Alone, the word finds the folder itself, not everything in it.
  let named_folder = several && path[..name_at].split('/').any(|folder| atom.equals(folder));
  let in_path = if in_name.is_none() || named_folder {
    fuzzy::score(path, atom).map(|score| score + if named_folder { NAME_BONUS } else { 0 })
  } else {
    None
  };
  match (in_name, in_path) {
    (Some(a), Some(b)) if a > b => Some((a, true)),
    (_, Some(b)) => Some((b, false)),
    (Some(a), None) => Some((a, true)),
    (None, None) => None,
  }
}

fn walk(shared: &Shared) {
  loop {
    let job = {
      let mut queue = shared.lock_queue();
      loop {
        if shared.cancelled.load(Ordering::Relaxed) {
          queue.done = true;
          shared.changed.notify_all();
          return;
        }
        if let Some(job) = queue.normal.pop().or_else(|| queue.noise.pop_front()) {
          queue.busy += 1;
          break job;
        }
        if queue.busy == 0 {
          queue.done = true;
          shared.changed.notify_all();
          return;
        }
        queue = shared.changed.wait(queue).unwrap_or_else(|e| e.into_inner());
      }
    };
    let (candidates, jobs) = list(&job, shared);
    if !candidates.is_empty() {
      shared
        .found
        .write()
        .unwrap_or_else(|e| e.into_inner())
        .extend(candidates);
    }
    let mut queue = shared.lock_queue();
    for job in jobs {
      if job.tier > 0 {
        queue.noise.push_back(job);
      } else {
        queue.normal.push(job);
      }
    }
    queue.busy -= 1;
    shared.changed.notify_all();
  }
}

fn list(job: &Job, shared: &Shared) -> (Vec<Candidate>, Vec<Job>) {
  let (mut candidates, mut jobs) = (Vec::new(), Vec::new());
  let Ok(entries) = fs::read_dir(&job.dir) else {
    return (candidates, jobs);
  };
  for entry in entries.flatten() {
    let name = entry.file_name().to_string_lossy().into_owned();
    if !shared.options.show_hidden && name.starts_with('.') {
      continue;
    }
    let relative = if job.relative.is_empty() {
      name.clone()
    } else {
      format!("{}/{name}", job.relative)
    };
    let file_type = entry.file_type().ok();
    let is_dir = file_type.is_some_and(|t| t.is_dir());
    if is_dir && !is_package(&name) && same_device(&entry, shared) {
      let tier = if NOISE.contains(&name.as_str()) { 1 } else { job.tier };
      jobs.push(Job {
        dir: entry.path(),
        relative: relative.clone(),
        tier,
      });
    }
    candidates.push(Candidate {
      name_at: (relative.len() - name.len()) as u32,
      path: relative.into_boxed_str(),
      tier: job.tier,
      is_file: file_type.is_some_and(|t| t.is_file()),
    });
  }
  (candidates, jobs)
}

/// A folder that opens like a file (.app, .bundle...), told by its name alone.
pub fn is_package(name: &str) -> bool {
  match name.rsplit_once('.') {
    Some((stem, ext)) if !stem.is_empty() => PACKAGES.iter().any(|p| p.eq_ignore_ascii_case(ext)),
    _ => false,
  }
}

#[cfg(unix)]
fn device(metadata: &fs::Metadata) -> Option<u64> {
  use std::os::unix::fs::MetadataExt;
  Some(metadata.dev())
}

#[cfg(not(unix))]
fn device(_: &fs::Metadata) -> Option<u64> {
  None
}

fn same_device(entry: &fs::DirEntry, shared: &Shared) -> bool {
  match shared.device {
    Some(root) => entry.metadata().is_ok_and(|m| device(&m) == Some(root)),
    None => true,
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  fn tree(paths: &[&str]) -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    for path in paths {
      let full = dir.path().join(path);
      if path.ends_with('/') {
        fs::create_dir_all(&full).unwrap();
      } else {
        fs::create_dir_all(full.parent().unwrap()).unwrap();
        fs::write(&full, "").unwrap();
      }
    }
    dir
  }

  fn search(dir: &tempfile::TempDir, query: &str) -> Vec<String> {
    let search = Search::start(dir.path(), Options::default()).unwrap();
    search.wait();
    search
      .matches(query, 100)
      .paths
      .iter()
      .map(|p| p.strip_prefix(dir.path()).unwrap().to_string_lossy().into_owned())
      .collect()
  }

  #[test]
  fn finds_everything_under_the_root() {
    let dir = tree(&["a/b/c/deep.txt", "a/other.txt", "top.txt", "empty/"]);
    let search = Search::start(dir.path(), Options::default()).unwrap();
    search.wait();
    assert_eq!(search.progress(), Progress { found: 7, done: true });
    assert_eq!(search.matches("deep", 10).paths, [dir.path().join("a/b/c/deep.txt")]);
    assert_eq!(search.matches("  ", 10).total, 0);
  }

  #[test]
  fn names_beat_folders() {
    let dir = tree(&["store/task.msgpack", "src/store.rs", "src/task-store.json"]);
    assert_eq!(
      search(&dir, "store"),
      ["store", "src/store.rs", "src/task-store.json", "store/task.msgpack"]
    );
  }

  #[test]
  fn every_word_must_match_and_folders_narrow_it() {
    let dir = tree(&["kinora/README.md", "other/README.md", "kinora/readme-hero.mjs"]);
    assert_eq!(
      search(&dir, "kinora readme"),
      ["kinora/README.md", "kinora/readme-hero.mjs"]
    );
  }

  #[test]
  fn a_folder_named_like_a_word_beats_scattered_letters() {
    let dir = tree(&["furet/src/store.rs", "demo/failure-stories.mjs"]);
    assert_eq!(search(&dir, "furet store")[0], "furet/src/store.rs");
  }

  #[test]
  fn build_output_comes_last() {
    let dir = tree(&[
      "node_modules/pkg/package.json",
      "web/package.json",
      "target/debug/package.json",
    ]);
    let found = search(&dir, "package.json");
    assert_eq!(found[0], "web/package.json");
    assert_eq!(found.len(), 3);
  }

  #[test]
  fn skips_hidden_items_and_package_contents() {
    let dir = tree(&[".git/config", "Furet.app/Contents/Info.plist", "config.yml"]);
    assert_eq!(search(&dir, "config"), ["config.yml"]);
    // Packages are a macOS notion: elsewhere, a .app is searched into like any folder.
    if cfg!(target_os = "macos") {
      assert_eq!(search(&dir, "furet"), ["Furet.app"]);
    } else {
      assert_eq!(search(&dir, "furet").len(), 3);
    }
    let hidden = Search::start(dir.path(), Options { show_hidden: true }).unwrap();
    hidden.wait();
    assert_eq!(hidden.matches("config", 10).total, 2);
  }

  #[test]
  fn limits_results_but_counts_them_all() {
    let names: Vec<String> = (0..50).map(|i| format!("file{i}.txt")).collect();
    let dir = tree(&names.iter().map(String::as_str).collect::<Vec<_>>());
    let search = Search::start(dir.path(), Options::default()).unwrap();
    search.wait();
    let matches = search.matches("file", 10);
    assert_eq!(matches.paths.len(), 10);
    assert_eq!(matches.total, 50);
  }

  #[test]
  fn narrowing_gives_the_same_results_as_a_fresh_query() {
    let dir = tree(&["src/browser.rs", "src/brew.rs", "docs/brownies.md", "bin/b.sh"]);
    let search = Search::start(dir.path(), Options::default()).unwrap();
    search.wait();
    for query in ["b", "br", "bro", "brow", "browser", "br"] {
      let narrowed = search.matches(query, 10);
      let fresh = Search::start(dir.path(), Options::default()).unwrap();
      fresh.wait();
      assert_eq!(narrowed, fresh.matches(query, 10), "{query}");
    }
  }

  #[test]
  fn cancel_ends_the_walk() {
    let dir = tree(&["a/b/c.txt"]);
    let search = Search::start(dir.path(), Options::default()).unwrap();
    search.cancel();
    search.wait();
    assert!(search.progress().done);
  }

  #[test]
  fn ranks_paths_found_elsewhere_like_the_walk() {
    let root = Path::new("/Users/me");
    let paths: Vec<PathBuf> = [
      "/Users/me/web/node_modules/pkg/notes.md",
      "/Users/me/Documents/Notes.txt",
      "/Users/me/Documents/archive.zip",
      "/Users/me/.secret/notes.md",
      "/Volumes/Disk/notes.md",
      "/Users/me",
    ]
    .iter()
    .map(PathBuf::from)
    .collect();
    let relative = |matches: Matches| -> Vec<String> {
      matches
        .paths
        .iter()
        .map(|p| p.strip_prefix(root).unwrap().to_string_lossy().into_owned())
        .collect()
    };
    assert_eq!(
      relative(rank_paths(root, &paths, "", 10, false)),
      [
        "Documents/archive.zip",
        "Documents/Notes.txt",
        "web/node_modules/pkg/notes.md"
      ]
    );
    assert_eq!(
      relative(rank_paths(root, &paths, "notes", 10, false)),
      ["Documents/Notes.txt", "web/node_modules/pkg/notes.md"]
    );
    assert_eq!(rank_paths(root, &paths, "notes", 10, true).total, 3);
    let first = rank_paths(root, &paths, "", 1, false);
    assert_eq!((first.paths.len(), first.total), (1, 3));
  }

  #[test]
  fn a_file_is_not_a_search_root() {
    let dir = tree(&["file.txt"]);
    assert!(Search::start(&dir.path().join("file.txt"), Options::default()).is_err());
  }
}
