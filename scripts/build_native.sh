#!/usr/bin/env bash
# Build the Python-free workers. Xcode supplies MLX's compiled Metal resources.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build"
DERIVED="${OLIV_DERIVED_DATA:-$BUILD/DerivedData}"
CARGO="${OLIV_CARGO:-$HOME/.cargo/bin/cargo}"
[ "$(uname -m)" = arm64 ] || { echo "OLIV requires Apple Silicon" >&2; exit 1; }
[ -x "$CARGO" ] || { echo "Install the stable Rust toolchain: https://rustup.rs" >&2; exit 1; }
command -v xcodegen >/dev/null || { echo "Install xcodegen first" >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$BUILD/rust-target}"
"$CARGO" build --locked --manifest-path "$ROOT/rust/Cargo.toml" --release -p oliv-sidecar -p oliv-tokenizer
mkdir -p "$BUILD/native-libs"
cp "$CARGO_TARGET_DIR/release/liboliv_tokenizer.a" "$BUILD/native-libs/"
(cd "$ROOT/macos" && xcodegen generate)
if [ -f "$ROOT/macos/Package.resolved" ]; then
  RESOLVED="$ROOT/macos/OLIV.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
  mkdir -p "$RESOLVED"
  cp "$ROOT/macos/Package.resolved" "$RESOLVED/Package.resolved"
fi
RUNTIME="$BUILD/native-runtime"
[ ! "${OLIV_READY_HELPER:-/}" -ef "$RUNTIME" ] || { echo "OLIV_READY_HELPER is the folder this script writes" >&2; exit 1; }
rm -rf "$RUNTIME" && mkdir -p "$RUNTIME"
cp "$CARGO_TARGET_DIR/release/oliv-sidecar" "$RUNTIME/oliv-sidecar"
# A shortcut for a test build that does not start from nothing:
#   OLIV_READY_HELPER  a folder with an oliv-inference built before, and its
#                      mlx-swift_Cmlx.bundle: the helper is not built again
PRODUCTS="${OLIV_READY_HELPER:-$DERIVED/Build/Products/Release}"
if [ -z "${OLIV_READY_HELPER:-}" ]; then
  # Xcode compiles MLX's shaders with it.
  xcrun metal -v >/dev/null 2>&1 || xcodebuild -downloadComponent MetalToolchain
  xcodebuild -project "$ROOT/macos/OLIV.xcodeproj" -scheme OLIVInference \
    -configuration Release -derivedDataPath "$DERIVED" \
    ${OLIV_SOURCE_PACKAGES:+-clonedSourcePackagesDirPath "$OLIV_SOURCE_PACKAGES"} build
fi
cp "$PRODUCTS/oliv-inference" "$RUNTIME/oliv-inference"
# MLX looks for its shaders in this bundle, beside the helper.
SHADERS=mlx-swift_Cmlx.bundle
cp -R "$PRODUCTS/$SHADERS" "$RUNTIME/"
[ -f "$RUNTIME/$SHADERS/Contents/Resources/default.metallib" ] || { echo "MLX has no compiled shaders" >&2; exit 1; }
cp -R "$ROOT/macos/OLIVInference/Resources/whisper-tokenizer" "$RUNTIME/"
printf '{"id":1,"cmd":"ping"}\n' | "$RUNTIME/oliv-sidecar"
