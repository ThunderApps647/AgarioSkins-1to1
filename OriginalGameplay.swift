import CoreGraphics
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Values recovered from the original client's `GameConfiguration.json` and
/// `ValueMap.json`. Simulation code uses seconds; the original configuration's
/// velocity values are expressed per 20 Hz gameplay tick.
enum OriginalGameplay {
    static let arenaSideLength: Double = 11180
    static let arenaSideLengthCGFloat: CGFloat = 11180
    /// `Offline Mode - Settings`: `arenaSizeRatio = 0.5` -> `round(arenaSideLength * sqrt(0.5))` = `7905` (`0x10003f48c`).
    static let offlineArenaSizeRatio: Double = 0.5
    static let offlineArenaSideLength: CGFloat = CGFloat(Int((arenaSideLength * sqrt(offlineArenaSizeRatio)).rounded()))
    /// Arena population per world area unit (`Default Settings - Gameplay`):
    /// `foodPerArenaAreaUnit` = 1.0005e-05, `virusPerArenaAreaUnit` = 2.5e-07.
    /// `SplitField.c:2099-2102` turns them into counts with
    /// `round(virus * side^2)` (`vcvtas`) and `floor(food * side^2)` (`vrndm`).
    static let foodPerArenaAreaUnit: Double = 1.0005e-05
    static let virusPerArenaAreaUnit: Double = 2.5e-07
    /// `roundTiesAway(virusPerArenaAreaUnit * side * side)` — ARM64 `vcvtas_u32_f32`.
    static func arenaVirusCount(side: Int) -> Int {
        Int((virusPerArenaAreaUnit * Double(side) * Double(side)).rounded())
    }
    /// `floor(foodPerArenaAreaUnit * side * side)` — ARM64 `vrndm_f32` (round toward -inf).
    static func arenaFoodCount(side: Int) -> Int {
        Int((foodPerArenaAreaUnit * Double(side) * Double(side)).rounded(.down))
    }
    /// Offline world (`Offline Mode - Settings`, `arenaSizeRatio` = 0.5) derived
    /// from the same retail formulas: 625 pellets, 16 viruses on a 7905 side.
    static let offlineFoodCount: Int = arenaFoodCount(side: Int(offlineArenaSideLength))
    static let offlineVirusCount: Int = arenaVirusCount(side: Int(offlineArenaSideLength))

    static let baseRadius: Double = 31.6227766016837
    static let minRadiusToShoot: Double = 56.56854249
    static let minRadiusToSplit: Double = 60
    static let foodBaseRadius: Double = 10
    static let shotMassBaseRadius: Double = 40
    static let shotMassBaseRadiusCGFloat: CGFloat = 40
    static let virusBaseRadius: Double = 100.01
    static let virusSplitRadius: Double = 141.421356237
    static let virusEdgeRadiusMultiplier: Double = 0.02

    static let velocityMultiplier: Double = 106.06601717
    static let inputFactorPow: Double = -0.45
    static let baseVelocityCompensation: Double = 20
    static let cellDeceleration: Double = 0.87965
    static let onSplitVelocity: Double = 100
    static let onShootFoodVelocity: Double = 100
    static let directionAngleVariation: Double = 0.2
    static let spawnFoodVelocityVariation: Double = 0.2
    static let minVelocityToMove: Double = 0.01

    /// How long a split piece keeps its launch velocity before steering resumes.
    ///
    /// Retail's split child has no impulse object (`+0x38 = NULL` from the ctor
    /// `sub_10004615c`); `sub_100046FE8` stores only `+0x18 = speed(childRadius)` and
    /// the integrator moves it on `direction(+0x24) x speed(+0x18)`. The Swift has to
    /// fake that persistent direction with `velocity`, so this window is the closest
    /// match to the real behaviour - long enough that the pieces visibly separate,
    /// short enough that the player keeps control. NOT binary-derived.
    static let splitLaunchSeconds: Double = 0.35

    /// Gold star pickup spin rate (radians/second).
    static let tokenSpinRadiansPerSecond: Double = 1.1
    /// Split child offset from the parent centre (`mitosisPositionFactor` = 20).
    static let mitosisPositionFactor: Double = 20
    /// `splitCellColideMs` = 30: new pieces ignore their parent for 30 ms.
    static let splitCellCollideSeconds: TimeInterval = 0.03
    /// `timeToMergeBackMs` = 30000, plus the per-mass term used by the server.
    static let timeToMergeBackSeconds: TimeInterval = 30

