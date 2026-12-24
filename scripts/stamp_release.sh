#!/usr/bin/env bash
# Write a finished release into the website and the citation file: version, date
# and size of the disk image. Nothing else in the repository states them.
#   bash scripts/stamp_release.sh X.Y.Z dist/OLIV-X.Y.Z.dmg [YYYY-MM-DD]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:-}"; DMG="${2:-}"; DAY="${3:-$(date +%F)}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && -f "$DMG" && "$DAY" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] \
  || { echo "usage: bash scripts/stamp_release.sh X.Y.Z OLIV-X.Y.Z.dmg [YYYY-MM-DD]" >&2; exit 2; }
SIZE="$(stat -f %z "$DMG" | awk '{printf "%d MB", $1 / 1000000 + 0.5}')"
# FILE COUNT PATTERN: replace what follows "\K", and insist on COUNT places.
stamp() {
  NEW="$4" PATTERN="$3" COUNT="$2" perl -0777 -i -pe '
    my $n = s/$ENV{PATTERN}/$ENV{NEW}/g || 0;
    if ($n != $ENV{COUNT}) { warn "$ARGV: expected $ENV{COUNT} places for $ENV{PATTERN}, found $n\n"; $bad = 1 }
    END { $? = 1 if $bad }' "$ROOT/$1"
}
SITE=docs/index.html
stamp $SITE 2 'data-release="version">\K[^<]*' "$VERSION"
stamp $SITE 2 'data-release="size">\K[^<]*' "$SIZE"
stamp $SITE 1 '"softwareVersion":"\K[^"]*' "$VERSION"
stamp $SITE 1 '"fileSize":"\K[^"]*' "$SIZE"
stamp $SITE 1 '"datePublished":"\K[^"]*' "$DAY"
stamp CITATION.cff 1 '(?m)^version: \K.*' "$VERSION"
stamp CITATION.cff 1 '(?m)^date-released: \K.*' "\"$DAY\""
echo "Website and citation: $VERSION, $SIZE, $DAY"
