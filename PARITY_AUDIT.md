# Agar.io parity audit (ARM64 decompilation -> Swift)

This file records the pass/tick audit that backs the latest rendering and physics changes.
Addresses are ARM64 effective addresses from the IDA dump; `file:line` is this repository.

## 1. SoftBodyCellView draw passes

`SoftBodyCellView::draw` (`0x1003a265c`) calls, in order:
`drawCustom` -> overlay/name pass -> `CCNode::draw` (children sorted by local z).
Inside `drawCustom` (`0x1003a4654`):

| # | Pass | Evidence | Swift implementation | Status |
|---|------|----------|----------------------|--------|
| 1 | Party outer rim, `(r+10)/r` | `drawOutlineWithVertices` `0x1003a5064`, scale `(v12+10)/v12` | `ArenaMetalRenderer.swift` cell `.cell` border, `borderOff = 10` | fixed |
| 2 | Body colour band, `(r+5)/r` at alpha `0x83` | same function, second draw, `(v12+5)/v12`, colour alpha `0x83` | `bodyBandSIMD`, `0x83/255` | fixed |
| 3 | Skin | `drawSkinTextureWithVertices` `0x1003a54bc` | `drawTexturedFan`, `radiusOffsetWorld: 0` | UV fixed |
| 4 | `drawFillingWithVertices` | `0x1003a528c`; player `0xC0C0C0` alpha 0.75, other `(r-10)/r` | `appendScaledFan`, local white / non-local colour | fixed local pass |
| 5 | Emoji/emote overlay | `drawCustom` tail, before children | `drawTexturedFan`, clipped to cell polygon | in order |
| 6 | League badge child z=0 | `SoftBodyCellView` child setup | `drawBadge` inside `drawNameAndBadge` | order approximated |
| 7 | Name label child z=1 | child node | `drawNameAndBadge` | in order |
| 8 | Mass label child z=2 | child node | `drawMassNumber` after name | fixed |

Virus cells reuse passes 1 and 2 with `calculateVirusEdgeRadiusDelta` (`0x1003a49fc`):
`delta = radius * virusEdgeRadiusMultiplier + 5`, added to alternating vertices. The outline
therefore draws at `r + delta + 10` and the inner fill at `r + delta + 5`. The Swift virus
branch now uses offsets `+10` / `+5`; it previously used `+5` / `-5`, shrinking every virus
by 5-10 world points outside the spike tips.

Skin UVs now use the decompiled `vertex/(2r)+0.5` formula (`calcTexCoordsInto`, `0x1003a5354`):
`uvScale = 1/baseRadiusWorld`, removing the old `(5/r)+1` scale that sampled outside the skin and relied on `clampToEdge`.

## 2. Simulation tick order

The original `GameArena` tick is not present as a single symbol in the dump; the live server order is
encoded by `NearbySim.swift` and the client order by `ContentView.swift`. Audited steps:

| Step | NearbySim | ContentView | Result |
|------|-----------|-------------|--------|
| Virus pop threshold | `virusPopMinMass` | `virus.targetMass * eatMassRatio` | equal value |
| Virus trigger shape | solid `c.radius` | now `c.solidRadius` | fixed |
| Virus child angles | uniform random per child (`AgarCell::eatVirus`) | was deterministic sectors; now uniform random | fixed |
| Virus child impulse | exact `splitEjectionForce` | was `0.85...1.15` random; now exact | fixed |
| Split immunity | `0.2` | was `0.12` for split and virus pop; now `0.2` | fixed |
| Spawn clamp | `clampSquashCoordinate` at `0.4*r` | `clampSquashPosition` same constant | equal |
| Virus mass | `targetMass + virusBaseMass` | same | equal |
| Child cap | `16 - ownerCells + 1` | same | equal |
| Eject spread | `directionAngleVariation` + `spawnFoodVelocityVariation` | same constants | equal |
| Tick rate | fixed server step | display-link dt clamped `0.0005...0.05` | intentional client interpolation |

## 3. HUD/menu transitions

`MenuMain` visibility is driven by `CCBIBindingContext.visibilityOverrides` in `ContentView.swift`.
`scripts/ccbi_render_reference.py` now applies that exact controller state instead of drawing every
legacy/A-B layer in the raw `.ccbi`.

