//! Finder tags, which macOS keeps in an extended attribute: a binary property list of strings,
//! each "name\ncolor" with the color a Finder label number, 1 (gray) to 7 (orange).

use std::ffi::{CString, c_char, c_int, c_void};
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

unsafe extern "C" {
  fn getxattr(
    path: *const c_char,
    name: *const c_char,
    value: *mut c_void,
    size: usize,
    position: u32,
    options: c_int,
  ) -> isize;
}

const XATTR_NOFOLLOW: c_int = 1;
const NAME: &std::ffi::CStr = c"com.apple.metadata:_kMDItemUserTags";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Tag {
  pub name: String,
  /// The Finder label number, 0 for a tag without a color.
  pub color: u8,
}

/// The item's tags, in their order; none when it has none or they can't be read.
pub fn read(path: &Path) -> Vec<Tag> {
  let Ok(path) = CString::new(path.as_os_str().as_bytes()) else {
    return Vec::new();
  };
  let mut buf = vec![0u8; 1024];
  loop {
    // SAFETY: `buf` holds `buf.len()` bytes and both strings end with a NUL.
    let read = unsafe {
      getxattr(
        path.as_ptr(),
        NAME.as_ptr(),
        buf.as_mut_ptr().cast(),
        buf.len(),
        0,
        XATTR_NOFOLLOW,
      )
    };
    match usize::try_from(read) {
      Ok(read) => return parse(&buf[..read]).unwrap_or_default(),
      // Too small: ask for the size, then read again.
      Err(_) if std::io::Error::last_os_error().raw_os_error() == Some(34) && buf.len() < 1 << 20 => {
        // SAFETY: a null buffer asks for the attribute's size.
        let size = unsafe { getxattr(path.as_ptr(), NAME.as_ptr(), std::ptr::null_mut(), 0, 0, XATTR_NOFOLLOW) };
        let Ok(size) = usize::try_from(size) else {
          return Vec::new();
        };
        buf.resize(size.max(buf.len() * 2), 0);
      }
      Err(_) => return Vec::new(),
    }
  }
}

/// The colors of the item's colored tags, in their order, each once.
pub(crate) fn colors(path: &Path) -> Vec<u8> {
  let mut colors = Vec::new();
  for tag in read(path) {
    if tag.color != 0 && !colors.contains(&tag.color) {
      colors.push(tag.color);
    }
  }
  colors
}

/// The tags of a binary property list holding an array of strings; `None` for anything else.
fn parse(data: &[u8]) -> Option<Vec<Tag>> {
  let plist = Plist::new(data)?;
  let top = plist.object(plist.top)?;
  let (marker, count, at) = plist.header(top)?;
  if marker != 0xA {
    return None;
  }
  (0..count)
    .map(|index| {
      let reference = plist.uint(at + index * plist.ref_size, plist.ref_size)?;
      let text = plist.string(plist.object(reference)?)?;
      let (name, color) = match text.rsplit_once('\n') {
        Some((name, color)) => (name, color.parse::<u8>().ok().filter(|color| *color <= 7).unwrap_or(0)),
        None => (text.as_str(), 0),
      };
      Some(Tag {
        name: name.to_owned(),
        color,
      })
    })
    .collect()
}

/// A bplist00: its objects are found through an offset table that its trailer points to.
struct Plist<'a> {
  data: &'a [u8],
  offset_size: usize,
  ref_size: usize,
  count: usize,
  top: usize,
  table: usize,
}

impl<'a> Plist<'a> {
  fn new(data: &'a [u8]) -> Option<Self> {
    if !data.starts_with(b"bplist00") || data.len() < 8 + 32 {
      return None;
    }
    let trailer = data.len() - 32;
    let plist = Self {
      data,
      offset_size: data[trailer + 6] as usize,
      ref_size: data[trailer + 7] as usize,
      count: 0,
      top: 0,
      table: 0,
    };
    Some(Self {
      count: plist.uint(trailer + 8, 8)?,
      top: plist.uint(trailer + 16, 8)?,
      table: plist.uint(trailer + 24, 8)?,
      ..plist
    })
  }

  /// A big-endian unsigned integer of `size` bytes at `at`.
  fn uint(&self, at: usize, size: usize) -> Option<usize> {
    if size == 0 || size > 8 {
      return None;
    }
    let bytes = self.data.get(at..at.checked_add(size)?)?;
    usize::try_from(bytes.iter().fold(0u64, |value, byte| value << 8 | u64::from(*byte))).ok()
  }

  /// Where object `index` starts.
  fn object(&self, index: usize) -> Option<usize> {
    if index >= self.count {
      return None;
    }
    self.uint(self.table + index * self.offset_size, self.offset_size)
  }

