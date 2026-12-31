#!/usr/bin/env python3
"""Tests for the device build (build-app.sh, its post-link gate, the archive
manifest and the restore-height setting) and for the library builds (the
source checks, local patches, output checks and installation steps that
build-monero-c.sh and build-monero-c-sim.sh take from monero-c-common.sh), and
for the SSH options of deploy.sh.

    python3 Inkan/Scripts/test_build_scripts.py

Needs the iOS 15.5 SDK (IOS_SDK), Xcode 13.4.1's linker (INK_LD), the current
Xcode, the libraries that build-monero-c.sh and build-monero-c-sim.sh make, and
the hashes that archive-manifest.sh write records. Needs neither the phone nor the network. build-app.sh runs in a temporary copy
of the tree, with stand-ins for xcrun (records its arguments and compiles
nothing) and curl (records that it was called). The library scripts are not run
from end to end: that takes minutes and replaces the libraries. Their steps run
here on small git repositories and small archives.

Set INK_DYLD_CACHE to a copy of the phone's dyld_shared_cache_armv7 to also
check that the committed import list is what that cache yields.
"""
import glob
import hashlib
import os
import plistlib
import re
import shutil
import signal
import struct
import subprocess
import sys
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
SIM_LIB = 'Inkan/Libraries/build/sim/libwallet2_api_c.dylib'
ARCHIVE_CHECK = os.path.join(SCRIPTS, 'check_armv7_archives.py')

# A program with a pointer to a Thumb function in each kind of section the
# app has. It imports only symbols the app imports too.
SAMPLE = r'''
#include <stdlib.h>
#include <string.h>
static int twice(int a) { return a * 2; }
int (*const table[])(int) = { twice };
int (*variable)(int) = twice;
__attribute__((constructor)) static void start(void) { variable = table[0]; }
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
        self.assertEqual((r.returncode, r.stdout), (0, ''))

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
                 '0003-open-without-a-file.patch': None,
                 '0004-refused-outputs-import.patch': monero + '11545'}
        self.assertEqual(names, set(pulls))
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


class ArchiveCheckTests(TempDirTest):
    """check_armv7_archives.py, which build-monero-c.sh runs on its output."""

    SYMBOLS = ['MONERO_UnsignedTransaction_dispose', 'MONERO_UnsignedTransaction_signUR',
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


if __name__ == '__main__':
    unittest.main()