    // MARK: - `Default Settings - Gameplay` keys not previously modelled
    /// `halfSizeForSplitting` = sqrt(0.5). `sub_100046FE8` scales the parent's size
    /// (`*(cell+12) *= a4`) and creates the new piece at `mass * a4`, so a literal
    /// split halves both masses (`SplitField.c:2252` reads the key into `a1+496`).
    static let halfSizeForSplitting: Double = 0.707106781186547
    /// `timeToSendDirection` = 0.04 s / `angleToSendDirection` = 60 deg: online
    /// direction-packet throttle in `ControlsWidget` / arena view.
    static let timeToSendDirectionSeconds: Double = 0.04
    static let angleToSendDirectionDegrees: Double = 60
    /// `leaderboardSize` = 5 rows in the HUD leaderboard (`SplitField.c:1252`).
    static let leaderboardSize: Int = 5
    /// `maxFoodSpawnsPerTick` = 100 pellets respawned per tick (`SplitField.c:2071`).
    static let maxFoodSpawnsPerTick: Int = 100
    /// `shotMassEatBackCooldownMs` = 1000: ejected mass is immune to being eaten
    /// for one second after it leaves the cell.
    static let shotMassEatBackCooldownSeconds: TimeInterval = 1.0
    /// `timeToDieMs` = 2000: death sequence length.
    static let timeToDieSeconds: TimeInterval = 2.0
    /// `cooldownForSplitButton` = 5 ms and `cooldownForShootButton` = 60 ms
    /// (`ControlsWidget` `_splitCooldown` / `_shootCooldown`, `SplitEntry.c:62-86`).
    static let cooldownForSplitButtonSeconds: TimeInterval = 0.005
    static let cooldownForShootButtonSeconds: TimeInterval = 0.06
    /// `domainLoginBonusMass` = 5 spawn mass bonus from a logged-in domain.
    static let domainLoginBonusMass: Double = 5
    /// Emote / emoji widget timing: 3 s display, 3 s cooldown, 3 priority emojis
    /// in the selector, and 0% fade in / out.
    static let emojiDisplaySeconds: TimeInterval = 3
    static let emojiDisplayCooldownSeconds: TimeInterval = 3
    static let maxPriorityEmojisInSelector: Int = 3
    static let emojiFadeInDurationPercentage: Double = 0
    static let emojiFadeOutDurationPercentage: Double = 0
    /// Mystery-skin shop cadence: glow every 3 eats, animation skips 2 frames.
    static let mysterySkinGlowInterval: Double = 3
    static let mysterySkinEatInterval: Double = 3
    static let mysterySkinAnimationFramesToSkip: Int = 2
    /// `spineTextureCacheCapacity` = 12 cached Spine textures.
    static let spineTextureCacheCapacity: Int = 12
    /// `radiusDecayRate` = 0.99998 and `radiusDecayMultiplier` = 50: the mass-decay
    /// curve used by `sub_10004B844` + `sub_10004BFC8`.
    static let radiusDecayRate: Double = 0.99998
    static let radiusDecayMultiplier: Double = 50
    /// `Offline Mode - Settings` mass decay bounds: decay starts above
    /// `baseRadiusForAdaptedDecay` = 200 and saturates at `maxCellRadius` = 1500,
    /// reaching `maxDecayRateForPlayer` = 0.99922 (bots never decay: 1.0).
    static let offlineBaseRadiusForAdaptedDecay: Double = 200
    static let offlineMaxCellRadius: Double = 1500
    static let offlineMaxDecayRateForPlayer: Double = 0.99922
    static let offlineMaxDecayRateForBots: Double = 1.0

    // MARK: - `Default Settings - Controls`
    /// Retail control feel: `cellSnapRate` = 0.35, `aimSnapRate` = 0.28,
    /// `softTouchDistance` = 5, `interpolationModifier` = 1.1,
    /// `aimMinVariationStep` = 0.2, `aimMinAngleVariationStep` = 0.2,
    /// `useRapidFireMode` = YES.
    static let cellSnapRate: Double = 0.35
    static let aimSnapRate: Double = 0.28
    static let softTouchDistance: Double = 5
    static let interpolationModifier: Double = 1.1
    static let aimMinVariationStep: Double = 0.2
    static let aimMinAngleVariationStep: Double = 0.2
    static let useRapidFireMode: Bool = true
    /// `maxNumberOfCellsPerOwnerId` = 16: hard cap on split pieces per player
    /// (`GameplaySettings.mMaxPlayerCells`, `SplitEntry.c:48-52`).
    static let maxNumberOfCellsPerOwnerId: Int = 16

