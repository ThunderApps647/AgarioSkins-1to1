"""Emulate the retail split-child launch speed.

`sub_100046FE8` (the client split) stores
`*(newCell + 0x18) = sub_100047320(arena, &newCell, newSize)` and gives neither
piece a velocity impulse: the parent only shrinks
(`parent->size *= halfSizeForSplitting`) and the child spawns at
`parent.pos + parent.facing * mitosisPositionFactor`.

This harness builds a realistic arena config from the layout recovered in
`Build/find_split_config.py` (offset -> config key) and calls 0x100047320
directly, for both the classic branch (game type != 6) and the Solo Levelling
branch (game type == 6), and compares the result with the Swift formulas.

Run: python Build/emulate_split_launch.py
"""
import importlib.util
import json
import math
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(ROOT, 'scripts'))

spec = importlib.util.spec_from_file_location(
    'uve', os.path.join(ROOT, 'scripts', 'unicorn_emulate_vectors.py'))
uve = importlib.util.module_from_spec(spec)
spec.loader.exec_module(uve)

from unicorn.arm64_const import UC_ARM64_REG_X8

# Arena config layout recovered from SplitField.c's init stores.
ARENA = {
    0x08C: ('splitCellCollideMs', 30),
    0x07C: ('velocityMultiplier', 106.06601717),
    0x080: ('inputFactorPow', -0.45),
    0xEC:  ('velocityMultiplierAdvantage', 1.3),
    0xF0:  ('velocityMultiplierGlobal', 0.8),
    0xF4:  ('velocityMaximum', 30),
    0x100: ('velocityFunctionUpperLimit', 50),
    0x104: ('velocityFunctionGrowthFactor', 0.05),
    0x108: ('velocityFunctionSteepnessFactor', 0.42),
    0x1F0: ('halfSizeForSplitting', 0.707106781186547),
    0x1F4: ('timeToMergeBackMs', 30000),
    0x1FC: ('mitosisPositionFactor', 20),
}

# Same mass set as AgarGoldenVectors.json / AgarArm64EmulatedVectors.json.
MASSES = [10.0, 18.0, 32.0, 36.0, 100.0, 134.0, 500.0, 2500.0, 10000.0, 20000.0]


def build_arena(em, game_type):
    arena = em.alloc(0x400, 0x100)
    em.uc.mem_write(arena, b'\x00' * 0x400)
    for off, (_name, value) in ARENA.items():
        em.uc.mem_write(arena + off, struct.pack('<f', float(value)))
    # The GameMode virtual call returns the game type; patch the fake object's
    # code so the type-6 branch can be exercised too.
    obj = getattr(em, '_fake_mode_obj', None)
    if obj is None:
        # force the stub to build it once (it writes the shared_ptr to X8)
        out_ptr = em.alloc(16, 16)
        em.uc.reg_write(UC_ARM64_REG_X8, out_ptr)
        em._stub_game_mode_shared_ptr(em.uc)
        obj = em._fake_mode_obj
    vt = struct.unpack('<Q', em.uc.mem_read(obj, 8))[0]
    code = em.alloc(16)
    em.uc.mem_write(code, struct.pack('<II', 0x52800000 | (game_type & 0xFFFF), 0xD65F03C0))
    em.uc.mem_write(vt, struct.pack('<Q', code))
    return arena


def build_cell(em, size):
    cell = em.alloc(0x100, 0x40)
    em.uc.mem_write(cell, b'\x00' * 0x100)
    em.uc.mem_write(cell + 0x0C, struct.pack('<f', size))
    holder = em.alloc(16, 16)
    em.uc.mem_write(holder, struct.pack('<Q', cell))
    return cell, holder


def main():
    em = uve.AgarArm64Emulator()

    print('== classic arena (game type != 6): sub_100047320(arena, &child, size) ==')
    arena = build_arena(em, game_type=1)
    worst = 0.0
    rows = []
    for mass in MASSES:
        radius = math.sqrt(mass) * 10.0
        child_size = radius * 0.707106781186547   # halfSizeForSplitting
        _cell, holder = build_cell(em, child_size)
        raw = em._call_raw(0x100047320, args=[arena, holder],
                           fargs=[child_size], ret_type='f32')
        got = float(raw)
        want = 106.06601717 * (child_size ** -0.45)
        err = abs(got - want) / max(1e-9, abs(want))
        worst = max(worst, err)
        rows.append((mass, child_size, got, want, got * 20.0))
        print('  parentMass %8.0f childSize %10.4f  binary %12.5f  '
              'velocityMultiplier*pow(s,p) %12.5f  x20 %10.3f  rel %.2e'
              % (mass, child_size, got, want, got * 20.0, err))

    print('\n== Solo Levelling arena (game type == 6) ==')
    arena6 = build_arena(em, game_type=6)
    for mass in (10.0, 100.0, 2500.0):
        radius = math.sqrt(mass) * 10.0
        child_size = radius * 0.707106781186547
        _cell, holder = build_cell(em, child_size)
        raw = em._call_raw(0x100047320, args=[arena6, holder],
                           fargs=[child_size], ret_type='f32')
        got = float(raw)
        want = min(50.0 * (1.0 - math.exp(-0.05 * (child_size ** 0.42))) * 0.8, 30.0)
        print('  parentMass %8.0f  binary %10.5f  formula %10.5f  diff %.2e'
              % (mass, got, want, abs(got - want)))

    print('\nclassic worst relative error vs velocityMultiplier*pow(size, inputFactorPow): %.3e' % worst)
    print('the harness multiplies the raw return by 20 (baseVelocityCompensation)')
    print('=> a split child launches at its normal steering speed, not an impulse.')

    fixture = {
        'metadata': {
            'generator': 'Build/emulate_split_launch.py',
            'binary': 'agar.io (Mach-O ARM64, Unicorn Engine execution)',
            'function': 'sub_100047320 (0x100047320), classic branch',
            'notes': [
                'sub_100046FE8 stores *(newCell+0x18) = sub_100047320(arena, &child, childSize)',
                'childSize = parentSize * halfSizeForSplitting (0.707106781186547)',
                'the harness scales the raw return by baseVelocityCompensation (20)',
            ],
        },
        'halfSizeForSplitting': 0.707106781186547,
        'splitLaunchVectors': [
            {
                'parentMass': mass,
                'childSize': child_size,
                'binaryRaw': got,
                'binaryScaled': got * 20.0,
                'formula': 106.06601717 * (child_size ** -0.45),
            }
            for mass, child_size, got, _want, scaled in rows
        ],
    }
    out = os.path.join(ROOT, 'Tests', 'AgarParityTests', 'Fixtures',
                       'AgarSplitLaunchVectors.json')
    with open(out, 'w', encoding='utf-8') as fh:
        json.dump(fixture, fh, indent=2)
    print('wrote', out)
    return 0


if __name__ == '__main__':
    sys.exit(main())