#!/usr/bin/env bash
# Installs Blender for building the models (docs/AIM_AND_VISUALS.md §7.1) on Linux x64:
# the newest release of the pinned LTS series from blender.org, checked against the
# checksum file published beside it. Prints the path of the blender binary.
set -euo pipefail
SERIES="${BLENDER_SERIES:-4.5}"
BASE="https://download.blender.org/release/Blender${SERIES}"
DEST="${BLENDER_DIR:-$HOME/blender}"
listing=$(curl -sSfL --retry 4 "$BASE/")
file=$(printf '%s' "$listing" | grep -o "blender-${SERIES}\.[0-9]*-linux-x64\.tar\.xz" | sort -V | uniq | tail -n 1)
[ -n "$file" ] || { echo "no Linux build listed in $BASE" >&2; exit 1; }
version=${file#blender-}; version=${version%-linux-x64.tar.xz}
mkdir -p "$DEST"
cd "$DEST"
curl -sSfL --retry 4 -o "$file" "$BASE/$file"
sums=$(curl -sSfL --retry 4 "$BASE/blender-${version}.sha256" || true)
expected=$(printf '%s\n' "$sums" | grep " $file\$" | cut -d' ' -f1 || true)
[ -n "$expected" ] || { echo "no checksum published for $file" >&2; exit 1; }
echo "$expected  $file" | sha256sum -c - >&2
tar -xf "$file"
echo "$DEST/${file%.tar.xz}/blender"
