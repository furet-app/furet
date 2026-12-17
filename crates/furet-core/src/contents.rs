//! Search inside files (Furet Pro): the files a search's walk finds are read in parallel, as it
//! finds them, for a text, ignoring case. Files with a NUL byte near their start are binary and
//! skipped; any other file is read whole, in chunks.

use std::fs::File;
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;

use crate::search::{self, Matches, Search};

const CHUNK: usize = 256 * 1024;
/// Where a NUL byte makes a file binary, like grep.
const BINARY_PROBE: usize = 8 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Progress {
  /// Files read so far.
  pub read: usize,
  /// Files that contain the text so far.
  pub matched: usize,
  /// Every file was read, or the search was cancelled.
  pub done: bool,
}

/// A search for one text in the files under a search's root. It stops when dropped.
pub struct Contents {
  scan: Arc<Scan>,
}

struct Scan {
  walk: Arc<search::Shared>,
  root: PathBuf,
  needle: Needle,
  /// Indices in the walk's items to read; None reads all of them as the walk finds them.
  candidates: Option<Vec<u32>>,
  next: AtomicUsize,
  read: AtomicUsize,
  hits: Mutex<Vec<u32>>,
  running: Mutex<usize>,
  finished: Condvar,
  cancelled: AtomicBool,
}

impl Contents {
  /// Starts reading for `text`. When `previous` read every file for a text that `text`
  /// contains, only the files it matched are read again.
  pub fn start(search: &Search, text: &str, previous: Option<&Contents>) -> io::Result<Self> {
    let needle = Needle::new(text);
    let walk = search.shared().clone();
    let candidates = previous
      .filter(|p| Arc::ptr_eq(&p.scan.walk, &walk) && p.is_complete() && needle.contains(&p.scan.needle))
      .map(|p| {
        let mut hits = p.scan.lock_hits().clone();
        hits.sort_unstable();
        hits
      });
    let workers = thread::available_parallelism().map_or(4, |n| n.get()).min(8);
    let scan = Arc::new(Scan {
      walk,
      root: search.root().to_path_buf(),
      needle,
      candidates,
      next: AtomicUsize::new(0),
      read: AtomicUsize::new(0),
      hits: Mutex::new(Vec::new()),
      running: Mutex::new(workers),
      finished: Condvar::new(),
      cancelled: AtomicBool::new(false),
    });
    for started in 0..workers {
      let worker = scan.clone();
      let spawned = thread::Builder::new()
        .name("furet-contents".into())
        .spawn(move || worker.work());
      if let Err(error) = spawned {
        scan.cancel();
        scan.finish(workers - started);
        return Err(error);
      }
    }
    Ok(Self { scan })
  }

  pub fn progress(&self) -> Progress {
    let scan = &self.scan;
    Progress {
      read: scan.read.load(Ordering::Relaxed),
      matched: scan.lock_hits().len(),
      done: *scan.running.lock().unwrap_or_else(|e| e.into_inner()) == 0,
    }
  }

  /// Blocks until every file was read or the search was cancelled.
  pub fn wait(&self) {
    let mut running = self.scan.running.lock().unwrap_or_else(|e| e.into_inner());
    while *running > 0 {
      running = self.scan.finished.wait(running).unwrap_or_else(|e| e.into_inner());
    }
  }

  pub fn cancel(&self) {
    self.scan.cancel();
  }

  /// The first `limit` files that contain the text, by path ignoring case, build output and
  /// dependencies last.
  pub fn matches(&self, limit: usize) -> Matches {
    let found = search::read(&self.scan.walk.found);
    let mut hits = self.scan.lock_hits().clone();
    let total = hits.len();
    let order = |a: &u32, b: &u32| {
      let (a, b) = (&found[*a as usize], &found[*b as usize]);
      a.tier
        .cmp(&b.tier)
        .then_with(|| lowercase(&a.path).cmp(lowercase(&b.path)))
        .then_with(|| a.path.cmp(&b.path))
    };
    if hits.len() > limit && limit > 0 {
      hits.select_nth_unstable_by(limit - 1, order);
      hits.truncate(limit);
    }
    hits.sort_unstable_by(order);
    let paths = hits
      .iter()
      .map(|&i| self.scan.root.join(&*found[i as usize].path))
      .collect();
    Matches { paths, total }
  }

  fn is_complete(&self) -> bool {
    self.progress().done && !self.scan.cancelled.load(Ordering::Relaxed)
  }
}

