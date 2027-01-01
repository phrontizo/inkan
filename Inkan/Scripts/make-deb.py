#!/usr/bin/env python3
"""Make a Debian package of Inkan.app, which dpkg on a jailbroken iPhone
installs (Cydia comes with dpkg).

    make-deb.py [--app DIR] --output DIR

Without --app it takes Inkan/build/Inkan.app, which build-app.sh makes. It
writes com.phrontizo.inkan_VERSION_iphoneos-arm.deb to the output folder, and a
.sha256 file for "shasum -a 256 -c". It needs Python and ldid (brew install
ldid), and no network.

The app is not changed: a copy of its binary is signed, with
Inkan.entitlements as deploy.sh does it. The package puts the app where
deploy.sh puts it, with the same owner and modes.

It warns if the app names the home folder of whoever runs it.

The same app gives the same package, byte for byte, if ldid and Python's zlib
are the same. Every time in it is that in SOURCE_DATE_EPOCH, or else WHEN below.
"""
import argparse
import gzip
import hashlib
import io
import os
import plistlib
import re
import stat
import subprocess
import sys
import tarfile
import tempfile

from check_device_binary import check

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(os.path.dirname(HERE), 'build', 'Inkan.app')
ENTITLEMENTS = os.path.join(HERE, 'Inkan.entitlements')
DEB_SCRIPTS = os.path.join(HERE, 'deb')
PACKAGE = 'com.phrontizo.inkan'
INSTALLED = './Applications/Inkan.app'
WHEN = 1798675200  # 31 December 2026
# The app needs all of these, or its licences do.
NEEDED = ('Info.plist', 'Inkan', 'LICENSE', 'THIRD-PARTY-NOTICES')
# A Debian version without an epoch, whose colon would be in the file's name.
VERSION = r'[0-9][A-Za-z0-9.+~]*(-[A-Za-z0-9.+~]+)*'
CONTROL = '''\
Package: {package}
Name: Inkan
Version: {version}
Architecture: iphoneos-arm
Maintainer: phrontizo <https://github.com/phrontizo/inkan>
Author: phrontizo <https://github.com/phrontizo/inkan>
Section: Utilities
Installed-Size: {size}
Pre-Depends: firmware (>= 7.0), firmware (<< 8.0)
Depends: uikittools
Homepage: https://github.com/phrontizo/inkan
Description: Air-gapped Monero signer for the iPhone 4
 Inkan keeps a Monero wallet's private spend key on a phone that stays offline.
 It exchanges QR codes with Cake Wallet, which prepares and sends the payments
 that Inkan signs.
 .
 Have the 25 words of your wallet on paper before you install a new version.
 Removing the package leaves the wallet on the phone.
'''


class Refused(Exception):
    pass


def time_of_everything():
    text = os.environ.get('SOURCE_DATE_EPOCH')
    if text is None:
        return WHEN
    # A tar header has eleven octal digits for it.
    if not re.fullmatch(r'[0-9]{1,10}', text) or int(text) >= 8 ** 11:
        raise Refused('SOURCE_DATE_EPOCH is not a number of seconds: %r' % text)
    return int(text)


# --- The app ---

def stop(error):
    raise error


def read_app(app):
    """{path in the app: content} in order, with None for a folder. The app
    itself has the path ''."""
    if not os.path.isdir(app):
        raise Refused('no app at %s: run build-app.sh first' % app)
    found = {'': None}
    for folder, folders, names in os.walk(app, onerror=stop):
        # What macOS adds to folders and copies
        folders[:], names = ([n for n in some if n != '.DS_Store' and not n.startswith('._')]
                             for some in (folders, names))
        for name in folders + names:
            full = os.path.join(folder, name)
            path = os.path.relpath(full, app)
            mode = os.lstat(full).st_mode
            if stat.S_ISDIR(mode):
                found[path] = None
            elif stat.S_ISREG(mode):
                with open(full, 'rb') as f:
                    found[path] = f.read()
            else:
                raise Refused('%s in the app is a link or a special file' % path)
    return dict(sorted(found.items()))


def check_app(app):
    """Refuse an app that is not a whole Inkan, and return its version."""
    for name in NEEDED:
        if app.get(name) is None:
            raise Refused('the app has no %s' % name)
        if not app[name]:
            raise Refused('%s is empty' % name)
    try:
        info = plistlib.loads(app['Info.plist'])
        identifier, program, version = (info.get(key) for key in (
            'CFBundleIdentifier', 'CFBundleExecutable', 'CFBundleShortVersionString'))
    except Exception as error:  # plistlib raises many kinds
        raise Refused('Info.plist cannot be read: %s' % error)
    if identifier != PACKAGE:
        raise Refused('the bundle ID is %r, not %s' % (identifier, PACKAGE))
    if program != 'Inkan':
        raise Refused('CFBundleExecutable is %r, not Inkan' % program)
    if not isinstance(version, str) or not re.fullmatch(VERSION, version):
        raise Refused('CFBundleShortVersionString is no version for a Debian package: %r' % version)
    problems, _ = check(app['Inkan'])
    if problems:
        raise Refused('Inkan is not an armv7 binary that the phone could run:\n  ' + '\n  '.join(problems))
    return version


