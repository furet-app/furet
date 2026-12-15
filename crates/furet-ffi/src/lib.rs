//! UniFFI surface of furet-core for the Swift UI. The listing stays in Rust:
//! Swift only pulls the rows the table shows.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use furet_core::{Entry, EntryKind, ListOptions, Sort, SortDirection, jump, ops, search, store};

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum FuretError {
  #[error("{0}")]
  Io(#[from] std::io::Error),
  #[error("{0}")]
  Store(#[from] store::Error),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SortKey {
  Name,
  Size,
  Modified,
  Kind,
}

#[derive(Debug, Clone, Copy, uniffi::Enum)]
pub enum Kind {
  Dir,
  File,
  Symlink,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct Row {
  pub name: String,
  pub path: String,
  pub kind: Kind,
  pub size: u64,
  /// Seconds since the Unix epoch.
  pub modified: Option<f64>,
}

/// One folder's entries, sorted. Immutable: a sort makes a new listing, so it can run
/// off the main thread while the table keeps reading the current one. Listings of one
/// folder share its entries and differ only in their order.
#[derive(uniffi::Object)]
pub struct Listing {
  dir: PathBuf,
  entries: Arc<Vec<Entry>>,
  order: Vec<u32>,
}

#[uniffi::export]
impl Listing {
  /// Reads `dir` and sorts it.
  #[uniffi::constructor]
  pub fn open(dir: String, key: SortKey, ascending: bool, show_hidden: bool) -> Result<Arc<Self>, FuretError> {
    let entries = furet_core::read_dir(Path::new(&dir), ListOptions { show_hidden })?;
    let order = (0..entries.len() as u32).collect();
    Ok(Arc::new(Self::with_order(
      dir.into(),
      Arc::new(entries),
      order,
      key,
      ascending,
    )))
  }

  pub fn sorted(&self, key: SortKey, ascending: bool) -> Arc<Listing> {
    Arc::new(Self::with_order(
      self.dir.clone(),
      self.entries.clone(),
      self.order.clone(),
      key,
      ascending,
    ))
  }

  pub fn dir(&self) -> String {
    self.dir.to_string_lossy().into_owned()
  }

  pub fn len(&self) -> u64 {
    self.order.len() as u64
  }

  pub fn is_empty(&self) -> bool {
    self.order.is_empty()
  }

  pub fn row(&self, index: u64) -> Option<Row> {
    self.entry(index as usize).map(row)
  }

  pub fn paths(&self, indices: Vec<u64>) -> Vec<String> {
    indices
      .into_iter()
      .filter_map(|i| self.entry(i as usize))
      .map(|e| e.path.to_string_lossy().into_owned())
      .collect()
  }

  /// Where `paths` sit now, in listing order: restores a selection after a sort or a reload.
  pub fn indices_of(&self, paths: Vec<String>) -> Vec<u64> {
    let wanted: HashSet<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
    self
      .iter()
      .enumerate()
      .filter(|(_, e)| wanted.contains(&e.path))
      .map(|(i, _)| i as u64)
      .collect()
  }

  /// First row whose name starts with `prefix`, case-insensitively: type-to-select.
  pub fn find_prefix(&self, prefix: String) -> Option<u64> {
    let prefix = prefix.to_lowercase();
    self
      .iter()
      .position(|e| e.name.to_lowercase().starts_with(&prefix))
      .map(|i| i as u64)
  }
}

impl Listing {
  /// Entries in the order given: search results, best first.
  fn ranked(dir: PathBuf, entries: Vec<Entry>) -> Self {
    let order = (0..entries.len() as u32).collect();
    Self {
      dir,
      entries: Arc::new(entries),
      order,
    }
  }

  /// Sorting from the previous order is stable, like Finder: ties keep their place.
  fn with_order(dir: PathBuf, entries: Arc<Vec<Entry>>, mut order: Vec<u32>, key: SortKey, ascending: bool) -> Self {
    let sort = core_sort(key, ascending);
    order.sort_by(|&a, &b| furet_core::compare(&entries[a as usize], &entries[b as usize], sort));
    Self { dir, entries, order }
  }

  fn entry(&self, index: usize) -> Option<&Entry> {
    self.order.get(index).map(|&i| &self.entries[i as usize])
  }

  fn iter(&self) -> impl Iterator<Item = &Entry> {
    self.order.iter().map(|&i| &self.entries[i as usize])
  }
}

/// How far a search's walk got.
#[derive(Debug, Clone, Copy, uniffi::Record)]
pub struct SearchProgress {
  pub found: u64,
  pub done: bool,
}

/// The best matches as a listing, best first, and how many items matched in all.
#[derive(uniffi::Record)]
pub struct SearchResults {
  pub listing: Arc<Listing>,
  pub total: u64,
}

/// A fuzzy search under one folder. Its walk runs in the background from `start` and stops
/// when the search is released or cancelled; queries match what it found so far.
#[derive(uniffi::Object)]
pub struct Search(search::Search);

#[uniffi::export]
impl Search {
  #[uniffi::constructor]
  pub fn start(root: String, show_hidden: bool) -> Result<Arc<Self>, FuretError> {
    Ok(Arc::new(Self(search::Search::start(
      Path::new(&root),
      search::Options { show_hidden },
    )?)))
  }

  pub fn progress(&self) -> SearchProgress {
    let progress = self.0.progress();
    SearchProgress {
      found: progress.found as u64,
      done: progress.done,
    }
  }

  /// Blocks until the walk is over: tests.
  pub fn wait(&self) {
    self.0.wait();
  }

  pub fn cancel(&self) {
    self.0.cancel();
  }

  /// The `limit` best matches for `query`, read from disk now: items gone since the walk saw
  /// them are left out.
  pub fn results(&self, query: String, limit: u32) -> SearchResults {
    let matches = self.0.matches(&query, limit as usize);
    let entries = matches
      .paths
      .iter()
      .filter_map(|path| furet_core::entry_at(path).ok())
      .collect();
    SearchResults {
      listing: Arc::new(Listing::ranked(self.0.root().to_path_buf(), entries)),
      total: matches.total as u64,
    }
  }
}

/// A folder's sort: a column and its direction.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FolderSort {
  pub key: SortKey,
  pub ascending: bool,
}

/// An open window: its frame as AppKit describes it, its tabs' folders and the selected tab.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SessionWindow {
  pub frame: String,
  pub tabs: Vec<String>,
  pub selected: u32,
}

/// What Furet remembers between launches: each folder's sort and the default one, the folders
/// visited and the open windows.
#[derive(uniffi::Object)]
pub struct Store(Mutex<store::Store>);

#[uniffi::export]
impl Store {
  /// Opens or creates the store file; its folder must exist.
  #[uniffi::constructor]
  pub fn open(path: String) -> Result<Arc<Self>, FuretError> {
    Ok(Arc::new(Self(Mutex::new(store::Store::open(Path::new(&path))?))))
  }

  /// Forgets everything on close: tests and benchmarks.
  #[uniffi::constructor]
  pub fn in_memory() -> Result<Arc<Self>, FuretError> {
    Ok(Arc::new(Self(Mutex::new(store::Store::in_memory()?))))
  }

  /// The folder's own sort, or the default.
  pub fn folder_sort(&self, dir: String) -> Result<FolderSort, FuretError> {
    Ok(folder_sort(self.lock().folder_sort(Path::new(&dir))?))
  }

  /// A sort equal to the default stores nothing: the folder then follows the default.
  pub fn set_folder_sort(&self, dir: String, sort: FolderSort) -> Result<(), FuretError> {
    Ok(
      self
        .lock()
        .set_folder_sort(Path::new(&dir), core_sort(sort.key, sort.ascending))?,
    )
  }

  pub fn default_sort(&self) -> Result<FolderSort, FuretError> {
    Ok(folder_sort(self.lock().default_sort()?))
  }

  pub fn set_default_sort(&self, sort: FolderSort) -> Result<(), FuretError> {
    Ok(self.lock().set_default_sort(core_sort(sort.key, sort.ascending))?)
  }

  /// A folder opened: Go to Folder ranks it by frecency.
  pub fn record_visit(&self, dir: String) -> Result<(), FuretError> {
    Ok(self.lock().record_visit(Path::new(&dir), now())?)
  }

  /// Folders for Go to Folder, best first. A query typed as a path ("/", "~") completes it;
  /// any other query ranks the folders visited, `places` and the folders in `here`.
  /// Visited folders that are gone are forgotten.
  pub fn jump(
    &self,
    query: String,
    here: Option<String>,
    places: Vec<String>,
    home: String,
    limit: u32,
  ) -> Vec<String> {
    let limit = limit as usize;
    if let Some(completions) = jump::complete(query.trim_start(), Path::new(&home)) {
      return completions.iter().take(limit).map(|path| string(path)).collect();
    }
    let visits = self.lock().visits().unwrap_or_default();
    let now = now();
    let mut candidates: Vec<jump::Candidate> = visits
      .into_iter()
      .map(|visit| jump::Candidate {
        frecency: jump::frecency(visit.count, visit.last, now),
        path: visit.path,
      })
      .collect();
    let others = places.into_iter().map(PathBuf::from).chain(
      here
        .iter()
        .flat_map(|dir| jump::subfolders(Path::new(dir), false))
        .map(|(_, path)| path),
    );
    candidates.extend(others.map(|path| jump::Candidate { path, frecency: 0.0 }));
    let mut found = Vec::with_capacity(limit);
    for path in jump::rank(&query, candidates) {
      if found.len() == limit {
        break;
      }
      if path.is_dir() {
        found.push(string(&path));
      } else {
        let _ = self.lock().forget_visit(&path);
      }
    }
    found
  }

  /// The windows saved last, frontmost first.
  pub fn session(&self) -> Result<Vec<SessionWindow>, FuretError> {
    Ok(
      self
        .lock()
        .session()?
        .into_iter()
        .map(|window| SessionWindow {
          frame: window.frame,
          tabs: window.tabs.iter().map(|tab| string(tab)).collect(),
          selected: window.selected as u32,
        })
        .collect(),
    )
  }

  pub fn save_session(&self, windows: Vec<SessionWindow>) -> Result<(), FuretError> {
    let windows: Vec<store::SessionWindow> = windows
      .into_iter()
      .map(|window| store::SessionWindow {
        frame: window.frame,
        tabs: paths(window.tabs),
        selected: window.selected as usize,
      })
      .collect();
    Ok(self.lock().save_session(&windows)?)
  }
}

impl Store {
  fn lock(&self) -> std::sync::MutexGuard<'_, store::Store> {
    self.0.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
  }
}

