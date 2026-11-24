#!/usr/bin/env bash
set -euo pipefail

# Build Release Plane.app into dist/Plane.app (or custom output path as $1)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_APP="${1:-$ROOT/dist/Plane.app}"
SIGN_ID="${CODESIGN_IDENTITY:--}"
TMP_STAGE="/tmp/Plane_build_stage_$$"
trap 'rm -rf "$TMP_STAGE"' EXIT

echo "==> [1/3] Compiling Release binary (SwiftPM)..."
swift build --package-path "$ROOT" -c release
BIN_PATH="$(swift build --package-path "$ROOT" -c release --show-bin-path)/Plane"

echo "==> [2/3] Assembling clean app bundle in $TMP_STAGE..."
STAGE_APP="$TMP_STAGE/Plane.app"
mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources"
cp "$BIN_PATH" "$STAGE_APP/Contents/MacOS/Plane"
chmod +x "$STAGE_APP/Contents/MacOS/Plane"
cp "$ROOT/Resources/Info.plist" "$STAGE_APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$STAGE_APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/Resources/MenuBarIconTemplate.png" "$STAGE_APP/Contents/Resources/MenuBarIconTemplate.png"
printf 'APPL????' > "$STAGE_APP/Contents/PkgInfo"

echo "==> [3/3] Stripping xattrs & signing ($SIGN_ID)..."
xattr -cr "$STAGE_APP"
codesign --force --deep --sign "$SIGN_ID" "$STAGE_APP"
codesign --verify --deep --strict --verbose=2 "$STAGE_APP"

mkdir -p "$(dirname "$OUT_APP")"
rm -rf "$OUT_APP"
ditto --noextattr --norsrc "$STAGE_APP" "$OUT_APP"
xattr -cr "$OUT_APP" 2>/dev/null || true

SHORT_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$OUT_APP/Contents/Info.plist")"
BUILD_NUM="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$OUT_APP/Contents/Info.plist")"
echo "Done: $OUT_APP (V${SHORT_VER} build ${BUILD_NUM})"
