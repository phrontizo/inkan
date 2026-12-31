#!/usr/bin/env python3
"""Patch a SimplyBS checkout so it can build monero_c's dependencies for
armv7-apple-ios (iPhone 4, iOS 7) and for aarch64-apple-ios-simulator using
the local Xcode toolchain.

Usage:
    patch-simplybs-armv7.py <simplybs-dir>

Environment:
    IOS_SDK  path to the iPhoneOS SDK that still has armv7 libraries
             (default: ~/Dev/armv7-toolchain/iPhoneOS15.5.sdk)

Why this is needed (SimplyBS 9b1e869):

* SimplyBS has no armv7-apple-ios host at all.
* For every Apple host SimplyBS builds its own cross toolchain from source
  (native/osx-cross: a three-stage build of Apple's LLVM fork, plus
  native/cctools-port, native/libtapi, native/libc++, native/xar,
  native/libxml2) and extracts the SDK from Xcode 26.1, which native/apple-sdk
  downloads as a 2.9 GB .xip that only Apple (login required) and a flaky
  mirror serve. None of that can target armv7: SDK 26.1 has no armv7
  libraries. For the two hosts this project needs we replace the whole
  toolchain with the local Xcode (the same compiler build-app.sh links the
  app with) through a small native/xcode-toolchain package that puts
  wrappers at the paths SimplyBS expects ($NATIVEPREFIX/bin/<host>-clang,
  $NATIVEPREFIX/bin/ar, ...).

The script is idempotent: build-monero-c.sh resets the checkout with
`git checkout --force` and `git reset --hard` before calling it, and a
second run on an already patched tree changes nothing.
"""
import json
import os
import subprocess
import sys

XCODE_HOSTS = ["armv7-apple-ios", "aarch64-apple-ios-simulator"]
# native/_ pulls these in for every *-apple-* host; they make up the
# self-built cross toolchain that XCODE_HOSTS do not use.
APPLE_CROSS_NATIVES = [
    "native/cctools-port",
    "native/libc++",
    "native/libtapi",
    "native/libxml2",
    "native/osx-cross",
    "native/xar",
]
# Hosts that keep SimplyBS's own toolchain (unchanged upstream behaviour).
SELF_BUILT_APPLE_HOSTS = "{*-apple-darwin,aarch64-apple-ios}"

TOOLS = ["ar", "ranlib", "nm", "strip", "libtool", "lipo", "otool",
         "install_name_tool"]


def die(msg):
    print(f"ERROR: {msg}", file=sys.stderr)
    sys.exit(1)


def xcrun(*args):
    try:
        out = subprocess.run(["/usr/bin/xcrun", *args], check=True,
                             capture_output=True, text=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError) as exc:
        die(f"xcrun {' '.join(args)} failed: {exc}")
    if not out:
        die(f"xcrun {' '.join(args)} printed nothing")
    return out


def load_json(path):
    with open(path) as f:
        return json.load(f)


def save_json(path, data):
    with open(path, "w") as f:
        json.dump(data, f, indent=4)
        f.write("\n")


def insert_after_last(lines, prefix, new_lines):
    """Insert new_lines after the last entry that starts with prefix."""
    idx = max((i for i, l in enumerate(lines) if l.startswith(prefix)),
              default=None)
    if idx is None:
        die(f"no line starting with {prefix!r} to anchor on")
    lines[idx + 1:idx + 1] = new_lines


def replace_value(lines, key_prefix, new_line):
    """Replace the single entry that starts with key_prefix."""
    hits = [i for i, l in enumerate(lines) if l.startswith(key_prefix)]
    if len(hits) != 1:
        die(f"expected exactly one {key_prefix!r} entry, found {len(hits)}")
    lines[hits[0]] = new_line


