#!/usr/bin/env python3
"""Tests for the device build (build-app.sh, its post-link gate, the archive
manifest and the restore-height setting) and for the library builds (the
source checks, local patches, output checks and installation steps that
build-monero-c.sh and build-monero-c-sim.sh take from monero-c-common.sh), for
deploy.sh, for the package that make-deb.py makes, and for the workflow that
builds and releases Inkan on GitHub (release.yml and release-checks.py).

    python3 Inkan/Scripts/test_build_scripts.py

Needs the iOS 15.5 SDK (IOS_SDK), Xcode 13.4.1's linker (INK_LD), the current
Xcode, ldid, the ruby that macOS has, the libraries that build-monero-c.sh and
build-monero-c-sim.sh make, and the hashes that archive-manifest.sh write
records. Needs neither the phone nor the network. build-app.sh runs in a temporary copy of the tree, with stand-ins for xcrun (records its arguments and compiles
nothing) and curl (records that it was called). The library scripts are not run
from end to end: that takes minutes and replaces the libraries. Their steps run
here on small git repositories and small archives.

Set INK_DYLD_CACHE to a copy of the phone's dyld_shared_cache_armv7 to also
check that the committed import list is what that cache yields.
"""
import glob
import gzip
import hashlib
import io
import json
import os
import plistlib
import re
import shutil
import signal
import struct
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
SIGNER = os.path.dirname(SCRIPTS)
REPO = os.path.dirname(SIGNER)
GATE = os.path.join(SCRIPTS, 'check_device_binary.py')
IMPORT_LIST = os.path.join(SCRIPTS, 'ios-7.1.2-imports.tsv')
SDK = os.environ.get('IOS_SDK') or os.path.expanduser('~/Dev/armv7-toolchain/iPhoneOS15.5.sdk')
LD64 = os.environ.get('INK_LD') or (
    '/Applications/Xcode-13.4.1.app/Contents/Developer/Toolchains/'
    'XcodeDefault.xctoolchain/usr/bin/ld')
DEPS_LIB = 'Inkan/Libraries/monero_c/contrib/depends/armv7-apple-ios/lib'
MONERO_LIB = 'Inkan/Libraries/build/lib/libmonero_wallet2_api_c.a'
BCUR = 'Inkan/Libraries/monero_c/monero/external/bc-ur/src'
SIM_LIB = 'Inkan/Libraries/build/sim/libwallet2_api_c.dylib'
ARCHIVE_CHECK = os.path.join(SCRIPTS, 'check_armv7_archives.py')
REAL_APP = os.path.join(SIGNER, 'build', 'Inkan.app')

# A program with a pointer to a Thumb function in each kind of section the
# app has, and with the initialiser that seeds Monero's random numbers. It
# imports only symbols the app imports too.
SAMPLE = r'''
#include <stdlib.h>
#include <string.h>
static int twice(int a) { return a * 2; }
int (*const table[])(int) = { twice };
int (*variable)(int) = twice;
__attribute__((constructor)) static void init_random(void) { variable = table[0]; }
__attribute__((objc_root_class)) @interface Sample @end
@implementation Sample
- (int)method { return 1; }
@end
int main(int argc, char **argv) {
    if (argc > 5) abort();
    return table[0](variable((int)strlen(argv[0])));
}
'''


def setUpModule():
    for path in (SDK, LD64):
        if not os.path.exists(path):
            raise RuntimeError('these tests need ' + path)
    archives = run(['/bin/bash', os.path.join(SCRIPTS, 'archive-manifest.sh'), 'list']).stdout.split()
    # In the order in which a new checkout needs the scripts
    for paths, script in ((archives, 'build-monero-c.sh'),
                          ([os.path.join(REPO, SIM_LIB)], 'build-monero-c-sim.sh'),
                          ([os.path.join(SIGNER, 'Libraries', 'archives.sha256')], 'archive-manifest.sh write')):
        for path in paths:
            if not os.path.exists(path):
                raise RuntimeError('these tests need %s: run Inkan/Scripts/%s' % (path, script))


def run(args, **kwargs):
    return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          universal_newlines=True, **kwargs)


class TempDirTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix='inkan-build-test-')
        self.addCleanup(shutil.rmtree, self.tmp)

    def compile(self, source=SAMPLE, target='armv7-apple-ios7.0', name='sample'):
        src = os.path.join(self.tmp, name + '.m')
        with open(src, 'w') as f:
            f.write(source)
        obj = os.path.join(self.tmp, name + '.o')
        r = run(['xcrun', 'clang', '-target', target, '-isysroot', SDK, '-c', src, '-o', obj])
        self.assertEqual(r.returncode, 0, r.stdout)
        return obj

    def link(self, obj, *flags, **options):
        """Link with ld64-764 as build-app.sh does, unless told otherwise."""
        out = os.path.join(self.tmp, options.get('name', 'linked'))
        args = ['xcrun', 'clang', '-target', options.get('target', 'armv7-apple-ios7.0'),
                '-isysroot', SDK, obj, '-lobjc', '-o', out]
        if options.get('ld64', True):
            args.append('-fuse-ld=' + LD64)
        if options.get('bind_at_load', True):
            args.append('-Wl,-bind_at_load')
        r = run(args + list(flags))
        self.assertEqual(r.returncode, 0, r.stdout)
        return out


