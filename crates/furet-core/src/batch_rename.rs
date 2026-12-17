//! Renaming several items at once (Furet Pro), like Finder's Rename sheet: the new names are
//! computed and checked before anything moves, then the items are renamed all or none.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use crate::ops::{check_name, same_file};
use crate::search::is_package;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Rule {
  /// Every occurrence of `find` in the name, extension included.
  Replace { find: String, with: String },
  /// `text` before the name, or after it and before the extension.
  Add { text: String, before: bool },
  /// `name` and a number counting from `start`, before or after it; `pad` gives every number
  /// the width of the largest. Extensions stay.
  Format {
    name: String,
    start: u32,
    pad: bool,
    before: bool,
  },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Problem {
  /// Empty, ".", "..", a "/" or too long.
  Invalid,
  /// Another item of the same folder gets this name too.
  Duplicate,
  /// An item that isn't renamed already has it.
  Taken,
}

/// What `rule` names each item at `paths`.
pub fn new_names(paths: &[PathBuf], rule: &Rule) -> Vec<String> {
  let last = match rule {
    Rule::Format { start, .. } => start.saturating_add(paths.len().saturating_sub(1) as u32),
    _ => 0,
  };
  paths
    .iter()
    .enumerate()
    .map(|(index, path)| {
      let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
      let (stem, extension) = split(path, &name);
      match rule {
        Rule::Replace { find, with } if !find.is_empty() => name.replace(find.as_str(), with),
        Rule::Replace { .. } => name,
        Rule::Add { text, before: true } => format!("{text}{name}"),
        Rule::Add { text, before: false } => format!("{stem}{text}{extension}"),
        Rule::Format {
          name: base,
          start,
          pad,
          before,
        } => {
          let number = start.saturating_add(index as u32);
          let width = if *pad { last.to_string().len() } else { 0 };
          let number = format!("{number:0width$}");
          if *before {
            format!("{number}{base}{extension}")
          } else {
            format!("{base}{number}{extension}")
          }
        }
      }
    })
    .collect()
}

/// The name before its extension, and the extension with its dot; a folder has none.
fn split<'a>(path: &Path, name: &'a str) -> (&'a str, &'a str) {
  let folder = path.symlink_metadata().is_ok_and(|m| m.is_dir()) && !is_package(name);
  match name.rfind('.') {
    Some(dot) if dot > 0 && !folder => name.split_at(dot),
    _ => (name, ""),
  }
}

/// Why each new name can't be used, if it can't.
pub fn problems(paths: &[PathBuf], names: &[String]) -> Vec<Option<Problem>> {
  // Case-insensitive volumes are the default on macOS: "A" and "a" are the same name.
  let mut counts: HashMap<(Option<&Path>, String), usize> = HashMap::new();
  for (path, name) in paths.iter().zip(names) {
    *counts.entry((path.parent(), name.to_lowercase())).or_default() += 1;
  }
  paths
    .iter()
    .zip(names)
    .map(|(path, name)| {
      if check_name(name).is_err() {
        return Some(Problem::Invalid);
      }
      if counts[&(path.parent(), name.to_lowercase())] > 1 {
        return Some(Problem::Duplicate);
      }
      let target = path.with_file_name(name);
      let taken = target.symlink_metadata().is_ok() && !paths.iter().any(|source| same_file(source, &target));
      taken.then_some(Problem::Taken)
    })
    .collect()
}

/// Gives each item at `paths` its name in `names`, through temporary names so that items can
/// swap names. Anything wrong on the way puts every item back as it was.
pub fn rename_all(paths: &[PathBuf], names: &[String]) -> io::Result<Vec<PathBuf>> {
  if paths.len() != names.len() || problems(paths, names).iter().any(Option::is_some) {
    return Err(io::Error::new(io::ErrorKind::InvalidInput, "these names can't be used"));
  }
  let targets: Vec<PathBuf> = paths
    .iter()
    .zip(names)
    .map(|(path, name)| path.with_file_name(name))
    .collect();
  let changed: Vec<usize> = (0..paths.len()).filter(|&i| paths[i] != targets[i]).collect();
  let mut used = HashSet::new();
  let temporary: Vec<PathBuf> = changed
    .iter()
    .map(|&i| {
      (0..)
        .map(|n| paths[i].with_file_name(format!(".furet-rename-{}-{i}-{n}", std::process::id())))
        .find(|candidate| candidate.symlink_metadata().is_err() && used.insert(candidate.clone()))
        .expect("a free temporary name")
    })
    .collect();

  for (k, &i) in changed.iter().enumerate() {
    if let Err(error) = fs::rename(&paths[i], &temporary[k]) {
      undo(&changed, &temporary, paths, k);
      return Err(error);
    }
  }
  for (k, &i) in changed.iter().enumerate() {
    let result = if targets[i].symlink_metadata().is_ok() {
      Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        format!("the name “{}” is already taken", names[i]),
      ))
    } else {
      fs::rename(&temporary[k], &targets[i])
    };
    if let Err(error) = result {
      for (back, &j) in changed.iter().enumerate().take(k) {
        let _ = fs::rename(&targets[j], &temporary[back]);
      }
      undo(&changed, &temporary, paths, changed.len());
      return Err(error);
    }
  }
  Ok(targets)
}