/// One item a file operation handled: undo moves `destination` back, or trashes it for a copy.
#[derive(Debug, Clone, uniffi::Record)]
pub struct Transfer {
  pub source: String,
  pub destination: String,
}

/// What a batch did before it stopped, and why it stopped if it did.
#[derive(Debug, Clone, uniffi::Record)]
pub struct Outcome {
  pub done: Vec<Transfer>,
  pub error: Option<String>,
}

/// Copies into the folder `into`: "name copy" in its own folder, "name 2" on a clash elsewhere.
#[uniffi::export]
pub fn copy_items(sources: Vec<String>, into: String) -> Outcome {
  outcome(ops::copy(&paths(sources), Path::new(&into)))
}

/// Moves into the folder `into`, keeping both on a clash; items already there are skipped.
#[uniffi::export]
pub fn move_items(sources: Vec<String>, into: String) -> Outcome {
  outcome(ops::move_items(&paths(sources), Path::new(&into)))
}

/// Moves one item to an exact free path: undoes a move.
#[uniffi::export]
pub fn move_item_to(source: String, destination: String) -> Result<(), FuretError> {
  Ok(ops::move_to(Path::new(&source), Path::new(&destination))?)
}

/// Renames in place and returns the new path.
#[uniffi::export]
pub fn rename_item(path: String, new_name: String) -> Result<String, FuretError> {
  Ok(string(&ops::rename(Path::new(&path), &new_name)?))
}

