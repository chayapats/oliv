#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
TOOL="$ROOT/build/native-tools/oliv-dev"
[ -x "$TOOL" ] || { echo "Run bash scripts/build_dev.sh first" >&2; exit 1; }
OUT="$ROOT/benchmark/eval_results"
mkdir -p "$OUT"
"$TOOL" eval --manifest data/manifest_all.jsonl --no-cleanup \
  --label "OLIV X1, as heard" --out "$OUT/full_x1_pure.json"
"$TOOL" eval --manifest data/manifest_all.jsonl \
  --label "OLIV X1" --out "$OUT/full_x1.json"
"$TOOL" eval --manifest data/manifest_all.jsonl --buckets vb --no-vocab \
  --label "OLIV X1, vocabulary off" --out "$OUT/full_x1_novocab.json"
