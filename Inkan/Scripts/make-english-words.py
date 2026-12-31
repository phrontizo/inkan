#!/usr/bin/env python3
"""Write INKEnglishWords.h, the list the import screen checks words against:
Monero's English seed words, from Monero's own english.h.

    make-english-words.py [ENGLISH_H OUTPUT]

Run it when the monero_c pin changes. test_build_scripts.py compares the
committed file with english.h.
"""
import os
import re
import sys

SIGNER = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENGLISH_H = os.path.join(SIGNER, 'Libraries', 'monero_c', 'monero', 'src', 'mnemonics', 'english.h')
OUTPUT = os.path.join(SIGNER, 'Inkan', 'Crypto', 'INKEnglishWords.h')
COUNT = 1626


def main():
    if len(sys.argv) not in (1, 3):
        sys.exit(__doc__)
    source, output = sys.argv[1:] or (ENGLISH_H, OUTPUT)
    with open(source) as f:
        text = f.read()
    licence = text[:text.index('/*!')].strip()
    listed = re.search(r'words\[NWORDS\] =\s*\{(.*?)\}', text, re.S)
    words = re.findall(r'"([^"]*)"', listed.group(1)) if listed else []
    if len(words) != COUNT:
        sys.exit('%s: expected %d words, found %d' % (source, COUNT, len(words)))
    # The app compares lower-case letters and finds words by binary search.
    if words != sorted(set(words)) or not all(re.fullmatch('[a-z]+', word) for word in words):
        sys.exit('%s: the words are not lower-case, in order and different' % source)
    with open(output, 'w') as f:
        f.write('%s\n\n' % licence)
        f.write('// INKEnglishWords.h\n'
                '// Monero\'s English seed words, in alphabetical order.\n'
                '// Made from Monero\'s src/mnemonics/english.h by Scripts/make-english-words.py.\n'
                '// Do not edit. Only INKSeedWords.m includes this file.\n\n')
        f.write('static const char kINKEnglishWords[%d][%d] = {\n' % (COUNT, max(map(len, words)) + 1))
        f.writelines('    "%s",\n' % word for word in words)
        f.write('};\n')


if __name__ == '__main__':
    main()
