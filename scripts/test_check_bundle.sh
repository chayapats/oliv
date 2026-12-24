#!/usr/bin/env bash
# Tests check_bundle.sh, check_appcast.swift and release_notes.sh on a tiny
# made-up OLIV.app: one good copy, then one fault at a time.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/oliv-check.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
# The checks read the real project file and the real model list, with a fixed revision.
mkdir -p "$WORK/repo/scripts" "$WORK/repo/macos" "$WORK/repo/models"
cp "$ROOT/scripts/check_bundle.sh" "$WORK/repo/scripts/"; cp "$ROOT/macos/project.yml" "$WORK/repo/macos/"
cp "$ROOT/scripts/licenses.txt" "$WORK/repo/scripts/"; printf 'echo "one 1.0.0"; echo "oliv-two 0.1.0"\n' > "$WORK/repo/scripts/linked_crates.sh"
jq '.revision = "0123456789abcdef0123456789abcdef01234567"' "$ROOT/models/oliv-x1.json" > "$WORK/repo/models/oliv-x1.json"
KEY="$(sed -n 's/^ *SUPublicEDKey: *//p' "$ROOT/macos/project.yml")"

GOOD="$WORK/good/OLIV.app"; C="$GOOD/Contents"; FW="$C/Frameworks/Sparkle.framework"; BIN="$C/Resources/oliv-runtime/bin"
mkdir -p "$C/MacOS" "$C/Resources/en.lproj" "$C/Resources/th.lproj" "$FW/Versions/B/Updater.app" "$BIN" "$C/Resources/oliv-runtime/licenses/rust"
cd "$WORK"
echo 'int sparkle(void) { return 1; }' > s.c; echo 'int sparkle(void); int main(void) { return sparkle() - 1; }' > m.c; echo 'int main(void) { return 0; }' > h.c
clang -arch arm64 -mmacosx-version-min=14.0 -dynamiclib -install_name @rpath/Sparkle.framework/Versions/B/Sparkle -o "$FW/Versions/B/Sparkle" s.c
ln -s B "$FW/Versions/Current"; ln -s Versions/Current/Sparkle "$FW/Sparkle"
clang -arch arm64 -mmacosx-version-min=14.0 -Wl,-rpath,@executable_path/../Frameworks -o "$C/MacOS/OLIV" m.c "$FW/Versions/B/Sparkle"
clang -arch arm64 -mmacosx-version-min=14.0 -o "$BIN/oliv-sidecar" h.c; cp "$BIN/oliv-sidecar" "$FW/Versions/B/Autoupdate"
# The helper asks for a Swift library that macOS 14 and 15 do not have; the real one did, too.
SPAN=libswiftCompatibilitySpan.dylib
library() { clang -arch arm64 -mmacosx-version-min=14.0 -dynamiclib -install_name "$1" -o "$2" s.c; }
helper() { clang -arch arm64 -mmacosx-version-min=14.0 -Wl,-rpath,/usr/lib/swift "${@:3}" -o "$1" m.c "$2"; }
library "@rpath/$SPAN" "$C/Frameworks/$SPAN"
helper "$BIN/oliv-inference" "$C/Frameworks/$SPAN" -Wl,-rpath,@executable_path/../../../Frameworks
library /usr/lib/swift/libswiftSynchronization.dylib new.dylib; library /usr/lib/swift/libswift_Concurrency.dylib old.dylib
for part in "$FW/Versions/B/Resources/Info.plist FMWK Sparkle" "$FW/Versions/B/Updater.app/Contents/Info.plist APPL Updater"; do
  set -- $part; mkdir -p "$(dirname "$1")"
  /usr/libexec/PlistBuddy -c "Add CFBundleIdentifier string example.$3" -c "Add CFBundlePackageType string $2" -c "Add CFBundleExecutable string $3" "$1" >/dev/null
done
ln -s Versions/Current/Resources "$FW/Resources"; mkdir "$FW/Versions/B/Updater.app/Contents/MacOS"; cp "$BIN/oliv-sidecar" "$FW/Versions/B/Updater.app/Contents/MacOS/Updater"
echo '"a" = "b";' | tee "$C/Resources/en.lproj/Localizable.strings" > "$C/Resources/th.lproj/Localizable.strings"
cp "$WORK/repo/models/oliv-x1.json" "$C/Resources/"; L="$C/Resources/oliv-runtime/licenses"
for name in $(awk '!/^ *#/ && NF && $3 != "-" {print $3}' "$ROOT/scripts/licenses.txt"); do echo MIT > "$L/$name"; done
echo MIT > "$L/rust/one-1.0.0-LICENSE"; printf -- '- one 1.0.0: MIT\n- oliv-two 0.1.0: MIT\n' > "$L/rust/INDEX.md"
/usr/libexec/PlistBuddy -c 'Add CFBundleIdentifier string com.oliv.app' -c 'Add CFBundleExecutable string OLIV' -c 'Add CFBundlePackageType string APPL' \
  -c 'Add CFBundleShortVersionString string 0.3.0' -c 'Add CFBundleVersion string 23' -c 'Add LSMinimumSystemVersion string 14.0' \
  -c 'Add NSMicrophoneUsageDescription string mic' -c 'Add SUEnableAutomaticChecks bool true' -c "Add SUPublicEDKey string $KEY" \
  -c 'Add SUFeedURL string https://github.com/chayapats/oliv/releases/latest/download/appcast.xml' "$C/Info.plist" >/dev/null

