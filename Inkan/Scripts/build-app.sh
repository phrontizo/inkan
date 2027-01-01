#!/bin/bash
#
# Build Inkan.app for iPhone 4 (armv7, iOS 7.0)
# Uses clang directly — no Xcode project needed.
#
# Links monero_c: the combined static library in Libraries/build/lib (monero_c
# plus all of Monero's own archives, bc-ur included) and the third-party
# dependency archives that build-monero-c.sh leaves in the monero_c submodule.
# Both come from:
#   IOS_SDK=~/Dev/armv7-toolchain/iPhoneOS15.5.sdk ./Inkan/Scripts/build-monero-c.sh
# archive-manifest.sh lists them and checks them against the hashes recorded
# after that build.
#
# Environment:
#   IOS_SDK             the iOS 15.5 SDK
#   INK_LD              the linker (default: the one in Xcode 13.4.1)
#   INK_RESTORE_HEIGHT  a restore height later than RESTORE_HEIGHT below
#
set -e
set -o pipefail

# xcrun would take another toolchain's compiler from an inherited TOOLCHAINS
unset TOOLCHAINS

# Without this, the linker copies the times of the archive members it links into the
# app's debug entries, and ar notes when it made an archive. Two builds of the same
# sources would then differ.
export ZERO_AR_DATE=1

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
INKAN_SRC="$REPO_ROOT/Inkan/Inkan"
LIBRARIES="$REPO_ROOT/Inkan/Libraries"
IOS_SDK="${IOS_SDK:-$HOME/Dev/armv7-toolchain/iPhoneOS15.5.sdk}"
MONERO_LIB="$LIBRARIES/build/lib"
MONERO_INCLUDE="$LIBRARIES/build/include"
# Use monero_c's internal bc-ur (matches the compiled library's ABI)
BCUR_SRC="$LIBRARIES/monero_c/monero/external/bc-ur/src"
BUILD_DIR="$REPO_ROOT/Inkan/build"
APP_DIR="$BUILD_DIR/Inkan.app"

# The current Xcode compiles, but Xcode 13.4.1 links (ld64-764). The linker in
# Xcode 27.3 (ld-27200) leaves bit 0 out of the entry point and of every pointer
# to Thumb code, so the phone would run Thumb code as ARM code and crash at once.
INK_LD="${INK_LD:-/Applications/Xcode-13.4.1.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/ld}"

# Restore height the app puts in the pairing QR code: slightly below the chain
# height, which was 3838661 on 2026-12-29. Raise it with each release. It is
# never fetched: this build must not depend on what a web service answers.
RESTORE_HEIGHT=3838000

die() {
    echo "ERROR: $*" >&2
    exit 1
}

# If this build fails, deploy.sh must not find the app from an earlier one
rm -rf "$APP_DIR"

# Check every input before building anything
BLOCK_HEIGHT="${INK_RESTORE_HEIGHT-$RESTORE_HEIGHT}"
[[ "$BLOCK_HEIGHT" =~ ^[123456789][0123456789]{6,7}$ ]] && [ "$BLOCK_HEIGHT" -ge "$RESTORE_HEIGHT" ] \
    || die "INK_RESTORE_HEIGHT must be 7 or 8 digits and at least $RESTORE_HEIGHT, not '$BLOCK_HEIGHT'"
[ -x "$INK_LD" ] && [ ! -d "$INK_LD" ] || die "linker not found at $INK_LD (install Xcode 13.4.1 as /Applications/Xcode-13.4.1.app, or set INK_LD to its ld)"
[ -f "$IOS_SDK/SDKSettings.plist" ] || die "iOS SDK not found at $IOS_SDK (set IOS_SDK)"
[ -f "$MONERO_INCLUDE/monero_wallet2_api_c.h" ] || die "missing $MONERO_INCLUDE/monero_wallet2_api_c.h"
[ -f "$BCUR_SRC/ur-decoder.hpp" ] || die "missing bc-ur headers in $BCUR_SRC (run build-monero-c.sh, which adds them)"
"$SCRIPT_DIR/archive-manifest.sh" verify
DEP_LIBS="$("$SCRIPT_DIR/archive-manifest.sh" list | grep -v "/libmonero_wallet2_api_c.a$")"