    static let scaleFactorForEating: Double = 0.866
    /// Cell must be this much heavier than a virus to eat it (`1 / 0.866^2`).
    static let eatMassRatio: Double = 1.0 / (scaleFactorForEating * scaleFactorForEating)
    static let scaleFactorForMergingBack: Double = 0.999
    static let overlapRatioForEating: Double = 0.5
    /// The minimum `((rA + rB) - dist) * 0.5 / rB` for any pair interaction,
    /// including the same-owner merge. The f32 at 0x102769de4, read as the `fcmp`
    /// operand at 0x10004d040 (`fcmp s8, s0 ; b.le -> skip`).
    static let mergeOverlapRatioThreshold: Double = 0.01

    // MARK: Minimap colours (`Slice_Visual - Minimap.plist`)
    //
    // Retail's minimap colours are NOT in GameConfiguration.json or ValueMap.json.
    // They live in the bundle's `Slice_Visual - Minimap.plist`, a 5-row binary
    // plist of the same `{key:{_value},value:{_value}}` shape the config JSON rows
    // use, and `setupMinimapFrame` (0x1000c6d50) reads exactly these five keys -
    // `minimapFillColor` at 0x10230585a, `Visual - Minimap` at 0x10230586b,
    // `minimapOutlineColor` at 0x10230587c, `safeAreaOutlineColor` at
    // 0x1023058af, `dangerAreaFillColor` at 0x1023058c4 and
    // `dangerAreaOutlineColor` at 0x1023058d8 - the last two alongside
    // `setupSafeArea` (0x1000c6ae8) and `setupDangerArea` (0x1000c6af0).
    //
    // The string format is `0xRRGGBBAA`: RGB in the high 24 bits, alpha in the
    // low byte. `dangerAreaOutlineColor = 0xff0000ff` (opaque red) and
    // `safeAreaOutlineColor = 0x00ff00ff` (opaque green) fix the byte order, since
    // a fill/outline pair of (red, green) is the only reading that makes sense.
    //
    // The port's minimap used an invented `mcfs-gray` frame at 0.42 opacity and a
    // white 0.18 grid, matching none of these.
    struct MinimapPalette {
        // `setupSafeArea` (0x1000c7044) and `setupMinimapFrame` (0x1000c6d50) both end
        // in `bl #0x1000b53a0`, which is `parseHexInt` then **`rev w0, w0`** - a
        // 32-bit byte reversal. So the stored ARGB int is the plist string byte-swapped,
        // not the string read big-endian:
        //   0x00000040 -> 0x40000000  A=0x40 R=0    G=0    B=0
        //   0xffffff40 -> 0x40ffffff  A=0x40 R=0xff G=0xff B=0xff
        //   0xff000040 -> 0x400000ff  A=0x40 R=0    G=0    B=0xff   <-- BLUE, not red
        //   0xff0000ff -> 0xff0000ff  A=0xff R=0    G=0    B=0xff   <-- opaque blue
        //   0x00ff00ff -> 0xff00ff00  A=0xff R=0    G=0xff B=0x00   <-- opaque green
        // The fill/outline pair was already right; the danger pair was not - it is
        // BLUE, and its outline is opaque while its fill is translucent.
        static let fill = Color(red: 0.0, green: 0.0, blue: 0.0, opacity: 64.0 / 255.0)
        static let outline = Color(red: 1.0, green: 1.0, blue: 1.0, opacity: 64.0 / 255.0)
        static let dangerFill = Color(red: 0.0, green: 0.0, blue: 1.0, opacity: 64.0 / 255.0)
        static let dangerOutline = Color(red: 0.0, green: 0.0, blue: 1.0, opacity: 1.0)
        static let safeOutline = Color(red: 0.0, green: 1.0, blue: 0.0, opacity: 1.0)
    }
    static let maxMagnitudeFactor: Double = 1.5
    static let percentageOfCellToSquash: CGFloat = 0.4

    // BaseArenaView camera constants (`agar.io` `0x100374bbc..0x10037579c`)
    static let cameraScaleSnapRate: CGFloat = 0.07
    static let cameraPositionSnapRate: CGFloat = 0.315
    static let zoomMultiplier: CGFloat = 1.5
    static let minZoomValue: CGFloat = 0.05

