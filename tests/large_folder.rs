//! Times the UI over a large folder, headless (layout, diff, list binding; no
//! AppKit drawing): `FURET_BENCH_DIR=<dir> cargo test --release --test large_folder -- --nocapture`.
//! Skipped without `FURET_BENCH_DIR`.

use std::time::Instant;

use nsh_core::Size;
use nsh_core::platform::{Environment, Idiom, Os};
use nsh_core::prelude::*;
use nsh_engine::EngineConfig;
use nsh_testing::Headless;

fn start(dir: &str) -> Headless {
    // SAFETY: set before the engine thread starts, in this test's own process.
    unsafe { std::env::set_var("FURET_DIR", dir) };
    let viewport = Size::new(px(1000.0), px(700.0));
    let _ = env_logger::builder().is_test(true).try_init();
    let config = EngineConfig {
        viewport,
        trace: true,
        environment: Environment { window: viewport, os: Os::MacOs, idiom: Idiom::Desktop, ..Environment::default() },
        ..EngineConfig::new(nsh_core::element::Root::of::<furet::App>())
    };
    Headless::start(config).unwrap()
}

fn timed(label: &str, f: impl FnOnce()) {
    log::info!(target: "bench", "BEGIN {label}");
    let start = Instant::now();
    f();
    println!("{label}: {:?}", start.elapsed());
    log::info!(target: "bench", "END {label}");
}

#[test]
fn large_folder() {
    let Ok(dir) = std::env::var("FURET_BENCH_DIR") else { return };
    let mut app = start(&dir);
    timed("list: start + first render", || app.first_render().unwrap());
    let shown = app.screen().texts().iter().filter(|t| t.ends_with(".txt") || t.ends_with(".jpg")).count();
    println!("list: rows shown {shown}, nodes {:?}", app.work_counts());

    let before = app.work_counts().unwrap();
    timed("list: scroll 3000 pt (300 frames)", || app.scroll("id:files", px(3000.0)).unwrap());
    println!("list: work before {before:?}\nlist: work after  {:?}", app.work_counts().unwrap());

    timed("list: sort by size", || app.press("text:Taille >> nth=0").unwrap());
    timed("list: sort by kind", || app.press("text:Type").unwrap());
    timed("list: sort by name", || app.press("text:Nom").unwrap());
    timed("list: sort by name, descending", || app.press("text:Nom ↑").unwrap());

    timed("table: switch + first render", || app.press("text:Table").unwrap());
    app.wait_for("text:Nom").unwrap();
    let before = app.work_counts().unwrap();
    timed("table: scroll 3000 pt (300 frames)", || app.scroll("id:files-table", px(3000.0)).unwrap());
    println!("table: work before {before:?}\ntable: work after  {:?}", app.work_counts().unwrap());
    timed("table: sort by size", || app.press("text:Taille >> nth=0").unwrap());
}