/// Puts the first `count` items set aside back under their names.
fn undo(changed: &[usize], temporary: &[PathBuf], paths: &[PathBuf], count: usize) {
  for (k, &i) in changed.iter().enumerate().take(count) {
    let _ = fs::rename(&temporary[k], &paths[i]);
  }
}

#[cfg(test)]
mod tests {
  use super::*;

  fn folder(files: &[&str]) -> (tempfile::TempDir, Vec<PathBuf>) {
    let dir = tempfile::tempdir().unwrap();
    let paths = files
      .iter()
      .map(|name| {
        let path = dir.path().join(name);
        if name.ends_with('/') {
          fs::create_dir(&path).unwrap();
        } else {
          fs::write(&path, *name).unwrap();
        }
        dir.path().join(name.trim_end_matches('/'))
      })
      .collect();
    (dir, paths)
  }

  fn listed(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(dir)
      .unwrap()
      .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
      .collect();
    names.sort();
    names
  }

  #[test]
  fn names_by_replacing_adding_or_numbering() {
    let (_dir, paths) = folder(&["IMG_1.jpg", "IMG_2.jpg", "notes.v2/"]);
    let replace = Rule::Replace {
      find: "IMG_".into(),
      with: "Trip ".into(),
    };
    assert_eq!(new_names(&paths, &replace), ["Trip 1.jpg", "Trip 2.jpg", "notes.v2"]);
    let add = Rule::Add {
      text: " old".into(),
      before: false,
    };
    assert_eq!(
      new_names(&paths, &add),
      ["IMG_1 old.jpg", "IMG_2 old.jpg", "notes.v2 old"]
    );
    let format = Rule::Format {
      name: "Photo ".into(),
      start: 9,
      pad: true,
      before: false,
    };
    assert_eq!(new_names(&paths, &format), ["Photo 09.jpg", "Photo 10.jpg", "Photo 11"]);
    let before = Rule::Format {
      name: " shot".into(),
      start: 1,
      pad: false,
      before: true,
    };
    assert_eq!(new_names(&paths[..2], &before), ["1 shot.jpg", "2 shot.jpg"]);
  }

  /// Packages are a macOS notion: elsewhere, a .app is a folder like any other.
  #[cfg(target_os = "macos")]
  #[test]
  fn packages_keep_their_extension() {
    let (_dir, paths) = folder(&["Tool.app/"]);
    let add = Rule::Add {
      text: " old".into(),
      before: false,
    };
    assert_eq!(new_names(&paths, &add), ["Tool old.app"]);
    let format = Rule::Format {
      name: "Photo ".into(),
      start: 1,
      pad: false,
      before: false,
    };
    assert_eq!(new_names(&paths, &format), ["Photo 1.app"]);
  }

  #[test]
  fn finds_invalid_duplicate_and_taken_names() {
    let (_dir, paths) = folder(&["a.txt", "b.txt", "c.txt", "kept.txt"]);
    let names = ["".to_string(), "same.txt".into(), "SAME.txt".into()];
    assert_eq!(
      problems(&paths[..3], &names),
      [
        Some(Problem::Invalid),
        Some(Problem::Duplicate),
        Some(Problem::Duplicate)
      ]
    );
    let names = ["kept.txt".to_string(), "c.txt".into(), "B.txt".into()];
    assert_eq!(problems(&paths[..3], &names), [Some(Problem::Taken), None, None]);
  }

  #[test]
  fn swaps_names_and_puts_everything_back_when_one_fails() {
    let (dir, paths) = folder(&["a", "b", "c"]);
    let renamed = rename_all(&paths, &["b".into(), "a".into(), "C".into()]).unwrap();
    assert_eq!(listed(dir.path()), ["C", "a", "b"]);
    assert_eq!(fs::read_to_string(&renamed[0]).unwrap(), "a");
    assert_eq!(fs::read_to_string(dir.path().join("a")).unwrap(), "b");

    // The second item can't move: the first one gets its name back.
    #[cfg(unix)]
    {
      use std::os::unix::fs::PermissionsExt;
      let locked = dir.path().join("locked");
      fs::create_dir(&locked).unwrap();
      fs::write(locked.join("d"), "d").unwrap();
      fs::set_permissions(&locked, fs::Permissions::from_mode(0o555)).unwrap();
      let paths = vec![dir.path().join("a"), locked.join("d")];
      let result = rename_all(&paths, &["e".into(), "f".into()]);
      fs::set_permissions(&locked, fs::Permissions::from_mode(0o755)).unwrap();
      assert!(result.is_err());
      assert_eq!(listed(dir.path()), ["C", "a", "b", "locked"]);
      assert_eq!(listed(&locked), ["d"]);
    }
  }
}