def patch_host_go(sbs):
    path = os.path.join(sbs, "host", "main.go")
    with open(path) as f:
        src = f.read()
    if '"armv7-apple-ios"' in src:
        print("host/main.go already patched.")
        return
    # The Host struct used to carry an Env list (SimplyBS a374427, March
    # 2026); at 9b1e869 it only has Triplet and the toolchain lives in
    # packages/native/_.json. Refuse to guess if it changes again.
    if "type Host struct {\n\tTriplet string\n}" not in src:
        die("host/main.go: Host struct is not {Triplet string}; "
            "update patch-simplybs-armv7.py for this SimplyBS version")
    anchor = '\t"aarch64-apple-ios":           {Triplet: "aarch64-apple-ios"},\n'
    if anchor not in src:
        die("host/main.go: aarch64-apple-ios host entry not found")
    src = src.replace(
        anchor, anchor + '\t"armv7-apple-ios":             {Triplet: "armv7-apple-ios"},\n')
    with open(path, "w") as f:
        f.write(src)
    print("Patched host/main.go (added armv7-apple-ios host).")


def write_xcode_toolchain(sbs, tool_paths):
    """packages/native/xcode-toolchain.json: wrappers around local Xcode."""
    steps = ["*:*:/bin/mkdir -p $STAGING_DIR$NATIVEPREFIX/bin"]

    def wrapper(name, target):
        script = f'#!/bin/sh\\nexec "{target}" "$@"\\n'
        out = f"$STAGING_DIR$NATIVEPREFIX/bin/{name}"
        return [f"*:*:printf '{script}' > {out}", f"*:*:/bin/chmod 755 {out}"]

    for host in XCODE_HOSTS:
        steps += wrapper(f"{host}-clang", tool_paths["clang"])
        steps += wrapper(f"{host}-clang++", tool_paths["clang++"])
    for tool in TOOLS:
        steps += wrapper(tool, tool_paths[tool])
    pkg = {
        "package": "native/xcode-toolchain",
        "version": "0.0.0",
        "type": "native",
        "download": [],
        "dependencies": [],
        "build": {
            "env": [
                "*:none:A_=Wrappers around the local Xcode toolchain, "
                "written by inkan-signer/Scripts/patch-simplybs-armv7.py",
            ],
            "steps": steps,
        },
    }
    save_json(os.path.join(sbs, "packages", "native", "xcode-toolchain.json"), pkg)
    print("Wrote packages/native/xcode-toolchain.json.")


