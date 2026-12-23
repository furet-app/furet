//! File operations with Finder's naming: a copy into its own folder is "name copy",
//! a clash elsewhere keeps both as "name 2". Nothing is ever overwritten: to replace an
//! item, the UI moves it to the Trash first.
//!
//! Each operation reports what it did, item by item, so the UI can undo exactly that, and
//! its progress, which another thread reads and can cancel.

use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Transfer {
  pub source: PathBuf,
  pub destination: PathBuf,
}

/// What a batch did before it stopped: `error` is the failure that stopped it, if any.
/// A cancelled batch has no error.
#[derive(Debug, Default)]
pub struct Outcome {
  pub done: Vec<Transfer>,
  pub error: Option<io::Error>,
  pub cancelled: bool,
}

/// How far a copy or move has gone. Bytes count only what is copied: a move within a
/// volume copies nothing, a clone counts its whole size at once.
#[derive(Debug, Default)]
pub struct Progress {
  pub total: AtomicU64,
  pub copied: AtomicU64,
  pub counted: AtomicBool,
  cancelled: AtomicBool,
  current: Mutex<Option<PathBuf>>,
}

impl Progress {
  /// Stops the operation at its next file or block; what it left half done is removed.
  pub fn cancel(&self) {
    self.cancelled.store(true, Ordering::Relaxed);
  }

  pub fn is_cancelled(&self) -> bool {
    self.cancelled.load(Ordering::Relaxed)
  }

  /// The source being copied or moved.
  pub fn current(&self) -> Option<PathBuf> {
    self
      .current
      .lock()
      .unwrap_or_else(|poisoned| poisoned.into_inner())
      .clone()
  }

  /// Adds to `total` the bytes a copy or move of `sources` into `into` will copy.
  pub fn count(&self, sources: &[PathBuf], into: &Path, moving: bool) {
    for source in sources {
      if self.is_cancelled() {
        return;
      }
      if !moving || crosses_devices(source, into) {
        self.total.fetch_add(bytes(source, self), Ordering::Relaxed);
      }
    }
    self.counted.store(true, Ordering::Relaxed);
  }

  fn check(&self) -> io::Result<()> {
    if self.is_cancelled() {
      return Err(cancelled());
    }
    Ok(())
  }
}

fn cancelled() -> io::Error {
  io::Error::new(io::ErrorKind::Interrupted, "cancelled")
}

/// Copies `sources` into the folder `into`.
pub fn copy(sources: &[PathBuf], into: &Path, progress: &Progress) -> Outcome {
  batch(sources, into, progress, |source, into| {
    check_not_inside(source, into)?;
    let duplicate = source.parent() == Some(into);
    let destination = available_path(into, file_name(source)?, duplicate);
    copy_item(source, &destination, progress)?;
    Ok(Some(destination))
  })
}

/// Moves `sources` into the folder `into`; items already there are skipped.
pub fn move_items(sources: &[PathBuf], into: &Path, progress: &Progress) -> Outcome {
  batch(sources, into, progress, |source, into| {
    if source.parent() == Some(into) {
      return Ok(None);
    }
    check_not_inside(source, into)?;
    let destination = available_path(into, file_name(source)?, false);
    move_item(source, &destination, progress)?;
    Ok(Some(destination))
  })
}

/// A source whose name is already taken in the destination folder.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Clash {
  pub source: PathBuf,
  pub existing: PathBuf,
}

/// The sources of a copy or move into `into` whose name is taken there, for the UI to ask
/// whether to replace. Left out, so they keep both: items going to their own folder, an item
/// that is the source itself or holds it, and a name already claimed by an earlier source.
pub fn clashes(sources: &[PathBuf], into: &Path) -> Vec<Clash> {
  let mut names = std::collections::HashSet::new();
  sources
    .iter()
    .filter_map(|source| {
      let name = source.file_name()?;
      if source.parent() == Some(into) || into.starts_with(source) || !names.insert(name.to_owned()) {
        return None;
      }
      let existing = into.join(name);
      existing.symlink_metadata().ok()?;
      let replaceable = !same_file(source, &existing) && !source.starts_with(&existing);
      replaceable.then(|| Clash {
        source: source.clone(),
        existing,
      })
    })
    .collect()
}

