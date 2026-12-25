//! UniFFI surface of furet-core for the Swift UI. The listing stays in Rust:
//! Swift only pulls the rows the table shows.

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use furet_core::{
  Entry, EntryKind, ListOptions, Sort, SortDirection, SortKey as CoreSortKey, batch_rename, contents, folder_sizes,
  jump, license, ops, search, size, store,
};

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
  Added,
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
  /// When it was put in its folder, in seconds since the Unix epoch: macOS only.
  pub added: Option<f64>,
  /// 0 in the listed folder, 1 in a folder expanded in it, and so on.
  pub depth: u32,
  pub expanded: bool,
  /// What a folder holds, once measured (Furet Pro).
  pub folder_size: Option<u64>,
  /// The colors of its Finder tags, as Finder label numbers: 1 gray to 7 orange.
  pub tag_colors: Vec<u8>,
}

/// A recursive expansion stops adding folders past this many new rows.
const EXPANSION_LIMIT: usize = 100_000;

/// A folder whose entries the listing shows: the listed one, or one expanded inline.
#[derive(Clone)]
struct Folder {
  path: PathBuf,
  entries: Arc<Vec<Entry>>,
  /// Its entries' indices, sorted.
  order: Arc<Vec<u32>>,
}

/// One row: an entry of a folder.
#[derive(Clone, Copy)]
struct Item {
  folder: u32,
  entry: u32,
  depth: u32,
  expanded: bool,
}

/// One folder's entries, sorted, with the folders expanded in it shown under their row.
/// Immutable: a sort or an expansion makes a new listing, so it can run off the main thread
/// while the table keeps reading the current one. Listings share the entries they read.
#[derive(uniffi::Object)]
pub struct Listing {
  dir: PathBuf,
  options: ListOptions,
  /// The listed folder first, then the expanded ones.
  folders: Vec<Folder>,
  rows: Vec<Item>,
  /// Folder sizes, which the size sort and the rows use.
  sizes: Option<Arc<FolderSizes>>,
}

#[uniffi::export]
impl Listing {
  /// Reads `dir` and sorts it.
  #[uniffi::constructor]
  pub fn open(dir: String, key: SortKey, ascending: bool, show_hidden: bool) -> Result<Arc<Self>, FuretError> {
    let options = ListOptions { show_hidden };
    let entries = furet_core::read_dir(Path::new(&dir), options)?;
    let root = Folder::sorted(dir.clone().into(), entries, core_sort(key, ascending), None);
    Ok(Arc::new(Self::new(dir.into(), options, vec![root], None)))
  }

  /// Every folder sorted again, from its current order: ties keep their place, like Finder.
  pub fn sorted(&self, key: SortKey, ascending: bool) -> Arc<Listing> {
    let sort = core_sort(key, ascending);
    let sizes = self.sizes.as_deref();
    let folders = self
      .folders
      .iter()
      .map(|folder| Folder {
        order: Arc::new(order(&folder.entries, folder.order.as_ref().clone(), sort, sizes)),
        ..folder.clone()
      })
      .collect();
    Arc::new(Self::new(self.dir.clone(), self.options, folders, self.sizes.clone()))
  }

  /// The same rows with folder sizes, or without; sorted again when the sort is by size.
  pub fn with_sizes(&self, sizes: Option<Arc<FolderSizes>>, key: SortKey, ascending: bool) -> Arc<Listing> {
    let listing = Self::new(self.dir.clone(), self.options, self.folders.clone(), sizes);
    if key == SortKey::Size {
      listing.sorted(key, ascending)
    } else {
      Arc::new(listing)
    }
  }

  /// Shows the content of the folders at `paths` under their rows, sorted by `key`; a
  /// `recursive` expansion also expands every folder inside, up to `EXPANSION_LIMIT` new rows.
  /// Paths that are not shown folders are ignored; a folder that can't be read shows empty.
  pub fn expanded(&self, paths: Vec<String>, recursive: bool, key: SortKey, ascending: bool) -> Arc<Listing> {
    let sort = core_sort(key, ascending);
    let mut folders = self.folders.clone();
    let mut known: HashMap<PathBuf, usize> = folders.iter().enumerate().map(|(i, f)| (f.path.clone(), i)).collect();
    let mut queue: VecDeque<(PathBuf, bool)> = {
      let mut paths: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
      // Parents before their children, so a reload can expand nested folders again.
      paths.sort_by_key(|path| path.components().count());
      paths.into_iter().map(|path| (path, false)).collect()
    };
    let mut budget = EXPANSION_LIMIT;
    while let Some((path, known_folder)) = queue.pop_front() {
      let index = match known.get(&path) {
        Some(&index) => index,
        None => {
          if !known_folder && !Self::shows_folder(&folders, &known, &path) {
            continue;
          }
          let entries = furet_core::read_dir(&path, self.options).unwrap_or_default();
          if recursive && entries.len() > budget {
            break;
          }
          budget = budget.saturating_sub(entries.len());
          folders.push(Folder::sorted(path.clone(), entries, sort, self.sizes.as_deref()));
          known.insert(path, folders.len() - 1);
          folders.len() - 1
        }
      };
      if recursive {
        let children = folders[index]
          .entries
          .iter()
          .filter(|e| e.kind == EntryKind::Dir && !search::is_package(&e.name))
          .map(|e| (e.path.clone(), true));
        queue.extend(children);
      }
    }
    Arc::new(Self::new(self.dir.clone(), self.options, folders, self.sizes.clone()))
  }

