#!/usr/bin/env bash
# Assemble a self-contained Rust + native MLX app. Build and developer tooling are native.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build"
DERIVED="${OLIV_DERIVED_DATA:-$BUILD/DerivedData}"
APP="$BUILD/OLIV.app"
bash "$ROOT/scripts/check_native_sources.sh"
bash "$ROOT/scripts/build_native.sh"
xcodebuild -project "$ROOT/macos/OLIV.xcodeproj" -scheme OLIV -configuration Release \
  -derivedDataPath "$DERIVED" ${OLIV_SOURCE_PACKAGES:+-clonedSourcePackagesDirPath "$OLIV_SOURCE_PACKAGES"} \
  OLIV_DEFAULT_API_URL="${OLIV_DEFAULT_API_URL:-}" build
rm -rf "$APP"
cp -R "$DERIVED/Build/Products/Release/OLIV.app" "$APP"
RT="$APP/Contents/Resources/oliv-runtime"
mkdir -p "$RT/bin"
cp -R "$BUILD/native-runtime/." "$RT/bin/"
bash "$ROOT/scripts/collect_licenses.sh" "${OLIV_SOURCE_PACKAGES:-$DERIVED/SourcePackages}/checkouts" "$RT/licenses"
# Include Swift's compatibility dylibs for the macOS 14 deployment target.
xcrun swift-stdlib-tool --copy --scan-executable "$RT/bin/oliv-inference" \
  --scan-executable "$APP/Contents/MacOS/OLIV" --destination "$APP/Contents/Frameworks" --platform macosx
# A newer macOS has these libraries itself, so a missing one is only noticed on
# an older Mac, where the program then does not start at all.
for program in "$APP/Contents/MacOS/OLIV" "$RT/bin/oliv-sidecar" "$RT/bin/oliv-inference"; do
  for library in $(otool -L "$program" | awk '$1 ~ /^@rpath\// {print substr($1, 8)}'); do
    [ -e "$APP/Contents/Frameworks/$library" ] || { echo "$(basename "$program") needs $library, which is not in the app" >&2; exit 1; }
  done
done
# The app downloads its model from this list.
cmp "$ROOT/models/oliv-x1.json" "$APP/Contents/Resources/oliv-x1.json"
IDENTITY="${OLIV_SIGN_IDENTITY:-Apple Development}"
if [ "$IDENTITY" != - ] && ! security find-identity -p codesigning -v | /usr/bin/grep -q "$IDENTITY"; then
  echo "Signing identity unavailable; using ad-hoc" >&2
  IDENTITY=-
fi
while IFS= read -r -d '' library; do
  codesign --force --options runtime -s "$IDENTITY" "$library"
done < <(find "$APP/Contents/Frameworks" -type f -name '*.dylib' -print0)
# Native helpers need no JIT, executable-memory or library-validation exception.
for helper in oliv-sidecar oliv-inference; do
  codesign --force --options runtime -s "$IDENTITY" "$RT/bin/$helper"
done
FW="$APP/Contents/Frameworks/Sparkle.framework"
if [ -d "$FW" ]; then
  FWV="$FW/Versions/Current"
  for xpc in "$FWV"/XPCServices/*.xpc; do
    [ -e "$xpc" ] || continue
    codesign --force --options runtime --preserve-metadata=entitlements -s "$IDENTITY" "$xpc"
  done
  codesign --force --options runtime -s "$IDENTITY" "$FWV/Autoupdate"
  codesign --force --options runtime -s "$IDENTITY" "$FWV/Updater.app"
  codesign --force --options runtime -s "$IDENTITY" "$FW"
fi
codesign --force --options runtime --entitlements "$ROOT/macos/OLIV.entitlements" -s "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
# Tripwire: the distributable cannot accidentally contain the old runtime.
if find "$RT" \( -iname '*python*' -o -name '*.py' -o -name '*.pyc' \) -print -quit | /usr/bin/grep -q .; then
  echo "Python unexpectedly present in the app runtime" >&2; exit 1
fi
printf '{"id":1,"cmd":"ping"}\n' | "$RT/bin/oliv-sidecar"
printf '{"id":1,"cmd":"ping"}\n' | "$RT/bin/oliv-inference"
codesign --verify --deep --strict "$APP"
du -sh "$APP" "$RT"
