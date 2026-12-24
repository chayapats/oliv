#!/usr/bin/env bash
# Build one OLIV release, ready to publish. It never uploads to GitHub; the
# commands for that are printed at the end.
#
#   bash scripts/release.sh X.Y.Z BUILD                 the real thing
#   bash scripts/release.sh X.Y.Z BUILD --dry-run       no Apple, no signing key
#
#   --app OLIV.app      package this app instead of building one
#   --default-server    build OLIV_DEFAULT_API_URL from release.local.env into
#                       the app; without it, a release has no server address
#
# BUILD is the number Sparkle compares. It has to be above the one on GitHub,
# and both numbers have to be in macos/project.yml: if they are not, the script
# writes them there and stops, so that the release is always a committed state.
#
# Leaves in dist/ (a dry run: in dist/dry-run/):
#   OLIV-X.Y.Z.dmg            signed, notarized, stapled
#   OLIV.dmg                  the same file, for the address that never changes
#   appcast.xml               the update feed, signed for Sparkle
#   RELEASE_NOTES_X.Y.Z.md    the text of the GitHub release
#   BUILD-INFO.txt            commit, sizes and checksums
#
# Signing: a "Developer ID Application" certificate in the keychain (or
# OLIV_SIGN_IDENTITY). Notarization, once per machine:
#   xcrun notarytool store-credentials oliv-notary --apple-id … --team-id … --password …
# or OLIV_NOTARY_APPLE_ID, OLIV_NOTARY_TEAM_ID and OLIV_NOTARY_PASSWORD.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build"; DIST="$ROOT/dist"; SCRIPTS="$ROOT/scripts"
PROJECT="$ROOT/macos/project.yml"; NOTARY_PROFILE=oliv-notary
REPO=chayapats/oliv
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[33mWARNING: %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[31mSTOP: %s\033[0m\n' "$*" >&2; exit 1; }

VERSION="${1:-}"; BUILD_NUMBER="${2:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || die "usage: bash scripts/release.sh X.Y.Z BUILD [--dry-run] [--app OLIV.app] [--default-server]"
shift 2
DRY=0 APP="" SERVER_OPTION=()
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --app) APP="${2:-}"; shift; [ -d "$APP/Contents" ] || die "no app at '$APP'" ;;
    --default-server) SERVER_OPTION=(--default-server) ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done
[ "$DRY" = 0 ] || DIST="$DIST/dry-run"
# In a dry run a missing condition is a warning, so that the rest gets tried.
need() { if [ "$DRY" = 1 ]; then warn "$*"; else die "$*"; fi; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/oliv-release.XXXXXX")"; KEYS="$(mktemp -d)"; MOUNT=""
cleanup() { [ -z "$MOUNT" ] || hdiutil detach "$MOUNT" >/dev/null 2>&1 || true; rm -rf "$WORK" "$KEYS"; }
trap cleanup EXIT

step "1. Before building"
[ "$(uname -m)" = arm64 ] || die "a release is built on Apple Silicon"
for tool in xcodegen jq rg xmllint; do command -v "$tool" >/dev/null || die "$tool is missing (brew install xcodegen ripgrep jq)"; done
setting() { sed -n "s/^ *$1: *//p" "$PROJECT" | head -1; }
if [ "$(setting MARKETING_VERSION)" != "$VERSION" ] || [ "$(setting CURRENT_PROJECT_VERSION)" != "$BUILD_NUMBER" ]; then
  was="$(setting MARKETING_VERSION) ($(setting CURRENT_PROJECT_VERSION))"
  if [ "$DRY" = 1 ]; then warn "macos/project.yml says $was, not $VERSION ($BUILD_NUMBER)"
  else
    sed -i '' -E "s/^( *MARKETING_VERSION:).*/\1 $VERSION/; s/^( *CURRENT_PROJECT_VERSION:) *[0-9].*/\1 $BUILD_NUMBER/" "$PROJECT"
    die "macos/project.yml said $was. It now says $VERSION ($BUILD_NUMBER): commit it and run this again"
  fi
fi
[ -z "$(git -C "$ROOT" status --porcelain)" ] || need "there are uncommitted changes; a release is built from a commit"
COMMIT="$(git -C "$ROOT" rev-parse HEAD)"
bash "$SCRIPTS/release_notes.sh" "$VERSION" --html > "$WORK/notes.html" || die "CHANGELOG.md has no text for $VERSION"
grep -qF "## [$VERSION] — $(date +%F)" "$ROOT/CHANGELOG.md" || warn "CHANGELOG.md does not give today as the date of $VERSION"
SPARKLE="$(awk '$1 == "Sparkle:" {found = 1} found && $1 == "exactVersion:" {print $2; exit}' "$PROJECT")"
[ -n "$SPARKLE" ] || die "no Sparkle version in macos/project.yml"
PUBLIC_KEY="$(setting SUPublicEDKey)"

INSTALLED="$(curl -fsSL --max-time 30 "https://github.com/$REPO/releases/latest/download/appcast.xml" 2>/dev/null \
  | xmllint --xpath "string(//*[local-name()='version'])" - 2>/dev/null || true)"
[ -n "$INSTALLED" ] || { need "cannot read the published update feed"; INSTALLED=0; }
[ "$(printf '%s\n%s\n' "$INSTALLED" "$BUILD_NUMBER" | sort -V | tail -1)" = "$BUILD_NUMBER" ] && [ "$INSTALLED" != "$BUILD_NUMBER" ] \
  || need "build $BUILD_NUMBER is not above $INSTALLED, which is on GitHub: nobody would get the update"
echo "    commit $COMMIT, Sparkle $SPARKLE, on GitHub now: build $INSTALLED"
bash "$SCRIPTS/check_model_online.sh" || need "the model cannot be downloaded as the app expects"

IDENTITY="${OLIV_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
NOTARY=()
if [[ "$IDENTITY" != "Developer ID Application"* ]]; then
  need "no Developer ID Application certificate: Apple would refuse the app on other Macs"
  IDENTITY="${IDENTITY:--}"
elif [ "$DRY" = 0 ]; then
  if [ -n "${OLIV_NOTARY_APPLE_ID:-}" ] && [ -n "${OLIV_NOTARY_TEAM_ID:-}" ] && [ -n "${OLIV_NOTARY_PASSWORD:-}" ]; then
    NOTARY=(--apple-id "$OLIV_NOTARY_APPLE_ID" --team-id "$OLIV_NOTARY_TEAM_ID" --password "$OLIV_NOTARY_PASSWORD")
  else NOTARY=(--keychain-profile "$NOTARY_PROFILE"); fi
  xcrun notarytool history "${NOTARY[@]}" >/dev/null 2>&1 || die "no way to reach Apple's notary service (see the top of this script)"
fi

if [ -z "$APP" ]; then
  step "2. Build the app"
  # A release is built from this commit alone, not from parts of an earlier build.
  [ -z "${OLIV_READY_HELPER:-}" ] || need "OLIV_READY_HELPER is a shortcut for test builds"
  xcrun metal -v >/dev/null 2>&1 || die "the Metal compiler is missing: xcodebuild -downloadComponent MetalToolchain"
  [ "$DRY" = 1 ] || rm -rf "${OLIV_DERIVED_DATA:-$BUILD/DerivedData}/Build" "${CARGO_TARGET_DIR:-$BUILD/rust-target}/release"
  if [ "${#SERVER_OPTION[@]}" -gt 0 ] && [ -f "$ROOT/release.local.env" ]; then set -a; . "$ROOT/release.local.env"; set +a
  else OLIV_DEFAULT_API_URL=""; fi
  OLIV_DEFAULT_API_URL="${OLIV_DEFAULT_API_URL:-}"
  [ -z "$OLIV_DEFAULT_API_URL" ] || [[ "$OLIV_DEFAULT_API_URL" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[^[:space:]@]*)?$ ]] \
    || die "OLIV_DEFAULT_API_URL must be an https:// address with a host"
  export OLIV_DEFAULT_API_URL
  # A dry run never touches the certificate.
  [ "$DRY" = 0 ] || IDENTITY=-
  (. "$SCRIPTS/release_flags.sh"; OLIV_SIGN_IDENTITY="$IDENTITY" bash "$SCRIPTS/build_app.sh")
  APP="$BUILD/OLIV.app"