def patch_native_meta(sbs, ios_sdk, sim_sdk, sim_sdk_version):
    path = os.path.join(sbs, "packages", "native", "_.json")
    pkg = load_json(path)
    deps = pkg["dependencies"]
    if "native/xcode-toolchain" in "\n".join(deps):
        print("native/_.json already patched.")
        return

    # 1. Keep the self-built Apple cross toolchain for the hosts that still
    #    use it; give the Xcode hosts the wrapper package instead.
    for name in APPLE_CROSS_NATIVES:
        replace_value(deps, f"*:*-apple-*:{name}",
                      f"*:{SELF_BUILT_APPLE_HOSTS}:{name}")
    deps.append("*:{" + ",".join(XCODE_HOSTS) + "}:native/xcode-toolchain")

    env = pkg["export-env"]

    # 2. Simulator: same variables as upstream, but the SDK is the one in the
    #    local Xcode instead of $NATIVEPREFIX/SDK/iPhoneSimulator26.1.sdk.
    #    That SDK's libc++ refuses deployment targets below iOS 15.0 ("The
    #    selected platform is no longer supported by libc++", an error in
    #    ZeroMQ's -Werror build), so the minimum goes from upstream's 12 to
    #    15.0, which is also the app's simulator deployment target
    #    (project.yml). The armv7 device build is not affected.
    sim = "*:aarch64-apple-ios-simulator:"
    replace_value(env, sim + "SDK_VERSION=", sim + f"SDK_VERSION={sim_sdk_version}")
    replace_value(env, sim + "SDK_PATH=", sim + f"SDK_PATH={sim_sdk}")
    replace_value(env, sim + "IOS_MIN_VERSION=", sim + "IOS_MIN_VERSION=15.0")

    # 3. armv7-apple-ios: modelled on the aarch64-apple-ios block and placed
    #    straight after it (order matters: later generic lines such as
    #    "CPP=$CC -E" must see this host's CC). The deployment target is
    #    iOS 7.0 (iPhone 4 runs iOS 7.1.2).
    a7 = "*:armv7-apple-ios:"
    insert_after_last(env, "*:aarch64-apple-ios:LD=", [
        a7 + "RUST_TRIPLET=armv7-apple-ios",
        # gen_toolchain.cmake.sh maps ARCH=arm to ARCH=armv7-a, ARM=ON,
        # BUILD_64=OFF for Monero's CMake.
        a7 + "ARCH=arm",
        a7 + "CMAKE_SYSTEM_NAME=iOS",
        a7 + "IOS_MIN_VERSION=7.0",
        a7 + "SDK_VERSION=15.5",
        a7 + f"SDK_PATH={ios_sdk}",
        a7 + "CC_target=armv7-apple-ios",
        a7 + "CC=$NATIVEPREFIX/bin/armv7-apple-ios-clang -target $CC_target "
             "-mios-version-min=$IOS_MIN_VERSION -isysroot $SDK_PATH -I$PREFIX/include",
        a7 + "CXX=$NATIVEPREFIX/bin/armv7-apple-ios-clang++ -target $CC_target "
             "-mios-version-min=$IOS_MIN_VERSION -isysroot $SDK_PATH -I$PREFIX/include",
        # Boost.Asio uses the __thread keyword whenever the compiler is Apple
        # clang, but 32-bit iOS 7 has no thread-local storage ("thread-local
        # storage is not supported for the current target" in Boost.Log's
        # syslog backend). With this define Asio keeps its per-thread state
        # in pthread keys instead. Monero's own build inherits CXXFLAGS from
        # this environment, so both sides of the Asio headers agree.
        a7 + "CXXFLAGS=$CFLAGS -stdlib=libc++ -DBOOST_ASIO_DISABLE_THREAD_KEYWORD_EXTENSION",
        a7 + "RANLIB=$NATIVEPREFIX/bin/ranlib",
        a7 + "AR=$NATIVEPREFIX/bin/ar",
        a7 + "NM=$NATIVEPREFIX/bin/nm",
        a7 + "STRIP=$NATIVEPREFIX/bin/strip",
        a7 + "LIBTOOL=$NATIVEPREFIX/bin/libtool",
        a7 + "LDFLAGS=-lc++ -lc++abi",
    ])
    # Upstream points every Apple host at the install_name_tool shipped in the
    # native clang tarball ($NATIVEPREFIX/_), which target packages never
    # extract; use the Xcode wrapper for the Xcode hosts.
    insert_after_last(env, "*:*-apple-*:INSTALL_NAME_TOOL=", [
        "*:{" + ",".join(XCODE_HOSTS) + "}:INSTALL_NAME_TOOL=$NATIVEPREFIX/bin/install_name_tool",
    ])
    save_json(path, pkg)
    print("Patched packages/native/_.json.")


def patch_package(sbs, name, section, anchor_prefix, new_lines):
    """Add armv7-apple-ios lines to one package, after anchor_prefix."""
    path = os.path.join(sbs, "packages", name + ".json")
    pkg = load_json(path)
    lines = pkg["build"][section] if section in ("env", "steps") else pkg[section]
    if any(l.startswith("*:armv7-apple-ios") for l in lines):
        print(f"{name}.json already patched.")
        return
    insert_after_last(lines, anchor_prefix, new_lines)
    save_json(path, pkg)
    print(f"Patched {name}.json.")