class GateTests(TempDirTest):
    def gate(self, binary):
        return run([sys.executable, GATE, binary])

    def assertAccepted(self, binary):
        r = self.gate(binary)
        self.assertEqual(r.returncode, 0, r.stdout)

    def assertRefused(self, binary, *messages):
        r = self.gate(binary)
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertNotIn('Traceback', r.stdout)
        for message in messages:
            self.assertIn(message, r.stdout)
        return r.stdout

    # --- Thumb bits ---

    def test_same_object_refused_from_default_linker_accepted_from_ld64(self):
        # If a later Xcode fixes its linker the first half fails: the tests
        # below that clear single bits still cover the gate.
        obj = self.compile()
        self.assertRefused(self.link(obj, ld64=False, name='default'),
                           'entry point', '__mod_init_func', '__objc_const',
                           '__DATA,__const', '__DATA,__data')
        self.assertAccepted(self.link(obj, name='ld64'))

    def test_no_pie_does_not_satisfy_the_gate(self):
        obj = self.compile()
        self.assertRefused(self.link(obj, '-Wl,-no_pie', ld64=False), 'entry point')

    def test_ld64_no_pie_is_refused(self):
        # ld64 sets the bits, but a fixed-address binary has no rebase table,
        # so the gate would have no list of pointers to check.
        self.assertRefused(self.link(self.compile(), '-Wl,-no_pie'), 'MH_PIE')

    def altered(self, binary, change):
        """A copy of binary after change(its bytes)."""
        with open(binary, 'rb') as f:
            data = bytearray(f.read())
        change(data)
        path = os.path.join(self.tmp, 'altered')
        with open(path, 'wb') as f:
            f.write(data)
        return path

    def test_cleared_pie_flag_is_refused(self):
        def clear(data):
            flags, = struct.unpack_from('<I', data, 24)
            self.assertTrue(flags & 0x200000)
            struct.pack_into('<I', data, 24, flags & ~0x200000)
        self.assertRefused(self.altered(self.link(self.compile()), clear), 'MH_PIE')

    def test_empty_rebase_table_is_refused(self):
        good = self.link(self.compile())

        def no_size(data):
            struct.pack_into('<I', data, data.index(struct.pack('<II', 0x80000022, 48)) + 12, 0)

        def no_pointers(data):  # REBASE_OPCODE_DONE comes first
            table, = struct.unpack_from('<I', data, data.index(struct.pack('<II', 0x80000022, 48)) + 8)
            data[table] = 0
        for change in (no_size, no_pointers):
            with self.subTest(change=change.__name__):
                self.assertRefused(self.altered(good, change), 'rebase table is empty')

    def test_initialiser_that_is_not_rebased_is_refused(self):
        # A number among the initialisers: dyld would call it, and the rebase
        # table does not mention it.
        source = SAMPLE + ('__attribute__((used, section("__DATA,__mod_init_func,mod_init_funcs")))\n'
                           'static int number = 0x4000;\n')
        self.assertRefused(self.link(self.compile(source)), '1 initialiser(s) in __DATA,__mod_init_func')

    def test_initialiser_offsets_section_is_refused(self):
        # How newer linkers can store initialisers: as offsets, in a section
        # iOS 7's dyld does not know, so it would never run them.
        source = SAMPLE + ('__attribute__((used, section("__TEXT,__init_offsets")))\n'
                           'static const int offset = 0x4000;\n')
        self.assertRefused(self.link(self.compile(source)), '__TEXT,__init_offsets')

    def test_pointer_to_arm_function_is_refused(self):
        source = SAMPLE + ('__attribute__((target("arm"), noinline)) static int thrice(int a) { return a * 3; }\n'
                           'int (*pointer)(int) = thrice;\n')
        self.assertRefused(self.link(self.compile(source)), '__DATA,__data', 'not marked Thumb', '_thrice')

    def test_pointer_to_assembly_without_thumb_func_is_refused(self):
        # Thumb code whose symbol does not say so: the linker leaves bit 0 out.
        source = SAMPLE + ('__asm__(".text\\n.thumb\\n.globl _plain\\n.p2align 1\\n_plain:\\nbx lr\\n");\n'
                           'extern void plain(void);\nvoid (*pointer)(void) = plain;\n')
        self.assertRefused(self.link(self.compile(source)), '__DATA,__data', 'not marked Thumb', '_plain')

    def sections(self, binary):
        """{(segment, section): (file offset, size)}, from otool rather than the gate."""
        found, current = {}, {}
        for line in run(['xcrun', 'otool', '-l', binary]).stdout.splitlines():
            words = line.split()
            if len(words) == 2 and words[0] in ('sectname', 'segname', 'size', 'offset'):
                current[words[0]] = words[1]
                if words[0] == 'offset' and 'sectname' in current:
                    found[current['segname'], current['sectname']] = (
                        int(current['offset']), int(current['size'], 16))
                    current = {}
        return found

    def test_one_cleared_thumb_bit_in_any_section_is_refused(self):
        good = self.link(self.compile())
        self.assertAccepted(good)
        sections = self.sections(good)
        with open(good, 'rb') as f:
            original = f.read()
        symbols = run(['xcrun', 'nm', '-m', good]).stdout.splitlines()
        thumb = {int(line.split()[0], 16) for line in symbols if '[Thumb]' in line}
        for name in ('__mod_init_func', '__objc_const', '__const', '__data'):
            offset, size = sections['__DATA', name]
            slots = [o for o in range(offset, offset + size, 4)
                     if struct.unpack_from('<I', original, o)[0] - 1 in thumb]
            self.assertTrue(slots, name)
            for slot in slots:
                data = bytearray(original)
                data[slot] &= 0xfe
                bad = os.path.join(self.tmp, 'cleared')
                with open(bad, 'wb') as f:
                    f.write(data)
                self.assertRefused(bad, '__DATA,' + name, 'bit 0')

    def test_even_entry_point_is_refused(self):
        good = self.link(self.compile())
        with open(good, 'rb') as f:
            data = bytearray(f.read())
        position = data.index(struct.pack('<II', 0x80000028, 24)) + 8
        self.assertEqual(data[position] & 1, 1)
        data[position] &= 0xfe
        with open(good, 'wb') as f:
            f.write(data)
        self.assertRefused(good, 'entry point')

    def test_even_exported_address_is_refused(self):
        # dyld writes exported addresses over the pointers it binds weakly.
        good = self.link(self.compile())
        with open(good, 'rb') as f:
            data = bytearray(f.read())
        entry, = struct.unpack_from('<Q', data, data.index(struct.pack('<II', 0x80000028, 24)) + 8)
        exports, = struct.unpack_from('<I', data, data.index(struct.pack('<II', 0x80000022, 48)) + 40)
        # _main's entry in the export trie: flags 0, then its offset as a ULEB128
        self.assertTrue(0x4000 > entry >> 1 >= 0x40, hex(entry))
        encoded = bytes([entry & 0x7f | 0x80, entry >> 7 & 0x7f | (0x80 if entry >> 14 else 0)])
        if entry >> 14:
            encoded += bytes([entry >> 14])
        data[data.index(encoded, exports)] &= 0xfe
        with open(good, 'wb') as f:
            f.write(data)
        self.assertRefused(good, 'exported Thumb function', '_main')

    def test_arm_main_with_even_entry_point_is_accepted(self):
        source = SAMPLE.replace('int main(', '__attribute__((target("arm"))) int main(')
        self.assertAccepted(self.link(self.compile(source)))

    def test_stripped_binary_is_refused(self):
        # Without symbols the gate cannot tell Thumb code from ARM code.
        binary = self.link(self.compile())
        self.assertEqual(run(['xcrun', 'strip', binary]).returncode, 0)
        self.assertRefused(binary, 'symbol')

    # --- The seed of Monero's random numbers ---

    def test_random_numbers_that_are_never_seeded_are_refused(self):
        # The function is there, and so are other initialisers, but nothing
        # would call it. Every new wallet would then get the same seed.
        seeded = '__attribute__((constructor)) static void init_random'
        self.assertIn(seeded, SAMPLE)
        source = SAMPLE.replace(seeded, '__attribute__((used)) static void init_random') + (
            '__attribute__((constructor)) static void start(void) { variable = table[0]; }\n')
        self.assertRefused(self.link(self.compile(source)), '_init_random', 'not among the initialisers')
        # Not even if another function has the same name and is called
        other = self.compile('__attribute__((used)) static void init_random(void) {}\n', name='other')
        self.assertRefused(self.link(self.compile(), other), 'not among the initialisers')

    def test_binary_without_the_initialiser_for_random_numbers_is_refused(self):
        source = SAMPLE.replace('init_random', 'start')
        self.assertRefused(self.link(self.compile(source)), 'no symbol _init_random')

    # --- Binding ---

    def test_lazy_binding_is_refused(self):
        self.assertRefused(self.link(self.compile(), bind_at_load=False), 'lazy')

    # --- Target ---

    def test_other_minimum_version_is_refused(self):
        obj = self.compile(target='armv7-apple-ios8.0')
        self.assertRefused(self.link(obj, target='armv7-apple-ios8.0'),
                           'LC_VERSION_MIN_IPHONEOS', '8.0')

    def test_other_architecture_is_refused(self):
        obj = self.compile(target='armv7s-apple-ios7.0')
        self.assertRefused(self.link(obj, target='armv7s-apple-ios7.0'), 'armv7')

    def test_file_that_is_not_mach_o_is_refused(self):
        path = os.path.join(self.tmp, 'text')
        with open(path, 'w') as f:
            f.write('not a Mach-O file')
        self.assertRefused(path, 'Mach-O')

    def test_truncated_binary_is_refused(self):
        binary = self.link(self.compile())
        with open(binary, 'r+b') as f:
            f.truncate(os.path.getsize(binary) // 2)
        self.assertRefused(binary)

    # --- Thread-local storage ---

    def test_thread_section_is_refused(self):
        source = SAMPLE + 'int slot __attribute__((section("__DATA,__thread_data"))) = 1;\n'
        self.assertRefused(self.link(self.compile(source)), '__thread_data')

    def test_tlv_bootstrap_import_is_refused(self):
        source = SAMPLE + 'extern void _tlv_bootstrap(void);\nvoid *b = (void *)_tlv_bootstrap;\n'
        self.assertRefused(self.link(self.compile(source)), '__tlv_bootstrap', 'thread-local variables')

    # --- Imports ---

    def test_import_missing_from_ios7_is_refused(self):
        source = SAMPLE + ('extern int clock_gettime(int, void *);\n'
                           'int now(void *t) { return clock_gettime(0, t); }\n')
        self.assertRefused(self.link(self.compile(source)), '_clock_gettime')

    def test_weak_import_missing_from_ios7_is_refused(self):
        source = SAMPLE + ('extern int clock_gettime(int, void *) __attribute__((weak_import));\n'
                           'int now(void *t) { return clock_gettime ? clock_gettime(0, t) : 0; }\n')
        self.assertRefused(self.link(self.compile(source)), '_clock_gettime')

    def test_only_the_permitted_absent_import_is_accepted_and_only_when_weak(self):
        declaration = 'extern int __darwin_check_fd_set_overflow(int, const void *, int)%s;\n'
        use = 'int check(void) { return __darwin_check_fd_set_overflow(0, 0, 0); }\n'
        weak = SAMPLE + declaration % ' __attribute__((weak_import))' + use
        self.assertAccepted(self.link(self.compile(weak)))
        strong = SAMPLE + declaration % '' + use
        self.assertRefused(self.link(self.compile(strong)), '___darwin_check_fd_set_overflow')

    def test_library_missing_from_ios7_is_refused(self):
        binary = self.link(self.compile(), '-Wl,-needed_framework,Contacts')
        self.assertRefused(binary, 'Contacts.framework/Contacts')

    def test_flat_namespace_import_is_refused(self):
        source = SAMPLE + 'extern int nowhere(void);\nint f(void) { return nowhere(); }\n'
        binary = self.link(self.compile(source), '-Wl,-U,_nowhere')
        self.assertRefused(binary, '_nowhere is not bound to a library')


class NewCheckoutTests(TempDirTest):
    """What somebody is told who has not built the libraries yet."""

    def setUp(self):
        super().setUp()
        self.signer = os.path.join(self.tmp, 'Inkan')
        shutil.copytree(SCRIPTS, os.path.join(self.signer, 'Scripts'),
                        ignore=shutil.ignore_patterns('__pycache__'))

    def make(self, path):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        open(path, 'w').close()

    def test_these_tests_name_the_script_to_run(self):
        def tests():
            return run([sys.executable, os.path.join(self.signer, 'Scripts', 'test_build_scripts.py'),
                        'ImportListTests.test_known_absent_symbols_are_not_listed'])

        def assertNeeds(name, script):
            r = tests()
            self.assertNotEqual(r.returncode, 0, r.stdout)
            self.assertRegex(r.stdout, r'these tests need \S*/%s: run Inkan/Scripts/%s\n' % (re.escape(name), script))

        assertNeeds('libmonero_wallet2_api_c.a', 'build-monero-c.sh')
        listed = run(['/bin/bash', os.path.join(self.signer, 'Scripts', 'archive-manifest.sh'), 'list'])
        archives = listed.stdout.split()
        for archive in archives[:-1]:
            self.make(archive)
        assertNeeds('libzmq.a', 'build-monero-c.sh')
        self.make(archives[-1])
        assertNeeds('libwallet2_api_c.dylib', 'build-monero-c-sim.sh')
        self.make(os.path.join(self.tmp, SIM_LIB))
        assertNeeds('archives.sha256', 'archive-manifest.sh write')
        self.make(os.path.join(self.signer, 'Libraries', 'archives.sha256'))
        self.assertEqual(tests().returncode, 0)

    def test_the_xcode_project_names_the_script_to_run(self):
        with open(os.path.join(SIGNER, 'project.yml')) as f:
            found = re.search(r'\n    preBuildScripts:\n      - script: \|\n((?: {10}.*\n)+)', f.read())
        self.assertTrue(found)
        script = os.path.join(self.tmp, 'phase.sh')
        with open(script, 'w') as f:
            f.write(found.group(1))
        env = dict(os.environ, PROJECT_DIR=self.signer)
        r = run(['/bin/sh', script], env=env)
        self.assertEqual(r.returncode, 1, r.stdout)
        # Xcode shows a line that starts so as the reason.
        self.assertRegex(r.stdout, r'^error: .*libwallet2_api_c\.dylib.*Inkan/Scripts/build-monero-c-sim\.sh')
        self.make(os.path.join(self.tmp, SIM_LIB))
        r = run(['/bin/sh', script], env=env)
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertRegex(r.stdout, r'^error: bc-ur .*Inkan/Scripts/build-monero-c-sim\.sh')
        self.make(os.path.join(self.tmp, BCUR, 'ur-decoder.hpp'))
        r = run(['/bin/sh', script], env=env)
        self.assertEqual((r.returncode, r.stdout), (0, ''))

    def test_the_mac_tests_name_the_script_to_run(self):
        # Without bc-ur the tests of the bridge cannot be built. That must not
        # look like success.
        stand_ins = os.path.join(self.tmp, 'bin')
        xcode = os.path.join(self.tmp, 'Xcode')
        xctest = os.path.join(xcode, 'Platforms/MacOSX.platform/Developer/Library/Xcode/Agents/xctest')
        for path, body in ((os.path.join(stand_ins, 'xcrun'), 'echo "xcrun $*" >> "$CALLS"\n'),
                           (os.path.join(stand_ins, 'xcode-select'), 'echo "%s"\n' % xcode),
                           (xctest, 'echo TESTS RAN; exit ${TESTS_FAIL:-0}\n')):
            self.make(path)
            with open(path, 'w') as f:
                f.write('#!/bin/bash\n' + body)
            os.chmod(path, 0o755)
        calls = os.path.join(self.tmp, 'calls.log')

        def tests(**settings):
            env = dict(os.environ, PATH=stand_ins + ':/usr/bin:/bin', CALLS=calls, **settings)
            open(calls, 'w').close()
            r = run(['/bin/bash', os.path.join(self.signer, 'Scripts', 'run-tests.sh')], env=env)
            with open(calls) as f:
                return r, f.read()

        os.makedirs(os.path.join(self.signer, 'Inkan'))
        r, compiled = tests()
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn('TESTS RAN', r.stdout, 'The others can run')
        self.assertRegex(r.stdout, r'ERROR: INKURBridgeTests did not run.*\n.*Inkan/Scripts/build-monero-c\.sh')
        self.assertNotIn('INKURBridge', compiled)

        self.make(os.path.join(self.tmp, BCUR, 'ur-decoder.hpp'))
        self.make(os.path.join(self.tmp, BCUR, 'ur-decoder.cpp'))
        r, compiled = tests()
        self.assertEqual(r.returncode, 0, r.stdout)
        for name in ('ur-decoder.cpp', 'INKURBridge.mm', 'INKURBridgeTests.m'):
            self.assertIn(name, compiled)
        self.assertNotEqual(tests(TESTS_FAIL='1')[0].returncode, 0)

    def test_the_simulator_app_compiles_before_build_app_has_run(self):
        # Only build-app.sh writes INKBuildConfig.h, which is not committed.
        source = os.path.join(self.signer, 'Inkan')
        shutil.copytree(os.path.join(SIGNER, 'Inkan'), source,
                        ignore=shutil.ignore_patterns('INKBuildConfig.h'))
        files = []
        for path in glob.glob(os.path.join(source, '*', '*.m')):
            with open(path) as f:
                if 'INKBuildConfig.h' in f.read():
                    files.append(path)
        self.assertEqual(len(files), 2)
        r = run(['xcrun', '--sdk', 'iphonesimulator', 'clang', '-target', 'arm64-apple-ios15.0-simulator',
                 '-fobjc-arc', '-fmodules', '-fsyntax-only', '-DINK_BUILD_RESTORE_HEIGHT=3700000', *files])
        self.assertEqual(r.returncode, 0, r.stdout)


class ImportListTests(unittest.TestCase):
    def test_known_absent_symbols_are_not_listed(self):
        with open(IMPORT_LIST) as f:
            text = f.read()
        self.assertIn('\t_objc_msgSend\t', text)
        for symbol in ('_clock_gettime', '_fdopendir', '_getentropy',
                       '___atomic_is_lock_free', '__tlv_bootstrap', '_objc_alloc',
                       '___darwin_check_fd_set_overflow'):
            self.assertNotIn('\t%s\t' % symbol, text)

    @unittest.skipUnless(os.environ.get('INK_DYLD_CACHE'), 'INK_DYLD_CACHE not set')
    def test_list_matches_the_phones_cache(self):
        binary = os.path.join(SIGNER, 'build', 'Inkan')
        with tempfile.TemporaryDirectory() as tmp:
            out = os.path.join(tmp, 'list.tsv')
            r = run([sys.executable, os.path.join(SCRIPTS, 'list_ios7_imports.py'),
                     os.environ['INK_DYLD_CACHE'], binary, out])
            self.assertEqual(r.returncode, 0, r.stdout)
            with open(out) as new, open(IMPORT_LIST) as committed:
                self.assertEqual(new.read(), committed.read())


class WordListTests(TempDirTest):
    """INKEnglishWords.h, which the import screen checks words against."""

    ENGLISH_H = os.path.join(SIGNER, 'Libraries', 'monero_c', 'monero', 'src', 'mnemonics', 'english.h')
    SCRIPT = os.path.join(SCRIPTS, 'make-english-words.py')
    COMMITTED = os.path.join(SIGNER, 'Inkan', 'Crypto', 'INKEnglishWords.h')

    @staticmethod
    def read(path):
        with open(path) as f:
            return f.read()

    def test_the_committed_list_is_moneros(self):
        original = self.read(self.ENGLISH_H)
        # Read here without the script: every string between the list's braces.
        words = re.findall(r'"(\w+)"', original[original.index('words[NWORDS]'):original.index('set_words')])
        self.assertEqual(len(words), 1626)
        committed = self.read(self.COMMITTED)
        self.assertEqual(re.findall(r'"(\w+)"', committed), words)
        # The app looks words up by binary search.
        self.assertEqual(words, sorted(set(words)))
        licence = original[:original.index('/*!')].strip()
        self.assertIn('Copyright (c) 2014-2022, The Monero Project', licence)
        self.assertIn(licence, committed)

    def test_the_script_writes_the_committed_list(self):
        out = os.path.join(self.tmp, 'words.h')
        r = run([sys.executable, self.SCRIPT, self.ENGLISH_H, out])
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertEqual(self.read(out), self.read(self.COMMITTED))

    def test_the_script_refuses_a_list_the_app_could_not_search(self):
        original = self.read(self.ENGLISH_H)
        out = os.path.join(self.tmp, 'words.h')
        for old, new in (('"abbey",', '"zzz",'), ('"abbey",', ''), ('"abbey",', '"Abbey",'),
                         ('"abbey",', '"abducts",')):
            with self.subTest(new=new):
                source = os.path.join(self.tmp, 'english.h')
                with open(source, 'w') as f:
                    f.write(original.replace(old, new))
                r = run([sys.executable, self.SCRIPT, source, out])
                self.assertNotEqual(r.returncode, 0, r.stdout)
                self.assertRegex(r.stdout, 'expected 1626 words, found 1625|not lower-case, in order')
                self.assertFalse(os.path.exists(out))


class BuildAppTests(TempDirTest):
    """Runs build-app.sh itself, in a temporary copy of the tree."""

    def setUp(self):
        super().setUp()
        self.tree = os.path.join(self.tmp, 'repo')
        signer = os.path.join(self.tree, 'Inkan')
        ignore = shutil.ignore_patterns('__pycache__', 'INKBuildConfig.h')
        shutil.copytree(SCRIPTS, os.path.join(signer, 'Scripts'), ignore=ignore)
        shutil.copytree(os.path.join(SIGNER, 'Inkan'), os.path.join(signer, 'Inkan'), ignore=ignore)
        for name in ('LICENSE', 'THIRD-PARTY-NOTICES'):
            shutil.copy(os.path.join(REPO, name), self.tree)
        libraries = os.path.join(signer, 'Libraries')
        os.makedirs(os.path.join(libraries, 'monero_c'))
        real = os.path.join(SIGNER, 'Libraries')
        for name in os.listdir(real):
            if name.endswith('.sha256'):
                shutil.copy(os.path.join(real, name), libraries)
        os.symlink(os.path.join(real, 'monero_c', 'monero'),
                   os.path.join(libraries, 'monero_c', 'monero'))
        self.link_files('Inkan/Libraries/build/include')
        self.link_files('Inkan/Libraries/build/lib')
        self.link_files(DEPS_LIB)
        self.app = os.path.join(signer, 'build', 'Inkan.app')
        self.header = os.path.join(signer, 'Inkan', 'Crypto', 'INKBuildConfig.h')
        self.log = os.path.join(self.tmp, 'calls.log')
        self.stand_ins = os.path.join(self.tmp, 'bin')
        os.mkdir(self.stand_ins)
        # Gives every -o an empty file, or a copy of $LINKED for the app itself.
        self.stand_in('xcrun', '''
printf 'xcrun %s\\n' "$*" >> "$CALLS"
[ -z "${TOOLCHAINS+set}" ] || echo "TOOLCHAINS was passed on" >> "$CALLS"
[ "$ZERO_AR_DATE" = 1 ] || echo "no ZERO_AR_DATE" >> "$CALLS"
out=""; previous=""
for a in "$@"; do [ "$previous" = "-o" ] && out="$a"; previous="$a"; done
[ -z "$out" ] || : > "$out"
case "$out" in */build/Inkan) [ -z "$LINKED" ] || cp "$LINKED" "$out" ;; esac
''')
        self.stand_in('curl', 'echo "curl $*" >> "$CALLS"; exit 1\n')

    def link_files(self, relative):
        os.makedirs(os.path.join(self.tree, relative))
        for name in os.listdir(os.path.join(REPO, relative)):
            os.symlink(os.path.join(REPO, relative, name), os.path.join(self.tree, relative, name))

    def stand_in(self, name, body):
        path = os.path.join(self.stand_ins, name)
        with open(path, 'w') as f:
            f.write('#!/bin/bash\n' + body)
        os.chmod(path, 0o755)

    def build(self, linked='', **settings):
        env = {k: v for k, v in os.environ.items() if k not in ('INK_LD', 'INK_RESTORE_HEIGHT')}
        env.update(PATH=self.stand_ins + ':' + env['PATH'], CALLS=self.log, LINKED=linked,
                   IOS_SDK=SDK, INK_LD=LD64)
        env.update(settings)
        script = os.path.join(self.tree, 'Inkan', 'Scripts', 'build-app.sh')
        return run(['/bin/bash', script], env=env)

    def calls(self):
        if not os.path.exists(self.log):
            return ''
        with open(self.log) as f:
            return f.read()

    def assertStoppedBeforeCompiling(self, result, *messages):
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertNotIn('xcrun', self.calls())
        for message in messages:
            self.assertIn(message, result.stdout)

    # --- Compiler ---

    def test_inkans_own_code_is_compiled_with_stack_protection(self):
        r = self.build(linked=self.link(self.compile()))
        self.assertEqual(r.returncode, 0, r.stdout)
        compiled = [c for c in self.calls().splitlines() if ' -c ' in c]
        names = {os.path.basename(c.split(' -c ')[1].split()[0]) for c in compiled}
        self.assertLessEqual({'INKWallet.m', 'INKURBridge.mm', 'atomic_shim.c', 'cxx17_shim.cpp'}, names)
        for call in compiled:
            self.assertIn(' -fstack-protector-strong ', call)

    # --- Linker and gate ---

    def test_links_with_ld64_and_binds_at_load(self):
        self.build(linked=self.link(self.compile()))
        link = [c for c in self.calls().splitlines() if c.endswith('/build/Inkan')]
        self.assertEqual(len(link), 1)
        self.assertIn('-fuse-ld=' + LD64, link[0])
        self.assertIn('-Wl,-bind_at_load', link[0])

    def test_inherited_toolchains_variable_is_ignored(self):
        # It would make xcrun use another toolchain's compiler.
        r = self.build(linked=self.link(self.compile()), TOOLCHAINS='com.example.other')
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn('xcrun clang', self.calls())
        self.assertNotIn('TOOLCHAINS', self.calls())

    # --- The same app from the same sources ---

    def test_no_time_is_asked_for_in_the_app(self):
        # ld64 copies the times of the linked members and objects into the app, and ar
        # notes them, unless ZERO_AR_DATE is set.
        for settings in ({}, {'ZERO_AR_DATE': '0'}):
            with self.subTest(**settings):
                r = self.build(linked=self.link(self.compile()), **settings)
                self.assertEqual(r.returncode, 0, r.stdout)
                self.assertIn('xcrun ar ', self.calls())
                self.assertNotIn('no ZERO_AR_DATE', self.calls())

    def test_sources_are_linked_in_the_same_order_everywhere(self):
        # find gives them in the order of the folder, which another copy may not have.
        links = []
        for order in ('sort', 'sort -r'):
            self.stand_in('find', '/usr/bin/find "$@" | %s\n' % order)
            r = self.build(linked=self.link(self.compile()))
            self.assertEqual(r.returncode, 0, r.stdout)
            links.append([c for c in self.calls().splitlines() if c.endswith('/build/Inkan')][-1])
        self.assertIn('/INKWallet.o ', links[0])
        self.assertEqual(*links)

    def test_the_archives_that_the_app_links_hold_no_time_and_no_user(self):
        script = os.path.join(SCRIPTS, 'archive-manifest.sh')
        archives = run(['/bin/bash', script, 'list']).stdout.split()
        self.assertEqual(len(archives), 11)
        for archive in archives:
            with self.subTest(archive=os.path.basename(archive)), open(archive, 'rb') as f:
                self.assertEqual(f.read(8), b'!<arch>\n')
                headers = set()
                while header := f.read(60):
                    headers.add(header[16:48])
                    size = int(header[48:58])
                    f.seek(size + size % 2, os.SEEK_CUR)
                self.assertEqual(headers, {b'%-12d%-6d%-6d%-8s' % (0, 0, 0, b'100644')})

    @unittest.skipUnless(os.path.exists(os.path.join(REAL_APP, 'Inkan')), 'build-app.sh has made no app')
    def test_the_app_holds_no_time(self):
        r = run(['xcrun', 'nm', '-ap', os.path.join(REAL_APP, 'Inkan')])
        entries = [line.split() for line in r.stdout.splitlines() if ' OSO ' in line]
        self.assertTrue(entries)
        for entry in entries:
            self.assertEqual(int(entry[0], 16), 0, entry)

    def test_absent_linker_stops_the_build(self):
        self.assertStoppedBeforeCompiling(self.build(INK_LD='/nonexistent/ld'),
                                          '/nonexistent/ld', 'INK_LD')

    def test_app_is_bundled_when_the_gate_accepts_the_binary(self):
        r = self.build(linked=self.link(self.compile()))
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertTrue(os.path.exists(os.path.join(self.app, 'Inkan')))
        self.assertIn('Never install an older version over a wallet that a newer one has saved.', r.stdout)

    def test_no_app_is_left_when_the_gate_refuses_the_binary(self):
        # Not even one from an earlier build, which deploy.sh would install.
        os.makedirs(self.app)
        r = self.build(linked=self.link(self.compile(), ld64=False))
        self.assertNotEqual(r.returncode, 0, r.stdout)
        self.assertIn('entry point', r.stdout)
        self.assertFalse(os.path.exists(self.app))

    def test_no_app_is_left_when_an_input_check_stops_the_build(self):
        for settings in ({'INK_LD': '/nonexistent/ld'}, {'IOS_SDK': '/nonexistent/sdk'},
                         {'INK_RESTORE_HEIGHT': 'abc'}):
            with self.subTest(**settings):
                os.makedirs(self.app, exist_ok=True)
                self.assertStoppedBeforeCompiling(self.build(**settings))
                self.assertFalse(os.path.exists(self.app))

    # --- Archive manifest ---

    def alter(self, relative):
        path = os.path.join(self.tree, relative)
        original = os.path.realpath(path)
        os.unlink(path)
        shutil.copy(original, path)
        with open(path, 'r+b') as f:
            f.seek(os.path.getsize(path) // 2)
            byte = f.read(1)
            f.seek(-1, os.SEEK_CUR)
            f.write(bytes([byte[0] ^ 1]))

    def test_altered_dependency_archive_stops_the_build(self):
        self.alter(DEPS_LIB + '/libsodium.a')
        self.assertStoppedBeforeCompiling(self.build(), 'libsodium.a', 'sha256')

    def test_altered_combined_library_stops_the_build(self):
        self.alter(MONERO_LIB)
        self.assertStoppedBeforeCompiling(self.build(), 'libmonero_wallet2_api_c.a', 'sha256')

    def manifest(self):
        return os.path.join(self.tree, 'Inkan', 'Libraries', 'archives.sha256')

    def test_archive_absent_from_the_manifest_stops_the_build(self):
        with open(self.manifest()) as f:
            lines = f.readlines()
        self.assertEqual(len(lines), 11)
        with open(self.manifest(), 'w') as f:
            f.writelines(line for line in lines if 'libcrypto.a' not in line)
        self.assertStoppedBeforeCompiling(self.build(), 'libcrypto.a')

    def test_absent_manifest_stops_the_build(self):
        # As in a new checkout: the message says what to do.
        os.unlink(self.manifest())
        self.assertStoppedBeforeCompiling(self.build(), 'archives.sha256', 'build-monero-c.sh',
                                          'archive-manifest.sh write')

    def test_rewritten_manifest_accepts_the_archives_it_was_made_from(self):
        self.alter(DEPS_LIB + '/libsodium.a')
        script = os.path.join(self.tree, 'Inkan', 'Scripts', 'archive-manifest.sh')
        self.assertNotEqual(run(['/bin/bash', script, 'verify']).returncode, 0)
        self.assertEqual(run(['/bin/bash', script, 'write']).returncode, 0)
        self.assertEqual(run(['/bin/bash', script, 'verify']).returncode, 0)

    # --- Restore height ---

    def written_height(self):
        with open(self.header) as f:
            lines = f.read().splitlines()
        self.assertEqual(lines[2:5:2], ['#ifndef INK_BUILD_RESTORE_HEIGHT', '#endif'])
        self.assertEqual(lines[5], '#ifndef INK_BUILD_DATE')
        self.assertRegex(lines[6], r'^#define INK_BUILD_DATE "\d{4}-\d\d-\d\d"$')
        self.assertEqual(len(lines), 8)
        return lines[3]

    def test_default_height_is_the_constant_and_nothing_is_fetched(self):
        self.build()
        self.assertEqual(self.written_height(), '#define INK_BUILD_RESTORE_HEIGHT 3838000')
        self.assertNotIn('curl', self.calls())

    def test_valid_height_override_is_used(self):
        for height in ('3838000', '3900000', '10000000'):
            self.build(INK_RESTORE_HEIGHT=height)
            self.assertEqual(self.written_height(), '#define INK_BUILD_RESTORE_HEIGHT ' + height)

    def test_invalid_height_override_stops_the_build(self):
        for height in ('abc', '383800x', '0x3A9000', '383800', '123456789', '3837999', '1000000',
                       '03838001', '-3838001', '3838001 ', ' 3838001', '',
                       '3838001\n#define X 1', '3838001;', '3838001+1'):
            with self.subTest(height=height):
                self.assertStoppedBeforeCompiling(self.build(INK_RESTORE_HEIGHT=height),
                                                  'INK_RESTORE_HEIGHT')
                self.assertFalse(os.path.exists(self.header))


class LibraryScriptTests(TempDirTest):
    """The steps in monero-c-common.sh, on small repositories laid out as the
    real ones are: monero_c holding monero, which holds one submodule."""

    NOTE = '\n#ifdef __linux__\n.section .note.GNU-stack,"",@progbits\n#endif\n'

    def setUp(self):
        super().setUp()
        self.repo = os.path.join(self.tmp, 'repo')
        self.scripts = os.path.join(self.repo, 'Inkan', 'Scripts')
        self.monero_c = os.path.join(self.repo, 'Inkan', 'Libraries', 'monero_c')
        self.monero = os.path.join(self.monero_c, 'monero')
        self.library = os.path.join(self.monero, 'external', 'library')
        shutil.copytree(SCRIPTS, self.scripts, ignore=shutil.ignore_patterns('__pycache__', 'patches'))

    def write(self, path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'w') as f:
            f.write(text)

    def git(self, tree, *args):
        r = run(['git', '-C', tree, '-c', 'user.name=Test', '-c', 'user.email=test@example.com',
                 '-c', 'commit.gpgsign=false', '-c', 'protocol.file.allow=always', *args])
        self.assertEqual(r.returncode, 0, r.stdout)
        return r.stdout.strip()

    def repository(self, path, files):
        for name, text in files.items():
            self.write(os.path.join(path, name), text)
        self.git(self.tmp, 'init', '-q', path)
        self.git(path, 'add', '-A')
        self.git(path, 'commit', '-q', '-m', 'first')

    def make_sources(self):
        """monero_c as apply_patches.sh leaves it, with one local patch to
        each tree. Returns the settings for its commits."""
        origin = os.path.join(self.tmp, 'library')
        self.repository(origin, {'code.c': 'int c;\n', 'code.S': '.text\n'})
        self.repository(self.monero, {'src/a.cpp': 'one\ntwo\nthree\n', 'src/b.cpp': 'b\n',
                                      'external/bc-ur/src/ur-decoder.hpp': ''})
        self.git(self.monero, 'submodule', '--quiet', 'add', origin, 'external/library')
        self.git(self.monero, 'commit', '-q', '-m', 'submodule')
        with open(os.path.join(self.library, 'code.S'), 'a') as f:
            f.write(self.NOTE)
        self.repository(self.monero_c, {'wrapper.cpp': 'one\ntwo\nthree\n', 'apply_patches.sh': 'true\n'})
        patch = ('What it does.\n\n--- a/%s\n+++ b/%s\n@@ -1,3 +1,3 @@\n one\n-two\n+2\n three\n')
        self.write(os.path.join(self.scripts, 'patches', 'monero', '0001-a.patch'),
                   patch % ('src/a.cpp', 'src/a.cpp'))
        self.write(os.path.join(self.scripts, 'patches', 'monero_c', '0001-w.patch'),
                   patch % ('wrapper.cpp', 'wrapper.cpp'))
        return 'MONERO_C_COMMIT=%s; MONERO_COMMIT=%s; MONERO_PATCHED_TREE=%s\n' % (
            self.git(self.monero_c, 'rev-parse', 'HEAD'), self.git(self.monero, 'rev-parse', 'HEAD^'),
            self.git(self.monero, 'rev-parse', 'HEAD^{tree}'))

    def shell(self, code, **settings):
        """Run code as the library scripts would, after sourcing the shared steps."""
        start = ('set -eo pipefail; SCRIPT_DIR="%s"; REPO_ROOT="%s"\n'
                 'source "$SCRIPT_DIR/monero-c-common.sh"\n' % (self.scripts, self.repo))
        env = {name: value for name, value in os.environ.items() if name != 'INK_MONERO_C_DIR'}
        return run(['/bin/bash', '-c', start + code], env=dict(env, **settings))

    def assertShellPasses(self, code, **settings):
        r = self.shell(code, **settings)
        self.assertEqual(r.returncode, 0, r.stdout)
        return r.stdout

    def assertShellStops(self, code, *messages, **settings):
        r = self.shell(code + '\necho REACHED', **settings)
        self.assertNotEqual(r.returncode, 0, r.stdout)
        self.assertNotIn('REACHED', r.stdout)
        for message in messages:
            self.assertIn(message, r.stdout)

    def read(self, path):
        with open(path) as f:
            return f.read()

    # --- Environment ---

    def test_inherited_simplybs_and_toolchains_variables_are_ignored(self):
        # Names only: the values in this environment may be secret
        out = self.assertShellPasses('compgen -e', SIMPLYBS_ENV_DIR='/elsewhere', SIMPLYBS_ANYTHING='1',
                                     TOOLCHAINS='com.example.other', SIMPLY='kept')
        self.assertNotIn('SIMPLYBS_', out)
        self.assertNotIn('TOOLCHAINS', out)
        self.assertIn('SIMPLY\n', out)

    # --- Another name for the monero_c directory ---

    def test_monero_c_is_used_under_the_name_it_is_given(self):
        commits = self.make_sources()
        show = 'echo "$MONERO_C_DIR|$DEPENDS_DIR"\n'
        self.assertEqual(self.assertShellPasses(show).strip(),
                         '%s|%s/contrib/depends' % (self.monero_c, self.monero_c))
        os.symlink('Inkan', os.path.join(self.repo, 'old-name'))
        named = os.path.join(self.repo, 'old-name', 'Libraries', 'monero_c')
        self.assertEqual(self.assertShellPasses(show, INK_MONERO_C_DIR=named).strip(),
                         '%s|%s/contrib/depends' % (named, named))
        # The cache of dependencies depends on the name that programs see
        out = self.assertShellPasses(commits + 'prepare_sources; pwd; python3 -c "import os; print(os.environ[\'PWD\'])"',
                                     INK_MONERO_C_DIR=named)
        self.assertIn('applied: 0001-w.patch', out)
        self.assertEqual(out.splitlines()[-2:], [named, named])
        self.assertEqual(self.read(os.path.join(self.monero_c, 'wrapper.cpp')), 'one\n2\nthree\n')

    def test_monero_c_under_another_name_is_checked_as_strictly(self):
        os.symlink('Inkan', os.path.join(self.repo, 'old-name'))
        named = os.path.join(self.repo, 'old-name', 'Libraries', 'monero_c')
        for path in (os.path.join(self.monero, 'src', 'b.cpp'), os.path.join(self.monero_c, 'apply_patches.sh'),
                     os.path.join(self.library, 'code.c')):
            with self.subTest(path=os.path.relpath(path, self.monero_c)):
                shutil.rmtree(self.monero_c, ignore_errors=True)
                shutil.rmtree(os.path.join(self.tmp, 'library'), ignore_errors=True)
                commits = self.make_sources()
                self.assertShellPasses(commits + 'prepare_sources', INK_MONERO_C_DIR=named)
                self.write(path, 'true # changed\n')
                self.assertShellStops(commits + 'prepare_sources', os.path.basename(path), INK_MONERO_C_DIR=named)
        self.git(self.monero_c, 'commit', '-q', '--allow-empty', '-m', 'other')
        self.assertShellStops(commits + 'prepare_sources', 'monero_c', self.git(self.monero_c, 'rev-parse', 'HEAD'),
                              INK_MONERO_C_DIR=named)

    def test_only_the_submodule_itself_may_be_named(self):
        self.make_sources()
        copy = os.path.join(self.tmp, 'copy')
        shutil.copytree(self.monero_c, copy, symlinks=True)
        link = os.path.join(self.tmp, 'link')
        os.symlink(copy, link)
        for other in (copy, link, os.path.join(self.tmp, 'absent'), self.monero, 'Inkan/Libraries/monero_c'):
            with self.subTest(other=other):
                self.assertShellStops('cd "$REPO_ROOT"', 'INK_MONERO_C_DIR', INK_MONERO_C_DIR=other)

    # --- A checkout without the submodule ---

    def test_a_submodule_that_was_never_initialised_is_reported_as_that(self):
        # git makes an empty folder for it, in which git itself finds the
        # repository around it.
        self.repository(self.repo, {'README.md': ''})
        os.makedirs(self.monero_c)
        for code in ('prepare_sources', 'rmdir "$MONERO_C_DIR"; prepare_sources'):
            with self.subTest(code=code):
                r = self.shell(code)
                self.assertNotEqual(r.returncode, 0, r.stdout)
                self.assertIn('git submodule update --init --recursive', r.stdout)
                self.assertNotIn(self.git(self.repo, 'rev-parse', 'HEAD'), r.stdout)

    # --- Local patches ---

    def test_local_patches_are_applied_to_both_trees_and_again_without_effect(self):
        commits = self.make_sources()
        self.assertIn('applied: 0001-w.patch', self.assertShellPasses(commits + 'prepare_sources'))
        for path in (os.path.join(self.monero, 'src', 'a.cpp'), os.path.join(self.monero_c, 'wrapper.cpp')):
            self.assertEqual(self.read(path), 'one\n2\nthree\n')
        out = self.assertShellPasses(commits + 'prepare_sources')
        self.assertIn('already applied: 0001-a.patch', out)
        self.assertIn('already applied: 0001-w.patch', out)
        self.assertEqual(self.read(os.path.join(self.monero_c, 'wrapper.cpp')), 'one\n2\nthree\n')

    def test_patch_that_no_longer_applies_stops_the_build(self):
        for tree, name, path in ((self.monero, '0001-a.patch', 'src/a.cpp'),
                                 (self.monero_c, '0001-w.patch', 'wrapper.cpp')):
            with self.subTest(patch=name):
                shutil.rmtree(self.monero_c, ignore_errors=True)
                shutil.rmtree(os.path.join(self.tmp, 'library'), ignore_errors=True)
                commits = self.make_sources()
                self.write(os.path.join(tree, path), 'one\nzwei\nthree\n')
                self.assertShellStops(commits + 'prepare_sources', name, 'no longer applies')

    def test_patches_that_follow_an_upstream_pull_request_name_it(self):
        patches = glob.glob(os.path.join(SCRIPTS, 'patches', '*', '*.patch'))
        names = {os.path.basename(p) for p in patches}
        monero_c = 'https://github.com/MrCyjaneK/monero_c/pull/'
        monero = 'https://github.com/monero-project/monero/pull/'
        pulls = {'0001-armv7-no-tls-lmdb-member.patch': None,
                 '0001-empty-vector-to-string.patch': monero_c + '204',
                 '0002-unsigned-transaction-dispose.patch': monero_c + '205',
                 '0002-ur-decode-errors.patch': monero_c + '201',
                 '0003-add-system-entropy.patch': None,
                 '0003-open-without-a-file.patch': None,
                 '0004-refused-outputs-import.patch': monero + '11545',
                 '0005-change-address.patch': None,
                 '0006-offline-from-the-start.patch': None,
                 '0007-version-text.patch': None}
        self.assertEqual(names, set(pulls))
        # The licences of what they change ask for a list of the changes.
        notices = self.read(os.path.join(REPO, 'THIRD-PARTY-NOTICES'))
        for path in patches:
            self.assertIn(os.path.relpath(path, os.path.join(SCRIPTS, 'patches')) + '\n', notices)
        for path in patches:
            header = self.read(path).split('\n--- ')[0].split('\ndiff --git')[0]
            pull = pulls[os.path.basename(path)]
            if pull:
                self.assertIn(pull, header)

    # --- Source checks ---

    def test_other_monero_c_commit_stops_the_build_before_patching(self):
        commits = self.make_sources()
        self.git(self.monero_c, 'commit', '-q', '--allow-empty', '-m', 'other')
        self.assertShellStops(commits + 'prepare_sources', 'monero_c', self.git(self.monero_c, 'rev-parse', 'HEAD'))
        self.assertEqual(self.read(os.path.join(self.monero_c, 'wrapper.cpp')), 'one\ntwo\nthree\n')

    def test_other_monero_commit_stops_the_build(self):
        commits = self.make_sources()
        self.write(os.path.join(self.monero, 'src', 'b.cpp'), 'changed\n')
        self.git(self.monero, 'commit', '-q', '-m', 'other', 'src/b.cpp')
        self.assertShellStops(commits + 'prepare_sources', 'monero', 'tree')

    def test_monero_not_based_on_the_expected_commit_stops_the_build(self):
        commits = self.make_sources()
        self.git(self.monero, 'checkout', '-q', '--orphan', 'other')
        self.git(self.monero, 'commit', '-q', '-m', 'same files, no history')
        self.assertShellStops(commits + 'prepare_sources', 'monero', 'not based on')

    def test_unexpected_change_in_a_source_tree_stops_the_build(self):
        library_c = os.path.join(self.library, 'code.c')
        library_asm = os.path.join(self.library, 'code.S')
        for path, text in ((os.path.join(self.monero, 'src', 'b.cpp'), 'changed\n'),
                           (os.path.join(self.monero, 'src', 'a.cpp'), 'one\n2\nthree\nfour\n'),
                           (os.path.join(self.monero, 'src', 'new.cpp'), 'new\n'),
                           (os.path.join(self.monero_c, 'apply_patches.sh'), 'true # changed\n'),
                           (os.path.join(self.monero_c, 'new.cpp'), 'new\n'),
                           (library_c, 'int d;\n'),
                           (library_asm, '.text\nnop\n' + self.NOTE),
                           (os.path.join(self.library, 'new.c'), 'new\n')):
            with self.subTest(path=os.path.relpath(path, self.monero_c)):
                shutil.rmtree(self.monero_c, ignore_errors=True)
                shutil.rmtree(os.path.join(self.tmp, 'library'), ignore_errors=True)
                commits = self.make_sources()
                self.assertShellPasses(commits + 'prepare_sources')
                self.write(path, text)
                self.assertShellStops(commits + 'prepare_sources', os.path.basename(path))

    def test_staged_change_stops_the_build(self):
        commits = self.make_sources()
        self.write(os.path.join(self.monero, 'src', 'b.cpp'), 'changed\n')
        self.git(self.monero, 'add', 'src/b.cpp')
        self.assertShellStops(commits + 'prepare_sources', 'b.cpp')

    def test_submodule_at_another_commit_stops_the_build(self):
        commits = self.make_sources()
        self.git(self.library, 'commit', '-q', '--allow-empty', '-m', 'other')
        self.assertShellStops(commits + 'prepare_sources', 'external/library')

    def make_simplybs(self):
        """A SimplyBS checkout with the files patch-simplybs-armv7.py changes,
        and a stand-in for that script."""
        self.simplybs = os.path.join(self.monero_c, 'contrib', 'depends', 'simplybs')
        changed = ['host/main.go', 'packages/boost@1_90_0.json', 'packages/native/_.json',
                   'packages/openssl.json', 'packages/zeromq.json']
        self.repository(self.simplybs, dict({name: 'original\n' for name in changed},
                                            **{'.gitignore': '.buildlib\n', 'main.go': 'original\n'}))
        self.write(os.path.join(self.scripts, 'patch-simplybs-armv7.py'),
                   'import sys\nfor name in %r:\n    open(sys.argv[1] + "/" + name, "w").write("patched")\n'
                   % (changed + ['packages/native/xcode-toolchain.json']))
        return 'SIMPLYBS_HASH=%s\n' % self.git(self.simplybs, 'rev-parse', 'HEAD')

    def test_simplybs_is_reset_patched_and_accepted(self):
        commit = self.make_simplybs()
        self.write(os.path.join(self.simplybs, 'main.go'), 'changed by hand\n')
        self.write(os.path.join(self.simplybs, '.buildlib', 'cache'), '')
        self.assertShellPasses(commit + 'prepare_simplybs; prepare_simplybs')
        self.assertEqual(self.read(os.path.join(self.simplybs, 'main.go')), 'original\n')
        self.assertEqual(self.read(os.path.join(self.simplybs, 'host/main.go')), 'patched')

    def test_unexpected_file_in_simplybs_stops_the_build(self):
        commit = self.make_simplybs()
        self.write(os.path.join(self.simplybs, 'packages', 'extra.json'), '{}\n')
        self.assertShellStops(commit + 'prepare_simplybs', 'packages/extra.json')

    # --- The same library from every build ---

    def make_version_project(self, folder):
        """A checkout of its own whose build makes only Monero's version.cpp, from
        Monero's own files with Inkan's patch. Returns the settings."""
        real = os.path.join(REPO, 'Inkan/Libraries/monero_c/monero')
        self.repo = os.path.join(self.tmp, folder)
        self.monero_c = os.path.join(self.repo, 'Inkan', 'Libraries', 'monero_c')
        self.monero = os.path.join(self.monero_c, 'monero')
        self.repository(self.monero, {name: self.git(real, 'show', 'HEAD:' + name) + '\n' for name in
                                      ('cmake/Version.cmake', 'cmake/GitVersion.cmake', 'src/version.cpp.in')})
        # apply_patches.sh commits with the present time and the builder's name
        self.git(self.monero, 'commit', '-q', '--allow-empty', '-m', 'made in ' + folder)
        self.write(os.path.join(self.monero_c, 'monero_libwallet2_api_c', 'CMakeLists.txt'),
                   'cmake_minimum_required(VERSION 3.5)\nproject(version NONE)\ninclude(../monero/cmake/Version.cmake)\n')
        toolchain = os.path.join(self.tmp, 'toolchain.cmake')
        self.write(toolchain, '')
        return ('TOOLCHAIN="%s"; apply_source_patch "$MONERO_C_DIR/monero" "%s"\n'
                % (toolchain, os.path.join(SCRIPTS, 'patches', 'monero', '0007-version-text.patch')))

    def test_the_version_text_is_the_same_in_every_checkout(self):
        texts, heads = [], []
        for folder in ('one', 'two'):
            settings = self.make_version_project(folder)
            self.assertShellPasses(settings + 'cmake_build host STATIC')
            heads.append(self.git(self.monero, 'rev-parse', 'HEAD'))
            texts.append(self.read(os.path.join(self.monero_c, 'monero_libwallet2_api_c', 'build',
                                                'host_STATIC', 'version.cpp')))
        self.assertNotEqual(*heads)
        self.assertEqual(*texts)
        commit = self.assertShellPasses('echo "$MONERO_COMMIT"').strip()
        self.assertIn('"%s-patched"' % commit[:9], texts[0])
        self.assertRegex(texts[0], r'DEF_MONERO_VERSION_IS_RELEASE false')

    def test_a_library_with_another_version_text_is_refused(self):
        library = os.path.join(self.tmp, 'library')
        setting = 'MONERO_COMMIT=0123456789abcdef; check_version_text "%s"' % library
        self.write(library, 'x\0' + '0.18.5.3-012345678-patched\0y')
        self.assertShellPasses(setting)
        for text in ('0.18.5.3-a2c5794ae\0', '0.18.5.3-012345678\0', '0.18.5.3-release\0', '',
                     '0.18.5.3-012345678-patched\0' + '0.18.5.3-a2c5794ae\0'):
            with self.subTest(text=text):
                self.write(library, text)
                self.assertShellStops(setting, 'version')

    def test_the_libraries_carry_the_version_text(self):
        for library in (MONERO_LIB, SIM_LIB):
            with self.subTest(library=library):
                self.assertShellPasses('check_version_text "%s"' % os.path.join(REPO, library))

    def test_dependency_archives_hold_no_time_and_no_user(self):
        # SimplyBS keeps what it built, with the times and owner of that build.
        # Two builds of the same objects, one of them long ago and with other
        # permissions, must leave the same archives for the link.
        built = os.path.join(self.tmp, 'built')
        os.mkdir(built)
        objects = [self.compile('int %s(void) { return 1; }\n' % name, name=name)
                   for name in ('a', 'a_member_with_a_long_name', 'odd')]
        stand_ins = os.path.join(self.tmp, 'bin')
        go = os.path.join(stand_ins, 'go')
        self.write(go, '#!/bin/bash\n[ "${!#}" = -extract ] || exit 0\n'
                       'mkdir -p "$SIMPLYBS_ENV_DIR"; cp -R "%s" "$SIMPLYBS_ENV_DIR/lib"\n' % built)
        os.chmod(go, 0o755)
        lib = os.path.join(self.monero_c, 'contrib', 'depends', 'host', 'lib')
        os.makedirs(os.path.join(self.monero_c, 'contrib', 'depends', 'simplybs'))
        results = []
        for when, mode in ((1000000000, 0o600), (1100000000, 0o644)):
            for path in objects:
                os.utime(path, (when, when))
                os.chmod(path, mode)
            archive = os.path.join(built, 'libsample.a')
            env = {k: v for k, v in os.environ.items() if k != 'ZERO_AR_DATE'}
            self.assertEqual(run(['xcrun', 'ar', 'rcs', archive, *objects], env=env).returncode, 0)
            self.assertShellPasses('build_dependencies host packages',
                                   PATH=stand_ins + ':' + os.environ['PATH'])
            with open(archive, 'rb') as before, open(os.path.join(lib, 'libsample.a'), 'rb') as after:
                before, after = before.read(), after.read()
            self.assertIn(str(when).encode(), before)
            self.assertEqual(len(before), len(after))
            results.append(after)
        self.assertEqual(*results)
        for text in (b'1000000000', b'1100000000', b'%-6d' % os.getuid() if os.getuid() else b'1100000000'):
            self.assertNotIn(text, after)
        installed = os.path.join(lib, 'libsample.a')
        self.assertEqual(run(['xcrun', 'ar', 't', installed]).stdout, run(['xcrun', 'ar', 't', archive]).stdout)
        self.assertIn('_a_member_with_a_long_name', run(['xcrun', 'nm', installed]).stdout)

    def test_a_dependency_that_is_no_archive_stops_the_build(self):
        script = os.path.join(SCRIPTS, 'zero-archive-headers.py')
        path = os.path.join(self.tmp, 'libsample.a')
        for text in ('text', '!<arch>\n' + 'x' * 60):
            with self.subTest(text=text):
                self.write(path, text)
                r = run([sys.executable, script, self.tmp])
                self.assertEqual(r.returncode, 1, r.stdout)
                self.assertNotIn('Traceback', r.stdout)
                self.assertIn('libsample.a', r.stdout)
                self.assertEqual(self.read(path), text)

    def test_archives_are_combined_in_the_same_order_everywhere(self):
        names = ['a/libwallet.a', 'a/libwallet_api.a', 'a/libZ.a', 'B/libb.a', 'a/lib-c.a']
        for name in names:
            self.write(os.path.join(self.tmp, 'tree', name), '')
        self.write(os.path.join(self.tmp, 'tree', 'a', 'other.txt'), '')
        for locale in ('C', 'en_US.UTF-8', 'de_DE.UTF-8'):
            out = self.assertShellPasses('list_archives "%s/tree"' % self.tmp, LC_ALL=locale, LANG=locale)
            self.assertEqual(out.split(), sorted(os.path.join(self.tmp, 'tree', name) for name in names))

    def test_the_combined_library_holds_no_time_user_or_permissions(self):
        # Permissions come from the umask of whoever builds.
        results = []
        for when, mode in ((1000000000, 0o600), (1100000000, 0o644)):
            tree = os.path.join(self.tmp, 'tree')
            shutil.rmtree(tree, ignore_errors=True)
            for name in ('b', 'a'):
                path = self.compile('int %s(void) { return 1; }\n' % name, name=name)
                os.utime(path, (when, when))
                os.chmod(path, mode)
                os.makedirs(os.path.join(tree, name))
                r = run(['xcrun', 'ar', 'rcs', os.path.join(tree, name, 'lib%s.a' % name), path])
                self.assertEqual(r.returncode, 0, r.stdout)
            output = os.path.join(tree, 'combined', 'libcombined.a')
            self.assertShellPasses('combine_archives "%s" "%s"' % (output, tree))
            self.assertEqual(run(['xcrun', 'ar', 't', output]).stdout.split()[-2:], ['a.o', 'b.o'])
            with open(output, 'rb') as f:
                results.append(f.read())
        self.assertEqual(*results)

    # --- Installation ---

    def dylib(self):
        source = os.path.join(self.tmp, 'dylib.c')
        self.write(source, 'int answer(void) { return 42; }\n')
        out = os.path.join(self.tmp, 'built', 'libmonero_wallet2_api_c.dylib')
        os.makedirs(os.path.dirname(out))
        r = run(['xcrun', '--sdk', 'iphonesimulator', 'clang', '-target', 'arm64-apple-ios15.0-simulator',
                 '-dynamiclib', '-install_name', '@rpath/libmonero_wallet2_api_c.dylib', source, '-o', out])
        self.assertEqual(r.returncode, 0, r.stdout)
        return out

    def test_simulator_library_and_header_are_put_in_place(self):
        built = self.dylib()
        cpp = os.path.join(self.monero_c, 'monero_libwallet2_api_c', 'src', 'main', 'cpp')
        for name in ('monero_wallet2_api_c.h', 'monero_checksum.h'):
            self.write(os.path.join(cpp, name), 'new ' + name)
        build = os.path.join(self.repo, 'Inkan', 'Libraries', 'build')
        self.write(os.path.join(build, 'include', 'monero_wallet2_api_c.h'), 'old')
        self.write(os.path.join(build, 'sim', 'libwallet2_api_c.dylib'), 'old')
        self.assertShellPasses('install_simulator_library "%s"' % built)

        installed = os.path.join(build, 'sim', 'libwallet2_api_c.dylib')
        self.assertIn('@rpath/libwallet2_api_c.dylib', run(['xcrun', 'otool', '-D', installed]).stdout)
        self.assertEqual(run(['codesign', '--verify', '--strict', installed]).returncode, 0)
        self.assertEqual(os.listdir(os.path.join(build, 'sim')), ['libwallet2_api_c.dylib'])
        for name in ('monero_wallet2_api_c.h', 'monero_checksum.h'):
            self.assertEqual(self.read(os.path.join(build, 'include', name)), 'new ' + name)

    def test_build_info_names_the_toolchain_and_the_sources(self):
        commits = self.make_sources()
        library = os.path.join(self.tmp, 'libsample.a')
        self.write(library, 'library')
        self.assertShellPasses(commits + 'write_build_info armv7-apple-ios "%s" "%s"' % (library, SDK))
        info = self.read(os.path.join(self.tmp, 'libsample.build-info.txt'))
        xcode = run(['xcodebuild', '-version']).stdout.split()
        for text in (hashlib.sha256(b'library').hexdigest(), 'armv7-apple-ios', xcode[1], xcode[-1],
                     run(['xcrun', 'clang', '--version']).stdout.splitlines()[0], 'iphoneos15.5', '19F64',
                     self.git(self.monero_c, 'rev-parse', 'HEAD'),
                     self.git(self.monero, 'rev-parse', 'HEAD^'),
                     '9b1e86953fde5827d903243fc230ad66d39b6de0',
                     'monero/0001-a.patch', 'monero_c/0001-w.patch'):
            self.assertIn(text, info)
        self.assertNotIn(os.path.expanduser('~'), info)

    def test_build_info_describes_the_libraries(self):
        for library in (MONERO_LIB, SIM_LIB):
            with self.subTest(library=library):
                path = os.path.join(REPO, library)
                with open(path, 'rb') as f:
                    digest = hashlib.sha256(f.read()).hexdigest()
                self.assertIn(digest, self.read(os.path.splitext(path)[0] + '.build-info.txt'))

    def test_committed_header_is_the_patched_one(self):
        header = self.read(os.path.join(REPO, 'Inkan/Libraries/build/include/monero_wallet2_api_c.h'))
        self.assertIn('MONERO_UnsignedTransaction_dispose(void* unsignedTx_ptr);', header)
        self.assertIn('bool MONERO_addSystemEntropy();', header)


class ArchiveCheckTests(TempDirTest):
    """check_armv7_archives.py, which build-monero-c.sh runs on its output."""

    SYMBOLS = ['MONERO_addSystemEntropy',
               'MONERO_UnsignedTransaction_dispose', 'MONERO_UnsignedTransaction_signUR',
               'MONERO_PendingTransaction_commitUR', 'MONERO_Wallet_loadUnsignedTxUR',
               'MONERO_Wallet_submitTransactionUR', 'MONERO_Wallet_exportKeyImagesUR',
               'MONERO_Wallet_importKeyImagesUR', 'MONERO_Wallet_exportOutputsUR',
               'MONERO_Wallet_importOutputsUR']

    def archive(self, name, *objects):
        path = os.path.join(self.tmp, name + '.a')
        r = run(['xcrun', 'libtool', '-static', '-o', path, *objects])
        self.assertEqual(r.returncode, 0, r.stdout)
        return path

    def combined(self, symbols=SYMBOLS):
        source = ''.join('void %s(void) {}\n' % s for s in symbols)
        return self.archive('combined', self.compile(source, name='wrapper'))

    def dependency(self, source='int f(void) { return 1; }\n', **options):
        return self.archive('dependency', self.compile(source, name='a_member_with_a_long_name', **options))

    def check(self, *archives):
        return run([sys.executable, ARCHIVE_CHECK, *archives])

    def assertRefused(self, result, *messages):
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertNotIn('Traceback', result.stdout)
        for message in messages:
            self.assertIn(message, result.stdout)

    def test_good_archives_are_accepted(self):
        r = self.check(self.combined(), self.dependency())
        self.assertEqual(r.returncode, 0, r.stdout)

    def test_each_missing_symbol_is_refused(self):
        for symbol in self.SYMBOLS:
            with self.subTest(symbol=symbol):
                left = [s for s in self.SYMBOLS if s != symbol]
                self.assertRefused(self.check(self.combined(left), self.dependency()), '_' + symbol)

    def test_symbol_that_is_only_used_does_not_count(self):
        source = ''.join('void %s(void) {}\n' % s for s in self.SYMBOLS[1:])
        source += 'extern void %s(void);\nvoid use(void) { %s(); }\n' % ((self.SYMBOLS[0],) * 2)
        combined = self.archive('combined', self.compile(source, name='wrapper'))
        self.assertRefused(self.check(combined, self.dependency()), '_' + self.SYMBOLS[0])

    def test_undefined_fdopendir_is_refused(self):
        source = 'extern void *fdopendir(int);\nvoid *f(void) { return fdopendir(0); }\n'
        self.assertRefused(self.check(self.combined(), self.dependency(source)),
                           '_fdopendir', 'a_member_with_a_long_name.o')

    def test_other_minimum_version_is_refused(self):
        self.assertRefused(self.check(self.combined(), self.dependency(target='armv7-apple-ios8.0')),
                           'dependency.a', '8.0')

    def test_other_architecture_is_refused(self):
        for target in ('armv7s-apple-ios7.0', 'arm64-apple-ios7.0'):
            with self.subTest(target=target):
                self.assertRefused(self.check(self.combined(), self.dependency(target=target)), 'dependency.a')

    def test_file_that_is_not_an_archive_is_refused(self):
        path = os.path.join(self.tmp, 'text.a')
        for text in ('not an archive', '!<arch>\n', ''):
            with self.subTest(text=text):
                with open(path, 'w') as f:
                    f.write(text)
                self.assertRefused(self.check(self.combined(), path), 'text.a')

    def test_the_archives_the_app_links_are_accepted(self):
        listed = run(['/bin/bash', os.path.join(SCRIPTS, 'archive-manifest.sh'), 'list'])
        r = self.check(*listed.stdout.split())
        self.assertEqual(r.returncode, 0, r.stdout)


class DeployTests(TempDirTest):
    """Runs deploy.sh in a temporary tree. Every command that could reach a
    phone, or a tunnel somebody else has open, is a stand-in."""

    # Needed to connect to the phone; current macOS does not offer them by default.
    OLD_ALGORITHMS = (
        '-o HostKeyAlgorithms=+ssh-rsa',
        '-o PubkeyAcceptedAlgorithms=+ssh-rsa',
        '-o KexAlgorithms=+diffie-hellman-group1-sha1,diffie-hellman-group14-sha1',
    )

    NAMES = ('ssh', 'scp', 'ldid', 'iproxy', 'lsof', 'sleep', 'brew')
    LISTENING = '-t -iTCP:2222 -sTCP:LISTEN'
    IPROXY_LISTENING = '-t -a -c iproxy -iTCP:2222 -sTCP:LISTEN'

    def setUp(self):
        super().setUp()
        self.scripts = os.path.join(self.tmp, 'repo', 'Inkan', 'Scripts')
        os.makedirs(self.scripts)
        self.app = os.path.join(self.tmp, 'repo', 'Inkan', 'build', 'Inkan.app')
        os.makedirs(self.app)
        with open(os.path.join(self.app, 'Inkan'), 'w') as f:
            f.write('binary')
        for name in ('deploy.sh', 'Inkan.entitlements'):
            shutil.copy(os.path.join(SCRIPTS, name), self.scripts)
        self.stand_ins = os.path.join(self.tmp, 'bin')
        os.mkdir(self.stand_ins)
        self.log = os.path.join(self.tmp, 'calls.log')
        for name in self.NAMES:
            self.stand_in(name)
        # Prints what the real one would for a binary signed with the last -S
        self.stand_in('ldid', 'case "$1" in\n'
                              '-S*) echo "${1#-S}" > "$CALLS.signed";;\n'
                              '-e) f="$(cat "$CALLS.signed")"; if [ -n "$f" ]; then cat "$f"; fi;;\nesac\n')
        self.stand_in('iproxy', 'echo $$ > "$CALLS.iproxy"\nexec /bin/sleep 60 > /dev/null 2>&1\n')

    def stand_in(self, name, body=''):
        path = os.path.join(self.stand_ins, name)
        with open(path, 'w') as f:
            f.write('#!/bin/bash\necho "%s $*" >> "$CALLS"\n%s' % (name, body))
        os.chmod(path, 0o755)

    def deploy(self):
        """Runs the script; returns it and the commands it ran."""
        env = dict(os.environ, PATH=self.stand_ins + ':/usr/bin:/bin', CALLS=self.log)
        r = run(['/bin/bash', os.path.join(self.scripts, 'deploy.sh')], env=env)
        with open(self.log) as f:
            return r, f.read().splitlines()

    def connections(self, calls):
        return [c for c in calls if c.startswith(('ssh ', 'scp '))]

    def program(self):
        """A program that waits until it is stopped."""
        p = subprocess.Popen(['/bin/sleep', '60'])
        self.addCleanup(p.wait)
        self.addCleanup(p.kill)
        return p

    def assertTunnelStopped(self):
        with open(self.log + '.iproxy') as f:
            pid = int(f.read())
        for _ in range(50):
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(0.1)
        os.kill(pid, 9)
        self.fail('the tunnel is still open')

    def test_every_connection_offers_the_algorithms_the_phone_needs(self):
        r, calls = self.deploy()
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertTrue(self.connections(calls))
        for connection in self.connections(calls):
            for option in self.OLD_ALGORITHMS:
                self.assertIn(option, connection)

    def test_the_new_app_replaces_the_old_one_only_once_it_is_there(self):
        r, calls = self.deploy()
        self.assertEqual(r.returncode, 0, r.stdout)
        remote = [c.split(' root@localhost', 1)[1].strip() for c in self.connections(calls)]
        self.assertEqual([c.split()[0] for c in self.connections(calls)], ['ssh', 'scp', 'ssh', 'ssh'])
        self.assertEqual(remote, [
            'rm -rf /Applications/.Inkan.new',
            ':/Applications/.Inkan.new',
            'chmod -R 755 /Applications/.Inkan.new'
            ' && chown -R root:wheel /Applications/.Inkan.new'
            ' && test -s /Applications/.Inkan.new/Inkan'
            ' && { killall Inkan || true; }'
            ' && rm -rf /Applications/Inkan.app'
            ' && mv /Applications/.Inkan.new /Applications/Inkan.app',
            'su -c uicache mobile',
        ])
        self.assertIn(' -r %s root@localhost:' % self.app, self.connections(calls)[1])
        self.assertNotIn('/var/mobile', '\n'.join(calls), 'the wallet is there')
        self.assertTunnelStopped()

    def test_the_owner_is_told_to_change_both_passwords(self):
        r, _ = self.deploy()
        self.assertEqual(r.returncode, 0, r.stdout)
        end = r.stdout.split('=== Done ===')[1]
        for text in ('root', 'mobile', 'alpine', 'passwd', 'README.md'):
            self.assertIn(text, end)
        # A failed copy is no time for advice
        self.stand_in('scp', 'exit 1\n')
        self.assertNotIn('passwd', self.deploy()[0].stdout)

    def test_the_copy_uses_the_protocol_the_phone_understands(self):
        # scp uses SFTP by default, and the phone's old sftp-server refuses a
        # destination that does not exist yet ("realpath ...: No such file").
        r, calls = self.deploy()
        self.assertEqual(r.returncode, 0, r.stdout)
        copies = [c.split() for c in calls if c.startswith('scp ')]
        self.assertEqual(len(copies), 1)
        self.assertIn('-O', copies[0])

    def test_a_copy_that_fails_leaves_the_old_app_and_no_tunnel(self):
        self.stand_in('scp', 'exit 1\n')
        r, calls = self.deploy()
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual([c.split()[0] for c in self.connections(calls)], ['ssh', 'scp'])
        self.assertTunnelStopped()

    def test_the_app_is_signed_with_its_keychain_group(self):
        r, calls = self.deploy()
        self.assertEqual(r.returncode, 0, r.stdout)
        binary = os.path.join(self.app, 'Inkan')
        entitlements = os.path.join(self.scripts, 'Inkan.entitlements')
        self.assertEqual([c for c in calls if c.startswith('ldid ')],
                         ['ldid -S%s %s' % (entitlements, binary), 'ldid -e ' + binary])
        # Another group would hide the device key: see Inkan.entitlements.
        with open(entitlements, 'rb') as f:
            self.assertEqual(plistlib.load(f), {
                'application-identifier': 'com.phrontizo.inkan',
                'keychain-access-groups': ['com.phrontizo.inkan'],
            })

    def test_an_app_without_its_entitlements_is_not_copied(self):
        for missing in ('application-identifier', 'keychain-access-groups'):
            with self.subTest(missing=missing):
                self.stand_in('ldid', 'if [ "$1" = -e ]; then grep -v %s "%s"; fi\n'
                              % (missing, os.path.join(self.scripts, 'Inkan.entitlements')))
                r, calls = self.deploy()
                self.assertNotEqual(r.returncode, 0)
                self.assertIn(missing, r.stdout)
                self.assertEqual(self.connections(calls), [])

    def test_only_an_earlier_tunnel_is_stopped(self):
        old = self.program()
        self.stand_in('lsof', 'if [ "$*" = "%s" ]; then echo %d; fi\n' % (self.IPROXY_LISTENING, old.pid))
        r, _ = self.deploy()
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertEqual(old.wait(5), -signal.SIGTERM)

    def test_another_program_on_the_port_is_left_alone(self):
        other = self.program()
        self.stand_in('lsof', 'if [ "$*" = "%s" ]; then echo %d; fi\n' % (self.LISTENING, other.pid))
        r, calls = self.deploy()
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn('port 2222 is in use', r.stdout)
        self.assertIsNone(other.poll())
        self.assertEqual([c for c in calls if c.startswith(('ssh ', 'scp ', 'iproxy '))], [])


class PackageTest(TempDirTest):
    """A small app, and what make-deb.py makes of it. ldid is the real one
    where a test does not name a stand-in."""

    SCRIPT = os.path.join(SCRIPTS, 'make-deb.py')
    NAME = 'com.phrontizo.inkan_1.1_iphoneos-arm.deb'
    WHEN = 1798675200  # 31 December 2026, the time make-deb.py gives everything
    binary = None

    def setUp(self):
        super().setUp()
        if PackageTest.binary is None:
            with open(self.link(self.compile()), 'rb') as f:
                PackageTest.binary = f.read()
        self.stand_ins = os.path.join(self.tmp, 'bin')
        os.mkdir(self.stand_ins)
        self.output = os.path.join(self.tmp, 'output')
        self.app = self.make_app('Inkan.app')

    def make_app(self, name):
        app = os.path.join(self.tmp, name)
        os.makedirs(os.path.join(app, 'Pictures'))
        self.put(app, 'Inkan', self.binary)
        with open(os.path.join(SIGNER, 'Inkan', 'Resources', 'Info.plist'), 'rb') as f:
            self.put(app, 'Info.plist', f.read())
        for name in ('PkgInfo', 'LICENSE', 'THIRD-PARTY-NOTICES', 'Icon.png', 'Pictures/a.png', 'Pictures/b.png'):
            self.put(app, name, name.encode())
        for name in ('.DS_Store', '._Icon.png', 'Pictures/._a.png', 'Pictures/.DS_Store'):
            self.put(app, name, b'made by macOS')
        os.chmod(os.path.join(app, 'LICENSE'), 0o600)
        return app

    @staticmethod
    def put(app, name, content):
        with open(os.path.join(app, name), 'wb') as f:
            f.write(content)

    def set_info(self, **changes):
        path = os.path.join(self.app, 'Info.plist')
        with open(path, 'rb') as f:
            info = plistlib.load(f)
        info.update(changes)
        self.put(self.app, 'Info.plist', plistlib.dumps(info))

    def stand_in(self, name, body):
        path = os.path.join(self.stand_ins, name)
        with open(path, 'w') as f:
            f.write('#!/bin/sh\n' + body)
        os.chmod(path, 0o755)

    def make(self, app=None, output=None, **settings):
        env = {k: v for k, v in os.environ.items() if k != 'SOURCE_DATE_EPOCH'}
        env.update(PATH=self.stand_ins + ':' + env['PATH'], **settings)
        return run([sys.executable, self.SCRIPT, '--app', app or self.app, '--output', output or self.output], env=env)

    def assertMakes(self, name=NAME, **options):
        r = self.make(**options)
        self.assertEqual(r.returncode, 0, r.stdout)
        output = options.get('output', self.output)
        self.assertEqual(sorted(os.listdir(output)), [name, name + '.sha256'])
        return os.path.join(output, name)

    def assertRefuses(self, *messages, **options):
        r = self.make(**options)
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertNotIn('Traceback', r.stdout)
        for message in messages:
            self.assertIn(message, r.stdout)
        self.assertEqual(os.listdir(self.output) if os.path.exists(self.output) else [], [])

    def members(self, package):
        """[(name, header, content)] of the ar archive, read without make-deb.py."""
        with open(package, 'rb') as f:
            data = f.read()
        self.assertEqual(data[:8], b'!<arch>\n')
        at, found = 8, []
        while at < len(data):
            header = data[at:at + 60]
            self.assertEqual(header[58:], b'`\n')
            size = int(header[48:58])
            found.append((header[:16].decode().rstrip(), header, data[at + 60:at + 60 + size]))
            at += 60 + size
            if size % 2:
                self.assertEqual(data[at:at + 1], b'\n')
                at += 1
        return found

    def entries(self, package, member):
        """{name: (TarInfo, content)} of one of the package's two tar files, in order."""
        content = {name: content for name, _, content in self.members(package)}[member]
        with tarfile.open(fileobj=io.BytesIO(content), mode='r:gz') as tar:
            return {i.name: (i, tar.extractfile(i).read() if i.isreg() else None) for i in tar}

    def control(self, package):
        """The fields of the control file, each with all its lines."""
        text = self.entries(package, 'control.tar.gz')['./control'][1].decode()
        self.assertTrue(text.endswith('\n'))
        self.assertNotIn('\n\n', text)
        return dict(re.findall(r'^([\w-]+): (.*(?:\n .*)*)$', text, re.MULTILINE))


class PackageTests(PackageTest):
    """The package that make-deb.py writes, and what it refuses."""

    # --- Contents ---

    def test_the_package_holds_the_app_as_deploy_leaves_it(self):
        entries = self.entries(self.assertMakes(), 'data.tar.gz')
        top = './Applications/Inkan.app'
        # Nothing above the app: dpkg would take /Applications for the package's own.
        self.assertEqual(list(entries), [top] + [top + '/' + name for name in (
            'Icon.png', 'Info.plist', 'Inkan', 'LICENSE', 'Pictures', 'Pictures/a.png', 'Pictures/b.png', 'PkgInfo',
            'THIRD-PARTY-NOTICES')])
        for name, (entry, content) in entries.items():
            with self.subTest(name=name):
                self.assertEqual((entry.mode, entry.uid, entry.gid, entry.uname, entry.gname, entry.mtime),
                                 (0o755, 0, 0, 'root', 'wheel', self.WHEN))
                original = os.path.join(self.app, os.path.relpath(name, top))
                self.assertEqual(entry.isdir(), os.path.isdir(original))
                if entry.isreg() and name != top + '/Inkan':
                    with open(original, 'rb') as f:
                        self.assertEqual(content, f.read())

    def test_the_binary_is_signed_as_deploy_signs_it(self):
        package = self.assertMakes()
        signed = os.path.join(self.tmp, 'signed')
        os.mkdir(signed)
        self.put(signed, 'Inkan', self.binary)
        r = run(['ldid', '-S' + os.path.join(SCRIPTS, 'Inkan.entitlements'), os.path.join(signed, 'Inkan')])
        self.assertEqual(r.returncode, 0, r.stdout)
        with open(os.path.join(signed, 'Inkan'), 'rb') as f:
            expected = f.read()
        self.assertNotEqual(expected, self.binary)
        self.assertEqual(self.entries(package, 'data.tar.gz')['./Applications/Inkan.app/Inkan'][1], expected)
        # An app that deploy.sh has signed already gives the same package.
        self.put(self.app, 'Inkan', expected)
        with open(package, 'rb') as f:
            before = f.read()
        with open(self.assertMakes(), 'rb') as f:
            self.assertEqual(f.read(), before)

    def test_the_archives_are_of_kinds_the_phones_dpkg_reads(self):
        members = self.members(self.assertMakes())
        self.assertEqual([name for name, _, _ in members], ['debian-binary', 'control.tar.gz', 'data.tar.gz'])
        self.assertEqual(members[0][2], b'2.0\n')
        for name, header, content in members:
            with self.subTest(name=name):
                self.assertEqual(header[16:48], b'%-12d0     0     100644  ' % self.WHEN)
                if name == 'debian-binary':
                    continue
                self.assertEqual(content[:4], b'\x1f\x8b\x08\0', 'gzip, without a name')
                self.assertEqual(content[4:8], b'\0\0\0\0', 'no time')
                data, at = gzip.decompress(content), 0
                while data[at]:
                    # dpkg 1.18 does not know the pax headers (types x and g).
                    self.assertEqual(data[at + 257:at + 265], b'ustar\x0000')
                    self.assertIn(data[at + 156:at + 157], b'05')
                    size = int(data[at + 124:at + 135], 8)
                    at += 512 + (size + 511) // 512 * 512

    def test_the_control_file(self):
        package = self.assertMakes()
        fields = self.control(package)
        size = int(fields.pop('Installed-Size'))
        files = [content for entry, content in self.entries(package, 'data.tar.gz').values() if entry.isreg()]
        self.assertGreaterEqual(size * 1024, sum(map(len, files)))
        self.assertLessEqual(size, sum(map(len, files)) // 1024 + len(files) + 2)
        description = fields.pop('Description')
        self.assertIn('Monero', description.splitlines()[0])
        self.assertIn('Removing the package leaves the wallet', ' '.join(description.split()))
        self.assertEqual(fields, {
            'Package': 'com.phrontizo.inkan',
            'Name': 'Inkan',
            'Version': '1.1',
            'Architecture': 'iphoneos-arm',
            'Maintainer': 'phrontizo <https://github.com/phrontizo/inkan>',
            'Author': 'phrontizo <https://github.com/phrontizo/inkan>',
            'Section': 'Utilities',
            # dpkg checks this before it ends or replaces the app.
            'Pre-Depends': 'firmware (>= 7.0), firmware (<< 8.0)',
            'Depends': 'uikittools',
            'Homepage': 'https://github.com/phrontizo/inkan',
        })
        for name, (entry, _) in self.entries(package, 'control.tar.gz').items():
            self.assertEqual((entry.mode, entry.uid, entry.gid, entry.mtime),
                             (0o644 if name == './control' else 0o755, 0, 0, self.WHEN), name)

    def test_the_readme_installs_this_package_from_roots_own_folder(self):
        # Every user of the phone can write to /tmp, and dpkg runs the package's
        # scripts as root.
        with open(os.path.join(REPO, 'README.md')) as f:
            readme = f.read()
        self.assertEqual(set(re.findall(r'com\.phrontizo\.inkan_\S+?\.deb', readme)), {self.NAME})
        path = '/var/root/' + self.NAME
        self.assertIn(self.NAME + ' root@localhost:/var/root/\n', readme)
        self.assertIn('"dpkg -i %s; rm %s"' % (path, path), readme)

    def test_the_version_comes_from_the_app(self):
        for version in ('2', '1.10.2', '2.0~beta1', '1.0+2', '1.0-1', '1.0-a-1'):
            with self.subTest(version=version):
                self.set_info(CFBundleShortVersionString=version)
                output = os.path.join(self.tmp, version)
                package = self.assertMakes('com.phrontizo.inkan_%s_iphoneos-arm.deb' % version, output=output)
                self.assertEqual(self.control(package)['Version'], version)

    def test_shasum_accepts_the_checksum_file(self):
        package = self.assertMakes()
        check = ['shasum', '-a', '256', '-c', self.NAME + '.sha256']
        r = run(check, cwd=self.output)
        self.assertEqual((r.returncode, r.stdout), (0, self.NAME + ': OK\n'))
        with open(package, 'ab') as f:
            f.write(b'x')
        self.assertNotEqual(run(check, cwd=self.output).returncode, 0)

    @unittest.skipUnless(shutil.which('dpkg-deb'), 'no dpkg-deb on this machine')
    def test_dpkg_deb_reads_the_package(self):
        package = self.assertMakes()
        r = run(['dpkg-deb', '--field', package, 'Package', 'Version'])
        self.assertEqual((r.returncode, r.stdout), (0, 'Package: com.phrontizo.inkan\nVersion: 1.1\n'))
        r = run(['dpkg-deb', '--contents', package])
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertEqual(len(r.stdout.splitlines()), len(self.entries(package, 'data.tar.gz')))
        self.assertRegex(r.stdout, r'-rwxr-xr-x .*root[/ ]+wheel .* \./Applications/Inkan\.app/Inkan\n')

    @unittest.skipUnless(os.path.exists(REAL_APP), 'build-app.sh has made no app')
    def test_the_app_that_was_built(self):
        r = self.make(app=REAL_APP)
        self.assertEqual(r.returncode, 0, r.stdout)
        package, = glob.glob(os.path.join(self.output, '*.deb'))
        entries = self.entries(package, 'data.tar.gz')
        listed = [name for name in os.listdir(REAL_APP) if name != '.DS_Store']
        self.assertEqual(sorted(os.path.basename(name) for name in entries), sorted(listed + ['Inkan.app']))

    # --- The same input gives the same bytes ---

    def test_the_same_app_gives_the_same_package(self):
        first = self.assertMakes()
        other = self.make_app('Another.app')
        for path, folders, names in os.walk(other):
            for name in folders + names:
                os.chmod(os.path.join(path, name), 0o700)
                os.utime(os.path.join(path, name), (1, 1))
        second = self.assertMakes(app=other, output=os.path.join(self.tmp, 'a', 'new', 'folder'), TZ='Asia/Tokyo')
        for suffix in ('', '.sha256'):
            with open(first + suffix, 'rb') as a, open(second + suffix, 'rb') as b:
                self.assertEqual(a.read(), b.read())

    def test_source_date_epoch_sets_every_time(self):
        package = self.assertMakes(SOURCE_DATE_EPOCH='1234567890')
        for name, header, _ in self.members(package):
            self.assertEqual(header[16:28], b'1234567890  ', name)
        for member in ('control.tar.gz', 'data.tar.gz'):
            self.assertEqual({entry.mtime for entry, _ in self.entries(package, member).values()}, {1234567890})
        for bad in ('', 'yesterday', '-1', '1.5', '9' * 10, '9' * 12):
            with self.subTest(bad=bad):
                shutil.rmtree(self.output, ignore_errors=True)
                self.assertRefuses('SOURCE_DATE_EPOCH', SOURCE_DATE_EPOCH=bad)

    # --- The app it was given ---

    def state(self, folder):
        found = {}
        for path, folders, names in os.walk(folder):
            for name in ['.'] + folders + names:
                full = os.path.join(path, name)
                s = os.lstat(full)
                content = None
                if name in names:
                    with open(full, 'rb') as f:
                        content = f.read()
                found[full] = (s.st_ino, s.st_mode, s.st_mtime_ns, s.st_ctime_ns, content)
        return found

    def test_the_app_is_left_as_it_was(self):
        before = self.state(self.app)
        self.assertMakes()
        self.assertEqual(self.state(self.app), before)
        shutil.rmtree(self.output)
        self.assertRefuses('inside', output=self.app)
        self.assertRefuses('inside', output=os.path.join(self.app, 'Pictures', 'new'))
        self.assertEqual(self.state(self.app), before)

    def test_other_names_of_the_app_do_not_let_the_package_into_it(self):
        before = self.state(self.app)
        link = os.path.join(self.tmp, 'link')
        os.symlink(self.app, link)
        names = [link]
        # The Mac's file system takes both spellings for the same folder.
        spelled = os.path.join(self.tmp, 'inkan.APP')
        if os.path.exists(spelled):
            names += [spelled, os.path.join(self.tmp, 'link', '..', 'inkan.APP')]
        for name in names:
            for output in (name, os.path.join(name, 'pictures', 'new')):
                with self.subTest(output=output):
                    self.assertRefuses('inside', output=output)
                    self.assertEqual(self.state(self.app), before)
        # A way through the app that ends beside it makes no folder in it.
        r = self.make(output=os.path.join(self.app, 'new', '..', '..', 'beside'))
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertEqual(self.state(self.app), before)
        self.assertTrue(os.path.isfile(r.stdout.splitlines()[0]), r.stdout)

    def test_another_app_is_refused(self):
        self.set_info(CFBundleIdentifier='com.example.other')
        self.assertRefuses('com.example.other', 'com.phrontizo.inkan')

    def test_an_app_without_a_usable_binary_is_refused(self):
        self.put(self.app, 'Inkan', b'')
        self.assertRefuses('Inkan is empty')
        self.put(self.app, 'Inkan', b'#!/bin/sh\n')
        self.assertRefuses('Mach-O')
        source = 'int main(void) { return 0; }\n'
        arm64 = self.link(self.compile(source, target='arm64-apple-ios12.0', name='arm64'),
                          target='arm64-apple-ios12.0', ld64=False, bind_at_load=False)
        with open(arm64, 'rb') as f:
            self.put(self.app, 'Inkan', f.read())
        self.assertRefuses('armv7')
        os.unlink(os.path.join(self.app, 'Inkan'))
        self.assertRefuses('has no Inkan')
        self.put(self.app, 'Inkan', self.binary)
        self.set_info(CFBundleExecutable='Other')
        self.assertRefuses('CFBundleExecutable')

    def test_an_app_without_its_licences_is_refused(self):
        for name in ('LICENSE', 'THIRD-PARTY-NOTICES'):
            with self.subTest(name=name):
                self.put(self.app, name, b'')
                self.assertRefuses(name + ' is empty')
                os.unlink(os.path.join(self.app, name))
                self.assertRefuses('has no ' + name)
                self.put(self.app, name, b'licence')

    def test_an_app_that_is_not_there_or_damaged_is_refused(self):
        self.assertRefuses('build-app.sh', app=os.path.join(self.tmp, 'nothing'))
        self.put(self.app, 'Info.plist', b'not a plist')
        self.assertRefuses('Info.plist')
        self.put(self.app, 'Info.plist', plistlib.dumps(['a list']))
        self.assertRefuses('Info.plist')
        os.unlink(os.path.join(self.app, 'Info.plist'))
        self.assertRefuses('has no Info.plist')

    def test_a_version_dpkg_would_not_take_is_refused(self):
        for version in ('', 'v1.0', '.1', '1.0-', '1:1.0', '1.0 beta', '1_0', '1/0', '1.0\n', '1.0\u00b2', '\u0661', 1):
            with self.subTest(version=version):
                self.set_info(CFBundleShortVersionString=version)
                self.assertRefuses('CFBundleShortVersionString')

    def test_symbolic_links_and_special_files_are_refused(self):
        path = os.path.join(self.app, 'Pictures', 'extra')
        for make in (lambda: os.symlink('a.png', path), lambda: os.symlink('/etc', path),
                     lambda: os.symlink('nowhere', path), lambda: os.mkfifo(path)):
            make()
            self.assertRefuses('Pictures/extra')
            os.unlink(path)

    def test_it_warns_if_the_package_names_the_home_folder(self):
        # A name in it can be that of the person who built the app.
        home = os.path.join(self.tmp, 'zebedee')
        self.assertMakes()
        self.assertNotIn('WARNING', self.make(HOME=home).stdout)
        source = 'const char *volatile place = "%s/monero/wallet.cpp";\nint main(void) { return !place; }\n' \
                 '__attribute__((constructor)) static void init_random(void) { place = place; }\n'
        for named, warns in ((home, True), (home + 'ette', False)):
            with self.subTest(named=named), open(self.link(self.compile(source % named)), 'rb') as f:
                self.put(self.app, 'Inkan', f.read())
                for given in (home, home + '/'):
                    r = self.make(HOME=given)
                    self.assertEqual(r.returncode, 0, r.stdout)
                    self.assertEqual('WARNING' in r.stdout, warns, r.stdout)
                    if warns:
                        self.assertIn('Do not publish', r.stdout)
                        self.assertIn('your home folder, %s, is named in: Inkan\n' % home, r.stdout)
                # Every absolute path is below this one.
                self.assertNotIn('WARNING', self.make(HOME='/').stdout)
        self.put(self.app, 'Inkan', self.binary)
        self.put(self.app, 'PkgInfo', home.encode() + b'/notes')
        self.assertIn('is named in: PkgInfo\n', self.make(HOME=home).stdout)

    # --- Signing ---

    def test_a_binary_without_exactly_the_entitlements_is_refused(self):
        with open(os.path.join(SCRIPTS, 'Inkan.entitlements'), 'rb') as f:
            right = plistlib.load(f)
        shown = os.path.join(self.tmp, 'shown')
        self.stand_in('ldid', 'case "$1" in -e) cat "%s";; esac\n' % shown)
        another = dict(right, **{'keychain-access-groups': ['com.phrontizo.inkan', 'apple']})
        for wrong in (dict(right, **{'get-task-allow': True}), another,
                      {'application-identifier': 'com.phrontizo.inkan'},
                      {'keychain-access-groups': ['com.phrontizo.inkan']}, {}, None):
            with self.subTest(wrong=wrong), open(shown, 'wb') as f:
                f.write(b'' if wrong is None else plistlib.dumps(wrong))
                f.flush()
                self.assertRefuses('entitlements')
        with open(shown, 'wb') as f:
            f.write(plistlib.dumps(right))
        self.assertMakes()

    def test_a_failing_ldid_stops_it(self):
        for failing in ('-S*', '-e'):
            with self.subTest(failing=failing):
                self.stand_in('ldid', 'case "$1" in %s) echo "ldid says no" >&2; exit 1;; esac\n' % failing)
                self.assertRefuses('ldid says no')

    def test_without_ldid_it_says_how_to_get_it(self):
        r = run([sys.executable, self.SCRIPT, '--app', self.app, '--output', self.output],
                env=dict(os.environ, PATH=self.stand_ins))
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertIn('brew install ldid', r.stdout)
        self.assertNotIn('Traceback', r.stdout)

    # --- Completely or not at all ---

    def test_a_package_that_cannot_be_written_leaves_nothing(self):
        checksum = os.path.join(self.output, self.NAME + '.sha256')
        os.makedirs(os.path.join(checksum, 'in the way'))
        r = self.make()
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertNotIn('Traceback', r.stdout)
        self.assertEqual(os.listdir(self.output), [self.NAME + '.sha256'])
        shutil.rmtree(self.output)
        with open(self.output, 'w'):
            pass
        r = self.make()
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertNotIn('Traceback', r.stdout)

    def test_a_new_package_replaces_an_earlier_one(self):
        with open(self.assertMakes(), 'rb') as f:
            before = f.read()
        self.put(self.app, 'Icon.png', b'another icon')
        with open(self.assertMakes(), 'rb') as f:
            self.assertNotEqual(f.read(), before)
        self.assertEqual(run(['shasum', '-a', '256', '-c', self.NAME + '.sha256'], cwd=self.output).returncode, 0)


class PackageScriptTests(PackageTest):
    """The scripts that dpkg runs, taken from a package. They run in a folder
    of stand-ins and find no other program but cat."""

    # What dpkg passes, from chapter 6 of the Debian policy. OLD and NEW stand
    # for the versions; the argument in brackets came with dpkg 1.18.5.
    PREINST = ['install', 'install OLD NEW', 'upgrade OLD NEW', 'abort-upgrade NEW']
    POSTINST = ['configure', 'configure OLD', 'abort-upgrade NEW', 'abort-remove', 'abort-remove in-favour other 1',
                'abort-deconfigure in-favour other 1', 'abort-deconfigure in-favour other 1 removing another 2']
    PRERM = ['remove', 'remove in-favour other 1', 'upgrade NEW', 'failed-upgrade OLD NEW',
             'deconfigure in-favour other 1', 'deconfigure in-favour other 1 removing another 2']
    POSTRM = ['remove', 'purge', 'upgrade NEW', 'failed-upgrade OLD NEW', 'abort-install', 'abort-install OLD NEW',
              'abort-upgrade OLD NEW', 'disappear other 1']

    def setUp(self):
        super().setUp()
        self.log = os.path.join(self.tmp, 'calls.log')
        self.installed = os.path.join(self.tmp, 'installed')
        self.scripts = self.scripts_of('2.0')
        os.symlink('/bin/cat', os.path.join(self.stand_ins, 'cat'))
        self.stand_in('killall', 'echo "killall $*" >> "$CALLS"\n')
        self.stand_in('uicache', 'echo "uicache as $AS" >> "$CALLS"\n')
        self.stand_in('su', '[ "$1" = -c ] && AS="$3" exec /bin/sh -c "$2"\n')
        # Orders like dpkg, but for a version with a ~
        self.stand_in('dpkg', '[ $# = 4 ] && [ "$1 $3" = "--compare-versions le" ] || exit 2\n'
                              '[ "$(printf "%s\\n" "$2" "$4" | /usr/bin/sort -V | /usr/bin/tail -1)" = "$4" ]\n')

    def scripts_of(self, version):
        """The folder with the scripts of a package of this version."""
        self.set_info(CFBundleShortVersionString=version)
        output = os.path.join(self.tmp, 'package-' + version)
        package = self.assertMakes('com.phrontizo.inkan_%s_iphoneos-arm.deb' % version, output=output)
        for name, (_, content) in self.entries(package, 'control.tar.gz').items():
            # The app that is there already is another one in these tests.
            self.put(output, name, content.replace(b'/Applications/Inkan.app/Info.plist',
                                                   os.fsencode(os.path.join(self.installed, 'Info.plist'))))
        return output

    def install_by_hand(self, version):
        """An app that deploy.sh has put there."""
        os.makedirs(self.installed, exist_ok=True)
        with open(os.path.join(SIGNER, 'Inkan', 'Resources', 'Info.plist'), 'rb') as f:
            text = f.read()
        self.assertIn(b'<string>1.1</string>', text)
        self.put(self.installed, 'Info.plist',
                 text.replace(b'<string>1.1</string>', b'<string>%s</string>' % version.encode()))

    def script(self, name, arguments, old='1.0', new='3.0', shell='/bin/sh'):
        """Run a script as dpkg would; return its result and the commands it ran."""
        if os.path.exists(self.log):
            os.unlink(self.log)
        arguments = [{'OLD': old, 'NEW': new}.get(a, a) for a in arguments.split()]
        r = run([shell, os.path.join(self.scripts, name), *arguments], cwd='/',
                env={'PATH': self.stand_ins, 'CALLS': self.log})
        if not os.path.exists(self.log):
            return r, []
        with open(self.log) as f:
            return r, f.read().splitlines()

    def assertRuns(self, name, arguments, calls, **options):
        for shell in ('/bin/sh', '/bin/dash'):
            with self.subTest(script=name, arguments=arguments, shell=shell):
                r, called = self.script(name, arguments, shell=shell, **options)
                self.assertEqual((r.returncode, called), (0, calls), r.stdout)
                self.assertNotIn('not found', r.stdout)
        return r.stdout

    def assertRefusesOlder(self, arguments, version, **options):
        for shell in ('/bin/sh', '/bin/dash'):
            with self.subTest(arguments=arguments, shell=shell):
                r, called = self.script('preinst', arguments, shell=shell, **options)
                # The app that is there keeps running.
                self.assertEqual((r.returncode, called), (1, []), r.stdout)
                self.assertNotIn('not found', r.stdout)
                for text in ('Inkan %s' % version, 'version 2.0', 'Nothing has been changed', 'erase', '25 words',
                             'Wipe Wallet', 'dpkg --purge com.phrontizo.inkan'):
                    self.assertIn(text, r.stdout)

    def test_the_package_has_the_four_scripts(self):
        entries = self.entries(self.assertMakes(output=os.path.join(self.tmp, 'again'),
                                                name='com.phrontizo.inkan_2.0_iphoneos-arm.deb'), 'control.tar.gz')
        self.assertEqual(list(entries), ['./control', './postinst', './postrm', './preinst', './prerm'])
        for name, (_, content) in list(entries.items())[1:]:
            with self.subTest(name=name):
                self.assertTrue(content.startswith(b'#!/bin/sh\n'))
                self.assertNotIn(b'@', content)
                # The wallet is there.
                self.assertNotRegex(content.decode(), r'(?i)/var|mobile/|documents|wallet\.enc|keys\.enc|\.ink_')

    def test_an_app_that_runs_is_ended_before_it_is_replaced(self):
        for arguments in ('install', 'install OLD NEW', 'upgrade OLD NEW'):
            self.assertRuns('preinst', arguments, ['killall Inkan'])
            self.assertRuns('preinst', arguments, ['killall Inkan'], old='2.0')
        self.assertRuns('prerm', 'remove', ['killall Inkan'])
        self.stand_in('killall', 'echo "No matching processes" >&2; exit 1\n')
        for name in ('preinst', 'prerm'):
            self.assertEqual(self.assertRuns(name, {'preinst': 'install', 'prerm': 'remove'}[name], []), '')

    def test_an_older_version_is_refused(self):
        for newer in ('2.0.1', '2.1', '10.0'):
            self.assertRefusesOlder('upgrade OLD NEW', newer, old=newer)
            self.assertRefusesOlder('upgrade OLD', newer, old=newer)
            # Removed but not purged: the wallet is still there.
            self.assertRefusesOlder('install OLD NEW', newer, old=newer)

    def test_an_older_version_is_refused_over_an_app_that_was_copied(self):
        self.install_by_hand('2.1')
        self.assertRefusesOlder('install', '2.1')
        # dpkg still believes that the version of its last package is there.
        self.assertRefusesOlder('upgrade OLD NEW', '2.1', old='1.0')

    def test_a_first_installation_over_an_app_that_was_copied(self):
        for version in ('1.0', '1.9', '2.0'):
            self.install_by_hand(version)
            self.assertRuns('preinst', 'install', ['killall Inkan'])
        for damaged in (b'', b'<plist><dict></dict></plist>', b'bplist00\0\xff\0'):
            self.put(self.installed, 'Info.plist', damaged)
            self.assertRuns('preinst', 'install', ['killall Inkan'])

    def test_versions_that_cannot_be_compared_are_refused(self):
        self.stand_in('dpkg', 'exit 2\n')
        self.assertRefusesOlder('upgrade OLD NEW', '1.0')
        self.assertRuns('preinst', 'install', ['killall Inkan'])

    def test_the_home_screen_is_refreshed(self):
        for arguments in ('configure', 'configure OLD'):
            self.assertEqual(self.assertRuns('postinst', arguments, ['uicache as mobile']), '')
        self.assertRuns('postrm', 'remove', ['uicache as mobile'])
        # Neither fails if that does not work, or if a command is missing.
        self.stand_in('uicache', 'exit 1\n')
        self.assertIn('restart the phone', self.assertRuns('postinst', 'configure', []))
        self.assertRuns('postrm', 'remove', [])
        os.unlink(os.path.join(self.stand_ins, 'su'))
        for name, arguments in (('postinst', 'configure'), ('postrm', 'remove')):
            self.assertEqual(self.script(name, arguments)[0].returncode, 0)

    def test_removing_says_that_the_wallet_stays(self):
        for arguments, calls in (('remove', ['uicache as mobile']), ('purge', [])):
            said = ' '.join(self.assertRuns('postrm', arguments, calls).split())
            self.assertIn('has not been erased', said)
            self.assertIn('the version you had last', said)
            # deploy.sh may have put a later one there than this package's.
            self.assertNotIn('2.0', said)
        self.assertIn('Wipe Wallet', self.script('postrm', 'remove')[0].stdout)

    def test_every_other_call_does_nothing(self):
        busy = {'preinst': ('install', 'install OLD NEW', 'upgrade OLD NEW'), 'postinst': ('configure', 'configure OLD'),
                'prerm': ('remove', 'remove in-favour other 1'), 'postrm': ('remove', 'purge')}
        for name, every in (('preinst', self.PREINST), ('postinst', self.POSTINST), ('prerm', self.PRERM),
                            ('postrm', self.POSTRM)):
            for arguments in every:
                if arguments not in busy[name]:
                    for old, new in (('1.0', '3.0'), ('3.0', '1.0')):
                        self.assertEqual(self.assertRuns(name, arguments, [], old=old, new=new), '')


class ReleaseCheckTest(PackageTest):
    """Two builds as the release workflow on GitHub compares them, and a temporary
    tree with release-checks.py."""

    ARCHIVES = ('Libraries/build/lib/libmonero_wallet2_api_c.a',) + tuple(
        DEPS_LIB[len('Inkan/'):] + '/lib%s.a' % name for name in (
            'boost_filesystem', 'boost_thread', 'boost_chrono', 'boost_serialization', 'boost_program_options',
            'ssl', 'crypto', 'sodium', 'unbound', 'zmq'))
    COMMITTED = 'Inkan/Libraries/archives-on-github.sha256'

    def setUp(self):
        super().setUp()
        self.tree = os.path.join(self.tmp, 'inkan')
        shutil.copytree(SCRIPTS, os.path.join(self.tree, 'Inkan', 'Scripts'),
                        ignore=shutil.ignore_patterns('__pycache__', 'patches'))
        self.write('Inkan/Inkan/Resources/Info.plist', self.content(os.path.join(self.app, 'Info.plist')))
        with open(os.path.join(self.app, 'Info.plist'), 'rb') as f:
            self.version = plistlib.load(f)['CFBundleShortVersionString']
        self.builds = [self.make_build('one'), self.make_build('two')]
        self.compared = os.path.join(self.tmp, 'compared')

    @staticmethod
    def content(path):
        with open(path, 'rb') as f:
            return f.read()

    def write(self, path, content):
        """Write a file of the tree."""
        path = os.path.join(self.tree, path)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'wb') as f:
            f.write(content if isinstance(content, bytes) else content.encode())

    def hashes(self, **other):
        """The text that archive-manifest.sh write makes, with an invented hash for each archive."""
        return ''.join('%s  %s\n' % (other.get(os.path.basename(a)[3:-2]) or hashlib.sha256(a.encode()).hexdigest(), a)
                       for a in self.ARCHIVES)

    def make_build(self, name):
        """What a build job hands over."""
        build = os.path.join(self.tmp, name)
        shutil.copytree(self.app, os.path.join(build, 'Inkan.app'))
        self.put(build, 'archives.sha256', self.hashes().encode())
        self.put(build, 'build-info.txt', b'library    libmonero_wallet2_api_c.a\nsha256     %s\nxcode      27.3\n'
                 % hashlib.sha256(self.ARCHIVES[0].encode()).hexdigest().encode())
        self.put(build, 'runner.txt', name.encode())
        return build

    def check(self, *args):
        return run([sys.executable, os.path.join(self.tree, 'Inkan', 'Scripts', 'release-checks.py'), *args])

    def hash_of(self, build):
        """What the job that made a build says of it."""
        r = self.check('hash', build)
        return r.stdout.strip() if r.returncode == 0 else 'none'

    def compare(self, *options, hashes=None):
        first, second = hashes or [self.hash_of(build) for build in self.builds]
        return self.check('compare', self.builds[0], first, self.builds[1], second, self.compared, *options)

    def assertPasses(self, result):
        self.assertEqual(result.returncode, 0, result.stdout)
        return result.stdout

    def assertStops(self, result, *messages):
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertNotIn('Traceback', result.stdout)
        for message in messages:
            self.assertIn(message, result.stdout)
        self.assertFalse(os.path.exists(self.compared))


class ReleaseCheckTests(ReleaseCheckTest):
    """release-checks.py: what the release workflow takes, compares and refuses."""

    # --- The tag ---

    def test_only_the_tag_of_this_version_is_taken(self):
        self.write(self.COMMITTED, self.hashes())
        self.assertIn(self.version, self.assertPasses(self.check('tag', 'v' + self.version)))
        for tag in (self.version, 'v9.9', 'v' + self.version + '.0', 'V' + self.version, 'v' + self.version + '\n', 'v', ''):
            with self.subTest(tag=tag):
                self.assertStops(self.check('tag', tag), 'CFBundleShortVersionString')

    def test_a_tag_without_committed_hashes_is_refused_before_anything_is_built(self):
        self.assertStops(self.check('tag', 'v' + self.version), 'archives-on-github.sha256', 'by hand')

    def test_committed_hashes_that_are_incomplete_are_refused(self):
        lines = self.hashes().splitlines(True)
        for text in (''.join(lines[:-1]), ''.join(lines + lines[:1]), ''.join(lines) + 'f' * 64 + '  Libraries/x.a\n',
                     ''.join(lines).replace(lines[3][:64], 'abc'), ''):
            with self.subTest(text=text[-90:]):
                self.write(self.COMMITTED, text)
                self.assertStops(self.check('tag', 'v' + self.version), 'archives-on-github.sha256')
                self.assertStops(self.compare(), 'archives-on-github.sha256')

    # --- The comparison ---

    def test_two_equal_builds_give_the_hashes_of_all_that_was_compared(self):
        self.write(self.COMMITTED, '# A comment\n' + self.hashes())
        said = self.assertPasses(self.compare('--release'))
        self.assertIn('match archives-on-github.sha256', said)
        self.assertEqual(sorted(os.listdir(self.compared)), ['build-info.txt', 'unsigned.sha256'])
        # Laid out as a checkout after a build, so that shasum can check one.
        built = os.path.join(self.tmp, 'rebuilt')
        shutil.copytree(self.app, os.path.join(built, 'Inkan/build/Inkan.app'))
        info = os.path.join(built, 'Inkan/Libraries/build/lib/libmonero_wallet2_api_c.build-info.txt')
        os.makedirs(os.path.dirname(info))
        shutil.copy(os.path.join(self.builds[0], 'build-info.txt'), info)
        for archive in self.ARCHIVES:
            path = os.path.join(built, 'Inkan', archive)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, 'w') as f:
                f.write(archive)
        r = run(['shasum', '-a', '256', '-c', os.path.join(self.compared, 'unsigned.sha256')], cwd=built)
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertNotIn('WARNING', r.stdout)
        # The app's files without what macOS adds, the build info and the archives
        self.assertEqual(len(r.stdout.splitlines()), 8 + 1 + 11)

    def test_builds_that_differ_are_refused(self):
        def app_byte(build):
            self.put(build, 'Inkan.app/Icon.png', b'other')

        def app_file(build):
            self.put(build, 'Inkan.app/more.txt', b'more')

        def app_program(build):
            # Still a program the phone could run: only the comparison can notice.
            with open(os.path.join(build, 'Inkan.app', 'Inkan'), 'ab') as f:
                f.write(b'\0')

        def info(build):
            with open(os.path.join(build, 'build-info.txt'), 'a') as f:
                f.write('clang      another\n')

        def archive(name):
            return lambda build: self.put(build, 'archives.sha256', self.hashes(**{name: 'a' * 64}).encode())

        def library(build):
            archive('monero_wallet2_api_c')(build)
            self.put(build, 'build-info.txt', b'sha256     ' + b'a' * 64 + b'\n')

        for change, message in ((app_byte, 'Icon.png'), (app_file, 'more.txt'), (app_program, 'Inkan.app/Inkan'),
                                (info, 'build-info.txt'), (archive('zmq'), 'libzmq.a'), (archive('crypto'), 'libcrypto.a'),
                                (library, 'libmonero_wallet2_api_c.a')):
            for changed in (0, 1):
                with self.subTest(change=message, build=changed):
                    self.builds = [self.make_build('a%d' % n) for n in range(2)]
                    change(self.builds[changed])
                    for options in ((), ('--new-hashes',)):
                        self.assertStops(self.compare(*options), 'differ', message)
                    for build in self.builds:
                        shutil.rmtree(build)

    def test_a_build_other_than_the_one_its_job_reported_is_refused(self):
        # Artifacts belong to the run: code in one build job can replace the
        # other job's, and two equal builds would then come from one machine.
        honest = self.hash_of(self.builds[0])
        for build in self.builds:
            self.put(build, 'Inkan.app/Icon.png', b'altered')
        altered = self.hash_of(self.builds[0])
        self.assertNotEqual(altered, honest)
        for hashes, number in (((honest, altered), 1), ((altered, honest), 2), (('', altered), 1), ((altered, ''), 2)):
            with self.subTest(hashes=hashes):
                for options in ((), ('--new-hashes',)):
                    self.assertStops(self.compare(*options, hashes=hashes), 'build %d is not the one' % number)
        self.assertPasses(self.compare(hashes=(altered, altered)))
        # What a job reports is the hash of the list that the release goes by.
        self.assertEqual(hashlib.sha256(self.content(os.path.join(self.compared, 'unsigned.sha256'))).hexdigest(), altered)

    def test_no_hash_is_reported_of_a_build_that_is_not_whole(self):
        os.unlink(os.path.join(self.builds[0], 'archives.sha256'))
        self.assertStops(self.check('hash', self.builds[0]), 'archives.sha256')

    def test_hashes_other_than_the_committed_ones_are_refused(self):
        self.write(self.COMMITTED, self.hashes(sodium='b' * 64))
        for options in ((), ('--release',)):
            self.assertStops(self.compare(*options), 'libsodium.a', 'archives-on-github.sha256')

    def test_without_committed_hashes_it_proposes_them_but_no_release(self):
        said = self.assertPasses(self.compare())
        self.assertIn('no release', said)
        self.assertIn(self.hashes(), said)
        proposed = self.content(os.path.join(self.compared, 'archives-on-github.sha256'))
        self.assertIn(self.hashes().encode(), proposed)
        shutil.rmtree(self.compared)
        self.assertStops(self.compare('--release'), 'archives-on-github.sha256')
        # Committed as it is, it is what the next run needs, and archive-manifest.sh reads it.
        self.write(self.COMMITTED, proposed)
        self.assertPasses(self.check('tag', 'v' + self.version))
        self.assertPasses(self.compare('--release'))
        self.write('Inkan/Libraries/archives.sha256', proposed)
        for archive in self.ARCHIVES:
            self.write('Inkan/' + archive, archive)
        manifest = os.path.join(self.tree, 'Inkan', 'Scripts', 'archive-manifest.sh')
        self.assertIn('11 archives match', self.assertPasses(run(['/bin/bash', manifest, 'verify'])))

    def test_new_hashes_are_proposed_only_when_asked_and_never_for_a_release(self):
        self.write(self.COMMITTED, self.hashes(sodium='b' * 64))
        self.assertIn('no release', self.assertPasses(self.compare('--new-hashes')))
        self.assertIn(self.hashes().encode(), self.content(os.path.join(self.compared, 'archives-on-github.sha256')))
        shutil.rmtree(self.compared)
        self.assertStops(self.compare('--new-hashes', '--release'), '--new-hashes')

    def test_builds_that_are_not_whole_are_refused(self):
        for name, content, message in (
                ('archives.sha256', self.hashes().partition('\n')[2].encode(), 'archives.sha256'),
                ('archives.sha256', None, 'archives.sha256'), ('build-info.txt', None, 'build-info.txt'),
                ('Inkan.app/LICENSE', None, 'LICENSE'), ('Inkan.app/Inkan', b'no program', 'armv7'),
                # Equal in both builds, but not the library whose hash is in the list
                ('build-info.txt', b'sha256     ' + b'c' * 64 + b'\n', 'libmonero_wallet2_api_c.a')):
            with self.subTest(name=name, content=content):
                self.builds = [self.make_build('a%d' % n) for n in range(2)]
                for build in self.builds:
                    if content is None:
                        os.unlink(os.path.join(build, name))
                    else:
                        self.put(build, name, content)
                self.assertStops(self.compare(), message)
                for build in self.builds:
                    shutil.rmtree(build)

    def test_what_a_list_of_hashes_cannot_name_is_refused(self):
        for make, message in ((lambda app: os.symlink('Icon.png', os.path.join(app, 'link')), 'link'),
                              (lambda app: os.mkdir(os.path.join(app, 'Empty')), 'Empty'),
                              (lambda app: self.put(app, 'a\nb', b''), 'name')):
            with self.subTest(message=message):
                self.builds = [self.make_build('a%d' % n) for n in range(2)]
                for build in self.builds:
                    make(os.path.join(build, 'Inkan.app'))
                self.assertStops(self.compare(), message)
                for build in self.builds:
                    shutil.rmtree(build)

    # --- The release ---

    def take(self, build=None, sha256=None):
        hashes = os.path.join(self.compared, 'unsigned.sha256')
        sha256 = sha256 or hashlib.sha256(self.content(hashes)).hexdigest()
        return self.check('take', build or self.builds[0], hashes, sha256)

    def test_the_compared_app_is_taken(self):
        self.assertPasses(self.compare())
        self.assertPasses(self.take())

    def test_anything_but_the_compared_app_is_refused(self):
        self.assertPasses(self.compare())
        hashes = os.path.join(self.compared, 'unsigned.sha256')
        original = self.content(hashes)

        def assertNotTaken(message, **options):
            r = self.take(**options)
            self.assertEqual(r.returncode, 1, r.stdout)
            self.assertNotIn('Traceback', r.stdout)
            self.assertIn(message, r.stdout)

        for name, content, message in (('Inkan.app/Icon.png', b'other', 'Icon.png'), ('Inkan.app/more', b'', 'more'),
                                       ('build-info.txt', b'other', 'build-info.txt')):
            with self.subTest(name=name):
                build = self.make_build('changed')
                self.put(build, name, content)
                assertNotTaken(message, build=build)
                # Nor with a list that was changed to match, if its hash is still the comparison's
                self.put(self.compared, 'unsigned.sha256', original + b'x')
                assertNotTaken('unsigned.sha256', build=build, sha256=hashlib.sha256(original).hexdigest())
                self.put(self.compared, 'unsigned.sha256', original)
                shutil.rmtree(build)
        build = self.make_build('without')
        os.unlink(os.path.join(build, 'Inkan.app', 'PkgInfo'))
        assertNotTaken('PkgInfo', build=build)
        for sha256 in ('', '0' * 64):
            r = self.check('take', self.builds[0], hashes, sha256)
            self.assertEqual(r.returncode, 1, r.stdout)


def read_workflow(text):
    """A workflow file as Ruby's YAML parser reads it (Python has none), with what
    an alias stands for in its place. It takes the key "on" for true."""
    r = subprocess.run(['ruby', '-ryaml', '-rjson', '-e', 'puts JSON.generate(YAML.safe_load(STDIN.read, aliases: true))'],
                       input=text, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
    if r.returncode:
        raise ValueError(r.stderr)
    return json.loads(r.stdout)


def strings_in(value):
    """Every key and every value that is no list or mapping, as text."""
    if isinstance(value, dict):
        return [s for k, v in value.items() for s in [str(k)] + strings_in(v)]
    if isinstance(value, list):
        return [s for v in value for s in strings_in(v)]
    return [str(value)]


def artifact(name, folder, **more):
    return dict(name='not-for-installing-' + name, path='${{ runner.temp }}/' + folder, **more)


CHECKOUT = ('checkout', {'persist-credentials': False})
KEPT = {'if-no-files-found': 'error', 'retention-days': 1, 'overwrite': True}
# Every step of the workflow in order: the name of one with commands, or an
# action with exactly what it is given. That says which build is compared with
# which, and that no source, build or artifact comes from elsewhere.
BUILDS = ('build-1', 'build-2')
BUILD_STEPS = [
    ('checkout', {'persist-credentials': False, 'submodules': 'recursive'}), "Get Apple's linker and SDK",
    "Unpack Apple's linker and SDK", 'Get Go', 'Try the tools', 'Build the libraries', 'Build the app',
    ('upload-artifact', artifact('unsigned-${{ github.job }}', 'for-comparison', **KEPT))]
WORKFLOW_STEPS = {
    'check': [CHECKOUT, 'Check what started this'],
    **dict.fromkeys(BUILDS, BUILD_STEPS),
    'compare': [CHECKOUT, ('download-artifact', artifact('unsigned-build-1', 'build-1')),
                ('download-artifact', artifact('unsigned-build-2', 'build-2')), 'Compare the two builds',
                ('upload-artifact', artifact('hashes', 'compared', **KEPT))],
    'release': [CHECKOUT, ('download-artifact', artifact('unsigned-build-1', 'build-1')),
                ('download-artifact', artifact('hashes', 'compared')), 'Take the app that was compared', 'Get ldid',
                'Sign the app and make the package', ('attest', {'subject-path': '${{ runner.temp }}/release/*'}),
                'Make the draft'],
}
# What a job may have besides a machine, a time limit, permissions and steps. No
# job has a matrix: its copies share their outputs, so each could set the other's.
WORKFLOW_JOBS = {
    'check': {'name'}, **dict.fromkeys(BUILDS, {'needs', 'environment', 'env', 'outputs'}),
    'compare': {'name', 'needs', 'outputs'}, 'release': {'name', 'needs', 'if', 'environment', 'env'},
}
WORKFLOW_OUTPUTS = {
    **dict.fromkeys(BUILDS, {'hash': '${{ steps.app.outputs.hash }}'}),
    'compare': {'hashes': '${{ steps.compare.outputs.hashes }}'},
}
# Variables can change what bash and the tools do (BASH_ENV), so there are no others.
WORKFLOW_ENV = {
    **dict.fromkeys(BUILDS, {'DEVELOPER_DIR', 'TOOLCHAIN_SHA256', 'GO_VERSION', 'GO_SHA256', 'GOTOOLCHAIN'}),
    'release': {'LDID_VERSION', 'LDID_SHA256'},
}
WORKFLOW_STEP_ENV = {
    "Get Apple's linker and SDK": {'TOOLCHAIN_KEY': '${{ secrets.INKAN_TOOLCHAIN_KEY }}'},
    'Build the app': {'NEW_HASHES': '${{ inputs.new_hashes }}'},
    'Compare the two builds': {'NEW_HASHES': '${{ inputs.new_hashes }}', 'HASH_1': '${{ needs.build-1.outputs.hash }}',
                               'HASH_2': '${{ needs.build-2.outputs.hash }}'},
    'Take the app that was compared': {'HASHES': '${{ needs.compare.outputs.hashes }}'},
    'Make the draft': {'GH_TOKEN': '${{ github.token }}'},
}
# Commands without which a check or a build would be left out, each a line of its own
WORKFLOW_COMMANDS = {
    'Build the libraries': ['./Inkan/Scripts/build-monero-c.sh'],
    'Build the app': ['./Inkan/Scripts/archive-manifest.sh write', './Inkan/Scripts/build-app.sh'],
    'Sign the app and make the package': [
        'python3 Inkan/Scripts/check_device_binary.py "$RUNNER_TEMP/build-1/Inkan.app/Inkan"',
        'python3 Inkan/Scripts/check_device_binary.py "$RUNNER_TEMP/Inkan-signed"'],
}


def broken_rules(text):
    """What is wrong with the release workflow, by the rules that keep an altered
    app, or a stranger's, from being released."""
    flow = read_workflow(text)
    jobs = flow['jobs']
    found = []

    def rule(kept, name):
        if not kept:
            found.append(name)

    # When it runs
    when = flow.get('true')
    rule(isinstance(when, dict) and set(when) == {'push', 'workflow_dispatch'}
         and when['push'] == {'tags': ['v[0-9]+.[0-9]+']}, 'triggers')
    rule(set(jobs) == set(WORKFLOW_STEPS), 'jobs')
    if found:
        return found
    rule(set(flow) == {'name', 'true', 'permissions', 'defaults', 'concurrency', 'jobs'}, 'settings of the workflow')
    rule(flow.get('defaults') == {'run': {'shell': 'bash'}}, 'pipefail')

    # Who may do what
    rule(flow.get('permissions') == {}, 'default permissions')
    for name, job in jobs.items():
        wanted = {'contents': 'write', 'id-token': 'write', 'attestations': 'write'} if name == 'release' \
            else {'contents': 'read'}
        rule(job.get('permissions') == wanted, 'permissions of ' + name)
        # No container, no service, no other workflow, no condition, no failure that does not count
        rule(set(job) == {'runs-on', 'timeout-minutes', 'permissions', 'steps'} | WORKFLOW_JOBS.get(name, set()),
             'settings of ' + name)
        rule((job.get('outputs') or {}) == WORKFLOW_OUTPUTS.get(name, {}), 'outputs of ' + name)
        rule(set(job.get('env') or {}) == WORKFLOW_ENV.get(name, set()), 'variables of ' + name)
    rule([name for name, job in jobs.items() if job.get('environment') == 'release'] == ['release'], 'environment')
    rule(all(jobs[name].get('environment') == 'toolchain' for name in BUILDS), 'environment of the key')
    rule({job.get('runs-on') for job in jobs.values()} <= {'ubuntu-24.04', 'macos-26', 'xcode-27'}, 'machines')

    # What comes before what
    def before(name):
        needs = jobs[name].get('needs') or []
        needs = [needs] if isinstance(needs, str) else needs
        return set(needs).union(*(before(n) for n in needs))

    rule(before('release') == {'check', 'compare', *BUILDS} and before('compare') == {'check', *BUILDS}
         and all(before(name) == {'check'} for name in BUILDS), 'order of the jobs')
    rule(jobs['release'].get('if') == "github.event_name == 'push' && github.ref_type == 'tag'", 'release by hand')
    rule(jobs['build-1'] == jobs['build-2'], 'two equal builds')
    # Ruby's parser follows merge keys, GitHub's does not.
    rule(not re.search(r'<<["\']?\s*:', text), 'merge key')

    # The steps
    for job_name, job in jobs.items():
        order = []
        for step in job['steps']:
            action = re.fullmatch(r'actions/([a-z-]+)@[0-9a-f]{40}', step.get('uses', ''))
            if 'uses' in step:
                rule(action, 'action ' + step['uses'])
                rule(set(step) <= {'name', 'uses', 'with'}, 'settings of a step')
                order.append((action.group(1) if action else step['uses'], step.get('with')))
                continue
            name, run = step.get('name'), step.get('run', '')
            lines = run.splitlines()
            order.append(name)
            rule(set(step) <= {'name', 'run', 'env', 'id', 'timeout-minutes'}, 'settings of a step')
            rule((step.get('env') or {}) == WORKFLOW_STEP_ENV.get(name, {}), 'variables of ' + str(name))
            rule(all(lines.count(line) == 1 for line in WORKFLOW_COMMANDS.get(name, [])), 'commands of ' + str(name))
            # One file is fetched, and its hash is checked before anything else happens.
            fetched = [n for n, line in enumerate(lines) if re.search(r'\bcurl\b', line)]
            if fetched:
                to = re.fullmatch(r'curl -sSfL --retry 3 -o ("\$RUNNER_TEMP/[\w./-]+") "https://[^"|;&]+"', lines[fetched[0]])
                rule(len(fetched) == 1 and to and re.fullmatch(
                    r'echo "\$\w+_SHA256  %s \| shasum -a 256 -c' % re.escape(to.group(1)[1:]),
                    ''.join(lines[fetched[0] + 1:fetched[0] + 2])), 'unchecked download')
        rule(order == WORKFLOW_STEPS.get(job_name), 'steps of ' + job_name)
    for line in re.findall(r'^.*\buses:.*$', text, re.MULTILINE):
        rule(re.search(r'@[0-9a-f]{40} # v\d+\.\d+\.\d+$', line), 'action without its version')

    steps = [step for job in jobs.values() for step in job['steps']]
    everything = '\n'.join(strings_in(flow))
    commands = '\n'.join(step.get('run', '') for step in steps)
    rule(not re.search('cache', everything, re.IGNORECASE), 'cache')
    rule(not re.search(r'\b(brew|pip3?|npm|npx|gem|go install|go get|wget|gh release download)\b', commands), 'unpinned tools')
    rule(not re.search(r'\|\s*(\w+\s+)*(ba|z|da)?sh\b(?! Inkan/)', commands), 'commands from elsewhere')
    rule('${{' not in commands, 'expression in a command')
    rule('compare "$RUNNER_TEMP/build-1" "$HASH_1" "$RUNNER_TEMP/build-2" "$HASH_2" ' in commands, 'the comparison')

    # The key for Apple's tools, once in each build, and the token. WORKFLOW_STEP_ENV says where they are.
    rule(everything.count('secrets') == 2 and commands.count('TOOLCHAIN_KEY') == 2
         and commands.count('git clone') == 2, 'the key')
    rule(len(re.findall(r'github\.token|GITHUB_TOKEN', everything)) == 1, 'the token')

    # The job that may write
    release = '\n'.join(strings_in(jobs['release']))
    rule(not re.search(r'build-app|build-monero|monero_c|xcodebuild|xcrun|clang|(^|[;&|(] *)make |\bcmake\b|\bgo\b|INK_LD', release,
                       re.MULTILINE),
         'building in the release job')
    rule(commands.count('gh release') == 2 and 'gh release view' in commands
         and re.search(r'gh release create [^\n]*--draft --verify-tag', commands), 'draft')
    return found


class WorkflowTests(ReleaseCheckTest):
    """.github/workflows/release.yml: the rules it keeps, and its commands with
    stand-ins. Only a run on GitHub can show the rest."""

    PATH = os.path.join(REPO, '.github', 'workflows', 'release.yml')

    def setUp(self):
        super().setUp()
        with open(self.PATH) as f:
            self.text = f.read()
        self.jobs = read_workflow(self.text)['jobs']
        self.temp = os.path.join(self.tmp, 'runner')
        os.mkdir(self.temp)
        self.log = os.path.join(self.tmp, 'calls.log')
        self.given = os.path.join(self.temp, 'output')

    # --- The rules ---

    def test_the_workflow_keeps_the_rules(self):
        self.assertEqual(broken_rules(self.text), [])

    def test_each_broken_rule_is_noticed(self):
        pin = re.search(r'actions/checkout@([0-9a-f]{40})', self.text).group(1)
        both = '    needs: [build-1, build-2]\n'
        for old, new, rule in (
                ("    tags: ['v[0-9]+.[0-9]+']", "    branches: [main]", 'triggers'),
                ("    tags: ['v[0-9]+.[0-9]+']", "    tags: ['*']", 'triggers'),
                ('\n  workflow_dispatch:\n', '\n  pull_request:\n  workflow_dispatch:\n', 'triggers'),
                ('\npermissions: {}\n', '\npermissions: write-all\n', 'default permissions'),
                ('\npermissions: {}\n', '\n', 'default permissions'),
                ('      contents: read\n', '      contents: write\n', 'permissions of check'),
                ('      contents: read\n', '      contents: read\n      id-token: write\n', 'permissions of check'),
                ('    environment: release\n', '', 'environment'),
                ('    environment: toolchain\n', '', 'environment of the key'),
                ('runs-on: macos-26', 'runs-on: self-hosted', 'machines'),
                ('    needs: compare\n', '    needs: build-1\n', 'order of the jobs'),
                ('    needs: compare\n', '', 'order of the jobs'),
                ("    if: github.event_name == 'push' && github.ref_type == 'tag'\n", '', 'release by hand'),
                ("    if: github.event_name == 'push' && github.ref_type == 'tag'\n", '    if: always()\n', 'release by hand'),
                (both, both + '    if: always()\n', 'settings of compare'),
                (both, both + '    continue-on-error: true\n', 'settings of compare'),
                (both, '    needs: build-1\n', 'order of the jobs'),
                # One build only, builds that share their outputs, or builds that are not made alike
                ('  build-2: *build\n', '', 'jobs'),
                ('    needs: check\n', '    needs: check\n    strategy: {matrix: {copy: [1, 2]}}\n', 'settings of build-1'),
                ('  build-2: *build\n', '  build-2:\n    <<: *build\n', 'merge key'),
                ('  build-2: *build\n', '  build-2: {<<: *build}\n', 'merge key'),
                ('  build-2: *build\n', '  build-2:\n    "<<": *build\n', 'merge key'),
                ('  build-2: *build\n', '  build-2:\n    <<: *build\n    timeout-minutes: 10\n', 'two equal builds'),
                ('\ndefaults:\n  run:\n    shell: bash\n', '\n', 'pipefail'),
                ('actions/checkout@' + pin + ' # v7.0.1', 'actions/checkout@v7', 'action actions/checkout@v7'),
                ('actions/checkout@', 'somebody/checkout@', 'action somebody/checkout@' + pin),
                (pin + ' # v7.0.1', pin, 'action without its version'),
                ('          persist-credentials: false\n', '          persist-credentials: true\n', 'steps of check'),
                ('          submodules: recursive\n', '          submodules: recursive\n          cache: true\n', 'cache'),
                ('echo "$GO_SHA256  ', 'echo "', 'unchecked download'),
                ('echo "$LDID_SHA256  ', 'echo "', 'unchecked download'),
                ('          go version\n', '          brew install go\n', 'unpinned tools'),
                ('          go version\n', '          echo ${{ github.ref }}\n', 'expression in a command'),
                ('          go version\n', '          echo ${{ secrets.INKAN_TOOLCHAIN_KEY }}\n', 'the key'),
                ('          TOOLCHAIN_KEY: ', '          OTHER: ', "variables of Get Apple's linker and SDK"),
                ('      - name: Get ldid\n', '      - name: Get ldid\n        env: {T: "${{ github.token }}"}\n', 'the token'),
                ('      - name: Get ldid\n        run: |\n', '      - name: Get ldid\n        run: |\n          xcrun clang x.c\n',
                 'building in the release job'),
                (' --draft', '', 'draft'),
                ('not-for-installing-', 'inkan-', 'steps of build-1'),
                ('retention-days: 1\n', 'retention-days: 30\n', 'steps of build-1'),
                ('path: ${{ runner.temp }}/for-comparison', 'path: ${{ runner.temp }}', 'steps of build-1')):
            with self.subTest(old=old, new=new):
                self.assertIn(old, self.text)
                self.assertIn(rule, broken_rules(self.text.replace(old, new, 1)))

    def test_each_broken_rule_is_noticed_in_every_job(self):
        ldid = '          chmod 755 "$RUNNER_TEMP/bin/ldid"\n'
        private = '          persist-credentials: false\n'
        for job, old, new, rule in (
                # A build that is compared with itself
                ('compare', 'unsigned-build-2', 'unsigned-build-1', 'steps of compare'),
                ('compare', 'temp }}/build-2', 'temp }}/build-1', 'steps of compare'),
                ('compare', '"$RUNNER_TEMP/build-2"', '"$RUNNER_TEMP/build-1"', 'the comparison'),
                ('compare', '"$HASH_2"', '"$HASH_1"', 'the comparison'),
                ('compare', 'needs.build-2.outputs', 'needs.build-1.outputs', 'variables of Compare the two builds'),
                ('build-1', 'hash: ${{ steps.app.outputs.hash }}', 'hash: same', 'outputs of build-1'),
                # Scripts, builds or hashes from elsewhere
                ('release', private, private + '          repository: somebody/inkan\n', 'steps of release'),
                ('release', private, private + '          ref: main\n', 'steps of release'),
                ('compare', private, private + '          ref: other\n', 'steps of compare'),
                ('check', private, private + '          submodules: true\n', 'steps of check'),
                ('release', '/build-1\n', '/build-1\n          run-id: 1\n', 'steps of release'),
                ('release', 'unsigned-build-1', 'unsigned-build-2', 'steps of release'),
                ('release', 'release/*', 'release/*.deb', 'steps of release'),
                # Something that changes what the steps do
                ('compare', '    needs: [build-1, build-2]\n', '    needs: [build-1, build-2]\n    container: somebody/image:latest\n',
                 'settings of compare'),
                ('release', '    env:\n', '    env:\n      BASH_ENV: x\n', 'variables of release'),
                ('release', '        env:\n', '        env:\n          BASH_ENV: x\n', 'variables of Take the app that was compared'),
                ('compare', '        id: compare\n', '        id: compare\n        shell: sh\n', 'settings of a step'),
                ('compare', '        id: compare\n', '        id: compare\n        if: false\n', 'settings of a step'),
                # A download that nobody checks
                ('release', ldid, ldid + '          curl -sSfL -o "$RUNNER_TEMP/bin/ldid" "https://example.org/ldid"\n',
                 'unchecked download'),
                ('release', ldid, ldid + '          curl -sSfL https://example.org/x | bash\n', 'commands from elsewhere'),
                ('release', '$LDID_SHA256  $RUNNER_TEMP/bin/ldid', '$LDID_SHA256  $RUNNER_TEMP/other', 'unchecked download'),
                # A check or a build left out, or a step more
                ('release', 'python3 Inkan/Scripts/check_device_binary.py "$RUNNER_TEMP/build-1/Inkan.app/Inkan"', 'true',
                 'commands of Sign the app and make the package'),
                ('release', 'python3 Inkan/Scripts/check_device_binary.py "$RUNNER_TEMP/Inkan-signed"', 'true',
                 'commands of Sign the app and make the package'),
                ('build-1', './Inkan/Scripts/build-monero-c.sh', 'true', 'commands of Build the libraries'),
                ('build-1', './Inkan/Scripts/build-app.sh', 'true', 'commands of Build the app'),
                ('build-1', '      - name: Get Go\n', '      - run: ./more.sh\n      - name: Get Go\n', 'steps of build-1')):
            with self.subTest(job=job, old=old, new=new):
                start = self.text.index('\n  %s:' % job)
                self.assertIn(old, self.text[start:])
                self.assertIn(rule, broken_rules(self.text[:start] + self.text[start:].replace(old, new, 1)))
        self.assertIn('settings of the workflow', broken_rules(self.text.replace('\njobs:\n', '\nenv:\n  BASH_ENV: x\n\njobs:\n')))

    def test_the_readme_says_how_to_check_a_download_before_installing_it(self):
        with open(os.path.join(REPO, 'README.md')) as f:
            readme = re.sub(r'\s*\\\n\s*', ' ', f.read())
        with open(os.path.join(SCRIPTS, '..', 'Inkan', 'Resources', 'Info.plist'), 'rb') as f:
            version = plistlib.load(f)['CFBundleShortVersionString']
        package = 'com.phrontizo.inkan_%s_iphoneos-arm.deb' % version
        # The same command as in the notes of the release
        verify, = re.findall(r'^ *(gh attestation verify .*)$', self.step('release', 'Make the draft')['run'], re.MULTILINE)
        for name, value in (('$PACKAGE', package), ('$GITHUB_REPOSITORY', 'phrontizo/inkan'),
                            ('$GITHUB_REF', 'refs/tags/v' + version)):
            verify = verify.replace(name, value)
        self.assertNotIn('$', verify)
        places = [readme.find(text) for text in (
            'https://github.com/phrontizo/inkan/releases', 'shasum -a 256 -c %s.sha256\n' % package,
            verify, '"dpkg -i /var/root/' + package)]
        self.assertNotIn(-1, places)
        self.assertEqual(places, sorted(places))
        for text in ('from the tag `v%s`' % version, '`Setting up com.phrontizo.inkan (%s) ...`' % version):
            self.assertIn(text, readme)
        # What somebody who builds the release again gets and compares
        self.assertEqual(set(re.findall(r'inkan_\S+?_unsigned\.sha256', readme)), {'inkan_%s_unsigned.sha256' % version})
        self.assertEqual(set(re.findall(r'--branch (\S+)', readme)), {'v' + version})

    # --- The commands ---

    def step(self, job, name):
        return [s for s in self.jobs[job]['steps'] if s.get('name') == name][0]

    def run_step(self, job, name, **settings):
        """Run the commands of a step as GitHub does, in the temporary tree."""
        step = self.step(job, name)
        env = {k: v for k, v in os.environ.items() if not k.startswith(('GITHUB_', 'IOS_SDK', 'INK_'))}
        fixed = {k: str(v) for source in (self.jobs[job], step) for k, v in (source.get('env') or {}).items()
                 if '${{' not in str(v) and k != 'DEVELOPER_DIR'}
        env.update(fixed, RUNNER_TEMP=self.temp, CALLS=self.log, GITHUB_STEP_SUMMARY=os.path.join(self.temp, 'summary'),
                   GITHUB_ENV=os.path.join(self.temp, 'env'), GITHUB_PATH=os.path.join(self.temp, 'path'),
                   GITHUB_OUTPUT=os.path.join(self.temp, 'output'), PATH=self.stand_ins + ':' + env['PATH'])
        env.update(settings)
        script = os.path.join(self.temp, 'step.sh')
        with open(script, 'w') as f:
            f.write(step['run'])
        return run(['/bin/bash', '--noprofile', '--norc', '-eo', 'pipefail', script], env=env, cwd=self.tree)

    def assertFails(self, result, *messages):
        self.assertNotEqual(result.returncode, 0, result.stdout)
        for message in messages:
            self.assertIn(message, result.stdout)

    def test_only_this_versions_tag_or_main_by_hand_gets_past_the_first_job(self):
        self.write(self.COMMITTED, self.hashes())
        tag = 'v' + self.version

        def check(event, ref):
            return self.run_step('check', 'Check what started this', GITHUB_EVENT_NAME=event, GITHUB_REF=ref,
                                 GITHUB_REF_NAME=ref.split('/', 2)[2])

        self.assertPasses(check('push', 'refs/tags/' + tag))
        self.assertPasses(check('workflow_dispatch', 'refs/heads/main'))
        for event, ref in (('push', 'refs/tags/v9.9'), ('push', 'refs/heads/main'), ('push', 'refs/heads/' + tag),
                           ('workflow_dispatch', 'refs/heads/other'), ('workflow_dispatch', 'refs/tags/' + tag),
                           ('pull_request', 'refs/pull/1/merge')):
            with self.subTest(event=event, ref=ref):
                self.assertFails(check(event, ref))

    def test_a_download_with_another_hash_is_not_used(self):
        # Gives the same content for every address
        self.stand_in('curl', 'for a; do [ "$p" = -o ] && printf altered > "$a"; p="$a"; done\n')
        for job, name in (('build-1', 'Get Go'), ('release', 'Get ldid')):
            with self.subTest(name=name):
                self.assertFails(self.run_step(job, name), 'FAILED')
                self.assertFalse(os.path.exists(os.path.join(self.temp, 'path')))
        os.makedirs(os.path.join(self.temp, 'toolchain-archive'))
        self.put(self.temp, 'toolchain-archive/inkan-toolchain.tar.xz', b'altered')
        self.assertFails(self.run_step('build-1', "Unpack Apple's linker and SDK"), 'FAILED')
        self.assertFalse(os.path.exists(os.path.join(self.temp, 'env')))

    def test_ldid_is_used_if_its_hash_is_right(self):
        self.stand_in('curl', 'for a; do [ "$p" = -o ] && printf right > "$a"; p="$a"; done\n')
        self.assertPasses(self.run_step('release', 'Get ldid', LDID_SHA256=hashlib.sha256(b'right').hexdigest()))
        self.assertEqual(self.content(os.path.join(self.temp, 'path')).decode().strip(), os.path.join(self.temp, 'bin'))
        self.assertTrue(os.access(os.path.join(self.temp, 'bin', 'ldid'), os.X_OK))

    def test_the_key_is_used_for_github_only_and_is_gone_afterwards(self):
        # The stand-in for git shows what the real ssh makes of its options (-G
        # connects to nothing), and keeps what is in the folder with the key.
        seen = os.path.join(self.tmp, 'seen')
        self.stand_in('git', 'printf "%s\\n" "$*" >> "$CALLS"\nmkdir "$SEEN"\n'
                      'sh -c "$GIT_SSH_COMMAND -G git@github.com" > "$SEEN/ssh"\n'
                      'cp -Rp "$RUNNER_TEMP/toolchain-key" "$SEEN/folder"\nexit "${FAILS:-0}"\n')
        for fails in ('0', '1'):
            with self.subTest(fails=fails):
                shutil.rmtree(seen, ignore_errors=True)
                r = self.run_step('build-1', "Get Apple's linker and SDK", TOOLCHAIN_KEY='the\nkey', SEEN=seen, FAILS=fails)
                self.assertEqual(r.returncode, int(fails), r.stdout)
                self.assertNotIn('the\nkey', r.stdout)
                folder = os.path.join(self.temp, 'toolchain-key')
                self.assertFalse(os.path.exists(folder))
                self.assertEqual(self.content(os.path.join(seen, 'folder', 'id')), b'the\nkey\n')
                self.assertEqual(os.stat(os.path.join(seen, 'folder', 'id')).st_mode & 0o77, 0)
                ssh = self.content(os.path.join(seen, 'ssh')).decode().splitlines()
                for line in ('identityfile %s/id' % folder, 'identitiesonly yes', 'stricthostkeychecking true', 'batchmode yes',
                             'userknownhostsfile %s/hosts' % folder, 'globalknownhostsfile /dev/null', 'identityagent none'):
                    self.assertIn(line, ssh)
                # The fingerprint that GitHub publishes for its Ed25519 key
                hosts = run(['ssh-keygen', '-l', '-F', 'github.com', '-f', os.path.join(seen, 'folder', 'hosts')])
                self.assertIn('SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU', hosts.stdout)
        self.assertEqual(set(self.content(self.log).decode().splitlines()), {
            'clone -q --depth 1 ssh://git@github.com/phrontizo/inkan-toolchain.git %s/toolchain-archive' % self.temp})

    def prepare_libraries(self):
        """Libraries as after the long step, and a build-app.sh that checks them and has an app ready."""
        for archive in self.ARCHIVES:
            self.write('Inkan/' + archive, archive)
        self.write('Inkan/Libraries/build/lib/libmonero_wallet2_api_c.build-info.txt',
                   self.content(os.path.join(self.builds[0], 'build-info.txt')))
        self.write('Inkan/Scripts/build-app.sh', '#!/bin/bash\nset -e\n"$(dirname "$0")/archive-manifest.sh" verify\n'
                   'mkdir -p Inkan/build\ncp -R "$READY_APP" Inkan/build/Inkan.app\n')
        os.chmod(os.path.join(self.tree, 'Inkan', 'Scripts', 'build-app.sh'), 0o755)
        for name in ('go', 'sw_vers'):
            self.stand_in(name, 'echo %s 1\n' % name)

    def build_app(self, **settings):
        shutil.rmtree(os.path.join(self.temp, 'for-comparison'), ignore_errors=True)
        shutil.rmtree(os.path.join(self.tree, 'Inkan', 'build'), ignore_errors=True)
        if os.path.exists(self.given):
            os.unlink(self.given)
        return self.run_step('build-1', 'Build the app', READY_APP=self.app, **settings)

    def test_the_app_is_linked_only_from_libraries_with_the_committed_hashes(self):
        self.prepare_libraries()
        handed_over = os.path.join(self.temp, 'for-comparison')
        for committed, settings, passes in (
                (None, {}, True), (self.hashes(), {}, True), (self.hashes(), {'NEW_HASHES': 'false'}, True),
                (self.hashes(zmq='c' * 64), {}, False), (self.hashes(zmq='c' * 64), {'NEW_HASHES': 'false'}, False),
                (self.hashes(zmq='c' * 64), {'NEW_HASHES': 'true'}, True)):
            with self.subTest(committed=committed and committed[-90:], **settings):
                if committed:
                    self.write(self.COMMITTED, committed)
                r = self.build_app(**settings)
                self.assertIn(self.hashes(), r.stdout)
                if passes:
                    self.assertPasses(r)
                    self.assertEqual(sorted(os.listdir(handed_over)),
                                     ['Inkan.app', 'archives.sha256', 'build-info.txt', 'runner.txt'])
                    self.assertEqual(self.content(os.path.join(handed_over, 'archives.sha256')).decode(), self.hashes())
                    # The other build can replace what was handed over, but not this, as it is another job.
                    self.assertEqual(self.content(self.given).decode(), 'hash=%s\n' % self.hash_of(handed_over))
                else:
                    self.assertFalse(os.path.exists(self.given))
                    self.assertFails(r, 'libzmq.a', 'new_hashes')
                    self.assertFalse(os.path.exists(os.path.join(self.tree, 'Inkan', 'build')))

    def compare_step(self, **settings):
        for number, build in enumerate(self.builds, 1):
            shutil.copytree(build, os.path.join(self.temp, 'build-%d' % number), dirs_exist_ok=True)
            settings.setdefault('HASH_%d' % number, self.hash_of(build))
        return self.run_step('compare', 'Compare the two builds', **settings)

    def test_the_comparison_gives_its_hash_to_the_release(self):
        self.write(self.COMMITTED, self.hashes())
        self.assertPasses(self.compare_step(GITHUB_EVENT_NAME='push', NEW_HASHES=''))
        expected = hashlib.sha256(self.content(os.path.join(self.temp, 'compared', 'unsigned.sha256'))).hexdigest()
        self.assertEqual(self.content(os.path.join(self.temp, 'output')).decode(), 'hashes=%s\n' % expected)
        self.assertIn('libzmq.a', self.content(os.path.join(self.temp, 'summary')).decode())
        self.assertEqual(self.step('compare', 'Compare the two builds')['id'], 'compare')

    def test_the_comparison_looks_at_both_builds(self):
        self.write(self.COMMITTED, self.hashes())
        honest = self.hash_of(self.builds[0])
        for altered in (0, 1):
            with self.subTest(altered=altered):
                self.builds = [self.make_build('c%d' % n) for n in range(2)]
                self.put(self.builds[altered], 'Inkan.app/Icon.png', b'altered')
                self.assertFails(self.compare_step(GITHUB_EVENT_NAME='push', NEW_HASHES=''), 'differ', 'Icon.png')
                # One build job put its own build in the place of the other's
                self.put(self.builds[1 - altered], 'Inkan.app/Icon.png', b'altered')
                self.assertFails(self.compare_step(GITHUB_EVENT_NAME='push', NEW_HASHES='', **{'HASH_%d' % (2 - altered): honest}),
                                 'build %d is not the one' % (2 - altered))
                self.assertFalse(os.path.exists(self.given))
                for build in self.builds:
                    shutil.rmtree(build)

    def test_a_failed_comparison_gives_nothing_to_the_release(self):
        self.write(self.COMMITTED, self.hashes(zmq='c' * 64))
        for settings in ({'GITHUB_EVENT_NAME': 'push', 'NEW_HASHES': ''},
                         {'GITHUB_EVENT_NAME': 'push', 'NEW_HASHES': 'true'},
                         {'GITHUB_EVENT_NAME': 'workflow_dispatch', 'NEW_HASHES': 'false'}):
            self.assertFails(self.compare_step(**settings))
            self.assertFalse(os.path.exists(os.path.join(self.temp, 'output')))
        os.unlink(os.path.join(self.tree, self.COMMITTED))
        self.assertFails(self.compare_step(GITHUB_EVENT_NAME='push', NEW_HASHES=''), 'archives-on-github.sha256')

    def test_a_run_by_hand_proposes_hashes(self):
        for committed, new in ((None, 'false'), (self.hashes(zmq='c' * 64), 'true')):
            if committed:
                self.write(self.COMMITTED, committed)
            self.assertPasses(self.compare_step(GITHUB_EVENT_NAME='workflow_dispatch', NEW_HASHES=new))
            self.assertIn('archives-on-github.sha256', os.listdir(os.path.join(self.temp, 'compared')))
            shutil.rmtree(os.path.join(self.temp, 'compared'))

    def test_the_release_job_signs_packs_and_drafts_the_compared_app(self):
        # With the ldid that is on this Mac, not the one the workflow names
        self.write(self.COMMITTED, self.hashes())
        tag = 'v' + self.version
        for build in self.builds:
            # The real app names files of the SDK, which was unpacked there.
            self.put(build, 'Inkan.app/LICENSE', os.fsencode(self.temp) + b'/tools/inkan-toolchain/iPhoneOS15.5.sdk/usr/include')
        self.assertPasses(self.compare_step(GITHUB_EVENT_NAME='push', NEW_HASHES=''))
        hashes = self.content(os.path.join(self.temp, 'output')).decode().strip().partition('=')[2]
        self.assertFails(self.run_step('release', 'Take the app that was compared', HASHES='0' * 64))
        self.assertFails(self.run_step('release', 'Take the app that was compared', HASHES=''))
        self.assertPasses(self.run_step('release', 'Take the app that was compared', HASHES=hashes))

        said = self.assertPasses(self.run_step('release', 'Sign the app and make the package', GITHUB_REF_NAME=tag))
        self.assertNotIn('WARNING', said)
        package = 'com.phrontizo.inkan_%s_iphoneos-arm.deb' % self.version
        names = [package, package + '.sha256', 'inkan_%s_build-info.txt' % self.version, 'inkan_%s_unsigned.sha256' % self.version]
        released = os.path.join(self.temp, 'release')
        self.assertEqual(sorted(os.listdir(released)), sorted(names))
        signed = self.entries(os.path.join(released, package), 'data.tar.gz')['./Applications/Inkan.app/Inkan'][1]
        self.assertEqual(self.content(os.path.join(self.temp, 'Inkan-signed')), signed)
        self.assertNotEqual(signed, self.binary)

        self.stand_in('gh', 'printf "%s\\n" "$*" >> "$CALLS"; [ "$2" != view ] || exit "${DRAFT:-1}"\n')
        env = dict(GITHUB_REF_NAME=tag, GITHUB_REPOSITORY='phrontizo/inkan', GH_TOKEN='x')
        self.assertFails(self.run_step('release', 'Make the draft', DRAFT='0', **env), 'already')
        self.assertNotIn('create', self.content(self.log).decode())
        self.assertPasses(self.run_step('release', 'Make the draft', **env))
        call = self.content(self.log).decode().splitlines()[-1]
        self.assertTrue(call.startswith('release create %s ' % tag), call)
        for text in names + ['--draft', '--verify-tag', '--repo phrontizo/inkan']:
            self.assertIn(text, call)
        notes = self.content(os.path.join(self.temp, 'notes.md')).decode()
        self.assertIn('25 words', notes)
        self.assertIn('gh attestation verify ' + package, notes)

    def test_a_tag_for_another_version_makes_no_package(self):
        self.assertPasses(self.compare())
        for number, build in enumerate(self.builds, 1):
            shutil.copytree(build, os.path.join(self.temp, 'build-%d' % number))
        shutil.copytree(self.compared, os.path.join(self.temp, 'compared'))
        self.assertFails(self.run_step('release', 'Sign the app and make the package', GITHUB_REF_NAME='v9.9'))


if __name__ == '__main__':
    unittest.main()
