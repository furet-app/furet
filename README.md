# Furet

A fast file manager for macOS (Linux and Windows later): fuzzy search scoped to where you are, and one sort per folder that stays put whatever the view.

Built in Rust with [Native Shell](https://nsh.dev).

## Development

```sh
cargo test --workspace     # core tests
nsh run                    # run the app, rebuilds on change
nsh package --target macos # build Furet.app into .nsh/out/
```

## License

[FSL-1.1-MIT](LICENSE): source available, converts to MIT two years after each release.
