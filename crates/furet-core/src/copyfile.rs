//! Copies a file with copyfile(3), as Finder does: a clone on APFS, extended attributes and
//! ACLs kept, and a callback after each block written that can stop the copy.

use std::ffi::{CString, c_char, c_int, c_void};
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

type State = *mut c_void;
type Callback = extern "C" fn(c_int, c_int, State, *const c_char, *const c_char, *mut c_void) -> c_int;

unsafe extern "C" {
  fn copyfile(from: *const c_char, to: *const c_char, state: State, flags: u32) -> c_int;
  fn copyfile_state_alloc() -> State;
  fn copyfile_state_free(state: State) -> c_int;
  fn copyfile_state_set(state: State, flag: u32, value: *const c_void) -> c_int;
  fn copyfile_state_get(state: State, flag: u32, value: *mut c_void) -> c_int;
}

const STATE_STATUS_CB: u32 = 6;
const STATE_STATUS_CTX: u32 = 7;
const STATE_COPIED: u32 = 8;
const ALL: u32 = 0b1111;
const EXCL: u32 = 1 << 17;
const NOFOLLOW_SRC: u32 = 1 << 18;
const CLONE: u32 = 1 << 24;
const COPY_DATA: c_int = 4;
const PROGRESS: c_int = 4;
const CONTINUE: c_int = 0;
const QUIT: c_int = 2;

type OnProgress<'a> = &'a dyn Fn(u64) -> bool;

/// Copies the file `source` to `destination`, which must not exist. `on_progress` gets the
/// bytes written so far and returns false to stop; a clone writes nothing and never calls it.
pub(crate) fn copy(source: &Path, destination: &Path, on_progress: OnProgress) -> io::Result<()> {
  let (source, destination) = (c_path(source)?, c_path(destination)?);
  let context: *const OnProgress = &on_progress;
  // SAFETY: the state lives for this call only, and `context` outlives the copy that uses it.
  unsafe {
    let state = copyfile_state_alloc();
    if state.is_null() {
      return Err(io::Error::last_os_error());
    }
    copyfile_state_set(state, STATE_STATUS_CB, status as Callback as *const c_void);
    copyfile_state_set(state, STATE_STATUS_CTX, context.cast());
    let result = copyfile(
      source.as_ptr(),
      destination.as_ptr(),
      state,
      ALL | CLONE | EXCL | NOFOLLOW_SRC,
    );
    let error = io::Error::last_os_error();
    copyfile_state_free(state);
    if result == 0 { Ok(()) } else { Err(error) }
  }
}

extern "C" fn status(
  what: c_int,
  stage: c_int,
  state: State,
  _source: *const c_char,
  _destination: *const c_char,
  context: *mut c_void,
) -> c_int {
  if what != COPY_DATA || stage != PROGRESS {
    return CONTINUE;
  }
  let mut copied: i64 = 0;
  // SAFETY: `context` is the `OnProgress` that `copy` passed, alive until copyfile returns.
  let on_progress = unsafe {
    copyfile_state_get(state, STATE_COPIED, (&raw mut copied).cast());
    *context.cast::<OnProgress>()
  };
  if on_progress(copied.max(0) as u64) {
    CONTINUE
  } else {
    QUIT
  }
}

fn c_path(path: &Path) -> io::Result<CString> {
  CString::new(path.as_os_str().as_bytes()).map_err(|_| io::Error::new(io::ErrorKind::InvalidInput, "path has a NUL"))
}