  /// Hides the content of the folders at `paths`, and of every folder expanded in them.
  pub fn collapsed(&self, paths: Vec<String>) -> Arc<Listing> {
    let paths: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
    let folders = self
      .folders
      .iter()
      .enumerate()
      .filter(|(i, folder)| *i == 0 || !paths.iter().any(|path| folder.path.starts_with(path)))
      .map(|(_, folder)| folder.clone())
      .collect();
    Arc::new(Self::new(self.dir.clone(), self.options, folders, self.sizes.clone()))
  }

  /// The folders expanded, to expand again after a reload.
  pub fn expanded_paths(&self) -> Vec<String> {
    self.folders[1..].iter().map(|folder| string(&folder.path)).collect()
  }

  pub fn dir(&self) -> String {
    string(&self.dir)
  }

  /// Rows shown, expanded folders' content included.
  pub fn len(&self) -> u64 {
    self.rows.len() as u64
  }

  pub fn is_empty(&self) -> bool {
    self.rows.is_empty()
  }

  /// Items in the listed folder itself.
  pub fn root_len(&self) -> u64 {
    self.folders[0].entries.len() as u64
  }

  pub fn row(&self, index: u64) -> Option<Row> {
    let item = *self.rows.get(index as usize)?;
    let entry = self.entry(item);
    let mut row = row(entry, item.depth, item.expanded);
    if entry.kind == EntryKind::Dir {
      row.folder_size = self.sizes.as_ref().and_then(|sizes| sizes.0.size(&entry.path));
    }
    Some(row)
  }

