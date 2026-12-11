#!/usr/bin/env bash
# The public models at pinned revisions, in the Hugging Face cache layout the app
# reads ($HF_HOME/hub/models--*/snapshots/<rev>, refs/main = <rev>); every file
# is sha256-checked. Nothing here is ever uploaded.
set -euo pipefail
HUB="${HF_HOME:?set HF_HOME}/hub"
LIST="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/models.txt"
grep -v '^#' "$LIST" | while read -r repo rev sha size file; do
  [ -n "$repo" ] || continue
  dir="$HUB/models--${repo//\//--}"
  dest="$dir/snapshots/$rev/$file"
  mkdir -p "$(dirname "$dest")" "$dir/refs"
  printf '%s' "$rev" > "$dir/refs/main"
  if [ ! -f "$dest" ] || [ "$(stat -L -f %z "$dest")" != "$size" ]; then
    curl -fsSL --retry 5 --retry-delay 5 -o "$dest.part" "https://huggingface.co/$repo/resolve/$rev/$file"
    mv "$dest.part" "$dest"
  fi
  echo "$sha  $dest" | shasum -a 256 -c --status || { echo "sha256 mismatch: $repo@$rev $file" >&2; exit 1; }
  echo "ok $repo@${rev:0:7} $file"
done
