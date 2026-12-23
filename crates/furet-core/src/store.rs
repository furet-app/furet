//! What Furet remembers between launches, in one SQLite file: each folder's sort and the
//! default for folders never sorted, the folders visited (for Go to Folder), the open
//! windows and tabs, and Furet Pro's trial days and license. A folder sorted like the default stores nothing, so it follows the default
//! when that changes.

use std::path::{Path, PathBuf};

use rusqlite::{Connection, OptionalExtension, params};

use crate::license::{License, TRIAL_DAYS};
use crate::{Sort, SortDirection, SortKey};

pub use rusqlite::Error;

const SCHEMA_VERSION: i32 = 5;
/// Visited folders kept; the least recent go first.
const MAX_VISITS: i64 = 2000;

/// A folder opened `count` times, last at `last` (seconds since the Unix epoch).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Visit {
  pub path: PathBuf,
  pub count: u32,
  pub last: i64,
}

/// An open window: where it is on screen (opaque to the core), its tabs in order and the
/// selected tab.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionWindow {
  pub frame: String,
  pub tabs: Vec<SessionTab>,
  pub selected: usize,
}

/// A tab's folder, and the folder of its second pane when it shows two (Furet Pro).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionTab {
  pub path: PathBuf,
  pub second: Option<PathBuf>,
}

pub struct Store {
  conn: Connection,
  /// The Downloads folder, normalized: newest first unless sorted otherwise, like Finder.
  downloads: Option<String>,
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
    if version < 2 {
      conn.execute_batch(
        "BEGIN;
         CREATE TABLE visit (
           path TEXT PRIMARY KEY,
           count INTEGER NOT NULL,
           last INTEGER NOT NULL
         ) WITHOUT ROWID;
         CREATE TABLE session_window (
           position INTEGER PRIMARY KEY,
           frame TEXT NOT NULL,
           selected INTEGER NOT NULL
         );
         CREATE TABLE session_tab (
           window INTEGER NOT NULL,
           position INTEGER NOT NULL,
           path TEXT NOT NULL,
           PRIMARY KEY (window, position)
         ) WITHOUT ROWID;
         COMMIT;",
      )?;
    }
    if version < 3 {
      conn.execute_batch(
        "BEGIN;
         CREATE TABLE trial_day (day TEXT PRIMARY KEY) WITHOUT ROWID;
         CREATE TABLE license (
           id INTEGER PRIMARY KEY CHECK (id = 1),
           key TEXT NOT NULL,
           activation TEXT NOT NULL,
           purchased INTEGER NOT NULL,
           validated INTEGER NOT NULL
         );
         COMMIT;",
      )?;
    }
    if version < 4 {
      conn.execute_batch("ALTER TABLE session_tab ADD COLUMN second TEXT;")?;
    }
    if version < 5 {
      conn.execute_batch("CREATE TABLE favorite (position INTEGER PRIMARY KEY, path TEXT NOT NULL);")?;
    }
    conn.pragma_update(None, "user_version", SCHEMA_VERSION)?;
    let downloads = std::env::home_dir().map(|home| normalize(&home.join("Downloads")));
    Ok(Self { conn, downloads })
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

  /// Whether the list shows what each folder holds (Furet Pro).
  pub fn shows_folder_sizes(&self) -> Result<bool, Error> {
    self.flag("folder_sizes")
  }

  pub fn set_shows_folder_sizes(&self, shows: bool) -> Result<(), Error> {
    self.set_flag("folder_sizes", shows)
  }

  /// Whether new windows show the preview of the selection.
  pub fn shows_preview(&self) -> Result<bool, Error> {
    self.flag("preview")
  }

  pub fn set_shows_preview(&self, shows: bool) -> Result<(), Error> {
    self.set_flag("preview", shows)
  }

