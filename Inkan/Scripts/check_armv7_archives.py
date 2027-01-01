#!/usr/bin/env python3
"""Refuse static archives that the iPhone 4 app must not be linked with.
build-monero-c.sh runs this on its output before it installs the library.

    check_armv7_archives.py COMBINED [DEPENDENCY...]

COMBINED is monero_c's combined library; the others are the dependency
archives that `archive-manifest.sh list` names.

Exits 0 if every check passes; otherwise prints each reason and exits 1.

- Every object in every archive is armv7 with minimum iOS 7.0.
- No object needs fdopendir(), which iOS 7 lacks (patch-simplybs-armv7.py
  keeps it out of Boost).
- COMBINED defines the functions the app needs that monero_c or this project's
  patches add: the QR (UR) functions and MONERO_UnsignedTransaction_dispose.
"""
import os
import struct
import sys

from check_device_binary import MachO, Malformed, N_EXT, N_SECT, N_TYPE, version

FORBIDDEN = '_fdopendir'
REQUIRED = {
    '_MONERO_addSystemEntropy',
    '_MONERO_UnsignedTransaction_dispose',
    '_MONERO_UnsignedTransaction_signUR',
    '_MONERO_PendingTransaction_commitUR',
    '_MONERO_Wallet_loadUnsignedTxUR',
    '_MONERO_Wallet_submitTransactionUR',
    '_MONERO_Wallet_exportKeyImagesUR',
    '_MONERO_Wallet_importKeyImagesUR',
    '_MONERO_Wallet_exportOutputsUR',
    '_MONERO_Wallet_importOutputsUR',
}


def members(data):
    """Yield (name, contents) for each object in a BSD-style archive."""
    if data[:8] != b'!<arch>\n':
        raise Malformed('not a static archive')
    at = 8
    while at < len(data):
        header = data[at:at + 60]
        if len(header) < 60 or header[58:] != b'`\n':
            raise Malformed('damaged archive member header at offset %#x' % at)
        name, size = header[:16].decode('latin-1').rstrip(), int(header[48:58])
        start, end = at + 60, at + 60 + size
        if end > len(data):
            raise Malformed('archive ends inside %s' % name)
        if name.startswith('#1/'):  # the name comes before the contents
            length = int(name[3:])
            name = data[start:start + length].rstrip(b'\0').decode('latin-1')
            start += length
        if not name.startswith('__.SYMDEF'):
            yield name, data[start:end]
        at = end + (end & 1)


def check_archive(data, defined):
    """Yield the reasons to refuse one archive; add what it defines to defined."""
    count = 0
    for name, contents in members(data):
        count += 1
        try:
            image = MachO(contents)
        except Malformed as error:
            yield '%s: %s' % (name, error)
            continue
        if (image.cpu, image.cpu_subtype & 0xffffff) != (12, 9):
            yield '%s: not armv7 (CPU type %d, subtype %d)' % (name, image.cpu, image.cpu_subtype & 0xffffff)
        if image.minimum_ios != 0x00070000:
            yield '%s: minimum iOS version is %s, not 7.0' % (
                name, version(image.minimum_ios) if image.minimum_ios is not None else 'absent')
        for symbol, kind, _, value in image.symbols():
            if kind & N_EXT and kind & N_TYPE == N_SECT:
                defined.add(symbol)
            elif symbol == FORBIDDEN and not kind & N_TYPE and not value:
                yield '%s: needs %s, which iOS 7 lacks' % (name, FORBIDDEN)
    if not count:
        yield 'no objects'


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    problems = []
    for position, path in enumerate(sys.argv[1:]):
        defined = set()
        try:
            with open(path, 'rb') as f:
                found = list(check_archive(f.read(), defined))
        except (Malformed, OSError, ValueError, IndexError, struct.error) as error:
            found = ['%s: %s' % (type(error).__name__, error)]
        if position == 0:
            found += ['does not define %s' % symbol for symbol in sorted(REQUIRED - defined)]
        problems += ['%s: %s' % (os.path.basename(path), reason) for reason in found]
    for problem in problems:
        print('REFUSED: ' + problem)
    if problems:
        sys.exit(1)
    print('%d archives: every object armv7 for iOS 7.0, none needs %s, all %d required functions present' % (
        len(sys.argv) - 1, FORBIDDEN, len(REQUIRED)))


if __name__ == '__main__':
    main()
