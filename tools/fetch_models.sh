#!/usr/bin/env bash
# Downloads the MediaPipe hand model into the app's resources (docs/AIM_AND_VISUALS.md §4).
# The file is git-ignored; CI runs this before generating the Xcode project. The checksum
# pins the exact file; the model is Apache 2.0 (Google MediaPipe).
set -euo pipefail
cd "$(dirname "$0")/.."
URL="https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task"
SHA256="fbc2a30080c3c557093b5ddfc334698132eb341044ccee322ccf8bcf3607cde1"
OUT="App/Resources/Models/hand_landmarker.task"
mkdir -p "$(dirname "$OUT")"
if [ -f "$OUT" ] && echo "$SHA256  $OUT" | shasum -a 256 -c - >/dev/null 2>&1; then
  echo "hand model already present"
  exit 0
fi
curl -sSfL --retry 4 --retry-delay 3 -o "$OUT.part" "$URL"
echo "$SHA256  $OUT.part" | shasum -a 256 -c -
mv "$OUT.part" "$OUT"
ls -l "$OUT"
