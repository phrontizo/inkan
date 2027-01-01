#!/usr/bin/env python3
"""Refuse a device binary that could not start, or could fail later, on the
iPhone 4 (armv7, iOS 7.1.2). build-app.sh runs this before it makes the bundle.

    check_device_binary.py BINARY

Exits 0 if every check passes; otherwise prints each reason and exits 1.

- The binary is a thin armv7 executable for iOS 7.0, with no load command that
  iOS 7's dyld would not know.
- It is position-independent and has a rebase table, which is where the next
  check finds the pointers. The table covers every initialiser.
- Every address of Thumb code that the CPU will branch to has bit 0 set: the
  entry point, every pointer dyld rebases, and every exported address (dyld
  writes those over the weak-bound pointers at launch). Without the bit the
  CPU runs Thumb code as ARM code. Xcode 27.3's linker omits it.
- No pointer leads to code that is not marked as Thumb. The app has no such
  pointers but those of the stub helper, which is ARM code: any other is
  either ARM code nobody expected or Thumb code that lacks the mark, and then
  the linker leaves bit 0 out.
- There is no __init_offsets section: iOS 7's dyld would not run the
  initialisers in it.
- _init_random is among the initialisers. It seeds Monero's random numbers.
  Without it the app would work as ever, but every new wallet could have the
  same seed.
- No symbol is bound lazily, so a missing import stops the launch rather than
  a signing operation.
- Nothing uses thread-local variables, which iOS 7 does not support on armv7.
- iOS 7.1.2 has every library and symbol the binary imports, according to
  ios-7.1.2-imports.tsv (written by list_ios7_imports.py from the phone's own
  libraries).
"""
import collections
import os
import struct
import sys

IMPORT_LIST = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'ios-7.1.2-imports.tsv')

LIBSYSTEM = '/usr/lib/libSystem.B.dylib'
# The one import iOS 7 may lack: <sys/_types/_fd_def.h> imports it weakly and
# tests it against NULL before calling it.
PERMITTED_ABSENT = (LIBSYSTEM, '___darwin_check_fd_set_overflow')

MH_PIE = 0x200000
LC_REQ_DYLD = 0x80000000
LC_SEGMENT, LC_SYMTAB, LC_LOAD_DYLIB = 0x1, 0x2, 0xc
LC_LOAD_WEAK_DYLIB = 0x18 | LC_REQ_DYLD
LC_RPATH = 0x1c | LC_REQ_DYLD
LC_REEXPORT_DYLIB = 0x1f | LC_REQ_DYLD
LC_DYLD_INFO, LC_DYLD_INFO_ONLY = 0x22, 0x22 | LC_REQ_DYLD
LC_LOAD_UPWARD_DYLIB = 0x23 | LC_REQ_DYLD
LC_VERSION_MIN_IPHONEOS = 0x25
LC_MAIN = 0x28 | LC_REQ_DYLD
LOAD_DYLIB = (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB, LC_LOAD_UPWARD_DYLIB)
KNOWN_TO_IOS7 = LOAD_DYLIB + (LC_RPATH, LC_DYLD_INFO_ONLY, LC_MAIN)

N_STAB, N_TYPE, N_EXT, N_SECT = 0xe0, 0x0e, 0x01, 0x0e
N_ARM_THUMB_DEF, N_WEAK_REF = 0x0008, 0x0040
S_ZEROFILL, S_SYMBOL_STUBS, S_GB_ZEROFILL = 0x1, 0x8, 0xc
S_MOD_INIT_FUNC_POINTERS = 0x9
S_THREAD_LOCAL = range(0x11, 0x16)
S_INIT_FUNC_OFFSETS = 0x16
S_ATTR_CODE = 0x80000400

Segment = collections.namedtuple('Segment', 'name address size offset file_size')
Section = collections.namedtuple('Section', 'segment name address size offset flags')
Library = collections.namedtuple('Library', 'command path current compatibility')
Import = collections.namedtuple('Import', 'ordinal name weak')


class Malformed(Exception):
    pass


