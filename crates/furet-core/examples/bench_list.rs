//! Times listing and sorting a folder: `cargo run --release -p furet-core --example bench_list -- <dir>`.

use std::path::PathBuf;
use std::time::Instant;

use furet_core::{ListOptions, Sort, SortDirection, SortKey};

fn main() {
    let dir = PathBuf::from(std::env::args().nth(1).expect("usage: bench_list <dir>"));
    for run in 1..=3 {
        let start = Instant::now();
        let mut entries = furet_core::read_dir(&dir, ListOptions::default()).unwrap();
        let listed = start.elapsed();
        print!("run {run}: {} entries, read_dir {listed:?}", entries.len());
        for key in [SortKey::Name, SortKey::Size, SortKey::Modified, SortKey::Kind] {
            for direction in [SortDirection::Ascending, SortDirection::Descending] {
                let start = Instant::now();
                furet_core::sort(
                    &mut entries,
                    Sort {
                        key,
                        direction,
                        dirs_first: true,
                    },
                );
                if direction == SortDirection::Ascending {
                    print!(", {key:?} {:?}", start.elapsed());
                }
            }
        }
        println!();
    }
}