    /// Screen-point multiplier (`h / designH`) for world camera zoom:
    /// iPhone uses FixedHeight 320pt; iPad uses FixedWidth 768pt (`AppDelegate` `0x1002a714c`).
    static func arenaScreenScale(for viewportSize: CGSize, isPhoneOverride: Bool? = nil) -> CGFloat {
        let w = max(viewportSize.width, 1)
        let h = max(viewportSize.height, 1)
        #if canImport(UIKit)
        let isPhone = isPhoneOverride ?? (UIDevice.current.userInterfaceIdiom != .pad)
        #else
        let isPhone = isPhoneOverride ?? true
        #endif
        let designH: CGFloat = isPhone ? 320.0 : (768.0 * (h / w))
        return h / max(designH, 1)
    }

    static func calculateZoom(totalRadius: CGFloat,
                              cellCount: Int,
                              viewportSize: CGSize,
                              customZoomMultiplier: CGFloat = 1.0,
                              isPhoneOverride: Bool? = nil) -> CGFloat {
        let w = max(viewportSize.width, 1)
        let h = max(viewportSize.height, 1)
        #if canImport(UIKit)
        // BaseArenaView::calculateWindowHeight (`0x10037506c`): only deviceType == 0 (iPhone)
        // divides windowHeight by `(winW/winH)/zoomMultiplier`; iPad uses FixedWidth `768 * (h / w)`.
        let isPhone = isPhoneOverride ?? (UIDevice.current.userInterfaceIdiom != .pad)
        #else
        let isPhone = isPhoneOverride ?? true
        #endif
        let designH: CGFloat = isPhone ? 320.0 : (768.0 * (h / w))
        let designW = isPhone ? (designH * (w / h)) : 768.0
        let screenScale = h / max(designH, 1)
        let phoneRatio = isPhone ? ((designW / designH) / zoomMultiplier) : 1.0
        let windowHeight = designH / max(phoneRatio, 0.001)
        let rEff = max(totalRadius, CGFloat(baseRadius))
        let n = CGFloat(max(1, cellCount))
        let scaleFactor = pow(n, 0.1)
        let maxScaleFactor = pow(n, 0.32)
        let minZoom = max(minZoomValue, (0.37 * windowHeight * maxScaleFactor) / rEff)
        let q = windowHeight / (42.0 * rEff)
        let cocosZoom = min(pow(max(q, 0.0001), 0.4) * scaleFactor, minZoom)
        return cocosZoom * screenScale * customZoomMultiplier
    }

    /// `JoystickView::initWithEaseFactor:` (`0x1000e2b1c`): iPad sizes joystick from physical inch height
    /// (`1.04434"` bg, `0.5446"` stick); iPhone scales native `82x82` / `42.5x42.5` Controls sprites by `uiScale`.
    static func joystickMetrics(for viewportSize: CGSize, uiScale s: CGFloat, isPhoneOverride: Bool? = nil) -> (bgSide: CGFloat, knobSide: CGFloat, maxRadius: CGFloat) {
        #if canImport(UIKit)
        let isPhone = isPhoneOverride ?? (UIDevice.current.userInterfaceIdiom != .pad)
        #else
        let isPhone = isPhoneOverride ?? true
        #endif
        if !isPhone {
            // Standard iPad Retina density is 264 ppi / 2x = 132 pt/inch; a 13" Pro panel
            // is the same pt/inch, so the joystick stays a physical 1.04" on every iPad.
            let ptPerInch: CGFloat = 132.0
            let bg = CGFloat(1.04434) * ptPerInch
            let knob = CGFloat(0.5446) * ptPerInch
            let maxR = bg * 0.5 - knob * 0.25
            return (bg, knob, maxR)
        }
        let bg = 82.0 * s
        let knob = 42.5 * s
        let maxR = bg * 0.5 - knob * 0.25
        return (bg, knob, maxR)
    }

    /// Screen-normalised input distance (`0x1000b5550` + `0x10003f470`): `sqrt(500000 / aspect) / 1.5`.
    static func inputDistance(for viewportSize: CGSize) -> CGFloat {
        let w = max(viewportSize.width, 1)
        let h = max(viewportSize.height, 1)
        let aspect = max(w, h) / min(w, h)
        let normH = CGFloat(sqrt(500_000.0 / Double(aspect)))
        return normH / CGFloat(maxMagnitudeFactor)
    }

    /// Arena zoom in the normalised `normH` space used for `worldReach = inputDistance / arenaZoom`.
    static func arenaZoomForInput(totalRadius: CGFloat, cellCount: Int, viewportSize: CGSize) -> CGFloat {
        let w = max(viewportSize.width, 1)
        let h = max(viewportSize.height, 1)
        let aspect = max(w, h) / min(w, h)
        let normH = CGFloat(sqrt(500_000.0 / Double(aspect)))
        let rEff = max(totalRadius, CGFloat(baseRadius))
        let n = CGFloat(max(1, cellCount))
        let scaleFactor = pow(n, 0.1)
        let maxScaleFactor = pow(n, 0.32)
        let minZoom = max(minZoomValue, (0.37 * normH * maxScaleFactor) / rEff)
        let q = normH / (42.0 * rEff)
        return min(pow(max(q, 0.0001), 0.4) * scaleFactor, minZoom)
    }