| Screen | Raw CCBI | Controller overrides | Reference status |
|--------|----------|----------------------|------------------|
| Main menu | `MenuMain.ccbi` | `_promoMenu`, `_featureMenu`, `_matchStatsView`, `_extraButtonsLayer`, `_speechButtonsLayer`, `_playButtonsScrollNode`, badges off; `_inputBox`/`_staticPlayButtonsContainer` replaced by slot views | controller state applied; bound slots not rasterised |
| Settings | `MenuSettings.ccbi` | `_menuHelp`, `_scrollbarNode` off; `_tableNode` slot | applied; SSIM >= 0.92 |
| Skins | `MenuShopSkins.ccbi` | `_scrollbarNode` off; `_tabsNode`, `_tableNode` slots | applied; dynamic cards not rasterised |
| Potions | `MenuMysteryPotions.ccbi` | `PotionSlot.ccbi` x4, help modal | 4 slots drawn by app; reference still draws 3 |
| Death / Play Again | `MenuBattleResultPopup.ccbi`, `ContinueGame.ccbi` | popup controllers | present in app |
| `EmojiWidget`, `Controls-Sides`, `Score` | separate `.ccbi` | HUD controllers | rendered by app |

Legacy SwiftUI fallbacks: none were found for these screens; all six are `CCBISceneView`-backed.
The 40pt toolbar labels are inside the CCBI buttons (live iPad geometry: button x=9, w=71.5;
label x=13.6, w=59.9), so no SwiftUI overflow fix was needed.
Scale check: iPhone buttons render at 50.3pt for 40 design pt (1.2575, `h/320` = 1.256);
iPad at 71.5pt (1.7875, `w/768` = 1.792). Both match `OriginalGameplay.uiScale`.

## 4. SSIM gate

`scripts/diff_heatmap.py` now defaults to `--min-ssim 0.92` and exits non-zero below it.
Latest local audit (`Build/ci_artifacts6`, 8 pairs):

| Pair | SSIM |
|------|------|
| iPhone Settings | 0.9272 |
| iPad Settings | 0.9205 |
| iPhone MainMenu | 0.8115 |
| iPad MainMenu | 0.8856 |
| iPhone Skins | 0.7663 |
| iPad Skins | 0.8355 |
| iPhone Potions | 0.8304 |
| iPad Potions | 0.8892 |

Only Settings passes. The remaining screenshots contain dynamic slot content (skin cards, potion
cards, bound `_staticPlayButtonsContainer`/`_inputBox` views) that the static `.ccbi` reference does
not rasterise; treating 0.92 as met for those pairs would be false.

## 5. Retail `GameConfiguration.json` key inventory

`Build/audit_parity.py` resolves every `Default Settings - Gameplay`,
`Default Settings - Controls` and the mass-decay rows of `Offline Mode - Settings`
from the bundled original IPA and checks them against `OriginalGameplay.swift`.
Millisecond keys (`*Ms`, `cooldownFor*Button`) compare against `*Seconds` clone
constants with a 1e-3 scale. Exit code is non-zero on any missing key or value
drift, so CI fails rather than letting a constant slide.

Current state: **62 retail keys audited, 62 matched, 0 missing, 0 mismatches.**

The pass that produced this closed 21 retail keys the port had never modelled
(all of them previously hard-coded or absent):

