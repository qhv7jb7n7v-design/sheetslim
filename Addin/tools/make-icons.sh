#!/bin/bash
# Makes the icons of the Excel add-in from the icon of the app. macOS only (sips).
# Usage: make-icons.sh [folder], by default Addin/icons.
set -euo pipefail
cd "$(dirname "$0")/../.."

source_icon="App/Sources/Assets.xcassets/AppIcon.appiconset/icon_1024.png"
out="${1:-Addin/icons}"
sizes=(16 20 24 32 40 48 64 80)

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$out"

# The icon of the app has 100 transparent pixels on each side, as macOS asks. On the ribbon
# they would only make a 16-pixel picture smaller.
sips --cropToHeightWidth 824 824 "$source_icon" --out "$work/tile.png" >/dev/null
for size in "${sizes[@]}"; do
  sips --resampleHeightWidth "$size" "$size" "$work/tile.png" --out "$out/icon-$size.png" >/dev/null
  echo "$out/icon-$size.png"
done
