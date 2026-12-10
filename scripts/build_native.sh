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
xcrun metal -v >/dev/null 2>&1 || xcodebuild -downloadComponent MetalToolchain
(cd "$ROOT/macos" && xcodegen generate)
if [ -f "$ROOT/macos/Package.resolved" ]; then
  RESOLVED="$ROOT/macos/OLIV.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
  mkdir -p "$RESOLVED"
  cp "$ROOT/macos/Package.resolved" "$RESOLVED/Package.resolved"
fi
xcodebuild -project "$ROOT/macos/OLIV.xcodeproj" -scheme OLIVInference \
  -configuration Release -derivedDataPath "$DERIVED" build
RUNTIME="$BUILD/native-runtime"
mkdir -p "$RUNTIME"
cp "$CARGO_TARGET_DIR/release/oliv-sidecar" "$RUNTIME/oliv-sidecar"
cp "$DERIVED/Build/Products/Release/oliv-inference" "$RUNTIME/oliv-inference"
# Bundle.module resolves from the helper's directory after relocation.
for bundle in "$DERIVED"/Build/Products/Release/*.bundle; do
  [ -d "$bundle" ] || continue
  rm -rf "$RUNTIME/$(basename "$bundle")"
  cp -R "$bundle" "$RUNTIME/"
done
# ONNX Runtime for the OpenSpeech engine (loaded by oliv-sidecar from its own
# directory): Microsoft's release build, checked against its published digest.
ORT_VERSION=1.32.0
ORT_SHA256=8ddca23f532b9d4fbb279ba9b08dab6c0ac94fdc9aec2eb44a1db7049216c043
ORT_TGZ="$BUILD/onnxruntime-osx-arm64-$ORT_VERSION.tgz"
if ! echo "$ORT_SHA256  $ORT_TGZ" | shasum -a 256 -c --status 2>/dev/null; then
  curl -fsSL -o "$ORT_TGZ" "https://github.com/microsoft/onnxruntime/releases/download/v$ORT_VERSION/onnxruntime-osx-arm64-$ORT_VERSION.tgz"
  echo "$ORT_SHA256  $ORT_TGZ" | shasum -a 256 -c --status || { echo "ONNX Runtime download does not match its digest" >&2; exit 1; }
fi
ORT_DIR="$BUILD/onnxruntime-$ORT_VERSION"
rm -rf "$ORT_DIR" && mkdir -p "$ORT_DIR"
tar -xzf "$ORT_TGZ" -C "$ORT_DIR" --strip-components 1
cp "$ORT_DIR/lib/libonnxruntime.$ORT_VERSION.dylib" "$RUNTIME/libonnxruntime.dylib"
mkdir -p "$BUILD/native-licenses"
cp "$ORT_DIR/LICENSE" "$BUILD/native-licenses/LICENSE-onnxruntime"
cp "$ORT_DIR/ThirdPartyNotices.txt" "$BUILD/native-licenses/ThirdPartyNotices-onnxruntime.txt"
rm -rf "$RUNTIME/whisper-tokenizer"
cp -R "$ROOT/macos/OLIVInference/Resources/whisper-tokenizer" "$RUNTIME/"
printf '{"id":1,"cmd":"ping"}\n' | "$RUNTIME/oliv-sidecar"
