//! Go to Folder: folders ranked by how well they match the query and by frecency (how often and
//! how recently they were opened, like zoxide), and completion of a typed path.

use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};

use crate::fuzzy::Pattern;
use crate::search;

/// Points per doubling of frecency: enough to order equal matches, not to beat a better one.
const FRECENCY_WEIGHT: f64 = 8.0;
/// Subfolders read from one folder at most.
const MAX_SUBFOLDERS: usize = 5000;

#[derive(Debug, Clone)]
pub struct Candidate {
  pub path: PathBuf,
  pub frecency: f64,
}

/// zoxide's: the visit count, weighted by how recent the last visit is.
pub fn frecency(count: u32, last: i64, now: i64) -> f64 {
  let age = now.saturating_sub(last);
  let weight = if age < 3_600 {
    4.0
  } else if age < 86_400 {
    2.0
  } else if age < 604_800 {
    0.5
  } else {
    0.25
  };
  f64::from(count) * weight
}

/// Candidates that match every word of `query`, best first; an empty query ranks them by
/// frecency alone. A path given twice keeps its highest frecency.
pub fn rank(query: &str, candidates: Vec<Candidate>) -> Vec<PathBuf> {
  let pattern = Pattern::new(query);
  let mut unique: HashMap<PathBuf, f64> = HashMap::with_capacity(candidates.len());
  for Candidate { path, frecency } in candidates {
    let kept = unique.entry(path).or_insert(frecency);
    *kept = kept.max(frecency);
  }
  let mut scored: Vec<(f64, PathBuf)> = unique
    .into_iter()
    .filter_map(|(path, frecency)| {
      let matched = if pattern.is_empty() {
        0
      } else {
        let text = path.to_string_lossy();
        let name_at = text.trim_end_matches('/').rfind('/').map_or(0, |slash| slash + 1);
        search::score(&text, name_at, &pattern)?
      };
      Some((f64::from(matched) + FRECENCY_WEIGHT * (1.0 + frecency).log2(), path))
    })
    .collect();
  scored.sort_by(|a, b| {
    b.0
      .total_cmp(&a.0)
      .then_with(|| a.1.as_os_str().len().cmp(&b.1.as_os_str().len()))
      .then_with(|| a.1.cmp(&b.1))
  });
  scored.into_iter().map(|(_, path)| path).collect()
}

/// Completes `query` typed as a path (it starts with "/" or "~"): the folder itself when it
/// exists, then the subfolders of its parent whose name matches the last component, best first.
/// None when `query` is not a path.
pub fn complete(query: &str, home: &Path) -> Option<Vec<PathBuf>> {
  let (expanded, dir, partial) = split(query, home)?;
  let mut found = Vec::new();
  if !partial.is_empty() && expanded.is_dir() {
    found.push(expanded.clone());
  }
  let pattern = Pattern::new(&partial);
  let mut matches: Vec<(i32, String, PathBuf)> = subfolders(&dir, partial.starts_with('.'))
    .into_iter()
    .filter(|(_, path)| *path != expanded)
    .filter_map(|(name, path)| {
      let score = if pattern.is_empty() {
        0
      } else {
        search::score(&name, 0, &pattern)?
      };
      Some((score, name.to_lowercase(), path))
    })
    .collect();
  matches.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
  found.extend(matches.into_iter().map(|(_, _, path)| path));
  Some(found)
}

/// The chars of `path`, a suggestion for `query`, that the query matched, as indices: in its
/// name for a typed path, as `rank` scores it otherwise.
pub fn positions(query: &str, path: &Path, home: &Path) -> Vec<usize> {
  let text = path.to_string_lossy();
  let name_at = text.trim_end_matches('/').rfind('/').map_or(0, |slash| slash + 1);
  let Some((expanded, _, partial)) = split(query.trim_start(), home) else {
    return search::positions(&text, name_at, &Pattern::new(query));
  };
  if path == expanded {
    return Vec::new();
  }
  let name_chars = text[..name_at].chars().count();
  let found = search::positions(&text[name_at..], 0, &Pattern::new(&partial));
  found.into_iter().map(|i| i + name_chars).collect()
}

/// A typed path, expanded; the folder to complete in and the start of the name typed there.
fn split(query: &str, home: &Path) -> Option<(PathBuf, PathBuf, String)> {
  let expanded = expand(query, home)?;
  Some(match (expanded.parent(), expanded.file_name()) {
    (Some(parent), Some(name)) if !query.ends_with('/') && query != "~" => {
      let partial = name.to_string_lossy().into_owned();
      (expanded.clone(), parent.to_path_buf(), partial)
    }
    _ => (expanded.clone(), expanded, String::new()),
  })
}

/// "~" and "~/..." are under `home`; other paths must be absolute.
pub fn expand(query: &str, home: &Path) -> Option<PathBuf> {
  if query == "~" {
    Some(home.to_path_buf())
  } else if let Some(rest) = query.strip_prefix("~/") {
    Some(home.join(rest))
  } else if query.starts_with('/') {
    Some(PathBuf::from(query))
  } else {
    None
  }
}

