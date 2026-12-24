#!/usr/bin/env bash
# Is this OLIV.app fit to give to strangers? Reads only. Prints every problem
# and exits 1 if there is one; lines marked "note" are for a person to read.
#
#   bash scripts/check_bundle.sh OLIV.app [--version X.Y.Z] [--build N]
#        [--draft-model]     a manifest that still says "main" is only a note
#        [--unsigned]        an ad-hoc signature is only a note
#        [--default-server]  a server address built into the app is only a note
#
# release.sh runs it on the built app and again on the app inside the disk
# image; scripts/test_check_bundle.sh tests it.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${1:-}"; [ -d "$APP/Contents" ] || { echo "usage: check_bundle.sh OLIV.app [options]" >&2; exit 2; }
APP="${APP%/}"; shift
VERSION="" BUILD_NUMBER="" DRAFT_MODEL=0 UNSIGNED=0 DEFAULT_SERVER=0
while [ $# -gt 0 ]; do
  case "$1" in
    --version) VERSION="${2:-}"; shift ;;
    --build) BUILD_NUMBER="${2:-}"; shift ;;
    --draft-model) DRAFT_MODEL=1 ;;
    --unsigned) UNSIGNED=1 ;;
    --default-server) DEFAULT_SERVER=1 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
PROBLEMS=0
bad()  { printf 'PROBLEM  %s\n' "$*"; PROBLEMS=$((PROBLEMS + 1)); }
note() { printf 'note     %s\n' "$*"; }
bad_unless() { if [ "$1" = 1 ]; then shift; note "$*"; else shift; bad "$*"; fi; }
plist() { /usr/libexec/PlistBuddy -c "Print $1" "$APP/Contents/Info.plist" 2>/dev/null || true; }
short() { printf '%s' "${1#"$APP"/Contents/}"; }

# --- What the app says about itself -----------------------------------------
[ "$(plist CFBundleIdentifier)" = com.oliv.app ] || bad "bundle id is '$(plist CFBundleIdentifier)', not com.oliv.app: 0.2.2 would not update to it"
[ -z "$VERSION" ] || [ "$(plist CFBundleShortVersionString)" = "$VERSION" ] || bad "version is $(plist CFBundleShortVersionString), expected $VERSION"
[ -z "$BUILD_NUMBER" ] || [ "$(plist CFBundleVersion)" = "$BUILD_NUMBER" ] || bad "build is $(plist CFBundleVersion), expected $BUILD_NUMBER"
[ "$(plist LSMinimumSystemVersion)" = 14.0 ] || bad "minimum macOS is '$(plist LSMinimumSystemVersion)', not 14.0"
[ -n "$(plist NSMicrophoneUsageDescription)" ] || bad "no text for the microphone question"
for language in en th; do
  ls "$APP/Contents/Resources/$language.lproj"/Localizable.strings* >/dev/null 2>&1 || bad "no $language interface texts"
done
server="$(plist OLIVDefaultAPIURL)"
[ -z "$server" ] || bad_unless "$DEFAULT_SERVER" "every new install would start with the server address $server"

# --- Updates (Sparkle) -------------------------------------------------------
FW="$APP/Contents/Frameworks/Sparkle.framework"
if [ -x "$FW/Versions/Current/Sparkle" ]; then
  [ -x "$FW/Versions/Current/Autoupdate" ] || bad "Sparkle has no Autoupdate"
  [ -d "$FW/Versions/Current/Updater.app" ] || bad "Sparkle has no Updater.app"
  otool -L "$APP/Contents/MacOS/OLIV" 2>/dev/null | grep -q Sparkle.framework || bad "the app does not load Sparkle, so it would never look for updates"
else
  bad "Sparkle.framework is missing"
fi
[ "$(plist SUFeedURL)" = https://github.com/chayapats/oliv/releases/latest/download/appcast.xml ] || bad "wrong update address: '$(plist SUFeedURL)'"
[ "$(plist SUEnableAutomaticChecks)" = true ] || bad "automatic update checks are off"
key="$(sed -n 's/^ *SUPublicEDKey: *//p' "$ROOT/macos/project.yml" | head -1)"
[ -n "$key" ] && [ "$(plist SUPublicEDKey)" = "$key" ] || bad "the update key is not the one in macos/project.yml"

# --- The model list ----------------------------------------------------------
manifests="$(find "$APP/Contents/Resources" -type f -name oliv-x1.json)"
case "$(printf '%s' "$manifests" | grep -c .)" in
  1)
    if jq -e '.format == 1 and (.repo | test("^[^/ ]+/[^/ ]+$")) and (.files | length > 0) and
        all(.files[]; .bytes > 0 and (.sha256 | test("^[0-9a-f]{64}$")) and
          (.path | (startswith("/") or test("\\.\\.") or test(" ")) | not))' "$manifests" >/dev/null 2>&1; then
      revision="$(jq -r .revision "$manifests")"
      [[ "$revision" =~ ^[0-9a-f]{40}$ ]] || bad_unless "$DRAFT_MODEL" "the model list points at '$revision', not at one fixed commit"
      cmp -s "$manifests" "$ROOT/models/oliv-x1.json" || bad "the model list differs from models/oliv-x1.json"
      note "model: $(jq -r '"\(.repo), \(.files | length) files, \([.files[].bytes] | add) bytes"' "$manifests")"
    else
      bad "the model list is damaged"
    fi ;;
  0) bad "the model list (oliv-x1.json) is missing" ;;
  *) bad "more than one model list" ;;
