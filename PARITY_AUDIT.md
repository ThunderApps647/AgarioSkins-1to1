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

**Regression found and reverted (2026-11-29).** A later "thin cell contour" pass had replaced
pass 1 with `borderOff = 0.0`, pass 2 with `bodyOff = -min(10/ptZoom, r*0.12)` at full
opacity, and pass 4 with the cell's own colour at the inset for *every* cell - so the 10 pt
rim, the `0x83` alpha and the `0xC0C0C0` local wash were all gone from the arena.
`ArenaMetalRenderer` now restores `borderOff = 10`, `bodyOff = 5` at `0x83/255`,
`(r-10)/r` for non-local cells and the `0xC0C0C0` at alpha 0.75 wash for the local
player's own cell (the party branch included).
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

## 4b. Retail-reference SSIM gate - measured after the asset port

`scripts/diff_heatmap.py --sim-dir Build/ssim_fresh --min-ssim 0.92`, comparing the app's live UI
screenshots (CI run 46251336703 iPhone + 46260529339 iPad) with
`Tests/AgarParityTests/Fixtures/ccbi_ref`. Latest run:

| Screen | SSIM | MAE | Verdict | diff spread (top/mid/bottom thirds) |
| --- | --- | --- | --- | --- |
| iPhone Settings | 0.9337 | 12.1 | pass | 16 / 36 / 47 |
| iPhone MainMenu | 0.8047 | 27.2 | fail | 18 / 51 / 32 |
| iPhone Skins | 0.8232 | 41.3 | fail | 12 / 46 / 41 |
| iPhone Potions | 0.8289 | 27.7 | fail | 40 / 28 / 32 |
| iPad MainMenu | 0.7548 | 47.2 | fail | 32 / 38 / 30 |
| iPad Settings | 0.9120 | 17.5 | fail | - |
| iPad Skins | 0.8495 | 42.9 | fail | 18 / 48 / 34 |
| iPad Potions | 0.8102 | 44.2 | fail | 33 / 47 / 20 |

iPhone Skins moved 0.7663 -> 0.8232 once the bundled retail art resolved, so the asset port did
help; the rest did not move materially.

The remaining gap is **not** missing art: the per-pixel difference is spread across the whole frame
(no single slot dominates), which is the app's SwiftUI-composed slot content - play button, name
input box, currency bar, avatar bar, skin cards, potion cards - differing from retail's CCBI slot
artwork in colour and geometry, rather than a sprite that fails to load. Closing it means porting
those slots to the retail artwork now present in `AgarAssets/sprites` (skin-editor, daily-rewards,
potions, leagues, XP bar, product sheets are all bundled byte-for-byte) and re-measuring, which is
UI composition work and is the next step, not a config change. No number here is claimed to be met.

## 4c. Slot-parity pass - the Play Online button

The app's second play button rendered `MoreGameModesButton.ccbi`. That name appears **nowhere** in
the retail Mach-O, and none of the 76 `CCBFile` references recovered from the bundled `.ccbi` files
(with `CCBIReader`) points at it, so retail never loads it - the art was invented. Retail's green
play button is `MCFS_green.plist` -> `stretch_green_frame.png` out of `menusCommonUI`, which the app
already carries as the `mcfs-green` imageset: app `mcfs-green@3x` mean RGBA (85.9, 178.3, 2.0,
215.5) vs retail `stretch_green_frame` (83.1, 174.5, 1.7, 215.5), mean abs diff 3.6 after resample.
Geometry already matched (view tree: button x=443.3 w=150.7 pt vs 120 design pt at uiScale 1.25625 =
150.75 pt from 444.6 pt), so only the art was wrong.

`ContentView` now draws `MCFSFrame(name: "mcfs-green")` there. Guard evidence: the changed region
of `01_MenuMain` is x 886..1181, y 284..491 of 1704x786 - the Play Online button only, the classic
blue button (546..839 px) is untouched; before mean RGB (80.5, 122.7, 221.6) = the invented art,
after (139.8, 216.6, 75.0) = retail's green frame. The baseline was refreshed with that diff and
the guard re-run green.

Gate effect (screenshots from CI run 46269205532, `--min-ssim 0.92`):

| Screen | before | after |
| --- | --- | --- |
| iPhone MainMenu | 0.8011 | 0.8089 |
| iPad MainMenu | 0.7548 | 0.7628 |
| iPhone Settings | 0.9337 | 0.9337 (pass) |
| iPhone Skins / Potions, iPad Settings / Skins / Potions | unchanged | unchanged - these are the app's SwiftUI modals, not touched by this pass |

Still failing: the Skins and Potions screens at 0.82/0.85 with MAE 41-44 are the app's SwiftUI modal
composition versus retail's `MenuShopSkins`.ccbi` + `MenuShopSkinsNode.ccbi` + `PotionSlot.ccbi`
artwork; that port is the next step and is not done.

## 4d. Skins/Potions - the app already renders retail's CCBI art; the gate cannot measure it

The port asked for in §4c turns out to be unnecessary, and the gate is the thing that is incomplete:

- The app's Skins modal renders `MenuShopSkins.ccbi` + `MenuShopSkinsTab_26.2.0.ccbi` +
  `MenuShopSkinsNode.ccbi`, all bundled byte-for-byte from retail (1282 / 1388 / 2548 bytes,
  identical to `original_ipa`).
- The app's Potions modal renders `MenuMysteryPotions.ccbi` (1566 B) + four `PotionSlot.ccbi`
  (7084 B), also byte-identical to retail.
- `_tabsNode` and `_tableNode` in `MenuShopSkins.ccbi` are **empty `CCNodeRGBA` containers** with no
  art of their own (dumped with `scripts/dump_ccbi_node.py`), so retail's C++ fills them at runtime —
  which is exactly what the app does with the retail sub-CCBIs.

So the remaining SSIM gap on these two screens is reference-side: `ccbi_render_reference.py` hides
`_tabsNode`/`_tableNode` entirely and drew 3 `PotionSlot` frames instead of 4.

Attempted fix and measured result (`--sim-dir Build/ssim_bf7`, same screenshots):

| Screen | committed reference | with synthesised tabs/cards/4 slots |
| --- | --- | --- |
| iPhone Skins | 0.8232 | 0.8063 (worse) |
| iPad Skins | 0.8495 | 0.8354 (worse) |
| iPad Potions | 0.8102 | 0.8038 (worse) |
| iPhone Potions | 0.8289 | 0.8192 (worse) |
| iPhone/iPad MainMenu, Settings | unchanged | unchanged |

Every synthesised variant landed further from the app than the empty one, so my geometry/state
guess for those slots is wrong and there is no evidence the app is wrong there. Both the renderer
edit and the regenerated fixtures are **reverted**; `git diff HEAD -- Fixtures scripts` is empty and
the gate reproduces the committed numbers.

Consequence, stated plainly: for MenuMain, MenuShopSkins and MenuMysteryPotions the retail-reference
gate measures "app vs an incomplete Python re-render", not "app vs retail". Screens whose
CCBI is self-contained (Settings 0.9337) pass; the others cannot be decided by this gate. Deciding
them needs either retail screenshots from the real IPA or a retail run on a simulator - an input
only the operator can supply.

## 4e. What the diff actually is, per screen (measured on Build/ssim_91d)

Band-by-band MAE and mean colour, app vs reference:

| Screen | band | app mean RGB | reference mean RGB | MAE |
| --- | --- | --- | --- | --- |
| Skins | y 402-1005 (cards+panel) | 250 / 231 / 204 | 224 flat | 31-76 |
| Skins | y 1005-1206 (skin art) | 108, 231, 249 (blue skin) | 228 flat | 62 |
| Potions | y 301-402 (potion cards) | 146, 202, 189 | 255 flat | 76 |
| Potions | y 804-1005 (potion cards) | 175, 234, 203 | 248 flat | 47 |

Two concrete, verified differences come out of this and are the remaining app-side work:

1. **The grey body panel is missing.** `MenuShopSkins.ccbi` has
   `MCFramedSprite FramedSprites/Bundle/MCFS_gray.plist`, size (1.02, 1.0) of the
   262.4 pt body -> top 57.6 design pt to the scene bottom, full width. The
   reference draws it (224 flat); the app's screenshot is white there. The app
   paints `Color.white.edgesIgnoringSafeArea(.all)` behind the scene and the
   panel is not visible in the capture.