  pub fn paths(&self, indices: Vec<u64>) -> Vec<String> {
    indices
      .into_iter()
      .filter_map(|i| self.rows.get(i as usize))
      .map(|&item| string(&self.entry(item).path))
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

impl Folder {
  fn sorted(path: PathBuf, entries: Vec<Entry>, sort: Sort, sizes: Option<&FolderSizes>) -> Self {
    let order = order(&entries, (0..entries.len() as u32).collect(), sort, sizes);
    Self {
      path,
      entries: Arc::new(entries),
      order: Arc::new(order),
    }
  }
}

/// `order` sorted again by `sort`; by size, folders count what they hold when it is known.
fn order(entries: &[Entry], mut order: Vec<u32>, sort: Sort, sizes: Option<&FolderSizes>) -> Vec<u32> {
  match sizes {
    Some(sizes) if sort.key == CoreSortKey::Size => {
      let measured = sizes.0.sizes(entries.iter().map(|e| &e.path));
      let size = |i: u32| {
        let e = &entries[i as usize];
        if e.kind == EntryKind::Dir {
          measured[i as usize].unwrap_or(0)
        } else {
          e.size
        }
      };
      order.sort_by(|&a, &b| {
        furet_core::compare_sized(&entries[a as usize], &entries[b as usize], sort, (size(a), size(b)))
      });
    }
    _ => order.sort_by(|&a, &b| furet_core::compare(&entries[a as usize], &entries[b as usize], sort)),
  }
  order
}

impl Listing {
  fn new(dir: PathBuf, options: ListOptions, folders: Vec<Folder>, sizes: Option<Arc<FolderSizes>>) -> Self {
    let index: HashMap<&Path, usize> = folders.iter().enumerate().map(|(i, f)| (f.path.as_path(), i)).collect();
    let mut rows = Vec::with_capacity(folders.iter().map(|f| f.entries.len()).sum());
    if index.len() > 1 {
      Self::flatten(&folders, &index, 0, 0, &mut rows);
    } else {
      // The usual case, kept as cheap as before expansion existed: no lookup per row.
      rows.extend(folders[0].order.iter().map(|&entry| Item {
        folder: 0,
        entry,
        depth: 0,
        expanded: false,
      }));
    }
    Self {
      dir,
      options,
      folders,
      rows,
      sizes,
    }
  }

  fn flatten(folders: &[Folder], index: &HashMap<&Path, usize>, folder: usize, depth: u32, rows: &mut Vec<Item>) {
    for &entry in folders[folder].order.iter() {
      let e = &folders[folder].entries[entry as usize];
      let child = (e.kind == EntryKind::Dir)
        .then(|| index.get(e.path.as_path()))
        .flatten();
      rows.push(Item {
        folder: folder as u32,
        entry,
        depth,
        expanded: child.is_some(),
      });
      if let Some(&child) = child {
        Self::flatten(folders, index, child, depth + 1, rows);
      }
    }
  }

  /// `path` is a folder in one of the folders shown.
  fn shows_folder(folders: &[Folder], known: &HashMap<PathBuf, usize>, path: &Path) -> bool {
    let Some(&parent) = path.parent().and_then(|parent| known.get(parent)) else {
      return false;
    };
    folders[parent]
      .entries
      .iter()
      .any(|e| e.path == path && e.kind == EntryKind::Dir)
  }

  /// Entries in the order given: search results, best first.
  fn ranked(dir: PathBuf, entries: Vec<Entry>) -> Self {
    let order = (0..entries.len() as u32).collect();
    let root = Folder {
      path: dir.clone(),
      entries: Arc::new(entries),
      order: Arc::new(order),
    };
    Self::new(dir, ListOptions::default(), vec![root], None)
  }

  fn entry(&self, item: Item) -> &Entry {
    &self.folders[item.folder as usize].entries[item.entry as usize]
  }

  fn iter(&self) -> impl Iterator<Item = &Entry> {
    self.rows.iter().map(|&item| self.entry(item))
  }
}

/// The sizes of the folders a listing shows, measured in the background (Furet Pro).
#[derive(uniffi::Object, Default)]
pub struct FolderSizes(folder_sizes::FolderSizes);

#[uniffi::export]
impl FolderSizes {
  #[uniffi::constructor]
  pub fn new() -> Arc<Self> {
    Arc::new(Self::default())
  }

  /// Measures the folders `listing` shows that are not known yet.
  pub fn show(&self, listing: Arc<Listing>) {
    let folders = listing
      .iter()
      .filter(|e| e.kind == EntryKind::Dir)
      .map(|e| e.path.clone())
      .collect();
    self.0.show(&listing.dir, folders);
  }

  /// Folders changed on disk, as FSEvents reports them.
  pub fn changed(&self, paths: Vec<String>) {
    self.0.changed(&self::paths(paths));
  }

  /// How many folders were measured since the last call.
  pub fn take_measured(&self) -> u64 {
    self.0.take_measured() as u64
  }

  pub fn is_busy(&self) -> bool {
    self.0.is_busy()
  }
}

/// How far a search's walk got.
/// A folder Go to Folder suggests.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FolderSuggestion {
  pub path: String,
  /// The chars (Unicode scalars) of `path` the query matched, as indices.
  pub matches: Vec<u32>,
  /// When it was last opened, in seconds since the Unix epoch.
  pub visited: Option<i64>,
}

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
    SearchResults::new(self.0.root(), self.0.matches(&query, limit as usize))
  }

  /// Starts reading the files the walk finds for `text` (Furet Pro). `previous`, a search of
  /// the same walk for part of `text`, spares reading files it did not match.
  pub fn search_contents(
    &self,
    text: String,
    previous: Option<Arc<ContentSearch>>,
  ) -> Result<Arc<ContentSearch>, FuretError> {
    let previous = previous.as_ref().map(|p| &p.contents);
    Ok(Arc::new(ContentSearch {
      contents: contents::Contents::start(&self.0, &text, previous)?,
      root: self.0.root().to_path_buf(),
    }))
  }
}

/// The `limit` best of `paths`, found by Spotlight, under `root` for `query`, ranked like a
/// search's matches; all of them by name when `query` is empty.
#[uniffi::export]
pub fn rank_paths(root: String, paths: Vec<String>, query: String, limit: u32, show_hidden: bool) -> SearchResults {
  let root = PathBuf::from(root);
  let paths: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
  SearchResults::new(
    &root,
    search::rank_paths(&root, &paths, &query, limit as usize, show_hidden),
  )
}

impl SearchResults {
  fn new(root: &Path, matches: search::Matches) -> Self {
    let entries = matches
      .paths
      .iter()
      .filter_map(|path| furet_core::entry_at(path).ok())
      .collect();
    Self {
      listing: Arc::new(Listing::ranked(root.to_path_buf(), entries)),
      total: matches.total as u64,
    }
  }
}

/// How far a search inside files got.
#[derive(Debug, Clone, Copy, uniffi::Record)]
pub struct ContentProgress {
  pub read: u64,
  pub matched: u64,
  pub done: bool,
}

/// A search for a text inside the files a search's walk finds, in the background until done,
/// cancelled or released.
#[derive(uniffi::Object)]
pub struct ContentSearch {
  contents: contents::Contents,
  root: PathBuf,
}

