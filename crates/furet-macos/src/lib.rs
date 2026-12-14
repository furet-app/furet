//! Furet's macOS integrations, as nsh native components backed by AppKit:
//! file icons and thumbnails (`furet.icon`), rows that drag files out and take
//! drops with real move/copy semantics (`furet.row`), and Quick Look
//! (`furet.quicklook`).
#![cfg(target_os = "macos")]

mod icon;
mod quick_look;
mod row;

use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Mutex;

use nsh_platform_macos::{ComponentContext, Components, NativeComponent};

pub fn register(components: &Components) {
    components.register(
        "furet.icon",
        Rc::new(|cx: ComponentContext| -> Box<dyn NativeComponent> { Box::new(icon::Icon::new(cx)) }),
    );
    components.register(
        "furet.row",
        Rc::new(|cx: ComponentContext| -> Box<dyn NativeComponent> { Box::new(row::Row::new(cx)) }),
    );
    components.register(
        "furet.quicklook",
        Rc::new(|cx: ComponentContext| -> Box<dyn NativeComponent> {
            Box::new(quick_look::QuickLook::new(cx))
        }),
    );
}

/// The app's selection, shared with the main thread: a drag must start
/// synchronously in `mouseDragged:`, without a round trip to the engine thread.
static SELECTION: Mutex<Vec<PathBuf>> = Mutex::new(Vec::new());

pub fn set_selection(paths: Vec<PathBuf>) {
    *SELECTION.lock().unwrap_or_else(|e| e.into_inner()) = paths;
}

/// What a drag starting on `path` carries: the selection when `path` is in it.
fn dragged_from(path: &Path) -> Vec<PathBuf> {
    let selection = SELECTION.lock().unwrap_or_else(|e| e.into_inner());
    if selection.iter().any(|p| p == path) { selection.clone() } else { vec![path.to_owned()] }
}
