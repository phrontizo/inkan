#!/bin/bash
#
# Build monero_c for the iOS simulator (aarch64-apple-ios-simulator) as a
# dylib, for the Xcode test target.
#
# monero_c supports this host, but SimplyBS builds its own Apple toolchain
# for it from source and extracts the SDK from an Xcode 26.1 download that is
# not reliably available, so patch-simplybs-armv7.py points this host at the
# local Xcode (toolchain and iPhoneSimulator SDK) as well. Otherwise the steps
# are build_single.sh's, run through monero-c-common.sh.
#
# USAGE:
#   ./Inkan/Scripts/build-monero-c-sim.sh
#
# OUTPUT:
#   Inkan/Libraries/build/sim/libwallet2_api_c.dylib
#   Inkan/Libraries/build/sim/libwallet2_api_c.build-info.txt
#       the toolchain, source commits and patches it was built with.
#   Inkan/Libraries/build/include/*.h
#       monero_c's headers, which the device build uses too. After a change to
#       the pin or the patches run build-monero-c.sh as well.

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

mkdir -p "$REPO_ROOT/Inkan/build"
exec > >(tee "$REPO_ROOT/Inkan/build/monero-c-sim.log") 2>&1

source "$SCRIPT_DIR/monero-c-common.sh"

HOST_ABI="aarch64-apple-ios-simulator"
OUTPUT_DIR="$REPO_ROOT/Inkan/Libraries/build/sim"
SIM_SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"

for tool in go python3 git; do
    if ! command -v "$tool" &> /dev/null; then
        echo "ERROR: $tool is required (brew install $tool)"
        exit 1
    fi
done

echo "=== Inkan: Building monero_c for $HOST_ABI ==="
prepare_sources

echo ""
echo "=== Building dependencies via SimplyBS ==="
prepare_simplybs
build_dependencies "$HOST_ABI" "$MONERO_C_PACKAGES"

echo ""
echo "=== Building monero_c ==="
setup_build_env "$HOST_ABI"
cmake_build "$HOST_ABI" SHARED

# Same release layout as build_single.sh
cd "$MONERO_C_DIR"
RELEASE_DIR="$MONERO_C_DIR/release/$(git describe --tags)/$HOST_ABI"
mkdir -p "$RELEASE_DIR"
mv "$CMAKE_BUILD_DIR"/lib*_wallet2_api_c.* "$RELEASE_DIR/"

BUILT_LIB=$(find "$RELEASE_DIR" -maxdepth 1 -name "libmonero_wallet2_api_c.dylib" 2>/dev/null | head -1)
if [ -z "$BUILT_LIB" ]; then
    echo "ERROR: libmonero_wallet2_api_c.dylib not found under $RELEASE_DIR"
    exit 1
fi

OUT_LIB="$OUTPUT_DIR/libwallet2_api_c.dylib"
check_version_text "$BUILT_LIB"
install_simulator_library "$BUILT_LIB"
write_build_info "$HOST_ABI" "$OUT_LIB" "$SIM_SDK"
echo "Simulator library: $OUT_LIB"
file "$OUT_LIB"
xcrun otool -D "$OUT_LIB"