#[uniffi::export]
impl ContentSearch {
  pub fn progress(&self) -> ContentProgress {
    let progress = self.contents.progress();
    ContentProgress {
      read: progress.read as u64,
      matched: progress.matched as u64,
      done: progress.done,
    }
  }

  /// Blocks until done: tests.
  pub fn wait(&self) {
    self.contents.wait();
  }

  pub fn cancel(&self) {
    self.contents.cancel();
  }

  /// The first `limit` files that contain the text, read from disk now.
  pub fn results(&self, limit: u32) -> SearchResults {
    SearchResults::new(&self.root, self.contents.matches(limit as usize))
  }
}

/// What a measured item holds so far.
#[derive(Debug, Clone, Copy, uniffi::Record)]
pub struct SizeProgress {
  pub bytes: u64,
  pub on_disk: u64,
  /// Files and folders inside.
  pub items: u64,
  pub done: bool,
}

/// The size of an item and of everything inside, measured in the background from `start`
/// until done, cancelled or released.
#[derive(uniffi::Object)]
pub struct Measure(Mutex<size::Measure>);

#[uniffi::export]
impl Measure {
  #[uniffi::constructor]
  pub fn start(path: String) -> Arc<Self> {
    Arc::new(Self(Mutex::new(size::Measure::start(Path::new(&path)))))
  }

  pub fn progress(&self) -> SizeProgress {
    let progress = self.lock().progress();
    SizeProgress {
      bytes: progress.bytes,
      on_disk: progress.on_disk,
      items: progress.items,
      done: progress.done,
    }
  }

  pub fn cancel(&self) {
    self.lock().cancel();
  }

  /// Blocks until the measure is over: tests.
  pub fn wait(&self) {
    self.lock().wait();
  }
}

impl Measure {
  fn lock(&self) -> std::sync::MutexGuard<'_, size::Measure> {
    self.0.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
  }
}

/// A folder's sort: a column and its direction.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FolderSort {
  pub key: SortKey,
  pub ascending: bool,
}

/// An open window: its frame as AppKit describes it, its tabs and the selected tab.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SessionWindow {
  pub frame: String,
  pub tabs: Vec<SessionTab>,
  pub selected: u32,
}

/// A tab's folder, and its second pane's when it shows two (Furet Pro).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SessionTab {
  pub path: String,
  #[uniffi(default = None)]
  pub second: Option<String>,
}

/// Where Furet Pro stands on this computer. Times are seconds since the Unix epoch.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ProStatus {
  /// The trial never started.
  Free,
  /// `days_left` counts today.
  Trial {
    days_left: u32,
  },
  TrialOver,
  Licensed {
    updates_until: i64,
  },
  /// The license was bought more than a year before this version came out.
  UpdatesExpired {
    updates_until: i64,
  },
}

/// A license activated on this computer.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LicenseRecord {
  pub key: String,
  pub activation: String,
  pub purchased: i64,
  pub validated: i64,
}

/// Days of use the trial lasts.
#[uniffi::export]
pub fn trial_length() -> u32 {
  license::TRIAL_DAYS
}

