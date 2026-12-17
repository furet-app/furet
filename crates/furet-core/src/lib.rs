//! Furet's UI-free core: directory listing, sorting, file operations, fuzzy search, Go to Folder,
//! folder sizes, Furet Pro's license rules and what is remembered between launches. Shared by every platform's UI.

pub mod batch_rename;
pub mod contents;
pub mod folder_sizes;
pub mod fuzzy;
pub mod jump;
pub mod license;
pub mod ops;
pub mod search;
pub mod size;
pub mod store;

use std::cmp::Ordering;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EntryKind {
  Dir,
  File,
  Symlink,
}

#[derive(Debug, Clone)]
pub struct Entry {
  pub name: String,
  pub path: PathBuf,
  pub kind: EntryKind,
  pub size: u64,
  pub modified: Option<SystemTime>,
  /// Lowercased, empty when there is none: computed once for sorting by kind.
  pub extension: String,
}

impl Entry {
  pub fn is_hidden(&self) -> bool {
    self.name.starts_with('.')
  }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SortKey {
  Name,
  Size,
  Modified,
  Kind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SortDirection {
  Ascending,
  Descending,
}

/// One sort for a folder, whatever the view mode shows it (unlike Finder).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Sort {
  pub key: SortKey,
  pub direction: SortDirection,
  pub dirs_first: bool,
}

impl Sort {
  /// Folders first, like Finder.
  pub fn by(key: SortKey, ascending: bool) -> Self {
    Self {
      key,
      direction: if ascending {
        SortDirection::Ascending
      } else {
        SortDirection::Descending
      },
      dirs_first: true,
    }
  }
}

impl Default for Sort {
  fn default() -> Self {
    Self {
      key: SortKey::Name,
      direction: SortDirection::Ascending,
      dirs_first: true,
    }
  }
}

#[derive(Debug, Clone, Copy, Default)]
pub struct ListOptions {
  pub show_hidden: bool,
}

/// Lists `path`'s direct children. Entries whose metadata can't be read are skipped.
pub fn read_dir(path: &Path, options: ListOptions) -> io::Result<Vec<Entry>> {
  let mut entries = Vec::new();
  for dirent in fs::read_dir(path)? {
    let Ok(dirent) = dirent else { continue };
    let name = dirent.file_name().to_string_lossy().into_owned();
    if !options.show_hidden && name.starts_with('.') {
      continue;
    }
    let Ok(file_type) = dirent.file_type() else { continue };
    // Symlink targets are followed for size and date, but the entry keeps its own kind.
    let metadata = fs::metadata(dirent.path()).or_else(|_| dirent.metadata());
    let Ok(metadata) = metadata else { continue };
    entries.push(entry(name, dirent.path(), file_type, &metadata));
  }
  Ok(entries)
}

/// One item by its path, read like `read_dir` reads a folder's children.
pub fn entry_at(path: &Path) -> io::Result<Entry> {
  let own = fs::symlink_metadata(path)?;
  let metadata = fs::metadata(path).unwrap_or_else(|_| own.clone());
  let name = path.file_name().map_or_else(
    || path.to_string_lossy().into_owned(),
    |n| n.to_string_lossy().into_owned(),
  );
  Ok(entry(name, path.to_path_buf(), own.file_type(), &metadata))
}

fn entry(name: String, path: PathBuf, file_type: fs::FileType, metadata: &fs::Metadata) -> Entry {
  let kind = if file_type.is_symlink() {
    EntryKind::Symlink
  } else if file_type.is_dir() {
    EntryKind::Dir
  } else {
    EntryKind::File
  };
  Entry {
    extension: extension(&name),
    name,
    path,
    kind,
    size: if metadata.is_dir() { 0 } else { metadata.len() },
    modified: metadata.modified().ok(),
  }
}

pub fn sort(entries: &mut [Entry], sort: Sort) {
  entries.sort_by(|a, b| compare(a, b, sort));
}

/// The order `sort` puts entries in: lets a caller sort indices instead of moving entries.
pub fn compare(a: &Entry, b: &Entry, sort: Sort) -> Ordering {
  compare_sized(a, b, sort, (a.size, b.size))
}

/// `compare` with the entries' sizes given: a folder's is what it holds, once measured.
pub fn compare_sized(a: &Entry, b: &Entry, sort: Sort, sizes: (u64, u64)) -> Ordering {
  if sort.dirs_first {
    let dirs = (b.kind == EntryKind::Dir).cmp(&(a.kind == EntryKind::Dir));
    if dirs != Ordering::Equal {
      return dirs;
    }
  }
  let ordering = match sort.key {
    SortKey::Name => Ordering::Equal,
    SortKey::Size => sizes.0.cmp(&sizes.1),
    SortKey::Modified => a.modified.cmp(&b.modified),
    SortKey::Kind => a.extension.cmp(&b.extension),
  }
  .then_with(|| natural_cmp(&a.name, &b.name));
  match sort.direction {
    SortDirection::Ascending => ordering,
    SortDirection::Descending => ordering.reverse(),
  }
}

fn extension(name: &str) -> String {
  Path::new(name)
    .extension()
    .map(|e| e.to_string_lossy().to_lowercase())
    .unwrap_or_default()
}

/// Case-insensitive comparison where digit runs compare by value ("file2" < "file10"), like Finder.
/// Allocation-free: it runs ~1.7 million times to sort 100k names.
pub fn natural_cmp(a: &str, b: &str) -> Ordering {
  let (mut a, mut b) = (a, b);
  loop {
    let (Some(x), Some(y)) = (a.chars().next(), b.chars().next()) else {
      return a.is_empty().cmp(&b.is_empty()).reverse();
    };
    if x.is_ascii_digit() && y.is_ascii_digit() {
      let (da, rest_a) = split_digits(a);
      let (db, rest_b) = split_digits(b);
      let (ta, tb) = (da.trim_start_matches('0'), db.trim_start_matches('0'));
      let ordering = ta
        .len()
        .cmp(&tb.len())
        .then_with(|| ta.cmp(tb))
        .then_with(|| da.len().cmp(&db.len()));
      if ordering != Ordering::Equal {
        return ordering;
      }
      (a, b) = (rest_a, rest_b);
      continue;
    }
    let ordering = if x.is_ascii() && y.is_ascii() {
      x.to_ascii_lowercase().cmp(&y.to_ascii_lowercase())
    } else {
      x.to_lowercase().cmp(y.to_lowercase())
    };
    if ordering != Ordering::Equal {
      return ordering;
    }
    (a, b) = (&a[x.len_utf8()..], &b[y.len_utf8()..]);
  }
}

fn split_digits(s: &str) -> (&str, &str) {
  s.split_at(s.bytes().position(|c| !c.is_ascii_digit()).unwrap_or(s.len()))
}

#[cfg(test)]
mod tests {
  use super::*;