FAILED=0
sign() { codesign --force --deep -s - "$WORK/case/OLIV.app" 2>"$WORK/sign.log" || true; }
# try NAME EXPECTED-TEXT COMMAND…: the command spoils a copy, whose app is $A.
# The check runs as somebody called ann, so it says the same on every machine.
try() {
  local name="$1" expected="$2"; shift 2
  rm -rf "$WORK/case"; mkdir "$WORK/case"; ditto "$WORK/good" "$WORK/case"; A="$WORK/case/OLIV.app/Contents"
  "$@"
  [ "$name" = "a broken signature" ] || sign
  [ "$name" != "a broken signature" ] || { sign; echo more >> "$A/Resources/oliv-x1.json.note"; }
  local out status=0; out="$(HOME=/Users/ann bash "$WORK/repo/scripts/check_bundle.sh" "$WORK/case/OLIV.app" --version 0.3.0 --build 23 --unsigned 2>&1)" || status=$?
  if [ -z "$expected" ]; then
    [ "$status" = 0 ] && echo "ok    $name" || { echo "FAIL  $name was refused:"; echo "$out"; FAILED=1; }
  elif [ "$status" = 1 ] && grep -q "^PROBLEM.*$expected" <<<"$out"; then echo "ok    $name"
  else echo "FAIL  $name was not noticed:"; echo "$out"; FAILED=1; fi
}
set_plist() { /usr/libexec/PlistBuddy -c "Set $1 $2" "$A/Info.plist"; }
add_plist() { /usr/libexec/PlistBuddy -c "Add $1 string $2" "$A/Info.plist"; }
list() { jq "$1" "$A/Resources/oliv-x1.json" > "$WORK/list"; cp "$WORK/list" "$A/Resources/oliv-x1.json"; }
write() { mkdir -p "$(dirname "$A/$1")"; printf '%s' "$2" > "$A/$1"; }
main() { clang -Wl,-rpath,@executable_path/../Frameworks -mmacosx-version-min="$1" "${@:2}" -o "$A/MacOS/OLIV" "$WORK/m.c" "$A/Frameworks/Sparkle.framework/Versions/B/Sparkle"; }