/// Creates "untitled folder" (numbered if taken) in `dir` and returns its path.
#[uniffi::export]
pub fn create_folder(dir: String) -> Result<String, FuretError> {
  Ok(string(&ops::create_folder(Path::new(&dir))?))
}

fn outcome(outcome: ops::Outcome) -> Outcome {
  Outcome {
    done: outcome
      .done
      .iter()
      .map(|t| Transfer {
        source: string(&t.source),
        destination: string(&t.destination),
      })
      .collect(),
    error: outcome.error.map(|e| e.to_string()),
  }
}

fn paths(paths: Vec<String>) -> Vec<PathBuf> {
  paths.into_iter().map(PathBuf::from).collect()
}

fn string(path: &Path) -> String {
  path.to_string_lossy().into_owned()
}

fn now() -> i64 {
  SystemTime::now()
    .duration_since(UNIX_EPOCH)
    .map_or(0, |elapsed| elapsed.as_secs() as i64)
}

fn core_sort(key: SortKey, ascending: bool) -> Sort {
  Sort::by(
    match key {
      SortKey::Name => furet_core::SortKey::Name,
      SortKey::Size => furet_core::SortKey::Size,
      SortKey::Modified => furet_core::SortKey::Modified,
      SortKey::Kind => furet_core::SortKey::Kind,
    },
    ascending,
  )
}