  /// The list's columns the user hid, by name: Date Added until shown, like Finder.
  pub fn hidden_columns(&self) -> Result<Vec<String>, Error> {
    let stored: Option<String> = self
      .conn
      .query_row("SELECT value FROM setting WHERE name = 'hidden_columns'", [], |row| {
        row.get(0)
      })
      .optional()?;
    let stored = stored.unwrap_or_else(|| "added".into());
    Ok(stored.split(',').filter(|c| !c.is_empty()).map(String::from).collect())
  }

  pub fn set_hidden_columns(&self, columns: &[String]) -> Result<(), Error> {
    self.conn.execute(
      "INSERT INTO setting (name, value) VALUES ('hidden_columns', ?1)
       ON CONFLICT (name) DO UPDATE SET value = excluded.value",
      [columns.join(",")],
    )?;
    Ok(())
  }

  fn flag(&self, name: &str) -> Result<bool, Error> {
    let stored: Option<String> = self
      .conn
      .query_row("SELECT value FROM setting WHERE name = ?1", [name], |row| row.get(0))
      .optional()?;
    Ok(stored.as_deref() == Some("1"))
  }

  fn set_flag(&self, name: &str, on: bool) -> Result<(), Error> {
    self.conn.execute(
      "INSERT INTO setting (name, value) VALUES (?1, ?2)
       ON CONFLICT (name) DO UPDATE SET value = excluded.value",
      [name, if on { "1" } else { "0" }],
    )?;
    Ok(())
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
      "DELETE FROM folder_sort WHERE key = ?1 AND ascending = ?2 AND path IS NOT ?3",
      params![key, ascending, self.downloads],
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
      None => self.unsorted(dir),
    }
  }

  /// What a folder nobody sorted shows.
  fn unsorted(&self, dir: &Path) -> Result<Sort, Error> {
    if self.downloads.as_deref() == Some(normalize(dir).as_str()) {
      let key = if cfg!(target_os = "macos") {
        SortKey::Added
      } else {
        SortKey::Modified
      };
      Ok(Sort::by(key, false))
    } else {
      self.default_sort()
    }
  }

  pub fn set_folder_sort(&self, dir: &Path, sort: Sort) -> Result<(), Error> {
    let path = normalize(dir);
    if sort == self.unsorted(dir)? {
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

  /// Counts one more visit of `dir` at `now`.
  pub fn record_visit(&self, dir: &Path, now: i64) -> Result<(), Error> {
    self.conn.execute(
      "INSERT INTO visit (path, count, last) VALUES (?1, 1, ?2)
       ON CONFLICT (path) DO UPDATE SET count = count + 1, last = excluded.last",
      params![normalize(dir), now],
    )?;
    self.conn.execute(
      "DELETE FROM visit WHERE path IN (
         SELECT path FROM visit ORDER BY last LIMIT max(0, (SELECT count(*) FROM visit) - ?1)
       )",
      [MAX_VISITS],
    )?;
    Ok(())
  }

  pub fn visits(&self) -> Result<Vec<Visit>, Error> {
    let mut statement = self.conn.prepare_cached("SELECT path, count, last FROM visit")?;
    let rows = statement.query_map([], |row| {
      Ok(Visit {
        path: PathBuf::from(row.get::<_, String>(0)?),
        count: row.get(1)?,
        last: row.get(2)?,
      })
    })?;
    rows.collect()
  }

  /// A visited folder that is gone.
  pub fn forget_visit(&self, dir: &Path) -> Result<(), Error> {
    self
      .conn
      .execute("DELETE FROM visit WHERE path = ?1", [normalize(dir)])?;
    Ok(())
  }

  /// The windows saved last, frontmost first.
  pub fn session(&self) -> Result<Vec<SessionWindow>, Error> {
    let mut windows = self
      .conn
      .prepare_cached("SELECT position, frame, selected FROM session_window ORDER BY position")?;
    let mut tabs = self
      .conn
      .prepare_cached("SELECT path, second FROM session_tab WHERE window = ?1 ORDER BY position")?;
    let rows: Vec<(i64, String, i64)> = windows
      .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?
      .collect::<Result<_, _>>()?;
    let mut session = Vec::with_capacity(rows.len());
    for (position, frame, selected) in rows {
      let tabs: Vec<SessionTab> = tabs
        .query_map([position], |row| {
          Ok(SessionTab {
            path: PathBuf::from(row.get::<_, String>(0)?),
            second: row.get::<_, Option<String>>(1)?.map(PathBuf::from),
          })
        })?
        .collect::<Result<_, _>>()?;
      if tabs.is_empty() {
        continue;
      }
      let selected = (selected.max(0) as usize).min(tabs.len() - 1);
      session.push(SessionWindow { frame, tabs, selected });
    }
    Ok(session)
  }

  /// Replaces the saved windows, frontmost first.
  /// The sidebar's favorites in order, `None` until they are first changed: the UI shows its defaults.
  pub fn favorites(&self) -> Result<Option<Vec<PathBuf>>, Error> {
    if !self.flag("favorites")? {
      return Ok(None);
    }
    let mut query = self
      .conn
      .prepare_cached("SELECT path FROM favorite ORDER BY position")?;
    let paths = query
      .query_map([], |row| Ok(PathBuf::from(row.get::<_, String>(0)?)))?
      .collect::<Result<_, _>>()?;
    Ok(Some(paths))
  }

  pub fn set_favorites(&self, paths: &[PathBuf]) -> Result<(), Error> {
    let transaction = self.conn.unchecked_transaction()?;
    transaction.execute("DELETE FROM favorite", [])?;
    for (position, path) in paths.iter().enumerate() {
      transaction.execute(
        "INSERT INTO favorite (position, path) VALUES (?1, ?2)",
        params![position as i64, path.to_string_lossy()],
      )?;
    }
    self.set_flag("favorites", true)?;
    transaction.commit()?;
    Ok(())
  }

  pub fn save_session(&self, windows: &[SessionWindow]) -> Result<(), Error> {
    let transaction = self.conn.unchecked_transaction()?;
    transaction.execute("DELETE FROM session_tab", [])?;
    transaction.execute("DELETE FROM session_window", [])?;
    for (position, window) in windows.iter().enumerate() {
      transaction.execute(
        "INSERT INTO session_window (position, frame, selected) VALUES (?1, ?2, ?3)",
        params![position as i64, window.frame, window.selected as i64],
      )?;
      for (index, tab) in window.tabs.iter().enumerate() {
        transaction.execute(
          "INSERT INTO session_tab (window, position, path, second) VALUES (?1, ?2, ?3, ?4)",
          params![
            position as i64,
            index as i64,
            normalize(&tab.path),
            tab.second.as_deref().map(normalize)
          ],
        )?;
      }
    }
    transaction.commit()
  }
}

