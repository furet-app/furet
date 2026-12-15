# furet

Guidance for agents in this repo.

## What this is

Furet is a paid, cross-platform file manager that fixes what Finder gets wrong: weak search (Spotlight-bound, global scope by default, no fuzzy match) and a sort that changes when you switch view mode (Finder keeps one sort per view mode per folder in `.DS_Store`). Positioning: the fast file manager you use 50 times a day. Not a cross-device library or a distributed filesystem: Spacedrive went that way and never shipped a stable release.

Platforms: macOS first, then Linux (GTK 4 through gtk-rs directly on furet-core, freedesktop standards), then Windows (heaviest shell integration). One native UI per platform over a shared Rust core: nsh and MyGo were prototyped and dropped in favour of AppKit (Finder behaviour for free in NSTableView, best frame times and memory on 100k files).

Business model: fair source (FSL-1.1-MIT), paid binaries. Free tier that already beats Finder (navigation, stable sort, fuzzy search); Pro around $29, perpetual license with one year of updates, one license for every OS. Sold on our own site through a merchant of record, Setapp as a second channel. No Mac App Store: the sandbox rules out a real file manager.

## Stack

- Cargo workspace (`rustfmt.toml`: 2-space indent and 120 columns, like the Swift side):
  - `crates/furet-core`: UI-free core (listing, sorting, file operations in `ops.rs`: copy, move, rename, new folder, with Finder's naming on clashes; `store.rs`: what is remembered between launches, in SQLite through rusqlite: folder sorts, visited folders, open windows and tabs; `fuzzy.rs` and `search.rs`: the scoped search, below; `jump.rs`: Go to Folder). Shared by every platform's UI, testable with `cargo test`.
  - `crates/furet-ffi`: the core's UniFFI surface for Swift. A `Listing` object keeps the entries in Rust and is immutable: `sorted` returns a new listing that shares the entries and only holds a new order, so the UI sorts off the main thread while the table keeps reading the current one. The UI pulls only the rows it shows and maps a selection across a sort or a reload (`paths` / `indices_of`). File operations return what they did (`Outcome`), so the UI can undo it. `Store` wraps furet-core's store behind a mutex. `Search` wraps a running search; `results` stats the best paths and returns them as a ranked `Listing`. `Store.jump` gives Go to Folder's suggestions and forgets visited folders that are gone. The `uniffi-bindgen` binary sits behind the `bindgen` feature so the static library stays lean.
- `scripts/build-core.sh`: builds furet-ffi as a static library (arm64 for Debug, arm64 + x86_64 for Release), generates the Swift bindings and wraps them in `Packages/FuretKit/FuretFFI.xcframework` and `Packages/FuretKit/Sources/FuretCore/FuretFFI.swift`, both gitignored. The Furet scheme runs it as a pre-build action; it only rewrites outputs that changed. Run it once by hand after cloning, before `xcodegen generate`, so the package resolves.
- Search (`furet-core`): no index, a fresh walk of the shown folder each time, scoped by default (Finder searches the whole Mac).
  - Walk: parallel threads (up to 8) over a shared queue, results streamed as they are found. Hidden items skipped unless shown, packages (`.app`, `.photoslibrary`...) not descended, other volumes not crossed, build and dependency folders (`node_modules`, `target`, `DerivedData`...) walked last.
  - Matcher (`fuzzy.rs`): our own fzf v1 port (same scores and bonuses), chosen over nucleo and frizbee after a benchmark on 400k paths: same ranking as nucleo, better than frizbee on paths, no dependency. Case-insensitive, accents folded (also decomposed names).
  - Ranking: every word of the query must match. A word matched in the name beats one matched in the folder path, an exact name beats a fuzzy one, and anything inside build and dependency folders comes after the rest. Ties go to the shorter name, then the shorter path.
  - Typing more letters only re-checks the previous hits and the items found since (`Narrowing`).
- Go to Folder (`jump.rs`): folders visited (counted on every navigation), the standard places and the shown folder's subfolders, ranked by the search's match score plus frecency (zoxide's: visit count weighted by the last visit's age, 8 points per doubling). A query starting with "/" or "~" completes the path instead: the folder itself, then its parent's subfolders matching the last component. Packages are never suggested.
- SQLite: the system library on macOS and Linux (the `FuretCore` target links `sqlite3`), bundled only on Windows, which has none. Bundling it would add ~3 MB to the universal binary.
- macOS app, laid out like scovia:
  - `project.yml`: XcodeGen spec, the source of truth for the Xcode project. `Furet.xcodeproj` is generated and gitignored: run `xcodegen generate` after cloning, after every change to `project.yml` and after adding or removing a file under `Apps/`. Never edit the project in Xcode's UI.
  - `Apps/macOS`: thin app target `Furet`: creates the `AppController` and, in Release builds only, Sparkle's updater (Furet > Check for Updates; `Info.plist` holds the feed URL and the public EdDSA key). Bundle id `app.furet`; Debug builds are `app.furet.dev`, shown as "Furet Dev", so they never share defaults, state or privacy permissions with an installed Furet; automatic signing on team `V3N3ZQ3643`, hardened runtime, no App Sandbox).
  - `Packages/FuretKit`: local package. `FuretFFI` (binary target), `FuretCore` (generated bindings), `FuretKit` (the AppKit UI), test target `FuretKitTests` (Swift Testing, also run by the Furet scheme). In `FuretKit`:
    - `AppController` (the app delegate; the app target only creates it): the browser windows. Each tab is its own `BrowserWindowController` in a native AppKit tab group (`tabbingIdentifier`), so tabs have their own folder, history and search. ⌘N opens home in a new window, ⌘T and the tab bar's + button the same folder in a tab after the current one, ⌃⌘O and ⌘-double-click a folder in a new tab. The session (windows front to back, frames, tabs, selected tab) goes to the store on every navigation, tab or window change, and quitting; launch restores it (a folder gone since opens its nearest parent), unless `FURET_DIR` is set. AppKit's own window restoration is off.
    - `BrowserWindowController`: split view with `SidebarController` (favorites, mounted volumes), toolbar with back, forward and search.
    - `BrowserController` (split in `+Table`, `+Actions`, `+QuickLook`): one folder in an NSTableView, `History`, a `FolderWatcher` (FSEvents on the shown folder only) that reloads while keeping selection and scroll, path bar and status.
    - `BrowserController+Search` (⌘F, Edit > Find): the toolbar search field searches the shown folder. Results (best 1000) replace the folder in the same table with a Folder column, refreshed every 150 ms while the walk runs; the path bar shows the selected result's folder. Sorting results does not touch the folder's remembered sort. Clearing the field shows the folder again; leaving it ends the search.
    - `GoToFolder` (⇧⌘G): a panel over the window, suggestions from `Store.jump` as you type; Return goes, ⌘Return opens in a new tab, Tab completes the path, a typed file path opens its folder and selects it.
    - `FileOperations`: runs furet-core operations off the main thread and registers each on the controller's `UndoManager`, Finder-style (undoing a copy trashes the copies, undoing a trash puts items back). Drops, paste, duplicate, rename in place, new folder and Move to Trash all go through it.
    - Sorting: one sort per folder, kept in the store (`~/Library/Application Support/<bundle id>/state.sqlite`), read when a folder opens and written on every sort. Folders without their own sort follow the default (Name, ascending; View > Sort By > Use as Default for All Folders changes it); a folder sorted like the default stores nothing, so it follows later default changes. Folders are keyed by standardized path: one renamed or moved elsewhere starts over from the default.
    - `MainMenu`: File, Edit, View and Go menus with Finder's shortcuts; actions travel the responder chain to the `BrowserController`, also from the sidebar (`supplementalTarget`).
  - Concurrency: Swift 6 language mode, `NonisolatedNonsendingByDefault` and `InferIsolatedConformances`; the app target, `FuretKit` and its tests default to `MainActor` isolation, `FuretCore` stays nonisolated.
  - UI strings in English through `String(localized:bundle: .module)`, French in `Packages/FuretKit/Sources/FuretKit/Localizable.xcstrings`.
  - Table performance: cells lay out by hand (Auto Layout in 100+ cells costs ~15 ms per reload), a sort refills the realized rows instead of `reloadData`, and nothing in a cell touches the disk (packages are known by their UTType).
- Releases: `scripts/release.sh` builds the version in `project.yml` (`MARKETING_VERSION`, and `CURRENT_PROJECT_VERSION`, which Sparkle compares: bump both for every release). It archives a universal build, exports it signed with Developer ID, notarizes and staples the app then the DMG (notarytool profile `furet-notary` in the keychain), and writes the appcast with Sparkle's `generate_appcast` (EdDSA key `furet` in the keychain, back it up: without it, installed copies can't be updated). Output in `build/release/<version>`; `--publish` also creates the GitHub release `v<version>` with the DMG and `appcast.xml`, from a clean, pushed `HEAD`. Installed apps read `releases/latest/download/appcast.xml` of `furet-app/furet`.
- Launch environment (`LaunchOptions`): `FURET_DIR` opens only that folder (default: the windows of last time, or home); `FURET_BENCH=1` scrolls 1200 frames and sorts by each key, prints `BENCH` lines and quits (`FURET_BENCH=sort` only sorts, for Instruments); `FURET_SEARCH=<query>` types the query a key at a time once the walk is done (prints keystroke timings with `FURET_BENCH=1`, or combine with `FURET_SNAPSHOT`); `FURET_SNAPSHOT=<png>` captures the window and quits. Bench and snapshot runs use an in-memory store, so they never change what is remembered (sorts, visits, windows).
- Measured on 100k entries (Release): scroll at 120 fps with no frame over 8.4 ms, sorts take 2 to 40 ms off the main thread, peak RSS ~150 MB. Reading the folder (~450 ms) dominates opening it. Search on ~/workspace (400k items): walk ~0.65 s, first results after ~2 ms, matching 1 to 15 ms per keystroke, 9 to 20 ms per keystroke with the table redraw.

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
swift format format --in-place --recursive --parallel Apps Packages/FuretKit/Sources/FuretKit Packages/FuretKit/Tests
swift format lint --strict --recursive --parallel Apps Packages/FuretKit/Sources/FuretKit Packages/FuretKit/Tests
cargo run --release -p furet-core --example bench_list -- <dir>          # listing and sort timings
cargo run --release -p furet-core --example bench_search -- <dir> [query,query...]  # walk and query timings, top results
FURET_DIR=<dir> FURET_BENCH=1 build/DerivedData/Build/Products/Release/Furet.app/Contents/MacOS/Furet  # after a -configuration Release build
scripts/release.sh [--publish]                                           # signed, notarized DMG and appcast
```

Joris runs the app himself: build it, but don't launch it to try things by hand (the bench and snapshot modes, which quit on their own, are fine).

## References

- `../scovia`: Joris's other native Mac app, the reference for the XcodeGen and local package layout.
- The dropped nsh prototype, for reference: this repo's history (commit 7e4e8fc).
- `../strata-files`: MIT Swift/AppKit file manager (instant search, folder sizes, dual pane). Inspiration, code reusable with attribution.
- `../spacedrive`: Rust core with SQLite FTS5 index, BLAKE3 content ids, file watchers. README says Apache-2.0 since 2026-03-24 but the site says FSL: check the license before copying any code.
