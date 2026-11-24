#!/usr/bin/env bash
set -euo pipefail

# Build Plane-V<short>-build-<build>.dmg (internal) or Plane-<version>.dmg (release)
# Usage:
#   ./scripts/build_dmg.sh                  # reads CFBundleShortVersionString & CFBundleVersion from Resources/Info.plist
#   ./scripts/build_dmg.sh "" ~/Desktop     # custom output dir, using Info.plist version
#   ./scripts/build_dmg.sh 1.0.0 ~/Desktop  # sets CFBundleShortVersionString=1.0.0 for formal release
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLIST="$ROOT/Resources/Info.plist"

if [ $# -ge 1 ] && [ -n "$1" ]; then
    SHORT_VER="$1"
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $SHORT_VER" "$PLIST"
    DISPLAY_VER="$SHORT_VER"
    FILE_VER="$SHORT_VER"
else
    SHORT_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
    BUILD_NUM="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
    DISPLAY_VER="V${SHORT_VER} build ${BUILD_NUM}"
    FILE_VER="V${SHORT_VER}-build-${BUILD_NUM}"
fi

OUT_DIR="${2:-$ROOT/dist}"
OUT_DMG="$OUT_DIR/Plane-$FILE_VER.dmg"
VOL_NAME="Plane $DISPLAY_VER"
WORK_TMP="/tmp/Plane_dmg_work_$$"
RW_DMG="$WORK_TMP/rw.dmg"
FINAL_TMP_DMG="$WORK_TMP/final.dmg"
BG_DIR="$WORK_TMP/bg"
BM_FILE="$WORK_TMP/bg_bookmark.bin"
VOL=""

cleanup() {
    if [ -n "$VOL" ] && [ -d "$VOL" ]; then
        hdiutil detach "$VOL" -force >/dev/null 2>&1 || true
    fi
    rm -rf "$WORK_TMP"
}
trap cleanup EXIT
mkdir -p "$WORK_TMP" "$BG_DIR" "$OUT_DIR"

echo "==> [1/5] Building & signing Plane.app ($DISPLAY_VER)..."
"$ROOT/scripts/build_app.sh" "$WORK_TMP/Plane.app"

echo "==> [2/5] Rendering Retina HiDPI installer background..."
swift "$ROOT/scripts/make_dmg_bg.swift" "$DISPLAY_VER" "$BG_DIR"
tiffutil -cathidpicheck "$BG_DIR/bg_1x.png" "$BG_DIR/bg_2x.png" -out "$BG_DIR/background.tiff"

echo "==> [3/5] Creating & populating HFS+ staging DMG..."
hdiutil create -size 45m -fs HFS+ -volname "$VOL_NAME" -ov "$RW_DMG"
ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
DEV="$(echo "$ATTACH_OUT" | awk '/Apple_HFS/{print $1; exit}')"
VOL="$(echo "$ATTACH_OUT" | awk -F'\t' '/\/Volumes\//{print $NF; exit}')"

ditto --noextattr --norsrc "$WORK_TMP/Plane.app" "$VOL/Plane.app"
xattr -cr "$VOL/Plane.app"
codesign --verify --deep --strict "$VOL/Plane.app"

ln -s /Applications "$VOL/Applications"

mkdir -p "$VOL/.background"
cp "$BG_DIR/background.tiff" "$VOL/.background/background.tiff"
SetFile -a V "$VOL/.background"
chflags hidden "$VOL/.background"

cp "$WORK_TMP/Plane.app/Contents/Resources/AppIcon.icns" "$VOL/.VolumeIcon.icns"
SetFile -a V "$VOL/.VolumeIcon.icns"
chflags hidden "$VOL/.VolumeIcon.icns"
SetFile -a C "$VOL"

mkdir -p "$VOL/.fseventsd"
touch "$VOL/.fseventsd/no_log"
SetFile -a V "$VOL/.fseventsd"
chflags hidden "$VOL/.fseventsd"

echo "==> [4/5] Generating Foundation Bookmark & binary .DS_Store..."
swift - "$VOL/.background/background.tiff" "$BM_FILE" <<'SWIFT'
import Foundation
let args = CommandLine.arguments
let bm = try URL(fileURLWithPath: args[1]).bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
try bm.write(to: URL(fileURLWithPath: args[2]))
SWIFT
python3 "$ROOT/scripts/write_ds_store.py" "$VOL" "$VOL_NAME" "$BM_FILE"

rm -rf "$VOL/.Trashes" "$VOL/.Spotlight-V100" "$VOL/.TemporaryItems" 2>/dev/null || true
sync

echo "==> [5/5] Converting to compressed UDZO DMG & verifying..."
hdiutil detach "$DEV"
VOL=""
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -ov -o "$FINAL_TMP_DMG"
hdiutil verify "$FINAL_TMP_DMG"

cp -f "$FINAL_TMP_DMG" "$OUT_DMG"
xattr -d com.apple.quarantine "$OUT_DMG" 2>/dev/null || true
ls -lh "$OUT_DMG"
echo "Done: $OUT_DMG"