/// Moves one item to an exact path, which must be free: the inverse of a move or copy, for undo.
pub fn move_to(source: &Path, destination: &Path) -> io::Result<()> {
  if destination.symlink_metadata().is_ok() {
    return Err(io::Error::new(io::ErrorKind::AlreadyExists, "the destination exists"));
  }
  move_item(source, destination, &Progress::default())
}

/// Renames `path` in place. A case-only change is allowed on case-insensitive volumes.
pub fn rename(path: &Path, new_name: &str) -> io::Result<PathBuf> {
  check_name(new_name)?;
  let parent = path.parent().ok_or_else(|| invalid("cannot rename the root"))?;
  let destination = parent.join(new_name);
  if destination == path {
    return Ok(destination);
  }
  if destination.symlink_metadata().is_ok() && !same_file(path, &destination) {
    return Err(io::Error::new(
      io::ErrorKind::AlreadyExists,
      format!("the name “{new_name}” is already taken"),
    ));
  }
  fs::rename(path, &destination)?;
  Ok(destination)
}

/// Creates "untitled folder" in `dir`, numbered if taken.
pub fn create_folder(dir: &Path) -> io::Result<PathBuf> {
  let path = available_path(dir, "untitled folder", false);
  fs::create_dir(&path)?;
  Ok(path)
}

/// A free path for `name` in `dir`: "name copy", "name copy 2"... for a duplicate,
/// "name 2", "name 3"... otherwise. The extension stays last ("photo copy.jpg").
pub fn available_path(dir: &Path, name: &str, duplicate: bool) -> PathBuf {
  let (stem, extension) = match name.rfind('.') {
    Some(dot) if dot > 0 => name.split_at(dot),
    _ => (name, ""),
  };
  let candidate = |n: u32| -> PathBuf {
    let suffix = match (duplicate, n) {
      (false, 1) => String::new(),
      (false, n) => format!(" {n}"),
      (true, 1) => " copy".to_owned(),
      (true, n) => format!(" copy {n}"),
    };
    dir.join(format!("{stem}{suffix}{extension}"))
  };
  (1..)
    .map(candidate)
    .find(|path| path.symlink_metadata().is_err())
    .expect("some numbered name is free")
}

fn batch(
  sources: &[PathBuf],
  into: &Path,
  progress: &Progress,
  mut each: impl FnMut(&Path, &Path) -> io::Result<Option<PathBuf>>,
) -> Outcome {
  let mut outcome = Outcome::default();
  for source in sources {
    *progress.current.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = Some(source.clone());
    match progress.check().and_then(|()| each(source, into)) {
      Ok(Some(destination)) => outcome.done.push(Transfer {
        source: source.clone(),
        destination,
      }),
      Ok(None) => {}
      Err(_) if progress.is_cancelled() => {
        outcome.cancelled = true;
        break;
      }
      Err(error) => {
        outcome.error = Some(error);
        break;
      }
    }
  }
  outcome
}

fn move_item(source: &Path, destination: &Path, progress: &Progress) -> io::Result<()> {
  match fs::rename(source, destination) {
    Err(error) if error.kind() == io::ErrorKind::CrossesDevices => {
      copy_item(source, destination, progress)?;
      remove_recursive(source)
    }
    result => result,
  }
}

/// Copies to a free path, and removes what it copied if it fails or is cancelled.
fn copy_item(source: &Path, destination: &Path, progress: &Progress) -> io::Result<()> {
  copy_recursive(source, destination, progress).inspect_err(|error| {
    // Someone else's item took the name first: not ours to remove.
    if error.kind() != io::ErrorKind::AlreadyExists {
      let _ = remove_recursive(destination);
    }
  })
}

/// Copies a file, a symlink (as a link) or a whole folder, keeping permissions.
fn copy_recursive(source: &Path, destination: &Path, progress: &Progress) -> io::Result<()> {
  progress.check()?;
  let metadata = source.symlink_metadata()?;
  if metadata.is_symlink() {
    symlink(&fs::read_link(source)?, destination)
  } else if metadata.is_dir() {
    fs::create_dir(destination)?;
    for entry in fs::read_dir(source)? {
      let entry = entry?;
      copy_recursive(&entry.path(), &destination.join(entry.file_name()), progress)?;
    }
    fs::set_permissions(destination, metadata.permissions())
  } else {
    copy_file(source, destination, metadata.len(), progress)
  }
}