def main():
    if len(sys.argv) != 2:
        die("usage: patch-simplybs-armv7.py <simplybs-dir>")
    sbs = sys.argv[1]
    if sbs.endswith(os.path.join("host", "main.go")):  # old calling convention
        sbs = os.path.dirname(os.path.dirname(sbs))
    if not os.path.isfile(os.path.join(sbs, "host", "main.go")):
        die(f"{sbs} is not a SimplyBS checkout")

    ios_sdk = os.path.abspath(os.path.expanduser(
        os.environ.get("IOS_SDK", "~/Dev/armv7-toolchain/iPhoneOS15.5.sdk")))
    if not os.path.isdir(ios_sdk):
        die(f"iOS SDK not found at {ios_sdk}")
    sim_sdk = xcrun("--sdk", "iphonesimulator", "--show-sdk-path")
    sim_sdk_version = xcrun("--sdk", "iphonesimulator", "--show-sdk-version")
    tool_paths = {t: xcrun("-f", t) for t in ["clang", "clang++"] + TOOLS}

    patch_host_go(sbs)
    write_xcode_toolchain(sbs, tool_paths)
    patch_native_meta(sbs, ios_sdk, sim_sdk, sim_sdk_version)

    # Boost: same options as aarch64-apple-ios, 32-bit.
    patch_package(sbs, "boost@1_90_0", "env", "*:aarch64-apple-ios:config_opts=", [
        "*:armv7-apple-ios:config_opts=$config_opts address-model=32 architecture=arm "
        "--toolset=darwin-iphone link=static runtime-link=static --without-process",
    ])
    # Boost.Filesystem switches its directory iterator to fdopendir() when a
    # test program using it links. fdopendir() arrived in iOS 8, so against an
    # iOS 7.0 deployment target it is only weakly imported: the test links,
    # and on the phone the call would jump to address 0 (Monero iterates
    # directories in WalletManager::findWallets and when rotating log files).
    # Removing that one configuration check makes Boost use opendir().
    patch_package(sbs, "boost@1_90_0", "steps", '*:*:echo "using openssl', [
        "*:armv7-apple-ios:/usr/bin/sed -i '' '/has_fdopendir_nofollow/d' "
        "libs/filesystem/build/Jamfile.v2",
    ])
    # OpenSSL: ios-xcrun is OpenSSL's armv7 iOS target (-arch armv7).
    # Configure takes CC from the environment, so its "xcrun -sdk iphoneos cc"
    # default is not used.
    #   no-asm     its ARMv4 assembler (ios32 perlasm) does not assemble with
    #              current clang ("symbol 'OPENSSL_armcap_P' can not be
    #              undefined in a subtraction expression" in armv4-mont.S and
    #              armv4-gf2m.S); the portable C code is used instead.
    #   no-shared  only the static libraries are wanted for an iOS app.
    #   -DBROKEN_CLANG_ATOMICS
    #              crypto/threads_pthread.c otherwise does its 64-bit atomics
    #              with the generic __atomic_load, __atomic_store and
    #              __atomic_compare_exchange runtime calls (uint64_t is only
    #              4-byte aligned on 32-bit iOS), and iOS 7's libSystem does
    #              not export them, so the app would not launch. This is
    #              OpenSSL's own switch for compilers without usable atomics:
    #              those operations then take OpenSSL's pthread locks instead.
    #              Nothing cryptographic changes.
    patch_package(sbs, "openssl", "env", "*:aarch64-apple-ios*:config_opts=", [
        "*:armv7-apple-ios:config_opts=$config_opts ios-xcrun no-asm no-shared -DBROKEN_CLANG_ATOMICS",
    ])
    # ZeroMQ's configure does not know *-apple-ios; upstream passes a darwin
    # triplet for iOS hosts.
    patch_package(sbs, "zeromq", "env", "*:aarch64-apple-ios*:HOST=", [
        "*:armv7-apple-ios:HOST=arm-apple-darwin",
    ])


if __name__ == "__main__":
    main()