impl Drop for Contents {
  fn drop(&mut self) {
    self.cancel();
  }
}

impl Scan {
  fn lock_hits(&self) -> std::sync::MutexGuard<'_, Vec<u32>> {
    self.hits.lock().unwrap_or_else(|e| e.into_inner())
  }

  fn cancel(&self) {
    self.cancelled.store(true, Ordering::Relaxed);
    self.walk.wake();
  }

  fn work(&self) {
    let mut buffer = Vec::new();
    while !self.cancelled.load(Ordering::Relaxed) {
      let i = self.next.fetch_add(1, Ordering::Relaxed);
      let index = match &self.candidates {
        Some(candidates) => match candidates.get(i) {
          Some(&index) => index as usize,
          None => break,
        },
        None => i,
      };
      let path = self
        .walk
        .wait_for(index, &self.cancelled, |c| c.is_file.then(|| self.root.join(&*c.path)));
      let Some(path) = path else { break };
      let Some(path) = path else { continue };
      if contains(&path, &self.needle, &mut buffer, &self.cancelled) {
        self.lock_hits().push(index as u32);
      }
      self.read.fetch_add(1, Ordering::Relaxed);
    }
    self.finish(1);
  }

  fn finish(&self, workers: usize) {
    let mut running = self.running.lock().unwrap_or_else(|e| e.into_inner());
    *running -= workers;
    if *running == 0 {
      self.finished.notify_all();
    }
  }
}

/// The text searched for, lowercased.
enum Needle {
  /// Compared byte by byte, ignoring ASCII case: works on any encoding that keeps ASCII as is.
  Ascii(Vec<u8>),
  /// Compared with the file's text lowercased.
  Unicode(String),
}

impl Needle {
  fn new(text: &str) -> Self {
    if text.is_ascii() {
      Self::Ascii(text.to_ascii_lowercase().into_bytes())
    } else {
      Self::Unicode(text.to_lowercase())
    }
  }

  fn text(&self) -> &str {
    match self {
      Self::Ascii(bytes) => std::str::from_utf8(bytes).unwrap_or_default(),
      Self::Unicode(text) => text,
    }
  }

  /// Every file that contains this contains `other`.
  fn contains(&self, other: &Needle) -> bool {
    self.text().contains(other.text())
  }

  /// Bytes kept from one chunk to the next, so a match across them is found. Lowercasing can
  /// change the length in bytes, hence the margin.
  fn overlap(&self) -> usize {
    self.text().len() * 4
  }

  fn find(&self, haystack: &[u8]) -> bool {
    match self {
      Self::Ascii(needle) => find_ascii(haystack, needle),
      Self::Unicode(needle) => String::from_utf8_lossy(haystack)
        .to_lowercase()
        .contains(needle.as_str()),
    }
  }
}

fn lowercase(path: &str) -> impl Iterator<Item = u8> + '_ {
  path.bytes().map(|b| b.to_ascii_lowercase())
}

/// `needle`, lowercase ASCII, in `haystack` ignoring ASCII case.
fn find_ascii(haystack: &[u8], needle: &[u8]) -> bool {
  let Some((&first, rest)) = needle.split_first() else {
    return false;
  };
  if haystack.len() < needle.len() {
    return false;
  }
  let last = haystack.len() - needle.len();
  let mut at = 0;
  while at <= last {
    let skipped = if first.is_ascii_lowercase() {
      haystack[at..=last].iter().position(|&b| b | 0x20 == first)
    } else {
      haystack[at..=last].iter().position(|&b| b == first)
    };
    let Some(skipped) = skipped else { return false };
    at += skipped;
    if haystack[at + 1..at + needle.len()].eq_ignore_ascii_case(rest) {
      return true;
    }
    at += 1;
  }
  false
}

/// Reads `path` in chunks until `needle` shows up; false for binary files and unreadable ones.
fn contains(path: &Path, needle: &Needle, buffer: &mut Vec<u8>, cancelled: &AtomicBool) -> bool {
  if needle.text().is_empty() {
    return false;
  }
  let Ok(mut file) = File::open(path) else {
    return false;
  };
  let overlap = needle.overlap();
  buffer.resize(CHUNK.max(overlap * 2), 0);
  let mut kept = 0;
  let mut first = true;
  loop {
    let read = match file.read(&mut buffer[kept..]) {
      Ok(0) => return false,
      Ok(read) => read,
      Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
      Err(_) => return false,
    };
    let filled = kept + read;
    if first {
      first = false;
      if buffer[..filled.min(BINARY_PROBE)].contains(&0) {
        return false;
      }
    }
    if needle.find(&buffer[..filled]) {
      return true;
    }
    if cancelled.load(Ordering::Relaxed) {
      return false;
    }
    // Keep the tail, from the start of a UTF-8 character.
    let mut start = filled - overlap.min(filled);
    while start > 0 && buffer[start] & 0xC0 == 0x80 {
      start -= 1;
    }
    buffer.copy_within(start..filled, 0);
    kept = filled - start;
  }
}

