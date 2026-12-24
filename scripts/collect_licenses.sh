#!/usr/bin/env bash
# Put the licence files of everything that is linked into the app in one folder.
#
#   bash scripts/collect_licenses.sh CHECKOUTS FOLDER
#
# CHECKOUTS holds the Swift packages, as Xcode checks them out. Stops when a
# package or a licence file turns up that scripts/licenses.txt does not know.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECKOUTS="${1:?CHECKOUTS}" FOLDER="${2:?FOLDER}"
LIST="$ROOT/scripts/licenses.txt"
CARGO="${OLIV_CARGO:-$HOME/.cargo/bin/cargo}"
die() { echo "Licences: $*" >&2; exit 1; }
list() { grep -v '^ *#' "$LIST" | awk 'NF'; }
# Every licence text under a folder, by its path there.
texts() {
  (cd "$1" && find . -name .git -prune -o -type f \( -iname 'licen[sc]e*' -o -iname 'copying*' -o -iname 'copyright*' \
    -o -iname 'unlicense*' -o -iname 'notice*' -o -iname 'acknowledg*' \) -print) | sed 's|^\./||' | LC_ALL=C sort
}
rm -rf "$FOLDER"; mkdir -p "$FOLDER/rust"

# --- This repository and the Swift packages ----------------------------------
while read -r where file name; do
  [ "$name" != - ] || continue
  if [ "$where" = oliv ]; then source="$ROOT/$file"
  else source="$(find "$CHECKOUTS" -maxdepth 1 -iname "$where")/$file"; fi
  [ -s "$source" ] || die "$where has no $file"
  install -m 644 "$source" "$FOLDER/$name"
done < <(list)
for package in $(jq -r '.pins[].identity' "$ROOT/macos/Package.resolved"); do
  known="$(list | awk -v package="$package" '$1 == package {print $2}')"
  [ -n "$known" ] || die "is the code of $package in the app? Say so in scripts/licenses.txt"
  [ "$known" != '*' ] || continue
  while IFS= read -r file; do
    grep -qxF -- "$file" <<<"$known" || die "$package has a new licence file, $file: put it in scripts/licenses.txt"
  done < <(texts "$(find "$CHECKOUTS" -maxdepth 1 -iname "$package")")
done

# --- The Rust crates ---------------------------------------------------------
{
  printf '# Rust crates in the app\n\nTheir licence files are in this folder. The programs also contain the Rust\n'
  printf 'standard library, copyright The Rust Project contributors, MIT OR Apache-2.0.\n\n'
} > "$FOLDER/rust/INDEX.md"
crates="$(bash "$ROOT/scripts/linked_crates.sh")"
metadata="$("$CARGO" metadata --locked --manifest-path "$ROOT/rust/Cargo.toml" --format-version 1 --filter-platform aarch64-apple-darwin \
  | jq -r '.packages[] | [.name, .version, .license // "see its licence file", .manifest_path] | @tsv')"
while read -r crate version; do
  IFS=$'\t' read -r license manifest < <(awk -F '\t' -v OFS='\t' -v crate="$crate" -v version="$version" '$1 == crate && $2 == version {print $3, $4}' <<<"$metadata")
  source="$(dirname "$manifest")"
  files="$(texts "$source")"
  # Only the code of OLIV itself may come without a text of its own.
  case "$source" in "$ROOT"/*) ;; *) [ -n "$files" ] || die "the crate $crate $version has no licence file" ;; esac
  printf -- '- %s %s: %s\n' "$crate" "$version" "$license" >> "$FOLDER/rust/INDEX.md"
  while IFS= read -r file; do
    [ -z "$file" ] || install -m 644 "$source/$file" "$FOLDER/rust/$crate-$version-${file//\//-}"
  done <<<"$files"
done <<<"$crates"
echo "Licences: $(find "$FOLDER" -type f | wc -l | tr -d ' ') files, $(wc -l <<<"$crates" | tr -d ' ') Rust crates"