/// What Furet remembers between launches: each folder's sort and the default one, the folders
/// visited, the open windows, and Furet Pro's trial and license.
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

  /// The sidebar's favorites, `None` until they are first changed.
  pub fn favorites(&self) -> Result<Option<Vec<String>>, FuretError> {
    Ok(
      self
        .lock()
        .favorites()?
        .map(|paths| paths.iter().map(|p| string(p)).collect()),
    )
  }

  pub fn set_favorites(&self, paths: Vec<String>) -> Result<(), FuretError> {
    let paths: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
    Ok(self.lock().set_favorites(&paths)?)
  }

  pub fn hidden_columns(&self) -> Result<Vec<String>, FuretError> {
    Ok(self.lock().hidden_columns()?)
  }

  pub fn set_hidden_columns(&self, columns: Vec<String>) -> Result<(), FuretError> {
    Ok(self.lock().set_hidden_columns(&columns)?)
  }

  pub fn default_sort(&self) -> Result<FolderSort, FuretError> {
    Ok(folder_sort(self.lock().default_sort()?))
  }

  pub fn set_default_sort(&self, sort: FolderSort) -> Result<(), FuretError> {
    Ok(self.lock().set_default_sort(core_sort(sort.key, sort.ascending))?)
  }

  pub fn shows_folder_sizes(&self) -> Result<bool, FuretError> {
    Ok(self.lock().shows_folder_sizes()?)
  }

  pub fn set_shows_folder_sizes(&self, shows: bool) -> Result<(), FuretError> {
    Ok(self.lock().set_shows_folder_sizes(shows)?)
  }

  pub fn shows_preview(&self) -> Result<bool, FuretError> {
    Ok(self.lock().shows_preview()?)
  }

  pub fn set_shows_preview(&self, shows: bool) -> Result<(), FuretError> {
    Ok(self.lock().set_shows_preview(shows)?)
  }

  /// A folder opened: Go to Folder ranks it by frecency.
  pub fn record_visit(&self, dir: String) -> Result<(), FuretError> {
    Ok(self.lock().record_visit(Path::new(&dir), now())?)
  }

  /// Folders for Go to Folder, best first. A query typed as a path ("/", "~") completes it;
  /// any other query ranks the folders visited, `places` and the folders in `here`, but not
  /// `here` itself. Visited folders that are gone are forgotten.
  pub fn jump(
    &self,
    query: String,
    here: Option<String>,
    places: Vec<String>,
    home: String,
    limit: u32,
  ) -> Vec<FolderSuggestion> {
    let limit = limit as usize;
    let home = Path::new(&home);
    let visits = self.lock().visits().unwrap_or_default();
    let visited: HashMap<PathBuf, i64> = visits.iter().map(|visit| (visit.path.clone(), visit.last)).collect();
    let suggestion = |path: &Path| FolderSuggestion {
      path: string(path),
      matches: jump::positions(&query, path, home)
        .into_iter()
        .map(|i| i as u32)
        .collect(),
      visited: visited.get(path).copied(),
    };
    if let Some(completions) = jump::complete(query.trim_start(), home) {
      return completions.iter().take(limit).map(|path| suggestion(path)).collect();
    }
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
    let here = here.map(PathBuf::from);
    for path in jump::rank(&query, candidates) {
      if found.len() == limit {
        break;
      }
      if Some(&path) == here.as_ref() {
        continue;
      }
      if path.is_dir() {
        found.push(suggestion(&path));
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
          tabs: window
            .tabs
            .iter()
            .map(|tab| SessionTab {
              path: string(&tab.path),
              second: tab.second.as_deref().map(string),
            })
            .collect(),
          selected: window.selected as u32,
        })
        .collect(),
    )
  }

  /// `released` is this version's release date, unknown in development builds.
  pub fn pro_status(&self, released: Option<i64>) -> Result<ProStatus, FuretError> {
    let store = self.lock();
    let license = store.license()?;
    Ok(match license::status(license.as_ref(), store.trial_days()?, released) {
      license::Status::Free => ProStatus::Free,
      license::Status::Trial { days_left } => ProStatus::Trial { days_left },
      license::Status::TrialOver => ProStatus::TrialOver,
      license::Status::Licensed { updates_until } => ProStatus::Licensed { updates_until },
      license::Status::UpdatesExpired { updates_until } => ProStatus::UpdatesExpired { updates_until },
    })
  }

  /// Starts the trial on `today`, a local date such as "2026-12-17".
  pub fn start_trial(&self, today: String) -> Result<(), FuretError> {
    Ok(self.lock().start_trial(&today)?)
  }

  /// Furet was used on `today`: one more day of the trial, if it runs.
  pub fn record_use(&self, today: String) -> Result<(), FuretError> {
    Ok(self.lock().record_use(&today)?)
  }

  pub fn license(&self) -> Result<Option<LicenseRecord>, FuretError> {
    Ok(self.lock().license()?.map(|l| LicenseRecord {
      key: l.key,
      activation: l.activation,
      purchased: l.purchased,
      validated: l.validated,
    }))
  }

  /// Replaces the license, or forgets it.
  pub fn set_license(&self, license: Option<LicenseRecord>) -> Result<(), FuretError> {
    let license = license.map(|l| license::License {
      key: l.key,
      activation: l.activation,
      purchased: l.purchased,
      validated: l.validated,
    });
    Ok(self.lock().set_license(license.as_ref())?)
  }

  /// The license was last confirmed by the seller long enough ago to check it again.
  pub fn license_needs_validation(&self, now: i64) -> bool {
    matches!(self.lock().license(), Ok(Some(license)) if license.needs_validation(now))
  }

  pub fn save_session(&self, windows: Vec<SessionWindow>) -> Result<(), FuretError> {
    let windows: Vec<store::SessionWindow> = windows
      .into_iter()
      .map(|window| store::SessionWindow {
        frame: window.frame,
        tabs: window
          .tabs
          .into_iter()
          .map(|tab| store::SessionTab {
            path: tab.path.into(),
            second: tab.second.map(PathBuf::from),
          })
          .collect(),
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

/// What a batch did before it stopped, and why it stopped if it did: an error, or a cancel.
#[derive(Debug, Clone, uniffi::Record)]
pub struct Outcome {
  pub done: Vec<Transfer>,
  pub error: Option<String>,
  pub cancelled: bool,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct JobProgress {
  /// Bytes to copy, once `counted`.
  pub total: u64,
  pub copied: u64,
  pub counted: bool,
  /// The item being copied or moved.
  pub current: Option<String>,
  pub cancelled: bool,
}

/// Copies and moves that run on a background thread while another reads their progress and
/// can cancel them.
#[derive(uniffi::Object, Default)]
pub struct FileJob(ops::Progress);

#[uniffi::export]
impl FileJob {
  #[uniffi::constructor]
  pub fn new() -> Arc<Self> {
    Arc::default()
  }

  /// Counts what copying or moving `sources` into `into` will copy, for the progress.
  pub fn count(&self, sources: Vec<String>, into: String, moving: bool) {
    self.0.count(&paths(sources), Path::new(&into), moving);
  }

  /// Copies into the folder `into`: "name copy" in its own folder, "name 2" on a clash elsewhere.
  pub fn copy_items(&self, sources: Vec<String>, into: String) -> Outcome {
    outcome(ops::copy(&paths(sources), Path::new(&into), &self.0))
  }

  /// Moves into the folder `into`, keeping both on a clash; items already there are skipped.
  pub fn move_items(&self, sources: Vec<String>, into: String) -> Outcome {
    outcome(ops::move_items(&paths(sources), Path::new(&into), &self.0))
  }

  pub fn progress(&self) -> JobProgress {
    use std::sync::atomic::Ordering::Relaxed;
    JobProgress {
      total: self.0.total.load(Relaxed),
      copied: self.0.copied.load(Relaxed),
      counted: self.0.counted.load(Relaxed),
      current: self.0.current().map(|path| string(&path)),
      cancelled: self.0.is_cancelled(),
    }
  }

  pub fn cancel(&self) {
    self.0.cancel();
  }
}

/// A source whose name is taken in the destination: the UI asks whether to replace `existing`.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Clash {
  pub source: String,
  pub existing: String,
}

/// The sources of a copy or move into `into` that would land on an item already there.
#[uniffi::export]
pub fn clashes(sources: Vec<String>, into: String) -> Vec<Clash> {
  ops::clashes(&paths(sources), Path::new(&into))
    .iter()
    .map(|clash| Clash {
      source: string(&clash.source),
      existing: string(&clash.existing),
    })
    .collect()
}

/// A Finder tag: its name, and its color as a Finder label number, 0 for none.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Tag {
  pub name: String,
  pub color: u8,
}

/// The item's Finder tags, in their order (macOS only).
#[uniffi::export]
pub fn item_tags(path: String) -> Vec<Tag> {
  #[cfg(target_os = "macos")]
  return furet_core::tags::read(Path::new(&path))
    .into_iter()
    .map(|tag| Tag {
      name: tag.name,
      color: tag.color,
    })
    .collect();
  #[cfg(not(target_os = "macos"))]
  {
    let _ = path;
    Vec::new()
  }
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

/// A free path for `name` in `dir`: "name 2", "name 3"... when it is taken.
#[uniffi::export]
pub fn available_path(dir: String, name: String) -> String {
  string(&ops::available_path(Path::new(&dir), &name, false))
}

/// Creates "untitled folder" (numbered if taken) in `dir` and returns its path.
/// How Rename names several items (Furet Pro).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum RenameRule {
  Replace {
    find: String,
    with: String,
  },
  Add {
    text: String,
    before: bool,
  },
  Format {
    name: String,
    start: u32,
    pad: bool,
    before: bool,
  },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RenameProblem {
  Invalid,
  Duplicate,
  Taken,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RenamePreview {
  pub names: Vec<String>,
  /// One per item: why its new name can't be used, if it can't.
  pub problems: Vec<Option<RenameProblem>>,
}

#[uniffi::export]
pub fn preview_renames(paths: Vec<String>, rule: RenameRule) -> RenamePreview {
  let paths = self::paths(paths);
  let rule = match rule {
    RenameRule::Replace { find, with } => batch_rename::Rule::Replace { find, with },
    RenameRule::Add { text, before } => batch_rename::Rule::Add { text, before },
    RenameRule::Format {
      name,
      start,
      pad,
      before,
    } => batch_rename::Rule::Format {
      name,
      start,
      pad,
      before,
    },
  };
  let names = batch_rename::new_names(&paths, &rule);
  let problems = batch_rename::problems(&paths, &names)
    .into_iter()
    .map(|problem| {
      problem.map(|problem| match problem {
        batch_rename::Problem::Invalid => RenameProblem::Invalid,
        batch_rename::Problem::Duplicate => RenameProblem::Duplicate,
        batch_rename::Problem::Taken => RenameProblem::Taken,
      })
    })
    .collect();
  RenamePreview { names, problems }
}

/// Renames all the items or none; returns their new paths.
#[uniffi::export]
pub fn rename_items(paths: Vec<String>, names: Vec<String>) -> Result<Vec<String>, FuretError> {
  let renamed = batch_rename::rename_all(&self::paths(paths), &names)?;
  Ok(renamed.iter().map(|path| string(path)).collect())
}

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
    cancelled: outcome.cancelled,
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
      SortKey::Added => furet_core::SortKey::Added,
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
      furet_core::SortKey::Added => SortKey::Added,
      furet_core::SortKey::Kind => SortKey::Kind,
    },
    ascending: sort.direction == SortDirection::Ascending,
  }
}

fn row(e: &Entry, depth: u32, expanded: bool) -> Row {
  Row {
    name: e.name.clone(),
    path: e.path.to_string_lossy().into_owned(),
    depth,
    expanded,
    kind: match e.kind {
      EntryKind::Dir => Kind::Dir,
      EntryKind::File => Kind::File,
      EntryKind::Symlink => Kind::Symlink,
    },
    size: e.size,
    folder_size: None,
    modified: seconds(e.modified),
    added: seconds(e.added),
    tag_colors: e.tag_colors.clone(),
  }
}

fn seconds(time: Option<SystemTime>) -> Option<f64> {
  Some(time?.duration_since(UNIX_EPOCH).ok()?.as_secs_f64())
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
    assert_eq!(names(&sorted), ["b.txt", "A9.md", "a10.md", "zdir"]);
    assert_eq!(names(&listing), ["zdir", "A9.md", "a10.md", "b.txt"]);
    assert_eq!(sorted.indices_of(selected), [0, 1]);
  }

  fn tree(listing: &Listing) -> Vec<String> {
    (0..listing.len())
      .map(|i| {
        let row = listing.row(i).unwrap();
        format!(
          "{}{}{}",
          "  ".repeat(row.depth as usize),
          row.name,
          if row.expanded { "/" } else { "" }
        )
      })
      .collect()
  }

  #[test]
  fn expands_folders_inline_and_collapses_them() {
    let (dir, listing) = listing();
    let root = dir.path().to_string_lossy().into_owned();
    fs::create_dir_all(dir.path().join("zdir/inner/deeper")).unwrap();
    fs::write(dir.path().join("zdir/a.txt"), "").unwrap();
    let zdir = format!("{root}/zdir");

    let expanded = listing.expanded(
      vec![zdir.clone(), format!("{root}/zdir/inner")],
      false,
      SortKey::Name,
      true,
    );
    assert_eq!(
      tree(&expanded),
      ["zdir/", "  inner/", "    deeper", "  a.txt", "A9.md", "a10.md", "b.txt"]
    );
    assert_eq!(expanded.root_len(), 4);
    assert_eq!(expanded.indices_of(vec![format!("{root}/zdir/a.txt")]), [3]);

    let by_size = expanded.sorted(SortKey::Size, false);
    assert_eq!(
      tree(&by_size),
      ["b.txt", "A9.md", "a10.md", "zdir/", "  inner/", "    deeper", "  a.txt"]
    );

    let collapsed = expanded.collapsed(vec![zdir.clone()]);
    assert_eq!(tree(&collapsed), tree(&listing));
    assert!(collapsed.expanded_paths().is_empty());

    let ignored = listing.expanded(
      vec![format!("{root}/b.txt"), format!("{root}/zdir/inner")],
      false,
      SortKey::Name,
      true,
    );
    assert_eq!(tree(&ignored), tree(&listing));
  }

  #[test]
  fn expands_recursively_and_again_after_a_reload() {
    let (dir, listing) = listing();
    let root = dir.path().to_string_lossy().into_owned();
    fs::create_dir_all(dir.path().join("zdir/inner/deeper")).unwrap();
    let mut expected = vec!["zdir/", "  inner/", "    deeper/"];
    // A package, which only macOS has, is not expanded.
    if cfg!(target_os = "macos") {
      fs::create_dir_all(dir.path().join("zdir/Tool.app/Contents")).unwrap();
      expected.push("  Tool.app");
    }
    expected.extend(["A9.md", "a10.md", "b.txt"]);

    let all = listing.expanded(vec![format!("{root}/zdir")], true, SortKey::Name, true);
    assert_eq!(tree(&all), expected);

    let reopened = Listing::open(root, SortKey::Name, true, false).unwrap();
    let again = reopened.expanded(all.expanded_paths(), false, SortKey::Name, true);
    assert_eq!(tree(&again), tree(&all));
  }

  #[test]
  fn sorts_folders_by_what_they_hold_once_measured() {
    let dir = tempfile::tempdir().unwrap();
    for (folder, bytes) in [("small", 1), ("big", 50), ("middle", 10)] {
      fs::create_dir(dir.path().join(folder)).unwrap();
      fs::write(dir.path().join(folder).join("file"), "x".repeat(bytes)).unwrap();
    }
    fs::write(dir.path().join("file.txt"), "x".repeat(20)).unwrap();
    let listing = Listing::open(string(dir.path()), SortKey::Name, true, false).unwrap();
    let sizes = FolderSizes::new();
    sizes.show(listing.clone());
    while sizes.is_busy() {
      std::thread::sleep(std::time::Duration::from_millis(5));
    }
    let sized = listing.with_sizes(Some(sizes), SortKey::Size, false);
    assert_eq!(names(&sized), ["big", "file.txt", "middle", "small"]);
    assert_eq!(sized.row(0).unwrap().folder_size, Some(50));
    assert_eq!(sized.row(1).unwrap().folder_size, None);
    let plain = sized.with_sizes(None, SortKey::Size, false);
    assert_eq!(plain.row(0).unwrap().folder_size, None);
  }

  #[test]
  fn file_operations_report_what_they_did() {
    let (dir, listing) = listing();
    let root = dir.path().to_string_lossy().into_owned();
    let b = listing.paths(vec![3]);
    let job = FileJob::new();
    job.count(b.clone(), root.clone(), false);
    let copied = job.copy_items(b.clone(), root.clone());
    assert!(copied.error.is_none());
    assert!(copied.done[0].destination.ends_with("b copy.txt"));
    let progress = job.progress();
    assert!(progress.counted && progress.total > 0 && progress.copied == progress.total);
    let moved = job.move_items(b, format!("{root}/zdir"));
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
  fn content_search_lists_the_files_containing_the_text() {
    let (dir, _) = listing();
    let search = Search::start(dir.path().to_string_lossy().into_owned(), false).unwrap();
    let contents = search.search_contents("23".into(), None).unwrap();
    contents.wait();
    let results = contents.results(10);
    assert_eq!(names(&results.listing), ["A9.md", "b.txt"]);
    let narrowed = search.search_contents("234".into(), Some(contents)).unwrap();
    narrowed.wait();
    assert_eq!(names(&narrowed.results(10).listing), ["b.txt"]);
    assert_eq!(narrowed.progress().read, 2);
  }

  #[test]
  fn jump_ranks_visits_and_forgets_missing_folders() {
    let (dir, _) = listing();
    let root = dir.path().to_string_lossy().into_owned();
    let store = Store::in_memory().unwrap();
    store.record_visit(format!("{root}/zdir")).unwrap();
    store.record_visit("/nonexistent/furet-zdir".into()).unwrap();

    let paths = |found: Vec<FolderSuggestion>| found.into_iter().map(|s| s.path).collect::<Vec<_>>();

    let found = store.jump("zdir".into(), None, vec![], "/".into(), 5);
    let name_at = root.chars().count() as u32 + 1;
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].path, format!("{root}/zdir"));
    assert_eq!(found[0].matches, (name_at..name_at + 4).collect::<Vec<_>>());
    assert!(found[0].visited.is_some_and(|last| last > 0));
    assert_eq!(store.lock().visits().unwrap().len(), 1);
    let found = store.jump("".into(), None, vec![root.clone()], "/".into(), 5);
    assert_eq!(found[1].visited, None);
    assert_eq!(paths(found), [format!("{root}/zdir"), root.clone()]);
    // The folder shown is where the panel is, not somewhere to go.
    let found = store.jump("".into(), Some(root.clone()), vec![root.clone()], "/".into(), 5);
    assert!(!paths(found).contains(&root));
    let found = store.jump(format!("{root}/z"), None, vec![], "/".into(), 5);
    assert_eq!(paths(found.clone()), [format!("{root}/zdir")]);
    assert_eq!(found[0].matches, [name_at]);
  }

  #[test]
  fn pro_status_follows_the_trial_and_the_license() {
    let store = Store::in_memory().unwrap();
    assert_eq!(store.pro_status(None).unwrap(), ProStatus::Free);
    store.start_trial("2026-12-17".into()).unwrap();
    assert_eq!(store.pro_status(None).unwrap(), ProStatus::Trial { days_left: 14 });
    let license = LicenseRecord {
      key: "FURET-1".into(),
      activation: "a".into(),
      purchased: 0,
      validated: 0,
    };
    store.set_license(Some(license.clone())).unwrap();
    assert_eq!(store.license().unwrap(), Some(license));
    assert!(matches!(store.pro_status(Some(1)).unwrap(), ProStatus::Licensed { .. }));
    assert!(store.license_needs_validation(7 * 24 * 3600));
  }

  #[test]
  fn session_round_trips() {
    let store = Store::in_memory().unwrap();
    let session = vec![SessionWindow {
      frame: "0 0 800 600".into(),
      tabs: vec![
        SessionTab {
          path: "/a".into(),
          second: Some("/c".into()),
        },
        SessionTab {
          path: "/b".into(),
          second: None,
        },
      ],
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
