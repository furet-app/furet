# furet

## Layout

- `crates/furet-core`: the UI-free core (listing with folders expanded inline, sorting, file operations, search by name and inside files, Go to Folder, folder sizes, the SQLite store), shared by every platform's UI.
- `crates/furet-ffi`: its UniFFI surface for Swift. Listings stay in Rust and are immutable (a sort returns a new one sharing the entries), so the UI sorts off the main thread and pulls only the rows it shows.
- `Packages/FuretKit`: local package with the AppKit UI (`FuretKit`), the generated bindings (`FuretCore`), the core as a binary target (`FuretFFI`) and the tests (`FuretKitTests`, Swift Testing, also run by the Furet scheme).
- `Apps/macOS`: thin app target: creates the `AppController` and, in Release builds only, Sparkle's updater.
- State lives in `~/Library/Application Support/<bundle id>/state.sqlite`.
- `brand`: the logo and the app icon (`Apps/macOS/Furet.icon`), all drawn by `brand/make.py`; usage in `brand/README.md`.
- `website`: furet.app, Astro and Tailwind, its own pnpm project. The home page's demo searches a made-up folder (`demo-tree.ts`) with a port of the app's ranking (`fuzzy.ts`): keep it in step with `fuzzy.rs` and `search.rs`. The download link and the changelog come from GitHub's releases at build time, so redeploy the site after each release. Dev server: `portcall up website` (:5195). Deployed by `.github/workflows/website-deploy.yml` (Docker image, Dokploy).

## Rules

- `project.yml` is the source of truth for the Xcode project. `Furet.xcodeproj` is generated and gitignored: run `xcodegen generate` after cloning, after every change to `project.yml` and after adding or removing a file under `Apps/`. Never edit the project in Xcode's UI.
- `scripts/build-core.sh` builds furet-ffi and generates the Swift bindings (both gitignored). The Furet scheme runs it before each build; run it by hand once after cloning, before `xcodegen generate`.
- Debug builds are `app.furet.dev` ("Furet Dev"): they never share defaults, state or privacy permissions with an installed Furet, and never update themselves. Hardened runtime, no App Sandbox.
- Swift 6 with `NonisolatedNonsendingByDefault` and `InferIsolatedConformances`; the app, `FuretKit` and its tests default to `MainActor`, `FuretCore` stays nonisolated.
- UI strings in English through `String(localized:bundle: .module)`; every new one gets its French in `Localizable.xcstrings`.
- The search matcher (`fuzzy.rs`) is our own fzf v1 port, chosen over nucleo and frizbee after a benchmark on 400k paths: same ranking as nucleo, better than frizbee on paths, no dependency.
- SQLite is the system library on macOS and Linux, bundled only on Windows: bundling it adds ~3 MB to the universal binary.
- Table performance: cells lay out by hand (Auto Layout in 100+ cells costs ~15 ms per reload), sorts and search results refill the realized rows instead of `reloadData`, nothing in a cell touches the disk. Budgets in Release: on 100k entries, scroll at 120 fps with no frame over 8.4 ms; on 400k items, a search keystroke under ~20 ms with the redraw. Measure with `FURET_BENCH` before and after table or search changes.

## Checking changes in the app

Check every UI change in the running app, not only in unit tests:

- `scripts/run.sh [--no-build] [FURET_VAR=value...]` builds the Debug app and opens it in the background (output in `build/run.log`); add `FURET_STATE=memory` to leave the dev state untouched.
- `scripts/furet <command>` drives it through a socket (Debug builds only, `Control.swift`): `state` (windows, tabs, sidebar, focus, Go to Folder, sheets, other windows as JSON), `rows`, `go`, `select`, `menu`, `key cmd+shift+g`, `type`, `press <button>`, `pick <item>`, `wait`, `size <width> <height>`, `appearance light|dark|system`, `snapshot <png>`, `render <png> [title]`, `quit`. Add a command there when a check needs one.
- With the screen locked or asleep the app never becomes active: menus and shortcuts still reach the front window through the socket, `snapshot` captures nothing and `render` draws the window from the app instead (without the sidebar's vibrancy).
- `FuretUITests` (its own scheme) clicks and types in the app with XCTest: double-click, tabs, Go to Folder, search, folders shown inline, Get Info. It needs macOS Automation Mode, takes over the mouse while it runs, and works with the screen locked.

## Dev servers

The website's dev server runs under portcall (`portcall.json`). Never start it yourself (no `pnpm dev`).

- `portcall status`: what runs, on which port. Check it before assuming a server is down.
- `portcall up website`: start it if it isn't running; it waits for the port and prints the log tail if the server crashes.
- `portcall restart website`: after changing config or dependencies.
- `portcall logs website --errors`, `--since 2m`, `-n 200`: its output.

## Releases

`scripts/release.sh` builds the version in `project.yml`: bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` (what Sparkle compares) for every release. It notarizes and staples the app and its DMG (laid out by dmgbuild through `uvx`, from `scripts/dmg`), writes the appcast and leaves everything in `build/release/<version>`; `--publish` creates the GitHub release `v<version>` from a clean, pushed `HEAD`. It needs the notarytool profile `furet-notary` and the Sparkle EdDSA key `furet` in the keychain. Installed apps read `releases/latest/download/appcast.xml` of `furet-app/furet`.

Furet Pro is sold through Polar: its license-key API is public, so the app holds no token, only the organization, benefit and checkout link in `Polar.swift` (Polar's sandbox in Debug builds). `release.sh` stamps the release date in `Info.plist` (`FuretReleaseDate`): a license unlocks Pro in the versions released within a year of its purchase.

## Launch environment

- `FURET_DIR=<dir>`: opens only that folder instead of the windows of last time.
- `FURET_BENCH=1`: scrolls 1200 frames, sorts by each key, prints `BENCH` lines and quits; `FURET_BENCH=sort` only sorts, for Instruments.
- `FURET_SEARCH=<query>`: types a search once the walk is done; with `FURET_BENCH=1`, prints keystroke timings.
- `FURET_SNAPSHOT=<png>`: captures the window and quits.
- `FURET_STATE=<file>|memory`: another state file, or none.
- `FURET_CONTROL=<socket>`: the control socket `scripts/run.sh` sets (Debug builds only).

Bench and snapshot runs use an in-memory store, so they never change what is remembered.

## Commands

`just` lists the recipes (`Justfile`); CI (`.github/workflows/ci.yml`) runs `just rust` on Linux, `just rust`, `just swift` and `just build` on macOS, and typechecks and builds the website. Run `just check` before handing a change over.

```bash
just check                         # what CI runs: Rust fmt, clippy, tests; Swift lint and tests; the app
just fmt                           # rustfmt and swift format, in place
just core && just project          # bindings, then Furet.xcodeproj: once after cloning
just build [-configuration Release] [-allowProvisioningUpdates]
just test                          # FuretKit's tests through the Furet scheme (`just swift` runs them without Xcode)
just ui-test                       # UI tests, real clicks
just run FURET_STATE=memory && scripts/furet state  # the Debug app, driven from the shell
just bench <dir>                   # Release build, FURET_BENCH=1 on <dir>
just release [--publish]           # signed, notarized DMG and appcast
just website                       # typecheck and build furet.app
cargo run --release -p furet-core --example bench_list -- <dir>          # listing and sort timings
cargo run --release -p furet-core --example bench_search -- <dir> [query,query...] [--contents]  # walk and query timings, top results
```

The Rust tests also run on Linux, where there are no packages (`.app` and the like are plain folders): keep macOS-only expectations behind `cfg!(target_os = "macos")`.
