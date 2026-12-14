//! Furet's UI: the root component that `nsh run`, `nsh package` and `cargo run` mount.
//!
//! For now a validation prototype of nsh: a folder in a virtualized list (or a
//! DataTable), with native icons, drag and drop, and Quick Look on macOS.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use furet_core::{Entry, EntryKind, ListOptions, Sort, SortDirection, SortKey};
use nsh_base::{
    DataTableCell, DataTableColumn, DataTableRows, DataTableSelection, DataTableSort, DataTableSortDirection,
    data_table, theme,
};
use nsh_core::element::desktop::window as app_window;
use nsh_core::prelude::*;
use serde_json::json;

const ROW_HEIGHT: f32 = 24.0;

#[native_module("furet/native")]
fn native_registry(registry: &mut Registry) {
    registry.register::<App>();
}

/// The AppKit components (`furet.icon`, `furet.row`, `furet.quicklook`): nsh's
/// hosts call this; `main.rs` passes it to `set_components` for `cargo run`.
#[cfg(target_os = "macos")]
#[native_components(macos)]
pub fn macos_components(components: &nsh_platform_macos::Components) {
    furet_macos::register(components);
}

fn start_dir() -> PathBuf {
    std::env::var_os("FURET_DIR")
        .or_else(|| std::env::var_os("HOME"))
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("/"))
}

/// A listing, compared by identity so a signal of it changes on each new one.
#[derive(Clone)]
struct Rows(Rc<Vec<Entry>>);

