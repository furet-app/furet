//! What Furet remembers between launches, in one SQLite file: each folder's sort and the
//! default for folders never sorted. A folder sorted like the default stores nothing, so it
//! follows the default when that changes.

use std::path::Path;

use rusqlite::{Connection, OptionalExtension, params};

use crate::{Sort, SortDirection, SortKey};

pub use rusqlite::Error;

const SCHEMA_VERSION: i32 = 1;

pub struct Store {
  conn: Connection,
}

impl Store {
  /// Opens or creates the store at `path`; its folder must exist.
  pub fn open(path: &Path) -> Result<Self, Error> {
    let conn = Connection::open(path)?;
    conn.pragma_update(None, "journal_mode", "wal")?;
    conn.pragma_update(None, "synchronous", "normal")?;
    Self::with(conn)
  }

  /// A store that forgets everything on close: tests and benchmarks.
  pub fn in_memory() -> Result<Self, Error> {
    Self::with(Connection::open_in_memory()?)
  }

  fn with(conn: Connection) -> Result<Self, Error> {
    conn.busy_timeout(std::time::Duration::from_secs(2))?;
    let version: i32 = conn.pragma_query_value(None, "user_version", |row| row.get(0))?;
    if version < 1 {
      conn.execute_batch(
        "BEGIN;
         CREATE TABLE folder_sort (
           path TEXT PRIMARY KEY,
           key TEXT NOT NULL,
           ascending INTEGER NOT NULL
         ) WITHOUT ROWID;
         CREATE TABLE setting (
           name TEXT PRIMARY KEY,
           value TEXT NOT NULL
         ) WITHOUT ROWID;
         COMMIT;",
      )?;
    }
    conn.pragma_update(None, "user_version", SCHEMA_VERSION)?;
    Ok(Self { conn })
  }

  pub fn default_sort(&self) -> Result<Sort, Error> {
    let stored: Option<String> = self
      .conn
      .query_row("SELECT value FROM setting WHERE name = 'default_sort'", [], |row| {
        row.get(0)
      })
      .optional()?;
    Ok(stored.and_then(|value| decode(&value)).unwrap_or_default())
  }

  /// Folders that stored this same sort now follow the default.
  pub fn set_default_sort(&self, sort: Sort) -> Result<(), Error> {
    let (key, ascending) = columns(sort);
    self.conn.execute(
      "INSERT INTO setting (name, value) VALUES ('default_sort', ?1)
       ON CONFLICT (name) DO UPDATE SET value = excluded.value",
      [encode(sort)],
    )?;
    self.conn.execute(
      "DELETE FROM folder_sort WHERE key = ?1 AND ascending = ?2",
      params![key, ascending],
    )?;
    Ok(())
  }

  /// The folder's own sort, or the default.
  pub fn folder_sort(&self, dir: &Path) -> Result<Sort, Error> {
    let stored = self
      .conn
      .query_row(
        "SELECT key, ascending FROM folder_sort WHERE path = ?1",
        [normalize(dir)],
        |row| Ok((row.get::<_, String>(0)?, row.get::<_, bool>(1)?)),
      )
      .optional()?;
    match stored.and_then(|(key, ascending)| sort(&key, ascending)) {
      Some(sort) => Ok(sort),
      None => self.default_sort(),
    }
  }

  pub fn set_folder_sort(&self, dir: &Path, sort: Sort) -> Result<(), Error> {
    let path = normalize(dir);
    if sort == self.default_sort()? {
      self.conn.execute("DELETE FROM folder_sort WHERE path = ?1", [path])?;
    } else {
      let (key, ascending) = columns(sort);
      self.conn.execute(
        "INSERT INTO folder_sort (path, key, ascending) VALUES (?1, ?2, ?3)
         ON CONFLICT (path) DO UPDATE SET key = excluded.key, ascending = excluded.ascending",
        params![path, key, ascending],
      )?;
    }
    Ok(())
  }
}

/// "/a/b/" and "/a/b" are one folder.
fn normalize(dir: &Path) -> String {
  let path = dir.to_string_lossy();
  let trimmed = path.trim_end_matches('/');
  if trimmed.is_empty() { "/".into() } else { trimmed.into() }
}

fn columns(sort: Sort) -> (&'static str, bool) {
  let key = match sort.key {
    SortKey::Name => "name",
    SortKey::Size => "size",
    SortKey::Modified => "modified",
    SortKey::Kind => "kind",
  };
  (key, sort.direction == SortDirection::Ascending)
}

fn sort(key: &str, ascending: bool) -> Option<Sort> {
  let key = match key {
    "name" => SortKey::Name,
    "size" => SortKey::Size,
    "modified" => SortKey::Modified,
    "kind" => SortKey::Kind,
    _ => return None,
  };
  Some(Sort::by(key, ascending))
}

fn encode(sort: Sort) -> String {
  let (key, ascending) = columns(sort);
  format!("{key} {}", if ascending { "ascending" } else { "descending" })
}

fn decode(value: &str) -> Option<Sort> {
  let (key, direction) = value.split_once(' ')?;
  sort(key, direction == "ascending")
}

#[cfg(test)]
mod tests {
  use super::*;

  fn by(key: SortKey, ascending: bool) -> Sort {
    Sort::by(key, ascending)
  }

  #[test]
  fn folders_keep_their_own_sort() {
    let store = Store::in_memory().unwrap();
    assert_eq!(store.folder_sort(Path::new("/a")).unwrap(), Sort::default());

    store
      .set_folder_sort(Path::new("/a/"), by(SortKey::Size, false))
      .unwrap();
    assert_eq!(store.folder_sort(Path::new("/a")).unwrap(), by(SortKey::Size, false));
    assert_eq!(store.folder_sort(Path::new("/b")).unwrap(), Sort::default());
  }

  #[test]
  fn a_folder_sorted_like_the_default_follows_it() {
    let store = Store::in_memory().unwrap();
    store.set_folder_sort(Path::new("/a"), by(SortKey::Kind, true)).unwrap();
    store.set_folder_sort(Path::new("/a"), Sort::default()).unwrap();

    store.set_default_sort(by(SortKey::Modified, false)).unwrap();

    assert_eq!(
      store.folder_sort(Path::new("/a")).unwrap(),
      by(SortKey::Modified, false)
    );
  }

  #[test]
  fn a_new_default_absorbs_folders_that_stored_it() {
    let store = Store::in_memory().unwrap();
    store
      .set_folder_sort(Path::new("/a"), by(SortKey::Size, false))
      .unwrap();
    store.set_folder_sort(Path::new("/b"), by(SortKey::Kind, true)).unwrap();
    store.set_default_sort(by(SortKey::Size, false)).unwrap();

    store.set_default_sort(Sort::default()).unwrap();

    assert_eq!(store.folder_sort(Path::new("/a")).unwrap(), Sort::default());
    assert_eq!(store.folder_sort(Path::new("/b")).unwrap(), by(SortKey::Kind, true));
  }

  #[test]
  fn survives_a_reopen() {
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("state.sqlite");
    {
      let store = Store::open(&file).unwrap();
      store.set_default_sort(by(SortKey::Kind, true)).unwrap();
      store
        .set_folder_sort(Path::new("/"), by(SortKey::Modified, false))
        .unwrap();
    }
    let store = Store::open(&file).unwrap();
    assert_eq!(store.default_sort().unwrap(), by(SortKey::Kind, true));
    assert_eq!(store.folder_sort(Path::new("/")).unwrap(), by(SortKey::Modified, false));
  }
}