try "the good app" "" true
try "a wrong bundle id" "bundle id" set_plist CFBundleIdentifier com.example.app
try "an old build number" "build is 19" set_plist CFBundleVersion 19
try "a wrong version" "version is 0.2.2" set_plist CFBundleShortVersionString 0.2.2
try "no Thai" "no th interface" rm -r "$WORK/case/OLIV.app/Contents/Resources/th.lproj"
try "a built-in server" "server address" add_plist OLIVDefaultAPIURL https://server.example
try "no Sparkle" "Sparkle.framework is missing" rm -r "$WORK/case/OLIV.app/Contents/Frameworks/Sparkle.framework"
try "Sparkle that is not loaded" "does not load Sparkle" cp "$BIN/oliv-sidecar" "$WORK/case/OLIV.app/Contents/MacOS/OLIV"
try "another update key" "update key" set_plist SUPublicEDKey AAAA
try "no update checks" "automatic update" set_plist SUEnableAutomaticChecks false
try "no model list" "oliv-x1.json) is missing" rm "$WORK/case/OLIV.app/Contents/Resources/oliv-x1.json"
try "a model list on main" "points at 'main'" list '.revision = "main"'
try "a model list with another file" "differs from" list '.files[0].bytes = 5'
try "a model list with a way out" "damaged" list '.files[0].path = "../x"'
try "a home folder in a program" "build machine in Resources" write Resources/a.txt "at /Users/somebody/src/main.c"
try "an SSD folder in a text" "build machine in Resources" write Resources/a.txt "see /Volumes/Disk/work"
try "this Mac's home folder" "private name" write Resources/a.txt "x/Users/ann"
try "GitHub's own build folder" "" write Resources/a.txt "at /Users/runner/work/x.c"
try "weights" "does not belong" write Resources/model.safetensors x
try "a link out of the app" "link out of the app" ln -s /tmp "$WORK/case/OLIV.app/Contents/Resources/out"
try "a program for a newer macOS" "needs macOS 15" main 15.0 -arch arm64
try "a program for Intel too" "Intel" clang -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 -Wl,-undefined,dynamic_lookup -o "$WORK/case/OLIV.app/Contents/MacOS/OLIV" "$WORK/m.c"
HELP="$WORK/case/OLIV.app/Contents/Resources/oliv-runtime/bin/oliv-inference"
try "a helper without its library" "oliv-inference needs @rpath/$SPAN" rm "$WORK/case/OLIV.app/Contents/Frameworks/$SPAN"
try "a helper that looks in the wrong folder" "oliv-inference needs @rpath/$SPAN" helper "$HELP" "$C/Frameworks/$SPAN" -Wl,-rpath,@executable_path
try "a helper that needs a library of macOS 15" "oliv-inference needs /usr/lib/swift/libswiftSynchronization" helper "$HELP" new.dylib
try "a helper that can do without it" "" helper "$HELP" "-Wl,-weak_library,$WORK/new.dylib" -Wl,-undefined,dynamic_lookup
try "a helper with a library of macOS 14" "" helper "$HELP" old.dylib
echo 'extern char session __asm("_OBJC_CLASS_$_NSURLSession"); void *used = &session; int main(void) { return 0; }' > n.c
echo 'int getaddrinfo(void); void *used = getaddrinfo; int main(void) { return 0; }' > w.c
try "a helper that can use the network" "oliv-inference can use the network" clang -arch arm64 -mmacosx-version-min=14.0 -framework Foundation -o "$HELP" "$WORK/n.c"
try "a worker that can use the network" "oliv-sidecar can use the network" clang -arch arm64 -mmacosx-version-min=14.0 -o "${HELP%/*}/oliv-sidecar" "$WORK/w.c"
LICENSES="$WORK/case/OLIV.app/Contents/Resources/oliv-runtime/licenses"
try "no licences" "LICENSE-mlx is missing" rm -r "$LICENSES"
try "one licence missing" "LICENSE-fmt is missing" rm "$LICENSES/LICENSE-fmt"
try "a licence without text" "LICENSE-json is missing" cp /dev/null "$LICENSES/LICENSE-json"
try "a licence of something else" "not in the app: LICENSE-other" write Resources/oliv-runtime/licenses/LICENSE-other MIT
try "a crate without its licence" "licence file of the Rust crate one" rm "$LICENSES/rust/one-1.0.0-LICENSE"
try "a crate that is not listed" "crate one 1.0.0 is not in the licence list" write Resources/oliv-runtime/licenses/rust/INDEX.md "- oliv-two 0.1.0: MIT"
try "a crate that is not in the app" "not in the app: three 3.0.0" write Resources/oliv-runtime/licenses/rust/INDEX.md "- three 3.0.0: MIT"
try "a broken signature" "signature does not verify" true

echo; echo "Release notes"
cat > "$WORK/CHANGELOG.md" <<'E2'
## [Unreleased]
- not this
## [0.3.0] — 2026-12-24
First & **foremost**: a <tag>
goes on here.

### New
- **One.** Wrapped
  line, see [here](https://example.com/a).
- Two `code`

After the list.
## [0.2.2]
- nor this
E2
html="$(OLIV_CHANGELOG="$WORK/CHANGELOG.md" bash "$ROOT/scripts/release_notes.sh" 0.3.0 --html)"
expected='<h2>OLIV 0.3.0</h2>
<p>First &amp; <b>foremost</b>: a &lt;tag&gt; goes on here.</p>
<h3>New</h3>
<ul>
  <li><b>One.</b> Wrapped line, see <a href="https://example.com/a">here</a>.</li>
  <li>Two <code>code</code></li>
</ul>
<p>After the list.</p>'
[ "$html" = "$expected" ] && echo "ok    text for the update window" || { echo "FAIL  text for the update window:"; echo "$html"; FAILED=1; }
notes="$(OLIV_CHANGELOG="$WORK/CHANGELOG.md" bash "$ROOT/scripts/release_notes.sh" 0.3.0 --github 1234)"
expected='First & **foremost**: a <tag> goes on here.

### New
- **One.** Wrapped line, see [here](https://example.com/a).
- Two `code`

After the list.'
case "$notes" in *"$expected"*) echo "ok    text for the release page" ;; *) echo "FAIL  text for the release page:"; echo "$notes"; FAILED=1 ;; esac
OLIV_CHANGELOG="$WORK/CHANGELOG.md" bash "$ROOT/scripts/release_notes.sh" 0.4.0 --html >/dev/null 2>&1 && { echo "FAIL  a version without text"; FAILED=1; } || echo "ok    a version without text is refused"
exit "$FAILED"