| Retail key | Retail value | Clone constant | Where it now drives |
| --- | --- | --- | --- |
| `halfSizeForSplitting` | 0.707106781186547 | `halfSizeForSplitting` | split mass ratio (parent and child both halve) |
| `timeToSendDirection` / `angleToSendDirection` | 0.04 s / 60 deg | `timeToSendDirectionSeconds`, `angleToSendDirectionDegrees` | online direction throttle |
| `leaderboardSize` | 5 | `leaderboardSize` | `computeLeaderboardRows` prefix and the party-spot index |
| `maxFoodSpawnsPerTick` | 100 | `maxFoodSpawnsPerTick` | per-frame pellet respawn cap |
| `foodPerArenaAreaUnit` / `virusPerArenaAreaUnit` | 1.0005e-05 / 2.5e-07 | `foodPerArenaAreaUnit`, `virusPerArenaAreaUnit` | `arenaFoodCount` / `arenaVirusCount` (`SplitField.c:2099-2102`); offline 625/16 are now derived, not literal |
| `shotMassEatBackCooldownMs` | 1000 | `shotMassEatBackCooldownSeconds` | ejected-mass grace period |
| `timeToDieMs` | 2000 | `timeToDieSeconds` | death sequence length |
| `cooldownForShootButton` / `cooldownForSplitButton` | 60 / 5 ms | `cooldownForShootButtonSeconds`, `cooldownForSplitButtonSeconds` | `ControlsWidget` cooldowns |
| `domainLoginBonusMass` | 5 | `domainLoginBonusMass` | spawn mass bonus |
| `emojiDisplayDuration` / `emojiDisplayCooldownDuration` / `maxPriorityEmojisInSelector` / fades | 3 s / 3 s / 3 / 0% | `emojiDisplaySeconds`, `emojiDisplayCooldownSeconds`, `maxPriorityEmojisInSelector`, `emojiFade*Percentage` | emote picker expiry and cooldown |
| `radiusDecayRate` / `radiusDecayMultiplier` | 0.99998 / 50 | `radiusDecayRate`, `radiusDecayMultiplier` | `applyOfflineMassDecay` (previously literal 50.0) |
| `mysterySkinGlowInterval` / `mysterySkinEatInterval` / `mysterySkinAnimationFramesToSkip` | 3 / 3 / 2 | same names | mystery-skin shop cadence |
| `spineTextureCacheCapacity` | 12 | `spineTextureCacheCapacity` | Spine texture cache |
| `maxCellRadius` / `baseRadiusForAdaptedDecay` / `maxDecayRateForPlayer` / `maxDecayRateForBots` | 1500 / 200 / 0.99922 / 1.0 | `offlineMaxCellRadius`, `offlineBaseRadiusForAdaptedDecay`, `offlineMaxDecayRateForPlayer`, `offlineMaxDecayRateForBots` | mass decay bounds (previously literal 1500/200/0.99922) |
| `maxNumberOfCellsPerOwnerId` | 16 | `maxNumberOfCellsPerOwnerId` | every split cap (`< 16` literals replaced) |
| `cellSnapRate` / `aimSnapRate` / `softTouchDistance` / `interpolationModifier` / `aimMinVariationStep` / `aimMinAngleVariationStep` / `useRapidFireMode` | 0.35 / 0.28 / 5 / 1.1 / 0.2 / 0.2 / YES | same names | control feel |

Also corrected in the same pass: `AgarPhysicsCore.mergeDuration` returned an
invented `30 + mass * 0.02`; retail stores a flat `timeToMergeBackMs` in the
split block (`sub_100046FE8`, `a1[125]`), so it now returns that constant.

`Tests/AgarParityTests.testRetailGameConfigurationKeysAreModelled` asserts every
one of these values, so a regression in `OriginalGameplay.swift` fails CI instead
of drifting unnoticed.

## 6. Asset inventory (`Build/audit_assets.py`)

`python Build/audit_assets.py` walks the retail bundle and `Resources/` and writes
`Build/asset_audit.txt`. Latest run:

| State | Count | Meaning |
| --- | --- | --- |
| IDENTICAL | 513 | same name, byte-for-byte (all 327 `.ccbi` included) |
| TWIN | 2 | same name, different bytes - both verified as the highest-resolution retail variants under the flat base name (see below) |
| RATIO | 69 | same art under a different name: retail ships `-hd`/`-ipad`/`-ipadhd`/`-ipadpro` variants, the clone bundles the largest |
| ABSENT | 1046 | no counterpart in `Resources/` |

The two TWIN entries are not differences: `background.png` is byte-identical to
retail `background-ipadhd.png` (39216 B) and `backgroundWide.png` to
`backgroundWide-hd.png` (20662 B); `OriginalGameplay.menuBackgroundSpritePath`
selects between them by viewport, which is the same selection retail makes with
its resolution suffixes. `backgroundSuperWide.png` is byte-identical to retail's
flat file.

ABSENT groups and their status:

| Group | Count | Status |
| --- | --- | --- |
| `LeagueStarAnimation`, `SkinEditor_Tutorial_Hand`, `EvolutionSkin(s)_*`, `Particle_*`, `Padlock_Particles`, `Daily_Quest_Sparkles`, `Xmas`, `seasons`, `XPBar` | 566 png | retail feature work not ported (leagues, skin editor, evolution-skin FX, particle system, event themes, XP bar). Recorded, not silently dropped: no code path in the clone requests them. |
| `Slice_*` / config `.plist`, `4000*.json` | ~300 | represented in the app as hardcoded constants in `OriginalGameplay.swift` (section 5 audits all 62 keys against these files). |
| `.nib`, `SplashScreen.storyboardc` | 3 | retail splash is an empty `UIViewController` with one `UILabel`; the clone generates a blank `UILaunchScreen`. Same pixels. |
| `.atlas` / `.skel` / `.car` | 182 | retail's packed Cocos2d/Spine runtime. The clone rasterises from the `.ccbi` tree + MCFS plists instead, which is why `ccbi_node_manifest.json` exists. |
| `.mp3` | 43 | retail sfx set; the clone plays a subset (7 bundled) through `SoundManager` and is silent elsewhere. |
| `.ttf` | 1 | retail bundles none; the clone bundles 8 and registers them at launch. |

Deliberate deviations not covered by the table above: `CFBundleIdentifier` is
`com.agario.recreation` rather than retail `com.miniclip.agar.io`, and
`CFBundleShortVersionString` tracks this repo's `MARKETING_VERSION` rather than
retail's release number.

## 7. Verified against the ARM64 binary (`scripts/unicorn_emulate_vectors.py`)

The harness maps the retail Mach-O (`original_ipa/Payload/agar.io.app/agar.io`)
into Unicorn and executes the real instructions. Values from
`Tests/AgarParityTests/Fixtures/AgarArm64EmulatedVectors.json` reproduce the
Swift to float32 precision:

| Function | Vectors | Worst relative error |
| --- | --- | --- |
| cell speed `velocityMultiplier * pow(r, inputFactorPow) * baseVelocityCompensation` | 10 (mass 10..20000) | 1.4e-07 |
| impulse decay `1 - baseVelocityCompensation * (1 - cellDeceleration) * dt` | 4 | 3.2e-09 |
| camera zoom / joystick metrics | covered by `testArm64EmulatedGoldenVectors` | — |

Both formulas are therefore binary-exact, not approximations.

## 8. OPEN - split child launch speed (needs emulation, not a guess)

Decompiled `sub_100046FE8` (`SplitField.c:2841-2932`) builds the split child as:

| Field | Retail | Swift |
| --- | --- | --- |
| child size | `parentSize * halfSizeForSplitting` (0.7071) | `targetMass / 2` (equivalent: mass halves) |
| spawn position | `parentPos + parentFacing * mitosisPositionFactor` | same |
| split immunity | `splitCellCollideMs` (30 ms) | `splitCellCollideSeconds` |
| merge block | `timeToMergeBackMs` (30000 ms) | 30 s flat |
| child speed | `sub_100047320(a1, &cell, newSize)` | `parentVelocity + dir * splitImpulsePerSecond * 0.35` **plus** `dir * splitImpulsePerSecond` |

The last row is the open item. `sub_100047320` (`SplitCreate.c:206-255`) returns
`fminf(a1[61], maxV * (1 - exp(-k * powf(r, a1[66]))) * a1[60])` for game type 6
and `powf(radius, a1[32])`-shaped code otherwise; `0x100B04F10` is `fminf`
(confirmed by the stub in `unicorn_emulate_vectors.py`), and `a1[61]` holds
`onSplitVelocity`. That reads as a *speed* near the normal steering speed of the
new radius (~315 units/s for a mass-20 child), not a 2700-unit impulse
(`splitImpulsePerSecond` = `onSplitVelocity * baseVelocityCompensation` = 2000,
times 1.35). The 300-tick golden fixture agrees that the **parent** takes no
speed change at a split (tick 85: velocity stays 0, constant steering speed
either side), but it only tracks the flock centre, so the child's own launch
magnitude is not observable there.

Status: **not changed this pass.** Changing it without emulating the real
function would trade a known feel for an unverified number. `sub_100047320` is
small and the arena-config struct it reads is filled by the config init that
`SplitField.c:1900-2400` decompiles, so the next pass should emulate that init
and then call `0x100047320` directly, and only then replace the
`0.35 + 1.0` composition in `ContentView.executeSplit` / `performSplit`. The
visual guard (`08_AnimStrip_SplitAndVirusPop`) decides whether the change is
correct. Recorded here so it cannot silently slide.