CC="xcrun clang"
CXX="xcrun clang++"
TARGET="-target armv7-apple-ios7.0"
SYSROOT="-isysroot $IOS_SDK"

# -fstack-protector-strong: a function with a buffer on the stack ends the app if
# something has written past the end of the buffer.
COMMON_FLAGS="$TARGET $SYSROOT -arch armv7 -miphoneos-version-min=7.0 -fstack-protector-strong"
OBJC_FLAGS="$COMMON_FLAGS -fobjc-arc -fmodules -Werror"
CXX_FLAGS="$COMMON_FLAGS -std=c++17 -stdlib=libc++ -D_LIBCPP_DISABLE_AVAILABILITY -DBOOST_MATH_DISABLE_THREADS -Dthread_local=static -D__thread=static"

INCLUDES="-I$MONERO_INCLUDE -I$BCUR_SRC"
# Add all source subdirectories for header search. Everything found is sorted, as find
# gives the order of the folder, and another copy may have another.
for dir in $(find "$INKAN_SRC" -type d | LC_ALL=C sort); do
    INCLUDES="$INCLUDES -I$dir"
done

# Write height into a header the app can read
# Use #ifndef guards so Xcode builds (which define these via GCC_PREPROCESSOR_DEFINITIONS)
# don't get "macro redefined" warnings.
cat > "$INKAN_SRC/Crypto/INKBuildConfig.h" << HEIGHTEOF
// Auto-generated at build time by build-app.sh
// For Xcode/simulator builds, values come from GCC_PREPROCESSOR_DEFINITIONS
#ifndef INK_BUILD_RESTORE_HEIGHT
#define INK_BUILD_RESTORE_HEIGHT $BLOCK_HEIGHT
#endif
#ifndef INK_BUILD_DATE
#define INK_BUILD_DATE "$(date +%Y-%m-%d)"
#endif
HEIGHTEOF

echo "=== Building Inkan.app for armv7 ==="
mkdir -p "$BUILD_DIR/obj"

# Step 0: Compile C++17 runtime shim (std::bad_optional_access, std::bad_variant_access)
echo "--- Compiling C++17 shim ---"
cat > "$BUILD_DIR/obj/cxx17_shim.cpp" << 'SHIMEOF'
// Provide C++17 runtime symbols missing from iOS <11 libc++.
// These classes live in bare namespace std (not the versioned inline namespace).
#include <exception>
#include <stdexcept>

namespace std {

class bad_optional_access : public exception {
public:
    bad_optional_access() noexcept = default;
    ~bad_optional_access() noexcept override;
    const char* what() const noexcept override;
};
bad_optional_access::~bad_optional_access() noexcept {}
const char* bad_optional_access::what() const noexcept { return "bad optional access"; }

class bad_variant_access : public exception {
public:
    bad_variant_access() noexcept = default;
    ~bad_variant_access() noexcept override;
    const char* what() const noexcept override;
};
bad_variant_access::~bad_variant_access() noexcept {}
const char* bad_variant_access::what() const noexcept { return "bad variant access"; }

} // namespace std
SHIMEOF
$CXX $CXX_FLAGS -fvisibility=default -fno-visibility-inlines-hidden -c "$BUILD_DIR/obj/cxx17_shim.cpp" -o "$BUILD_DIR/obj/cxx17_shim.o"

# Step 0b: Compile atomic shim with -fno-builtin
# Nothing references __atomic_is_lock_free at the current monero_c pin, but the
# 15.5 SDK exports it for armv7 and iOS 7 does not: without the shim, a future
# reference would link here and then stop the app launching on the phone.
echo "--- Compiling atomic shim ---"
$CC $COMMON_FLAGS -fno-builtin -c "$INKAN_SRC/Crypto/atomic_shim.c" -o "$BUILD_DIR/obj/atomic_shim.o"
OBJ_FILES="$BUILD_DIR/obj/atomic_shim.o"

