//! Times a search walk and queries, with their top results:
//! `cargo run --release -p furet-core --example bench_search -- <dir> [query,query...]`.

use std::path::PathBuf;
use std::time::{Duration, Instant};

use furet_core::search::{Options, Search};

fn main() {
  let mut args = std::env::args().skip(1);
  let dir = PathBuf::from(args.next().expect("usage: bench_search <dir> [query,query...]"));
  let queries = args.next().unwrap_or_else(|| "readme,main.rs".into());
  let start = Instant::now();
  let search = Search::start(&dir, Options::default()).unwrap();
  let mut first = None;
  while !search.progress().done {
    if first.is_none() && search.progress().found > 0 {
      first = Some(start.elapsed());
    }
    std::thread::sleep(Duration::from_millis(1));
  }
  println!(
    "walk: {} items in {:?}, first items after {:?}",
    search.progress().found,
    start.elapsed(),
    first.unwrap_or_default()
  );
  for query in queries.split(',') {
    let start = Instant::now();
    let matches = search.matches(query, 1000);
    let matched = start.elapsed();
    let start = Instant::now();
    let read = matches.paths.iter().filter(|p| furet_core::entry_at(p).is_ok()).count();
    println!(
      "\n{query}: {} matches in {matched:?}, {read} of the best {} read from disk in {:?}",
      matches.total,
      matches.paths.len(),
      start.elapsed()
    );
    for path in matches.paths.iter().take(5) {
      println!("    {}", path.strip_prefix(&dir).unwrap_or(path).display());
    }
  }
}