def uleb(data, at):
    value = shift = 0
    while True:
        byte = data[at]
        at += 1
        value |= (byte & 0x7f) << shift
        shift += 7
        if not byte & 0x80:
            return value, at


def c_string(data, at):
    end = data.find(b'\0', at)
    if end < 0:
        raise Malformed('unterminated string at offset %#x' % at)
    return data[at:end].decode('latin-1'), end + 1


def fixed_name(raw):
    return raw.rstrip(b'\0').decode('latin-1')


def version(packed):
    text = '%d.%d' % (packed >> 16, packed >> 8 & 0xff)
    return text + ('.%d' % (packed & 0xff) if packed & 0xff else '')


def read_exports(data, start, size):
    """Yield (name, flags, value) from an export trie. value is an offset from
    the image's base, or (library ordinal, name there) for a re-export."""
    pending = [(0, b'')] if size else []
    seen = set()
    while pending:
        node, prefix = pending.pop()
        if node in seen or node >= size:
            raise Malformed('export trie is damaged')
        seen.add(node)
        length, at = uleb(data, start + node)
        children = at + length
        if length:
            flags, at = uleb(data, at)
            value, at = uleb(data, at)
            if flags & 0x08:
                value = (value, c_string(data, at)[0])
            yield prefix.decode('latin-1'), flags, value
        at = children + 1
        for _ in range(data[children]):
            end = data.find(b'\0', at)
            child, after = uleb(data, end + 1)
            pending.append((child, prefix + data[at:end]))
            at = after


