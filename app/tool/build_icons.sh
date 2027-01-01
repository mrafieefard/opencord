#!/usr/bin/env bash
# Rebuilds assets/fonts/Solar.ttf, the app's icon font, and its constants from
# the Solar icon set (480 Design, CC-BY 4.0), as published by
# https://solar-icons.dev. Run from app/ after changing the list of icons in
# tool/build_icons.py. It also rebuilds assets/fonts/SolarChannels.ttf, the
# icons a channel can be given (tool/build_channel_icons.py):
#
#   tool/build_icons.sh
#
# It needs python3, curl and dart, and keeps its downloads in .dart_tool/.
set -euo pipefail

version=2.8.0
sha256=f2c1bfddd9909f6d9339bb9ece148ba5797fb4a3dcb16632f97610d90d4bb7ce

cd "$(dirname "$0")/.."
work=$PWD/.dart_tool/solar/$version
mkdir -p "$work"
python3 -m venv "$work/venv"
"$work/venv/bin/pip" install -q fonttools==4.69.1 picosvg==0.23.0 skia-pathops==0.9.2
archive=$work/static.tgz
[ -f "$archive" ] || curl -fsSL -o "$archive" \
  "https://registry.npmjs.org/@solar-icons/static/-/static-$version.tgz"
echo "$sha256  $archive" | sha256sum -c -
tar -xzf "$archive" -C "$work" package/dist/icons \
  package/dist/metadata-descriptions.json
"$work/venv/bin/python3" tool/build_icons.py "$work/package/dist/icons"
"$work/venv/bin/python3" tool/build_channel_icons.py "$work/package/dist/icons"
dart format lib/ui/theme/oc_icons.dart lib/ui/theme/oc_icon_states.dart lib/ui/theme/oc_icon_parts.dart \
  lib/ui/theme/oc_channel_icons.dart \
  packages/opencord_plugin_host/lib/src/plugin_icons.dart
