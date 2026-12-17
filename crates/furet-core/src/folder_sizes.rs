//! The sizes of the folders a list shows (Furet Pro), measured in the background by a few
//! threads and kept until their content changes.

use std::collections::{HashMap, HashSet, VecDeque};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use crate::size::device;

const WORKERS: usize = 4;
/// A folder that changed is measured again after this many times its last measure took, so a
/// busy one (a cache, a build folder) doesn't keep the disk working.
const COOLDOWN_FACTOR: u32 = 4;
const MAX_COOLDOWN: Duration = Duration::from_secs(60);

/// Measures the folders `show` asks for, and the folders in them on the way. Symlinks are
/// counted, not followed, and other volumes mounted inside are left out, like Get Info.
pub struct FolderSizes {
  shared: Arc<Shared>,
}

struct Shared {
  state: Mutex<State>,
  wake: Condvar,
  min_cooldown: Duration,
}

#[derive(Default)]
struct State {
  root: PathBuf,
  wanted: HashSet<PathBuf>,
  known: HashMap<PathBuf, Known>,
  /// Folders to measure, each once it is due.
  queue: VecDeque<(PathBuf, Instant)>,
  running: HashMap<PathBuf, Running>,
  measured: usize,
  stopped: bool,
}

struct Known {
  bytes: u64,
  took: Duration,
  /// Changed since measured: the old size shows until the next measure.
  stale: bool,
}

struct Running {
  cancel: Arc<AtomicBool>,
  /// Something inside changed while measuring.
  stale: bool,
}

impl Default for FolderSizes {
  fn default() -> Self {
    Self::new()
  }
}

impl FolderSizes {
  pub fn new() -> Self {
    Self::with_cooldown(Duration::from_secs(1))
  }

  fn with_cooldown(min_cooldown: Duration) -> Self {
    let shared = Arc::new(Shared {
      state: Mutex::new(State::default()),
      wake: Condvar::new(),
      min_cooldown,
    });
    for _ in 0..WORKERS {
      let shared = shared.clone();
      thread::spawn(move || work(&shared));
    }
    Self { shared }
  }

  /// The list now shows `folders`, in `root`: measures those not known yet, in order, and
  /// forgets the sizes outside `root`, which nothing watches anymore.
  pub fn show(&self, root: &Path, folders: Vec<PathBuf>) {
    let mut state = self.shared.lock();
    if state.root != root {
      state.root = root.to_path_buf();
      state.known.retain(|path, _| path.starts_with(root));
    }
    state.wanted = folders.iter().cloned().collect();
    for (path, running) in &state.running {
      if !state.wanted.contains(path) {
        running.cancel.store(true, Ordering::Relaxed);
      }
    }
    let due: HashMap<PathBuf, Instant> = state.queue.drain(..).collect();
    let now = Instant::now();
    let queue = folders
      .into_iter()
      .filter(|path| !state.running.contains_key(path))
      .filter_map(|path| match (due.get(&path), state.known.get(&path)) {
        (Some(&at), _) => Some((path, at)),
        (None, Some(known)) if !known.stale => None,
        _ => Some((path, now)),
      })
      .collect();
    state.queue = queue;
    self.shared.wake.notify_all();
  }

  /// FSEvents reported changes in the folders at `paths`: they and every folder above them
  /// hold something else now.
  pub fn changed(&self, paths: &[PathBuf]) {
    let mut state = self.shared.lock();
    let now = Instant::now();
    for changed in paths {
      for running in state
        .running
        .iter_mut()
        .filter(|(path, _)| changed.starts_with(path))
        .map(|(_, running)| running)
      {
        running.stale = true;
      }
      for folder in changed.ancestors() {
        let Some(known) = state.known.get_mut(folder) else {
          continue;
        };
        known.stale = true;
        let due = now + self.shared.cooldown(known.took);
        let folder = folder.to_path_buf();
        if state.wanted.contains(&folder)
          && !state.running.contains_key(&folder)
          && !state.queue.iter().any(|(path, _)| *path == folder)
        {
          state.queue.push_back((folder, due));
        }
      }
    }
    self.shared.wake.notify_all();
  }

  /// The folder's size in bytes, once measured; while it is measured again, the last one.
  pub fn size(&self, path: &Path) -> Option<u64> {
    self.shared.lock().known.get(path).map(|known| known.bytes)
  }

  pub fn sizes(&self, paths: impl Iterator<Item = impl AsRef<Path>>) -> Vec<Option<u64>> {
    let state = self.shared.lock();
    paths
      .map(|path| state.known.get(path.as_ref()).map(|known| known.bytes))
      .collect()
  }

  /// Folders measured since the last call.
  pub fn take_measured(&self) -> usize {
    std::mem::take(&mut self.shared.lock().measured)
  }

  /// Some folder shown is being measured or waits for it.
  pub fn is_busy(&self) -> bool {
    let state = self.shared.lock();
    !state.queue.is_empty() || state.running.keys().any(|path| state.wanted.contains(path))
  }
}

impl Drop for FolderSizes {
  fn drop(&mut self) {
    let mut state = self.shared.lock();
    state.stopped = true;
    for running in state.running.values() {
      running.cancel.store(true, Ordering::Relaxed);
    }
    self.shared.wake.notify_all();
  }
}

impl Shared {
  fn lock(&self) -> MutexGuard<'_, State> {
    self.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
  }

  fn cooldown(&self, took: Duration) -> Duration {
    (took * COOLDOWN_FACTOR).clamp(self.min_cooldown, MAX_COOLDOWN.max(self.min_cooldown))
  }
}

