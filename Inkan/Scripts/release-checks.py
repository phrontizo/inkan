#!/usr/bin/env python3
"""What .github/workflows/release.yml checks between its jobs. It needs Python
and bash, no network and none of the build tools.

    release-checks.py tag TAG

Refuses a tag other than v and the app's CFBundleShortVersionString, and any tag
while the repository has no hashes of its own for the libraries (see below).

    release-checks.py hash BUILD

Prints one hash for a build. BUILD is a folder with Inkan.app, archives.sha256
(from archive-manifest.sh write) and build-info.txt (from build-monero-c.sh).

    release-checks.py compare BUILD HASH BUILD HASH OUTPUT [--release | --new-hashes]

Compares two builds from nothing. HASH is what the job that made the build got
from "hash" and gave as its output: any job of a run can replace an artifact of
another job, but not its output. That holds for separate jobs only. The copies of
one job in a matrix share their outputs. The builds must be the same, and their
libraries must have the hashes in Inkan/Libraries/archives-on-github.sha256.
OUTPUT then gets unsigned.sha256, the hashes of everything compared, and
build-info.txt.

If there is no such file, or with --new-hashes, OUTPUT also gets one that can be
committed once somebody has looked at the two builds. That is for a run by hand:
with --release it is an error.

    release-checks.py take BUILD UNSIGNED_SHA256 HASH

Refuses a build that is not the one compared. HASH is the SHA-256 of the file
unsigned.sha256 and comes from the job that made the comparison, so that it
stands for everything the file names.
"""
import argparse
import hashlib
import importlib.util
import os
import plistlib
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SIGNER = os.path.dirname(HERE)
INFO_PLIST = os.path.join(SIGNER, 'Inkan', 'Resources', 'Info.plist')
COMMITTED = os.path.join(SIGNER, 'Libraries', 'archives-on-github.sha256')
COMBINED = 'Libraries/build/lib/libmonero_wallet2_api_c.a'
# Where the files of a build are in a checkout
APP = 'Inkan/build/Inkan.app/'
BUILD_INFO = 'Inkan/Libraries/build/lib/libmonero_wallet2_api_c.build-info.txt'
HEAD = '''\
# The libraries as .github/workflows/release.yml builds them. The hashes depend
# on the folder, the Xcode and the SDK, so they hold on GitHub's Macs only.
# Two builds from nothing on two machines gave them. CLAUDE.md says when they
# may change ("The release workflow").
'''

# make-deb.py reads the app here too, so that what is compared is what it packs.
spec = importlib.util.spec_from_file_location('make_deb', os.path.join(HERE, 'make-deb.py'))
make_deb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(make_deb)
Refused = make_deb.Refused


def sha256(content):
    return hashlib.sha256(content).hexdigest()


def read(path):
    with open(path, 'rb') as f:
        return f.read()


def archive_names():
    """The libraries that build-app.sh links, as archive-manifest.sh names them."""
    script = os.path.join(HERE, 'archive-manifest.sh')
    listed = subprocess.run(['bash', script, 'list'], stdout=subprocess.PIPE, check=True, universal_newlines=True).stdout
    return [os.path.relpath(path, SIGNER) for path in listed.splitlines()]


def read_hashes(path):
    """{library: hash} from a file that must name each library once and no other."""
    try:
        lines = [line for line in read(path).decode().splitlines() if not line.startswith('#')]
    except (OSError, UnicodeDecodeError) as error:
        raise Refused('%s cannot be read: %s' % (os.path.basename(path), error))
    found = [re.fullmatch(r'([0-9a-f]{64})  (\S+)', line) for line in lines]
    names = archive_names()
    if not all(found) or sorted(m.group(2) for m in found) != sorted(names):
        raise Refused('%s does not hold one hash for each of the %d libraries' % (os.path.basename(path), len(names)))
    return {m.group(2): m.group(1) for m in found}


def committed_hashes():
    return read_hashes(COMMITTED) if os.path.lexists(COMMITTED) else None


def no_release_yet():
    return Refused('there is no %s in the repository, so there can be no release. Start the workflow by hand '
                   'on main: it proposes the file' % os.path.basename(COMMITTED))


def check_tag(tag):
    with open(INFO_PLIST, 'rb') as f:
        version = plistlib.load(f)['CFBundleShortVersionString']
    if not re.fullmatch(r'v[0-9]+\.[0-9]+', tag) or tag != 'v' + version:
        raise Refused('the tag is %r, but CFBundleShortVersionString is %s' % (tag, version))
    if committed_hashes() is None:
        raise no_release_yet()
    print('Tag and app are version %s' % version)


