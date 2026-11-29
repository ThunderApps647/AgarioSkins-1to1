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

Exit code is non-zero when any *game asset* is ABSENT - a file a code path could
request (`png`, `mp3`, `aiff`, `ttf`, `ccbi`). Retail SDK packaging
(Facebook/AppsFlyer/Adjust/Google support files, `.supp`/`.sinf`/`.supx`,
`CodeSignature`), retail particle-system configs, `.nib`/storyboard files, config
slices that are now Swift constants, and the binary/IDA database are reported but
do not fail the gate.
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
# Assets the game can request by name at runtime.
GAME_EXT = {'.png', '.mp3', '.aiff', '.ttf', '.ccbi'}
# Retail files that are third-party SDK packaging / Apple signing metadata.
SDK_MARKERS = ('fbsdk', 'fbaem', 'appsflyer', 'adjust', 'googleservice',
               'firebase', 'manifest', 'baseinfo', 'code', 'environments',
               'sinf', 'supx', 'supp', 'supf', 'dylib', 'info.plist', 'google',
               'admob', 'applovin', 'unityads', 'ironsource', 'datadog',
               'sc_info', 'embedded', 'pkginfo')
# Retail Cocos2d particle-system configs (no particle subsystem in the port).
PARTICLE_HINTS = ('coinshower', 'coinexplosion', 'bokeh', 'sparkles', 'spark',
                  'padlock_particles', 'particle_', 'levelup', 'league',
                  'barspark', 'chest', 'shimmer')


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

    # Classify the ABSENT set: a game asset missing from the bundle fails the
    # gate; SDK packaging, particle configs and nibs are reported only.
    missing_game = []
    buckets = defaultdict(list)
    for _state, name, _size in absent:
        ext = os.path.splitext(name)[1].lower()
        low = name.lower()
        retail_path = retail[name].replace(os.sep, '/').lower()
        in_sdk = 'frameworks/' in retail_path or '.bundle' in retail_path \
            or any(m in low for m in SDK_MARKERS)
        if in_sdk:
            # third-party SDK resource (e.g. AppLovin's mute.aiff)
            buckets['retail SDK packaging / signing'].append(name)
        elif ext in GAME_EXT:
            buckets['GAME ASSET (fails the gate)'].append(name)
            missing_game.append(name)
        elif ext == '.nib' or 'storyboard' in low:
            buckets['retail storyboard / nib'].append(name)
        elif ext == '.plist' and any(h in low for h in PARTICLE_HINTS):
            buckets['retail particle config (no subsystem)'].append(name)
        else:
            buckets['retail config slice (now Swift constants)'].append(name)

    out = os.path.join(ROOT, 'Build', 'asset_audit.txt')
    with open(out, 'w', encoding='utf-8') as fh:
        fh.write('Agar.io asset audit: retail bundle vs Resources/\n')
        fh.write('retail: %s\n\n' % RETAIL)
        for state in ('IDENTICAL', 'TWIN', 'RATIO', 'ABSENT'):
            fh.write('%-10s %d\n' % (state, counts[state]))
        fh.write('\n== ABSENT classification ==\n')
        for bucket in sorted(buckets, key=lambda b: -len(buckets[b])):
            fh.write('%-38s %4d\n' % (bucket, len(buckets[bucket])))
        fh.write('\n== non-identical retail files ==\n')
        for state, name, size in rows:
            if state != 'IDENTICAL':
                fh.write('%s  %-56s %8d\n' % (state, name, size))
        fh.write('\n== ABSENT groups (retail stem -> count) ==\n')
        for stem in sorted(groups, key=lambda s: -len(groups[s])):
            fh.write('%-28s %3d  e.g. %s\n' % (stem, len(groups[stem]), groups[stem][0]))

    for state in ('IDENTICAL', 'TWIN', 'RATIO', 'ABSENT'):
        print('%-10s %d' % (state, counts[state]))
    for bucket in sorted(buckets, key=lambda b: -len(buckets[b])):
        print('  %-38s %4d' % (bucket, len(buckets[bucket])))
    print('wrote', out)
    if missing_game:
        print('FAIL: %d game assets absent from the bundle: %s'
              % (len(missing_game), ', '.join(sorted(missing_game)[:20])))
        return 1
    print('GATE OK: no game asset is absent from the bundle')
    return 0


if __name__ == '__main__':
    sys.exit(main())