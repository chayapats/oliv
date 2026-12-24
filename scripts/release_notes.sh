#!/usr/bin/env bash
# The text of one version from CHANGELOG.md.
#   release_notes.sh X.Y.Z --html            for the update window
#   release_notes.sh X.Y.Z --github SHA256   for the GitHub release page
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:?version}"; FORM="${2:?--html or --github}"; CHANGELOG="${OLIV_CHANGELOG:-$ROOT/CHANGELOG.md}"
section="$(awk -v start="## [$VERSION]" 'index($0, start) == 1 {on = 1; next} on && /^## \[/ {exit} on' "$CHANGELOG")"
[ -n "$(printf '%s' "$section" | tr -d '[:space:]')" ] || { echo "no text for $VERSION in $CHANGELOG" >&2; exit 1; }
if [ "$FORM" = --html ]; then
  echo "<h2>OLIV $VERSION</h2>"
  # Headings, paragraphs and one level of bullets, whose lines may be wrapped.
  printf '%s\n' "$section" | awk '
    function flush() { if (text != "") printf (list ? "  <li>%s</li>\n" : "<p>%s</p>\n"), text; text = "" }
    function leave() { flush(); if (list) print "</ul>"; list = 0 }
    { gsub(/&/, "\\&amp;"); gsub(/</, "\\&lt;"); gsub(/>/, "\\&gt;") }
    /^### / { leave(); print "<h3>" substr($0, 5) "</h3>"; next }
    /^[-*] / { if (!list) { flush(); print "<ul>"; list = 1 } else flush(); text = substr($0, 3); next }
    /^[[:space:]]*$/ { if (!list) flush(); blank = 1; next }
    { if (list && blank && $0 !~ /^ /) leave(); line = $0; sub(/^ +/, "", line); text = (text == "" ? line : text " " line) }
    { blank = 0 }
    END { leave() }' \
  | sed -E 's/\*\*([^*]+)\*\*/<b>\1<\/b>/g; s/`([^`]+)`/<code>\1<\/code>/g; s/\[([^]]+)\]\((https?:[^)]+)\)/<a href="\2">\1<\/a>/g; s/\[([^]]+)\]\([^)]+\)/\1/g'
  exit
fi
# GitHub shows every line break of a release text, so wrapped lines are joined.
section="$(printf '%s\n' "$section" | awk '
  /^[[:space:]]*$/ { if (text != "") print text; text = ""; print ""; next }
  /^(#|[-*] )/ { if (text != "") print text; text = $0; next }
  { line = $0; sub(/^ +/, "", line); text = (text == "" ? line : text " " line) }
  END { if (text != "") print text }')"
cat <<EOF
**ดาวน์โหลด [OLIV.dmg](https://github.com/chayapats/oliv/releases/download/v$VERSION/OLIV.dmg)** เปิดไฟล์ แล้วลาก OLIV ไปใส่ใน Applications จากนั้นเปิด OLIV แล้วทำตามที่หน้าต่างบอก ใช้ได้กับ Mac ชิป M1 ขึ้นไป macOS 14 ขึ้นไป และควรมีที่ว่างสัก 5 GB ใช้ 0.2.2 อยู่แล้ว เลือก **Check for Updates…** ในเมนู OLIV ได้เลย [วิธีใช้ภาษาไทย](https://github.com/chayapats/oliv/blob/main/README.th.md)

**Download [OLIV.dmg](https://github.com/chayapats/oliv/releases/download/v$VERSION/OLIV.dmg)**, open it, drag OLIV into Applications, then open OLIV and follow its window. You need a Mac with an M1 chip or newer, macOS 14 or later, and about 5 GB of free space. On 0.2.2 already? Choose **Check for Updates…** in the OLIV menu. [How to use it](https://github.com/chayapats/oliv/blob/main/README.md)

---
$section

---
\`OLIV.dmg\` and \`OLIV-$VERSION.dmg\` are the same file. SHA-256: \`${3:?checksum}\`
EOF