def read_build(folder):
    """{path in a checkout: hash} of the app and the build info, and {library: hash}."""
    app = make_deb.read_app(os.path.join(folder, 'Inkan.app'))
    make_deb.check_app(app)
    files = {}
    for path, content in app.items():
        if not re.fullmatch(r'[\w@.+/-]*', path, re.ASCII):
            raise Refused('a name in the app that a list of hashes cannot hold: %r' % path)
        if content is not None:
            files[APP + path] = sha256(content)
        elif path and not any(other.startswith(path + '/') for other in app):
            # The hashes would not show a folder without files.
            raise Refused('the folder %s in the app is empty' % path)
    info = read(os.path.join(folder, 'build-info.txt'))
    files[BUILD_INFO] = sha256(info)
    archives = read_hashes(os.path.join(folder, 'archives.sha256'))
    if re.findall(r'^sha256 +(\S+)$', info.decode(errors='replace'), re.MULTILINE) != [archives[COMBINED]]:
        raise Refused('build-info.txt belongs to another %s' % os.path.basename(COMBINED))
    return files, archives


def differences(one, two):
    return ['  ' + path for path in sorted(set(one) | set(two)) if one.get(path) != two.get(path)]


def lines_of(hashes):
    return ''.join('%s  %s\n' % (value, path) for path, value in hashes.items())


def list_of(files, archives):
    """The text of unsigned.sha256."""
    return lines_of(dict(files, **{'Inkan/' + path: value for path, value in archives.items()}))


def compare(first, first_hash, second, second_hash, output, release, new_hashes):
    if release and new_hashes:
        raise Refused('--new-hashes is not for a release')
    committed = None if new_hashes else committed_hashes()
    if release and committed is None:
        raise no_release_yet()
    builds = read_build(first), read_build(second)
    for number, (build, reported) in enumerate(zip(builds, (first_hash, second_hash)), 1):
        if sha256(list_of(*build).encode()) != reported:
            raise Refused('build %d is not the one that its job reported, or the job reported none. If no job was run '
                          'again on its own, find out what replaced the artifact. If one was, run all jobs again' % number)
    (files, archives), (other_files, other_archives) = builds
    found = differences(dict(files, **archives), dict(other_files, **other_archives))
    if found:
        raise Refused('the two builds differ in:\n' + '\n'.join(found))
    if committed is not None and committed != archives:
        raise Refused('both builds made libraries other than those in %s:\n%s' % (
            os.path.basename(COMMITTED), '\n'.join(differences(committed, archives))))

    os.makedirs(output)
    everything = list_of(files, archives)
    written = {'unsigned.sha256': everything.encode(),
               'build-info.txt': read(os.path.join(first, 'build-info.txt'))}
    print('The two builds are the same.\n\n' + everything)
    if committed is not None:
        print('The libraries match ' + os.path.basename(COMMITTED))
    else:
        written[os.path.basename(COMMITTED)] = (HEAD + lines_of(archives)).encode()
        print('The libraries were not compared with hashes from the repository, so this run can make no release.\n'
              'Proposed for Inkan/Libraries/%s:\n\n%s' % (os.path.basename(COMMITTED), HEAD + lines_of(archives)))
    for name, content in written.items():
        with open(os.path.join(output, name), 'wb') as f:
            f.write(content)


def take(build, hashes, expected):
    content = read(hashes)
    if sha256(content) != expected:
        raise Refused('%s is not the file that the comparison made' % os.path.basename(hashes))
    compared = dict(reversed(line.split('  ')) for line in content.decode().splitlines())
    names = {'Inkan/' + name for name in archive_names()}
    files = read_build(build)[0]
    found = differences({path: value for path, value in compared.items() if path not in names}, files)
    if found:
        raise Refused('this is not the build that was compared. It differs in:\n' + '\n'.join(found))
    print('This is the app that was compared.')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest='command', required=True)
    commands.add_parser('tag').add_argument('tag')
    commands.add_parser('hash').add_argument('build')
    comparison = commands.add_parser('compare')
    for name in ('first', 'first_hash', 'second', 'second_hash', 'output'):
        comparison.add_argument(name)
    comparison.add_argument('--release', action='store_true')
    comparison.add_argument('--new-hashes', action='store_true')
    taking = commands.add_parser('take')
    for name in ('build', 'hashes', 'expected'):
        taking.add_argument(name)
    args = parser.parse_args()
    try:
        if args.command == 'tag':
            check_tag(args.tag)
        elif args.command == 'hash':
            print(sha256(list_of(*read_build(args.build)).encode()))
        elif args.command == 'compare':
            compare(args.first, args.first_hash, args.second, args.second_hash, args.output, args.release, args.new_hashes)
        else:
            take(args.build, args.hashes, args.expected)
    except (Refused, OSError) as error:
        print('ERROR: %s' % error, file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
