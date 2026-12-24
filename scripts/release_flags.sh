# Sourced by release.sh before the build; needs ROOT and BUILD.
#
# Compilers write the path of a source file into the program, for panic and
# assertion messages. A release must not carry this machine's folders or its
# owner's account name, so every such path is shortened here. Nothing else in
# the build changes. scripts/check_bundle.sh looks at the result.
oliv_cargo_home="${CARGO_HOME:-$HOME/.cargo}"
oliv_cargo_target="${CARGO_TARGET_DIR:-$BUILD/rust-target}"
oliv_derived="${OLIV_DERIVED_DATA:-$BUILD/DerivedData}"

# Later entries win, so the widest come first.
RUSTFLAGS="${RUSTFLAGS:-}"
oliv_c_map=""
for oliv_pair in "$HOME=home" "$ROOT=oliv" "$oliv_cargo_target=target" \
  "$oliv_cargo_home/git/checkouts=crates" "$oliv_cargo_home/registry/src=crates"; do
  RUSTFLAGS="$RUSTFLAGS --remap-path-prefix=$oliv_pair"
  oliv_c_map="$oliv_c_map -ffile-prefix-map=$oliv_pair"
done
export RUSTFLAGS
export CFLAGS="${CFLAGS:-}$oliv_c_map" CXXFLAGS="${CXXFLAGS:-}$oliv_c_map"   # C inside crates

# xcodebuild reads this file on top of every target, Swift packages included.
# OLIV_SOURCE_PACKAGES: where the packages are checked out, if not in DerivedData.
oliv_c_map=""; oliv_swift_map=""
for oliv_pair in "$HOME=home" "$ROOT=oliv" "$oliv_derived=build" ${OLIV_SOURCE_PACKAGES:+"$OLIV_SOURCE_PACKAGES=packages"}; do
  oliv_c_map="$oliv_c_map -ffile-prefix-map=$oliv_pair"
  oliv_swift_map="$oliv_swift_map -file-prefix-map $oliv_pair"
done
export XCODE_XCCONFIG_FILE="$BUILD/release.xcconfig"
mkdir -p "$BUILD"
cat > "$XCODE_XCCONFIG_FILE" <<CONFIG
// OLIV cannot work on an Intel Mac: macOS then says so instead of opening it.
ARCHS = arm64
// The debug map names every object file by its full path. It is only for the
// debugger; the .dSYM next to the product keeps what a crash report needs.
DEPLOYMENT_POSTPROCESSING = YES
STRIP_INSTALLED_PRODUCT = YES
STRIP_STYLE = debugging
OTHER_CFLAGS = \$(inherited)$oliv_c_map
OTHER_CPLUSPLUSFLAGS = \$(inherited)$oliv_c_map
OTHER_SWIFT_FLAGS = \$(inherited)$oliv_swift_map -enable-upcoming-feature ConciseMagicFile
CONFIG
