<p align="center">
  <img src=".github/assets/icon.png" width="128" height="128" alt="Furet">
</p>

<h1 align="center">Furet</h1>

<p align="center">
  A file manager for macOS that finds files as you type.<br>
  Native AppKit app on a Rust core.
</p>

<p align="center">
  <a href="https://furet.app">Website</a> ·
  <a href="https://github.com/furet-app/furet/releases/latest">Download</a> ·
  <a href="https://furet.app/changelog">Changelog</a>
</p>

<p align="center">
  <a href="https://github.com/furet-app/furet/releases/latest"><img src="https://img.shields.io/github/v/release/furet-app/furet" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-FSL--1.1--MIT-blue" alt="License: FSL-1.1-MIT"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-1C1D20?logo=apple&logoColor=white" alt="macOS 15 or later">
</p>

---

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/readme-hero-dark.png">
    <source media="(prefers-color-scheme: light)" srcset=".github/assets/readme-hero-light.png">
    <img alt="Furet searching a Documents folder for inv 26, the sidebar beside it: a hundred invoices from every client folder, found as the query was typed" src=".github/assets/readme-hero-light.png" width="900">
  </picture>
</p>

Spotlight searches the whole Mac. Furet searches the folder in front of you and every folder under it, on each keystroke, across hundreds of thousands of files. Words go in any order: `acme inv 26` finds the 2026 invoices in the Acme folder. And each folder keeps its own sort, in every window and tab.

## What Furet does

- **Search where you are**: names that match come before paths that do, and results update as you type.
- **One sort per folder**: Downloads by date added out of the box, so what you just downloaded comes first, projects by name, remembered for good, with a default for the folders you never sorted.
- **Folders open in the list**: the arrow next to a folder shows what it holds without leaving the one you are in.
- **Go to Folder learns where you go**: ⌘P (or ⇧⌘G, as in Finder), type part of a name, the folders you open most come first.
- **What you expect from your Mac**: tabs, Quick Look and a preview of the selection at the side, Get Info, drag and drop, Compress, Share, Eject, and undo for file operations.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/readme-go-to-folder-dark.png">
    <source media="(prefers-color-scheme: light)" srcset=".github/assets/readme-go-to-folder-light.png">
    <img alt="Go to Folder: typing acme lists the Acme Studio folders opened most, the 2026 invoices first, over a Documents folder with Clients and Taxes open in the list" src=".github/assets/readme-go-to-folder-light.png" width="900">
  </picture>
</p>

**Furet Pro** adds folder sizes in the list, two panes side by side, batch rename and search inside files.

## Download

Download the DMG from [furet.app](https://furet.app) or the [latest release](https://github.com/furet-app/furet/releases/latest). Furet needs macOS 15 or later and updates itself. Linux and Windows come later, on the same Rust core.

## Development

A Rust core (`crates/furet-core`) under a native UI per platform: Swift and AppKit on macOS.

Needs Xcode, Rust (`rustup target add x86_64-apple-darwin` for universal Release builds), [XcodeGen](https://github.com/yonaskolb/XcodeGen) and [just](https://github.com/casey/just).

```sh
just project               # Rust static library + Swift bindings, then Furet.xcodeproj: once after cloning
open Furet.xcodeproj       # the Furet scheme rebuilds the core before each build
just check                 # what CI runs: Rust and Swift lint and tests, the app's build
just                       # every recipe
```

## License

Source-available under [FSL-1.1-MIT](LICENSE): each release becomes MIT two years after it ships.
