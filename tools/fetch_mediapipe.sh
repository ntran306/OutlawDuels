#!/usr/bin/env bash
# Downloads MediaPipe Tasks' prebuilt frameworks listed in Vendor/MediaPipeTasks/frameworks.txt,
# checks each zip's SHA-256 and unpacks it as Vendor/MediaPipeTasks/Frameworks/<target>.xcframework
# (docs/AIM_AND_VISUALS.md §4). Frameworks already in place are kept. Runs on macOS and Linux.
set -euo pipefail
cd "$(dirname "$0")/../Vendor/MediaPipeTasks"
mkdir -p Frameworks
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
grep -v '^#' frameworks.txt | while read -r name url checksum; do
  [ -n "$name" ] || continue
  if [ -d "Frameworks/$name.xcframework" ]; then
    echo "$name: present"
    continue
  fi
  zip="Frameworks/$name.zip"
  curl -sSfL --retry 5 --retry-delay 5 --connect-timeout 30 -o "$zip" "$url"
  got=$(sha "$zip")
  if [ "$got" != "$checksum" ]; then
    echo "$name: checksum $got, expected $checksum" >&2
    exit 1
  fi
  tmp=$(mktemp -d)
  unzip -q "$zip" -d "$tmp"
  found=$(find "$tmp" -maxdepth 2 -name '*.xcframework' -type d | head -n 1)
  [ -n "$found" ] || { echo "$name: no .xcframework in the zip" >&2; exit 1; }
  echo "$name: $(basename "$found") ($(du -sh "$zip" | cut -f1))"
  mv "$found" "Frameworks/$name.xcframework"
  rm -rf "$tmp" "$zip"
done