  fn names(entries: &[Entry]) -> Vec<&str> {
    entries.iter().map(|e| e.name.as_str()).collect()
  }

  #[test]
  fn natural_order() {
    let mut list = vec![
      "file10",
      "File2",
      "file1",
      "file02",
      "file",
      "éa",
      "Eb",
      "file1a",
      "file1.txt",
    ];
    list.sort_by(|a, b| natural_cmp(a, b));
    assert_eq!(
      list,
      [
        "Eb",
        "file",
        "file1",
        "file1.txt",
        "file1a",
        "File2",
        "file02",
        "file10",
        "éa"
      ]
    );
    assert_eq!(natural_cmp("a", "A"), Ordering::Equal);
    assert_eq!(natural_cmp("", "a"), Ordering::Less);
  }

  #[test]
  fn reads_and_sorts_a_directory() {
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("b.txt"), "12345").unwrap();
    fs::write(dir.path().join("a10.md"), "1").unwrap();
    fs::write(dir.path().join("a9.md"), "123").unwrap();
    fs::write(dir.path().join(".hidden"), "").unwrap();
    fs::create_dir(dir.path().join("zdir")).unwrap();

    let mut entries = read_dir(dir.path(), ListOptions::default()).unwrap();
    sort(&mut entries, Sort::default());
    assert_eq!(names(&entries), ["zdir", "a9.md", "a10.md", "b.txt"]);

    sort(
      &mut entries,
      Sort {
        key: SortKey::Size,
        direction: SortDirection::Descending,
        dirs_first: false,
      },
    );
    assert_eq!(names(&entries), ["b.txt", "a9.md", "a10.md", "zdir"]);

    let all = read_dir(dir.path(), ListOptions { show_hidden: true }).unwrap();
    assert!(all.iter().any(Entry::is_hidden));
  }
}