esac

# --- Things that must not travel --------------------------------------------
while IFS= read -r file; do bad "does not belong in the app: $(short "$file")"; done < <(find "$APP/Contents" \
  \( -name '*.onnx' -o -name '*.safetensors' -o -name '*.wav' -o -name '*.py' -o -name '*.pyc' -o -name '.DS_Store' \
     -o -name '*.dSYM' -o -name '.env*' -o -name '*.key' -o -iname '*onnxruntime*' \) -not -path '*/licenses/*')
while IFS= read -r link; do
  target="$(readlink "$link")"
  case "$target" in /*) bad "link out of the app: $(short "$link") -> $target" ;; esac
  [ -e "$link" ] || bad "broken link: $(short "$link")"
done < <(find "$APP/Contents" -type l)
size=$(du -sm "$APP" | cut -f1); note "size: $size MB"
[ "$size" -le 250 ] || bad "$size MB is too big: are weights inside?"

# --- Licences: of everything that is in the app, and of nothing else --------
LICENSES="$APP/Contents/Resources/oliv-runtime/licenses"
expected="$(awk '!/^ *#/ && NF && $3 != "-" {print $3}' "$ROOT/scripts/licenses.txt")"
while IFS= read -r name; do [ -s "$LICENSES/$name" ] || bad "the licence file $name is missing"; done <<<"$expected"
while IFS= read -r file; do
  grep -qxF -- "${file##*/}" <<<"$expected" || bad "a licence file of something that is not in the app: ${file##*/}"
done < <(find "$LICENSES" -maxdepth 1 -type f 2>/dev/null)
if crates="$(bash "$ROOT/scripts/linked_crates.sh" 2>/dev/null)" && [ -n "$crates" ]; then
  indexed="$(sed -nE 's/^- ([^ ]+) ([^ :]+):.*/\1 \2/p' "$LICENSES/rust/INDEX.md" 2>/dev/null)"
  while read -r crate version; do
    grep -qxF -- "$crate $version" <<<"$indexed" || bad "the Rust crate $crate $version is not in the licence list"
    case "$crate" in oliv-*) ;; *) [ -n "$(find "$LICENSES/rust" -name "$crate-$version-*" -size +0 2>/dev/null)" ] || bad "no licence file of the Rust crate $crate $version" ;; esac
  done <<<"$crates"
  while IFS= read -r crate; do
    [ -z "$crate" ] || grep -qxF -- "$crate" <<<"$crates" || bad "the licence list names a Rust crate that is not in the app: $crate"
  done <<<"$indexed"
else
  bad "cargo cannot say which Rust crates are in the app, so their licences are not checked"
fi

# This machine's folders and names, read from the machine, never written here.
names=("$HOME")
for name in "$(scutil --get LocalHostName 2>/dev/null)" "$(git config user.email 2>/dev/null)"; do
  case "$name" in ''|*@users.noreply.github.com) ;; *) names+=("$name") ;; esac
done
while IFS= read -r -d '' file; do
  found="$(LC_ALL=C grep -aoE '(/Users/|/Volumes/)[A-Za-z0-9][A-Za-z0-9 ._-]*(/[A-Za-z0-9._-]+)?' "$file" | grep -vE '^/Users/(runner|Shared)(/|$)' | sort | uniq -c | sort -rn)"
  [ -z "$found" ] || bad "folders of the build machine in $(short "$file"): $(printf '%s' "$found" | awk '{n += $1} END {printf "%d, such as ", n}')$(printf '%s\n' "$found" | awk 'NR == 1 {$1 = ""; sub(/^ /, ""); print}')"
  for name in "${names[@]}"; do
    LC_ALL=C grep -aqF -- "$name" "$file" && bad "a private name of this machine or its owner in $(short "$file")"
  done
done < <(find "$APP/Contents" -type f -print0)

# --- Programs: runs on every Apple Silicon Mac from macOS 14, and is signed --
# Swift libraries that macOS 14 has in /usr/lib/swift. A newer one, such as
# Synchronization (macOS 15), may only be asked for weakly.
MACOS14_SWIFT=" Core Darwin Dispatch Foundation CoreFoundation ObjectiveC os IOKit Metal QuartzCore AppKit CoreGraphics
 CoreImage CoreData CoreMedia CoreAudio CoreLocation CoreMIDI AVFoundation Accelerate Compression NaturalLanguage Network
 XPC simd OSLog System Spatial UniformTypeIdentifiers Observation Distributed RegexBuilder _Concurrency _StringProcessing "
