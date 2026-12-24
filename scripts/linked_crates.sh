#!/usr/bin/env bash
# The Rust crates whose code is in the Mac app, a "name version" on each line:
# what the worker and the tokenizer library link, without what only builds them.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"${OLIV_CARGO:-$HOME/.cargo/bin/cargo}" tree --locked --manifest-path "$ROOT/rust/Cargo.toml" \
  -p oliv-sidecar -p oliv-tokenizer --target aarch64-apple-darwin -e normal,no-proc-macro \
  --prefix none --format '{p}' | awk 'NF {sub(/^v/, "", $2); print $1, $2}' | LC_ALL=C sort -u
