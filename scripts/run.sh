#!/usr/bin/env bash
# Builds the Debug app (Furet Dev) and opens it in the background, listening for scripts/furet.
# Arguments: FURET_* variables for the app (FURET_DIR=~/x FURET_STATE=memory...), and
# --no-build to skip the build. A copy started earlier is quit first. Its output goes to
# build/run.log.
set -euo pipefail
cd "$(dirname "$0")/.."

readonly app="$PWD/build/DerivedData/Build/Products/Debug/Furet.app"
readonly socket="${FURET_CONTROL:-${TMPDIR:-/tmp}/furet-control.sock}"
readonly log="$PWD/build/run.log"

build=true
envs=(--env "FURET_CONTROL=$socket")
for arg in "$@"; do
  case $arg in
    --no-build) build=false ;;
    FURET_*=*) envs+=(--env "$arg") ;;
    *) echo "usage: scripts/run.sh [--no-build] [FURET_VAR=value...]" >&2; exit 2 ;;
  esac
done

if $build; then
  xcodebuild -project Furet.xcodeproj -scheme Furet -configuration Debug -destination "platform=macOS,arch=$(uname -m)" \
    -derivedDataPath build/DerivedData -allowProvisioningUpdates build | xcbeautify --quiet
fi

pkill -f "$app/Contents/MacOS/Furet" && sleep 0.5 || true
rm -f "$socket"
mkdir -p build
open -n -a "$app" "${envs[@]}" --stdout "$log" --stderr "$log"
# Ready once a window is key: keys sent before that are lost. With the screen locked the app
# never becomes active, so a window shown for 2 s will do: the socket then acts without focus.
shown=0
for _ in $(seq 100); do
  state=$([[ -S $socket ]] && scripts/furet state 2>/dev/null || true)
  if grep -q '"key" : true' <<<"$state" || { grep -q '"tabs"' <<<"$state" && ((++shown > 20)); }; then
    scripts/furet wait >/dev/null
    echo "Furet Dev is running: scripts/furet help"
    exit 0
  fi
  sleep 0.1
done
echo "error: Furet Dev shows no window after 10 s, see $log" >&2
exit 1
