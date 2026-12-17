set shell := ["bash", "-euo", "pipefail", "-c"]

swift_dirs := "Apps Packages/FuretKit/Sources/FuretKit Packages/FuretKit/Tests"
xcodebuild := "xcodebuild -project Furet.xcodeproj -destination 'platform=macOS' -derivedDataPath build/DerivedData"

# List the recipes.
default:
    @just --list

# What CI checks: Rust, then Swift and the app.
check: rust swift build

# Rust formatting, lints and tests.
rust:
    cargo fmt --all -- --check
    cargo clippy --workspace --all-targets -- -D warnings
    cargo test --workspace

# Swift formatting, then FuretKit's tests without the Xcode project.
swift: core
    swift format lint --strict --recursive --parallel {{ swift_dirs }}
    swift test --package-path Packages/FuretKit

# Format Rust and Swift in place.
fmt:
    cargo fmt --all
    swift format format --in-place --recursive --parallel {{ swift_dirs }}

# Build furet-ffi and generate its Swift bindings.
core:
    scripts/build-core.sh

# Generate Furet.xcodeproj from project.yml.
project: core
    xcodegen generate

# Build the app; extra arguments go to xcodebuild (-configuration Release, CODE_SIGNING_ALLOWED=NO...).
build *args: project
    {{ xcodebuild }} -scheme Furet {{ args }} build | xcbeautify

# FuretKit's tests through the Furet scheme.
test: project
    {{ xcodebuild }} -scheme Furet test | xcbeautify

# UI tests: real clicks, needs macOS Automation Mode and takes over the mouse.
ui-test: project
    {{ xcodebuild }} -scheme FuretUITests test | xcbeautify

# Build and open the Debug app in the background: just run FURET_STATE=memory, then scripts/furet state.
run *args:
    scripts/run.sh {{ args }}

# Scroll and sort timings of a Release build on a folder.
bench dir: (build "-configuration" "Release")
    FURET_DIR="{{ dir }}" FURET_BENCH=1 build/DerivedData/Build/Products/Release/Furet.app/Contents/MacOS/Furet

# furet.app: typecheck and build what CI builds (website/dist).
website:
    cd website && pnpm install --frozen-lockfile && pnpm typecheck && pnpm build

# Signed, notarized DMG and appcast; --publish creates the GitHub release.
release *args:
    scripts/release.sh {{ args }}