impl PartialEq for Rows {
    fn eq(&self, other: &Self) -> bool {
        Rc::ptr_eq(&self.0, &other.0)
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Mode {
    List,
    Table,
}

#[derive(Clone, Default, PartialEq)]
struct Selection {
    paths: HashSet<PathBuf>,
    /// The row the keyboard moves from.
    cursor: Option<usize>,
}

fn ms(d: Duration) -> String {
    format!("{:.0} ms", d.as_secs_f64() * 1000.0)
}

#[component]
pub fn App() -> impl IntoElement {
    let dir = signal(start_dir());
    let sort = signal(Sort::default());
    let rows = signal(Rows(Rc::new(Vec::new())));
    let selection = signal(Selection::default());
    let mode = signal(Mode::List);
    let timings = signal(String::new());
    let status = signal(String::from("Espace : Quick Look · Entrée : ouvrir · ⌫ : dossier parent"));
    let drop_hover = signal(None::<usize>);
    let list_ref = element_ref();
    let quick_look = element_ref();

    let load = move |path: PathBuf| {
        let start = Instant::now();
        let mut entries = furet_core::read_dir(&path, ListOptions::default()).unwrap_or_default();
        let read = start.elapsed();
        let start = Instant::now();
        furet_core::sort(&mut entries, sort.get_untracked());
        let sorted = start.elapsed();
        timings.set(format!("{} éléments · lus en {} · triés en {}", entries.len(), ms(read), ms(sorted)));
        selection.set(Selection::default());
        rows.set(Rows(Rc::new(entries)));
        dir.set(path);
    };
    load(dir.get_untracked());

    let resort = move |next: Sort| {
        sort.set(next);
        let start = Instant::now();
        let mut entries = rows.with_untracked(|r| (*r.0).clone());
        furet_core::sort(&mut entries, next);
        let took = start.elapsed();
        timings.set(format!("{} éléments · retrié en {}", entries.len(), ms(took)));
        selection.update(|s| s.cursor = None);
        rows.set(Rows(Rc::new(entries)));
    };

    // The selection in display order, for Quick Look and the drag source.
    let selected_paths = move || -> Vec<PathBuf> {
        let selected = selection.with_untracked(|s| s.paths.clone());
        rows.with_untracked(|r| r.0.iter().filter(|e| selected.contains(&e.path)).map(|e| e.path.clone()).collect())
    };
    let preview_args = move || {
        let paths = selected_paths();
        let cursor = selection.with_untracked(|s| s.cursor);
        let current = cursor.and_then(|i| rows.with_untracked(|r| r.0.get(i).map(|e| e.path.clone())));
        let index = current.and_then(|c| paths.iter().position(|p| *p == c)).unwrap_or(0);
        json!({ "paths": paths.iter().map(|p| p.display().to_string()).collect::<Vec<_>>(), "index": index })
    };

    effect(move || {
        let _ = selection.with(|s| s.paths.len());
        #[cfg(target_os = "macos")]
        furet_macos::set_selection(selected_paths());
    });

    let press_row = move |index: usize, clicks: u64, shift: bool, cmd: bool| {
        let Some(entry) = rows.with_untracked(|r| r.0.get(index).cloned()) else { return };
        if clicks >= 2 {
            if entry.kind == EntryKind::Dir {
                load(entry.path);
            }
            return;
        }
        selection.update(|s| {
            if cmd {
                if !s.paths.remove(&entry.path) {
                    s.paths.insert(entry.path.clone());
                }
            } else if shift && let Some(anchor) = s.cursor {
                let (a, b) = (anchor.min(index), anchor.max(index));
                rows.with_untracked(|r| s.paths.extend(r.0[a..=b].iter().map(|e| e.path.clone())));
            } else if !s.paths.contains(&entry.path) {
                s.paths = HashSet::from([entry.path.clone()]);
            }
            s.cursor = Some(index);
        });
        list_ref.focus();
        quick_look.command("update", preview_args());
    };

    let move_cursor = move |delta: i64| {
        let count = rows.with_untracked(|r| r.0.len()) as i64;
        if count == 0 {
            return;
        }
        let next = selection.with_untracked(|s| s.cursor).map_or(0, |c| (c as i64 + delta).clamp(0, count - 1)) as usize;
        let path = rows.with_untracked(|r| r.0[next].path.clone());
        selection.set(Selection { paths: HashSet::from([path]), cursor: Some(next) });
        list_ref.scroll_to_index(next as u32, Percentage(50.0), px(0.0), false);
        quick_look.command("update", preview_args());
    };

    let on_key = move |e: &KeyEvent| match &*e.key {
        " " => quick_look.command("toggle", preview_args()),
        "ArrowDown" => move_cursor(1),
        "ArrowUp" => move_cursor(-1),
        "Enter" => {
            let cursor = selection.with_untracked(|s| s.cursor);
            if let Some(entry) = cursor.and_then(|i| rows.with_untracked(|r| r.0.get(i).cloned()))
                && entry.kind == EntryKind::Dir
            {
                load(entry.path);
            }
        }
        "Backspace" => {
            if let Some(parent) = dir.get_untracked().parent() {
                load(parent.to_owned());
            }
        }
        _ => {}
    };

    let sort_button = move |label: &'static str, key: SortKey| {
        view()
            .px_2()
            .py_1()
            .rounded(px(4.0))
            .bg(move || if sort.get().key == key { theme().muted } else { theme().background })
            .on_press(move || {
                let current = sort.get_untracked();
                let direction = match (current.key == key, current.direction) {
                    (true, SortDirection::Ascending) => SortDirection::Descending,
                    _ => SortDirection::Ascending,
                };
                resort(Sort { key, direction, ..current });
            })
            .child(text(move || {
                let s = sort.get();
                let arrow = match (s.key == key, s.direction) {
                    (false, _) => "",
                    (true, SortDirection::Ascending) => " ↑",
                    (true, SortDirection::Descending) => " ↓",
                };
                format!("{label}{arrow}")
            }).text_size(px(12.0)))
    };

    let mode_button = move |label: &'static str, value: Mode| {
        view()
            .px_2()
            .py_1()
            .rounded(px(4.0))
            .bg(move || if mode.get() == value { theme().muted } else { theme().background })
            .on_press(move || mode.set(value))
            .child(text(label).text_size(px(12.0)))
    };

    let toolbar = view()
        .flex_row()
        .items_center()
        .gap_2()
        .px_3()
        .py_2()
        .child(
            view()
                .px_2()
                .py_1()
                .on_press(move || {
                    if let Some(parent) = dir.get_untracked().parent() {
                        load(parent.to_owned());
                    }
                })
                .child(text("←").text_size(px(13.0))),
        )
        .child(text(move || dir.get().display().to_string()).text_size(px(13.0)).flex_1().truncate())
        .child(sort_button("Nom", SortKey::Name))
        .child(sort_button("Taille", SortKey::Size))
        .child(sort_button("Date", SortKey::Modified))
        .child(sort_button("Type", SortKey::Kind))
        .child(mode_button("Liste", Mode::List))
        .child(mode_button("Table", Mode::Table));