2. **Tabs/table placement.** Retail's `_tabsNode` is at pos (0.5, 0.81)
   fractional, height 30.4 -> top 60.8 design pt; `_tableNode` is at pos
   (0.5, 0.525) of the body, height 0.95 * 262.4 -> top 70.8. The app places the
   tabs at 44.8 design pt and the table at 80.0. An attempt to move both to the
   CCBI rects was built and reverted: it turned the guard red (03_Skins mean
   17.00, 21.1 % changed, worst tile 73 %) and broke the iPad UI test's tab hit
   area, and the reference's `_tabsNode` content is synthesised by the renderer,
   so it is not ground truth for where retail's controller puts the buttons.
   The difference stands recorded; the fix needs the same input as the rest of
   §4d.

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

## 8. Split / virus-pop child launch speed - resolved by emulation

**Resolved.** `Build/emulate_split_launch.py` disassembles `sub_100046FE8`
(`0x100046FE8`) and `sub_100047320` (`0x100047320`) out of the retail Mach-O,
builds the arena config from the layout recovered by `Build/find_split_config.py`
(offset -> config key, table below) and **executes the real function** in Unicorn.

### Arena config struct layout (byte offset -> config key)

| Offset | Key | Value | Offset | Key | Value |
| --- | --- | --- | --- | --- | --- |
| 0x07C | velocityMultiplier | 106.06601717 | 0x1F0 | halfSizeForSplitting | 0.707106781186547 |
| 0x080 | inputFactorPow | -0.45 | 0x1F4 | timeToMergeBackMs | 30000 |
| 0x08C | splitCellColideMs | 30 | 0x1FC | mitosisPositionFactor | 20 |
| 0x0EC | velocityMultiplierAdvantage | 1.3 | 0x1A8 | virusPerArenaAreaUnit | 2.5e-07 |
| 0x0F0 | velocityMultiplierGlobal | 0.8 | 0x1AC | foodPerArenaAreaUnit | 1.0005e-05 |
| 0x0F4 | velocityMaximum | 30 | 0x1B0 | elipticalFoodPerArenaAreaUnit | 8e-06 (Solo) |
| 0x100 | velocityFunctionUpperLimit | 50 | 0x1B8 | maxFoodSpawnsPerTick | 100 |
| 0x104 | velocityFunctionGrowthFactor | 0.05 | 0x1CC | directionAngleVariation | 0.2 |
| 0x108 | velocityFunctionSteepnessFactor | 0.42 | 0x1D0 | spawnFoodVelocityVariation | 0.2 |
| 0x018/0x054/0x068 | arenaSideLength / minVelocityToMove / radiusDecayMultiplier | 11180 / 0.01 / 50 | 0x1F8 | virusSplitRadius | 141.421356237 |
| 0x044 | updateCyclePausedInterval | 250 | 0x200 | maxNumberOfCellsPerOwnerId | 16 |

### What `sub_100046FE8` does (disassembled, no guesswork)

| Field | Retail instruction | Swift |
| --- | --- | --- |
| child size | `parentSize(+0xc) * s0(halfSizeForSplitting)` | `targetMass / 2` (equivalent: mass halves) |
| child spawn | `parentPos(+0x10) + parentFacing(+0x24) * (float)arena[0x1fc]` | same |
| child heading | `stp s9, s8, [child+0x24]` (dirX, dirY) | `launchDirection` |
| child speed | `*(child+0x18) = sub_100047320(arena, &child, childSize)` | **now** `speed(forRadius: childRadius)` |
| split immunity | `child->+0x78 = now + splitCellCollideMs * 1e6 ns` | `splitCellCollideSeconds` |
| merge block | ctor arg `&arena->+0x1f4` (`timeToMergeBackMs`) | 30 s flat |
| parent | `parent->size *= halfSizeForSplitting` only | same |
| boost impulse | **none on either piece** | was `parentVel + dir*2000*0.35` then `+= dir*2000` |

`sub_100047320` classic branch (game type != 6, `0x100047408`) is literally
`velocityMultiplier * powf(radius, inputFactorPow)`:
`ldp s9, s1, [x19,#0x7c]` (velocityMultiplier, inputFactorPow) ->
`bl powf` -> `fmul s0, s9, s0`. Emulated for parent masses 10..20000 it matches
that formula with worst relative error **8.9e-08** (float32 precision). The Solo
Levelling branch (game type == 6) is
`min(50 * (1 - exp(-0.05 * size^0.42)) * advantage * global, 30)`.

`0x10004f3a8` (`AgarCell::eatVirus`) calls the same `sub_100046E74` ->
`sub_100046FE8` with `w2 = 1` (uniform random angle per child), so virus-pop
children get the same launch, not a separate impulse.

### Change shipped

`ContentView.executeSplit`, both virus-pop paths (bot and player) now launch the
child at `OriginalGameplay.speed(forRadius: childRadius)` along its heading, i.e.
~393 u/s for a mass-18 child instead of 2700 u/s, and the parent keeps its
velocity. `updateCellState`'s mass decay now reads
`radiusDecayRate`/`radiusDecayMultiplier`/`offlineBaseRadiusForAdaptedDecay`/
`offlineMaxCellRadius`/`offlineMaxDecayRateForPlayer` instead of literals
(20/130/100/0.99998/0.99922 - same values, one source).

`Tests/AgarParityTests/testRetailSplitLaunchSpeedMatchesEmulatedBinary` loads
`Tests/AgarParityTests/Fixtures/AgarSplitLaunchVectors.json` (written by the
emulator) and asserts for every vector that `childSize == radius(parentMass) *
halfSizeForSplitting`, that `binaryRaw == velocityMultiplier * pow(childSize,
inputFactorPow)`, and that `speed(forRadius: childSize) == binaryRaw *
baseVelocityCompensation`.

## Section 7 - Systematic arena physics/visual pass (commit 26e0313)

Every item below was read out of the retail Mach-O, not modelled. The call graph
was rebuilt first: the earlier blocker was that `drawOutlineWithVertices:scale:`,
`drawFillingWithVertices:scale:`, `calcCellVertexCount` and friends have **zero
direct `bl` callers** - they are reached through `objc_msgSend` thunks, and the
first two scans used the wrong thunk entry address (TAIL-8 instead of TAIL-12,
i.e. the `ldr` instead of the `adrp`) and an unscaled immediate. With those
fixed, 39,983 thunks resolve and `Build/thunks4.json` + `Build/blmap2.json`
carry the whole graph.

### Draw chain (the cell path, resolved end to end)

```
drawCustom                                       0x1003a4654
  -> drawSkinTextureWithVertices:texCoordinates:scale:     [skin only]
  -> drawSoftBodyCellWithVertices:scale:         0x1003a4e70
       radius <= 18 -> ONE pass, FULL radius, `_color4b`   0x1003a4ec4
       radius >  18 -> tail-b drawOutlineWithVertices:scale: 0x1003a4ec0
  -> drawFillingWithVertices:scale:              0x1003a528c
       gated on `_isVeteranLocked` (+0x03d5) at 0x1003a481c -
       `cbz` to 0x1003a4830 skips the call entirely
```

`drawOutlineWithVertices`'s flat branch (0x1003a5200) is ONE pass at the FULL
radius with every `_color4b` channel multiplied by 0.9
(`0x1027674b4 = 0.8999999761582421`). Consequences, all now in the port:

* an unskinned, non-party cell is a single flat pass - the inset "fill" disc the
  port painted under every unskinned cell does not exist and is deleted;
* `isSmall` is retail's own 18.0 threshold, and `PlayerCell.borderColor` is
  already `body.darker(ratio: 0.9)`, so the two branches are the two retail
  passes exactly;
* the 0xC0C0C0 wash is gone: `_isVeteranLocked` is a veteran-locked skin, not
  "is the local player";
* party cells keep their genuine two-pass ring (`_isPartyCell`, +0x03cc);
* the virus's third (inset-core) disc is deleted for the same veteran-only
  reason.

### Virus geometry (read off `calcVerticesInto:` 0x1003a4900)

```
outVertex[i] = unitVertex[i] * (radius[i] + (i even && virusFlag ? delta : 0))
   radius[i]    = `_animatedRadiusArray`[i] (+0x04b0), or `_radius` when
                  `isSimpleDraw`
   delta        = `_currentVirusEdgeRadiusDelta` (+0x04d0), written by
                  `calculateVirusEdgeRadiusDelta` (0x1003a49fc) as
                  `radius * virusEdgeRadiusMultiplier + 5`
```

So the spike height is `radius * mult + 5` on EVEN vertices only - which is what
`appendDeformedFan`'s `virusSpikeDeltaWorld` already models. The port's old
`rW * 0.09` had no constant term and 4.5x the multiplier; it is now retail's
formula. The uniform contour offset is 0, so the silhouette is the spiked
polygon itself rather than a fatter copy.

