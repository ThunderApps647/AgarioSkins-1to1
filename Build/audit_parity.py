"""Retail-vs-clone gameplay constant audit.

Reads every `Default Settings - Gameplay` row out of the bundled original IPA
(`GameConfiguration.json` + `ValueMap.json`) and checks it against the Swift
constants in `OriginalGameplay.swift`. Also audits `Default Settings - Controls`
and the mass-decay bounds of `Offline Mode - Settings`.

Exits non-zero when a retail key is missing from the clone or holds a different
value. Millisecond keys (`*Ms`) are compared against `*Seconds` clone constants
with a 1e-3 scale so the two units cannot silently drift apart.
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RETAIL = os.environ.get(
    'AGAR_RETAIL_IPA',
    r'C:\Users\Hudson\Downloads\io game recovery\original_ipa\Payload\agar.io.app')

SECTIONS = [
    'Default Settings - Gameplay',
    'Default Settings - Controls',
    'Offline Mode - Settings',
]

# Retail key -> clone constant name. Anything not listed is reported as missing.
EXPECTED = {
    # Default Settings - Gameplay
    'baseRadius': 'baseRadius',
    'minRadiusToShoot': 'minRadiusToShoot',
    'minRadiusToSplit': 'minRadiusToSplit',
    'foodBaseRadius': 'foodBaseRadius',
    'shotMassBaseRadius': 'shotMassBaseRadius',
    'virusBaseRadius': 'virusBaseRadius',
    'virusSplitRadius': 'virusSplitRadius',
    'virusEdgeRadiusMultiplier': 'virusEdgeRadiusMultiplier',
    'velocityMultiplier': 'velocityMultiplier',
    'inputFactorPow': 'inputFactorPow',
    'baseVelocityCompensation': 'baseVelocityCompensation',
    'cellDeceleration': 'cellDeceleration',
    'onSplitVelocity': 'onSplitVelocity',
    'onShootFoodVelocity': 'onShootFoodVelocity',
    'directionAngleVariation': 'directionAngleVariation',
    'spawnFoodVelocityVariation': 'spawnFoodVelocityVariation',
    'minVelocityToMove': 'minVelocityToMove',
    'mitosisPositionFactor': 'mitosisPositionFactor',
    'splitCellCollideMs': 'splitCellCollideSeconds',
    'timeToMergeBackMs': 'timeToMergeBackSeconds',
    'scaleFactorForEating': 'scaleFactorForEating',
    'scaleFactorForMergingBack': 'scaleFactorForMergingBack',
    'overlapRatioForEating': 'overlapRatioForEating',
    'maxMagnitudeFactor': 'maxMagnitudeFactor',
    'percentageOfCellToSquash': 'percentageOfCellToSquash',
    'cameraScaleSnapRate': 'cameraScaleSnapRate',
    'cameraPositionSnapRate': 'cameraPositionSnapRate',
    'zoomMultiplier': 'zoomMultiplier',
    'minZoomValue': 'minZoomValue',
    'arenaSideLength': 'arenaSideLength',
    'halfSizeForSplitting': 'halfSizeForSplitting',
    'timeToSendDirection': 'timeToSendDirectionSeconds',
    'angleToSendDirection': 'angleToSendDirectionDegrees',
    'leaderboardSize': 'leaderboardSize',
    'maxFoodSpawnsPerTick': 'maxFoodSpawnsPerTick',
    'shotMassEatBackCooldownMs': 'shotMassEatBackCooldownSeconds',
    'timeToDieMs': 'timeToDieSeconds',
    'cooldownForShootButton': 'cooldownForShootButtonSeconds',
    'cooldownForSplitButton': 'cooldownForSplitButtonSeconds',
    'domainLoginBonusMass': 'domainLoginBonusMass',
    'emojiDisplayDuration': 'emojiDisplaySeconds',
    'emojiDisplayCooldownDuration': 'emojiDisplayCooldownSeconds',
    'maxPriorityEmojisInSelector': 'maxPriorityEmojisInSelector',
    'emojiFadeInDurationPercentage': 'emojiFadeInDurationPercentage',
    'emojiFadeOutDurationPercentage': 'emojiFadeOutDurationPercentage',
    'foodPerArenaAreaUnit': 'foodPerArenaAreaUnit',
    'virusPerArenaAreaUnit': 'virusPerArenaAreaUnit',
    'radiusDecayRate': 'radiusDecayRate',
    'radiusDecayMultiplier': 'radiusDecayMultiplier',
    'mysterySkinGlowInterval': 'mysterySkinGlowInterval',
    'mysterySkinEatInterval': 'mysterySkinEatInterval',
    'mysterySkinAnimationFramesToSkip': 'mysterySkinAnimationFramesToSkip',
    'spineTextureCacheCapacity': 'spineTextureCacheCapacity',
    # Default Settings - Controls
    'cellSnapRate': 'cellSnapRate',
    'aimSnapRate': 'aimSnapRate',
    'softTouchDistance': 'softTouchDistance',
    'interpolationModifier': 'interpolationModifier',
    'aimMinVariationStep': 'aimMinVariationStep',
    'aimMinAngleVariationStep': 'aimMinAngleVariationStep',
    # Offline Mode - Settings (mass decay bounds)
    'arenaSizeRatio': 'offlineArenaSizeRatio',
    'maxCellRadius': 'offlineMaxCellRadius',
    'baseRadiusForAdaptedDecay': 'offlineBaseRadiusForAdaptedDecay',
    'maxDecayRateForPlayer': 'offlineMaxDecayRateForPlayer',
    'maxDecayRateForBots': 'offlineMaxDecayRateForBots',
}

# Keys the retail config expresses in milliseconds but the clone models in seconds.
MS_KEYS = {k for k in EXPECTED if k.endswith('Ms')} | {
    'cooldownForShootButton', 'cooldownForSplitButton'}


def retail_config():
    gc = json.load(open(os.path.join(RETAIL, 'GameConfiguration.json'), encoding='utf-8'))['gameConfig']
    vm = json.load(open(os.path.join(RETAIL, 'ValueMap.json'), encoding='utf-8'))['valueMap']
    out = {}
    for section in SECTIONS:
        for row in gc.get(section, []):
            key = row.get('key', {}).get('_value')
            if key not in EXPECTED:
                continue
            value = None
            for slot in ('value', 'free_for_all', 'default'):
                cell = row.get(slot)
                if isinstance(cell, dict):
                    if '_key' in cell:
                        value = vm.get(cell['_key'], cell['_key'])
                    elif '_value' in cell:
                        value = cell['_value']
                    if value is not None:
                        break
            out[key] = value
    return out


def clone_constants():
    src = open(os.path.join(ROOT, 'OriginalGameplay.swift'), encoding='utf-8').read()
    out = {}
    for m in re.finditer(r'static let (\w+)\s*(?::\s*[\w<>\[\]\.\(\)]+)?\s*=\s*([^\n/]+)', src):
        name, expr = m.group(1), m.group(2).strip()
        nums = re.findall(r'-?\d+\.?\d*(?:[eE]-?\d+)?', expr)
        if not nums:
            continue
        try:
            out[name] = float(nums[-1])
        except ValueError:
            pass
    return out


def main():
    retail = retail_config()
    clone = clone_constants()
    missing, mismatch, ok = [], [], 0
    for key, value in sorted(retail.items()):
        expect = EXPECTED[key]
        if expect not in clone:
            missing.append((key, expect))
            continue
        got = clone[expect]
        want = float(value) * (0.001 if key in MS_KEYS else 1.0)
        if abs(got - want) > max(1e-9, abs(want) * 1e-9):
            mismatch.append((key, value, expect, got, want))
        else:
            ok += 1
    print('retail keys audited : %d' % len(retail))
    print('clone constants hit : %d' % ok)
    print('MISSING clone const : %d' % len(missing))
    for k, n in missing:
        print('  retail %s -> no clone constant %s' % (k, n))
    print('MISMATCHES          : %d' % len(mismatch))
    for k, v, n, got, want in mismatch:
        print('  retail %s = %s | clone %s = %r (want %r)' % (k, v, n, got, want))
    return 1 if (missing or mismatch) else 0


if __name__ == '__main__':
    sys.exit(main())