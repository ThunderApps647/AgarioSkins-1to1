"""Locate the arena-config init and split helpers in the retail Mach-O.

Vectorised scan: decodes every ADRP in __TEXT with numpy, pairs it with the
following ADD, and reports which instructions reference the config strings the
arena init reads. Those addresses give the enclosing function starts for the
Unicorn harness.
"""
import os
import sys

import numpy as np

BINARY = os.environ.get(
    'AGAR_RETAIL_BIN',
    r'C:\Users\Hudson\Downloads\io game recovery\original_ipa\Payload\agar.io.app\agar.io')

TEXT_SIZE = 0x2AA8000
TEXT_ADDR = 0x100000000

KEYS = [
    b'virusPerArenaAreaUnit', b'foodPerArenaAreaUnit', b'halfSizeForSplitting',
    b'timeToMergeBackMs', b'onSplitVelocity', b'mitosisPositionFactor',
    b'leaderboardSize', b'maxFoodSpawnsPerTick', b'virusSplitRadius',
    b'baseRadius', b'velocityMultiplier', b'inputFactorPow',
    b'baseVelocityCompensation', b'cellDeceleration', b'timeToDieMs',
    b'domainLoginBonusMass', b'maxNumberOfCellsPerOwnerId',
    b'shotMassEatBackCooldownMs',
]

# sub_100047320 - the split child speed function called from sub_100046FE8.
SPLIT_SPEED_FN = 0x100047320
SPLIT_FN = 0x100046FE8
SPLIT_CALLER = 0x100046E74


def load_words(path, size):
    with open(path, 'rb') as fh:
        buf = fh.read(size)
    return np.frombuffer(buf[:len(buf) - (len(buf) % 4)], dtype='<u4').copy()


def adrp_pages(words):
    """ADRP is `sf op 10000 immlo immhi Rd`: immlo = bits[23:22],
    immhi = bits[21:3], and the page is imm21 << 12 relative to the PC page."""
    sf_op = (words >> 30) == 0b11
    opc = (words >> 24) & 0x1F == 0x10
    mask = sf_op & opc
    idx = np.nonzero(mask)[0]
    immhi = (words[idx] >> 3) & 0x7FFFF
    immlo = (words[idx] >> 22) & 0x3
    imm21 = (immhi << 2) | immlo
    return idx, imm21


def add_imm(words):
    """ADD (immediate) 64-bit: sf=1, op=0, S=0 -> bits[30:23] = 0 0 100010 0."""
    is_add = ((words >> 24) & 0xFF) == 0x91
    idx = np.nonzero(is_add)[0]
    imm12 = (words[idx] >> 10) & 0xFFF
    sh = (words[idx] >> 22) & 0x1
    vals = np.where(sh == 1, imm12 << 12, imm12)
    return idx, vals


def main():
    words = load_words(BINARY, TEXT_SIZE)
    total = len(words)
    print('__TEXT words: %d' % total)

    # string VAs
    with open(BINARY, 'rb') as fh:
        text_bytes = fh.read(TEXT_SIZE)
    wanted = {}
    for key in KEYS:
        needle = key + b'\x00'
        start = 0
        while True:
            i = text_bytes.find(needle, start)
            if i < 0 or i % 4 == 3:
                if i < 0:
                    break
                start = i + 1
                continue
            wanted[TEXT_ADDR + i] = key.decode()
            start = i + 1
    print('config strings: %d' % len(wanted))

    adrp_idx, adrp_imm = adrp_pages(words)
    add_idx, add_val = add_imm(words)
    print('adrp: %d  add: %d' % (len(adrp_idx), len(add_idx)))

    # ADRP target = (pc & ~0xFFF) + (imm21 << 12); pair it with the next ADD imm.
    add_word_set = set(add_idx.tolist())
    add_val_by_word = {int(w): int(v) for w, v in zip(add_idx, add_val)}

    refs = {}
    for pos in range(len(adrp_idx)):
        w = int(adrp_idx[pos])
        if (w + 1) not in add_word_set:
            continue
        pc = TEXT_ADDR + w * 4
        page = (pc & ~0xFFF) + (int(adrp_imm[pos]) << 12)
        tgt = (page + add_val_by_word[w + 1]) & 0xFFFFFFFFFFFFFFFF
        if tgt in wanted:
            refs.setdefault(wanted[tgt], []).append(pc)

    print('\n== string references (adrp word -> next add) ==')
    for name in sorted(refs):
        print('%-30s %s' % (name, ' '.join(hex(a) for a in sorted(set(refs[name])))))

    for label, fn in (('split speed fn', SPLIT_SPEED_FN),
                      ('split fn', SPLIT_FN),
                      ('split caller', SPLIT_CALLER)):
        off = (fn - TEXT_ADDR) // 4
        if 0 <= off < total:
            print('\n%s 0x%x word[%d] = 0x%08x' % (label, fn, off, int(words[off])))
    return 0


if __name__ == '__main__':
    sys.exit(main())