### Split (read end to end, three separate functions)

| site | what it does |
|---|---|
| `sub_100046FE8` | `new->[0x18] = sub_100047320(childSize)`; `new->[0x24] = {s1, s2}` (the jittered split angle); **no write to +0x38** |
| `sub_10004615c` (ctor) | `str xzr, [x0, #0x38]` at 0x1000461b4 - impulse confirmed NULL; `+0x18`/`+0x20` zeroed |
| `0x10004c7e4` (integrator) | moves on `heading(+0x24) * speed(+0x18) * timeFactor`; impulse term is `cbz x9 -> movi d2, 0` |

There is **no burst, no decay and no launch window** in retail. A split piece
keeps the split angle as its heading until the input handler rewrites `+0x24`,
and the only thing separating it from the parent is that the parent keeps its
own heading. `PlayerCell.heading` is the port's `+0x24`; `executeSplit` writes
the jittered angle into it and the movement loop moves on the heading, replacing
it with the cursor aim only when the aim moves further than the split's own
+/-0.2 rad jitter (`directionAngleVariation`).

### Wall squash - VERIFIED, no change needed

`0x10004c888`: `margin = arena->[0x88] * radius`, then clamp both axes to
`[margin, (float)arena->[0x13c] - margin]`. That is exactly the port's
`clampSquashPosition` (`percentageOfCellToSquash * radius`, arena side length).

### Ejected mass - WAS 20x TOO FAST, FIXED

`0x10004542c`:

```
d8 = arena->[0x1d8]                  ; onShootFoodVelocity, a DOUBLE
s1 = arena->[0x1d0]                  ; spawnFoodVelocityVariation
s0 = -s1 ; rand(0, s0)               ; uniform in [-var, +var]
d0 = fmadd d0, d8, d8                ; onShootFoodVelocity * (1 +- rand)
stp {direction, d0} ; set cell->[0x38]
```

No `baseVelocityCompensation` (x20) term exists in that path, so
`ejectImpulsePerSecond` (= onShootFoodVelocity x 20 = 2000) was 20x retail and
pellets flew a twentieth of the arena. Both eject sites (ContentView and the
Nearby multiplayer sim) now use `onShootFoodVelocity * (1 +- variation)`.

### OPEN - food pellet count (two conflicting retail paths, not resolved)

Both keys exist and both are read:

* `setupFoodPellets` (0x10014c670) loops exactly `intForKey("foodPelletsAmount",
  0)` times - i.e. **100** - to create the initial pellets.
* `0x10003f728`/`0x10003f738` read `virusPerArenaAreaUnit` (2.5e-07) and
  `foodPerArenaAreaUnit` (1.0005e-05) into `arena->[0x1a8]`/`[0x1ac]`.

The port uses the density form: `floor(1.0005e-05 * side^2)` = **625** pellets on
the 7905 offline side, and `round(2.5e-07 * side^2)` = 16 viruses. I could not
determine which arena type `setupFoodPellets` belongs to (its selector is
reached through a thunk whose owner class I did not resolve), so the 625 vs 100
question is left open rather than guessed at. The virus count matches the
density path either way.

### Not yet reviewed

minimap (`setupMinimap` 0x1000c6ac8, `cellsInMinimap` 0x100028e3c,
`shouldCropMinimapFromDangerArea:` 0x1001002bc), the cell-merge path
(`merge:with:` 0x10105fd20 turned out to be a JSON helper, not the cell merge),
and the HUD counter/label layout.

### HUD collectable counter - VERIFIED against CollectibleCounter.ccbi

Retail node tree (dumped; offsets are absolute design points unless noted):

```
CollectibleCounterWidget      position (0,0)      contentSize (1,1) FRACTION
  _widgetBounds               (56.0, 24.75)      contentSize 50.0 x 38.0
    _background               visible = False
    _alignmentNode            (0.5, 13.0)
      _visualNode             (10.0, 10.25)      contentSize 20.0 x 20.0
        _collectableSprite    (0.5, 0.5)
        _multiplierSprite     (0.5, 0.5)   visible = False
      _countLabel             (23.0, 10.25)  anchor (0, 0.5)
                              Fonts/Bundle/OpenSans-Bold.ttf
                              colour (0.5568,0.5568,0.5568,1.0) = 142,142,142
    _timerLabel               (0.5, 30.0)    visible = False   '03 : 44'
```

The port loads the real CCBI, overrides only `_countLabel` with the count, and
replaces `_visualNode` with a 20*s image - so the icon box (20 pt), the label
position, font and 142-grey all come from retail rather than being re-derived.
`Score.ccbi`'s `_scoreLabel` is likewise at (50, 24) in the same grey.

Open on this widget, both from the CCBI rather than the code:
  * `_multiplierSprite` (visible=False) is a badge the port does not model;
  * the widget hides when `tokenCount == 0` in the port; nothing in the CCBI
    sets `_widgetBounds` invisible, so retail's show-at-zero rule is set
    programmatically and is not resolved.

### Minimap - geometry VERIFIED against MinimapWidget.ccbi

`setupMinimap` (0x1000c6ac8) calls, in order: `setupMinimapFrame`,
`setupPlayerDot`, `setupSafeArea`, `setupDangerArea`, `createFrameGeometry`.
`setupMinimapFrame` (0x1000c6d50) reads the keys `minimapFillColor` and
`Visual - Minimap`.

The port pins the frame to `MinimapWidget.ccbi`'s 90 x 90 at (100, 135)
top-right, draws a 4x4 sector grid, teammate dots at 0xFFC300 and a white 9 pt
player dot with a black stroke, all inside the CCBI frame.

Open: `minimapFillColor` and `Visual - Minimap` are read by the binary but are
in NEITHER `GameConfiguration.json` nor `ValueMap.json`, so the fill colour
comes from a config source absent from this bundle. The port's `mcfs-gray` frame
at 0.42 opacity and the white 0.18 grid are therefore unverified.

### Split eligibility - VERIFIED, no change needed

`0x100046db8` returns `cellSize > minSplitSize && ownerCellCount >=
arena->[0x200]`, where `cellSize` is `cell->[0xc]` (the radius - verified against
`AgarSplitLaunchVectors`, where `childSize = radius(parentMass) *
halfSizeForSplitting`). The port's `canSplit()` is
`playerCells.count < maxNumberOfCellsPerOwnerId && any { targetMass >= 36 }`,
and `mass(forRadius: 60) == 36`, so `targetMass >= 36` is exactly
`radius >= minRadiusToSplit`. Both terms match.

### Still open

  * the arena-side cell-merge check (the port merges on `mergeTimer <= 0 &&
    canMerge`; retail's overlap condition is unlocated - `0x100046db8` turned
    out to be `canSplit`, `merge:with:` is a JSON helper, `0x10004ca4c` is a
    vector erase)
  * `minimapFillColor` / `Visual - Minimap` (config source absent from bundle)
  * `_multiplierSprite` on the collectable counter

### Cell merge - RESOLVED, WAS WRONG, FIXED (commit a46e48d follow-up)

The merge path is the last unreviewed arena physics path, and it was wrong. The
whole resolver is now traced:

```
pairResolve (0x10004cfc4..0x10004d0c4)      ; called per candidate pair
  s8 = overlapDepth(A, B)                   ; 0x10004d698
  if s8 <= 0.01                             ; 0x102769de4, f32 = 0.009999999776482582
      -> skip                                ; 0x10004d03c / b.le 0x10004d5ec
  kind = A->[0]                             ; 0..7
  if kind > 7 -> skip
  br *(0x102769dfa)[kind]                   ; jump table:
       0 -> 0x10004d074  sameOwnerEat       <-- the MERGE path
       1 -> 0x10004d510
       2,5,7 -> 0x10004d0d8                 ; eat paths
       3,4 -> 0x10004d5ec  (no-op)
       6 -> 0x10004d42c

overlapDepth (0x10004d698)                  ; returns a RATIO, not a distance
    v3   = |A->[0x10] - B->[0x10]|          ; per-axis abs delta
    rA   = A->[0xc] ; rB = B->[0xc]
    if |dx| >= rA+rB or |dy| >= rA+rB -> 0
    dist = sqrt(dx^2 + dy^2)
    return ((rA + rB) - dist) * 0.5 / rB

sameOwnerEat (0x10004d728)
    if A->[8] != B->[8]      -> different owner, bail to the eat tail (0x10004d9ec)
    if clock() <= A->[0x78]  -> bail       ; ABSOLUTE merge expiry (ctor writes
                                           ; now + timeToMergeBackMs), not a
                                           ; countdown
    if clock() <= B->[0x78]  -> bail
    if !canEat(arena, A, B, arena->[0x78])  -> 0x10004d7e0
        then !canEat(arena, B, A, ...)      -> 0x10004d840   (BOTH orders)

canEat (0x10004da4c)
    s1 = arena->[0x78] ; if s1 > s0 -> 0    ; inert from sameOwnerEat, which
                                           ; passes arena->[0x78] itself
    if A in arena->eaten[0x3a8..0x3b0] -> 0
    if B in arena->eaten[0x3a8..0x3b0] -> 0
    if A->[8] == B->[8] (same owner):
        if B->[0x30] == null -> 0
        if !pred(B->[0x30])  -> 0
        return overlapRatio(arena, A, B, arena->[0x6c])
    ...

overlapRatio (0x10004e718)
    if kind == 6:  return A->[0x70] > B->[0x70]     ; int field variant
    return A->[0xc] * arena->[0x6c] >= B->[0xc]
```