fn folder_sort(sort: Sort) -> FolderSort {
  FolderSort {
    key: match sort.key {
      furet_core::SortKey::Name => SortKey::Name,
      furet_core::SortKey::Size => SortKey::Size,
      furet_core::SortKey::Modified => SortKey::Modified,
      furet_core::SortKey::Kind => SortKey::Kind,
    },
    ascending: sort.direction == SortDirection::Ascending,
  }
}

fn row(e: &Entry) -> Row {
  Row {
    name: e.name.clone(),
    path: e.path.to_string_lossy().into_owned(),
    kind: match e.kind {
      EntryKind::Dir => Kind::Dir,
      EntryKind::File => Kind::File,
      EntryKind::Symlink => Kind::Symlink,
    },
    size: e.size,
    modified: e
      .modified
      .and_then(|m| m.duration_since(UNIX_EPOCH).ok())
      .map(|d| d.as_secs_f64()),
  }
}

#[cfg(test)]
mod tests {
  use super::*;
  use std::fs;

  fn listing() -> (tempfile::TempDir, Arc<Listing>) {
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("b.txt"), "12345").unwrap();
    fs::write(dir.path().join("a10.md"), "1").unwrap();
    fs::write(dir.path().join("A9.md"), "123").unwrap();
    fs::create_dir(dir.path().join("zdir")).unwrap();
    let listing = Listing::open(dir.path().to_string_lossy().into_owned(), SortKey::Name, true, false).unwrap();
    (dir, listing)
  }

  fn names(listing: &Listing) -> Vec<String> {
    (0..listing.len()).map(|i| listing.row(i).unwrap().name).collect()
  }

  #[test]
  fn opens_sorted_with_folders_first() {
    let (_dir, listing) = listing();
    assert_eq!(names(&listing), ["zdir", "A9.md", "a10.md", "b.txt"]);
    assert!(matches!(listing.row(0).unwrap().kind, Kind::Dir));
    assert_eq!(listing.row(3).unwrap().size, 5);
    assert!(listing.row(4).is_none());
  }

  #[test]
  fn finds_rows_again_after_a_sort() {
    let (_dir, listing) = listing();
    let selected = listing.paths(vec![1, 3]);
    let sorted = listing.sorted(SortKey::Size, false);
    assert_eq!(names(&sorted), ["zdir", "b.txt", "A9.md", "a10.md"]);
    assert_eq!(names(&listing), ["zdir", "A9.md", "a10.md", "b.txt"]);
    assert_eq!(sorted.indices_of(selected), [1, 2]);
  }

  #[test]
  fn file_operations_report_what_they_did() {
    let (dir, listing) = listing();
    let root = dir.path().to_string_lossy().into_owned();
    let b = listing.paths(vec![3]);
    let copied = copy_items(b.clone(), root.clone());
    assert!(copied.error.is_none());
    assert!(copied.done[0].destination.ends_with("b copy.txt"));
    let moved = move_items(b, format!("{root}/zdir"));
    let back = &moved.done[0];
    move_item_to(back.destination.clone(), back.source.clone()).unwrap();
    let folder = create_folder(root.clone()).unwrap();
    assert!(rename_item(folder, "b.txt".into()).is_err());
    assert_eq!(
      names(&Listing::open(root, SortKey::Name, true, false).unwrap()).len(),
      6
    );
  }

  #[test]
  fn type_select_matches_prefix_case_insensitively() {
    let (_dir, listing) = listing();
    assert_eq!(listing.find_prefix("a1".into()), Some(2));
    assert_eq!(listing.find_prefix("B".into()), Some(3));
    assert_eq!(listing.find_prefix("q".into()), None);
  }

  #[test]
  fn store_remembers_folder_sorts() {
    let store = Store::in_memory().unwrap();
    let size = FolderSort {
      key: SortKey::Size,
      ascending: false,
    };
    store.set_folder_sort("/a".into(), size).unwrap();
    assert_eq!(store.folder_sort("/a".into()).unwrap(), size);
    assert_eq!(
      store.folder_sort("/b".into()).unwrap(),
      FolderSort {
        key: SortKey::Name,
        ascending: true
      }
    );
  }

  #[test]
  fn search_results_are_a_ranked_listing() {
    let (dir, _) = listing();
    let search = Search::start(dir.path().to_string_lossy().into_owned(), false).unwrap();
    search.wait();
    assert!(search.progress().done);
    let results = search.results("a.md".into(), 10);
    assert_eq!(results.total, 2);
    assert_eq!(names(&results.listing), ["A9.md", "a10.md"]);
    assert_eq!(results.listing.dir(), dir.path().to_string_lossy());
    let by_size = results.listing.sorted(SortKey::Size, false);
    assert_eq!(names(&by_size), ["A9.md", "a10.md"]);
  }

  #[test]
  fn jump_ranks_visits_and_forgets_missing_folders() {
    let (dir, _) = listing();
    let root = dir.path().to_string_lossy().into_owned();
    let store = Store::in_memory().unwrap();
    store.record_visit(format!("{root}/zdir")).unwrap();
    store.record_visit("/nonexistent/furet-zdir".into()).unwrap();

    assert_eq!(
      store.jump("zdir".into(), None, vec![], "/".into(), 5),
      [format!("{root}/zdir")]
    );
    assert_eq!(store.lock().visits().unwrap().len(), 1);
    assert_eq!(
      store.jump("".into(), Some(root.clone()), vec![root.clone()], "/".into(), 5),
      [format!("{root}/zdir"), root.clone()]
    );
    assert_eq!(
      store.jump(format!("{root}/z"), None, vec![], "/".into(), 5),
      [format!("{root}/zdir")]
    );
  }

  #[test]
  fn session_round_trips() {
    let store = Store::in_memory().unwrap();
    let session = vec![SessionWindow {
      frame: "0 0 800 600".into(),
      tabs: vec!["/a".into(), "/b".into()],
      selected: 1,
    }];
    store.save_session(session.clone()).unwrap();
    assert_eq!(store.session().unwrap(), session);
  }

  #[test]
  fn missing_folder_is_an_error() {
    assert!(Listing::open("/nonexistent/furet".into(), SortKey::Name, true, false).is_err());
  }
}