fn work(shared: &Shared) {
  let mut state = shared.lock();
  loop {
    if state.stopped {
      return;
    }
    let now = Instant::now();
    let Some(index) = state.queue.iter().position(|&(_, due)| due <= now) else {
      let next = state.queue.iter().map(|&(_, due)| due).min();
      state = match next {
        Some(due) => shared
          .wake
          .wait_timeout(state, due - now)
          .map_or_else(|poisoned| poisoned.into_inner().0, |(state, _)| state),
        None => shared.wake.wait(state).unwrap_or_else(|poisoned| poisoned.into_inner()),
      };
      continue;
    };
    let (path, _) = state.queue.remove(index).expect("a queued folder");
    let cancel = Arc::new(AtomicBool::new(false));
    state.running.insert(
      path.clone(),
      Running {
        cancel: cancel.clone(),
        stale: false,
      },
    );
    drop(state);

    let started = Instant::now();
    let result = measure(&path, &cancel);
    let took = started.elapsed();

    state = shared.lock();
    let running = state.running.remove(&path);
    let (Some(running), Some((bytes, children))) = (running, result) else {
      continue;
    };
    if cancel.load(Ordering::Relaxed) {
      continue;
    }
    if !running.stale {
      for (child, bytes) in children {
        if state.running.contains_key(&child) {
          continue;
        }
        state.queue.retain(|(queued, _)| *queued != child);
        state.known.insert(
          child,
          Known {
            bytes,
            took: Duration::ZERO,
            stale: false,
          },
        );
      }
    }
    state.known.insert(
      path.clone(),
      Known {
        bytes,
        took,
        stale: running.stale,
      },
    );
    state.measured += 1;
    if running.stale && state.wanted.contains(&path) {
      state.queue.push_back((path, Instant::now() + shared.cooldown(took)));
    }
  }
}

/// The folder's bytes and each folder's in it; None once cancelled.
fn measure(path: &Path, cancel: &AtomicBool) -> Option<(u64, Vec<(PathBuf, u64)>)> {
  let mut children = Vec::new();
  let Ok(metadata) = fs::symlink_metadata(path) else {
    return Some((0, children));
  };
  if !metadata.is_dir() {
    return Some((metadata.len(), children));
  }
  let root_device = device(&metadata);
  let Ok(entries) = fs::read_dir(path) else {
    return Some((0, children));
  };
  let mut total = 0;
  for entry in entries.flatten() {
    if cancel.load(Ordering::Relaxed) {
      return None;
    }
    let Ok(metadata) = entry.metadata() else { continue };
    if !metadata.is_dir() {
      total += metadata.len();
    } else if device(&metadata) == root_device {
      let child = entry.path();
      let bytes = subtree(&child, root_device, cancel)?;
      total += bytes;
      children.push((child, bytes));
    }
  }
  Some((total, children))
}

fn subtree(root: &Path, root_device: u64, cancel: &AtomicBool) -> Option<u64> {
  let mut total = 0;
  let mut pending = vec![root.to_path_buf()];
  while let Some(dir) = pending.pop() {
    let Ok(entries) = fs::read_dir(&dir) else { continue };
    for entry in entries.flatten() {
      if cancel.load(Ordering::Relaxed) {
        return None;
      }
      let Ok(metadata) = entry.metadata() else { continue };
      if !metadata.is_dir() {
        total += metadata.len();
      } else if device(&metadata) == root_device {
        pending.push(entry.path());
      }
    }
  }
  Some(total)
}

#[cfg(test)]
mod tests {
  use super::*;

  fn settle(sizes: &FolderSizes) {
    let deadline = Instant::now() + Duration::from_secs(5);
    while sizes.is_busy() && Instant::now() < deadline {
      thread::sleep(Duration::from_millis(5));
    }
    assert!(!sizes.is_busy());
  }

  #[test]
  fn measures_the_folders_shown_and_those_inside() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    fs::create_dir_all(root.join("a/b/c")).unwrap();
    fs::write(root.join("a/one"), "123").unwrap();
    fs::write(root.join("a/b/two"), "12345").unwrap();
    fs::write(root.join("a/b/c/three"), "1").unwrap();
    fs::create_dir(root.join("empty")).unwrap();

    let sizes = FolderSizes::with_cooldown(Duration::ZERO);
    sizes.show(root, vec![root.join("a"), root.join("empty")]);
    settle(&sizes);
    assert_eq!(sizes.size(&root.join("a")), Some(9));
    assert_eq!(sizes.size(&root.join("empty")), Some(0));
    // Measured on the way: an expanded folder shows its size at once.
    assert_eq!(sizes.size(&root.join("a/b")), Some(6));
    assert_eq!(sizes.take_measured(), 2);
    assert_eq!(sizes.take_measured(), 0);
  }

  #[test]
  fn measures_again_what_changed_and_forgets_other_folders() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    fs::create_dir_all(root.join("a/b")).unwrap();
    fs::create_dir(root.join("other")).unwrap();
    fs::write(root.join("a/b/one"), "12").unwrap();

    let sizes = FolderSizes::with_cooldown(Duration::ZERO);
    sizes.show(root, vec![root.join("a"), root.join("other")]);
    settle(&sizes);
    assert_eq!(sizes.size(&root.join("a")), Some(2));

    fs::write(root.join("a/b/two"), "1234").unwrap();
    sizes.changed(&[root.join("a/b")]);
    settle(&sizes);
    assert_eq!(sizes.size(&root.join("a")), Some(6));

    sizes.show(&root.join("a"), vec![root.join("a/b")]);
    settle(&sizes);
    assert_eq!(sizes.size(&root.join("a/b")), Some(6));
    assert_eq!(sizes.size(&root.join("other")), None);
  }
}
