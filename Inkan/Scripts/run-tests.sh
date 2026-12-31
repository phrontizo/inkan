#!/bin/bash
#
# Run Inkan unit tests on macOS (no simulator needed).
# Compiles storage/crypto tests as a native macOS test bundle using xctest.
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
for f in INKOldFormat.m INKSecureStorageTests.m INKBruteForceGuardTests.m INKWalletStoreTests.m INKWalletSaveTests.m INKPassphraseAttemptTests.m INKRestoreHeightTests.m; do
    echo "  CC $f"
    TEST_SRCS="$TEST_SRCS $TESTS_SRC/$f"
done

echo "=== Building test bundle ==="

BUNDLE="$BUILD_DIR/InkanTests.xctest"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE"

xcrun clang -bundle -o "$BUNDLE/InkanTests" \
    $IMPL_SRCS $TEST_SRCS \
    $INCLUDES $COMMON \
    2>&1

echo "=== Running tests ==="

XCTEST_PATH="$(xcode-select -p)/Platforms/MacOSX.platform/Developer/Library/Xcode/Agents/xctest"
if [ ! -f "$XCTEST_PATH" ]; then
    XCTEST_PATH="$(xcode-select -p)/usr/bin/xctest"
fi

"$XCTEST_PATH" "$BUNDLE" 2>&1

echo ""
echo "=== Done ==="
