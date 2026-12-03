#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$SCRIPT_DIR/src"
OUT_DIR="$SCRIPT_DIR/build"
mkdir -p "$OUT_DIR"

OUT_DYLIB="$OUT_DIR/libAgarParity.dylib"

xcrun --sdk iphoneos clang++ \
  -arch arm64 \
  -miphoneos-version-min=13.0 \
  -ObjC++ \
  -std=c++17 \
  -fobjc-arc \
  -dynamiclib \
  -install_name "@rpath/libAgarParity.dylib" \
  -framework Foundation \
  -framework UIKit \
  -framework CoreGraphics \
  -framework QuartzCore \
  -framework Network \
  -framework AVFoundation \
  -O2 -Wall -Wextra \
  "$SRC_DIR/AgarParityConfig.mm" \
  "$SRC_DIR/AgarAudioEngine.mm" \
  "$SRC_DIR/AgarMacroServerClient.mm" \
  "$SRC_DIR/AgarOfflineAndUnlockHooks.mm" \
  "$SRC_DIR/AgarGameplayAndModMenu.mm" \
  "$SRC_DIR/AgarParityEntry.mm" \
  -o "$OUT_DYLIB"

echo "=== Built $OUT_DYLIB ==="
codesign --force --sign - "$OUT_DYLIB"
codesign -dvv "$OUT_DYLIB" 2>&1
file "$OUT_DYLIB"
otool -L "$OUT_DYLIB"
nm -u "$OUT_DYLIB" | head -n 40
