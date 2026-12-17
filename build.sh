#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Unquarantine"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
MIN_MACOS="13.0"
UNIVERSAL=false

for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=true ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: $0 [--universal]" >&2
      exit 1
      ;;
  esac
done

echo "==> Building $APP_NAME (universal=$UNIVERSAL)..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

COMMON_FLAGS=(
  -O
  -framework AppKit
  -framework Foundation
  -framework UniformTypeIdentifiers
)

if [[ "$UNIVERSAL" == true ]]; then
  ARM_BIN="$BUILD_DIR/${APP_NAME}-arm64"
  X64_BIN="$BUILD_DIR/${APP_NAME}-x86_64"
  swiftc "${COMMON_FLAGS[@]}" -target "arm64-apple-macosx${MIN_MACOS}" "$ROOT_DIR"/Sources/*.swift -o "$ARM_BIN"
  swiftc "${COMMON_FLAGS[@]}" -target "x86_64-apple-macosx${MIN_MACOS}" "$ROOT_DIR"/Sources/*.swift -o "$X64_BIN"
  lipo -create -output "$MACOS_DIR/$APP_NAME" "$ARM_BIN" "$X64_BIN"
  rm -f "$ARM_BIN" "$X64_BIN"
else
  swiftc "${COMMON_FLAGS[@]}" "$ROOT_DIR"/Sources/*.swift -o "$MACOS_DIR/$APP_NAME"
fi

# Copy Info.plist
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"

# Generate AppIcon.icns if iconutil is available
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
if command -v iconutil >/dev/null 2>&1; then
  swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICONSET_DIR"
  iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
  rm -rf "$ICONSET_DIR"
fi

# Ad-hoc sign so macOS treats it cleanly as a locally signed app
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Built successfully: $APP_BUNDLE"
file "$MACOS_DIR/$APP_NAME"