    /// `BaseArenaView::calcPlayerCellsMassCenter` (`0x100375878`): weights by cell radius, not mass.
    static func radiusWeightedCenter(positionsAndRadii: [(CGPoint, CGFloat)]) -> CGPoint {
        var totalR: CGFloat = 0
        var sumX: CGFloat = 0
        var sumY: CGFloat = 0
        for (pos, r) in positionsAndRadii {
            let w = max(r, 0.001)
            totalR += w
            sumX += pos.x * w
            sumY += pos.y * w
        }
        guard totalR > 0 else { return .zero }
        return CGPoint(x: sumX / totalR, y: sumY / totalR)
    }

    static func radius(forMass mass: Double) -> Double {
        sqrt(max(mass, 0)) * 10
    }

    static func radius(forMass mass: CGFloat) -> CGFloat {
        sqrt(max(mass, 0)) * 10
    }

    static func mass(forRadius radius: Double) -> Double {
        radius * radius / 100
    }

    static func speed(forRadius radius: Double) -> Double {
        velocityMultiplier * pow(max(radius, 0.01), inputFactorPow) * baseVelocityCompensation
    }

    static func speed(forMass mass: Double) -> Double {
        speed(forRadius: radius(forMass: mass))
    }

    static func speed(forMass mass: CGFloat) -> CGFloat {
        CGFloat(speed(forMass: Double(mass)))
    }

    static var minSplitMass: Double { mass(forRadius: minRadiusToSplit) }
    static var minEjectMass: Double { mass(forRadius: minRadiusToShoot) }
    static var ejectPelletMass: Double { mass(forRadius: shotMassBaseRadius) }
    static var virusBaseMass: Double { mass(forRadius: virusBaseRadius) }
    static var virusSplitMass: Double { mass(forRadius: virusSplitRadius) }

    static var splitImpulsePerSecond: Double { onSplitVelocity * baseVelocityCompensation }
    static var ejectImpulsePerSecond: Double { onShootFoodVelocity * baseVelocityCompensation }

    /// Points per design unit, `CCGLView initWithPointBound:` (`h / designH`).
    static func screenScale(for size: CGSize, isPhoneOverride: Bool? = nil) -> CGFloat {
        let w = max(size.width, 1)
        let h = max(size.height, 1)
        #if canImport(UIKit)
        let isPhone = isPhoneOverride ?? (UIDevice.current.userInterfaceIdiom != .pad)
        #else
        let isPhone = isPhoneOverride ?? true
        #endif
        let designH: CGFloat = isPhone ? 320.0 : (768.0 * (h / w))
        return h / max(designH, 1)
    }

    /// Retail's arena `_zoom` - `BaseArenaView` ivar +0x0520.
    ///
    /// Written at 0x100375b70 as `calculateZoom:cellAmount: * 1.52381`, where the
    /// multiplier is the f32 constant at 0x1027a7a10 = 1.5238100290298462 and the
    /// multiplicand is retail's own design-unit zoom. `calcCellVertexCount`
    /// (0x1003a590c) then multiplies the cell radius by `-[self zoom]` (which is
    /// `_zoom`) to get the polygon count, so **this** is the LOD multiplier - not the
    /// render zoom, which is points-per-world-unit (`cocosZoom * screenScale`).
    ///
    /// The port had been feeding the render zoom (`box.zoom`) to the LOD, which is
    /// `screenScale` times too large on a phone (852/320 = 2.66 on an iPhone 15 Pro
    /// portrait). That is 2.66x retail's polygon count for cells and 2.66x retail's
    /// spike count for viruses at every zoom, which is the "dynamic spikes thing on
    /// viruses isn't right" report.
    static let arenaZoomMultiplier: Double = 1.5238100290298462

    /// Retail's `_zoom` for the given camera state. Pass this to the LOD, never the
    /// render zoom.
    static func arenaLodZoom(totalRadius: CGFloat,
                             cellCount: Int,
                             viewportSize: CGSize,
                             customZoomMultiplier: CGFloat = 1.0,
                             isPhoneOverride: Bool? = nil) -> CGFloat {
        let renderZoom = calculateZoom(totalRadius: totalRadius,
                                       cellCount: cellCount,
                                       viewportSize: viewportSize,
                                       customZoomMultiplier: customZoomMultiplier,
                                       isPhoneOverride: isPhoneOverride)
        let perDesignUnit = renderZoom / (screenScale(for: viewportSize, isPhoneOverride: isPhoneOverride) * customZoomMultiplier)
        return perDesignUnit * arenaZoomMultiplier
    }

