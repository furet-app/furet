//! What a folder holds, measured in the background for Get Info: its items and their size.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::thread::{self, JoinHandle};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Progress {
  /// The files' lengths added up.
  pub bytes: u64,
  /// The space their blocks take.
  pub on_disk: u64,
  /// Files and folders inside, the measured folder left out.
  pub items: u64,
  pub done: bool,
}

#[derive(Default)]
struct Shared {
  bytes: AtomicU64,
  on_disk: AtomicU64,
  items: AtomicU64,
  done: AtomicBool,
  cancelled: AtomicBool,
}

/// A measure running on its own thread, until it is done, cancelled or dropped. Symlinks are
/// counted, not followed, and other volumes mounted inside are left out.
pub struct Measure {
  shared: Arc<Shared>,
  thread: Option<JoinHandle<()>>,
}

impl Measure {
  pub fn start(path: &Path) -> Self {
    let shared = Arc::new(Shared::default());
    let root = path.to_path_buf();
    let thread = thread::spawn({
      let shared = shared.clone();
      move || {
        walk(&root, &shared);
        shared.done.store(true, Ordering::Release);
      }
    });
    Self {
      shared,
      thread: Some(thread),
    }
  }

  pub fn progress(&self) -> Progress {
    Progress {
      bytes: self.shared.bytes.load(Ordering::Relaxed),
      on_disk: self.shared.on_disk.load(Ordering::Relaxed),
      items: self.shared.items.load(Ordering::Relaxed),
      done: self.shared.done.load(Ordering::Acquire),
    }
  }

  pub fn cancel(&self) {
    self.shared.cancelled.store(true, Ordering::Relaxed);
  }

  /// Blocks until the measure is over.
  pub fn wait(&mut self) {
    if let Some(thread) = self.thread.take() {
      let _ = thread.join();
    }
  }
}

impl Drop for Measure {
  fn drop(&mut self) {
    self.cancel();
  }
}

fn walk(root: &Path, shared: &Shared) {
  let Ok(metadata) = fs::symlink_metadata(root) else {
    return;
  };
  if !metadata.is_dir() {
    add(&metadata, shared);
    return;
  }
  let root_device = device(&metadata);
  let mut pending: Vec<PathBuf> = vec![root.to_path_buf()];
  while let Some(dir) = pending.pop() {
    let Ok(entries) = fs::read_dir(&dir) else { continue };
    for entry in entries.flatten() {
      if shared.cancelled.load(Ordering::Relaxed) {
        return;
      }
      let Ok(metadata) = entry.metadata() else { continue };
      if metadata.is_dir() && device(&metadata) != root_device {
        continue;
      }
      shared.items.fetch_add(1, Ordering::Relaxed);
      if metadata.is_dir() {
        pending.push(entry.path());
      } else {
        add(&metadata, shared);
      }
    }
  }
}

fn add(metadata: &fs::Metadata, shared: &Shared) {
  shared.bytes.fetch_add(metadata.len(), Ordering::Relaxed);
  shared.on_disk.fetch_add(allocated(metadata), Ordering::Relaxed);
}

#[cfg(unix)]
fn allocated(metadata: &fs::Metadata) -> u64 {
  use std::os::unix::fs::MetadataExt;
  metadata.blocks() * 512
}

#[cfg(not(unix))]
fn allocated(metadata: &fs::Metadata) -> u64 {
  metadata.len()
}

#[cfg(unix)]
pub(crate) fn device(metadata: &fs::Metadata) -> u64 {
  use std::os::unix::fs::MetadataExt;
  metadata.dev()
}

#[cfg(not(unix))]
pub(crate) fn device(_: &fs::Metadata) -> u64 {
  0
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn adds_up_files_and_folders_inside() {
    let dir = tempfile::tempdir().unwrap();
    fs::create_dir_all(dir.path().join("a/b")).unwrap();
    fs::write(dir.path().join("a/b/one"), "12345").unwrap();
    fs::write(dir.path().join("two"), "123").unwrap();

    let mut measure = Measure::start(dir.path());
    measure.wait();
    let progress = measure.progress();
    assert!(progress.done);
    assert_eq!((progress.bytes, progress.items), (8, 4));
    assert!(progress.on_disk >= 8);

    let mut file = Measure::start(&dir.path().join("two"));
    file.wait();
    assert_eq!((file.progress().bytes, file.progress().items), (3, 0));
  }
}
