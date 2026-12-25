//! macOS reads a folder's entries and their dates added through getattrlist(2): one call per
//! batch of entries instead of a stat per entry, and the date added, which stat doesn't give.

use std::ffi::{CString, OsString, c_char, c_int, c_uint, c_void};
use std::fs::{self, File};
use std::os::fd::AsRawFd;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::time::{Duration, SystemTime};

use crate::{Entry, EntryKind, ListOptions, extension};

#[repr(C)]
struct AttrList {
  bitmap_count: u16,
  reserved: u16,
  common: u32,
  volume: u32,
  dir: u32,
  file: u32,
  fork: u32,
}

impl AttrList {
  fn new(common: u32, dir: u32, file: u32) -> Self {
    Self {
      bitmap_count: 5,
      reserved: 0,
      common,
      volume: 0,
      dir,
      file,
      fork: 0,
    }
  }
}

unsafe extern "C" {
  fn getattrlist(path: *const c_char, list: *mut c_void, buf: *mut c_void, size: usize, options: c_uint) -> c_int;
  fn getattrlistbulk(fd: c_int, list: *mut c_void, buf: *mut c_void, size: usize, options: u64) -> c_int;
}

const ATTR_CMN_NAME: u32 = 0x0000_0001;
const ATTR_CMN_OBJTYPE: u32 = 0x0000_0008;
const ATTR_CMN_MODTIME: u32 = 0x0000_0400;
const ATTR_CMN_FNDRINFO: u32 = 0x0000_4000;
const ATTR_CMN_ADDEDTIME: u32 = 0x1000_0000;
const ATTR_CMN_ERROR: u32 = 0x2000_0000;
const ATTR_CMN_RETURNED_ATTRS: u32 = 0x8000_0000;
const ATTR_DIR_MOUNTSTATUS: u32 = 0x0000_0004;
const DIR_MNTSTATUS_MNTPOINT: u32 = 0x0000_0001;
const ATTR_FILE_DATALENGTH: u32 = 0x0000_0200;
const FSOPT_NOFOLLOW: c_uint = 1;
const VDIR: u32 = 2;
const VLNK: u32 = 5;

/// `read_dir` on macOS. `None` when it fails, or in a folder holding firmlinks (/Applications,
/// /Users...), which it would read as the system volume's empty folders: the caller lists with stat.
pub(crate) fn read_dir(path: &Path, options: ListOptions) -> Option<Vec<Entry>> {
  static FIRMLINKED: OnceLock<Vec<PathBuf>> = OnceLock::new();
  let firmlinked = FIRMLINKED.get_or_init(|| {
    let list = fs::read_to_string("/usr/share/firmlinks").unwrap_or_default();
    let links = list.lines().filter_map(|line| line.split('\t').next());
    links
      .filter_map(|link| Some(Path::new(link).parent()?.to_path_buf()))
      .collect()
  });
  if firmlinked.iter().any(|dir| dir == path) {
    return None;
  }
  let dir = File::open(path).ok()?;
  let mut list = AttrList::new(
    ATTR_CMN_RETURNED_ATTRS
      | ATTR_CMN_NAME
      | ATTR_CMN_ERROR
      | ATTR_CMN_OBJTYPE
      | ATTR_CMN_MODTIME
      | ATTR_CMN_FNDRINFO
      | ATTR_CMN_ADDEDTIME,
    ATTR_DIR_MOUNTSTATUS,
    ATTR_FILE_DATALENGTH,
  );
  let mut buf = vec![0u8; 256 * 1024];
  let mut entries = Vec::new();
  loop {
    let count = unsafe {
      getattrlistbulk(
        dir.as_raw_fd(),
        (&raw mut list).cast(),
        buf.as_mut_ptr().cast(),
        buf.len(),
        0,
      )
    };
    if count < 0 {
      return None;
    }
    if count == 0 {
      return Some(entries);
    }
    let mut at = 0;
    for _ in 0..count {
      let length = u32_at(&buf, at) as usize;
      let record = &buf[at..at + length];
      at += length;
      let Some(attrs) = parse(record) else { continue };
      let Some(name) = attrs.name.as_ref().map(|name| name.to_string_lossy().into_owned()) else {
        continue;
      };
      if !options.show_hidden && name.starts_with('.') {
        continue;
      }
      let path = path.join(&name);
      // The bulk read gives the folder a volume is mounted on, Finder shows the volume.
      let entry = if attrs.mount_point {
        crate::entry_at(&path).ok()
      } else {
        Some(entry(path, name, attrs))
      };
      entries.extend(entry);
    }
  }
}

/// One item read in one call: `entry_at` on macOS. `None` when it fails: the caller reads it with stat.
pub(crate) fn entry_at(path: &Path) -> Option<Entry> {
  let c_path = CString::new(path.as_os_str().as_bytes()).ok()?;
  let mut list = AttrList::new(
    ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_FNDRINFO | ATTR_CMN_ADDEDTIME,
    0,
    ATTR_FILE_DATALENGTH,
  );
  // The length, the returned attributes, the type, a timespec, the Finder info, a timespec, the size.
  let mut buf = [0u8; 4 + 20 + 4 + 16 + 32 + 16 + 8];
  let read = unsafe {
    getattrlist(
      c_path.as_ptr(),
      (&raw mut list).cast(),
      buf.as_mut_ptr().cast(),
      buf.len(),
      FSOPT_NOFOLLOW,
    )
  };
  if read != 0 {
    return None;
  }
  Some(entry(path.to_path_buf(), crate::file_name(path), parse(&buf)?))
}