def ldid(*args):
    try:
        r = subprocess.run(['ldid', *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except FileNotFoundError:
        raise Refused('ldid is not installed: brew install ldid')
    if r.returncode:
        raise Refused('ldid %s failed:\n%s' % (args[0][:2], r.stderr.decode(errors='replace')))
    return r.stdout


def sign(binary):
    """Return the binary signed. Inkan.entitlements says why no other
    entitlements will do."""
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, 'Inkan')  # ldid writes this name into the signature
        with open(path, 'wb') as f:
            f.write(binary)
        ldid('-S' + ENTITLEMENTS, path)
        shown = ldid('-e', path)
        with open(ENTITLEMENTS, 'rb') as f:
            wanted = plistlib.load(f)
        try:
            right = plistlib.loads(shown) == wanted
        except Exception:
            right = False
        if not right:
            raise Refused('the signed binary does not have exactly the entitlements in %s, but:\n%s'
                          % (os.path.basename(ENTITLEMENTS), shown.decode(errors='replace')))
        with open(path, 'rb') as f:
            return f.read()


# --- The package ---

def tar_gz(entries, when):
    """A compressed tar file of [(path, mode, content)], None for a folder.
    dpkg reads it itself, and version 1.18 does not know the pax format, which
    is Python's default."""
    out = io.BytesIO()
    with gzip.GzipFile(filename='', mode='wb', fileobj=out, mtime=0) as zipped, \
            tarfile.open(fileobj=zipped, mode='w', format=tarfile.USTAR_FORMAT) as tar:
        for path, mode, content in entries:
            entry = tarfile.TarInfo(path)
            entry.mode, entry.mtime = mode, when
            entry.uname, entry.gname = 'root', 'wheel'  # both have the number 0
            if content is None:
                entry.type = tarfile.DIRTYPE
                tar.addfile(entry)
            else:
                entry.size = len(content)
                tar.addfile(entry, io.BytesIO(content))
    return out.getvalue()


def ar(members, when):
    out = b'!<arch>\n'
    for name, content in members:
        out += b'%-16s%-12d%-6d%-6d%-8s%-10d`\n' % (name.encode(), when, 0, 0, b'100644', len(content))
        out += content + b'\n' * (len(content) % 2)
    return out


def control_files(app, version):
    """The control file, and the scripts that dpkg runs."""
    # In kilobytes, each file rounded up and one for a folder, as Debian counts
    size = sum(1 if content is None else (len(content) + 1023) // 1024 for content in app.values())
    entries = [('./control', 0o644, CONTROL.format(package=PACKAGE, version=version, size=size).encode())]
    for name in ('postinst', 'postrm', 'preinst', 'prerm'):
        with open(os.path.join(DEB_SCRIPTS, name), 'rb') as f:
            entries.append(('./' + name, 0o755, f.read().replace(b'@VERSION@', version.encode())))
    return entries


def package(app, version, when):
    # Without entries for the folders above the app, so that /Applications,
    # which other programs share, never counts as part of this package.
    data = [(os.path.join(INSTALLED, path).rstrip('/'), 0o755, content) for path, content in app.items()]
    return ar([('debian-binary', b'2.0\n'),
               ('control.tar.gz', tar_gz(control_files(app, version), when)),
               ('data.tar.gz', tar_gz(data, when))], when)


def is_inside(path, folder):
    """Whether path, which realpath has resolved, is the folder or in it, also
    if it is not there yet. This compares the folders themselves, because one
    can have several names: the Mac's file system takes Inkan.app and inkan.APP
    for the same."""
    while True:
        if os.path.exists(path) and os.path.samefile(path, folder):
            return True
        above = os.path.dirname(path)
        if above == path:
            return False
        path = above


def write(output, name, content):
    """Write the package and its checksum, both or neither."""
    checksum = '%s  %s\n' % (hashlib.sha256(content).hexdigest(), name)
    os.makedirs(output, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.make-deb-', dir=output) as folder:
        for file, data in ((name, content), (name + '.sha256', checksum.encode())):
            with open(os.path.join(folder, file), 'wb') as f:
                f.write(data)
        os.replace(os.path.join(folder, name), os.path.join(output, name))
        try:
            os.replace(os.path.join(folder, name + '.sha256'), os.path.join(output, name + '.sha256'))
        except OSError:
            os.unlink(os.path.join(output, name))
            raise
    return checksum


def warn_of_home(app):
    """Say so if a file has a path in the home folder of whoever runs this. The
    libraries in the app keep the paths they were built from."""
    home = os.path.expanduser('~').rstrip('/')
    named = [path for path, content in app.items() if home and os.fsencode(home + '/') in (content or b'')]
    if named:
        print('WARNING: Do not publish this package: your home folder, %s, is named in: %s'
              % (home, ', '.join(named)), file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--app', default=APP)
    parser.add_argument('--output', required=True)
    args = parser.parse_args()
    try:
        when = time_of_everything()
        app = read_app(args.app)
        # Without any "..", for which makedirs would make folders on the way
        output = os.path.realpath(args.output)
        if is_inside(output, args.app):
            raise Refused('the output folder is inside the app')
        version = check_app(app)
        app['Inkan'] = sign(app['Inkan'])
        name = '%s_%s_iphoneos-arm.deb' % (PACKAGE, version)
        checksum = write(output, name, package(app, version, when))
    except (Refused, OSError) as error:
        print('ERROR: %s' % error, file=sys.stderr)
        return 1
    print('%s\nsha256 %s' % (os.path.join(output, name), checksum.split()[0]))
    warn_of_home(app)
    return 0


if __name__ == '__main__':
    sys.exit(main())
