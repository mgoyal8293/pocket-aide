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
  echo "Rendered $png"
done
