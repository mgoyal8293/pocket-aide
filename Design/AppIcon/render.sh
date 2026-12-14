#!/usr/bin/env bash
# Renders the app icon artwork in this folder into the 1024 px PNGs the asset catalog names.
# The SVGs are the only source of the icon; the PNGs are made in CI and never committed.
# Needs rsvg-convert (Homebrew: brew install librsvg).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
out="$here/../../Aide/Assets.xcassets/AppIcon.appiconset"

for appearance in light dark tinted; do
  png="$out/AppIcon-$appearance.png"
  rsvg-convert --width 1024 --height 1024 --format png \
    --output "$png" "$here/AppIcon-$appearance.svg"
  # The asset catalog takes exactly 1024 x 1024.
  test "$(sips -g pixelWidth "$png" | awk '/pixelWidth/ {print $2}')" = 1024
  test "$(sips -g pixelHeight "$png" | awk '/pixelHeight/ {print $2}')" = 1024
  echo "Rendered $png"
done
