//! Furet's UI-free core: directory listing, sorting, and later the search
//! index and file operations. Shared by every platform's UI.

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
        let kind = if file_type.is_symlink() {
            EntryKind::Symlink
        } else if file_type.is_dir() {
            EntryKind::Dir
        } else {
            EntryKind::File
        };
        entries.push(Entry {
            name,
            path: dirent.path(),
            kind,
            size: if metadata.is_dir() { 0 } else { metadata.len() },
            modified: metadata.modified().ok(),
        });
    }
    Ok(entries)
}

pub fn sort(entries: &mut [Entry], sort: Sort) {
    entries.sort_by(|a, b| {
        if sort.dirs_first {
            let dirs = (b.kind == EntryKind::Dir).cmp(&(a.kind == EntryKind::Dir));
            if dirs != Ordering::Equal {
                return dirs;
            }
        }
        let ordering = match sort.key {
            SortKey::Name => Ordering::Equal,
            SortKey::Size => a.size.cmp(&b.size),
            SortKey::Modified => a.modified.cmp(&b.modified),
            SortKey::Kind => extension(&a.name).cmp(&extension(&b.name)),
        }
        .then_with(|| natural_cmp(&a.name, &b.name));
        match sort.direction {
            SortDirection::Ascending => ordering,
            SortDirection::Descending => ordering.reverse(),
        }
    });
}

fn extension(name: &str) -> String {
    Path::new(name)
        .extension()
        .map(|e| e.to_string_lossy().to_lowercase())
        .unwrap_or_default()
}

/// Case-insensitive comparison where digit runs compare by value ("file2" < "file10"), like Finder.
pub fn natural_cmp(a: &str, b: &str) -> Ordering {
    let (mut a, mut b) = (a.chars().peekable(), b.chars().peekable());
    loop {
        match (a.peek().copied(), b.peek().copied()) {
            (None, None) => return Ordering::Equal,
            (None, Some(_)) => return Ordering::Less,
            (Some(_), None) => return Ordering::Greater,
            (Some(x), Some(y)) if x.is_ascii_digit() && y.is_ascii_digit() => {
                let na = take_digits(&mut a);
                let nb = take_digits(&mut b);
                let na_trim = na.trim_start_matches('0');
                let nb_trim = nb.trim_start_matches('0');
                let ordering = na_trim
                    .len()
                    .cmp(&nb_trim.len())
                    .then_with(|| na_trim.cmp(nb_trim))
                    .then_with(|| na.len().cmp(&nb.len()));
                if ordering != Ordering::Equal {
                    return ordering;
                }
            }
            (Some(x), Some(y)) => {
                let ordering = x.to_lowercase().cmp(y.to_lowercase());
                if ordering != Ordering::Equal {
                    return ordering;
                }
                a.next();
                b.next();
            }
        }
    }
}

fn take_digits(chars: &mut std::iter::Peekable<std::str::Chars<'_>>) -> String {
    let mut digits = String::new();
    while let Some(c) = chars.peek().copied().filter(char::is_ascii_digit) {
        digits.push(c);
        chars.next();
    }
    digits
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(entries: &[Entry]) -> Vec<&str> {
        entries.iter().map(|e| e.name.as_str()).collect()
    }

    #[test]
    fn natural_order() {
        let mut list = vec!["file10", "File2", "file1", "file02"];
        list.sort_by(|a, b| natural_cmp(a, b));
        assert_eq!(list, ["file1", "File2", "file02", "file10"]);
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
