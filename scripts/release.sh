#!/usr/bin/env bash
# Builds a release of the version in project.yml: archives, signs with Developer ID, notarizes
# and staples the app and its DMG, then writes the Sparkle appcast. Everything lands in
# build/release/<version>. With --publish, also creates the GitHub release v<version>.
#
# Needs the notarytool profile "furet-notary" and the Sparkle key "furet" in the keychain, and uv
# for dmgbuild, which lays out the DMG window from scripts/dmg.
set -euo pipefail
cd "$(dirname "$0")/.."

readonly NOTARY_PROFILE=furet-notary
readonly SPARKLE_ACCOUNT=furet
readonly REPO=furet-app/furet

publish=false
case "${1:-}" in
  --publish) publish=true ;;
  "") ;;
  *) echo "usage: scripts/release.sh [--publish]" >&2; exit 2 ;;
esac

version=$(awk -F'"' '/MARKETING_VERSION:/ { print $2 }' project.yml)
build=$(awk -F'"' '/CURRENT_PROJECT_VERSION:/ { print $2 }' project.yml)
tag="v$version"
out="build/release/$version"
dmg="$out/Furet-$version.dmg"

if $publish; then
  [[ -z "$(git status --porcelain)" ]] || { echo "error: commit your changes first" >&2; exit 1; }
  ! gh release view "$tag" --repo "$REPO" >/dev/null 2>&1 || { echo "error: $tag is already released" >&2; exit 1; }
  git fetch --quiet origin
  git merge-base --is-ancestor HEAD origin/main || { echo "error: push $(git rev-parse --short HEAD) first" >&2; exit 1; }
fi

echo "==> Furet $version ($build)"
rm -rf "$out"
mkdir -p "$out"
xcodegen generate --quiet

echo "==> Archive"
xcodebuild -project Furet.xcodeproj -scheme Furet -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath build/DerivedData -archivePath "$out/Furet.xcarchive" -allowProvisioningUpdates \
  FURET_RELEASE_DATE="$(date -u +%F)" archive | xcbeautify --quiet

cat >"$out/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>V3N3ZQ3643</string>
</dict>
</plist>
EOF
xcodebuild -exportArchive -archivePath "$out/Furet.xcarchive" -exportPath "$out/export" \
  -exportOptionsPlist "$out/ExportOptions.plist" -allowProvisioningUpdates | xcbeautify --quiet
app="$out/export/Furet.app"
lipo -archs "$app/Contents/MacOS/Furet"

notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait | tee "$out/notary.log"
  grep -q "status: Accepted" "$out/notary.log"
}

# The app itself first, so a copy dragged out of the DMG also opens offline.
echo "==> Notarize the app"
ditto -c -k --keepParent "$app" "$out/Furet.zip"
notarize "$out/Furet.zip"
xcrun stapler staple "$app"

echo "==> DMG"
# dmgbuild lays out the window (background, icon positions) without scripting the Finder.
uvx --from dmgbuild==2.0.0 dmgbuild -s scripts/dmg/settings.py -D app="$app" Furet "$dmg"
codesign --sign "Developer ID Application" --timestamp "$dmg"
notarize "$dmg"
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"
spctl --assess --type execute --verbose "$app"

echo "==> Appcast"
feed="$out/feed"
mkdir "$feed"
cp "$dmg" "$feed/"
# Earlier releases stay listed.
curl -fsL "https://github.com/$REPO/releases/latest/download/appcast.xml" -o "$feed/appcast.xml" ||
  rm -f "$feed/appcast.xml"
build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast --account "$SPARKLE_ACCOUNT" \
  --download-url-prefix "https://github.com/$REPO/releases/download/$tag/" "$feed"

publish_command=(gh release create "$tag" "$dmg" "$feed/appcast.xml" --repo "$REPO"
  --target "$(git rev-parse HEAD)" --title "Furet $version" --generate-notes)
if $publish; then
  "${publish_command[@]}"
else
  echo "==> Built $dmg"
  echo "Publish it with: ${publish_command[*]}"
fi