class MachO:
    """A thin 32-bit little-endian Mach-O image. base is where its header
    starts in data; other file offsets are relative to data, as they are both
    in a file (base 0) and in a dyld shared cache."""

    def __init__(self, data, base=0):
        if data[base:base + 4] != b'\xce\xfa\xed\xfe':
            raise Malformed('not a thin 32-bit Mach-O file')
        self.data = data
        (_, self.cpu, self.cpu_subtype, self.file_type,
         count, _, self.flags) = struct.unpack_from('<7I', data, base)
        self.commands, self.segments, self.sections, self.libraries = [], [], [], []
        self.symtab = self.dyld_info = self.minimum_ios = self.entry_offset = None
        at = base + 28
        for _ in range(count):
            command, size = struct.unpack_from('<2I', data, at)
            if size < 8:
                raise Malformed('load command of size %d' % size)
            self.commands.append(command)
            if command == LC_SEGMENT:
                self.read_segment(at)
            elif command == LC_SYMTAB:
                self.symtab = struct.unpack_from('<4I', data, at + 8)
            elif command in (LC_DYLD_INFO, LC_DYLD_INFO_ONLY):
                self.dyld_info = struct.unpack_from('<10I', data, at + 8)
            elif command == LC_VERSION_MIN_IPHONEOS:
                self.minimum_ios, = struct.unpack_from('<I', data, at + 8)
            elif command == LC_MAIN:
                self.entry_offset, = struct.unpack_from('<Q', data, at + 8)
            elif command in LOAD_DYLIB:
                name, _, current, compatibility = struct.unpack_from('<4I', data, at + 8)
                self.libraries.append(
                    Library(command, c_string(data, at + name)[0], current, compatibility))
            at += size

    def read_segment(self, at):
        name = fixed_name(self.data[at + 8:at + 24])
        address, size, offset, file_size, _, _, count, _ = struct.unpack_from('<8I', self.data, at + 24)
        self.segments.append(Segment(name, address, size, offset, file_size))
        for i in range(count):
            here = at + 56 + 68 * i
            address, size, offset, _, _, _, flags = struct.unpack_from('<7I', self.data, here + 32)
            self.sections.append(Section(fixed_name(self.data[here + 16:here + 32]),
                                         fixed_name(self.data[here:here + 16]),
                                         address, size, offset, flags))

    def section_at(self, address):
        for section in self.sections:
            if section.address <= address < section.address + section.size:
                return section
        return None

    def symbols(self):
        """Yield (name, type, description, value) for each symbol but the debugging ones."""
        if not self.symtab:
            return
        offset, count, strings, _ = self.symtab
        for i in range(count):
            name, kind, _, description, value = struct.unpack_from('<IBBHI', self.data, offset + 12 * i)
            if not kind & N_STAB:
                yield c_string(self.data, strings + name)[0], kind, description, value

    def rebased_addresses(self):
        """Yield the address of every word dyld slides."""
        at, size = self.dyld_info[0:2]
        end = at + size
        address = 0

        def pointers(count, step):
            nonlocal address
            for _ in range(count):
                yield address
                address += step

        while at < end:
            byte = self.data[at]
            at += 1
            opcode, immediate = byte & 0xf0, byte & 0x0f
            if opcode == 0x00:
                return
            elif opcode == 0x10:
                if immediate != 1:
                    raise Malformed('rebase of type %d, not a pointer' % immediate)
            elif opcode == 0x20:
                offset, at = uleb(self.data, at)
                address = self.segments[immediate].address + offset
            elif opcode == 0x30:
                offset, at = uleb(self.data, at)
                address = address + offset & 0xffffffff
            elif opcode == 0x40:
                address += immediate * 4
            elif opcode == 0x50:
                yield from pointers(immediate, 4)
            elif opcode == 0x60:
                count, at = uleb(self.data, at)
                yield from pointers(count, 4)
            elif opcode == 0x70:
                skip, at = uleb(self.data, at)
                yield address
                address = address + 4 + skip & 0xffffffff
            elif opcode == 0x80:
                count, at = uleb(self.data, at)
                skip, at = uleb(self.data, at)
                yield from pointers(count, 4 + skip)
            else:
                raise Malformed('unknown rebase opcode %#x' % byte)

    def bound_imports(self):
        """The set of imports in the bind and lazy-bind tables."""
        found = set()
        for at, size, lazy in (self.dyld_info[2:4] + (False,), self.dyld_info[6:8] + (True,)):
            end = at + size
            ordinal, name, weak = 0, None, False
            while at < end:
                byte = self.data[at]
                at += 1
                opcode, immediate = byte & 0xf0, byte & 0x0f
                if opcode == 0x00:
                    if not lazy:
                        break
                elif opcode == 0x10:
                    ordinal = immediate
                elif opcode == 0x20:
                    ordinal, at = uleb(self.data, at)
                elif opcode == 0x30:
                    ordinal = immediate - 16 if immediate else 0
                elif opcode == 0x40:
                    name, at = c_string(self.data, at)
                    weak = bool(immediate & 1)
                elif opcode == 0x50:
                    pass
                elif opcode in (0x60, 0x70, 0x80):  # one operand (an SLEB is as long as a ULEB)
                    _, at = uleb(self.data, at)
                elif opcode in (0x90, 0xa0, 0xb0, 0xc0):
                    found.add(Import(ordinal, name, weak))
                    for _ in range({0xa0: 1, 0xc0: 2}.get(opcode, 0)):
                        _, at = uleb(self.data, at)
                else:
                    raise Malformed('unknown bind opcode %#x' % byte)
        return found

    def imports(self):
        """Every import, from the bind tables and from the symbol table."""
        found = self.bound_imports()
        for name, kind, description, _ in self.symbols():
            if kind & N_EXT and not kind & N_TYPE:
                ordinal = description >> 8
                found.add(Import(ordinal - 256 if ordinal >= 0xfe else ordinal, name,
                                 bool(description & N_WEAK_REF)))
        return found

    def library_of(self, item):
        """The install name of the library an import is bound to, or None."""
        if 1 <= item.ordinal <= len(self.libraries):
            return self.libraries[item.ordinal - 1].path
        return None


def read_import_list(path):
    """Return ({library path: compatibility version}, {(library path, symbol)})."""
    libraries, symbols = {}, set()
    with open(path) as lines:
        for line in lines:
            if line.startswith('#') or not line.strip():
                continue
            kind, name, value = line.rstrip('\n').split('\t')[:3]
            if kind == 'library':
                libraries[name] = int(value, 16)
            elif kind == 'symbol':
                symbols.add((value, name))
            else:
                raise Malformed('%s: unknown entry %r' % (path, kind))
    return libraries, symbols