impl Store {
  /// Days of use since the trial started, `today` included once it was recorded.
  pub fn trial_days(&self) -> Result<u32, Error> {
    self
      .conn
      .query_row("SELECT count(*) FROM trial_day", [], |row| row.get(0))
  }

  /// Starts the trial on `today`, a local date such as "2026-12-17"; nothing if it started.
  pub fn start_trial(&self, today: &str) -> Result<(), Error> {
    if self.trial_days()? == 0 {
      self.conn.execute("INSERT INTO trial_day (day) VALUES (?1)", [today])?;
    }
    Ok(())
  }

  /// Counts `today` as a day of use while the trial runs.
  pub fn record_use(&self, today: &str) -> Result<(), Error> {
    let days = self.trial_days()?;
    if days > 0 && days <= TRIAL_DAYS {
      self
        .conn
        .execute("INSERT OR IGNORE INTO trial_day (day) VALUES (?1)", [today])?;
    }
    Ok(())
  }

  pub fn license(&self) -> Result<Option<License>, Error> {
    self
      .conn
      .query_row(
        "SELECT key, activation, purchased, validated FROM license WHERE id = 1",
        [],
        |row| {
          Ok(License {
            key: row.get(0)?,
            activation: row.get(1)?,
            purchased: row.get(2)?,
            validated: row.get(3)?,
          })
        },
      )
      .optional()
  }