#[cfg(test)]
mod tests {
  use super::*;
  use crate::search::Options;
  use std::fs;

  fn tree(files: &[(&str, &[u8])]) -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    for (path, contents) in files {
      let full = dir.path().join(path);
      fs::create_dir_all(full.parent().unwrap()).unwrap();
      fs::write(&full, contents).unwrap();
    }
    dir
  }

  fn find(search: &Search, text: &str, previous: Option<&Contents>) -> (Contents, Vec<String>) {
    let contents = Contents::start(search, text, previous).unwrap();
    contents.wait();
    let paths = contents
      .matches(100)
      .paths
      .iter()
      .map(|p| p.strip_prefix(search.root()).unwrap().to_string_lossy().into_owned())
      .collect();
    (contents, paths)
  }

  #[test]
  fn finds_files_containing_the_text_ignoring_case() {
    let dir = tree(&[
      ("notes/todo.md", b"Buy MILK and bread"),
      ("notes/done.md", b"nothing here"),
      ("node_modules/pkg/readme.md", b"milk"),
      ("Notes.txt", b"milk"),
      ("a.txt", "Crème brûlée".as_bytes()),
      ("image.png", b"\x89PNG\0\0milk"),
      ("milk/empty.txt", b""),
    ]);
    let search = Search::start(dir.path(), Options::default()).unwrap();
    assert_eq!(
      find(&search, "milk", None).1,
      ["Notes.txt", "notes/todo.md", "node_modules/pkg/readme.md"]
    );
    assert_eq!(find(&search, "BRÛLÉE", None).1, ["a.txt"]);
    assert_eq!(find(&search, "milk and", None).1, ["notes/todo.md"]);
    assert!(find(&search, "", None).1.is_empty());
  }

  #[test]
  fn finds_a_text_across_chunks() {
    let mut big = vec![b'x'; CHUNK - 3];
    big.extend_from_slice(b"needle");
    let mut accent = vec![b'x'; CHUNK - 1];
    accent.extend_from_slice("éé".as_bytes());
    let dir = tree(&[("big.log", &big), ("accent.txt", &accent)]);
    let search = Search::start(dir.path(), Options::default()).unwrap();
    assert_eq!(find(&search, "NEEDLE", None).1, ["big.log"]);
    assert_eq!(find(&search, "xÉé", None).1, ["accent.txt"]);
  }

  #[test]
  fn typing_more_reads_only_the_files_that_matched() {
    let dir = tree(&[("a.txt", b"furet store"), ("b.txt", b"furet"), ("c.txt", b"other")]);
    let search = Search::start(dir.path(), Options::default()).unwrap();
    let (previous, paths) = find(&search, "furet", None);
    assert_eq!(paths, ["a.txt", "b.txt"]);
    let (narrowed, paths) = find(&search, "furet st", Some(&previous));
    assert_eq!(paths, ["a.txt"]);
    assert_eq!(
      narrowed.progress(),
      Progress {
        read: 2,
        matched: 1,
        done: true
      }
    );
    let (fresh, _) = find(&search, "other", Some(&previous));
    assert_eq!(fresh.progress().read, 3);
  }

  #[test]
  fn cancel_ends_the_scan() {
    let dir = tree(&[("a.txt", b"text")]);
    let search = Search::start(dir.path(), Options::default()).unwrap();
    let contents = Contents::start(&search, "text", None).unwrap();
    contents.cancel();
    contents.wait();
    assert!(contents.progress().done);
  }

  #[test]
  fn ascii_search() {
    assert!(find_ascii(b"Hello World", b"world"));
    assert!(find_ascii(b"a@b", b"@b"));
    assert!(!find_ascii(b"a`b", b"@b"));
    assert!(!find_ascii(b"wor", b"world"));
    assert!(find_ascii(b"world", b"world"));
  }
}