    static func impulseDecay(dt: Double) -> Double {
        // Exact `agar.io` ARM64 (`0x10004c4c4`): factor = 1.0 - baseVelocityCompensation * (1.0 - cellDeceleration) * dt
        return max(0.0, 1.0 - baseVelocityCompensation * (1.0 - cellDeceleration) * dt)
    }

    static func impulseDecay(dt: CGFloat) -> CGFloat {
        CGFloat(impulseDecay(dt: Double(dt)))
    }

    /// Screen-point scale matching `AppDelegate` (`0x1002a714c`) + `CCGLView initWithPointBound:`:
    /// iPhone uses FixedHeight `320` (clamped by `480` width); iPad uses FixedWidth `768` (`w / 768.0`).
    /// `-[BaseArenaView zoom]` (0x100376f2c) returns `_windowHeight`, a fixed
    /// normalised window height, not the camera zoom.  `calcCellVertexCount`
    /// multiplies the cell radius by this value, so ring resolution must not
    /// shrink when the camera zooms out.  iPhone divides the unit window height
    /// by `(w/h) / zoomMultiplier`; iPad leaves it at 1.
    static func softBodyZoom(for size: CGSize, isPhoneOverride: Bool? = nil) -> CGFloat {
        #if canImport(UIKit)
        let isPhone = isPhoneOverride ?? (UIDevice.current.userInterfaceIdiom != .pad)
        #else
        let isPhone = isPhoneOverride ?? true
        #endif
        guard isPhone else { return 1.0 }
        let w = max(size.width, 1)
        let h = max(size.height, 1)
        let phoneRatio = (max(w, h) / min(w, h)) / zoomMultiplier
        return 1.0 / max(phoneRatio, 0.001)
    }

    static func uiScale(for size: CGSize, isPhoneOverride: Bool? = nil) -> CGFloat {
        let w = max(size.width, 1)
        let h = max(size.height, 1)
        #if canImport(UIKit)
        let isPhone = isPhoneOverride ?? (UIDevice.current.userInterfaceIdiom != .pad)
        #else
        let isPhone = isPhoneOverride ?? true
        #endif
        // iPhone: the CCBI HUD canvas is 480x320 (aspect-fit, so h/320 on tall phones).
        // iPad: the same widgets are authored against a 400-pt-tall canvas — verified
        // against the retail 11" iPad capture (1194x834): the 39.1724-pt emote toggle
        // and pause button both rasterise 81.5 pt wide, i.e. 834/400 = 2.085. The old
        // min(h/320, w/480) rule produced 2.4875 there (~20% oversized HUD).
        let s = isPhone ? min(h / 320.0, w / 480.0) : (h / 400.0)
        return max(0.5, s)
    }

    /// Resource scale factor (`sub_100B0465C`): `0.46875` (`15/32`) on iPhone, `1.0` on iPad.
    static func resourceScaleFactor(isPhoneOverride: Bool? = nil) -> CGFloat {
        #if canImport(UIKit)
        let isPhone = isPhoneOverride ?? (UIDevice.current.userInterfaceIdiom != .pad)
        #else
        let isPhone = isPhoneOverride ?? true
        #endif
        return isPhone ? 0.46875 : 1.0
    }

    static func menuBackgroundSpritePath(for size: CGSize) -> String {
        let aspect = max(size.width, 1) / max(size.height, 1)
        if aspect <= 1.48 {
            return "GeneratedAssets/images/Bundle/Background/background-ipadpro.png"
        }
        if aspect >= 1.95 {
            return "GeneratedAssets/images/Bundle/Background/backgroundSuperWide.png"
        }
        if aspect >= 1.65 {
            return "GeneratedAssets/images/Bundle/Background/backgroundWide.png"
        }
        return "GeneratedAssets/images/Bundle/Background/background.png"
    }
}

/// Crisp 9-slice `MCFramedSprite` renderer. SwiftUI `.resizable()` ignores
/// `Contents.json` `resizing` slices unless `capInsets:` is passed explicitly,
/// so we compute point insets directly from each loaded UIImage's dimensions
/// and `MCFS_*.plist` normalized margins (works cleanly on @2x and -ipadhd @3x).
struct MCFSFrame: View {
    let name: String