    let list_view = move || {
        list(move || rows.with(|r| r.0.len()), move |at| {
            let entry = move |f: &dyn Fn(&Entry) -> String| rows.with(|r| r.0.get(at.index()).map(f).unwrap_or_default());
            let is_dir = move || rows.with(|r| r.0.get(at.index()).is_some_and(|e| e.kind == EntryKind::Dir));
            let selected = move || {
                rows.with(|r| r.0.get(at.index()).map(|e| e.path.clone()))
                    .is_some_and(|p| selection.with(|s| s.paths.contains(&p)))
            };
            let path = move || json!(entry(&|e| e.path.display().to_string()));
            view()
                .flex_row()
                .items_center()
                .gap_2()
                .px_3()
                .h(px(ROW_HEIGHT))
                .bg(move || {
                    if drop_hover.get() == Some(at.index()) {
                        theme().primary.opacity(0.35)
                    } else if selected() {
                        theme().primary.opacity(0.2)
                    } else {
                        theme().background
                    }
                })
                .child(native("furet.icon").prop("path", path).prop("thumbnail", json!(true)).w(px(16.0)).h(px(16.0)))
                .child(text(move || entry(&|e| e.name.clone())).text_size(px(13.0)).flex_1().truncate())
                .child(text(move || entry(&|e| if e.kind == EntryKind::Dir { "--".into() } else { human_size(e.size) }))
                    .text_size(px(12.0))
                    .w(px(80.0))
                    .text_right())
                .child(text(move || entry(&|e| e.modified.map(format_date).unwrap_or_default())).text_size(px(12.0)).w(px(130.0)))
                // Last child: lies over the row and takes its mouse (press, drag out, drop on a folder).
                .child(
                    native("furet.row")
                        .prop("path", path)
                        .prop("dropTarget", move || json!(is_dir()))
                        .absolute()
                        .size_full()
                        .on_native_event(move |e: &NativeEvent| {
                            let index = at.index();
                            match &*e.name {
                                "down" => press_row(
                                    index,
                                    e.data["clicks"].as_u64().unwrap_or(1),
                                    e.data["shift"].as_bool().unwrap_or(false),
                                    e.data["cmd"].as_bool().unwrap_or(false),
                                ),
                                "dropEnter" => drop_hover.set(Some(index)),
                                "dropExit" => drop_hover.set(None),
                                "drop" => {
                                    let count = e.data["paths"].as_array().map_or(0, Vec::len);
                                    let target = entry(&|e| e.name.clone());
                                    status.set(format!(
                                        "Drop natif : {} de {count} élément(s) vers « {target} » (simulé)",
                                        e.data["operation"].as_str().unwrap_or("?")
                                    ));
                                }
                                "dragEnd" => status.set(format!(
                                    "Drag sortant terminé : opération {}",
                                    e.data["operation"].as_str().unwrap_or("?")
                                )),
                                _ => {}
                            }
                        }),
                )
        })
        .estimated_item_size(px(ROW_HEIGHT))
        .element_ref(&list_ref)
        .test_id("files")
        .flex_1()
    };