def check_target(image):
    if (image.cpu, image.cpu_subtype & 0xffffff) != (12, 9):
        yield 'not armv7 (CPU type %d, subtype %d)' % (image.cpu, image.cpu_subtype & 0xffffff)
    if image.file_type != 2:
        yield 'not an executable (file type %d)' % image.file_type
    if not image.flags & MH_PIE:
        yield 'not position-independent (no MH_PIE flag): its pointers need not be in the rebase table'
    if image.minimum_ios != 0x00070000:
        yield 'LC_VERSION_MIN_IPHONEOS is %s, not 7.0' % (
            version(image.minimum_ios) if image.minimum_ios is not None else 'absent')
    for command in image.commands:
        if command & LC_REQ_DYLD and command not in KNOWN_TO_IOS7:
            yield "load command %#x is unknown to iOS 7's dyld" % command


def check_thumb_bits(image, summary):
    thumb, arm = {}, {}
    main = None
    for name, kind, description, value in image.symbols():
        if kind & N_TYPE == N_SECT:
            (thumb if description & N_ARM_THUMB_DEF else arm)[value] = name
            if name == '_main':
                main = value
    base = next(s.address for s in image.segments if s.name == '__TEXT')

    if image.entry_offset is None:
        yield 'no LC_MAIN entry point'
    elif main is None:
        yield 'no symbol _main: cannot tell whether the entry point is Thumb code (stripped?)'
    else:
        entry = base + image.entry_offset
        if entry != main + (main in thumb):
            yield ('entry point is %#x, but _main is %s code at %#x, so it must be %#x (LC_MAIN)'
                   % (entry, 'Thumb' if main in thumb else 'ARM', main, main + (main in thumb)))

    rebased = list(image.rebased_addresses())
    if not rebased:
        yield 'the rebase table is empty: there is no list of pointers to check'
    slots = set(rebased)
    for section in image.sections:
        if section.flags & 0xff == S_MOD_INIT_FUNC_POINTERS:
            missed = [a for a in range(section.address, section.address + section.size, 4)
                      if a not in slots]
            if missed:
                yield '%d initialiser(s) in %s,%s not in the rebase table, e.g. at %#x' % (
                    len(missed), section.segment, section.name, missed[0])
    wrong = collections.OrderedDict()
    odd = collections.Counter()
    for address in rebased:
        section = image.section_at(address)
        if section is None or section.flags & 0xff in (S_ZEROFILL, S_GB_ZEROFILL):
            raise Malformed('rebased address %#x is not in a section with contents' % address)
        word, = struct.unpack_from('<I', image.data, section.offset + address - section.address)
        target = word & ~1
        code = image.section_at(target)
        if target in thumb:
            if word & 1:
                odd[section.name] += 1
                continue
            reason, name = 'to Thumb functions without bit 0', thumb[target]
        elif code is None or not code.flags & S_ATTR_CODE:
            continue
        elif code.name == '__stub_helper':
            if not word & 1:  # ARM code, whose address is even
                continue
            reason, name = 'to the stub helper (ARM code) with bit 0 set', code.name
        elif target in arm or code.flags & 0xff == S_SYMBOL_STUBS:
            reason, name = 'to code not marked Thumb', arm.get(target, code.name)
        else:
            reason, name = 'into code at an address without a symbol', code.name
        wrong.setdefault((section.segment + ',' + section.name, reason), []).append((address, word, name))
    for (where, reason), found in wrong.items():
        yield '%d pointer(s) in %s %s, e.g. %#x holds %#x (%s)' % ((len(found), where, reason) + found[0])

    even_exports = []
    for name, flags, value in read_exports(image.data, *image.dyld_info[8:10]):
        if flags & ~0x04:  # anything but a regular or weak definition
            yield 'export %s has unexpected flags %#x' % (name, flags)
        elif base + value in thumb:
            even_exports.append(name)
    if even_exports:
        yield '%d exported Thumb function(s) without bit 0, e.g. %s' % (len(even_exports), even_exports[0])
    summary.append('pointers to Thumb functions: %d with bit 0 set (%s), 0 without' % (
        sum(odd.values()), ', '.join('%s %d' % item for item in sorted(odd.items()))))


