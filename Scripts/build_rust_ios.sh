#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

TARGET="${1:-aarch64-apple-ios}"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-15.0}"

echo "==> Building iapk-bridge for $TARGET (iOS deployment target $IPHONEOS_DEPLOYMENT_TARGET)..."
rustup target add "$TARGET" >/dev/null 2>&1 || true

# Ensure C compiler (cc crate for sqlite3.c) targets the iPhoneOS SDK cleanly
if [ "$TARGET" = "aarch64-apple-ios" ]; then
  SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
  export CC_aarch64_apple_ios="$(xcrun --sdk iphoneos -f clang)"
  export AR_aarch64_apple_ios="$(xcrun --sdk iphoneos -f ar)"
  export CFLAGS_aarch64_apple_ios="-arch arm64 -isysroot $SDK_PATH -miphoneos-version-min=$IPHONEOS_DEPLOYMENT_TARGET"
fi

cargo build --release -p iapk-bridge --target "$TARGET"

mkdir -p Vendor/iAPKCore
cp "target/$TARGET/release/libiapk_core.a" Vendor/iAPKCore/libiapk_core.a
ls -lh Vendor/iAPKCore/libiapk_core.a