    let table_view = move || {
        let columns = vec![
            column("name", "Nom", 360.0, Some(SortKey::Name)),
            column("size", "Taille", 90.0, Some(SortKey::Size)),
            column("modified", "Date", 140.0, Some(SortKey::Modified)),
            column("kind", "Type", 70.0, Some(SortKey::Kind)),
        ];
        data_table()
            .test_id("files-table")
            .flex_1()
            .row_height(ROW_HEIGHT)
            .columns(columns)
            .data(move || {
                let start = Instant::now();
                let data = rows.with(|r| table_rows(&r.0));
                log::info!("DataTableRows for {} rows: {:?}", data.len(), start.elapsed());
                data
            })
            .sort(move || {
                let s = sort.get();
                let mut out = DataTableSort::default();
                out.key = match s.key {
                    SortKey::Name => "name",
                    SortKey::Size => "size",
                    SortKey::Modified => "modified",
                    SortKey::Kind => "kind",
                }
                .into();
                out.direction = match s.direction {
                    SortDirection::Ascending => DataTableSortDirection::Ascending,
                    SortDirection::Descending => DataTableSortDirection::Descending,
                };
                Some(out)
            })
            .on_sort_change(move |s: &Option<DataTableSort>| {
                let Some(s) = s else { return };
                let key = match &*s.key {
                    "size" => SortKey::Size,
                    "modified" => SortKey::Modified,
                    "kind" => SortKey::Kind,
                    _ => SortKey::Name,
                };
                let direction = match s.direction {
                    DataTableSortDirection::Ascending => SortDirection::Ascending,
                    DataTableSortDirection::Descending => SortDirection::Descending,
                };
                resort(Sort { key, direction, ..sort.get_untracked() });
            })
            .on_selection_change(move |s: &Option<DataTableSelection>| {
                let row = s.and_then(|s| s.row).map(|r| r as usize);
                let path = row.and_then(|r| rows.with_untracked(|rs| rs.0.get(r).map(|e| e.path.clone())));
                selection.set(Selection { paths: path.into_iter().collect(), cursor: row });
                quick_look.command("update", preview_args());
            })
            .on_double_press(move |t: &nsh_base::DataTableTarget| {
                if let Some(row) = t.row {
                    press_row(row as usize, 2, false, false);
                }
            })
            .render_cell(move |cell: &DataTableCell| {
                if cell.column != 0 {
                    return view().px_2().child(text(cell.text.clone()).text_size(px(12.0))).into_element();
                }
                let path = rows.with_untracked(|r| r.0.get(cell.row as usize).map(|e| e.path.display().to_string()));
                view()
                    .flex_row()
                    .items_center()
                    .gap_2()
                    .px_2()
                    .size_full()
                    .child(native("furet.icon").prop("path", json!(path)).w(px(16.0)).h(px(16.0)))
                    .child(text(cell.text.clone()).text_size(px(13.0)).truncate())
                    .into_element()
            })
    };

    let content = move || {
        view()
            .flex_1()
            .bg(move || theme().background)
            .text_color(move || theme().foreground)
            .child(toolbar.clone())
            .child(
                view()
                    .flex_1()
                    .focusable(true)
                    .on_key_down(on_key)
                    // nsh's own drop: anywhere in the folder but on a subfolder row.
                    .on_file_drop(move |e: &FileDropEvent| {
                        status.set(format!(
                            "Drop nsh (copie seulement) : {} élément(s) dans le dossier courant (simulé)",
                            e.uris.len()
                        ));
                    })
                    .child(when(move || mode.get() == Mode::List, list_view).otherwise(table_view)),
            )
            .child(
                view()
                    .flex_row()
                    .justify_between()
                    .px_3()
                    .py_1()
                    .child(text(move || status.get()).text_size(px(11.0)).flex_1().truncate())
                    .child(text(move || timings.get()).text_size(px(11.0))),
            )
            .child(native("furet.quicklook").element_ref(&quick_look).w(px(0.0)).h(px(0.0)))
    };
    app_window().id("main").content(content)
}

fn column(key: &str, title: &str, width: f32, sort: Option<SortKey>) -> DataTableColumn {
    let mut c = DataTableColumn::default();
    c.key = key.to_owned().into();
    c.title = Some(title.to_owned().into());
    c.width = Some(px(width));
    c.sortable = sort.is_some();
    c
}

fn table_rows(entries: &[Entry]) -> DataTableRows {
    DataTableRows::new(entries.len())
        .texts("name", entries.iter().map(|e| e.name.as_str()))
        .texts("size", entries.iter().map(|e| if e.kind == EntryKind::Dir { "--".to_owned() } else { human_size(e.size) }))
        .texts("modified", entries.iter().map(|e| e.modified.map(format_date).unwrap_or_default()))
        .texts("kind", entries.iter().map(|e| extension(&e.name)))
}

fn extension(name: &str) -> String {
    Path::new(name).extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default()
}

fn human_size(bytes: u64) -> String {
    const UNITS: [&str; 5] = ["o", "Ko", "Mo", "Go", "To"];
    let mut value = bytes as f64;
    let mut unit = 0;
    while value >= 1000.0 && unit < UNITS.len() - 1 {
        value /= 1000.0;
        unit += 1;
    }
    if unit == 0 { format!("{bytes} o") } else { format!("{value:.1} {}", UNITS[unit]) }
}

/// UTC `YYYY-MM-DD HH:MM` (no locale or time zone yet).
fn format_date(time: SystemTime) -> String {
    let secs = time.duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs()) as i64;
    let (days, rest) = (secs.div_euclid(86_400), secs.rem_euclid(86_400));
    // Howard Hinnant's civil_from_days.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{day:02} {:02}:{:02}", rest / 3600, rest % 3600 / 60)
}
