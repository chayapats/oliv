#!/usr/bin/env bash
# Is every file of the model list on Hugging Face, public, with the size and
# SHA-256 the app will ask for? It signs in nowhere, as a stranger's Mac.
#
#   bash scripts/check_model_online.sh [--download] [models/oliv-x1.json]
#
# Without --download large files are checked from the server's own record of
# them, which takes seconds. With it every byte is fetched and hashed here;
# nothing is kept on the disk.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ALL=0; [ "${1:-}" != --download ] || { ALL=1; shift; }
LIST="${1:-$ROOT/models/oliv-x1.json}"
repo="$(jq -r .repo "$LIST")"; revision="$(jq -r .revision "$LIST")"
[[ "$revision" =~ ^[0-9a-f]{40}$ ]] || { echo "PROBLEM  $LIST points at '$revision', not at one fixed commit"; exit 1; }
problems=0; got="$(mktemp)"; trap 'rm -f "$got"' EXIT
while IFS=$'\t' read -r path bytes sha; do
  url="https://huggingface.co/$repo/resolve/$revision/$path"
  headers="$(curl -sI --retry 3 "$url" | tr -d '\r')"
  size="$(awk 'tolower($1) == "x-linked-size:" {print $2}' <<<"$headers")"
  hash="$(awk 'tolower($1) == "x-linked-etag:" {gsub("\"", "", $2); print $2}' <<<"$headers")"
  how="as the server states"
  if [ "$ALL" = 1 ] || ! [[ "$hash" =~ ^[0-9a-f]{64}$ ]]; then   # small files carry a git hash there instead
    how="downloaded"
    hash="$(curl -fsSL -w '%{stderr}%{size_download}' "$url" 2>"$got" | shasum -a 256 | cut -d' ' -f1)" || hash=""
    size="$(tail -1 "$got" | grep -oE '[0-9]+$' || true)"
  fi
  if [ "$size $hash" = "$bytes $sha" ]; then echo "ok       $path ($how)"
  else echo "PROBLEM  $path: expected $bytes $sha, found ${size:-no size} ${hash:-no file} ($(head -1 <<<"$headers"))"; problems=$((problems + 1)); fi
done < <(jq -r '.files[] | [.path, .bytes, .sha256] | @tsv' "$LIST")
[ "$problems" = 0 ] || { echo "Model check failed: $problems file(s)"; exit 1; }
echo "Model check passed: $repo at $revision"