/// copyfile(3) clones on APFS and keeps extended attributes and ACLs, like Finder, and
/// reports each block it writes.
#[cfg(target_os = "macos")]
fn copy_file(source: &Path, destination: &Path, size: u64, progress: &Progress) -> io::Result<()> {
  let before = progress.copied.load(Ordering::Relaxed);
  crate::copyfile::copy(source, destination, &|copied| {
    progress.copied.store(before + copied, Ordering::Relaxed);
    !progress.is_cancelled()
  })
  .map_err(|error| if progress.is_cancelled() { cancelled() } else { error })?;
  progress.copied.store(before + size, Ordering::Relaxed);
  Ok(())
}

#[cfg(not(target_os = "macos"))]
fn copy_file(source: &Path, destination: &Path, _size: u64, progress: &Progress) -> io::Result<()> {
  use std::io::{Read, Write};
  let mut from = fs::File::open(source)?;
  let permissions = from.metadata()?.permissions();
  let mut to = fs::File::options().write(true).create_new(true).open(destination)?;
  let mut buffer = vec![0; 1 << 20];
  loop {
    progress.check()?;
    let read = from.read(&mut buffer)?;
    if read == 0 {
      break;
    }
    to.write_all(&buffer[..read])?;
    progress.copied.fetch_add(read as u64, Ordering::Relaxed);
  }
  fs::set_permissions(destination, permissions)
}

/// What a copy of `path` writes: the size of its files, links and folders aside.
fn bytes(path: &Path, progress: &Progress) -> u64 {
  let Ok(metadata) = path.symlink_metadata() else {
    return 0;
  };
  if !metadata.is_dir() {
    return if metadata.is_file() { metadata.len() } else { 0 };
  }
  let Ok(entries) = fs::read_dir(path) else { return 0 };
  entries
    .flatten()
    .take_while(|_| !progress.is_cancelled())
    .map(|entry| bytes(&entry.path(), progress))
    .sum()
}

#[cfg(unix)]
fn crosses_devices(source: &Path, into: &Path) -> bool {
  use std::os::unix::fs::MetadataExt;
  match (source.symlink_metadata(), into.metadata()) {
    (Ok(source), Ok(into)) => source.dev() != into.dev(),
    _ => false,
  }
}

#[cfg(not(unix))]
fn crosses_devices(_source: &Path, _into: &Path) -> bool {
  true
}

fn remove_recursive(path: &Path) -> io::Result<()> {
  if path.symlink_metadata()?.is_dir() {
    fs::remove_dir_all(path)
  } else {
    fs::remove_file(path)
  }
}

#[cfg(unix)]
fn symlink(target: &Path, link: &Path) -> io::Result<()> {
  std::os::unix::fs::symlink(target, link)
}

#[cfg(windows)]
fn symlink(target: &Path, link: &Path) -> io::Result<()> {
  if target.is_dir() {
    std::os::windows::fs::symlink_dir(target, link)
  } else {
    std::os::windows::fs::symlink_file(target, link)
  }
}

#[cfg(unix)]
pub(crate) fn same_file(a: &Path, b: &Path) -> bool {
  use std::os::unix::fs::MetadataExt;
  match (a.symlink_metadata(), b.symlink_metadata()) {
    (Ok(a), Ok(b)) => a.dev() == b.dev() && a.ino() == b.ino(),
    _ => false,
  }
}

#[cfg(not(unix))]
pub(crate) fn same_file(a: &Path, b: &Path) -> bool {
  a.to_string_lossy().to_lowercase() == b.to_string_lossy().to_lowercase()
}

fn file_name(path: &Path) -> io::Result<&str> {
  path
    .file_name()
    .and_then(|name| name.to_str())
    .ok_or_else(|| invalid("the item has no usable name"))
}

fn check_not_inside(source: &Path, into: &Path) -> io::Result<()> {
  if into.starts_with(source) {
    return Err(invalid("a folder cannot go inside itself"));
  }
  Ok(())
}

pub(crate) fn check_name(name: &str) -> io::Result<()> {
  if name.is_empty() || name == "." || name == ".." || name.contains(['/', '\0']) || name.len() > 255 {
    return Err(invalid("this name is not allowed"));
  }
  Ok(())
}

