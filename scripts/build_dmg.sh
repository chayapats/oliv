#!/usr/bin/env bash
# Styled installer using hdiutil and a native Swift Finder metadata writer.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${1:?usage: build_dmg.sh APP OUTPUT VOLUME_NAME}"
OUTPUT="${2:?missing output path}"
VOLUME="${3:?missing volume name}"
TOOL="$ROOT/build/native-tools/oliv-dmg"
[ -d "$APP" ] || { echo "App bundle does not exist" >&2; exit 1; }
if [ ! -x "$TOOL" ]; then
  swift build --package-path "$ROOT/tools/dmg" --configuration release
  mkdir -p "$ROOT/build/native-tools"
  cp "$ROOT/tools/dmg/.build/release/oliv-dmg" "$TOOL"
fi
# A bare `mktemp -d` ignores TMPDIR on macOS and fills the internal disk.
OLIV_DMG_TEMP="$(mktemp -d "${TMPDIR:-/tmp}/oliv-dmg.XXXXXX")"
OLIV_DMG_MOUNT=""
# Something on the Mac (Spotlight, Finder) may still be looking at the volume.
eject() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if hdiutil detach "$OLIV_DMG_MOUNT" >/dev/null 2>&1; then OLIV_DMG_MOUNT=""; return 0; fi
    sleep 2
  done
  echo "Could not eject $OLIV_DMG_MOUNT" >&2; return 1
}
cleanup() {
  [ -z "$OLIV_DMG_MOUNT" ] || eject || true
  rm -rf "$OLIV_DMG_TEMP"
}
trap cleanup EXIT
mkdir -p "$OLIV_DMG_TEMP/staging/.background" "$(dirname "$OUTPUT")"
ditto "$APP" "$OLIV_DMG_TEMP/staging/OLIV.app"
ln -s /Applications "$OLIV_DMG_TEMP/staging/Applications"
cp "$ROOT/assets/dmg/bg.tiff" "$OLIV_DMG_TEMP/staging/.background/bg.tiff"
cp "$APP/Contents/Resources/AppIcon.icns" "$OLIV_DMG_TEMP/staging/.VolumeIcon.icns"
hdiutil create -srcfolder "$OLIV_DMG_TEMP/staging" -format UDRW -volname "$VOLUME" "$OLIV_DMG_TEMP/scratch.dmg" >/dev/null
# macOS picks the place, under /Volumes: mounting inside TMPDIR is refused
# ("Permission denied") when that is on an external disk without owners.
hdiutil attach "$OLIV_DMG_TEMP/scratch.dmg" -nobrowse -noautoopen -plist > "$OLIV_DMG_TEMP/attached.plist" 2>/dev/null
OLIV_DMG_MOUNT="$(xmllint --xpath "string(//key[.='mount-point']/following-sibling::string[1])" "$OLIV_DMG_TEMP/attached.plist" 2>/dev/null)"
[ -d "$OLIV_DMG_MOUNT/OLIV.app" ] || { echo "The new disk image did not mount" >&2; exit 1; }
"$TOOL" layout "$OLIV_DMG_MOUNT"
xcrun SetFile -a C "$OLIV_DMG_MOUNT"
eject
hdiutil convert "$OLIV_DMG_TEMP/scratch.dmg" -format UDZO -o "$OLIV_DMG_TEMP/final.dmg" >/dev/null
hdiutil verify "$OLIV_DMG_TEMP/final.dmg" >/dev/null
mv "$OLIV_DMG_TEMP/final.dmg" "$OUTPUT"
printf 'Created %s\n' "$OUTPUT"
