#!/bin/bash
# Renders the README demo with the app's own drawing code and turns it into docs/demo.gif
# and docs/styles.png. Needs XcodeGen and ffmpeg (brew install xcodegen ffmpeg).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cd "$root"
xcodegen generate --quiet
xcodebuild -project Metrotoken.xcodeproj -scheme Metrotoken -configuration Debug \
    -derivedDataPath "$work/build" build -quiet

"$work/build/Build/Products/Debug/Metrotoken.app/Contents/MacOS/Metrotoken" --render-demo "$work/out"

mkdir -p docs
cp "$work/out/styles.png" docs/styles.png

# Two-pass palette for clean colors; hold the last frame for 2 s before looping.
ffmpeg -loglevel error -y -framerate 12 -i "$work/out/frames/%03d.png" \
    -vf "tpad=stop_mode=clone:stop_duration=2,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
    docs/demo.gif

echo "Wrote docs/demo.gif ($(du -h docs/demo.gif | cut -f1)) and docs/styles.png"