    static func marginFractions(for name: String) -> (top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) {
        switch name {
        case "mcfs-divider", "mcfs-leaderboard-party-outline":
            return (0, 0, 0, 0)
        case "mcfs-leaderboard-collapsed":
            return (0.10, 0.90, 0.90, 0.10)
        case "mcfs-leaderboard-expanded":
            return (0.80, 0.40, 0.10, 0.40)
        case "mcfs-leaderboard-content-float":
            return (0.10, 0.40, 0.80, 0.40)
        case "mcfs-red-timer-frame":
            return (0.0, 0.33, 0.0, 0.65)
        case "mcfs-bar-darkcyan", "ui-bar-darkcyan":
            return (0.0, 0.40, 0.0, 0.40)
        default:
            return (0.40, 0.40, 0.40, 0.40)
        }
    }

    static func capInsets(for name: String) -> EdgeInsets {
        let f = marginFractions(for: name)
        guard f.top > 0 || f.leading > 0 || f.bottom > 0 || f.trailing > 0 else {
            return EdgeInsets()
        }
        #if canImport(UIKit)
        if let img = UIImage(named: name) {
            let w = img.size.width
            let h = img.size.height
            let vSum = f.top + f.bottom
            let hSum = f.leading + f.trailing
            let vScale = vSum > 0.96 ? (0.96 / vSum) : 1.0
            let hScale = hSum > 0.96 ? (0.96 / hSum) : 1.0
            let top = h * f.top * vScale
            let bottom = h * f.bottom * vScale
            let leading = w * f.leading * hScale
            let trailing = w * f.trailing * hScale
            return EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing)
        }
        #endif
        return EdgeInsets(top: 7, leading: 7, bottom: 7, trailing: 7)
    }

    var body: some View {
        Image(name)
            .resizable(capInsets: Self.capInsets(for: name), resizingMode: .stretch)
    }
}

enum PotionTier: String, Codable, CaseIterable {
    case common = "Common"
    case rare = "Rare"
    case exotic = "Exotic"
    case epic = "Epic"
    case legendary = "Legendary"

    var iconAsset: String {
        switch self {
        case .common: return "potion-common"
        case .rare: return "potion-rare"
        case .exotic: return "potion-exotic"
        case .epic: return "potion-epic"
        case .legendary: return "potion-legendary"
        }
    }

    var badgeColor: Color {
        switch self {
        case .common: return Color(red: 0.33, green: 0.78, blue: 0.15)
        case .rare: return Color(red: 0.0, green: 0.76, blue: 0.96)
        case .exotic: return Color(red: 0.96, green: 0.45, blue: 0.12)
        case .epic: return Color(red: 0.66, green: 0.30, blue: 0.92)
        case .legendary: return Color(red: 0.98, green: 0.72, blue: 0.06)
        }
    }

    var brewDurationSeconds: TimeInterval {
        switch self {
        case .common: return 90        // 1m 30s
        case .rare: return 300         // 5m
        case .exotic: return 600       // 10m
        case .epic: return 1200        // 20m
        case .legendary: return 1800   // 30m
        }
    }

    var rewardCoinsRange: ClosedRange<Int> {
        switch self {
        case .common: return 150...280
        case .rare: return 320...520
        case .exotic: return 550...850
        case .epic: return 900...1400
        case .legendary: return 1600...2500
        }
    }

    var rewardDNARange: ClosedRange<Int> {
        switch self {
        case .common: return 8...14
        case .rare: return 16...28
        case .exotic: return 28...44
        case .epic: return 45...75
        case .legendary: return 85...140
        }
    }

    var skinPieceCount: Int {
        switch self {
        case .common: return 20
        case .rare: return 50
        case .exotic: return 120
        case .epic: return 200
        case .legendary: return 350
        }
    }
}

struct PotionSlotState: Identifiable, Codable, Equatable {
    let id: Int
    var tier: PotionTier?
    var brewStartedAt: TimeInterval?
    var brewDuration: TimeInterval

    func isBrewing(now: TimeInterval) -> Bool {
        guard tier != nil, let start = brewStartedAt else { return false }
        return now < start + brewDuration
    }

    func isReady(now: TimeInterval) -> Bool {
        guard tier != nil, let start = brewStartedAt else { return false }
        return now >= start + brewDuration
    }

    func remainingSeconds(now: TimeInterval) -> TimeInterval {
        guard let start = brewStartedAt else { return brewDuration }
        return max(0, (start + brewDuration) - now)
    }