else
  step "2. Use the app at $APP"
  ditto "$APP" "$WORK/OLIV.app"; APP="$WORK/OLIV.app"
fi

step "3. Check the app"
CHECK=(--version "$VERSION" --build "$BUILD_NUMBER" ${SERVER_OPTION[@]+"${SERVER_OPTION[@]}"})
[ "$DRY" = 0 ] || CHECK+=(--draft-model --unsigned)
bash "$SCRIPTS/check_bundle.sh" "$APP" "${CHECK[@]}" || need "the app is not fit to publish"

# Apple's answer decides; notarytool itself exits 0 when the answer is no.
notarize() {
  local answer="$WORK/notary.json"
  xcrun notarytool submit "$1" "${NOTARY[@]}" --wait --output-format json > "$answer"
  if [ "$(jq -r .status "$answer")" != Accepted ]; then
    xcrun notarytool log "$(jq -r .id "$answer")" "${NOTARY[@]}" >&2 || true
    die "Apple did not accept $(basename "$1"): $(jq -r .status "$answer")"
  fi
}
if [ "$DRY" = 0 ]; then
  step "4. Notarize the app"
  # The app gets its own ticket: a copy that Sparkle installs, or one taken
  # out of the disk image, then opens on a Mac without internet too.
  ditto -c -k --keepParent "$APP" "$WORK/OLIV.zip"
  notarize "$WORK/OLIV.zip"
  xcrun stapler staple -q "$APP"
else step "4. Notarize the app: left out in a dry run"; fi

