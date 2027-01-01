#!/usr/bin/env bash
# Rebuilds assets/fonts/Twemoji.ttf, the colour font every emoji in the app is
# drawn with, from Twemoji's SVGs (graphics: CC-BY 4.0). Run from app/:
#
#   tool/build_emoji_font.sh
#
# It needs python3 and curl, takes some fifteen minutes, and keeps its
# downloads and tools in .dart_tool/. The font is COLR/CPAL version 0:
# vector outlines in flat colours (checked on Linux; Windows and macOS not yet).
set -euo pipefail

# jdecked/twemoji, the maintained fork of twitter/twemoji.
tag=v17.0.3
sha256=a0855654b633045ae2337537e77f1bb4361162f7fcd910e613eaab1d6d9c5fca

cd "$(dirname "$0")/.."
work=$PWD/.dart_tool/twemoji/$tag
mkdir -p "$work"
python3 -m venv "$work/venv"
"$work/venv/bin/pip" install -q nanoemoji==0.16.0 picosvg==0.23.0
archive=$work/twemoji.tar.gz
[ -f "$archive" ] || curl -fsSL -o "$archive" \
  "https://codeload.github.com/jdecked/twemoji/tar.gz/refs/tags/$tag"
echo "$sha256  $archive" | sha256sum -c -
tar -xzf "$archive" -C "$work" "twemoji-${tag#v}/assets/svg"
PATH=$work/venv/bin:$PATH nanoemoji --color_format glyf_colr_0 \
  --family Twemoji --output_file Twemoji.ttf --build_dir "$work/build" \
  "$work/twemoji-${tag#v}"/assets/svg/*.svg
cp "$work/build/Twemoji.ttf" assets/fonts/Twemoji.ttf
