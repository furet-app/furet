//! UniFFI surface of furet-core for the Swift UI. The listing stays in Rust:
//! Swift only pulls the rows the table shows.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};
use std::time::UNIX_EPOCH;

use furet_core::{Entry, EntryKind, ListOptions, Sort, SortDirection};

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum FuretError {
    #[error("{0}")]
    Io(#[from] std::io::Error),
}

#[derive(Debug, Clone, Copy, uniffi::Enum)]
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

#[derive(uniffi::Object)]
pub struct Listing {
    dir: PathBuf,
    entries: RwLock<Vec<Entry>>,
}

#[uniffi::export]
impl Listing {
    /// Reads `dir` and sorts it.
    #[uniffi::constructor]
    pub fn open(dir: String, key: SortKey, ascending: bool, show_hidden: bool) -> Result<Arc<Self>, FuretError> {
        let mut entries = furet_core::read_dir(Path::new(&dir), ListOptions { show_hidden })?;
        furet_core::sort(&mut entries, core_sort(key, ascending));
        Ok(Arc::new(Self {
            dir: dir.into(),
            entries: RwLock::new(entries),
        }))
    }

    pub fn dir(&self) -> String {
        self.dir.to_string_lossy().into_owned()
    }

    pub fn len(&self) -> u64 {
        self.entries.read().unwrap().len() as u64
    }

    pub fn is_empty(&self) -> bool {
        self.entries.read().unwrap().is_empty()
    }

    pub fn row(&self, index: u64) -> Option<Row> {
        self.entries.read().unwrap().get(index as usize).map(row)
    }

    pub fn sort(&self, key: SortKey, ascending: bool) {
        furet_core::sort(&mut self.entries.write().unwrap(), core_sort(key, ascending));
    }

    pub fn paths(&self, indices: Vec<u64>) -> Vec<String> {
        let entries = self.entries.read().unwrap();
        indices
            .into_iter()
            .filter_map(|i| entries.get(i as usize))
            .map(|e| e.path.to_string_lossy().into_owned())
            .collect()
    }

    /// Where `paths` sit now, in listing order: restores a selection after a sort.
    pub fn indices_of(&self, paths: Vec<String>) -> Vec<u64> {
        let wanted: HashSet<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
        self.entries
            .read()
            .unwrap()
            .iter()
            .enumerate()
            .filter(|(_, e)| wanted.contains(&e.path))
            .map(|(i, _)| i as u64)
            .collect()
    }

    /// First row whose name starts with `prefix`, case-insensitively: type-to-select.
    pub fn find_prefix(&self, prefix: String) -> Option<u64> {
        let prefix = prefix.to_lowercase();
        self.entries
            .read()
            .unwrap()
            .iter()
            .position(|e| e.name.to_lowercase().starts_with(&prefix))
            .map(|i| i as u64)
    }
}

fn core_sort(key: SortKey, ascending: bool) -> Sort {
    Sort {
        key: match key {
            SortKey::Name => furet_core::SortKey::Name,
            SortKey::Size => furet_core::SortKey::Size,
            SortKey::Modified => furet_core::SortKey::Modified,
            SortKey::Kind => furet_core::SortKey::Kind,
        },
        direction: if ascending {
            SortDirection::Ascending
        } else {
            SortDirection::Descending
        },
        dirs_first: true,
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
        listing.sort(SortKey::Size, false);
        assert_eq!(names(&listing), ["zdir", "b.txt", "A9.md", "a10.md"]);
        assert_eq!(listing.indices_of(selected), [1, 2]);
    }

    #[test]
    fn type_select_matches_prefix_case_insensitively() {
        let (_dir, listing) = listing();
        assert_eq!(listing.find_prefix("a1".into()), Some(2));
        assert_eq!(listing.find_prefix("B".into()), Some(3));
        assert_eq!(listing.find_prefix("q".into()), None);
    }

    #[test]
    fn missing_folder_is_an_error() {
        assert!(Listing::open("/nonexistent/furet".into(), SortKey::Name, true, false).is_err());
    }
}
