#!/bin/bash
#
# Build monero_c for armv7-apple-ios (iPhone 4, iOS 7.1.2) as one static
# library.
#
# PREREQUISITES:
#   1. iOS 15.5 SDK (extracted from Xcode 13.4.1) at ~/Dev/armv7-toolchain/iPhoneOS15.5.sdk
#      (the last SDK with armv7 libraries).
#      Download Xcode 13.4.1 from: https://developer.apple.com/download/all/?q=xcode%2013.4
#      Extract: xip -x Xcode_13.4.1.xip
#      Copy SDK: cp -RL Xcode.app/.../SDKs/iPhoneOS.sdk ~/Dev/armv7-toolchain/iPhoneOS15.5.sdk
#   2. A current Xcode: its clang compiles everything, the 15.5 SDK supplies
#      the armv7 headers and libraries.
#   3. Go (for the SimplyBS build system): brew install go
#   4. Python 3 (for patch-simplybs-armv7.py).
#
# USAGE:
#   IOS_SDK=~/Dev/armv7-toolchain/iPhoneOS15.5.sdk ./Inkan/Scripts/build-monero-c.sh
#
# OUTPUT:
#   Inkan/Libraries/build/lib/libmonero_wallet2_api_c.a
#       monero_c plus every static archive of Monero itself (wallet2, crypto,
#       ringct, bc-ur, polyseed, ...), combined into one archive.
#   Inkan/Libraries/build/lib/libmonero_wallet2_api_c.build-info.txt
#       the toolchain, source commits and patches it was built with.
#   Inkan/Libraries/monero_c/contrib/depends/armv7-apple-ios/lib/*.a
#       the third-party dependencies (Boost, OpenSSL, libsodium, ...), which
#       the app links separately.
#   Inkan/Libraries/monero_c/monero_libwallet2_api_c/build/armv7-apple-ios_STATIC/
#       the CMake build tree (the individual archives).
#
# The library is installed only if check_armv7_archives.py accepts it and the
# dependency archives. build-app.sh then refuses to link until
# archive-manifest.sh write has recorded the new archives.
#
# The header (monero_wallet2_api_c.h) is not copied here:
# build-monero-c-sim.sh installs it with the simulator library. After a change
# to the pin or the patches run both scripts, so that the two libraries and
# the header agree.
#
# Every source change the armv7 build needs is made by this script,
# monero-c-common.sh, patch-simplybs-armv7.py or the files in Scripts/patches/,
# so a run from a clean submodule checkout needs no hand edits. The build stops
# if the sources differ from the expected commits in any other way. Re-running
# is safe: SimplyBS skips packages it has already built.
#
# All compile steps run under `nice -n 19`.

set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# Write all output to the terminal and to a log file
mkdir -p "$REPO_ROOT/Inkan/build"
exec > >(tee "$REPO_ROOT/Inkan/build/monero-c-armv7.log") 2>&1

source "$SCRIPT_DIR/monero-c-common.sh"

HOST_ABI="armv7-apple-ios"
OUTPUT_DIR="$REPO_ROOT/Inkan/Libraries/build"

# iOS SDK path — current Xcode clang with the old SDK for armv7 headers/libs
IOS_SDK="${IOS_SDK:-$HOME/Dev/armv7-toolchain/iPhoneOS15.5.sdk}"

echo "=== Inkan: Building monero_c for $HOST_ABI ==="
echo ""

# Check prerequisites
if [ ! -d "$IOS_SDK" ]; then
    echo "ERROR: iOS SDK not found at $IOS_SDK"
    echo ""
    echo "Extract the iOS 15.5 SDK from Xcode 13.4.1:"
    echo "  1. Download Xcode 13.4.1 from Apple Developer"
    echo "  2. xip -x Xcode_13.4.1.xip"
    echo "  3. cp -RL Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk ~/Dev/armv7-toolchain/iPhoneOS15.5.sdk"
    echo ""
    echo "Or set IOS_SDK=/path/to/iPhoneOS15.5.sdk"
    exit 1
fi
IOS_SDK="$(cd "$IOS_SDK" && pwd)"
export IOS_SDK