fn invalid(message: &str) -> io::Error {
  io::Error::new(io::ErrorKind::InvalidInput, message)
}

#[cfg(test)]
mod tests {
  use super::*;

  fn names(dir: &Path) -> Vec<String> {
    let mut names: Vec<_> = fs::read_dir(dir)
      .unwrap()
      .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
      .collect();
    names.sort();
    names
  }

  #[test]
  fn copy_into_its_own_folder_duplicates() {
    let dir = tempfile::tempdir().unwrap();
    let photo = dir.path().join("photo.jpg");
    fs::write(&photo, "x").unwrap();
    for _ in 0..2 {
      let outcome = copy(std::slice::from_ref(&photo), dir.path(), &Progress::default());
      assert!(outcome.error.is_none());
    }
    assert_eq!(names(dir.path()), ["photo copy 2.jpg", "photo copy.jpg", "photo.jpg"]);
  }

  #[test]
  fn clashes_elsewhere_keep_both() {
    let (a, b) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    fs::write(a.path().join("notes.txt"), "new").unwrap();
    fs::write(b.path().join("notes.txt"), "old").unwrap();
    let outcome = move_items(&[a.path().join("notes.txt")], b.path(), &Progress::default());
    assert_eq!(outcome.done[0].destination, b.path().join("notes 2.txt"));
    assert_eq!(fs::read_to_string(b.path().join("notes.txt")).unwrap(), "old");
    assert!(names(a.path()).is_empty());
  }

  #[test]
  fn clashes_are_the_taken_names_that_can_be_replaced() {
    let (a, b) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    for name in ["notes.txt", "photo.jpg", "new.txt"] {
      fs::write(a.path().join(name), "").unwrap();
    }
    fs::create_dir_all(b.path().join("notes.txt/inner")).unwrap();
    fs::write(b.path().join("photo.jpg"), "").unwrap();
    fs::write(b.path().join("notes.txt/inner/notes.txt"), "").unwrap();
    let sources = [
      a.path().join("notes.txt"),
      a.path().join("new.txt"),
      b.path().join("photo.jpg"),
      b.path().join("notes.txt/inner/notes.txt"),
      a.path().join("photo.jpg"),
    ];
    assert_eq!(
      clashes(&sources, b.path()),
      [
        Clash {
          source: a.path().join("notes.txt"),
          existing: b.path().join("notes.txt"),
        },
        Clash {
          source: a.path().join("photo.jpg"),
          existing: b.path().join("photo.jpg"),
        }
      ]
    );
    // The item that holds the source can't be replaced by it.
    assert!(clashes(&sources[3..4], b.path()).is_empty());
  }

  #[test]
  fn copies_folders_with_their_content_and_links() {
    let (a, b) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let project = a.path().join("project");
    fs::create_dir_all(project.join("src")).unwrap();
    fs::write(project.join("src/main.rs"), "fn main() {}").unwrap();
    symlink(Path::new("src/main.rs"), &project.join("entry")).unwrap();
    let outcome = copy(std::slice::from_ref(&project), b.path(), &Progress::default());
    assert!(outcome.error.is_none());
    let copy = b.path().join("project");
    assert_eq!(fs::read_to_string(copy.join("src/main.rs")).unwrap(), "fn main() {}");
    assert_eq!(fs::read_link(copy.join("entry")).unwrap(), Path::new("src/main.rs"));
  }

  #[test]
  fn copies_report_the_bytes_counted_ahead() {
    let (a, b) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let folder = a.path().join("folder");
    fs::create_dir_all(folder.join("inner")).unwrap();
    fs::write(folder.join("one.txt"), "12345").unwrap();
    fs::write(folder.join("inner/two.txt"), "123").unwrap();
    let progress = Progress::default();
    let sources = [folder.clone()];
    progress.count(&sources, b.path(), false);
    assert_eq!(progress.total.load(Ordering::Relaxed), 8);
    assert!(progress.counted.load(Ordering::Relaxed));
    copy(&sources, b.path(), &progress);
    assert_eq!(progress.copied.load(Ordering::Relaxed), 8);
    assert_eq!(progress.current(), Some(folder.clone()));

    // A move within the volume renames: nothing to copy.
    let moving = Progress::default();
    moving.count(&sources, b.path(), true);
    assert_eq!(moving.total.load(Ordering::Relaxed), 0);
  }

