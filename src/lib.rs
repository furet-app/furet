//! Furet's UI: the root component that `nsh run`, `nsh package` and `cargo run` mount.

use std::path::PathBuf;
use std::rc::Rc;

use furet_core::{Entry, EntryKind, ListOptions, Sort};
use nsh_base::theme;
use nsh_core::element::desktop::window as app_window;
use nsh_core::prelude::*;

#[native_module("furet/native")]
fn native(registry: &mut Registry) {
    registry.register::<App>();
}

fn home_dir() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| PathBuf::from("/"))
}

fn load(path: &PathBuf) -> Vec<Entry> {
    let mut entries = furet_core::read_dir(path, ListOptions::default()).unwrap_or_default();
    furet_core::sort(&mut entries, Sort::default());
    entries
}

#[component]
pub fn App() -> impl IntoElement {
    let path = home_dir();
    let entries = Rc::new(load(&path));
    let title = path.display().to_string();

    let content = move || {
        let entries = entries.clone();
        let count = entries.len();
        view()
            .flex_1()
            .bg(move || theme().background)
            .text_color(move || theme().foreground)
            .child(view().px_3().py_2().child(text(title.clone()).text_size(px(13.0))))
            .child(
                list(count, move |at| {
                    let entries = entries.clone();
                    view().px_3().py_1().child(text(move || {
                        let entry = &entries[at.index()];
                        let marker = if entry.kind == EntryKind::Dir { "/" } else { "" };
                        format!("{}{marker}", entry.name)
                    }))
                })
                .estimated_item_size(px(24.0))
                .flex_1(),
            )
    };
    app_window().id("main").content(content)
}
