#!/bin/sh
# Builds furet-ffi as a static library and generates its Swift bindings into
# Packages/FuretKit (FuretFFI.xcframework + Sources/FuretCore/FuretFFI.swift).
# Runs as the Xcode scheme's pre-build action; outputs are only rewritten when
# they change, so an unchanged core costs no Swift rebuild.
set -eu
cd "$(dirname "$0")/.."
export PATH="$HOME/.cargo/bin:$PATH"

kit=Packages/FuretKit
gen=target/furet-ffi-bindings

# Release builds of the app are universal; Debug ones only need this Mac's architecture.
if [ "${CONFIGURATION:-Debug}" = Release ]; then
  triples="aarch64-apple-darwin x86_64-apple-darwin"
else
  triples="$(uname -m | sed 's/arm64/aarch64/')-apple-darwin"
fi
libs=""
for triple in $triples; do
  cargo build --release --package furet-ffi --lib --target "$triple" --quiet
  libs="$libs target/$triple/release/libfuret_ffi.a"
done
lib=target/furet-ffi/libfuret_ffi.a
mkdir -p "$(dirname "$lib")"
# shellcheck disable=SC2086
lipo -create $libs -output "$lib.new"
cmp -s "$lib.new" "$lib" && rm "$lib.new" || mv "$lib.new" "$lib"

rm -rf "$gen" && mkdir -p "$gen/include"
cargo run --release --package furet-ffi --features bindgen --bin uniffi-bindgen --quiet -- \
  generate --library "$lib" --language swift --out-dir "$gen" >/dev/null
mv "$gen/furet_ffiFFI.h" "$gen/include/"
mv "$gen/furet_ffiFFI.modulemap" "$gen/include/module.modulemap"

mkdir -p "$kit/Sources/FuretCore"
cmp -s "$gen/furet_ffi.swift" "$kit/Sources/FuretCore/FuretFFI.swift" ||
  cp "$gen/furet_ffi.swift" "$kit/Sources/FuretCore/FuretFFI.swift"

framework="$kit/FuretFFI.xcframework"
stamp="$framework/.source"
current="$(stat -f %m "$lib") $(cksum <"$gen/include/furet_ffiFFI.h")"
if [ ! -f "$stamp" ] || [ "$(cat "$stamp")" != "$current" ]; then
  rm -rf "$framework"
  xcodebuild -quiet -create-xcframework -library "$lib" -headers "$gen/include" -output "$framework"
  echo "$current" >"$stamp"
fi
