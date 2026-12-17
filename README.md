# Furet

A fast file manager for macOS (Linux and Windows later): fuzzy search scoped to where you are, and one sort per folder that stays put whatever the view.

- **Search as you type** in the folder shown and everything under it: hundreds of thousands of items, results on each keystroke.
- **One sort per folder**, remembered, with a default for the others.
- **Folders open inline** in the list, Finder-style, and **Go to Folder** (⇧⌘G) ranks the folders you visit.
- Tabs, Quick Look, Get Info, drag and drop, and undo for file operations.

**Furet Pro** adds folder sizes in the list, two panes side by side, batch rename and search inside files.

## Install

Download the DMG of the [latest release](https://github.com/furet-app/furet/releases/latest). Furet needs macOS 15 or later and updates itself.

## Development

A Rust core (`crates/furet-core`) under a native UI per platform: Swift/AppKit on macOS.

Needs Xcode, Rust (`rustup target add x86_64-apple-darwin` for universal Release builds), [XcodeGen](https://github.com/yonaskolb/XcodeGen) and [just](https://github.com/casey/just).

```sh
just project               # Rust static library + Swift bindings, then Furet.xcodeproj: once after cloning
open Furet.xcodeproj       # the Furet scheme rebuilds the core before each build
just check                 # what CI runs: Rust and Swift lint and tests, the app's build
just                       # every recipe
```

## License

[FSL-1.1-MIT](LICENSE): source available, converts to MIT two years after each release.