# Verify clang can target armv7
if ! echo "int main(){return 0;}" | xcrun clang -x c -target armv7-apple-ios7.0 -isysroot "$IOS_SDK" -c -o /dev/null - 2>/dev/null; then
    echo "ERROR: clang cannot compile for armv7-apple-ios7.0"
    echo "Your clang may not support the ARM target."
    exit 1
fi

for tool in go python3 git; do
    if ! command -v "$tool" &> /dev/null; then
        echo "ERROR: $tool is required (brew install $tool)"
        exit 1
    fi
done

echo "Prerequisites OK:"
echo "  iOS SDK: $IOS_SDK"
echo "  clang:   $(xcrun clang --version | head -1)"
echo ""

prepare_sources

echo ""
echo "=== Building dependencies via SimplyBS ==="
echo "This takes 30-60 minutes on the first run..."
echo ""
prepare_simplybs
build_dependencies "$HOST_ABI" "$MONERO_C_PACKAGES"

echo ""
echo "=== Building monero_c ==="
setup_build_env "$HOST_ABI"

# 32-bit iOS has no thread-local storage before iOS 9 (clang: "thread-local
# storage is not supported for the current target"), so thread_local and
# __thread become plain statics, as in build-app.sh. libc++'s availability
# markup for std::optional and friends (iOS 11+) is turned off; the app links
# a shim for the runtime symbols iOS 7's libc++ lacks.
export CFLAGS="${CFLAGS:-} -Dthread_local=static -D__thread=static"
export CXXFLAGS="${CXXFLAGS:-} -Dthread_local=static -D__thread=static -D_LIBCPP_DISABLE_AVAILABILITY -DBOOST_MATH_DISABLE_THREADS -DBOOST_NO_CXX11_THREAD_LOCAL"

# Monero picks the ARMv7 floating-point unit by asking whether the compiler
# accepts -mfpu=vfp4, and clang always does, so it would build for VFPv4
# (Cortex-A7/A15). The iPhone 4's A4 is a Cortex-A8: VFPv3 with NEON, which is
# what clang's armv7-apple-ios default already targets. Presetting the probe
# results leaves the default alone. The hard-float probe is preset too: iOS
# uses the soft-float calling convention, and Monero keeps -mfloat-abi=softfp.
cmake_build "$HOST_ABI" STATIC \
    -DCXX_ACCEPTS_VFP4:BOOL=OFF \
    -DCXX_ACCEPTS_VFP3_D16:BOOL=OFF \
    -DCXX_ACCEPTS_MFLOAT_HARD:BOOL=OFF

# --- Combine -----------------------------------------------------------------

echo ""
echo "=== Combining static archives ==="
ARCHIVES=()
while IFS= read -r archive; do
    ARCHIVES+=("$archive")
done < <(find "$CMAKE_BUILD_DIR" -name '*.a' | sort)
if [ ${#ARCHIVES[@]} -eq 0 ]; then
    echo "ERROR: no static archives found under $CMAKE_BUILD_DIR"
    exit 1
fi
printf '  %s\n' "${ARCHIVES[@]#$CMAKE_BUILD_DIR/}"
COMBINED="$OUTPUT_DIR/lib/libmonero_wallet2_api_c.a"
NEW_COMBINED="$CMAKE_BUILD_DIR/combined/libmonero_wallet2_api_c.a"
mkdir -p "$(dirname "$NEW_COMBINED")"
xcrun libtool -static -no_warning_for_no_symbols -o "$NEW_COMBINED" "${ARCHIVES[@]}"

echo ""
echo "=== Checking the archives the app links ==="
DEP_LIBS="$("$SCRIPT_DIR/archive-manifest.sh" list | grep -v "/libmonero_wallet2_api_c.a$")"
python3 "$SCRIPT_DIR/check_armv7_archives.py" "$NEW_COMBINED" $DEP_LIBS \
    || die "the archives failed the checks above; $COMBINED was not replaced"

mkdir -p "$OUTPUT_DIR/lib"
mv -f "$NEW_COMBINED" "$COMBINED"
write_build_info "$HOST_ABI" "$COMBINED" "$IOS_SDK"

echo ""
echo "=== Build complete ==="
echo "Library:      $COMBINED"
echo "Dependencies: $PREFIX/lib"
file "$COMBINED"
ls -la "$COMBINED"