/// What getattrlist read of one item.
struct Attrs {
  name: Option<OsString>,
  kind: EntryKind,
  modified: Option<SystemTime>,
  added: Option<SystemTime>,
  size: u64,
  mount_point: bool,
  /// The Finder color of the item's last colored tag, 0 without one.
  label: u8,
}

/// One item's record: its fields follow in the order of their bits, those not returned left out.
/// `None` when the item could not be read.
fn parse(record: &[u8]) -> Option<Attrs> {
  let common = u32_at(record, 4);
  let dir = u32_at(record, 12);
  let file = u32_at(record, 16);
  let mut at = 24;
  if common & ATTR_CMN_ERROR != 0 {
    if u32_at(record, at) != 0 {
      return None;
    }
    at += 4;
  }
  let mut name = None;
  if common & ATTR_CMN_NAME != 0 {
    let offset = i32::from_ne_bytes(record[at..at + 4].try_into().unwrap());
    let length = u32_at(record, at + 4) as usize;
    let start = usize::try_from(at as isize + offset as isize).ok()?;
    // The length counts the trailing NUL.
    name = Some(OsString::from_vec(
      record.get(start..start + length.saturating_sub(1))?.to_vec(),
    ));
    at += 8;
  }
  let mut kind = EntryKind::File;
  if common & ATTR_CMN_OBJTYPE != 0 {
    kind = match u32_at(record, at) {
      VDIR => EntryKind::Dir,
      VLNK => EntryKind::Symlink,
      _ => EntryKind::File,
    };
    at += 4;
  }
  let mut modified = None;
  if common & ATTR_CMN_MODTIME != 0 {
    modified = time_at(record, at);
    at += 16;
  }
  let mut label = 0;
  if common & ATTR_CMN_FNDRINFO != 0 {
    // Big-endian Finder flags, 8 bytes in, for files and folders alike.
    label = (record[at + 9] >> 1) & 0b111;
    at += 32;
  }
  let mut added = None;
  if common & ATTR_CMN_ADDEDTIME != 0 {
    added = time_at(record, at);
    at += 16;
  }
  let mut mount_point = false;
  if dir & ATTR_DIR_MOUNTSTATUS != 0 {
    mount_point = u32_at(record, at) & DIR_MNTSTATUS_MNTPOINT != 0;
    at += 4;
  }
  let mut size = 0;
  if file & ATTR_FILE_DATALENGTH != 0 && kind != EntryKind::Dir {
    size = u64::from_ne_bytes(record[at..at + 8].try_into().unwrap());
  }
  Some(Attrs {
    name,
    kind,
    modified,
    added,
    size,
    mount_point,
    label,
  })
}

/// Links show their target's size and date, like the stat listing does.
fn entry(path: PathBuf, name: String, attrs: Attrs) -> Entry {
  let (mut size, mut modified) = (attrs.size, attrs.modified);
  if attrs.kind == EntryKind::Symlink
    && let Ok(target) = fs::metadata(&path)
  {
    size = if target.is_dir() { 0 } else { target.len() };
    modified = target.modified().ok();
  }
  Entry {
    extension: extension(&name),
    // Finder notes a color only for items with a colored tag: the others are never read.
    tag_colors: if attrs.label == 0 {
      Vec::new()
    } else {
      crate::tags::colors(&path)
    },
    name,
    path,
    kind: attrs.kind,
    size,
    modified,
    added: attrs.added,
  }
}

/// The item's own date added, not its target's: what Finder shows for a link.
pub(crate) fn added(path: &Path) -> Option<SystemTime> {
  let path = CString::new(path.as_os_str().as_bytes()).ok()?;
  let mut list = AttrList::new(ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ADDEDTIME, 0, 0);
  // The length, the returned attributes, then a timespec.
  let mut buf = [0u8; 4 + 20 + 16];
  let read = unsafe {
    getattrlist(
      path.as_ptr(),
      (&raw mut list).cast(),
      buf.as_mut_ptr().cast(),
      buf.len(),
      FSOPT_NOFOLLOW,
    )
  };
  if read != 0 || u32_at(&buf, 4) & ATTR_CMN_ADDEDTIME == 0 {
    return None;
  }
  time_at(&buf, 24)
}

fn u32_at(buf: &[u8], at: usize) -> u32 {
  u32::from_ne_bytes(buf[at..at + 4].try_into().unwrap())
}

fn time_at(buf: &[u8], at: usize) -> Option<SystemTime> {
  let secs = i64::from_ne_bytes(buf[at..at + 8].try_into().unwrap());
  let nanos = i64::from_ne_bytes(buf[at + 8..at + 16].try_into().unwrap());
  let since = Duration::new(u64::try_from(secs).ok()?, u32::try_from(nanos).ok()?);
  SystemTime::UNIX_EPOCH.checked_add(since)
}
