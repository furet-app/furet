# Furet

A fast file manager for macOS (Linux and Windows later): fuzzy search scoped to where you are, and one sort per folder that stays put whatever the view.

A Rust core (`crates/furet-core`) under a native UI per platform: Swift/AppKit on macOS.

## Development

Needs Xcode, Rust (`rustup target add x86_64-apple-darwin` for universal Release builds), [XcodeGen](https://github.com/yonaskolb/XcodeGen) and [just](https://github.com/casey/just).

```sh
just project               # Rust static library + Swift bindings, then Furet.xcodeproj: once after cloning
open Furet.xcodeproj       # the Furet scheme rebuilds the core before each build
just check                 # what CI runs: Rust and Swift lint and tests, the app's build
just                       # every recipe
```

## Releases

`scripts/release.sh` builds a signed and notarized DMG and the Sparkle appcast for the version in `project.yml`; `--publish` puts them in a GitHub release. It needs a Developer ID certificate, a `notarytool` keychain profile named `furet-notary` and the Sparkle signing key `furet` in the keychain.

## License

[FSL-1.1-MIT](LICENSE): source available, converts to MIT two years after each release.
