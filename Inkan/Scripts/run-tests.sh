#!/bin/bash
#
# Run Inkan unit tests on macOS (no simulator needed).
# Compiles the storage and crypto tests, and those of the bridge that puts QR
# codes together, as a native macOS test bundle using xctest.
#
# The bridge needs bc-ur, whose sources are in the monero_c submodule once one
# of the library builds has added them. Without them the other tests run all the
# same, but the script then fails and says so.
#
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
INKAN_SRC="$REPO_ROOT/Inkan/Inkan"
TESTS_SRC="$REPO_ROOT/Inkan/InkanTests"
BUILD_DIR="$REPO_ROOT/Inkan/build/tests"

mkdir -p "$BUILD_DIR"

INCLUDES=""
for dir in $(find "$INKAN_SRC" -type d); do
    INCLUDES="$INCLUDES -I$dir"
done

COMMON="-Wall -Wextra -Werror -fobjc-arc -framework Foundation -framework Security -framework XCTest"
COMMON="$COMMON -F$(xcode-select -p)/Platforms/MacOSX.platform/Developer/Library/Frameworks"
COMMON="$COMMON -rpath $(xcode-select -p)/Platforms/MacOSX.platform/Developer/Library/Frameworks"

echo "=== Compiling test sources ==="

# Compile the implementation files we're testing (storage layer only — no UIKit)
IMPL_SRCS=""
for f in INKSecureStorage.m INKBruteForceGuard.m INKWalletStore.m; do
    echo "  CC $f"
    IMPL_SRCS="$IMPL_SRCS $INKAN_SRC/Storage/$f"
done
for f in INKSecurityUtils.m INKRestoreHeight.m; do
    echo "  CC $f"
    IMPL_SRCS="$IMPL_SRCS $INKAN_SRC/Utilities/$f"
done

# Compile test files (storage, crypto and restore height only — no UIKit or monero_c deps)
TEST_SRCS=""
for f in INKOldFormat.m INKFreedMemory.m INKFreedMemoryTests.m INKSecureStorageTests.m INKBruteForceGuardTests.m INKWalletStoreTests.m INKWalletSaveTests.m INKPassphraseAttemptTests.m INKRestoreHeightTests.m; do
    echo "  CC $f"
    TEST_SRCS="$TEST_SRCS $TESTS_SRC/$f"
done

# The bridge, against the same sources of bc-ur as the app. They are somebody
# else's, so their warnings are off.
BCUR_SRC="$REPO_ROOT/Inkan/Libraries/monero_c/monero/external/bc-ur/src"
BRIDGE_OBJS=""
if [ -f "$BCUR_SRC/ur-decoder.hpp" ]; then
    rm -rf "$BUILD_DIR/bridge"
    mkdir -p "$BUILD_DIR/bridge"
    for f in "$BCUR_SRC"/*.c "$BCUR_SRC"/*.cpp; do
        obj="$BUILD_DIR/bridge/$(basename "$f").o"
        case "$f" in
            *.cpp) xcrun clang++ -std=c++17 -O2 -DNDEBUG -w -c "$f" -o "$obj" ;;
            *) xcrun clang -O2 -DNDEBUG -w -c "$f" -o "$obj" ;;
        esac
        BRIDGE_OBJS="$BRIDGE_OBJS $obj"
    done
    for f in "$INKAN_SRC/QR/INKURBridge.mm" "$TESTS_SRC/INKURFrames.mm"; do
        echo "  CXX $(basename "$f")"
        obj="$BUILD_DIR/bridge/$(basename "$f").o"
        xcrun clang++ -std=c++17 -Wall -Wextra -Werror -fobjc-arc -isystem "$BCUR_SRC" -I"$INKAN_SRC/QR" -c "$f" -o "$obj"
        BRIDGE_OBJS="$BRIDGE_OBJS $obj"
    done
    echo "  CC INKURBridgeTests.m"
    BRIDGE_OBJS="$BRIDGE_OBJS $TESTS_SRC/INKURBridgeTests.m -lc++"
fi

echo "=== Building test bundle ==="

BUNDLE="$BUILD_DIR/InkanTests.xctest"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE"

xcrun clang -bundle -o "$BUNDLE/InkanTests" \
    $IMPL_SRCS $TEST_SRCS $BRIDGE_OBJS \
    $INCLUDES $COMMON \
    2>&1

echo "=== Running tests ==="

XCTEST_PATH="$(xcode-select -p)/Platforms/MacOSX.platform/Developer/Library/Xcode/Agents/xctest"
if [ ! -f "$XCTEST_PATH" ]; then
    XCTEST_PATH="$(xcode-select -p)/usr/bin/xctest"
fi

"$XCTEST_PATH" "$BUNDLE" 2>&1

echo ""
if [ -z "$BRIDGE_OBJS" ]; then
    echo "ERROR: INKURBridgeTests did not run: $BCUR_SRC is missing."
    echo "Run Inkan/Scripts/build-monero-c.sh or build-monero-c-sim.sh, which add it. The other tests passed."
    exit 1
fi
echo "=== Done ==="