/// The folders in `dir` with their names, packages left out: places to go, not documents.
pub fn subfolders(dir: &Path, show_hidden: bool) -> Vec<(String, PathBuf)> {
  let Ok(entries) = fs::read_dir(dir) else {
    return Vec::new();
  };
  entries
    .flatten()
    .take(MAX_SUBFOLDERS)
    .filter_map(|entry| {
      let name = entry.file_name().into_string().ok()?;
      if (!show_hidden && name.starts_with('.')) || search::is_package(&name) {
        return None;
      }
      let file_type = entry.file_type().ok()?;
      let path = entry.path();
      let is_dir = file_type.is_dir() || (file_type.is_symlink() && path.is_dir());
      is_dir.then_some((name, path))
    })
    .collect()
}

#[cfg(test)]
mod tests {
  use super::*;

  fn candidates(list: &[(&str, f64)]) -> Vec<Candidate> {
    list
      .iter()
      .map(|&(path, frecency)| Candidate {
        path: path.into(),
        frecency,
      })
      .collect()
  }

  fn strings(paths: Vec<PathBuf>) -> Vec<String> {
    paths.into_iter().map(|p| p.to_string_lossy().into_owned()).collect()
  }

  #[test]
  fn recent_visits_weigh_more() {
    let now = 1_000_000;
    assert_eq!(frecency(3, now - 60, now), 12.0);
    assert_eq!(frecency(3, now - 7_200, now), 6.0);
    assert_eq!(frecency(4, now - 200_000, now), 2.0);
    assert_eq!(frecency(4, now - 1_000_000, now), 1.0);
  }

  #[test]
  fn a_folder_named_like_the_query_beats_a_frequent_scattered_match() {
    let ranked = rank(
      "furet",
      candidates(&[("/x/fun/project-target", 100.0), ("/w/furet", 0.0), ("/w/other", 50.0)]),
    );
    assert_eq!(strings(ranked), ["/w/furet", "/x/fun/project-target"]);
  }

  #[test]
  fn frecency_orders_equal_matches() {
    let ranked = rank("proj", candidates(&[("/a/proj", 0.0), ("/b/proj", 10.0)]));
    assert_eq!(strings(ranked), ["/b/proj", "/a/proj"]);
  }

  #[test]
  fn names_beat_folders_above() {
    let ranked = rank(
      "src",
      candidates(&[("/w/src/deep/inner", 0.0), ("/w/furet/crates/core/src", 0.0)]),
    );
    assert_eq!(strings(ranked), ["/w/furet/crates/core/src", "/w/src/deep/inner"]);
  }

  #[test]
  fn positions_follow_the_ranking() {
    let at = |query: &str, path: &str| positions(query, Path::new(path), Path::new("/home/me"));
    // Found in the name, not in "/w/ework" above it.
    assert_eq!(at("wo", "/w/ework/two"), [10, 11]);
    // Not in the name: across the path.
    assert_eq!(at("wo", "/home/me/workspace/gpui"), [9, 10]);
    // A typed path: the partial name only, and nothing for the folder typed in full.
    assert_eq!(at("~/wo", "/home/me/workspace"), [9, 10]);
    assert_eq!(at("~/workspace", "/home/me/workspace"), Vec::<usize>::new());
    assert_eq!(at("", "/home/me"), Vec::<usize>::new());
  }

  #[test]
  fn an_empty_query_ranks_by_frecency_and_merges_duplicates() {
    let ranked = rank("", candidates(&[("/a", 1.0), ("/b", 5.0), ("/a", 9.0)]));
    assert_eq!(strings(ranked), ["/a", "/b"]);
  }

  fn tree() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    for folder in ["Documents", "Downloads", ".hidden", "Safari.app", "music"] {
      fs::create_dir(dir.path().join(folder)).unwrap();
    }
    fs::write(dir.path().join("notes.txt"), "").unwrap();
    dir
  }

  fn names(paths: Vec<PathBuf>) -> Vec<String> {
    paths
      .into_iter()
      .map(|p| p.file_name().unwrap().to_string_lossy().into_owned())
      .collect()
  }

  #[test]
  fn completes_the_last_component() {
    let dir = tree();
    let root = dir.path().to_string_lossy();
    assert_eq!(
      names(complete(&format!("{root}/do"), Path::new("/")).unwrap()),
      ["Documents", "Downloads"]
    );
    assert_eq!(
      names(complete(&format!("{root}/Documents"), Path::new("/")).unwrap()),
      ["Documents"]
    );
    assert_eq!(
      names(complete(&format!("{root}/.h"), Path::new("/")).unwrap()),
      [".hidden"]
    );
  }

  /// The folders of `tree` that are not packages, which only macOS has.
  fn folders() -> Vec<&'static str> {
    let mut folders = vec!["Documents", "Downloads", "music"];
    if !cfg!(target_os = "macos") {
      folders.push("Safari.app");
    }
    folders
  }

  #[test]
  fn a_folder_typed_with_a_slash_lists_its_folders() {
    let dir = tree();
    assert_eq!(
      names(complete(&format!("{}/", dir.path().to_string_lossy()), Path::new("/")).unwrap()),
      folders()
    );
  }

  #[test]
  fn expands_home_and_ignores_words() {
    let dir = tree();
    assert_eq!(names(complete("~/mu", dir.path()).unwrap()), ["music"]);
    assert_eq!(complete("~", dir.path()).unwrap().len(), folders().len());
    assert!(complete("music", dir.path()).is_none());
  }
}
