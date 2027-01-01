#!/usr/bin/env python3
"""Take the time and the user of a build out of static archives.
monero-c-common.sh runs this on the dependencies before anything links them,
and on the combined library.

    zero-archive-headers.py DIRECTORY

ar notes for every member of an archive when it was made, by which user and with
which permissions, so that two builds of the same objects differ. This gives each
member of every .a file in DIRECTORY the same values. The contents of the
members stay as they are.
"""
import glob
import os
import sys

# ar's header of 60 bytes: name 16, date 12, user 6, group 6, mode 8, size 10,
# end 2.
NOTHING = b'%-12d%-6d%-6d%-8s' % (0, 0, 0, b'100644')


def zeroed(data):
    """The archive with NOTHING in each header. Raises ValueError if it is none."""
    if data[:8] != b'!<arch>\n':
        raise ValueError('not a static archive')
    data, at = bytearray(data), 8
    while at < len(data):
        size = bytes(data[at + 48:at + 58]).strip()
        if data[at + 58:at + 60] != b'`\n' or not size.isdigit():
            raise ValueError('damaged archive member header at offset %#x' % at)
        data[at + 16:at + 48] = NOTHING
        at += 60 + int(size) + int(size) % 2
    if at > len(data) + 1:
        raise ValueError('the archive ends too early')
    return bytes(data)


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    for path in sorted(glob.glob(os.path.join(sys.argv[1], '*.a'))):
        with open(path, 'rb') as f:
            data = f.read()
        try:
            data = zeroed(data)
        except ValueError as error:
            sys.exit('ERROR: %s: %s' % (path, error))
        with open(path, 'wb') as f:
            f.write(data)


if __name__ == '__main__':
    main()