step "5. Make the disk image"
mkdir -p "$DIST"; DMG="$DIST/OLIV-$VERSION.dmg"; rm -f "$DMG" "$DIST/OLIV.dmg" "$DIST/appcast.xml"
bash "$SCRIPTS/build_dmg.sh" "$APP" "$DMG" "OLIV $VERSION"
if [ "$IDENTITY" != - ] && [ "$DRY" = 0 ]; then
  codesign --force --timestamp -s "$IDENTITY" "$DMG"
  notarize "$DMG"
  xcrun stapler staple -q "$DMG"
  xcrun stapler validate -q "$DMG"
  spctl -a -vv -t open --context context:primary-signature "$DMG" || die "Gatekeeper does not accept the disk image"
fi

step "6. Check what is inside the disk image"
hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -plist > "$WORK/image.plist" 2>/dev/null
MOUNT="$(xmllint --xpath "string(//key[.='mount-point']/following-sibling::string[1])" "$WORK/image.plist" 2>/dev/null)"
[ "$(readlink "$MOUNT/Applications")" = /Applications ] || die "no link to Applications in the disk image"
bash "$SCRIPTS/check_bundle.sh" "$MOUNT/OLIV.app" "${CHECK[@]}" >/dev/null || need "the app in the disk image is not fit to publish"
hash_of() { codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'; }
[ "$(hash_of "$MOUNT/OLIV.app")" = "$(hash_of "$APP")" ] || die "the app in the disk image is not the one that was built"
if [ "$DRY" = 0 ]; then
  xcrun stapler validate -q "$MOUNT/OLIV.app"
  spctl -a -vv -t exec "$MOUNT/OLIV.app" || die "Gatekeeper does not accept the app"
fi
hdiutil detach "$MOUNT" >/dev/null 2>&1 && MOUNT=""

step "7. Make the update feed"
TOOLS="$BUILD/cache/sparkle-$SPARKLE"
if [ ! -x "$TOOLS/bin/generate_appcast" ]; then
  mkdir -p "$TOOLS"
  curl -fSL --retry 3 -o "$WORK/sparkle.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE/Sparkle-$SPARKLE.tar.xz"
  tar -xJf "$WORK/sparkle.tar.xz" -C "$TOOLS"
fi
if [ "$DRY" = 1 ]; then
  head -c 32 /dev/urandom | base64 > "$KEYS/key"; CHECK_KEY=-
  warn "signed with a throwaway key: no installed OLIV accepts this feed"
else
  # generate_keys made the key, so it may read it without a keychain question.
  # The copy lives in a private folder of this user until the script ends.
  "$TOOLS/bin/generate_keys" -x "$KEYS/key" >/dev/null 2>&1 && [ -s "$KEYS/key" ] || die "the Sparkle signing key is not in this keychain"
  CHECK_KEY="$PUBLIC_KEY"
fi
mkdir "$WORK/feed"; cp "$DMG" "$WORK/feed/"; cp "$WORK/notes.html" "$WORK/feed/OLIV-$VERSION.html"
"$TOOLS/bin/generate_appcast" "$WORK/feed" --ed-key-file "$KEYS/key" --link "https://github.com/$REPO" \
  --download-url-prefix "https://github.com/$REPO/releases/download/v$VERSION/"
rm -f "$KEYS/key"
cp "$WORK/feed/appcast.xml" "$DIST/appcast.xml"
swift "$SCRIPTS/check_appcast.swift" "$DIST/appcast.xml" "$DMG" "$CHECK_KEY" "$VERSION" "$BUILD_NUMBER" "$INSTALLED" || need "the update feed is wrong"

step "8. Write it down"
cp "$DMG" "$DIST/OLIV.dmg"
SHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"; SIZE="$(stat -f %z "$DMG")"
bash "$SCRIPTS/release_notes.sh" "$VERSION" --github "$SHA" > "$DIST/RELEASE_NOTES_$VERSION.md"
{ echo "OLIV $VERSION ($BUILD_NUMBER)$([ "$DRY" = 0 ] || echo ' DRY RUN, not for publishing')"
  echo "commit  $COMMIT"; echo "size    $SIZE bytes"; echo "sha256  $SHA"
  echo "cdhash  $(hash_of "$APP")"; echo "model   $(jq -r '"\(.repo) at \(.revision)"' "$ROOT/models/oliv-x1.json")"; } | tee "$DIST/BUILD-INFO.txt"
if [ "$DRY" = 1 ]; then printf '\nDry run finished. dist/dry-run/ holds test files: do not publish them.\n'; exit 0; fi
cat <<EOF

Ready in dist/. First try dist/OLIV-$VERSION.dmg on another Mac. Then:
  bash scripts/stamp_release.sh $VERSION dist/OLIV-$VERSION.dmg     # website and citation: commit the result
  gh release create v$VERSION --repo $REPO --draft --target $COMMIT --title "OLIV $VERSION" \\
    --notes-file dist/RELEASE_NOTES_$VERSION.md dist/OLIV-$VERSION.dmg dist/OLIV.dmg dist/appcast.xml
The draft needs $COMMIT to be on GitHub, on any branch. Once it is on main:
  gh release edit v$VERSION --repo $REPO --draft=false --latest
  bash scripts/check_published.sh $VERSION dist/OLIV-$VERSION.dmg
EOF