def check_binding(image):
    if image.dyld_info[7]:
        yield 'lazy binding: %d bytes of lazy binds, so a missing import would surface at first use' % (
            image.dyld_info[7])


def check_thread_locals(image):
    for section in image.sections:
        if section.name.startswith('__thread_') or section.flags & 0xff in S_THREAD_LOCAL:
            yield 'thread-local section %s,%s' % (section.segment, section.name)


def check_init_offsets(image):
    for section in image.sections:
        if section.name == '__init_offsets' or section.flags & 0xff == S_INIT_FUNC_OFFSETS:
            yield ("initialiser offsets in %s,%s: iOS 7's dyld would not run them"
                   % (section.segment, section.name))


def check_random_seed(image, summary):
    seeders = {value | bool(description & N_ARM_THUMB_DEF)
               for name, kind, description, value in image.symbols()
               if name == '_init_random' and kind & N_TYPE == N_SECT}
    called = set()
    for section in image.sections:
        if section.flags & 0xff == S_MOD_INIT_FUNC_POINTERS:
            called.update(struct.unpack_from('<%dI' % (section.size // 4), image.data, section.offset))
    if not seeders:
        yield "no symbol _init_random: cannot tell whether Monero's random numbers are seeded"
    for address in sorted(seeders - called):
        yield ("_init_random (%#x) is not among the initialisers: Monero's random numbers would not be seeded"
               % address)
    summary.append("_init_random, which seeds Monero's random numbers, is among the %d initialisers" % len(called))


def check_imports(image, summary):
    libraries, symbols = read_import_list(IMPORT_LIST)
    advice = 'not in %s: iOS 7.1.2 lacks it, or the list needs regenerating (list_ios7_imports.py)' % (
        os.path.basename(IMPORT_LIST))
    for library in image.libraries:
        if library.path not in libraries:
            yield 'library %s is %s' % (library.path, advice)
        elif library.compatibility > libraries[library.path]:
            yield 'library %s: needs compatibility version %s, iOS 7.1.2 has %s' % (
                library.path, version(library.compatibility), version(libraries[library.path]))
    imports = image.imports()
    for item in sorted(imports):
        library = image.library_of(item)
        if item.name == '__tlv_bootstrap':
            yield 'import __tlv_bootstrap: something uses thread-local variables'
        elif library is None:
            yield 'import %s is not bound to a library (ordinal %d)' % (item.name, item.ordinal)
        elif (library, item.name) == PERMITTED_ABSENT:
            if not item.weak:
                yield 'import %s must be weak: iOS 7.1.2 lacks it' % item.name
        elif (library, item.name) not in symbols:
            yield 'import %s from %s is %s' % (item.name, library, advice)
    summary.append('imports: %d symbols from %d libraries, all on iOS 7.1.2 or permitted' % (
        len({(i.ordinal, i.name) for i in imports}), len(image.libraries)))


def check(data):
    """Return (reasons to refuse, summary lines)."""
    summary = []
    try:
        image = MachO(data)
        problems = list(check_target(image))
        problems += check_thread_locals(image)
        problems += check_init_offsets(image)
        problems += check_random_seed(image, summary)
        if not image.dyld_info:
            return problems + ['no LC_DYLD_INFO: the pointers and imports cannot be checked'], summary
        problems += check_thumb_bits(image, summary)
        problems += check_binding(image)
        problems += check_imports(image, summary)
        return problems, summary
    except Malformed as error:
        return [str(error)], summary
    except (struct.error, IndexError, StopIteration) as error:
        return ['damaged Mach-O file (%s: %s)' % (type(error).__name__, error)], summary


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    with open(sys.argv[1], 'rb') as f:
        problems, summary = check(f.read())
    for problem in problems:
        print('REFUSED: ' + problem)
    if problems:
        sys.exit(1)
    print('\n'.join(summary))


if __name__ == '__main__':
    main()