# Step 1: Compile all Objective-C files
echo "--- Compiling Objective-C sources ---"
for src in $(find "$INKAN_SRC" -name "*.m" | LC_ALL=C sort); do
    obj="$BUILD_DIR/obj/$(basename "$src" .m).o"
    echo "  CC $(basename $src)"
    $CC $OBJC_FLAGS $INCLUDES -c "$src" -o "$obj"
    OBJ_FILES="$OBJ_FILES $obj"
done

# Step 2: Compile Objective-C++ files (INKURBridge.mm, against bc-ur)
echo "--- Compiling Objective-C++ sources ---"
for src in $(find "$INKAN_SRC" -name "*.mm" | LC_ALL=C sort); do
    obj="$BUILD_DIR/obj/$(basename "$src" .mm).o"
    echo "  CXX $(basename $src)"
    $CXX $CXX_FLAGS $OBJC_FLAGS $INCLUDES -c "$src" -o "$obj"
    OBJ_FILES="$OBJ_FILES $obj"
done

# Step 3: Link
echo "--- Linking ---"
FRAMEWORKS="-framework UIKit -framework Foundation -framework Security -framework AVFoundation"
FRAMEWORKS="$FRAMEWORKS -framework CoreImage -framework CoreGraphics -framework QuartzCore"
FRAMEWORKS="$FRAMEWORKS -framework CoreMedia -framework CoreVideo -framework MobileCoreServices"

# Create a static lib from the shim so the linker sees it as a library
xcrun ar rcs "$BUILD_DIR/obj/libcxx17shim.a" "$BUILD_DIR/obj/cxx17_shim.o"

# The combined library holds all of Monero's own archives, so the monero_c
# CMake build tree is not linked. The dependency archives are not
# force-loaded: the linker takes only the members Monero's code uses.
# -bind_at_load: ld64 binds lazily by default, and a missing import would then
# surface at its first use, possibly while signing, instead of at launch.
$CXX $COMMON_FLAGS -stdlib=libc++ "-fuse-ld=$INK_LD" -Wl,-bind_at_load \
    $OBJ_FILES \
    -force_load "$BUILD_DIR/obj/libcxx17shim.a" \
    -force_load "$MONERO_LIB/libmonero_wallet2_api_c.a" \
    $DEP_LIBS \
    $FRAMEWORKS \
    -lc++ -lc++abi \
    -o "$BUILD_DIR/Inkan"

echo "--- Binary built ---"
file "$BUILD_DIR/Inkan"
echo "Size: $(du -h "$BUILD_DIR/Inkan" | cut -f1)"

# Step 4: Refuse a binary the phone could not run
echo "--- Checking binary ---"
python3 "$SCRIPT_DIR/check_device_binary.py" "$BUILD_DIR/Inkan" \
    || die "$BUILD_DIR/Inkan failed the checks above; no app bundle was made"

# Step 5: Create .app bundle
echo "--- Creating Inkan.app bundle ---"
mkdir -p "$APP_DIR"
cp "$BUILD_DIR/Inkan" "$APP_DIR/"
cp "$INKAN_SRC/Resources/Info.plist" "$APP_DIR/"

# Generate and copy icons
python3 "$REPO_ROOT/Inkan/Scripts/generate-icons.py"
cp "$BUILD_DIR/icons/"*.png "$APP_DIR/"

# Create PkgInfo
echo -n "APPL????" > "$APP_DIR/PkgInfo"

# Copy licence files (required for binary distribution of Apache-2.0 / BSD-3-Clause deps)
cp "$REPO_ROOT/LICENSE" "$APP_DIR/"
cp "$REPO_ROOT/THIRD-PARTY-NOTICES" "$APP_DIR/"

echo ""
echo "=== Build complete ==="
echo "App bundle: $APP_DIR"
ls -la "$APP_DIR/"
echo ""
echo "To install on iPhone 4:"
echo "  1. Read \"Installing the app\" in README.md. Never install an older version over a wallet that a newer one has saved."
echo "  2. ./Inkan/Scripts/deploy.sh"
echo "     It signs with: ldid -S$SCRIPT_DIR/Inkan.entitlements $APP_DIR/Inkan"