in_macos14() { local n="${1##*/libswift}"; n="${n%.dylib}"; [[ "$MACOS14_SWIFT" =~ [[:space:]]"$n"[[:space:]] ]]; }
search_paths() { otool -arch arm64 -l "$1" 2>/dev/null | awk '$1 == "cmd" {r = $2 == "LC_RPATH"} r && $1 == "path" {sub(/^ *path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print}'; }
# The libraries a program asks for that the loader of macOS 14 would not find.
# Looks where the loader looks; what only this newer macOS has does not count.
missing_libraries() {
  local file="$1" here program line library weak root found
  here="$(dirname "$file")"; program="$APP/Contents/MacOS"
  [ "$(otool -arch arm64 -hv "$file" 2>/dev/null | awk '/EXECUTE/ {print 1; exit}')" != 1 ] || program="$here"
  while IFS= read -r line; do
    library="${line%% (compat*}"; weak=0; case "$line" in *", weak)") weak=1 ;; esac
    found=0
    case "$library" in
      /usr/lib/swift/*) { [ "$weak" = 1 ] || in_macos14 "$library"; } && found=1 ;;
      @executable_path/*) [ -e "$program/${library#@executable_path/}" ] && found=1 ;;
      @loader_path/*) [ -e "$here/${library#@loader_path/}" ] && found=1 ;;
      @rpath/*)
        while IFS= read -r root; do
          case "$root" in
            /usr/lib/swift) in_macos14 "$library" && found=1 ;;
            @executable_path*) [ -e "$program${root#@executable_path}/${library#@rpath/}" ] && found=1 ;;
            @loader_path*) [ -e "$here${root#@loader_path}/${library#@rpath/}" ] && found=1 ;;
          esac
        done < <(search_paths "$file"; [ "$program" = "$here" ] || search_paths "$APP/Contents/MacOS/OLIV") ;;
      *) found=1 ;;
    esac
    [ "$found" = 1 ] || printf '%s\n' "$library"
  done < <(otool -arch arm64 -L "$file" 2>/dev/null | sed -n 's/^\t//p' | grep -vF "$(otool -arch arm64 -D "$file" 2>/dev/null | sed -n 2p | grep . || echo '<no name of its own>') (compat")
}
# The promise that dictation on this Mac stays on it: only the app itself connects.
# (MLX in the helper has sockets for work across several computers, never used here.)
uses() { nm -u "$APP/Contents/Resources/oliv-runtime/bin/$1" 2>/dev/null | grep -E "$2" >/dev/null; }
uses oliv-sidecar '_getaddrinfo$|_connect$|NSURLSession' && bad "oliv-sidecar can use the network"
uses oliv-inference 'NSURLSession|CFHTTP|_nw_|_SSL_' && bad "oliv-inference can use the network"
team() { codesign -dvv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
TEAM="$(team "$APP/Contents/MacOS/OLIV")"
while IFS= read -r -d '' file; do
  file -b "$file" | grep -q Mach-O || continue
  name="$(short "$file")"
  lipo -archs "$file" 2>/dev/null | grep -qw arm64 || bad "$name is not built for Apple Silicon"
  minimum="$(vtool -arch arm64 -show-build "$file" 2>/dev/null | awk '$1 == "minos" {print $2; exit}')"
  case "$minimum" in ''|1[0-3]|1[0-3].*|14|14.0) ;; *) bad "$name needs macOS $minimum" ;; esac
  outside="$(otool -arch arm64 -L "$file" 2>/dev/null | awk '/^\t/ {print $1}' | grep -vE '^(/usr/lib/|/System/Library/|@rpath/|@executable_path/|@loader_path/)' | head -1)"
  [ -z "$outside" ] || bad "$name needs a library that strangers do not have: $outside"
  while IFS= read -r library; do bad "$name needs $library, which is neither in the app nor in macOS 14"; done < <(missing_libraries "$file")
  signature="$(codesign -dvv "$file" 2>&1)"
  if printf '%s' "$signature" | grep -q 'Authority=Developer ID Application'; then
    printf '%s' "$signature" | grep -qE 'flags=.*runtime' || bad "$name has no hardened runtime: Apple refuses it"
    printf '%s' "$signature" | grep -qxF "TeamIdentifier=$TEAM" || bad "$name is signed by somebody else than the app: macOS refuses to load it"
    printf '%s' "$signature" | grep -q '^Timestamp=' || bad "$name has no secure timestamp: Apple refuses it"
  else
    bad_unless "$UNSIGNED" "$name is not signed with a Developer ID"
  fi
  codesign -d --entitlements - --xml "$file" 2>/dev/null | grep -q get-task-allow && bad "$name can be debugged (get-task-allow): Apple refuses it"
done < <(find "$APP/Contents" -type f -print0)
[ "$(lipo -archs "$APP/Contents/MacOS/OLIV" 2>/dev/null)" = arm64 ] || bad "MacOS/OLIV also claims to run on Intel Macs, where OLIV cannot work"
codesign --verify --deep --strict "$APP" 2>/dev/null || bad "the signature does not verify"

if [ "$PROBLEMS" = 0 ]; then echo "Bundle check passed: $(plist CFBundleShortVersionString) ($(plist CFBundleVersion))"; exit 0; fi
echo "Bundle check failed: $PROBLEMS problem(s)" >&2; exit 1
