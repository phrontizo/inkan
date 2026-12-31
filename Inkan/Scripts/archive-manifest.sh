#!/bin/bash
#
# The static archives build-app.sh links, and the sha256 manifest that ties
# them to a library build somebody meant to make.
#
#   archive-manifest.sh list     print their paths, the combined library first
#   archive-manifest.sh verify   fail unless every one matches the manifest
#   archive-manifest.sh write    record the archives that are there now
#
# build-monero-c.sh makes them all, ten of the eleven inside the monero_c
# submodule. Run `write` only after a library build you meant to make. If the
# combined library is committed, commit the manifest together with it.
#
set -eo pipefail

SIGNER_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MANIFEST="$SIGNER_DIR/Libraries/archives.sha256"
COMBINED="Libraries/build/lib/libmonero_wallet2_api_c.a"
DEPS="Libraries/monero_c/contrib/depends/armv7-apple-ios/lib"

# The dependency archives the link takes objects from. Not every archive in
# $DEPS: the rest contribute nothing, two Boost test archives define main(),
# and libboost_atomic weakly imports clock_gettime (iOS 10).
DEP_ARCHIVES="
    libboost_filesystem.a
    libboost_thread.a
    libboost_chrono.a
    libboost_serialization.a
    libboost_program_options.a
    libssl.a
    libcrypto.a
    libsodium.a
    libunbound.a
    libzmq.a
"

die() {
    echo "ERROR: $*" >&2
    exit 1
}

ARCHIVES=("$COMBINED")
for name in $DEP_ARCHIVES; do
    ARCHIVES+=("$DEPS/$name")
done

sha256_of() {
    [ -f "$SIGNER_DIR/$1" ] || die "missing $SIGNER_DIR/$1 (run build-monero-c.sh)"
    shasum -a 256 "$SIGNER_DIR/$1" | cut -d ' ' -f 1
}

case "${1:-}" in
list)
    printf "$SIGNER_DIR/%s\n" "${ARCHIVES[@]}"
    ;;
verify)
    [ -f "$MANIFEST" ] || die "missing $MANIFEST
In a new checkout run build-monero-c.sh, then archive-manifest.sh write."
    for archive in "${ARCHIVES[@]}"; do
        # Looked up by name, so an archive the manifest omits is an error
        expected="$(awk -v path="$archive" '$2 == path { print $1 }' "$MANIFEST")"
        [ -n "$expected" ] || die "$archive is not in $MANIFEST"
        actual="$(sha256_of "$archive")"
        [ "$actual" = "$expected" ] || die "sha256 of $archive does not match $MANIFEST
  expected $expected
  found    $actual
If you rebuilt the libraries on purpose, run archive-manifest.sh write."
    done
    echo "${#ARCHIVES[@]} archives match $(basename "$MANIFEST")"
    ;;
write)
    LINES=""
    for archive in "${ARCHIVES[@]}"; do
        hash="$(sha256_of "$archive")"
        LINES="$LINES$hash  $archive"$'\n'
    done
    printf '%s' "$LINES" > "$MANIFEST"
    echo "Wrote $MANIFEST"
    ;;
*)
    die "usage: $(basename "$0") list|verify|write"
    ;;
esac