  #[test]
  fn a_cancelled_copy_stops_without_an_error() {
    let (a, b) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    fs::write(a.path().join("a.txt"), "").unwrap();
    let progress = Progress::default();
    progress.cancel();
    let outcome = copy(&[a.path().join("a.txt")], b.path(), &progress);
    assert!(outcome.cancelled && outcome.error.is_none() && outcome.done.is_empty());
    assert!(names(b.path()).is_empty());
  }

  #[cfg(unix)]
  #[test]
  fn a_failed_copy_leaves_nothing_half_done() {
    use std::os::unix::fs::PermissionsExt;
    let (a, b) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let folder = a.path().join("folder");
    fs::create_dir(&folder).unwrap();
    fs::write(folder.join("a.txt"), "a").unwrap();
    fs::write(folder.join("locked.txt"), "b").unwrap();
    fs::set_permissions(folder.join("locked.txt"), fs::Permissions::from_mode(0o000)).unwrap();
    let outcome = copy(&[folder], b.path(), &Progress::default());
    assert!(outcome.error.is_some() && !outcome.cancelled);
    assert!(names(b.path()).is_empty());
  }

  #[test]
  fn a_folder_cannot_go_inside_itself_and_the_batch_reports_what_it_did() {
    let dir = tempfile::tempdir().unwrap();
    let (file, folder) = (dir.path().join("a.txt"), dir.path().join("folder"));
    fs::write(&file, "").unwrap();
    fs::create_dir_all(folder.join("inner")).unwrap();
    let outcome = move_items(
      &[file.clone(), folder.clone()],
      &folder.join("inner"),
      &Progress::default(),
    );
    assert_eq!(outcome.done.len(), 1);
    assert_eq!(outcome.done[0].source, file);
    assert_eq!(outcome.error.unwrap().kind(), io::ErrorKind::InvalidInput);
  }

  #[test]
  fn moving_into_the_same_folder_does_nothing() {
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("a.txt"), "").unwrap();
    let outcome = move_items(&[dir.path().join("a.txt")], dir.path(), &Progress::default());
    assert!(outcome.done.is_empty() && outcome.error.is_none());
  }

  #[test]
  fn move_to_undoes_a_move_and_refuses_to_overwrite() {
    let dir = tempfile::tempdir().unwrap();
    let (a, b) = (dir.path().join("a.txt"), dir.path().join("b.txt"));
    fs::write(&a, "a").unwrap();
    move_to(&a, &b).unwrap();
    fs::write(&a, "again").unwrap();
    assert_eq!(move_to(&b, &a).unwrap_err().kind(), io::ErrorKind::AlreadyExists);
  }

  #[test]
  fn rename_refuses_taken_and_invalid_names() {
    let dir = tempfile::tempdir().unwrap();
    let (a, b) = (dir.path().join("a.txt"), dir.path().join("b.txt"));
    fs::write(&a, "").unwrap();
    fs::write(&b, "").unwrap();
    assert_eq!(rename(&a, "b.txt").unwrap_err().kind(), io::ErrorKind::AlreadyExists);
    for bad in ["", "..", "x/y"] {
      assert_eq!(rename(&a, bad).unwrap_err().kind(), io::ErrorKind::InvalidInput);
    }
    assert_eq!(rename(&a, "c.txt").unwrap(), dir.path().join("c.txt"));
  }

  #[test]
  fn rename_allows_a_case_only_change() {
    let dir = tempfile::tempdir().unwrap();
    let readme = dir.path().join("readme.md");
    fs::write(&readme, "").unwrap();
    rename(&readme, "README.md").unwrap();
    assert_eq!(names(dir.path()), ["README.md"]);
  }

  #[test]
  fn new_folders_are_numbered() {
    let dir = tempfile::tempdir().unwrap();
    create_folder(dir.path()).unwrap();
    create_folder(dir.path()).unwrap();
    assert_eq!(names(dir.path()), ["untitled folder", "untitled folder 2"]);
  }

  #[test]
  fn hidden_files_and_folders_keep_their_whole_name() {
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join(".env"), "").unwrap();
    assert_eq!(available_path(dir.path(), ".env", true), dir.path().join(".env copy"));
    assert_eq!(
      available_path(dir.path(), "Furet.app", true),
      dir.path().join("Furet copy.app")
    );
  }
}