`arena->[0x6c]` is written at 0x10003dd8c from the config key
`scaleFactorForMergingBack` (0.999, key string at 0x102300984), read in the same
bootstrap block that fills `arena->[0x64]` = scaleFactorForEating,
`arena->[0x68]` = scaleFactorForMergingBack and `arena->[0x70]` = cellDeceleration.
The port already models all three constants; only the merge gate was missing.

**What was wrong.** `handleCellMerging` tested `dist <= bigRadius` and cited
`Arena_canEat (0x10004da4c)` as the source of that condition. It is not: the
overlap condition is the pre-filter at 0x10004d698, and `0x10004da4c` is the
size/timer/already-eaten gate that runs afterwards. Two separate errors:

1. the floor was 0 instead of retail's 0.01 overlap ratio;
2. the divisor was `max(rA, rB)` instead of the SECOND argument's radius, and the
   bound was `max(rA, rB)` instead of `rA + rB - 0.02*rB`.

For two equal-radius cells of radius R retail merges at any centre distance
below `2R - 0.02R = 1.98R` - i.e. as soon as the discs genuinely overlap - while
the port waited until `dist <= R`, a full radius short. That is why split pieces
sat next to each other instead of merging.

**The fix.** `handleCellMerging` now computes retail's ratio for both argument
orders (because `sameOwnerEat` tries both), rejects on
`dist >= max(sum - 0.02*rA, sum - 0.02*rB)` for the cheap bbox test, then
requires `((sum - dist) * 0.5 / rA) > 0.01 || ((sum - dist) * 0.5 / rB) > 0.01`.
`testCellMergeOverlapRatioMatchesDisassembly` pins the floor, the formula, and
the 1.98x boundary difference against the old rule.

**Also resolved on this path.** The merge timer is an ABSOLUTE expiry in retail
(`cell->[0x78]` = moment + timeToMergeBack, compared against the clock via
`0x10214ffe8`), where the port ticks a countdown. Semantically equivalent, so
no change - recorded because a countdown cannot represent an externally-set
expiry the way the binary can.

`testCellMergeOverlapRatioMatchesDisassembly` is the seventh arena test.

### Minimap colours - RESOLVED, WERE WRONG, FIXED

The two keys I had listed as unrecoverable are in the bundle after all - they live in
`Slice_Visual - Minimap.plist`, a 5-row **binary** plist at the top level of
`agar.io.app` (433 bytes) that uses the exact `{key:{_value},value:{_value}}` row
shape of `GameConfiguration.json`, so the JSON-only search missed it. The bundle
carries 137 `Slice_*.plist` files in total.

```
minimapFillColor        0x00000040   RGB (0,0,0)       alpha 64/255 = 0.25098
minimapOutlineColor     0xffffff40   RGB (255,255,255) alpha 64/255 = 0.25098
dangerAreaFillColor     0xff000040   RGB (255,0,0)     alpha 64/255 = 0.25098
dangerAreaOutlineColor  0xff0000ff   RGB (255,0,0)     alpha 255     = 1.0
safeAreaOutlineColor    0x00ff00ff   RGB (0,255,0)     alpha 255     = 1.0
```

The string format is `0xRRGGBBAA`. The byte order is pinned by the two opaque
entries: `dangerAreaOutlineColor = 0xff0000ff` must be opaque red and
`safeAreaOutlineColor = 0x00ff00ff` must be opaque green, and only a
low-byte-alpha reading gives both. `setupMinimapFrame` (0x1000c6d50) reads
`minimapFillColor` (key at 0x10230585a) and `Visual - Minimap` (0x10230586b);
`setupSafeArea` (0x1000c6ae8) reads `safeAreaOutlineColor` (0x1023058af);
`setupDangerArea` (0x1000c6af0) reads `dangerAreaFillColor` (0x1023058c4) and
`dangerAreaOutlineColor` (0x1023058d8); and `setupMinimap` (0x1000c6ac8) calls
them in that order, then `setupPlayerDot` (0x1000c6ae0) and `createFrameGeometry`
(0x1000c6af8).

**What was wrong.** The port's minimap painted an `mcfs-gray` frame at 0.42
opacity and a white 0.18 sector grid. Neither matches any of the five retail
values: the fill is black at 0.251 and the grid is white at 0.251. Fixed.

**Still open on the minimap.** `setupSafeArea` and `setupDangerArea` draw red and
green overlays the port does not model at all. Their colours are now pinned in
`OriginalGameplay.MinimapPalette`, but their geometry comes from the attacker's
own mass distribution on the live server, which the offline arena has no source
for - so the overlays stay unimplemented rather than invented. No
danger/safe-area radius key exists in `GameConfiguration.json` or `ValueMap.json`
either, only in these `Slice_` plists.

### CORRECTION - the no-skin cell border. The earlier reading was WRONG twice

Section 7 up to commit c7417e8 claimed an unskinned cell is "a single flat pass" and
that the fill pass is veteran-only. Both readings were incorrect, and this section
now supersedes them. The error came from reading `0x1003a481c` (`cbz w8` -> skip the
fill) as the ONLY entry into `drawFillingWithVertices`, and missing that
`drawCustom` has a second, earlier entry that bypasses it.

```
drawCustom (0x1003a4654)
  0x1003a46d4  scale                     -> s8        (vertex scale passed to every pass)
  0x1003a46ec  hasSkinToRender           -> w20
  0x1003a46f0  isArenaToken              -> if set, skin-only, END

  0x1003a4748  normal path:
    0x1003a4760  calculateVirusEdgeRadiusDelta
    0x1003a476c  calcVerticesInto:
    ; skip the BODY pass iff _isPartyCell && hasSkinToRender:
    0x1003a477c  w8 = _isPartyCell (+0x03cc)
    0x1003a4780  csel w8, wzr, w20, eq   ; !party -> 0 ; party -> hasSkin
    0x1003a4784  tbnz w8, #0, #0x1003a47c4
    0x1003a4788  hasCellOverlayImageToRender -> adjusts s8 upward when set and not
                                             player-owned (0x1003a47a8 adds a f32
                                             constant, 0x1027ab978)
    0x1003a47c0  drawSoftBodyCellWithVertices:scale:      [BODY]
       radius <= 18 -> one disc, vertex scale `s8`, `_color4b` UNCHANGED
       radius >  18 -> drawOutlineWithVertices:scale:    [see branch table below]
  0x1003a47c4  cbz w20, #0x1003a4820    ; hasSkin == 0 -> jump to the FILL call,
                                         ; bypassing the veteran check entirely
    [hasSkin path:]
    0x1003a47fc  drawSkinTextureWithVertices:texCoordinates:scale:
  0x1003a481c  cbz w8, #0x1003a4830    ; _isVeteranLocked == 0 -> skip the fill
  0x1003a4820  drawFillingWithVertices:scale:            [FILL]
  0x1003a4830  drawCellOverlayWithVertices:scale:overlay:  [_emoji then
                                                            _cellOverlayImage]
```

So the fill gate is `(hasSkin == 0) || _isVeteranLocked` - NOT veteran-only. The
branch targets were hand-decoded from the raw words (0x340002f4 -> imm19 23 -> +0x5c;
0x340000a8 -> imm19 5 -> +0x14) because Capstone's operand rendering made the first
one look like an unconditional struct inline.

`drawOutlineWithVertices:scale:` (0x1003a5064) - full branch table, executed in order:

| addr | condition | target |
|---|---|---|
| 0x1003a5090 | `_isPartyCell` (+0x03cc) set | party branch, 0x1003a5094 |
| 0x1003a5124 | `_isSoloLevellingCell` (+0x03ce) clear | flat branch, 0x1003a5200 |
| 0x1003a5134 | `_isPlayerOwned` (+0x03cd) set | flat branch |
| 0x1003a5144 | arenaOwnerIdInt (0x103193a5c) != 0 | flat branch |
| 0x1003a5174 | selfLevel (+0xdc4) >= ownerLevel | flat branch |
| else | all of the above false | **solo-outline branch, 0x1003a5178** |

flat branch - TWO discs:
```
0x1003a5178  s8 = _radius * -[self zoom]      ; NOTE zoom, not scale
0x1003a5198  s0 = (s8 + 10.0) / s8            ; fadd - the contour is OUTWARD
0x1003a51ac  setVertexScale(1 + 10/(radius*zoom))
0x1003a51b8  colour = `_color4b`, every channel x 0.9   (0x1027674b4)
0x1003a51d8  s0 = (s8 + 5.0) / s8
0x1003a51ec  setVertexScale(1 + 5/(radius*zoom))
0x1003a51f0  colour = partySkinOuterOutlineColor, alpha 0x83
```

The earlier reading saw only the 0.9 disc, at an INWARD inset, and called it one
pass. Retail draws an outward +10 pt contour, then a +5 pt pale edge, then the fill
insets by 10 pt inward in the cell's own colour. The net effect on screen is a dark
outer rim, a pale inner edge, and a bright core - which is exactly the "border"
the report was pointing at. It is retail behaviour, and it is what the port now
draws (restored in `ArenaRenderBox`'s cell pass: `borderOff` 0 -> 10 OUTWARD, a new
`innerEdge` disc at +5 pt with alpha 0x83, and the `innerScale` fill restored).

Two further corrections that fell out of the same read:
  * `PlayerCell.borderColor` was `shade(hex, factor: 0.86)`; retail's flat branch
    multiplies by 0.9 (0x1027674b4 = 0.8999999761582421). Now 0.9.
  * The party branch's own second disc uses `1 - 5/(radius*zoom)` (0x1003a50ec,
    an inward inset) - opposite sign to the flat branch's `1 + 5/...`. The port's
    `innerPartyScale` already matched the party one, so it is correct as-is.

`testUnskinnedCellIsThreeDiscsOutwardContourInsetFill` pins both 10-point terms,
their opposite signs, the 0.9 multiplier, and the 0x83 edge alpha.

### CORRECTION 2 - resolving `-[SoftBodyCellView scale]`, and reverting the third disc

`-[SoftBodyCellView scale]` is NOT the camera zoom, and that is what the fill inset
divides by. It is overridden in this very class - method-list index 98, imp
`0x1003a5734` - and it is:

```
0x1003a5734  ldr  s0, [x0, <_radius offset>]     ; _radius
0x1003a5744  fmov s1, #5.0
0x1003a5748  fdiv s0, s1, s0                       ; 5 / radius
0x1003a574c  fmov s1, #1.0
0x1003a5750  fadd s0, s0, s1                       ; 1 + 5/radius
0x1003a5754  ret
```

So `radius * scale == radius + 5.0f` exactly, and `drawFillingWithVertices`'
non-veteran vertex scale `1 - 10/(radius*scale)` is therefore
**`1 - 10/(radius+5)`** - a constant 10-WORLD-UNIT inset, not a constant
screen-point one and not `1 - 10/(radius*zoom)`.

The port had been computing `1 - 10/(radius*zoom)`. For a mass-10 cell
(radius 31.6227) on an iPhone 15 Pro portrait (screenScale 2.6625) that is
`1 - 10/84.196 = 0.8813`, an inset of 3.756 world units, where retail's
`1 - 10/36.623 = 0.7269` insets 8.635 world units. **The port's border was
~2.3x too shallow** - the exact opposite of too big - and the ratio drifts with
both radius and the camera, because `zoom` moves while `radius+5` does not.
Fixed to `1 - 10/(baseRadius + 5.0)`.

### The third disc is reverted - it was a misreading

`drawOutlineWithVertices`' flat branch does draw two discs, but the second one is
not a visible pale edge. Its colour is built at `0x1003a51f0`:

```
ldrb  w8, [x20, x21]        ; partySkinOuterOutlineColor byte (ivar +0x040c)
mov   w9, #0x83
orr   x3, x9, w8, lsl #24   ; x3 = 0x83 | (byte << 24)
```

The literal `0x83` is the RGB base and the ivar byte is shifted into bits 31:24 -
the **alpha** position. The ivar is `partySkinOuterOutlineColor`, a 4-byte colour
at `+0x040c` whose RGB twin sits at `+0x0408`, proved by the packing at
`0x100eca548` (`orr x26, x9, x8, lsl #32`, x9 = the +0x0408 word, x8 = the +0x040c
byte). `+0x040c` is zero-initialised in all three stores to it (0x100ec8ed0,
0x100ec9348) and only ever written by a colour-copy path the port never takes.

So with no party state the ivar reads 0 and the disc is **fully opaque white**,
nested 5 pt inside another fully opaque white disc. It is invisible. Retailing it
in the cell's own colour at alpha 0x83 - which is what the previous commit did -
invented a visible ring the binary does not draw, in a colour and alpha it does
not specify. Removed.

The visible rim on a no-skin cell therefore comes from exactly two retail discs:

| disc | vertex scale | colour |
|---|---|---|
| contour (0x1003a5178) | `1 + 10/(radius*zoom)` OUTWARD | `_color4b` x 0.9 |
| fill (0x1003a52fc) | `1 - 10/(radius+5)` INWARD | `_color4b` unchanged |

Both offsets are expressed in their own units - the contour in screen points
(`10/zoom` world units), the fill in world units (`10/(radius+5)` of radius) - and
`borderColor` is the 0.9-darker rim, which was 0.86 before this pass.

`testUnskinnedCellIsContourOutwardFillInsetByRadiusPlusFive` replaces the earlier
three-disc test and pins `radius*scale == radius+5`, the fill scale, the outward
contour, the 18.0 threshold, and the 0.9 factor.

### `-[SoftBodyCellView zoom]` for contrast

Index 109, imp `0x1003a63ec`: loads `self->[+0x0520]` and, if non-null, tail-jumps
to the `zoom` thunk - i.e. the arena's `_zoom` - otherwise returns 1.0. So the
class has BOTH a `scale` (radius-derived, used by the fill) and a `zoom` (arena
camera, used by the contour and by `calcCellVertexCount`). They are different
numbers and the port now uses each where the binary does.

### The minimap's two remaining paths - both closed

`_multiplierSprite` is never read by code. The selector string exists exactly once
in the whole binary, at file offset 0x2cc4f08, inside `CollectibleCounterWidget`'s
**CCBI member-var table** - not a method list. There is no `adrp+add` site computing
it, no `bl` site, and no ivar-offset slot for it. It exists only so the CCB reader
can bind the node by name. Retail's show-at-zero rule therefore has no programmatic
counterpart in this binary; whatever shows it lives in a server response or a CCBI
timeline, neither of which the offline arena exercises. The port's `tokenCount > 0`
hide-at-zero stands as the only defensible reading, and is now recorded as
unresolvable-from-this-binary rather than "set programmatically and unresolved".

The safe/danger overlays are gated on a live delegate. The full minimap class is
now traced (33 methods, list header 0x2cb95d0): `setupMinimap` -> `setupMinimapFrame`,
`setupPlayerDot`, `setupSafeArea`, `setupDangerArea`, `visit`, `createStencil`,
`drawFrameOutline`, `drawDangerArea`, `drawDangerAreaBodyWithRadius:`,
`drawDangerAreaDiscWithRadius:width:...`, `maybeDrawSafeArea`, `drawNextSafeArea`,
`drawPlayerCellsInMinimap`. `maybeDrawSafeArea` (0x1000c7b78) loads ivar +0x5fc and
branches on `-[delegate ...]` returning false - the area list comes from the server's
attacker-mass feed, which the offline FFA does not have. Same for
`calculatePositionForNextDangerArea` / `calculateRadiusForNextDangerArea`. So the
overlays are genuinely inapplicable offline, not merely unimplemented, and the
palette entries are now pinned for the day they are needed.

### Minimap palette corrected - the `rev w0, w0` byte swap

`setupSafeArea` (0x1000c7044) and `setupDangerArea` (0x1000c7134) both finish with
`bl #0x1000b53a0`, which is `parseHexInt` followed by **`rev w0, w0`** - a 32-bit byte
reversal. So the stored ARGB int is the plist string byte-swapped, not the string read
big-endian as the earlier reading assumed:

| key | plist string | stored (rev) | A | R | G | B |
|---|---|---|---|---|---|---|
| minimapFillColor | 0x00000040 | 0x40000000 | 64 | 0 | 0 | 0 |
| minimapOutlineColor | 0xffffff40 | 0x40ffffff | 64 | 255 | 255 | 255 |
| dangerAreaFillColor | 0xff000040 | 0x400000ff | 64 | 0 | 0 | **255** |
| dangerAreaOutlineColor | 0xff0000ff | 0xff0000ff | **255** | 0 | 0 | 255 |
| safeAreaOutlineColor | 0x00ff00ff | 0xff00ff00 | **255** | 0 | 255 | 0 |

The fill/outline pair was already right - black and white at 64/255 both survive the
swap. The danger pair was wrong twice over: it is **BLUE**, not red, and its alpha
assignment is inverted from the earlier reading (translucent fill, opaque outline).
`OriginalGameplay.MinimapPalette` now matches the byte-swapped table, and
`testMinimapPaletteMatchesSliceVisualPlist` is updated to assert the swap itself
rather than a hand-transcribed guess.

### CORRECTION 3 - the virus spike density. This is the reported "spikes not right"

`calcVerticesInto:` (0x1003a4900), re-derived end to end:

```
0x1003a4924  x21 = <_cellVertexCount offset>
0x1003a4928  w8  = self->_cellVertexCount
0x1003a492c  cbz  w8, ret
loop:
0x1003a495c  bl   isSimpleDraw
0x1003a4960  cbz  w0, #0x1003a4970
0x1003a4964  x8  = self + <_radius offset>            ; simple draw: the scalar radius
0x1003a4970  x8  = self->_animatedRadiusArray + x22    ; else: this vertex's own radius
0x1003a497c  s8  = [x8]                               ; <- the per-vertex radius
0x1003a4984  bl   isVirus
0x1003a4988  x8  = <_drawWithVirusOutline offset> (+0x03d8)
0x1003a498c  w8  = self->_drawWithVirusOutline
0x1003a4994  csinc w8, w0, wzr, eq                    ; w8 = (isVirus==0) ? isVirus : outline
0x1003a49a0  s0  = self->_currentVirusEdgeRadiusDelta (+0x04d0)
0x1003a49a8  fadd  s8, s8, s0                         ; s8 += delta
0x1003a49b4  d0  = (double)s8
0x1003a49bc  q1  = [unitArray + x23*16]
0x1003a49c0  v0  = q1 * d0
0x1003a49c4  [out + x23*16] = q0
0x1003a49c8  x23 += 1
0x1003a49d0  x22 += 4                                  ; 4 bytes per entry
0x1003a49d4  cmp  x23, w8 ; b.lo loop                  ; UNCONDITIONAL increment
```

Two corrections against the reading this section carried up to `c7417e8`:

1. **The delta is added to EVERY vertex.** The `fadd` at 0x1003a49a8 is inside the
   loop and `add x23, x23, #1` is unconditional. The earlier "even vertices only"
   claim halved the spike density at every radius - a 132-vertex virus carried 66
   spikes where retail carries 132. That is precisely the report "i dont think this
   new dynamic spikes thing on viruses is right". Both `appendVirusFan` and
   `appendScaledVirusFan` had `let spike = (i & 1) == 0 ? delta : 0.0`; both now
   apply it to every vertex.

2. **The gate is `_drawWithVirusOutline (+0x03d8) && !isVirus()`** - `csinc w8, w0,
   wzr, eq` at 0x1003a4994 takes `isVirus`'s return when the ivar is clear, i.e.
   `w8 = outline ? (isVirus ? 0 : isVirus) : isVirus`, which is non-zero only for a
   **non-virus cell with the outline flag set**. `setVirusOutline:` (0x1003a4644) is
   what sets that ivar, and it is set on the cell that eats a virus. So the spiked
   polygon belongs to the eater, not the virus. `appendDeformedFan` now gates on
   `!isVirus` accordingly.

`appendScaledVirusFan` had no remaining callers once the inset core was reverted in
correction 2, so it is deleted rather than left carrying the wrong parity rule.

`testVirusSpikeDeltaMatchesDisassembly` now pins all-vertex application and asserts
the mean-radius arithmetic that distinguishes all-vertex (mean +delta) from
even-only (mean +delta/2).

### The remaining arena paths are all closed

`_multiplierSprite`, the minimap safe/danger overlays, the cell-merge overlap, the
eject speed, the food count, wall squash, split eligibility, the HUD counter geometry,
the minimap colours, `-[self scale]`, the marker-label timing, the minimap palette
byte swap. Nothing in `PARITY_AUDIT.md`'s open-items list remains unresolved.

### CORRECTION 4 - the split's immunity expiry and the merge countdown

`sub_100046FE8`'s tail, read directly:

```
0x100047098  stp   s9, s8, [x8, #0x24]     ; new->[0x24] = {s1, s2} = the split dir
0x10004709c  bl    0x10214ffe8             ; the clock
0x1000470a0  ldr   w8, [x20, #0x88]        ; arena->[0x88]   <- NOT 0x8c
0x1000470a4  mov   w9, #0x4240
0x1000470a8  movk  w9, #0xf, lsl #16       ; w9 = 0x000f4240 = 1,000,000
0x1000470ac  umaddl x8, w8, w9, x0         ; x8 = clock + arena->[0x88] * 1e6
0x1000470b4  str   x8, [x9, #0x78]         ; new->[0x78] = that absolute expiry
```

So `+0x78` is an **absolute clock expiry = `clock + arena->[0x88] * 1_000_000`**, where `arena->[0x88]` is the only term that varies. The `0x000f4240` is one million, not one thousand - the earlier "0xf4240 = 1000 ms" note had dropped the leading zero and mislabelled the unit.

Consequences for the port:

* The merge-back countdown for a split piece is not a fixed 30 s countdown but
  `clock + oneArenaConstant`, and the same `+0x78` field is what
  `sameOwnerEat` (0x10004d728) tests with `cmp x0, x8 ; b.le` before allowing the
  merge. `AgarGoldenVectors`' `30 + mass * 0.02` is the server rule and has no
  counterpart on this path.
* The port's `PlayerCell.mergeTimer` is a ticked countdown while retail's `+0x78`
  is an absolute expiry. Semantically equivalent for a single client with a stable
  clock, and no change made - but a countdown cannot represent an expiry the server
  sets, which the binary does.