    func rushDNACost(now: TimeInterval) -> Int {
        let rem = remainingSeconds(now: now)
        return max(2, Int(ceil(rem / 45.0)))
    }
}

struct PotionReward: Identifiable, Equatable {
    let id = UUID()
    let tier: PotionTier
    let coins: Int
    let dna: Int
    let skinName: String
    let skinPieces: Int
}

final class PotionStore: ObservableObject {
    static let shared = PotionStore()
    private let storageKey = "macro.potionSlots.v2"

    @Published var slots: [PotionSlotState] = []
    @Published var lastAwardedSlotTier: PotionTier? = nil

    private init() {
        if let raw = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([PotionSlotState].self, from: raw),
           decoded.count == 4 {
            slots = decoded
        } else {
            let now = Date().timeIntervalSince1970
            slots = [
                PotionSlotState(id: 0, tier: .exotic, brewStartedAt: now - 700, brewDuration: PotionTier.exotic.brewDurationSeconds),
                PotionSlotState(id: 1, tier: .rare, brewStartedAt: nil, brewDuration: PotionTier.rare.brewDurationSeconds),
                PotionSlotState(id: 2, tier: .common, brewStartedAt: nil, brewDuration: PotionTier.common.brewDurationSeconds),
                PotionSlotState(id: 3, tier: nil, brewStartedAt: nil, brewDuration: 0)
            ]
            save()
        }
    }

    private func save() {
        if let encoded = try? JSONEncoder().encode(slots) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
    }

    func startBrew(slotIndex: Int, now: TimeInterval = Date().timeIntervalSince1970) {
        guard slots.indices.contains(slotIndex), let tier = slots[slotIndex].tier else { return }
        slots[slotIndex].brewStartedAt = now
        slots[slotIndex].brewDuration = tier.brewDurationSeconds
        save()
    }

    func rushWithDNA(slotIndex: Int, dna: inout Int, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        guard slots.indices.contains(slotIndex), slots[slotIndex].tier != nil else { return false }
        let cost = slots[slotIndex].rushDNACost(now: now)
        guard dna >= cost else { return false }
        dna -= cost
        slots[slotIndex].brewStartedAt = now - slots[slotIndex].brewDuration
        save()
        return true
    }

    func openPotion(slotIndex: Int, coins: inout Int, dna: inout Int, now: TimeInterval = Date().timeIntervalSince1970) -> PotionReward? {
        guard slots.indices.contains(slotIndex),
              let tier = slots[slotIndex].tier,
              slots[slotIndex].isReady(now: now) else { return nil }
        let c = Int.random(in: tier.rewardCoinsRange)
        let d = Int.random(in: tier.rewardDNARange)
        coins += c
        dna += d
        let featured = (1...387).randomElement().map { String($0) } ?? "1"
        let reward = PotionReward(tier: tier, coins: c, dna: d, skinName: featured, skinPieces: tier.skinPieceCount)
        slots[slotIndex] = PotionSlotState(id: slotIndex, tier: nil, brewStartedAt: nil, brewDuration: 0)
        save()
        return reward
    }

    @discardableResult
    func awardPostMatchPotion(score: Int, survivalSeconds: Int) -> PotionTier? {
        guard score >= 25 || survivalSeconds >= 10 else {
            lastAwardedSlotTier = nil
            return nil
        }
        guard let emptyIdx = slots.firstIndex(where: { $0.tier == nil }) else {
            lastAwardedSlotTier = nil
            return nil
        }
        let tier: PotionTier
        if score >= 2500 { tier = .legendary }
        else if score >= 1200 { tier = .epic }
        else if score >= 500 { tier = .exotic }
        else if score >= 180 { tier = .rare }
        else { tier = .common }
        slots[emptyIdx] = PotionSlotState(id: emptyIdx, tier: tier, brewStartedAt: nil, brewDuration: tier.brewDurationSeconds)
        lastAwardedSlotTier = tier
        save()
        return tier
    }

    func collectSamplePotion() -> Bool {
        guard let emptyIdx = slots.firstIndex(where: { $0.tier == nil }) else { return false }
        let roll: [PotionTier] = [.common, .common, .rare, .exotic, .epic]
        let tier = roll.randomElement() ?? .common
        slots[emptyIdx] = PotionSlotState(id: emptyIdx, tier: tier, brewStartedAt: nil, brewDuration: tier.brewDurationSeconds)
        save()
        return true
    }

    func readyCount(now: TimeInterval = Date().timeIntervalSince1970) -> Int {
        slots.filter { $0.isReady(now: now) }.count
    }
}
