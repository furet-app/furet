# furet

Guidance for agents in this repo.

## What this is

Furet is a paid, cross-platform file manager that fixes what Finder gets wrong: weak search (Spotlight-bound, global scope by default, no fuzzy match) and a sort that changes when you switch view mode (Finder keeps one sort per view mode per folder in `.DS_Store`). Positioning: the fast file manager you use 50 times a day. Not a cross-device library or a distributed filesystem: Spacedrive went that way and never shipped a stable release.

Platforms: macOS first, then Linux (cheap with nsh's GTK 4 backend and freedesktop standards), then Windows (heaviest shell integration).

Business model: fair source (FSL-1.1-MIT), paid binaries. Free tier that already beats Finder (navigation, stable sort, fuzzy search); Pro around $29, perpetual license with one year of updates, one license for every OS. Sold on our own site through a merchant of record, Setapp as a second channel. No Mac App Store: the sandbox rules out a real file manager.

## Stack

- [Native Shell (nsh)](https://nsh.dev) v0.9, pure Rust template (no TSX/QuickJS). AppKit on macOS, GTK 4 on Linux, Win32 + Direct2D on Windows. Pre-1.0: every minor release breaks the API, keep the `nsh-*` crates at the version of the installed `nsh` CLI.
- Cargo workspace:
  - root package `furet` (`src/lib.rs` root component `App`, `src/main.rs` desktop runner): UI only.
  - `crates/furet-core`: UI-free core (listing, sorting, later search index and file ops). No nsh dependency, so it stays portable and testable with `cargo test`.
  - Platform integrations (file icons, Quick Look, drag out, trash put-back...) go in their own crate behind `#[cfg(target_os = ...)]`, using the `objc2` crates on macOS. `crates/furet-macos`: AppKit views registered as nsh native components (`furet.icon`, `furet.row`, `furet.quicklook`) through `#[native_components(macos)]` in `src/lib.rs`; `src/main.rs` passes the same function to `set_components` for `cargo run`.
- `FURET_DIR` sets the folder the app opens (default: home).
- Bundle id `app.furet` (domain furet.app).

## Commands

```bash
cargo test --workspace         # core unit tests
nsh check                      # cargo check of the app
nsh test nsh.json --trace      # headless mount of the root: what it renders and commit timings
nsh package --target macos     # .app in .nsh/out/
cargo run --release -p furet-core --example bench_list -- <dir>               # listing and sort timings
FURET_BENCH_DIR=<dir> cargo test --release --test large_folder -- --nocapture  # headless UI timings over a big folder
```

`nsh run` rebuilds and restarts on change, like a dev server: don't start it, Joris runs it.

## References

- nsh source (exact installed version): `~/.cargo/registry/src/*/nsh-core-0.9.0`, `nsh-base-0.9.0`, `nsh-platform-macos-0.9.0`. Read it rather than guessing; docs at nsh.dev/docs are incomplete (no drag-and-drop, file icon or Quick Look pages).
- `../strata-files`: MIT Swift/AppKit file manager (instant search, folder sizes, dual pane). Inspiration, code reusable with attribution.
- `../spacedrive`: Rust core with SQLite FTS5 index, BLAKE3 content ids, file watchers. README says Apache-2.0 since 2026-03-24 but the site says FSL: check the license before copying any code.
