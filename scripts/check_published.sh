#!/usr/bin/env bash
# After publishing: does a stranger get the right thing? Everything is fetched
# from the public addresses, without signing in.
#   bash scripts/check_published.sh X.Y.Z dist/OLIV-X.Y.Z.dmg
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:?version}"; DMG="${2:?disk image that was published}"; REPO=https://github.com/chayapats/oliv
T="$(mktemp -d "${TMPDIR:-/tmp}/oliv-published.XXXXXX")"; trap 'rm -rf "$T"' EXIT
PROBLEMS=0; ok() { echo "ok       $*"; }; bad() { echo "PROBLEM  $*"; PROBLEMS=$((PROBLEMS + 1)); }
want="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
# The button in both READMEs and on the website, and the address in the feed.
for address in "$REPO/releases/latest/download/OLIV.dmg" "$REPO/releases/download/v$VERSION/OLIV-$VERSION.dmg"; do
  if curl -fsSL --max-time 600 -o "$T/a.dmg" "$address" && [ "$(shasum -a 256 "$T/a.dmg" | cut -d' ' -f1)" = "$want" ]
  then ok "$address"; else bad "$address is not the image in $DMG"; fi
done
xcrun stapler validate -q "$T/a.dmg" 2>/dev/null && ok "the image carries Apple's ticket" || bad "the image has no ticket from Apple"
if curl -fsSL -o "$T/appcast.xml" "$REPO/releases/latest/download/appcast.xml"; then
  key="$(sed -n 's/^ *SUPublicEDKey: *//p' "$ROOT/macos/project.yml" | head -1)"
  build="$(sed -n 's/^ *CURRENT_PROJECT_VERSION: *//p' "$ROOT/macos/project.yml" | head -1)"
  # 19 is OLIV 0.2.2, the oldest one that has to find this update.
  swift "$ROOT/scripts/check_appcast.swift" "$T/appcast.xml" "$DMG" "$key" "$VERSION" "$build" 19 && ok "0.2.2 finds and accepts the update" || bad "the update feed"
else bad "no update feed"; fi
bash "$ROOT/scripts/check_model_online.sh" > "$T/model" && ok "$(tail -1 "$T/model")" || { cat "$T/model"; bad "the model"; }
page="$(curl -fsSL https://chayapats.github.io/oliv/)"
grep -qF "data-release=\"version\">$VERSION<" <<<"$page" && ok "the website says $VERSION" || bad "the website does not say $VERSION (GitHub needs a minute or two after the merge)"
# Every picture and link of the READMEs and the website.
for file in README.md README.th.md docs/index.html; do
  { grep -oE '(src|href)="[^"#]+"' "$ROOT/$file" | cut -d'"' -f2; grep -oE '\]\([^)#]+\)' "$ROOT/$file" | tr -d '])('; } | sort -u | while read -r link; do
    case "$link" in
      http*) address="$link" ;;
      *) case "$file" in docs/*) address="https://chayapats.github.io/oliv/$link" ;; *) address="https://raw.githubusercontent.com/chayapats/oliv/main/$link" ;; esac ;;
    esac
    code="$(curl -sL -o /dev/null -r 0-0 --max-time 60 -w '%{http_code}' "$address")"
    case "$code" in 200|206) ;; *) echo "$file: $link ($code)" ;; esac
  done
done > "$T/links"
[ -s "$T/links" ] && { sed 's/^/         /' "$T/links"; bad "links that lead nowhere"; } || ok "links and pictures"
[ "$PROBLEMS" = 0 ] && echo "Published check passed" || { echo "Published check failed: $PROBLEMS problem(s)"; exit 1; }
