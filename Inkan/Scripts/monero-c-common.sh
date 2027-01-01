#!/bin/bash
#
# Shared steps for build-monero-c.sh (armv7-apple-ios) and
# build-monero-c-sim.sh (aarch64-apple-ios-simulator). Source it; do not run
# it. The caller sets SCRIPT_DIR and REPO_ROOT first.
#
# Neither build uses monero_c's build_single.sh or contrib/depends/Makefile:
# the Makefile resets the SimplyBS checkout on every run (undoing
# patch-simplybs-armv7.py), and build_single.sh always runs the Makefile.
# The functions below do the same steps in the same order.
#
# Every compile step runs under `nice -n 19` so that a build does not starve
# other work on the machine (simulator test runs are timing-sensitive).

die() {
    echo "ERROR: $*" >&2
    exit 1
}

# SimplyBS takes its directories and options from SIMPLYBS_* variables, and
# xcrun its compiler from TOOLCHAINS. Only this file may set them.
for name in $(compgen -e); do
    case "$name" in
        SIMPLYBS_* | TOOLCHAINS) unset "$name" ;;
    esac
done
unset name

# The cache of built dependencies is tied to the path of this directory as the
# scripts write it. INK_MONERO_C_DIR gives another path to the same directory,
# such as one through a symbolic link under which the cache was made. It cannot
# lead to another checkout, and every check below applies as without it.
MONERO_C_DIR="$REPO_ROOT/Inkan/Libraries/monero_c"
if [ -n "${INK_MONERO_C_DIR:-}" ]; then
    case "$INK_MONERO_C_DIR" in
        /*) ;;
        *) die "INK_MONERO_C_DIR is not an absolute path: $INK_MONERO_C_DIR" ;;
    esac
    [ "$INK_MONERO_C_DIR" -ef "$MONERO_C_DIR" ] \
        || die "INK_MONERO_C_DIR is not another path to $MONERO_C_DIR: $INK_MONERO_C_DIR"
    MONERO_C_DIR="$INK_MONERO_C_DIR"
fi
DEPENDS_DIR="$MONERO_C_DIR/contrib/depends"
PATCH_DIR="$SCRIPT_DIR/patches"

# The sources these scripts and patches were written for and reviewed with.
# Change them together with the submodule pin.
MONERO_C_COMMIT="33671871de3d51696b66ffb3bd94f744e26974f6"
# The Monero commit monero_c pins, and the tree apply_patches.sh makes of it.
# That script commits monero_c's patches with the current date, so the final
# commit differs from checkout to checkout; the final tree does not.
MONERO_COMMIT="22578c3f7d7b4b6dd85ff7daa42a827d97cc53d0"
MONERO_PATCHED_TREE="7f57f2bb4e295137a3455a9e441ebc113c8069d2"
SIMPLYBS_HASH="9b1e86953fde5827d903243fc230ad66d39b6de0"
# What patch-simplybs-armv7.py changes in SimplyBS, sorted
SIMPLYBS_CHANGES="host/main.go
packages/boost@1_90_0.json
packages/native/_.json
packages/native/xcode-toolchain.json
packages/openssl.json
packages/zeromq.json"

NICE="nice -n 19"
NPROC=$(sysctl -n hw.physicalcpu)

# check_commit NAME TREE COMMIT: stop unless TREE has COMMIT checked out.
check_commit() {
    local found
    found="$(git -C "$2" rev-parse HEAD)" || die "$2 is not a git checkout"
    [ "$found" = "$3" ] || die "$1 is at commit $found, but these scripts expect $3
(git submodule update restores the pin; a new pin needs monero-c-common.sh changed too)"
}

# Apply a patch file to a git working tree unless it is already applied.
# Only the working tree changes (no commits, no index).
apply_source_patch() {
    local tree="$1" patch="$2"
    if git -C "$tree" apply --reverse --check "$patch" 2>/dev/null; then
        echo "  already applied: $(basename "$patch")"
    elif git -C "$tree" apply "$patch"; then
        echo "  applied: $(basename "$patch")"
    else
        die "$(basename "$patch") no longer applies to $tree"
    fi
}

# apply_local_patches TREE PATCH_DIR
apply_local_patches() {
    local patch
    for patch in "$2"/*.patch; do
        [ -e "$patch" ] || continue
        apply_source_patch "$1" "$patch"
    done
}

# check_changes TREE PATCH_DIR IGNORE_SUBMODULES
# Stop unless the files in TREE are exactly those of its commit with the
# patches in PATCH_DIR applied. The expected state is put together in a
# temporary index, so neither the working tree nor the real index is touched.
# (Files that .gitignore covers, such as build output, are not looked at.)
check_changes() {
    local tree="$1" patch scratch changed
    scratch="$(mktemp -d)"
    changed="$(
        export GIT_INDEX_FILE="$scratch/index"
        cd "$tree" && git read-tree HEAD || exit 1
        for patch in "$2"/*.patch; do
            [ -e "$patch" ] || continue
            git apply --cached "$patch" || exit 1
        done
        git diff --name-only --ignore-submodules="$3" \
            && git ls-files --others --exclude-standard
    )" || die "cannot compare $tree with its commit and patches"
    rm -rf "$scratch"
    [ -z "$changed" ] || die "unexpected changes in $tree:
$changed"
}

# check_submodules TREE
# Stop unless every submodule of TREE is at its recorded commit and unchanged,
# but for the note that apply_patches.sh appends to assembly files.
check_submodules() {
    local tree="$1" moved path paths file files
    moved="$(git -C "$tree" submodule status --recursive | grep -v '^ ' || true)"
    [ -z "$moved" ] || die "submodules of $tree that are not at their recorded commit:
$moved"
    paths="$(git -C "$tree" submodule --quiet foreach --recursive 'echo "$displaypath"')" \
        || die "cannot list the submodules of $tree"
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        files="$(cd "$tree/$path" && git diff HEAD --name-only --ignore-submodules=dirty \
            && git ls-files --others --exclude-standard)" || die "cannot compare $tree/$path with its commit"
        while IFS= read -r file; do
            [ -n "$file" ] || continue
            { git -C "$tree/$path" show "HEAD:$file" 2>/dev/null
              printf '\n#ifdef __linux__\n.section .note.GNU-stack,"",@progbits\n#endif\n'
            } | cmp -s - "$tree/$path/$file" || die "unexpected change in $tree/$path: $file"
        done <<< "$files"
    done <<< "$paths"
}

# Submodules, monero_c's patches to Monero, and Inkan's own patches to both.
# Stops unless the result is the expected commits plus those patches.
prepare_sources() {
    # Until the submodule is initialised its folder is empty, and git would
    # answer for Inkan's own repository there.
    [ -e "$MONERO_C_DIR/.git" ] || die "the monero_c submodule is not in $MONERO_C_DIR
Run: git submodule update --init --recursive"
    check_commit monero_c "$MONERO_C_DIR" "$MONERO_C_COMMIT"
    cd "$MONERO_C_DIR"
    if [ ! -d "monero/src" ]; then
        echo "Initialising monero_c submodules (this takes a while)..."
        git submodule update --init --force --recursive
    fi

    # monero_c's own patches (UR functions, polyseed, ...). apply_patches.sh
    # does nothing once monero/.patch-applied exists.
    echo "Applying monero_c patches..."
    bash apply_patches.sh monero
    if [ ! -f monero/external/bc-ur/src/ur-decoder.hpp ]; then
        die "monero_c patches are not applied (bc-ur/src/ur-decoder.hpp missing)"
    fi
    git -C monero merge-base --is-ancestor "$MONERO_COMMIT" HEAD \
        || die "monero is not based on commit $MONERO_COMMIT"
    local tree
    tree="$(git -C monero rev-parse 'HEAD^{tree}')"
    [ "$tree" = "$MONERO_PATCHED_TREE" ] || die "monero with monero_c's patches is tree $tree, but these scripts expect $MONERO_PATCHED_TREE"

    # Inkan's patches. Each file says what it does and, if it follows an
    # upstream pull request, which one, so that it can go once that is merged.
    echo "Applying Inkan patches to monero_c and monero..."
    apply_local_patches "$MONERO_C_DIR" "$PATCH_DIR/monero_c"
    apply_local_patches "$MONERO_C_DIR/monero" "$PATCH_DIR/monero"

    # monero is checked on its own; monero_c's other submodules are not built.
    check_changes "$MONERO_C_DIR" "$PATCH_DIR/monero_c" all
    check_changes "$MONERO_C_DIR/monero" "$PATCH_DIR/monero" dirty
    check_submodules "$MONERO_C_DIR/monero"
    echo "Sources are the expected commits plus the patches above."
}

# Clone SimplyBS at the pinned commit, reset it, and patch it. Stops if
# anything else in it differs from that commit.
prepare_simplybs() {
    cd "$DEPENDS_DIR"
    if [ ! -d simplybs/.git ]; then
        git clone https://github.com/mrcyjanek/simplybs
    fi
    (
        cd simplybs
        git cat-file -e "$SIMPLYBS_HASH^{commit}" 2>/dev/null || git fetch -a
        git checkout "$SIMPLYBS_HASH" --force
        git reset --hard
    )
    echo "Patching SimplyBS (armv7-apple-ios host, Xcode toolchain)..."
    python3 "$SCRIPT_DIR/patch-simplybs-armv7.py" "$DEPENDS_DIR/simplybs"
    check_commit SimplyBS "$DEPENDS_DIR/simplybs" "$SIMPLYBS_HASH"
    local changed
    changed="$(git -C "$DEPENDS_DIR/simplybs" status --porcelain --untracked-files=all | cut -c 4- | LC_ALL=C sort)"
    [ "$changed" = "$SIMPLYBS_CHANGES" ] || die "SimplyBS should differ from its commit in
$SIMPLYBS_CHANGES
but differs in
$changed"
}

# build_dependencies HOST PACKAGES
# Builds PACKAGES with SimplyBS, then extracts them (plus native/_/_, whose
# environment file gen_toolchain.cmake.sh sources; monero_c's Makefile relies
# on it being left over from an earlier build step) into
# contrib/depends/HOST and contrib/depends/_native. The archives of HOST then
# lose the times and the user of the build that made them.
build_dependencies() {
    local host="$1" packages="$2"
    local sbs_env=(env
        SIMPLYBS_NATIVE_ENV_DIR="$DEPENDS_DIR/_native"
        SIMPLYBS_ENV_DIR="$DEPENDS_DIR/$host"
        NUM_CORES="$NPROC")
    (
        cd "$DEPENDS_DIR/simplybs"
        $NICE "${sbs_env[@]}" go run . -host "$host" -package "$packages" -build
        rm -rf "$DEPENDS_DIR/$host"
        $NICE "${sbs_env[@]}" go run . -host "$host" -package "native/_/_,$packages" -extract
    )
    python3 "$SCRIPT_DIR/zero-archive-headers.py" "$DEPENDS_DIR/$host/lib"
}

# setup_build_env HOST
# The environment build_single.sh gives CMake, then the toolchain file.
setup_build_env() {
    local host="$1"
    cd "$MONERO_C_DIR"
    source "$DEPENDS_DIR/_native/_source_me_export@native____"
    source "$DEPENDS_DIR/_native/_source_me_export@native__"
    # native/_/_ exports OSX_MIN_VERSION=13.0 for the build machine; the
    # toolchain file would turn it into CMAKE_OSX_DEPLOYMENT_TARGET, and CMake
    # would then override the host's -mios-version-min with 13.0.
    unset OSX_MIN_VERSION
    export PREFIX="$DEPENDS_DIR/$host"
    export HOST="$host"
    export TARGET="$host"
    export HOME="$DEPENDS_DIR/_native/home/user"
    export PATH="$DEPENDS_DIR/_native/bin:$DEPENDS_DIR/_native/_/bin:/usr/bin:/bin"
    export SOURCE_DATE_EPOCH="$(git -C "$MONERO_C_DIR" show -s --format=%ct HEAD)"
    export ZERO_AR_DATE=1

    TOOLCHAIN="$DEPENDS_DIR/$host/share/toolchain.cmake"
    mkdir -p "$(dirname "$TOOLCHAIN")"
    (cd "$DEPENDS_DIR" && env HOST="$host" ./gen_toolchain.cmake.sh "$host/share/toolchain.cmake")

    # Trezor support is turned off. It needs protobuf and a USB connection to
    # the device; an air-gapped signer needs neither. monero_c's Trezor
    # functions remain and report that the device is unavailable.
    # Two switches are needed. The generated toolchain sets a plain variable
    # USE_DEVICE_TREZOR=ON for every iOS host, which would shadow a cache
    # entry, so it is rewritten here; and Monero's CheckTrezor.cmake declares
    # option(USE_DEVICE_TREZOR ... ON) under the old CMP0077 behaviour, which
    # discards that plain variable, so cmake_build also passes
    # -DUSE_DEVICE_TREZOR:BOOL=OFF.
    /usr/bin/sed -i '' 's/set(USE_DEVICE_TREZOR ON)/set(USE_DEVICE_TREZOR OFF)/' "$TOOLCHAIN"
    grep -q 'set(USE_DEVICE_TREZOR OFF)' "$TOOLCHAIN"
}

# The text that follows Monero's version number in the library: the commit that
# monero_c's patches start from. Monero itself would take the last commit, which
# apply_patches.sh makes with the present time and the git name of the builder.
version_tag() {
    echo "${MONERO_COMMIT:0:9}-patched"
}

# check_version_text LIBRARY
# Stop unless every version text in LIBRARY is the one above.
check_version_text() {
    local found
    found="$(LC_ALL=C grep -aoE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+-[0-9A-Za-z-]+' "$1" | LC_ALL=C sort -u)" || true
    [[ "$found" =~ ^[0-9.]+-"$(version_tag)"$ ]] \
        || die "the version text in $1 should end in -$(version_tag), but the library has: ${found:-none}"
}

# list_archives DIRECTORY
# Every static archive below it, in an order that does not depend on the
# language settings of whoever builds.
list_archives() {
    find "$1" -name '*.a' | LC_ALL=C sort
}

# combine_archives OUTPUT DIRECTORY
# Makes one archive of all those below DIRECTORY.
combine_archives() {
    local output="$1" directory="$2" archive
    local archives=()
    while IFS= read -r archive; do
        archives+=("$archive")
    done < <(list_archives "$directory")
    [ ${#archives[@]} -gt 0 ] || die "no static archives found under $directory"
    printf '  %s\n' "${archives[@]#$directory/}"
    mkdir -p "$(dirname "$output")"
    xcrun libtool -static -no_warning_for_no_symbols -o "$output" "${archives[@]}"
    # ZERO_AR_DATE leaves the permissions, which come from the builder's umask
    python3 "$SCRIPT_DIR/zero-archive-headers.py" "$(dirname "$output")"
}

# cmake_build HOST OUTPUT_MODE [EXTRA_CMAKE_ARGS...]   (sets CMAKE_BUILD_DIR)
cmake_build() {
    local host="$1" mode="$2"
    shift 2
    CMAKE_BUILD_DIR="$MONERO_C_DIR/monero_libwallet2_api_c/build/${host}_${mode}"
    rm -rf "$CMAKE_BUILD_DIR"
    mkdir -p "$CMAKE_BUILD_DIR"
    (
        cd "$CMAKE_BUILD_DIR"
        $NICE cmake -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
            -DMONERO_FLAVOR=monero \
            -DCMAKE_BUILD_TYPE=Release \
            -DHOST_ABI="$host" \
            -DOUTPUT_MODE="$mode" \
            -DUSE_DEVICE_TREZOR:BOOL=OFF \
            -DSOURCE_VERSION_TAG="$(version_tag)" \
            "$@" \
            ../..
        $NICE make -j"$NPROC"
    )
}

# write_build_info HOST LIBRARY SDK
# Record next to LIBRARY what it was built with and from. No date and no
# paths, so that an unchanged rebuild gives an unchanged file.
write_build_info() {
    local host="$1" library="$2" sdk="$3" patch
    local info="${library%.*}.build-info.txt"
    {
        echo "library    $(basename "$library")"
        echo "sha256     $(shasum -a 256 "$library" | cut -d ' ' -f 1)"
        echo "host       $host"
        echo "xcode      $(xcodebuild -version | paste -s -d ' ' -)"
        echo "clang      $(xcrun clang --version | head -1)"
        echo "sdk        $(plutil -extract CanonicalName raw "$sdk/SDKSettings.plist") $(plutil -extract ProductBuildVersion raw "$sdk/System/Library/CoreServices/SystemVersion.plist")"
        echo "monero_c   $(git -C "$MONERO_C_DIR" rev-parse HEAD)"
        echo "monero     $MONERO_COMMIT"
        echo "           with monero_c's patches: tree $(git -C "$MONERO_C_DIR/monero" rev-parse 'HEAD^{tree}')"
        echo "simplybs   $SIMPLYBS_HASH"
        echo "patches    (sha256)"
        for patch in "$SCRIPT_DIR/patch-simplybs-armv7.py" "$PATCH_DIR"/monero_c/*.patch "$PATCH_DIR"/monero/*.patch; do
            echo "  $(shasum -a 256 "$patch" | cut -d ' ' -f 1)  ${patch#"$SCRIPT_DIR"/}"
        done
    } > "$info"
    echo "Build info: $info"
}

# install_simulator_library DYLIB
# Put the simulator library, and the header it was built with, where the Xcode
# project and build-app.sh look for them.
# The test target links -lwallet2_api_c and project.yml copies the file into
# the bundle as libwallet2_api_c.dylib, so give it the matching install name
# (CMake names it @rpath/libmonero_wallet2_api_c.dylib). Changing the name
# breaks the linker's ad-hoc signature, which the simulator needs, so sign it
# again (ad hoc, as the linker did).
install_simulator_library() {
    local built="$1" build="$REPO_ROOT/Inkan/Libraries/build" renamed name
    renamed="$(dirname "$built")/libwallet2_api_c.dylib"
    cp "$built" "$renamed"
    xcrun install_name_tool -id "@rpath/libwallet2_api_c.dylib" "$renamed"
    codesign --force --sign - "$renamed"
    mkdir -p "$build/sim" "$build/include"
    mv -f "$renamed" "$build/sim/libwallet2_api_c.dylib"
    for name in monero_wallet2_api_c.h monero_checksum.h; do
        cp "$MONERO_C_DIR/monero_libwallet2_api_c/src/main/cpp/$name" "$build/include/$name"
    done
}

# monero_c's Makefile list, less:
#   protobuf, native/protobuf  only used for Trezor support, which is turned
#                              off (see setup_build_env);
#   icu4c                      SimplyBS has no host package of that name at
#                              this pin (it logs "not found" and skips it).
MONERO_C_PACKAGES="native/cmake,native/python@3.14,native/git,native/_,native/make,native/cmake-toolchain,native/sed,boost@1_90_0,zeromq,unbound,sodium,openssl,libiconv,zlib"