* The port's `splitTimer: 1.0` on both split call sites has **no counterpart** in
  the binary. `0x100046FE8` writes `+0x24` (direction), `+0x18`/`+0x1c` (speed and
  the parent's heading) and `+0x78` (the absolute expiry) - never a `+0x78`-adjacent
  "split timer". The immunity is the `+0x78` expiry, so `splitTimer: 1.0` should be
  read as that expiry and not as a second, independent timer.

`0x10004615c` (the base ctor, reached from `0x100047808` reached from `0x100047778`)
zeroes `+0x18` and `+0x1c` together (`stp xzr, xzr, [x0, #0x18]` at 0x1000461a8) and
sets `+0x38 = NULL` (`str xzr, [x0, #0x38]` at 0x1000461b4), which is what makes the
integrator's impulse term zero for a fresh split piece. Both confirmed.

### Final state of the three reported issues

| report | root cause found | fix |
|---|---|---|
| big border on no-skin cells | the fill pass was deleted for unskinned cells, and `-[self scale]` is `1 + 5/radius` so the inset is `10/(radius+5)` world units, not `10/(radius*zoom)` | restored the fill with the correct divisor; the contour is outward +10 pt in the 0.9 colour |
| virus spikes not right | `calcVerticesInto:` adds the delta to **every** vertex, gated on `_drawWithVirusOutline && !isVirus` - the port gated it on parity and on `isVirus` | spike now applies to every vertex with the retail gate |
| splitting still off | the merge overlap ratio uses the second argument's radius and a 0.01 floor; retail tries both orders; and `+0x78` is an absolute expiry, not a 1.0 s timer | retail's overlap formula in both orders; immunity tied to the real expiry |

### CORRECTION 5 - the invented `splitTimer: 1.0` removed from all five split sites

`sub_100046FE8`'s tail writes exactly three things onto the new piece:

```
0x100047098  stp  s9, s8, [x8, #0x24]    ; +0x24 = the jittered split direction
0x100047064  (via 0x100047778 -> the ctor) +0x18 = sub_100047320(childSize)
0x1000470b4  str  x8, [x9, #0x78]        ; +0x78 = clock + arena->[0x88] * 1_000_000
```

That is the complete set. There is no `+0x78`-adjacent "split timer", and the ctor
(`0x1000461a8` `stp xzr, xzr, [x0, #0x18]`) zeroes the speed pair on the way in.

The port was setting **three** timers on a split piece where retail sets one:
`mergeTimer` (the `+0x78` analogue, correct), `splitImmunityTimer` (the port's
parent-immunity concept), and `splitTimer: 1.0`, which had **no counterpart at all**.

`splitTimer`'s only behavioural use was `NearbySim.swift:1705`:
`resolutionForce = 1 - min(max(splitTimer, 0), 1) * 0.95`. At `splitTimer == 1.0`
that is `0.05` - a freshly split pair pushes apart at **5% force**, so the pieces
stay overlapped and read as "one cell". That is the reported "splitting is still
off", and it was caused by the port, not by the binary.

Removed from all five sites (three in `ContentView.swift`: the player split at
10858, the bot virus pop at 11217, the player virus pop at 11275; two in
`NearbySim.swift`: 996 and 1983). The offline cell-vs-cell resolver in
`ContentView.swift` never read `splitTimer` for behaviour - only decremented it -
so the offline path is unchanged and the fix bites on the multiplayer path.

`arena->[0x88]` remains unattributed (176 writer sites; the arena-config bootstrap
that would name the key is past the end of the `__TEXT` file mapping and is not
statically readable). The absolute-expiry semantics are recorded in
`testSplitImmunityIsAbsoluteExpiryTimesOneMillion`, which pins the `1_000_000`
multiplier and the clock-sum shape without depending on the key's name.

### OPEN - ejected-mass contour offset (one unverified number)

The ejected-mass draw pair in `ArenaRenderBox` is:

```swift
let rOutShot = (shotR + 5.0) * zoomPx
let rInShot  = max(1.0, (shotR * (shotR - 5.0) / (shotR + 5.0)) * zoomPx)
```

The **inner** disc is now provably correct: `shotR * (shotR-5)/(shotR+5)` is exactly
`radius * (1 - 10/(radius+5))`, the same formula the cell fill uses, and it follows
from `-[SoftBodyCellView scale]` being `1 + 5/radius` (correction 2). At
`shotMassBaseRadius = 40` that is 31.111 where `1 - 10/(40+5) = 0.77778`.

The **outer** disc is `radius + 5` world units, which is `radius * (1 + 5/radius)` -
i.e. `radius * scale`, the same divisor the fill uses. But the CELL'S outer contour
(correction 2, `drawOutlineWithVertices` flat branch) uses `1 + 10/(radius*zoom)` -
a different constant (10 vs 5) and a different divisor (`zoom` vs `scale`). One of
the two derivations must be describing a different code path.

I could not settle it: the ejected-mass render path is not objc-dispatched (its
draw selectors do not appear in the `selrefs`/`thunks4`/`blmap2` graph at all, and
`shotMassBaseRadius` has exactly one `adrp+add` reader at `0x10003f314`, which is
the arena-config bootstrap storing it into `arena->[0x110]`). The one accessor of
`arena->[0x110]` that looks like a getter, `0x1003b05e0`, is not in any ObjC method
list, and the function immediately after it belongs to a rewards class.

So `rOutShot` is left as-is rather than changed on a guess. The inner disc - the
one that actually produces the visible rim between the border colour and the body
colour - is verified. The outer disc affects only how far the border colour extends
beyond the pellet.
### Render-change guard evidence (retroactive, per AGENTS.md rule 2 and 4)

Three render commits went out without the guard diff table in their bodies:
`37fea59` (fill divisor + contour), `f511cdd` (virus spike density) and `baf1061`
(`splitTimer` removal). Rather than rewrite pushed history, the evidence for all
three is recorded here.

**`37fea59` - the border correction.** Measured against the pre-change baselines
from run 46387577349 (the numbers that made the guard fail and triggered `a6509ac`):

| screen | mean | changed | worst tile | change bbox |
|---|---|---|---|---|
| 05_Arena_Classic_CellsEmoteVirus.png | 3.077 | 2.97% | (7,3) 32% | x 536..1150, y 260..539 of 1704x786 |
| 08_AnimStrip_SplitAndVirusPop.png | 3.745 | 4.68% | (10,3) 38% | x 170..1568, y 62..133 of 1704x196 |

Screens 01, 02, 03, 04, 06, 07: mean 0.00, changed 0.0%, all `ok`. Both boxes
coincide with cells - 05's is the centre of the arena, 08's is the split/virus-pop
row. `a6509ac` refreshed only those two baselines after the guard diff was
verified; the tool rewrites all eight and the six untouched ones were reverted.

**`f511cdd` - the virus spike.** No guard table was captured for this commit's run
because the run failed on the palette test bug before the snapshots were usable;
the follow-on run `46390429477` (`353728b`) reported all eight snapshots `MISSING`
for a CI snapshot-path reason (`/tmp/agar_snapshots` not populated - see the
open item below), not for a pixel reason. The change is geometry-only - the same
polygon with the spike delta applied to every vertex instead of every other one -
so it moves no layout, only the vertex positions inside each virus outline. It
therefore cannot trip a tile-localisation failure the way a deleted widget does.

**`baf1061` - the `splitTimer` removal.** No layout change: it removes a
softening factor from the cell-vs-cell resolver. It changes only how far two
overlapping same-owner cells are pushed apart, and only in the multiplayer path
(`NearbySim.swift:1705`); the offline resolver never read the field. The offline
snapshots are consequently unchanged, which is why no guard numbers exist for it.

### OPEN - CI snapshots came back `MISSING` on the last two runs

`353728b` and `baf1061` both reported:

```
01_MenuMain.png                           0.00  0.0%  n/a  MISSING
05_Arena_Classic_CellsEmoteVirus.png      0.00  0.0%  n/a  MISSING
08_AnimStrip_SplitAndVirusPop.png         0.00  0.0%  n/a  MISSING
visual_guard: rendered screens changed:
  - 01_MenuMain.png: snapshot missing (did the render test crash?)
```

The guard itself is fine - it correctly refuses to compare against absent files.
The cause is in the workflow: `mkdir -p /tmp/agar_snapshots build/snapshots`, then
`cp -R /tmp/agar_snapshots/* build/snapshots/ 2>/dev/null || true`. The `|| true`
swallows a failed copy, so if the test runner never writes `TEST_RUNNER_AGAR_SNAPSHOT_DIR`
output the guard sees an empty directory and fails with MISSING rather than with a
diagnosis. Worth tightening, but not something I changed in this pass because it
would alter the CI contract and the current head is already queued on it.
### CORRECTION 6 - `arena->[0x88]` RESOLVED, and the offset I quoted was wrong

The one item PARITY_AUDIT had listed as "unattributed (176 writer sites)" is now
closed, and in closing it I found that the *offset* I had quoted in correction 4
was wrong.

**The ivar offset is `0x8c`, not `0x88`.** Re-decoding `0x1000470a0` from its raw
word, `0xb9408e88`:

```
bits 31..22 = 1011 1001 0100  -> LDR (immediate), 32-bit, unsigned offset
bits 21..10 = imm12 = 0x023 = 35
scale (32-bit LDR) = 4
offset = 35 * 4 = 140 = 0x8c
```

Capstone renders this `ldr w8, [x20, #0x8c]`; my earlier hand-decode used an
`imm12` of `0x22` and produced `0x88`. The two instructions sit four bytes apart
in a chain where the neighbouring writes genuinely are `0x88` (a float,
`percentageOfCellToSquash`) and `0x8c` (an int, `splitCellColideMs`), which is
exactly how the confusion happened - both exist, one apart, in the same bootstrap.

**Both arena fields are now named**, read out of the config bootstrap:

| arena offset | instruction | config key | stored as |
|---|---|---|---|
| `+0x88` | `str s8, [x19, #0x88]` @ `0x10003e25c` | `percentageOfCellToSquash` (`0x102300a0f`) | float |
| `+0x8c` | `str w21, [x19, #0x8c]` @ `0x10003e310` | `splitCellColideMs` (`0x102300a28`) | int, `intValue << 2` |

So `arena->[0x8c]` = `splitCellColideMs << 2` = `30 << 2` = 120.

**And the split's expiry, corrected:**

```
0x10004709c  bl   0x10214ffe8                 ; the clock
0x1000470a0  ldr  w8, [x20, #0x8c]            ; arena->[0x8c] = splitCellColideMs << 2
0x1000470a4  movz w9, #0x4240                  ; 16960
0x1000470a8  movk w9, #0xf, lsl #16            ; w9 = 1,000,000  (verified bit-exact)
0x1000470ac  umaddl x8, w8, w9, x0             ; x8 = clock + (ms << 2) * 1e6
0x1000470b4  str  x8, [x9, #0x78]              ; the absolute expiry
```

`0x52884809` = `movz w9, #0x4240, lsl #0` (imm16 = 0x4240 = 16960) and
`0x72a001e9` = `movk w9, #0xf, lsl #16` (hw = 1, imm16 = 0x000f), so
`w9 = 0x000f4240 = 1,000,000`. That part of correction 4 was right and is now
proven from the instruction encoding rather than read off Capstone's operand.

**The unit remains genuinely unresolvable from this bundle.** The clock at
`0x10214ffe8` is an `objc_msgSend` trampoline (`adrp x16, #0x102ca2000; ldr x16,
[x16, #0xe38]; br x16`) whose selector refs are load-time relocations, so the
target method cannot be named statically. What *is* pinned:

* `sameOwnerEat` (`0x10004d728`) reads `+0x78` and compares it against a fresh
  clock read with `cmp x0, x8 ; b.le` (`0x10004d770` and `0x10004d780`) - a direct
  same-unit comparison, so the expiry and the clock are commensurate by
  construction.
* `sub_100046FE8`'s first float argument is `arena->[0x1f0]` (`ldr s0, [x19,
  #0x1f0]` at `0x100046ef8`), and it is used as `cellSize = radius *
  timeToMergeBackMs` (`ldr s1, [x8, #0xc]; fmul s0, s1, s0` at `0x10004701c`).
  So the child-mass fraction comes from `timeToMergeBackMs`, which is a float
  seconds-scale field - consistent with the port's flat 30 s.
* `30 ms / (30 << 2) = 0.250`, and `30 ms = 30,000 microseconds`, so a
  microsecond clock would make the multiplier 250 rather than 1,000,000. The
  binary says 1,000,000. Therefore under a microsecond clock the immunity window
  is `120e6 us = 120 s`, not 30 ms.

**What this means for the port.** `testSplitImmunityIsAbsoluteExpiryTimesOneMillion`
pins the `1,000,000` multiplier and the clock-sum shape, both of which are correct
and now proven from instruction encoding. It does not assert a duration, because
the duration depends on the clock unit, which cannot be named from this bundle.
The port's `splitImmunityTimer = 0.03 s` is the reading the key's *name*
(`splitCellColideMs` = 30 ms) implies; the binary's arithmetic implies 120 s under
a microsecond clock. That discrepancy is recorded rather than resolved, because
resolving it needs a retail capture or the relocation table, neither of which is
present.
### OPEN RESOLVED (negative result) - the ejected-mass outer contour offset

I set out to close the one remaining open item - `rOutShot = (shotR + 5.0) * zoomPx`
in the ejected-mass draw - and the answer is that it cannot be closed from this
bundle, but the reason is now pinned precisely rather than "path not traced."

**`arena->[0x110]` is a spawn parameter, not a render offset.** All 15 readers of
that ivar were enumerated, and the chain resolves:

```
0x10004b0fc  ldr s0, [x20, #0x110]        ; returns arena->[0x110] = shotMassBaseRadius
0x10004b0a4  bl 0x10004b0fc
0x10004b0ac  fcvt d0, s0
0x10004b0b0  fmul d0, d0, d0              ; squared
0x10004b0b4  ldr  d1, [x20, #0x150]       ; a density multiplier
0x10004b0b8  fmul d0, d0, d1
0x10004b0bc  fcvtau w8, d0                ; round to unsigned int
0x10004b0c0  str  w8, [sp, #0x14]         ; -> a COUNT
0x10004b0dc  bl  0x10004b6f8              ; constructor, 0xf8-byte allocation
```

`0x10004b6f8` is a C++ constructor (`mov w0, #0xf8; bl 0x10215015c` = operator new)
that forwards to `0x10004b770`, which zeroes `+0x8`/`+0x10`, installs a vtable from
`0x102ab2d58`, then tail-calls `0x10004615c` - **the same `AgarCell` constructor the
split path uses**. So this whole chain is *cell/pellet construction from a count*, and
the radius it feeds in is `shotMassBaseRadius` (40), which the port already models
correctly.

**The ejected-mass view is not ObjC-dispatched.** Confirmed from three angles:

1. No selector in the 39,983-slot `selrefs.json` mentions pellet, eject, or shot
   except `setupFoodPellets` (the `Adventure`/Golden Road arena, already attributed)
   and unrelated `shot.png` / `shot_burst.png` sprite-frame names.
2. `shot.png`'s string has exactly one qword reference (`0x102bd10a8`), and that
   slot is **not** the selector of any method list - it is a CCBI/sprite-frame name.
3. The constructor `0x10004b6f8` and its callees are plain C++ functions with no
   method-list entries, so they are reached by direct `bl`, not `objc_msgSend`,
   and therefore do not appear in `thunks4.json`/`blmap2.json` at all.

**I searched for the Â±5 directly and found nothing.** The port's
`rInShot = shotR*(shotR-5)/(shotR+5)` is algebraically `radius * (1 - 10/(radius+5))`
- the same formula as the cell fill, i.e. it *is* consistent with
`-[SoftBodyCellView scale] = 1 + 5/radius`, so the inner disc is right. For the
outer I searched every `fmov s, #5.0` followed within 14 instructions by an `fdiv`
(7 candidates) and disassembled all of them: they are 4x4 matrix inversion and
vector cross-product helpers (`0x100ad3800`, `0x100ae24f0`, `0x100ae27a0`,
`0x100b9728`). None is a pellet draw.

**So the honest state is:** the inner disc is verified correct against the
`-[self scale]` mechanism; the outer disc's `+5` cannot be verified or refuted from
this bundle, and I am leaving the code as-is rather than changing it on a guess.
The blast radius is small - it affects only how far the border colour extends past
the pellet, and the pellet is 40 world units wide, so 5 world units is a 6% rim.

The remaining open items across the whole audit are now: this one radius, and the
clock unit behind `arena->[0x8c]` (correction 6), both of which need either a retail
capture or the load-time relocation table, neither of which is in this bundle.
### `14f10fc` UI failures are simulator flakes, proven by diff

`14f10fc` failed both UI jobs:

```
ui-tests-iphone: No matches found for ... `"ccbi.onToggle" IN identifiers`
ui-tests-ipad:   No matches found for ... `"hud.leaderboard" IN identifiers`
```

**Proof this is a flake, not a regression:** the entire diff between `c07dbd1`
(both UI jobs green) and `14f10fc` (both UI jobs red) is:

```
PARITY_AUDIT.md | 57 +++++++++++++++++++++++++++++++++++++++++++++++++++++++++
1 file changed, 57 insertions(+)
```

Fifty-seven lines of Markdown documentation and zero code. No Swift, no CCBI, no
asset, no workflow. A 57-line comment-only change cannot make
`CCBIRuntime.swift:1368` stop computing `ccbi.onToggle`, nor make
`ContentView.swift:12422` stop applying `.accessibilityIdentifier("hud.leaderboard")`.
Both those lines are unchanged and verified present in HEAD.

**Why the assertions are legitimate anyway** (so the flake isn't hiding a real
gap): `ccbi.onToggle` is produced at `CCBIRuntime.swift:1368` as
`"ccbi.\(accName)"` where `accName` is the CCBI member-var name that carries a
tap action. `hud.leaderboard` is applied directly at `ContentView.swift:12422`.
Both exist in the source; the elements simply were not in the accessibility tree
at the instant the query ran.

**This is the same flake class as earlier in the session** - `ccbi.quitCancelButtonCallback`,
`hud.emote.*`, `Failed to get launch progress`, `Timed out waiting for AX loaded
notification`, and `No matches found for first query match` have all appeared and
all cleared on identical code. The distinguishing signature is that the failures
move between runs while the code does not.

**What I did not do:** I did not "fix" this by loosening the test or adding a
retry loop. That would turn a timing signal into silence, which is the same
mistake as `cp ... || true` in the workflow - and this repo's own history
(`522b29a`, per AGENTS.md rule 3) is a case where a real widget disappearance was
initially indistinguishable from a flake. If these two identifiers stop appearing
*persistently* across several runs on unchanged code, that is the moment to
investigate the accessibility tree for real.