  /// Replaces the license, or forgets it (deactivated, refunded).
  pub fn set_license(&self, license: Option<&License>) -> Result<(), Error> {
    self.conn.execute("DELETE FROM license", [])?;
    if let Some(license) = license {
      self.conn.execute(
        "INSERT INTO license (id, key, activation, purchased, validated) VALUES (1, ?1, ?2, ?3, ?4)",
        params![license.key, license.activation, license.purchased, license.validated],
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
    SortKey::Added => "added",
    SortKey::Kind => "kind",
  };
  (key, sort.direction == SortDirection::Ascending)
}

fn sort(key: &str, ascending: bool) -> Option<Sort> {
  let key = match key {
    "name" => SortKey::Name,
    "size" => SortKey::Size,
    "modified" => SortKey::Modified,
    "added" => SortKey::Added,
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

  #[test]
  fn counts_each_day_of_use_once_while_the_trial_runs() {
    let store = Store::in_memory().unwrap();
    store.record_use("2026-12-17").unwrap();
    assert_eq!(store.trial_days().unwrap(), 0);
    store.start_trial("2026-12-17").unwrap();
    store.start_trial("2026-12-18").unwrap();
    store.record_use("2026-12-17").unwrap();
    store.record_use("2026-12-20").unwrap();
    assert_eq!(store.trial_days().unwrap(), 2);
    for day in 1..=20 {
      store.record_use(&format!("2027-01-{day:02}")).unwrap();
    }
    assert_eq!(store.trial_days().unwrap(), TRIAL_DAYS + 1);
  }

  #[test]
  fn remembers_whether_folder_sizes_show() {
    let store = Store::in_memory().unwrap();
    assert!(!store.shows_folder_sizes().unwrap());
    store.set_shows_folder_sizes(true).unwrap();
    assert!(store.shows_folder_sizes().unwrap());
    store.set_shows_folder_sizes(false).unwrap();
    assert!(!store.shows_folder_sizes().unwrap());
    store.set_shows_preview(true).unwrap();
    assert!(store.shows_preview().unwrap());
    assert!(!store.shows_folder_sizes().unwrap());
  }

  #[test]
  fn keeps_one_license() {
    let store = Store::in_memory().unwrap();
    assert_eq!(store.license().unwrap(), None);
    let license = License {
      key: "FURET-1".into(),
      activation: "a".into(),
      purchased: 10,
      validated: 20,
    };
    store.set_license(Some(&license)).unwrap();
    store.set_license(Some(&license)).unwrap();
    assert_eq!(store.license().unwrap(), Some(license));
    store.set_license(None).unwrap();
    assert_eq!(store.license().unwrap(), None);
  }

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
  fn favorites_follow_the_defaults_until_changed() {
    let store = Store::in_memory().unwrap();
    assert_eq!(store.favorites().unwrap(), None);
    let paths = [PathBuf::from("/b"), PathBuf::from("/a b")];
    store.set_favorites(&paths).unwrap();
    assert_eq!(store.favorites().unwrap(), Some(paths.to_vec()));
    store.set_favorites(&[]).unwrap();
    assert_eq!(store.favorites().unwrap(), Some(vec![]));
  }

  #[test]
  fn remembers_hidden_columns() {
    let store = Store::in_memory().unwrap();
    assert_eq!(store.hidden_columns().unwrap(), ["added"]);
    store.set_hidden_columns(&[]).unwrap();
    assert!(store.hidden_columns().unwrap().is_empty());
    store.set_hidden_columns(&["kind".into(), "size".into()]).unwrap();
    assert_eq!(store.hidden_columns().unwrap(), ["kind", "size"]);
  }

  #[test]
  fn downloads_shows_the_newest_first_until_sorted() {
    let store = Store::in_memory().unwrap();
    let downloads = std::env::home_dir().unwrap().join("Downloads");
    let newest = if cfg!(target_os = "macos") {
      SortKey::Added
    } else {
      SortKey::Modified
    };
    assert_eq!(store.folder_sort(&downloads).unwrap(), by(newest, false));

    store.set_folder_sort(&downloads, Sort::default()).unwrap();
    store.set_default_sort(Sort::default()).unwrap();
    assert_eq!(store.folder_sort(&downloads).unwrap(), Sort::default());

    store.set_folder_sort(&downloads, by(newest, false)).unwrap();
    store.set_default_sort(by(SortKey::Size, false)).unwrap();
    assert_eq!(store.folder_sort(&downloads).unwrap(), by(newest, false));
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
  fn counts_visits_and_forgets_on_request() {
    let store = Store::in_memory().unwrap();
    store.record_visit(Path::new("/a/"), 10).unwrap();
    store.record_visit(Path::new("/a"), 20).unwrap();
    store.record_visit(Path::new("/b"), 15).unwrap();

    let mut visits = store.visits().unwrap();
    visits.sort_by(|x, y| x.path.cmp(&y.path));
    assert_eq!(
      visits,
      [
        Visit {
          path: "/a".into(),
          count: 2,
          last: 20
        },
        Visit {
          path: "/b".into(),
          count: 1,
          last: 15
        },
      ]
    );

    store.forget_visit(Path::new("/a")).unwrap();
    assert_eq!(store.visits().unwrap().len(), 1);
  }

  #[test]
  fn keeps_the_most_recent_visits() {
    let store = Store::in_memory().unwrap();
    for i in 0..MAX_VISITS + 5 {
      store.record_visit(Path::new(&format!("/{i}")), i).unwrap();
    }
    let visits = store.visits().unwrap();
    assert_eq!(visits.len() as i64, MAX_VISITS);
    assert!(visits.iter().all(|visit| visit.last >= 5));
  }

  #[test]
  fn saves_windows_and_tabs_in_order() {
    let store = Store::in_memory().unwrap();
    let session = vec![
      SessionWindow {
        frame: "front".into(),
        tabs: vec![
          SessionTab {
            path: "/b".into(),
            second: Some("/d".into()),
          },
          SessionTab {
            path: "/a".into(),
            second: None,
          },
        ],
        selected: 1,
      },
      SessionWindow {
        frame: "back".into(),
        tabs: vec![SessionTab {
          path: "/c".into(),
          second: None,
        }],
        selected: 0,
      },
    ];
    store.save_session(&session).unwrap();
    assert_eq!(store.session().unwrap(), session);

    store.save_session(&session[1..]).unwrap();
    assert_eq!(store.session().unwrap(), &session[1..]);
    store.save_session(&[]).unwrap();
    assert!(store.session().unwrap().is_empty());
  }

  #[test]
  fn upgrades_a_first_version_store() {
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("state.sqlite");
    {
      let conn = Connection::open(&file).unwrap();
      conn
        .execute_batch(
          "CREATE TABLE folder_sort (path TEXT PRIMARY KEY, key TEXT NOT NULL, ascending INTEGER NOT NULL) WITHOUT ROWID;
           CREATE TABLE setting (name TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
           INSERT INTO folder_sort VALUES ('/a', 'size', 0);
           PRAGMA user_version = 1;",
        )
        .unwrap();
    }
    let store = Store::open(&file).unwrap();
    assert_eq!(store.folder_sort(Path::new("/a")).unwrap(), by(SortKey::Size, false));
    store.record_visit(Path::new("/a"), 1).unwrap();
    assert_eq!(store.visits().unwrap().len(), 1);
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
