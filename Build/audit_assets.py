"""Retail-vs-clone asset inventory.

Compares every file in the original IPA's app bundle with `Resources/` and
writes `Build/asset_audit.txt`:

  IDENTICAL  - same name, same bytes
  TWIN       - same name, different bytes, with a note on what it is
  RATIO      - same art bundled under a different name (e.g. retail ships
               `background-hd/ipad/ipadhd.png`, the clone ships the highest
               resolution under the flat base name)
  ABSENT     - no counterpart in `Resources/`

Run:  python Build/audit_assets.py
"""
import hashlib
import os
import re
import sys
from collections import defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RETAIL = os.environ.get(
    'AGAR_RETAIL_IPA',
    r'C:\Users\Hudson\Downloads\io game recovery\original_ipa\Payload\agar.io.app')
RESOURCES = os.path.join(ROOT, 'Resources')

# Retail packs resolution variants with a suffix; the clone bundles the
# highest-resolution variant under the flat base name.
SUFFIX_RE = re.compile(r'-(ipadpro-ipad|ipadpro-hd|ipadpro|ipadhd|ipad|hd)(\.[A-Za-z0-9]+)$')
# Files that exist only for the retail binary / tooling, never loaded by the game.
IGNORE_EXT = {'.i64', '.io', '.md', '.yaml', '.xcprivacy', '.xcconfig', '.car', '.skel', '.atlas'}


def digest(path):
    h = hashlib.sha256()
    with open(path, 'rb') as fh:
        for chunk in iter(lambda: fh.read(1 << 16), b''):
            h.update(chunk)
    return h.hexdigest()


def scan(root):
    out = {}
    for base, _dirs, files in os.walk(root):
        for name in files:
            out.setdefault(name, os.path.join(base, name))
    return out


def main():
    retail = scan(RETAIL)
    res = scan(RESOURCES)

    rows = []
    counts = defaultdict(int)
    for name, path in sorted(retail.items()):
        ext = os.path.splitext(name)[1].lower()
        if ext in IGNORE_EXT:
            continue
        if name in res:
            if len(open(path, 'rb').read()) == len(open(res[name], 'rb').read()) and digest(path) == digest(res[name]):
                state = 'IDENTICAL'
            else:
                state = 'TWIN'
        else:
            base = SUFFIX_RE.sub(r'\2', name)
            if base != name and base in res:
                state = 'RATIO'
            else:
                state = 'ABSENT'
        counts[state] += 1
        rows.append((state, name, os.path.getsize(path)))

    absent = [r for r in rows if r[0] == 'ABSENT']
    groups = defaultdict(list)
    for _state, name, _size in absent:
        stem = re.sub(r'[-_0-9].*$', '', name) or name
        groups[stem].append(name)

    out = os.path.join(ROOT, 'Build', 'asset_audit.txt')
    with open(out, 'w', encoding='utf-8') as fh:
        fh.write('Agar.io asset audit: retail bundle vs Resources/\n')
        fh.write('retail: %s\n\n' % RETAIL)
        for state in ('IDENTICAL', 'TWIN', 'RATIO', 'ABSENT'):
            fh.write('%-10s %d\n' % (state, counts[state]))
        fh.write('\n== non-identical retail files ==\n')
        for state, name, size in rows:
            if state != 'IDENTICAL':
                fh.write('%s  %-56s %8d\n' % (state, name, size))
        fh.write('\n== ABSENT groups (retail stem -> count) ==\n')
        for stem in sorted(groups, key=lambda s: -len(groups[s])):
            fh.write('%-28s %3d  e.g. %s\n' % (stem, len(groups[stem]), groups[stem][0]))

    for state in ('IDENTICAL', 'TWIN', 'RATIO', 'ABSENT'):
        print('%-10s %d' % (state, counts[state]))
    print('wrote', out)
    return 0


if __name__ == '__main__':
    sys.exit(main())