#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TD_DIR="$ROOT_DIR/vendor/tinydroid"
OUT_DIR="${1:-$ROOT_DIR/build/system-image}"

mkdir -p "$OUT_DIR"
# Resolve to an absolute path: packaging runs from inside the image dir,
# where a relative OUT_DIR (as passed by CI) would point somewhere else.
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
cd "$TD_DIR"

echo "==> Running TinyDroid setup.sh (downloads official AOSP Android 11 arm64-v8a image)..."
bash tools/dev/setup.sh -y

echo "==> Compiling TinyDroid Java framework services into image/..."
bash tools/dev/java.sh

echo "==> Packaging tinydroid-android11-image.zip (preserving symlinks)..."
ARCHIVE="$OUT_DIR/tinydroid-android11-image.zip"
rm -f "$ARCHIVE" "$ARCHIVE.sha256"
(
  cd "$TD_DIR/image"
  zip -ry -6 "$ARCHIVE" .
)
(
  cd "$OUT_DIR"
  sha256sum "tinydroid-android11-image.zip" > "tinydroid-android11-image.zip.sha256"
)

ls -lh "$OUT_DIR"
cat "$OUT_DIR/tinydroid-android11-image.zip.sha256"
