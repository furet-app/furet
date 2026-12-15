# furet

Guidance for agents in this repo.

## What this is

Furet is a paid, cross-platform file manager that fixes what Finder gets wrong: weak search (Spotlight-bound, global scope by default, no fuzzy match) and a sort that changes when you switch view mode (Finder keeps one sort per view mode per folder in `.DS_Store`). Positioning: the fast file manager you use 50 times a day. Not a cross-device library or a distributed filesystem: Spacedrive went that way and never shipped a stable release.

Platforms: macOS first, then Linux (GTK 4 through gtk-rs directly on furet-core, freedesktop standards), then Windows (heaviest shell integration). One native UI per platform over a shared Rust core: nsh and MyGo were prototyped and dropped in favour of AppKit (Finder behaviour for free in NSTableView, best frame times and memory on 100k files).

Business model: fair source (FSL-1.1-MIT), paid binaries. Free tier that already beats Finder (navigation, stable sort, fuzzy search); Pro around $29, perpetual license with one year of updates, one license for every OS. Sold on our own site through a merchant of record, Setapp as a second channel. No Mac App Store: the sandbox rules out a real file manager.

## Stack

- Cargo workspace (`rustfmt.toml`: 2-space indent and 120 columns, like the Swift side):
  - `crates/furet-core`: UI-free core (listing, sorting, later search index and file ops). Shared by every platform's UI, testable with `cargo test`.
  - `crates/furet-ffi`: the core's UniFFI surface for Swift. A `Listing` object keeps the entries in Rust; the UI pulls only the rows it shows, sorts in place and maps a selection across a sort (`paths` / `indices_of`). The `uniffi-bindgen` binary sits behind the `bindgen` feature so the static library stays lean.
- `scripts/build-core.sh`: builds furet-ffi as a static library (arm64 for Debug, arm64 + x86_64 for Release), generates the Swift bindings and wraps them in `Packages/FuretKit/FuretFFI.xcframework` and `Packages/FuretKit/Sources/FuretCore/FuretFFI.swift`, both gitignored. The Furet scheme runs it as a pre-build action; it only rewrites outputs that changed. Run it once by hand after cloning, before `xcodegen generate`, so the package resolves.
- macOS app, laid out like scovia:
  - `project.yml`: XcodeGen spec, the source of truth for the Xcode project. `Furet.xcodeproj` is generated and gitignored: run `xcodegen generate` after cloning, after every change to `project.yml` and after adding or removing a file under `Apps/`. Never edit the project in Xcode's UI.
  - `Apps/macOS`: thin app target `Furet` (bundle id `app.furet`, automatic signing on team `V3N3ZQ3643`, hardened runtime, no App Sandbox).
  - `Packages/FuretKit`: local package. `FuretFFI` (binary target), `FuretCore` (generated bindings), `FuretKit` (the AppKit UI: `BrowserController` with an NSTableView, icons and Quick Look thumbnails, Finder drop rules, Quick Look panel, menus), test target `FuretKitTests` (Swift Testing, also run by the Furet scheme).
  - Concurrency: Swift 6 language mode, `NonisolatedNonsendingByDefault` and `InferIsolatedConformances`; the app target, `FuretKit` and its tests default to `MainActor` isolation, `FuretCore` stays nonisolated.
  - UI strings in English through `String(localized:bundle: .module)`, French in `Packages/FuretKit/Sources/FuretKit/Localizable.xcstrings`.
  - Table performance: cells lay out by hand (Auto Layout in 100+ cells costs ~15 ms per reload), a sort refills the realized rows instead of `reloadData`, and nothing in a cell touches the disk (packages are known by their UTType).
- Launch environment (`LaunchOptions`): `FURET_DIR` sets the folder the app opens (default: home); `FURET_BENCH=1` scrolls 1200 frames and sorts by each key, prints `BENCH` lines and quits (`FURET_BENCH=sort` only sorts, for Instruments); `FURET_SNAPSHOT=<png>` captures the window and quits.
- Known gap: drops onto Furet are validated with Finder's rules but not performed yet (file operations come to furet-core next). Sorting by kind takes ~155 ms on 100k entries, in furet-core (`natural_cmp` and per-comparison extension allocations), on the main thread.

## Commands

```bash
cargo test --workspace && cargo clippy --workspace --all-targets
scripts/build-core.sh
xcodegen generate
xcodebuild -project Furet.xcodeproj -scheme Furet -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData -allowProvisioningUpdates build | xcbeautify
xcodebuild -project Furet.xcodeproj -scheme Furet -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData test | xcbeautify    # package tests through the scheme
swift test --package-path Packages/FuretKit               # same tests, no Xcode project
swift format format --in-place --recursive --parallel Apps Packages/FuretKit/Sources Packages/FuretKit/Tests
swift format lint --strict --recursive --parallel Apps Packages/FuretKit/Sources Packages/FuretKit/Tests
cargo run --release -p furet-core --example bench_list -- <dir>          # listing and sort timings
FURET_DIR=<dir> FURET_BENCH=1 build/DerivedData/Build/Products/Release/Furet.app/Contents/MacOS/Furet  # after a -configuration Release build
```

Joris runs the app himself: build it, but don't launch it to try things by hand (the bench and snapshot modes, which quit on their own, are fine).

## References

- `../scovia`: Joris's other native Mac app, the reference for the XcodeGen and local package layout.
- The dropped nsh prototype, for reference: this repo's history (commit 7e4e8fc).
- `../strata-files`: MIT Swift/AppKit file manager (instant search, folder sizes, dual pane). Inspiration, code reusable with attribution.
- `../spacedrive`: Rust core with SQLite FTS5 index, BLAKE3 content ids, file watchers. README says Apache-2.0 since 2026-03-24 but the site says FSL: check the license before copying any code.