  /// An object's type, its length, and where its content starts.
  fn header(&self, at: usize) -> Option<(u8, usize, usize)> {
    let marker = *self.data.get(at)?;
    let (kind, length) = (marker >> 4, (marker & 0xF) as usize);
    if length != 0xF {
      return Some((kind, length, at + 1));
    }
    // A longer length follows as an integer object: 0x1n, then 2^n bytes.
    let int = *self.data.get(at + 1)?;
    if int >> 4 != 1 {
      return None;
    }
    let size = 1 << (int & 0xF);
    Some((kind, self.uint(at + 2, size)?, at + 2 + size))
  }

  fn string(&self, at: usize) -> Option<String> {
    match self.header(at)? {
      (0x5, length, at) => Some(String::from_utf8_lossy(self.data.get(at..at + length)?).into_owned()),
      (0x6, length, at) => {
        let units = self.data.get(at..at + length * 2)?;
        let units = units.as_chunks::<2>().0.iter().map(|unit| u16::from_be_bytes(*unit));
        Some(char::decode_utf16(units).map(|c| c.unwrap_or('\u{FFFD}')).collect())
      }
      _ => None,
    }
  }
}

#[cfg(test)]
mod tests {
  use super::*;
  use std::process::Command;

  /// Writes the attribute as Finder does: an XML list turned binary by plutil.
  fn tag(path: &Path, tags: &[&str]) {
    let strings: String = tags.iter().map(|tag| format!("<string>{tag}</string>")).collect();
    let plist = path.with_extension("plist");
    std::fs::write(
      &plist,
      format!(r#"<?xml version="1.0"?><plist version="1.0"><array>{strings}</array></plist>"#),
    )
    .unwrap();
    let run = |command: &mut Command| assert!(command.status().unwrap().success());
    run(Command::new("plutil").args(["-convert", "binary1"]).arg(&plist));
    let hex: String = std::fs::read(&plist)
      .unwrap()
      .iter()
      .map(|byte| format!("{byte:02x}"))
      .collect();
    run(
      Command::new("xattr")
        .args(["-wx", "com.apple.metadata:_kMDItemUserTags", &hex])
        .arg(path),
    );
    std::fs::remove_file(plist).unwrap();
  }

  #[test]
  fn reads_the_tags_finder_sets() {
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("report.pdf");
    std::fs::write(&file, "").unwrap();
    assert!(read(&file).is_empty());
    tag(&file, &["Red\n6", "Projet été", "Blue\n4", "Urgent\n6"]);
    assert_eq!(
      read(&file),
      [
        Tag {
          name: "Red".into(),
          color: 6
        },
        Tag {
          name: "Projet été".into(),
          color: 0
        },
        Tag {
          name: "Blue".into(),
          color: 4
        },
        Tag {
          name: "Urgent".into(),
          color: 6
        },
      ]
    );
    assert_eq!(colors(&file), [6, 4]);
  }

  #[test]
  fn listings_read_the_tags_of_items_finder_colored() {
    let dir = tempfile::tempdir().unwrap();
    for name in ["plain.txt", "tagged.txt", "colorless.txt"] {
      std::fs::write(dir.path().join(name), "").unwrap();
    }
    tag(&dir.path().join("tagged.txt"), &["Green\n2", "Orange\n7"]);
    tag(&dir.path().join("colorless.txt"), &["Projet"]);
    // What Finder notes next to the tags: the last one's color, in the flags 8 bytes in.
    let finder_info = format!("{}0e{}", "00".repeat(9), "00".repeat(22));
    let status = Command::new("xattr")
      .args(["-wx", "com.apple.FinderInfo", &finder_info])
      .arg(dir.path().join("tagged.txt"))
      .status()
      .unwrap();
    assert!(status.success());
    let mut entries = crate::read_dir(dir.path(), crate::ListOptions::default()).unwrap();
    entries.sort_by(|a, b| a.name.cmp(&b.name));
    let colors: Vec<_> = entries
      .iter()
      .map(|e| (e.name.as_str(), e.tag_colors.clone()))
      .collect();
    assert_eq!(
      colors,
      [
        ("colorless.txt", vec![]),
        ("plain.txt", vec![]),
        ("tagged.txt", vec![2, 7])
      ]
    );
    assert_eq!(
      crate::entry_at(&dir.path().join("tagged.txt")).unwrap().tag_colors,
      [2, 7]
    );
  }

  #[test]
  fn refuses_what_is_not_a_list_of_strings() {
    assert_eq!(parse(b"not a plist"), None);
    assert_eq!(parse(&[b"bplist00".as_slice(), &[0; 32]].concat()), None);
  }
}
