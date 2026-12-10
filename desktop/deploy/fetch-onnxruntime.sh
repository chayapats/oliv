#!/bin/bash
# Fetch Microsoft's official ONNX Runtime release for this Linux computer,
# check it against its pinned SHA-256 and put libonnxruntime.so in a folder.
# The on-device engine of `oliv` loads it from there (see desktop/README.md).
#
# Usage: desktop/deploy/fetch-onnxruntime.sh <folder>
#
# The pins are the ones in desktop/local/src/runtime.rs; `oliv models` checks
# the installed file against them again.
set -euo pipefail

VERSION=1.32.0
case "$(uname -m)" in
  x86_64)
    ARCHIVE="onnxruntime-linux-x64-$VERSION.tgz"
    ARCHIVE_SHA256=bb169b7e374731730d2ae406fb39de7be4b315f413a9132efe896261c31bb503
    LIBRARY_SHA256=4213d6d8c42ac4754865849cb139d31fc39127db6a326babf90bbc81a6eb52fc
    ;;
  aarch64 | arm64)
    ARCHIVE="onnxruntime-linux-aarch64-$VERSION.tgz"
    ARCHIVE_SHA256=81a46251dd90da4122f4b9ceb4433f836fbc79ee1eddffca7c09033af81a1939
    LIBRARY_SHA256=fd1db07c49cb1ad11370ef4393a405eef959fa9622fb5b2880f85d025757e719
    ;;
  *)
    echo "no pinned ONNX Runtime build for $(uname -m)" >&2
    exit 1
    ;;
esac

DEST="${1:?usage: fetch-onnxruntime.sh <folder>}"
mkdir -p "$DEST"
if [[ -f "$DEST/libonnxruntime.so" ]] &&
  echo "$LIBRARY_SHA256  $DEST/libonnxruntime.so" | sha256sum --check --status; then
  echo "ONNX Runtime $VERSION is already in $DEST"
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
URL="https://github.com/microsoft/onnxruntime/releases/download/v$VERSION/$ARCHIVE"
echo "downloading $URL"
curl --fail --silent --show-error --location --retry 3 --output "$WORK/$ARCHIVE" "$URL"
echo "$ARCHIVE_SHA256  $WORK/$ARCHIVE" | sha256sum --check --status ||
  { echo "$ARCHIVE does not match its pinned SHA-256; nothing was installed" >&2; exit 1; }
ROOT="${ARCHIVE%.tgz}"
tar -xzf "$WORK/$ARCHIVE" -C "$WORK" \
  "$ROOT/lib/libonnxruntime.so.$VERSION" "$ROOT/LICENSE" "$ROOT/ThirdPartyNotices.txt"
echo "$LIBRARY_SHA256  $WORK/$ROOT/lib/libonnxruntime.so.$VERSION" | sha256sum --check --status ||
  { echo "libonnxruntime.so in $ARCHIVE does not match its pinned SHA-256" >&2; exit 1; }
# Next to the target first, then rename: safe while a daemon has the old file open.
install -m 644 "$WORK/$ROOT/lib/libonnxruntime.so.$VERSION" "$DEST/libonnxruntime.so.new"
mv -f "$DEST/libonnxruntime.so.new" "$DEST/libonnxruntime.so"
install -m 644 "$WORK/$ROOT/LICENSE" "$DEST/ONNXRUNTIME-LICENSE.txt"
install -m 644 "$WORK/$ROOT/ThirdPartyNotices.txt" "$DEST/ONNXRUNTIME-ThirdPartyNotices.txt"
echo "ONNX Runtime $VERSION installed in $DEST"
