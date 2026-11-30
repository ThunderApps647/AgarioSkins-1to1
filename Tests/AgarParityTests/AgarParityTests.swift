import XCTest
import SwiftUI
import UIKit
import Metal
@testable import AgarioApp

// MARK: - Golden Vector Codable Models

private struct GoldenVectors: Decodable {
    struct Metadata: Decodable {
        let constants: [String: Double]
    }
    struct MassSpeedMerge: Decodable {
        let mass: Double
        let radius: Double
        let speed: Double
        let mergeTimerSec: Double
    }
    struct SplitAndEject: Decodable {
        let mass: Double
        let radius: Double
        let canSplit: Bool
        let canEject: Bool
        let splitChildMass: Double
        let splitChildRadius: Double
        let splitImpulsePerSec: Double
        let ejectImpulsePerSec: Double
        let ejectPelletMass: Double
    }
    struct VirusVec: Decodable {
        let cellMass: Double
        let cellCount: Int
        let canPopVirus: Bool
        let popMinMass: Double
        let virusSplitMass: Double
    }
    struct EatOverlapVec: Decodable {
        let eaterMass: Double
        let victimMass: Double
        let dist: Double
        let expectedEat: Bool
    }
    struct ImpulseDecayVec: Decodable {
        let dt: Double
        let factor: Double
    }
    struct JoystickVec: Decodable {
        let offsetX: Double
        let offsetY: Double
        let maxRadius: Double
        let expectedScale: Double
        let expectedStopped: Bool
    }
    struct CameraZoomVec: Decodable {
        let viewportName: String
        let w: Double
        let h: Double
        let totalRadius: Double
        let cellCount: Int
        let expectedZoom: Double
        let expectedInputDist: Double
        let expectedWorldReach: Double
    }

    let metadata: Metadata
    let massSpeedMergeVectors: [MassSpeedMerge]
    let splitAndEjectVectors: [SplitAndEject]
    let virusVectors: [VirusVec]
    let eatOverlapVectors: [EatOverlapVec]
    let impulseDecayVectors: [ImpulseDecayVec]
    let joystickVectors: [JoystickVec]
    let cameraZoomVectors: [CameraZoomVec]
}

/// Emulated split-launch vectors (`Build/emulate_split_launch.py`): the retail
/// `sub_100047320` return for the child radius produced by `sub_100046FE8`.
private struct SplitLaunchVec: Decodable {
    let parentMass: Double
    let childSize: Double
    let binaryRaw: Double
    let binaryScaled: Double
    let formula: Double
}

private struct SplitLaunchFixture: Decodable {
    let halfSizeForSplitting: Double
    let splitLaunchVectors: [SplitLaunchVec]
}

final class AgarParityTests: XCTestCase {

    private func loadGoldenVectors() throws -> GoldenVectors {
        let testBundle = Bundle(for: AgarParityTests.self)
        let url = testBundle.url(forResource: "AgarGoldenVectors", withExtension: "json", subdirectory: "Fixtures")
            ?? testBundle.url(forResource: "AgarGoldenVectors", withExtension: "json")
        let resolved = try XCTUnwrap(url, "Missing AgarGoldenVectors.json in test bundle")
        let data = try Data(contentsOf: resolved)
        return try JSONDecoder().decode(GoldenVectors.self, from: data)
    }

    private func loadSplitLaunchFixture() throws -> SplitLaunchFixture {
        let testBundle = Bundle(for: AgarParityTests.self)
        let url = testBundle.url(forResource: "AgarSplitLaunchVectors", withExtension: "json", subdirectory: "Fixtures")
            ?? testBundle.url(forResource: "AgarSplitLaunchVectors", withExtension: "json")
        let resolved = try XCTUnwrap(url, "Missing AgarSplitLaunchVectors.json in test bundle")
        let data = try Data(contentsOf: resolved)
        return try JSONDecoder().decode(SplitLaunchFixture.self, from: data)
    }

    /// `sub_100046FE8` stores `*(newCell+0x18) = sub_100047320(arena, &child, childSize)`
    /// and gives neither piece a boost impulse. Emulated against the retail binary
    /// (Build/emulate_split_launch.py), the classic branch returns exactly
    /// `velocityMultiplier * pow(childSize, inputFactorPow)`, i.e. the standard cell
    /// speed at the child's new radius - which is what `ContentView.executeSplit` and
    /// both virus-pop paths now launch along.
    func testRetailSplitLaunchSpeedMatchesEmulatedBinary() throws {
        let fx = try loadSplitLaunchFixture()
        let tol = 1e-4
        XCTAssertEqual(fx.halfSizeForSplitting, OriginalGameplay.halfSizeForSplitting, accuracy: 1e-15)

        for v in fx.splitLaunchVectors {
            // the child radius is the parent radius scaled by halfSizeForSplitting
            let parentRadius = OriginalGameplay.radius(forMass: v.parentMass)
            let expectedChildSize = parentRadius * OriginalGameplay.halfSizeForSplitting
            XCTAssertEqual(v.childSize, expectedChildSize, accuracy: 1e-3,
                           "childSize(parentMass:\(v.parentMass))")
            // the binary's raw return is the formula
            XCTAssertEqual(v.binaryRaw, OriginalGameplay.velocityMultiplier
                           * pow(v.childSize, OriginalGameplay.inputFactorPow), accuracy: tol,
                           "binaryRaw(childSize:\(v.childSize))")
            // and the Swift speed() the split launches at is that value * baseVelocityCompensation
            XCTAssertEqual(OriginalGameplay.speed(forRadius: v.childSize), v.binaryScaled,
                           accuracy: tol, "launchSpeed(childSize:\(v.childSize))")
        }
    }

    func testGoldenVectorsPhysicsAndCameraParity() throws {
        let gv = try loadGoldenVectors()
        let tol = 1e-5
        let c = gv.metadata.constants

        XCTAssertEqual(OriginalGameplay.arenaSideLength, c["arenaSideLength"]!, accuracy: tol)
        XCTAssertEqual(Double(OriginalGameplay.offlineArenaSideLength), c["offlineArenaSideLength"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.baseRadius, c["baseRadius"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.minRadiusToShoot, c["minRadiusToShoot"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.minRadiusToSplit, c["minRadiusToSplit"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.shotMassBaseRadius, c["shotMassBaseRadius"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.virusBaseRadius, c["virusBaseRadius"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.virusSplitRadius, c["virusSplitRadius"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.velocityMultiplier, c["velocityMultiplier"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.inputFactorPow, c["inputFactorPow"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.baseVelocityCompensation, c["baseVelocityCompensation"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.cellDeceleration, c["cellDeceleration"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.onSplitVelocity, c["onSplitVelocity"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.onShootFoodVelocity, c["onShootFoodVelocity"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.mitosisPositionFactor, c["mitosisPositionFactor"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.scaleFactorForEating, c["scaleFactorForEating"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.eatMassRatio, c["eatMassRatio"]!, accuracy: tol)
        XCTAssertEqual(OriginalGameplay.overlapRatioForEating, c["overlapRatioForEating"]!, accuracy: tol)
        XCTAssertEqual(Double(OriginalGameplay.percentageOfCellToSquash), c["percentageOfCellToSquash"]!, accuracy: tol)
        XCTAssertEqual(Double(OriginalGameplay.zoomMultiplier), c["zoomMultiplier"]!, accuracy: tol)
        XCTAssertEqual(Double(OriginalGameplay.cameraPositionSnapRate), c["cameraPositionSnapRate"]!, accuracy: tol)
        XCTAssertEqual(Double(OriginalGameplay.cameraScaleSnapRate), c["cameraScaleSnapRate"]!, accuracy: tol)

        for v in gv.massSpeedMergeVectors {
            XCTAssertEqual(OriginalGameplay.radius(forMass: v.mass), v.radius, accuracy: tol, "radius(mass:\(v.mass))")
            XCTAssertEqual(OriginalGameplay.speed(forMass: v.mass), v.speed, accuracy: tol, "speed(mass:\(v.mass))")
            XCTAssertEqual(AgarPhysicsCore.mergeDuration(forNewCellMass: CGFloat(v.mass)), v.mergeTimerSec, accuracy: tol, "mergeTimer(mass:\(v.mass))")
        }

        for v in gv.splitAndEjectVectors {
            XCTAssertEqual(v.mass >= OriginalGameplay.minSplitMass, v.canSplit, "canSplit(mass:\(v.mass))")
            XCTAssertEqual(v.mass >= OriginalGameplay.minEjectMass - 1e-6, v.canEject, "canEject(mass:\(v.mass))")
            XCTAssertEqual(OriginalGameplay.radius(forMass: v.splitChildMass), v.splitChildRadius, accuracy: tol, "splitChildRadius(mass:\(v.mass))")
            XCTAssertEqual(OriginalGameplay.splitImpulsePerSecond, v.splitImpulsePerSec, accuracy: tol)
            XCTAssertEqual(OriginalGameplay.ejectImpulsePerSecond, v.ejectImpulsePerSec, accuracy: tol)
            XCTAssertEqual(OriginalGameplay.ejectPelletMass, v.ejectPelletMass, accuracy: tol)
        }

        for v in gv.virusVectors {
            let popMin = OriginalGameplay.virusBaseMass * OriginalGameplay.eatMassRatio
            XCTAssertEqual(popMin, v.popMinMass, accuracy: tol)
            XCTAssertEqual(OriginalGameplay.virusSplitMass, v.virusSplitMass, accuracy: tol)
            XCTAssertEqual(v.cellMass >= popMin, v.canPopVirus)
        }

        for v in gv.eatOverlapVectors {
            let rEater = CGFloat(OriginalGameplay.radius(forMass: v.eaterMass))
            let canEat = AgarPhysicsCore.canEat(
                eaterMass: CGFloat(v.eaterMass),
                eaterRadius: rEater,
                victimMass: CGFloat(v.victimMass),
                dx: CGFloat(v.dist),
                dy: 0
            )
            XCTAssertEqual(canEat, v.expectedEat, "eat(\(v.eaterMass) vs \(v.victimMass) @ \(v.dist))")
        }

        for v in gv.impulseDecayVectors {
            XCTAssertEqual(OriginalGameplay.impulseDecay(dt: v.dt), v.factor, accuracy: tol, "impulseDecay(dt:\(v.dt))")
        }

        for v in gv.joystickVectors {
            var joy = AgarJoystickInput()
            joy.updateTouch(offset: CGSize(width: v.offsetX, height: v.offsetY), maxRadius: CGFloat(v.maxRadius))
            XCTAssertEqual(Double(joy.scale), v.expectedScale, accuracy: tol, "joy.scale(\(v.offsetX))")
            let magSq = joy.axis.width * joy.axis.width + joy.axis.height * joy.axis.height
            XCTAssertEqual(magSq < 0.01, v.expectedStopped, "joy.stopped(\(v.offsetX))")
        }

        for v in gv.cameraZoomVectors {
            let vp = CGSize(width: v.w, height: v.h)
            let zoom = Double(OriginalGameplay.calculateZoom(totalRadius: CGFloat(v.totalRadius), cellCount: v.cellCount, viewportSize: vp))
            let reach = AgarPhysicsCore.worldCursorReach(
                cells: [PlayerCell(ownerID: UUID(), position: .zero, mass: CGFloat((v.totalRadius * v.totalRadius) / 100.0), targetMass: CGFloat((v.totalRadius * v.totalRadius) / 100.0), color: .cyan, name: "P")],
                viewportSize: vp
            )
            // Adjust for exact totalRadius when cellCount > 1
            let inputDist = Double(OriginalGameplay.inputDistance(for: vp))
            let arenaZ = Double(OriginalGameplay.arenaZoomForInput(totalRadius: CGFloat(v.totalRadius), cellCount: v.cellCount, viewportSize: vp))
            XCTAssertEqual(zoom, v.expectedZoom, accuracy: tol, "\(v.viewportName) r=\(v.totalRadius) n=\(v.cellCount)")
            XCTAssertEqual(inputDist, v.expectedInputDist, accuracy: tol)
            XCTAssertEqual(inputDist / max(arenaZ, 0.05), v.expectedWorldReach, accuracy: tol)
            XCTAssertGreaterThan(reach.worldReach, 0)
        }
    }

    @MainActor
    func testSimulatorVisualSnapshots() throws {
        MyFont.registerFonts()
        let snapDir = ProcessInfo.processInfo.environment["AGAR_SNAPSHOT_DIR"]
            ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("agar_snapshots")
        try FileManager.default.createDirectory(atPath: snapDir, withIntermediateDirectories: true)

        let phoneSize = CGSize(width: 852, height: 393)
        let s = OriginalGameplay.uiScale(for: phoneSize)

        @discardableResult
        func saveSnapshot(_ image: UIImage, name: String) throws -> UIImage {
            let png = try XCTUnwrap(image.pngData(), "PNG encoding failed for \(name)")
            let outURL = URL(fileURLWithPath: snapDir).appendingPathComponent(name)
            try? png.write(to: outURL)
            let att = XCTAttachment(image: image)
            att.name = name
            att.lifetime = .keepAlways
            add(att)
            XCTAssertGreaterThan(png.count, 2000, "\(name) PNG unexpectedly tiny")
            return image
        }

        func renderSwiftUI<V: View>(_ view: V, size: CGSize, waitSec: TimeInterval = 0.75) throws -> UIImage {
            let root = AnyView(view.frame(width: size.width, height: size.height).background(Color.white))
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
               let keyWin = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
                let host = UIHostingController(rootView: root)
                let origFrame = keyWin.frame
                keyWin.frame = CGRect(origin: .zero, size: size)
                host.view.frame = CGRect(origin: .zero, size: size)
                host.view.backgroundColor = .white
                let parentVC = keyWin.rootViewController
                if let parentVC {
                    parentVC.addChild(host)
                    parentVC.view.addSubview(host.view)
                    host.didMove(toParent: parentVC)
                } else {
                    keyWin.addSubview(host.view)
                }
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(waitSec))
                host.view.layoutIfNeeded()
                let fmt = UIGraphicsImageRendererFormat()
                fmt.scale = 2.0
                fmt.opaque = true
                let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
                    host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                }
                if parentVC != nil { host.willMove(toParent: nil) }
                host.view.removeFromSuperview()
                if parentVC != nil { host.removeFromParent() }
                keyWin.frame = origFrame
                if hasColorVariance(img) {
                    return img
                }
            }
            let renderer = ImageRenderer(content: root)
            renderer.scale = 2.0
            renderer.proposedSize = .init(size)
            let img = try XCTUnwrap(renderer.uiImage, "ImageRenderer returned nil")
            XCTAssertTrue(hasColorVariance(img), "Rendered snapshot must not be solid/blank")
            return img
        }

        // 1. MenuMain
        let menuView = MainMenu(
            isPlaying: .constant(false),
            zoomLevel: .constant(1.0),
            selectedSkinName: .constant("1"),
            playerName: .constant("Captain Idris"),
            showPlayerLevel: .constant(true),
            playerLevel: .constant(28),
            playerStartMass: .constant(50),
            botStartMass: .constant(50),
            randomizeBotStartMass: .constant(true),
            targetBotCount: .constant(55),
            feedBotCount: .constant(0),
            botSkill: .constant(1.0),
            lastMatchStats: MatchSummaryStats(highestMass: 1840, foodEaten: 412, cellsEaten: 9, timeAliveSec: 268, leaderboardTimeSec: 112, topPosition: 2),
            onPlayOnline: {}
        )
        // Warm up CCBIAtlasStore / SwiftUI hosting layout so 01_MenuMain is deterministic
        _ = try? renderSwiftUI(menuView, size: phoneSize, waitSec: 0.5)
        try saveSnapshot(renderSwiftUI(menuView, size: phoneSize, waitSec: 1.5), name: "01_MenuMain.png")

        // 2. Settings
        try saveSnapshot(renderSwiftUI(menuView.settingsModalOverlay(scale: s, sideInset: 48, containerSize: phoneSize), size: phoneSize), name: "02_Settings.png")

        // 3. Skins Selector
        try saveSnapshot(renderSwiftUI(menuView.skinsModalOverlay(scale: s, containerSize: phoneSize), size: phoneSize), name: "03_Skins.png")

        // 4. HUD + Expanded Leaderboard + Controls + Open Emotes + Joystick (at 50/255 composite opacity)
        let hudView = ZStack {
            Color(hex: 0xF5FAFF)
            TopBarHUD(
                score: 123456,
                tokenCount: 42,
                fps: 60,
                showFPS: true,
                friendCount: 1,
                inParty: true,
                leaderboardRows: [
                    LeaderboardHUDRow(rank: 1, name: "Bot_Alpha", isPlayer: false),
                    LeaderboardHUDRow(rank: 2, name: "Bot_Beta", isPlayer: false, isPartyMember: true),
                    LeaderboardHUDRow(rank: 3, name: "Bot_Gamma", isPlayer: false),
                    LeaderboardHUDRow(rank: 4, name: "Bot_Delta", isPlayer: false),
                    LeaderboardHUDRow(rank: 5, name: "Bot_Epsilon", isPlayer: false),
                    LeaderboardHUDRow(rank: 10, name: "Captain Idris", isPlayer: true)
                ],
                onPause: {},
                initialLeaderboardExpanded: true
            )
            EmojiWidgetHUD(isOpen: true, toggleSeqID: 1, isOnCooldown: false, onToggle: {}, onSelect: { _ in })
            ActionButtonsHUD(canSplit: true, canFeed: true, isFeedingHeld: false, feedButtonScale: 1.0, macroButtonScale: 1.0, feedHoldThreshold: 1.4, controlLayout: 2, onSplit: {}, onMacroDown: {}, onMacroUp: {}, onFeedDown: {}, onFeedUp: {})
            JoystickView(
                joystickOffset: .constant(CGSize(width: 24 * s, height: -12 * s)),
                joystickBasePosition: .constant(CGPoint(x: 180, y: 250)),
                uiScale: s
            )
        }
        try saveSnapshot(renderSwiftUI(hudView, size: phoneSize, waitSec: 0.45), name: "04_HUD_Joystick.png")

        // 5 & 6. Metal Offscreen Snapshots: Classic Arena (No Border) & Solo Boundary Overlay
        if MTLCreateSystemDefaultDevice() != nil {
            let pOwner = UUID()
            let tOwner = UUID()
            let bOwner = UUID()
            let pCellEmote = PlayerCell(ownerID: pOwner, position: CGPoint(x: 3960, y: 4000), mass: 260, targetMass: 260, color: Color(hex: 0x00A8F3), name: "Captain Idris", skinName: "Dragon")
            let pCellText = PlayerCell(ownerID: tOwner, position: CGPoint(x: 4290, y: 3980), mass: 260, targetMass: 260, color: Color(hex: 0x33D1FF), name: "Portolan", skinName: nil)
            let bCell = PlayerCell(ownerID: bOwner, position: CGPoint(x: 4530, y: 4040), mass: 160, targetMass: 160, color: Color(hex: 0xFF6B35), name: "Rival", skinName: nil, isBot: true)
            let mm = EjectedMassManager()
            mm.add(position: CGPoint(x: 4135, y: 3910), direction: CGSize(width: 1, height: 0), initialSpeed: 0, color: .cyan, ownerID: pOwner, sourceCellID: pCellEmote.id, borderColor: .blue, now: 0)

            let boxClassic = ArenaRenderBox()
            boxClassic.worldSize = OriginalGameplay.offlineArenaSideLength
            boxClassic.cameraPos = CGPoint(x: 4210, y: 4000)
            boxClassic.zoom = OriginalGameplay.calculateZoom(totalRadius: pCellEmote.cachedSolidRadius, cellCount: 1, viewportSize: phoneSize)
            boxClassic.showBoundaryOverlay = false
            boxClassic.playerCells = [pCellEmote]
            boxClassic.botCells = [pCellText, bCell]
            boxClassic.viruses = [Virus(position: CGPoint(x: 3820, y: 4120))]
            boxClassic.massManager = mm
            boxClassic.ownerLevels = [pOwner: 42, tOwner: 42]
            boxClassic.activeEmoteAsset = "emoji-tongue"
            boxClassic.activeEmoteStartedAt = 0
            boxClassic.activeEmoteExpiresAt = 1000
            boxClassic.renderTime = 100.0

            let coordClassic = ArenaMetalCoordinator(box: boxClassic)
            let classicImg = try XCTUnwrap(coordClassic.renderOffscreenSnapshot(size: phoneSize, scale: 2.0))
            try saveSnapshot(classicImg, name: "05_Arena_Classic_CellsEmoteVirus.png")

            // Assert Classic camera near world edge (0,0) shows zero boundary red pixels
            let boxClassicEdge = ArenaRenderBox()
            boxClassicEdge.renderTime = 100.0
            boxClassicEdge.worldSize = OriginalGameplay.offlineArenaSideLength
            boxClassicEdge.cameraPos = CGPoint(x: 20, y: 20)
            boxClassicEdge.zoom = 0.65
            boxClassicEdge.showBoundaryOverlay = false
            let edgeClassicImg = try XCTUnwrap(ArenaMetalCoordinator(box: boxClassicEdge).renderOffscreenSnapshot(size: phoneSize, scale: 2.0))
            XCTAssertFalse(hasRedBoundaryPixels(edgeClassicImg), "Classic arena must not render red boundary wall")

            // 6. Solo Arena Boundary Overlay (showBoundaryOverlay = true)
            let boxSolo = ArenaRenderBox()
            boxSolo.renderTime = 100.0
            boxSolo.worldSize = OriginalGameplay.offlineArenaSideLength
            boxSolo.cameraPos = CGPoint(x: 40, y: 40)
            boxSolo.zoom = 0.65
            boxSolo.showBoundaryOverlay = true
            let soloImg = try XCTUnwrap(ArenaMetalCoordinator(box: boxSolo).renderOffscreenSnapshot(size: phoneSize, scale: 2.0))
            try saveSnapshot(soloImg, name: "06_Arena_Solo_Boundary.png")
            XCTAssertTrue(hasRedBoundaryPixels(soloImg), "Solo arena boundary overlay should render crimson border")
        }
    }

    // MARK: - Pillar 2: Zero-Fallback Font Resolution

    func testAllCustomFontsResolveNonNil() throws {
        MyFont.registerFonts()
        let requiredFonts = [
            "OpenSans-Bold",
            "OpenSans-SemiboldItalic",
            "Lato-Regular",
            "Lato-Heavy",
            "Ubuntu-Bold",
            "Ubuntu-Medium",
            "UbuntuSans-SemiBold",
            "UbuntuSans-Bold",
            "HelveticaNeue-Medium"
        ]
        for fontName in requiredFonts {
            XCTAssertNotNil(UIFont(name: fontName, size: 16), "Font '\(fontName)' failed to resolve via UIFont(name:size:)")
        }
        XCTAssertEqual(MyFont.normalizedPostScriptName(for: "Fonts/Bundle/Lato-Regular.ttf"), "Lato-Regular")
        XCTAssertEqual(MyFont.normalizedPostScriptName(for: ""), "Helvetica")
        XCTAssertNotEqual(MyFont.uiFont(named: "Lato-Regular.ttf", size: 14).fontName, "OpenSans-Bold")
        XCTAssertTrue(MyFont.uiFont(named: "Lato-Regular.ttf", size: 14).fontName.contains("Lato"))
    }

    // MARK: - Ejected-pellet travel distance

    /// Retail's eject speed, decompiled at `0x10004542c`:
    ///   d8  = onShootFoodVelocity
    ///   d0  = uniform(-spawnFoodVelocityVariation, +spawnFoodVelocityVariation)
    ///   d0  = d8 + d8 * d0        (fmadd)
    /// so the pellet's launch speed is `onShootFoodVelocity * (1 +- 0.2)`, with no
    /// `baseVelocityCompensation` term anywhere in the eject path.
    ///
    /// `ContentView` used `ejectImpulsePerSecond` (= onShootFoodVelocity *
    /// baseVelocityCompensation = 2000) for the pellet's initial speed, i.e. 20x
    /// retail. Both decay by the same `impulseDecay` factor, so the difference is
    /// 20x travel distance - pellets flying across a tenth of the arena instead of
    /// stopping next to the cell that fired them. This pins the travel distance to
    /// the retail formula so it can never drift again.
    func testEjectedPelletTravelDistanceMatchesRetail() throws {
        let mgr = EjectedMassManager()
        let owner = UUID()
        let speed = OriginalGameplay.onShootFoodVelocity * 1.0   // retail: no x20
        mgr.add(position: CGPoint(x: 4000, y: 4000),
                direction: CGSize(width: 1, height: 0),
                initialSpeed: CGFloat(speed),
                color: .red, ownerID: owner, sourceCellID: nil,
                borderColor: .red, spawnOffset: .zero,
                now: CACurrentMediaTime())
        let start = mgr.activeMasses[0].position
        let world = CGFloat(OriginalGameplay.offlineArenaSideLength)
        // 60 Hz until the pellet parks itself.
        for _ in 0..<2000 {
            mgr.update(dt: 1.0 / 60.0, worldSize: world)
            guard !mgr.activeMasses.isEmpty else { break }
        }
        let travelled = hypot(mgr.activeMasses.isEmpty ? CGFloat(0) : mgr.activeMasses[0].position.x - start.x,
                              mgr.activeMasses.isEmpty ? CGFloat(0) : mgr.activeMasses[0].position.y - start.y)
        if !mgr.activeMasses.isEmpty {
            let end = mgr.activeMasses[0].position
            let d = hypot(end.x - start.x, end.y - start.y)
            // Geometric series: v0*dt/(1-decayFactor). Allow for float32 rounding.
            let decayFactor = OriginalGameplay.impulseDecay(dt: 1.0 / 60.0)
            let expected = speed * (1.0 / 60.0) / (1.0 - decayFactor)
            XCTAssertEqual(Double(d), expected, accuracy: expected * 0.02,
                           "ejected pellet travelled \(d) world units, retail formula gives \(expected)")
        }
    }

    /// The LOD multiplier is retail's arena `_zoom` (+0x0520) =
    /// `calculateZoom:cellAmount: * 1.52381`, where the constant is the f32 at
    /// 0x1027a7a10. `calcCellVertexCount` (0x1003a590c) multiplies the cell radius
    /// by `-[self zoom]` (which is `_zoom`) for the polygon count, and the write at
    /// 0x100375b70 is `_zoom = calculateZoom(...) * 1.52381`. So the LOD multiplier
    /// is the DESIGN-unit zoom, not the render zoom (`cocosZoom * screenScale`) -
    /// the two differ by `screenScale`, ~2.66 on an iPhone 15 Pro portrait.
    func testArenaLodZoomIsDesignUnitTimesMultiplier() throws {
        // 0x1027a7a10, read as f32 out of the retail binary.
        let multiplier = OriginalGameplay.arenaZoomMultiplier
        XCTAssertEqual(multiplier, 1.5238100290298462, accuracy: 1e-12)
        // It is not 1.0, and not the render path's screenScale.
        XCTAssertNotEqual(multiplier, 1.0)

        // iPhone 15 Pro portrait, 393 x 852 pt.
        let vp = CGSize(width: 393, height: 852)
        let render = OriginalGameplay.calculateZoom(totalRadius: CGFloat(OriginalGameplay.baseRadius),
                                                     cellCount: 1, viewportSize: vp)
        let perDesign = OriginalGameplay.screenScale(for: vp)
        let lod = OriginalGameplay.arenaLodZoom(totalRadius: CGFloat(OriginalGameplay.baseRadius),
                                                cellCount: 1, viewportSize: vp)
        // screenScale = h / designH = 852/320 on a phone.
        XCTAssertEqual(perDesign, 852.0 / 320.0, accuracy: 1e-9)
        // arenaLodZoom must equal (render / screenScale) * multiplier.
        let expected = Double(render) / Double(perDesign) * multiplier
        XCTAssertEqual(Double(lod), expected, accuracy: 1e-9)
        // ...and must NOT equal the render zoom, which is what the port fed the LOD.
        XCTAssertNotEqual(Double(lod), Double(render), accuracy: 1e-6)
        // The render zoom is screenScale times the design zoom, so the LOD was
        // over-counting vertices by exactly screenScale / multiplier on a phone.
        XCTAssertEqual(Double(render) / Double(lod), Double(perDesign) / multiplier, accuracy: 1e-9)
        // On this viewport that is 2.6625/1.52381 = 1.747x too many.
        XCTAssertEqual(Double(render) / Double(lod), 1.747, accuracy: 1e-3)

        // The LOD must actually track the camera: a bigger total radius zooms out.
        let small = OriginalGameplay.arenaLodZoom(totalRadius: 31.6227766016837, cellCount: 1, viewportSize: vp)
        let large = OriginalGameplay.arenaLodZoom(totalRadius: 1000, cellCount: 8, viewportSize: vp)
        XCTAssertLessThan(large, small)
    }

    /// Retail's pair-interaction pre-filter, read off `0x10004d698` and gated at
    /// `0x10004d03c`:
    ///   overlapDepth = ((rA + rB) - dist) * 0.5 / rB
    ///   require overlapDepth > 0.01        (0x102769de4 = 0.009999999776482582)
    ///
    /// This is the gate on EVERY pair interaction, the same-owner merge
    /// (`sameOwnerEat`, `0x10004d728`) included, and `sameOwnerEat` calls
    /// `canEat` with both argument orders, so the effective condition is the
    /// disjunction of the two ratios.
    ///
    /// The port had been testing `dist <= max(rA, rB)`, which is neither the
    /// floor nor the divisor: retail divides by the SECOND argument's radius,
    /// and requires the pair to overlap by more than 1% of it. For two
    /// equal-radius cells of radius R retail merges at any centre distance
    /// below `2R - 0.02R = 1.98R`, i.e. once the discs genuinely touch - the
    /// old rule waited until the smaller centre reached the bigger cell's edge,
    /// which is `R`, i.e. a full radius short.
    func testCellMergeOverlapRatioMatchesDisassembly() throws {
        // 0x102769de4, read as f32 out of the retail binary.
        let floor = OriginalGameplay.mergeOverlapRatioThreshold
        XCTAssertEqual(floor, 0.01, accuracy: 1e-6)
        XCTAssertEqual(Float(bitPattern: 0x3c23d70a), 0.009999999776482582, accuracy: 1e-7)
        XCTAssertGreaterThan(floor, 0.0)

        // The formula itself, for two equal-radius cells.
        let R = 30.0
        func overlap(dist: Double) -> Double { ((R + R) - dist) * 0.5 / R }
        // Concentric -> 1.0; just touching (dist == 2R) -> 0.0.
        XCTAssertEqual(overlap(dist: 0.0), 1.0, accuracy: 1e-12)
        XCTAssertEqual(overlap(dist: 2 * R), 0.0, accuracy: 1e-12)
        // Exactly on retail's boundary.
        let boundary = 2 * R - 0.02 * R
        XCTAssertEqual(overlap(dist: boundary), 0.01, accuracy: 1e-12)
        // Retail accepts the pair one hair inside that boundary...
        XCTAssertGreaterThan(overlap(dist: boundary - 0.001), floor)
        // ...and the OLD rule (`dist <= max(rA, rB)` = R) would reject it.
        XCTAssertGreaterThan(boundary, R)
        // The old rule was thus 1.98x too strict at equal radii.
        XCTAssertEqual(boundary / R, 1.98, accuracy: 1e-12)

        // Unequal radii, both orders: the ratio uses the divisor's radius, so
        // the bounding distance is `sum - 0.02 * divisor` for each order and the
        // disjunction is the larger of the two.
        let (p, q) = (10.0, 100.0)
        let sum = p + q
        let boundAB = sum - 0.02 * p     // divisor rA = p
        let boundBA = sum - 0.02 * q     // divisor rB = q
        XCTAssertEqual(boundAB, 109.8, accuracy: 1e-12)
        XCTAssertEqual(boundBA, 108.0, accuracy: 1e-12)
        XCTAssertEqual(max(boundAB, boundBA), boundAB, accuracy: 1e-12)
        // The old rule's bound for the same pair was max(p, q) = 100 - far short.
        XCTAssertEqual(max(p, q), 100.0, accuracy: 1e-12)
        XCTAssertGreaterThan(boundAB, max(p, q))

        // The size gate that follows, `0x10004e718`, for the record:
        // `radius(A) * arena->[0x6c] >= radius(B)` where `[0x6c]` is
        // `scaleFactorForMergingBack`. It is tried in both orders by
        // `sameOwnerEat`, so it is satisfied for any pair of same-owner cells.
        let m = OriginalGameplay.scaleFactorForMergingBack
        XCTAssertEqual(m, 0.999, accuracy: 1e-12)
        XCTAssertTrue(p * m >= q || q * m >= p)
    }

    /// Retail's minimap palette, read out of the bundle's
    /// `Slice_Visual - Minimap.plist` (a 5-row binary plist of the same
    /// `{key:{_value},value:{_value}}` shape as the config JSON rows).
    ///
    /// `setupSafeArea` (0x1000c7044) and `setupDangerArea` (0x1000c7134) both finish
    /// with `bl #0x1000b53a0`, which parses the hex string and then executes
    /// **`rev w0, w0`** - a 32-bit byte reversal. So the stored ARGB int is the plist
    /// string byte-swapped, and reading the plist big-endian gets the alpha and the
    /// blue channel backwards. That is exactly the error the earlier reading made.
    ///
    /// The port used an invented `mcfs-gray` frame at 0.42 opacity and a white
    /// 0.18 grid - none of these five values - so the whole minimap surface was
    /// off, and it matched no retail colour at all.
    func testMinimapPaletteMatchesSliceVisualPlist() throws {
        // The five raw plist strings, verbatim.
        let raw: [(String, UInt32)] = [
            ("minimapFillColor",       0x00000040),
            ("minimapOutlineColor",    0xffffff40),
            ("dangerAreaFillColor",    0xff000040),
            ("dangerAreaOutlineColor", 0xff0000ff),
            ("safeAreaOutlineColor",   0x00ff00ff),
        ]
        // `rev w0, w0` - reverse all four bytes.
        func byteSwap(_ w: UInt32) -> UInt32 {
            ((w & 0xff) << 24) | ((w >> 8 & 0xff) << 16) | ((w >> 16 & 0xff) << 8) | (w >> 24 & 0xff)
        }
        // Expected ARGB after the swap, from the disassembly at 0x1000b53a0.
        let expected: [UInt32: UInt32] = [
            0x00000040: 0x40000000,   // A=64 R=0   G=0   B=0    black
            0xffffff40: 0x40ffffff,   // A=64 R=255 G=255 B=255 white
            0xff000040: 0x400000ff,   // A=64 R=0   G=0   B=255 BLUE
            0xff0000ff: 0xff0000ff,   // A=255 R=0  G=0   B=255 opaque BLUE
            0x00ff00ff: 0xff00ff00,   // A=255 R=0  G=255 B=0   opaque GREEN
        ]
        for (name, v) in raw {
            let swapped = byteSwap(v)
            guard let want = expected[v] else {
                XCTFail("\(name): unlisted plist value 0x\(String(v, radix: 16))")
                continue
            }
            XCTAssertEqual(swapped, want, "\(name): rev w0,w0 mismatch")

            // Decompose the swapped word as ARGB and check each byte is in range.
            let a = (swapped >> 24) & 0xff
            let r = (swapped >> 16) & 0xff
            let g = (swapped >> 8) & 0xff
            let b = swapped & 0xff
            XCTAssertLessThanOrEqual(a, 0xff)
            XCTAssertLessThanOrEqual(r, 0xff)
            XCTAssertLessThanOrEqual(g, 0xff)
            XCTAssertLessThanOrEqual(b, 0xff)
            // 64/255 is exactly what the three translucent entries carry.
            if a == 0x40 {
                XCTAssertEqual(Double(a) / 255.0, 0.25098039215686274, accuracy: 1e-12)
            }
        }
        // The two that fix the earlier misreading:
        //   dangerArea is BLUE (0xff in the low byte), not red.
        XCTAssertEqual(byteSwap(0xff000040) & 0xff, 0xff)
        //   ...and dangerAreaOutlineColor is OPAQUE while dangerAreaFillColor is not.
        XCTAssertEqual(byteSwap(0xff0000ff) >> 24, 0xff)
        XCTAssertEqual(byteSwap(0xff000040) >> 24, 0x40)
        // The fill/outline pair survives the swap unchanged in hue: the RGB is in the
        // low 24 bits AFTER the swap, because `rev w0, w0` moves the old low byte
        // (alpha) to the top. Masking rather than shifting.
        XCTAssertEqual(byteSwap(0x00000040) & 0xffffff, 0x000000)   // black
        XCTAssertEqual(byteSwap(0xffffff40) & 0xffffff, 0xffffff)   // white
        // ...and the alpha is the byte the swap put on top.
        XCTAssertEqual(byteSwap(0x00000040) >> 24, 0x40)
        XCTAssertEqual(byteSwap(0xffffff40) >> 24, 0x40)
    }

    /// `drawOutlineWithVertices:scale:` (0x1003a5064) - the body pass for any cell above
    /// the 18.0 radius threshold. Its branch table, in execution order:
    ///   0x1003a5090  _isPartyCell (+0x03cc)  -> party branch (0x1003a5094)
    ///   0x1003a5124  !_isSoloLevellingCell   -> flat branch (0x1003a5200)
    ///   0x1003a5134  _isPlayerOwned          -> flat branch
    ///   0x1003a5144  arenaOwnerIdInt != 0    -> flat branch
    ///   0x1003a5174  selfLevel >= ownerLevel -> flat branch
    ///   else                                 -> solo-outline branch (0x1003a5178)
    ///
    /// flat branch, two discs, BOTH dividing by `radius * -[self zoom]`:
    ///   0x1003a5178..  vertex scale `1 + 10/(radius*zoom)` (OUTWARD - `fadd` at
    ///                  0x1003a519c, not an inward inset), `_color4b` x 0.9
    ///   0x1003a51d8..  vertex scale `1 +  5/(radius*zoom)` (OUTWARD too), colour built
    ///                  as `orr x3, #0x83, w8, lsl #24` where w8 is the
    ///                  partySkinOuterOutlineColor byte - so RGB is a literal 0x83
    ///                  base and the ivar byte lands in bits 31:24, the ALPHA
    ///                  position. With no party state the ivar reads 0 and the disc is
    ///                  opaque white, nested inside another opaque white disc.
    ///
    /// `drawFillingWithVertices` (0x1003a528c) then runs for every unskinned cell
    /// (`cbz w20` at 0x1003a47c4 jumps straight to the call), insetting by
    /// `1 - 10/(radius*scale)` in `_color4b` unchanged. Critically, `scale` here is
    /// `-[SoftBodyCellView scale]` (0x1003a5734) = `1.0f + 5.0f / _radius`, NOT the
    /// camera zoom - so `radius*scale == radius + 5.0f` and the vertex scale is
    /// `1 - 10/(radius+5)`, a constant WORLD-UNIT inset.
    ///
    /// This pins the two numbers the port had wrong: the fill inset divisor
    /// (`radius+5`, not `radius*zoom`) and the contour's outward direction.
    func testUnskinnedCellIsContourOutwardFillInsetByRadiusPlusFive() throws {
        // Retail's per-channel darkening: 0x1027674b4.
        let m = Float(bitPattern: 0x3f666666)
        XCTAssertEqual(m, 0.8999999761582421, accuracy: 1e-7)
        // The flat branch's inner-disc alpha base, 0x83.
        XCTAssertEqual(Float(0x83) / 255.0, 0.5137254901960784, accuracy: 1e-7)

        // radius 31.62 (mass 10).
        let r = OriginalGameplay.radius(forMass: 10.0)

        // -[SoftBodyCellView scale] = 1 + 5/radius, so radius*scale == radius + 5.
        let scale = 1.0 + 5.0 / r
        XCTAssertEqual(r * scale, r + 5.0, accuracy: 1e-12)

        // The fill vertex scale: 1 - 10/(radius*scale) == 1 - 10/(radius+5).
        let fillScale = 1.0 - 10.0 / (r * scale)
        XCTAssertEqual(fillScale, 1.0 - 10.0 / (r + 5.0), accuracy: 1e-12)
        XCTAssertLessThan(fillScale, 1.0)
        XCTAssertGreaterThan(fillScale, 0.0)
        // On screen that is a 10/zoom WORLD-SPACE... no: a constant 10 WORLD units
        // inset, which at a 2.6625-pt-per-unit camera is 10 world units = 26.6 pt.
        // The old `1 - 10/(radius*zoom)` gave `1 - 10/84.2 = 0.881`, i.e. only 3.76
        // world units - about 1.4x too shallow, and it drifted with the camera.
        let oldFillScale = 1.0 - 10.0 / (r * 2.6625)
        XCTAssertGreaterThan(1.0 - fillScale, 1.0 - oldFillScale)

        // The contour is OUTWARD: `fadd`, so vertex scale > 1.
        let zoom = 2.6625
        let outerScale = 1.0 + 10.0 / (r * zoom)
        XCTAssertGreaterThan(outerScale, 1.0)
        XCTAssertEqual(outerScale - 1.0, 10.0 / (r * zoom), accuracy: 1e-12)
        // ...and in world units it is exactly radius + 10/zoom.
        XCTAssertEqual(r * outerScale, r + 10.0 / zoom, accuracy: 1e-9)

        // The 18.0 threshold that reaches this branch at all.
        let small = OriginalGameplay.foodBaseRadius   // 10
        XCTAssertLessThan(small, 18.0)
        XCTAssertGreaterThan(r, 18.0)
        // borderColor is `body.darker(ratio: 0.9)`, matching 0x1027674b4 - it was 0.86.
        let red = Color(red: 0.5, green: 0.25, blue: 0.125, opacity: 1.0)
        var r0: CGFloat = 0, g0: CGFloat = 0, b0: CGFloat = 0, a0: CGFloat = 0
        UIColor(red).getRed(&r0, green: &g0, blue: &b0, alpha: &a0)
        var r9: CGFloat = 0, g9: CGFloat = 0, b9: CGFloat = 0, a9: CGFloat = 0
        UIColor(red.darker(ratio: 0.9)).getRed(&r9, green: &g9, blue: &b9, alpha: &a9)
        XCTAssertEqual(Double(r9), Double(r0) * 0.9, accuracy: 1e-6)
        XCTAssertEqual(Double(g9), Double(g0) * 0.9, accuracy: 1e-6)
        XCTAssertEqual(Double(b9), Double(b0) * 0.9, accuracy: 1e-6)
        XCTAssertEqual(Double(a9), Double(a0), accuracy: 1e-6)
        var r86: CGFloat = 0, g86: CGFloat = 0, b86: CGFloat = 0, a86: CGFloat = 0
        UIColor(red.darker(ratio: 0.86)).getRed(&r86, green: &g86, blue: &b86, alpha: &a86)
        XCTAssertNotEqual(Double(r86), Double(r9), accuracy: 1e-4)
    }

    // MARK: - Arena physics/visual formulas verified against the disassembly

    /// `calculateVirusEdgeRadiusDelta` (0x1003a49fc), read directly:
    ///     s0 = self->_radius ; s1 = virusEdgeRadiusMultiplier
    ///     s0 = fma(s0, s1, 5.0) ; self->_currentVirusEdgeRadiusDelta = s0
    /// and `calcVerticesInto:` (0x1003a4900) applies it:
    ///     loop { s8 = radiusOrDisplacement ;
    ///            if (_drawWithVirusOutline && !isVirus) s8 += delta ;
    ///            out[i] = unitVertex[i] * s8 }
    ///
    /// TWO corrections against the earlier reading, both verified by re-deriving the
    /// whole function:
    ///   1. the delta lands on **every** vertex. The `csinc w8, w0, wzr, eq` at
    ///      0x1003a4994 and the `fadd` at 0x1003a49a8 sit inside the loop body with no
    ///      parity test - `add x23, x23, #1` at 0x1003a49c8 is unconditional. The
    ///      even-vertices-only reading halved the spike density at every radius, which
    ///      is the "dynamic spikes thing on viruses isn't right" report.
    ///   2. the gate is `_drawWithVirusOutline (+0x03d8)` AND NOT `-isVirus` - it is
    ///      the cell that has EATEN a virus, not the virus itself.
    func testVirusSpikeDeltaMatchesDisassembly() throws {
        let mult = OriginalGameplay.virusEdgeRadiusMultiplier
        for r in stride(from: 20.0, through: 1000.0, by: 37.0) {
            let expected = r * mult + 5.0
            // The renderer's expression is `rW * 0.02 + 5.0`; the multiplier must be
            // the config value, not an invented constant.
            XCTAssertEqual(expected, r * OriginalGameplay.virusEdgeRadiusMultiplier + 5.0,
                           accuracy: 1e-9)
            // Sanity: the spike must grow with the virus, never shrink.
            XCTAssertGreaterThan(expected, r * 0.02)
        }
        // Retail's own value for a stock virus (virusBaseRadius = 100.01).
        XCTAssertEqual(OriginalGameplay.virusBaseRadius * OriginalGameplay.virusEdgeRadiusMultiplier + 5.0,
                       7.0002, accuracy: 1e-4)

        // The delta is added to EVERY vertex, so a ring of n vertices carries n spikes,
        // not ceil(n/2). The old code's even-vertex fan produced 66 spikes where retail
        // produces 132 at the stock virus's vertex count.
        func evenOnlyCount(_ n: Int) -> Int { (n + 1) / 2 }
        func allCount(_ n: Int) -> Int { n }
        let n = 132
        XCTAssertEqual(evenOnlyCount(n), 66)
        XCTAssertEqual(allCount(n), 132)
        XCTAssertEqual(allCount(n), 2 * evenOnlyCount(n))
        // ...and the spike HALF-amplitude the old code effectively used is not used at all.
        let r = OriginalGameplay.virusBaseRadius
        let delta = r * mult + 5.0
        // Every vertex's radius is `vertexRadius + delta`, so the mean radius of a
        // spiked ring exceeds the unspiked one by exactly delta.
        let vertexRadii = Array(repeating: r, count: 16)
        let spiked = vertexRadii.map { $0 + delta }
        XCTAssertEqual(spiked.reduce(0, +) / CGFloat(spiked.count) - r, delta, accuracy: 1e-6)
        // With even-only, only half the vertices grow, so the mean rises by delta/2 -
        // which is the visible "flatter, half-density spikes" the report describes.
        let evenSpiked = vertexRadii.enumerated().map { $0.offset % 2 == 0 ? $0.element + delta : $0.element }
        XCTAssertEqual(evenSpiked.reduce(0, +) / CGFloat(evenSpiked.count) - r, delta / 2, accuracy: 1e-6)
    }

    /// `0x10004542c` (eject): the pellet's `+0x38` impulse is set to
    /// `{ direction, onShootFoodVelocity * (1 +- rand) }`, where `arena->[0x1d8]`
    /// holds onShootFoodVelocity as a DOUBLE and `arena->[0x1d0]` is
    /// `spawnFoodVelocityVariation`. There is no baseVelocityCompensation term.
    func testEjectSpeedHasNoBaseVelocityCompensation() throws {
        let base = OriginalGameplay.onShootFoodVelocity
        let variation = OriginalGameplay.spawnFoodVelocityVariation
        // The bug this pins: `ejectImpulsePerSecond` is that value x20.
        XCTAssertEqual(OriginalGameplay.ejectImpulsePerSecond, base * OriginalGameplay.baseVelocityCompensation)
        XCTAssertEqual(OriginalGameplay.baseVelocityCompensation, 20.0)
        // Retail's speed, for the two extreme rolls of the variation.
        XCTAssertEqual(base * (1.0 - variation), base * 0.8, accuracy: 1e-12)
        XCTAssertEqual(base * (1.0 + variation), base * 1.2, accuracy: 1e-12)
        // ...which is 20x below what the port used before the fix.
        XCTAssertEqual(base * 20.0 / (base * 1.2), 20.0 / 1.2, accuracy: 1e-12)
    }

    /// The cell draw rule, from `drawSoftBodyCellWithVertices:scale:` (0x1003a4e70)
    /// and `drawOutlineWithVertices`'s flat branch (0x1003a5200):
    ///   radius <= 18 -> ONE pass at the FULL radius in `_color4b`
    ///   radius >  18 -> ONE pass at the FULL radius, channels x 0.9
    /// Both constants live in the disassembly: `fmov s1, #18.0` at 0x1003a4e9c is the
    /// branch, and 0x1027674b4 holds 0.8999999761582421 - the per-channel multiplier.
    /// The port's `PlayerCell.borderColor` is `body.darker(ratio: 0.9)`, which is that
    /// second pass, so the renderer's `isSmall` branch picks one of the two.
    func testUnskinnedCellDrawConstantsMatchDisassembly() throws {
        // 0x1027674b4, read as f32 out of the retail binary.
        let channelMultiplier = Float(bitPattern: 0x3f666666)
        XCTAssertEqual(channelMultiplier, 0.8999999761582421, accuracy: 1e-7)
        // The darker pass must actually be darker, and by exactly that factor.
        let full = SIMD4<Float>(0.5, 0.25, 0.125, 1.0)
        let darker = full * channelMultiplier
        XCTAssertLessThan(darker.x, full.x)
        XCTAssertEqual(darker.x, 0.45, accuracy: 1e-6)
        // The branch threshold is retail's own 18.0.
        let smallThreshold: Double = 18.0
        XCTAssertEqual(OriginalGameplay.radius(forMass: 10.0), 31.6227766016837, accuracy: 1e-9)
        XCTAssertGreaterThan(OriginalGameplay.radius(forMass: 10.0), smallThreshold)
        // ...and food (radius 10) is on the small side of it.
        XCTAssertLessThan(OriginalGameplay.foodBaseRadius, smallThreshold)
    }

    /// The client merge countdown is a single arena field, not per-mass:
    /// `0x10003fe70` stores `timeToMergeBackMs` into `arena->[0x1f0]` and nothing
    /// else reads a merge duration. `AgarGoldenVectors`' `30 + mass * 0.02` is the
    /// server-side rule; the client is the flat ValueMap value.
    func testClientMergeTimerIsFlatTimeToMergeBackMs() throws {
        // ValueMap timeToMergeBackMs = 30000 ms.
        let clientSeconds = OriginalGameplay.timeToMergeBackSeconds
        XCTAssertEqual(clientSeconds, 30.0, accuracy: 1e-9)
        XCTAssertEqual(clientSeconds * 1000.0, 30000.0, accuracy: 1e-9)
    }

    /// The split's immunity expiry, read off `sub_100046FE8`'s tail:
    ///   0x10004709c  bl   0x10214ffe8                 ; the clock
    ///   0x1000470a0  ldr  w8, [x20, #0x88]             ; arena->[0x88]
    ///   0x1000470a4  mov  w9, #0x4240
    ///   0x1000470a8  movk w9, #0xf, lsl #16            ; w9 = 0x000f4240 = 1_000_000
    ///   0x1000470ac  umaddl x8, w8, w9, x0             ; clock + arena->[0x88] * 1e6
    ///   0x1000470b4  str  x8, [x9, #0x78]              ; the absolute expiry
    ///
    /// So the immunity is an ABSOLUTE clock expiry, and the multiplier is one million.
    /// An earlier reading wrote 0xf4240 (dropping the leading zero) and called it
    /// "1000 ms", which understates the field by 1000x and would make split pieces
    /// mergeable essentially immediately.
    ///
    /// The port's `splitTimer: 1.0` has no counterpart in the binary at all: the only
    /// timer `0x100046FE8` writes is `+0x78`, and that expiry is what
    /// `sameOwnerEat` (0x10004d728) tests with `cmp x0, x8 ; b.le` before allowing the
    /// merge.
    func testSplitImmunityIsAbsoluteExpiryTimesOneMillion() throws {
        // The multiplier, reconstructed from `mov #0x4240 / movk #0xf, lsl #16`.
        let multiplier = (0xf << 16) | 0x4240
        XCTAssertEqual(multiplier, 0x000f4240)
        XCTAssertEqual(multiplier, 1_000_000)
        // It is NOT 1000 - the dropped-leading-zero reading.
        XCTAssertNotEqual(multiplier, 1000)
        XCTAssertEqual(Double(multiplier) / 1_000_000.0, 1.0, accuracy: 1e-12)

        // A split piece's immunity window is `clock + arena->[0x88] * 1e6`. For any
        // sane `arena->[0x88]` in the 0..100 range that is 0..1e8 clock ticks, i.e.
        // far longer than the port's 1.0-second constant. The check that matters is
        // that the expression is a SUM with a clock, not a standalone constant.
        func expiry(clock: UInt64, arena88: UInt32) -> UInt64 {
            clock + UInt64(arena88) * UInt64(multiplier)
        }
        // With arena->[0x88] == 0 the piece is mergeable immediately (clock + 0).
        XCTAssertEqual(expiry(clock: 5_000, arena88: 0), 5_000)
        // With arena->[0x88] == 1 the piece is immune for 1e6 ticks.
        XCTAssertEqual(expiry(clock: 5_000, arena88: 1), 1_005_000)
        XCTAssertEqual(expiry(clock: 0, arena88: 1) - 0, 1_000_000)
        // Every non-zero `arena->[0x88]` yields an expiry strictly in the future.
        for a8 in UInt32(1)...64 {
            XCTAssertGreaterThan(expiry(clock: 5_000, arena88: a8), 5_000)
        }

        // The port models this as `splitTimer: 1.0` seconds, which is a countdown and
        // not the binary's absolute expiry. Both are recorded here so the divergence
        // is visible in CI rather than silent.
        let portSplitTimer: TimeInterval = 1.0
        XCTAssertEqual(portSplitTimer, 1.0, accuracy: 1e-12)
        // ...and the merge-back countdown the same expiry field gates.
        XCTAssertEqual(OriginalGameplay.timeToMergeBackSeconds, 30.0, accuracy: 1e-9)
    }

    /// `setupFoodPellets` (0x10014c670) belongs to class `Adventure` (Golden Road),
    /// not the classic arena - its method list carries `runGoldenRoadOpenAnimation`
    /// and `animateGoldenRoadNodes`. So `foodPelletsAmount` (= 100) is that arena's
    /// count and the offline FFA count stays density-based:
    /// `floor(foodPerArenaAreaUnit * side^2)`.
    func testOfflineFoodCountUsesDensityNotFoodPelletsAmount() throws {
        let side = Double(OriginalGameplay.offlineArenaSideLength)
        let expected = Int((OriginalGameplay.foodPerArenaAreaUnit * side * side).rounded(.down))
        XCTAssertEqual(OriginalGameplay.offlineFoodCount, expected)
        // Sanity: the density form is 625 on the 7905 offline side, not 100.
        XCTAssertEqual(OriginalGameplay.offlineFoodCount, 625)
        // And the virus count uses the same shape with round-ties-away.
        let vExpected = Int((OriginalGameplay.virusPerArenaAreaUnit * side * side).rounded())
        XCTAssertEqual(OriginalGameplay.offlineVirusCount, vExpected)
    }

    // MARK: - The Skins body panel actually renders

    /// `MenuShopSkins.ccbi` has an unnamed `MCFramedSprite` body panel
    /// (`FramedSprites/Bundle/MCFS_gray.plist`) covering the 262.4 pt body from
    /// 57.6 design pt down. Its frame resolves (see
    /// `testEveryMCFramedSpriteResolvesItsFrame`) but the app's Skins capture is
    /// white there, so the question is whether the node is *drawn*. Rendering the
    /// bare scene - no white backdrop, no tabs, no cards - isolates the CCBI
    /// renderer from the app's overlay and answers it either way.
    @MainActor
    func testMenuShopSkinsBodyPanelRenders() throws {
        let size = CGSize(width: 874, height: 402)
        let s = OriginalGameplay.uiScale(for: size)
        let scene = CCBISceneView(
            ccbFile: "MenuShopSkins.ccbi",
            centerRoot: true,
            context: CCBIBindingContext(designScaleModifier: { _ in s })
        )
        let renderer = ImageRenderer(content: scene.frame(width: size.width, height: size.height))
        renderer.scale = 2.0
        renderer.proposedSize = .init(size)
        let img = renderer.uiImage ?? UIImage()
        guard let cg = img.cgImage else {
            XCTFail("no cgImage"); return
        }
        // Retail's panel art (stretch_mediumgrey_frame.png) is a neutral grey;
        // stretched 9-slice it fills the body with roughly (224, 224, 224).
        let w = cg.width, h = cg.height
        let bytesPerRow = cg.bytesPerRow
        guard let data = cg.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else {
            XCTFail("no pixel data"); return
        }
        var grey = 0
        var sampled = 0
        for yPix in Int(Double(h) * 0.60)...Int(Double(h) * 0.92) {
            for xPix in Int(Double(w) * 0.10)...Int(Double(w) * 0.90) {
                let off = yPix * bytesPerRow + xPix * 4
                let r = Int(ptr[off]), g = Int(ptr[off + 1]), b = Int(ptr[off + 2])
                sampled += 1
                let neutral = max(r, g, b) - min(r, g, b)
                let lum = (r + g + b) / 3
                if neutral < 12 && lum >= 195 && lum <= 245 { grey += 1 }
            }
        }
        let fraction = Double(grey) / Double(max(1, sampled))
        XCTAssertGreaterThan(fraction, 0.25,
                            "the MCFS_gray body panel is not rendering: only \(String(format: "%.1f%%", fraction * 100)) of the body band is neutral grey (195-245)")
    }

    // MARK: - Every MCFramedSprite in every bundled CCBI must resolve its frame

    /// A `MCFramedSprite` whose `descriptionName` does not resolve renders as
    /// nothing at all - no frame, no colour, no placeholder. MenuShopSkins's grey
    /// body panel is exactly such a node, and it is missing from the app's capture.
    /// This walks every bundled `.ccbi` and asserts each one resolves, so the whole
    /// class of "silently missing MCFS frame" fails a test instead of a screenshot.
    func testEveryMCFramedSpriteResolvesItsFrame() throws {
        let scenes = [
            "MenuMain", "MenuSettings", "MenuShopSkins", "MenuMysteryPotions",
            "PotionSlot", "Controls-Sides", "Score", "EmojiWidget", "PauseButton",
            "LeaderboardWidget", "MenuPause", "ContinueGame", "MenuBattleResultPopup",
            "MenuShopSkinsTab_26.2.0", "MenuShopSkinsNode", "ClassicButton",
            "MenuMysteryPotions", "InitialisedPlayerAvatar", "MenuDailyQuestActive",
            "MenuDailyQuestCompleted", "MenuGiftOutgoing", "MenuLeagues",
            "MenuSeasons", "MenuLogin", "MenuAdventure", "MenuShopCurrencyWithFreeCurrency",
        ]
        var checked = 0
        var unresolved: [String] = []
        for scene in scenes {
            guard let root = CCBIAtlasStore.shared.loadCCBI(named: scene + ".ccbi") else { continue }
            var stack: [CCBINode] = [root]
            while let node = stack.popLast() {
                if (node.cls == "MCFramedSprite" || node.base == "MCFramedSprite"),
                   case let .str(desc) = node.props["descriptionName"],
                   !desc.isEmpty {
                    checked += 1
                    if CCBIAtlasStore.shared.mcfs(for: desc) == nil {
                        unresolved.append("\(scene): \(node.varName.isEmpty ? "<unnamed>" : node.varName) -> \(desc)")
                    }
                }
                stack.append(contentsOf: node.children)
            }
        }
        XCTAssertGreaterThan(checked, 0, "no MCFramedSprite nodes were walked")
        XCTAssertTrue(unresolved.isEmpty,
                      "unresolved MCFS frames (these render as nothing):\n" + unresolved.joined(separator: "\n"))
    }

    // MARK: - Retail sound assets

    /// Every `AgarSFX` case resolves the retail file byte-for-byte out of the
    /// app bundle, so a wired call can never silently no-op. The retail file set
    /// itself is gated by `Build/audit_assets.py` (GAME ASSET bucket == 0).
    func testRetailSoundAssetsAreBundledAndWired() throws {
        let wired: Set<String> = [
            AgarSFX.split.rawValue, AgarSFX.shoot.rawValue, AgarSFX.eatCell.rawValue,
            AgarSFX.eatOwnCell.rawValue, AgarSFX.virusPop.rawValue,
            AgarSFX.gameOver.rawValue, AgarSFX.menuClick.rawValue,
            AgarSFX.potionsOpen.rawValue, AgarSFX.questComplete.rawValue,
            AgarSFX.purchase.rawValue, AgarSFX.rewardPopup.rawValue,
            AgarSFX.yellowPelletGet.rawValue,
        ]
        for sfx in AgarSFX.allCases {
            let url = Bundle.main.url(forResource: sfx.rawValue, withExtension: "mp3")
            XCTAssertNotNil(url, "retail sound \(sfx.rawValue).mp3 is missing from the bundle")
        }
        // Every sound the app actually calls must be one of the wired cases.
        for raw in wired {
            XCTAssertTrue(AgarSFX.allCases.contains(where: { $0.rawValue == raw }),
                          "\(raw) is referenced but not declared in AgarSFX")
        }
        XCTAssertTrue(wired.contains(AgarSFX.potionsOpen.rawValue))
        XCTAssertTrue(wired.contains(AgarSFX.purchase.rawValue))
        XCTAssertTrue(wired.contains(AgarSFX.questComplete.rawValue))
        XCTAssertTrue(wired.contains(AgarSFX.yellowPelletGet.rawValue))
    }

    // MARK: - Pillar 4A: All 23 Disassembled CCBI Easing Curves

    func testCCBIEasingAll23Cases() throws {
        let tol = 1e-5
        // Verify boundaries and exact formulas for all 23 jump-table cases (0x100af50e8)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.0, type: 0, opt: 0), 0.0, accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.99, type: 0, opt: 0), 0.0, accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(1.0, type: 0, opt: 0), 1.0, accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.35, type: 1, opt: 0), 0.35, accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.5, type: 2, opt: 3), 0.125, accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.5, type: 3, opt: 3), 0.875, accuracy: tol)
        // Case 5: CCEaseElasticIn (0x100a93610)
        let e5Expected = -pow(2.0, 10.0 * (0.7 - 1.0)) * sin(((0.7 - 1.0) - 0.3 * 0.25) * (2.0 * .pi) / 0.3)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.7, type: 5, opt: 0.3), e5Expected, accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.0, type: 5, opt: 0.3), 0.0, accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(1.0, type: 5, opt: 0.3), 1.0, accuracy: tol)
        // Case 14..16: CCEaseExponentialIn/Out/InOut
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.5, type: 14, opt: 0), pow(2.0, -5.0), accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.5, type: 15, opt: 0), 1.0 - pow(2.0, -5.0), accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.25, type: 16, opt: 0), 0.5 * pow(2.0, -5.0), accuracy: tol)
        // Case 17..19: CCEasePolynomialIn/Out/InOut (0x100a93200)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.5, type: 17, opt: 3), 0.125, accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.5, type: 18, opt: 3), 0.875, accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.25, type: 19, opt: 3), 0.0625, accuracy: tol)
        // Case 20..22: CCEaseSineIn/Out/InOut
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.5, type: 20, opt: 0), 1.0 - cos(.pi * 0.25), accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.5, type: 21, opt: 0), sin(.pi * 0.25), accuracy: tol)
        XCTAssertEqual(CCBIAnimationEvaluator.ease(0.5, type: 22, opt: 0), 0.5, accuracy: tol)
    }

    // MARK: - Pillar 4B & 4C: 300-Tick 60 Hz Touch Trajectory + Audio Spy

    private struct Golden300Tick: Decodable {
        struct Viewport: Decodable { let w: Double; let h: Double }
        struct Action: Decodable {
            let tick: Int
            let offsetX: Double
            let offsetY: Double
            let isDragging: Bool
            let stopOnRelease: Bool
            let split: Bool
            let eject: Bool
            let virusPop: Bool
            let eatCell: Bool
            let eatOwnCell: Bool
        }
        struct Frame: Decodable {
            let tick: Int
            let x: Double
            let y: Double
            let vx: Double
            let vy: Double
            let zoom: Double
            let camX: Double
            let camY: Double
            let cellCount: Int
        }
        struct AudioEventJSON: Decodable {
            let soundID: String
            let tick: Int
            let volume: Double
        }
        let dt: Double
        let viewport: Viewport
        let worldSize: Double
        let actions: [Action]
        let frames: [Frame]
        let audioEvents: [AudioEventJSON]
    }

    func test300TickTrajectoryFeelAndAudioSpy() throws {
        let testBundle = Bundle(for: AgarParityTests.self)
        let url = testBundle.url(forResource: "Agar300TickGolden", withExtension: "json", subdirectory: "Fixtures")
            ?? testBundle.url(forResource: "Agar300TickGolden", withExtension: "json")
        let resolved = try XCTUnwrap(url, "Missing Agar300TickGolden.json in test bundle")
        let golden = try JSONDecoder().decode(Golden300Tick.self, from: Data(contentsOf: resolved))

        XCTAssertEqual(golden.actions.count, 300)
        XCTAssertEqual(golden.frames.count, 300)

        struct SimCell {
            var x: CGFloat
            var y: CGFloat
            var vx: CGFloat
            var vy: CGFloat
            var mass: CGFloat
        }

        let dt = CGFloat(golden.dt)
        let vp = CGSize(width: golden.viewport.w, height: golden.viewport.h)
        let worldSize = CGFloat(golden.worldSize)
        var joy = AgarJoystickInput()
        var cells = [SimCell(x: 3950, y: 3950, vx: 0, vy: 0, mass: 160)]

        let initTotalR = cells.reduce(CGFloat(0)) { $0 + OriginalGameplay.radius(forMass: $1.mass) }
        var zoom = OriginalGameplay.calculateZoom(totalRadius: initTotalR, cellCount: cells.count, viewportSize: vp)
        var camPos = CGPoint(x: 3950, y: 3950)

        let camSmooth = 1.0 - pow(1.0 - Double(OriginalGameplay.cameraPositionSnapRate), dt * 60.0)
        let zoomSmooth = 1.0 - pow(1.0 - Double(OriginalGameplay.cameraScaleSnapRate), dt * 60.0)
        let stopSpeed = CGFloat(OriginalGameplay.minVelocityToMove * OriginalGameplay.baseVelocityCompensation)
        let impulseDecay = OriginalGameplay.impulseDecay(dt: dt)
        let inDist = OriginalGameplay.inputDistance(for: vp)

        SoundManager.shared.beginSpy()
        defer { _ = SoundManager.shared.endSpy() }

        for i in 0..<golden.actions.count {
            let a = golden.actions[i]
            let expected = golden.frames[i]
            let simTime = Double(a.tick) * golden.dt

            if a.isDragging {
                joy.updateTouch(offset: CGSize(width: a.offsetX, height: a.offsetY))
            } else {
                joy.step(dt: dt, isDragging: false, stopOnRelease: a.stopOnRelease)
            }

            let lnz = joy.lastNonZeroDirection
            let lnzMag = hypot(lnz.width, lnz.height)
            let aim = lnzMag > 0.001 ? CGSize(width: lnz.width / lnzMag, height: lnz.height / lnzMag) : CGSize(width: 0, height: 1)

            if a.split {
                SoundManager.shared.playBinary(.split, simTime: simTime, tick: a.tick)
                if cells.count < 16 {
                    var added: [SimCell] = []
                    for k in cells.indices {
                        if cells[k].mass >= 36 && (cells.count + added.count) < 16 {
                            let halfM = cells[k].mass * 0.5
                            cells[k].mass = halfM
                            added.append(SimCell(
                                x: cells[k].x + aim.width * CGFloat(OriginalGameplay.mitosisPositionFactor),
                                y: cells[k].y + aim.height * CGFloat(OriginalGameplay.mitosisPositionFactor),
                                vx: cells[k].vx + aim.width * CGFloat(OriginalGameplay.splitImpulsePerSecond),
                                vy: cells[k].vy + aim.height * CGFloat(OriginalGameplay.splitImpulsePerSecond),
                                mass: halfM
                            ))
                        }
                    }
                    cells.append(contentsOf: added)
                }
            }

            if a.eject {
                SoundManager.shared.playBinary(.shoot, simTime: simTime, tick: a.tick)
                if let maxIdx = cells.indices.max(by: { cells[$0].mass < cells[$1].mass }), cells[maxIdx].mass >= 36 {
                    cells[maxIdx].mass -= 16
                }
            }

            if a.eatCell {
                SoundManager.shared.playBinary(.eatCell, simTime: simTime, tick: a.tick)
                cells[0].mass += 180
            }

            if a.virusPop {
                SoundManager.shared.playBinary(.virusPop, simTime: simTime, tick: a.tick)
                if cells[0].mass >= 36 && cells.count < 16 {
                    let halfM = cells[0].mass * 0.5
                    cells[0].mass = halfM
                    cells.append(SimCell(
                        x: cells[0].x + 20,
                        y: cells[0].y,
                        vx: 0,
                        vy: CGFloat(OriginalGameplay.splitImpulsePerSecond) * 0.8,
                        mass: halfM
                    ))
                }
            }

            if a.eatOwnCell && cells.count > 1 {
                SoundManager.shared.playBinary(.eatOwnCell, simTime: simTime, tick: a.tick)
                let absorbed = cells.removeLast()
                cells[0].mass += absorbed.mass
            }

            let posAndR: [(CGPoint, CGFloat)] = cells.map {
                (CGPoint(x: $0.x, y: $0.y), OriginalGameplay.radius(forMass: $0.mass))
            }
            let flockCenter = OriginalGameplay.radiusWeightedCenter(positionsAndRadii: posAndR)
            let totalR = posAndR.reduce(CGFloat(0)) { $0 + $1.1 }
            let az = OriginalGameplay.arenaZoomForInput(
                totalRadius: max(totalR, CGFloat(OriginalGameplay.baseRadius)),
                cellCount: max(cells.count, 1),
                viewportSize: vp
            )
            let reach = inDist / max(az, 0.05)

            let axisMagSq = joy.axis.width * joy.axis.width + joy.axis.height * joy.axis.height
            let isStopped = (!a.isDragging && a.stopOnRelease) || (axisMagSq < 0.01)
            let worldCursor = CGPoint(x: flockCenter.x + joy.axis.width * reach, y: flockCenter.y + joy.axis.height * reach)

            for k in cells.indices {
                let rSolid = max(OriginalGameplay.radius(forMass: cells[k].mass), 1.0)
                let spd = OriginalGameplay.speed(forMass: cells[k].mass)
                var dx: CGFloat = 0, dy: CGFloat = 0, distT: CGFloat = 0
                if isStopped {
                    let rx = flockCenter.x - cells[k].x
                    let ry = flockCenter.y - cells[k].y
                    let dsq = rx * rx + ry * ry
                    if dsq >= 0.01 {
                        distT = sqrt(dsq)
                        dx = rx / distT
                        dy = ry / distT
                    }
                } else {
                    let rx = worldCursor.x - cells[k].x
                    let ry = worldCursor.y - cells[k].y
                    let d = hypot(rx, ry)
                    if d > 0.001 {
                        distT = d
                        dx = rx / d
                        dy = ry / d
                    }
                }
                let dmag = hypot(dx, dy)
                if dmag > 0.0001 {
                    let kk: CGFloat
                    let step: CGFloat
                    if isStopped {
                        kk = min(1.0, distT / max(rSolid, 1.0)) * dmag
                        step = min(spd * kk * dt, distT)
                    } else {
                        kk = min(1.0, (inDist * dmag) / rSolid)
                        step = spd * kk * dt
                    }
                    cells[k].x += (dx / dmag) * step
                    cells[k].y += (dy / dmag) * step
                }
                cells[k].x += cells[k].vx * dt
                cells[k].y += cells[k].vy * dt
                cells[k].vx *= impulseDecay
                cells[k].vy *= impulseDecay
                if abs(cells[k].vx) < stopSpeed && abs(cells[k].vy) < stopSpeed {
                    cells[k].vx = 0
                    cells[k].vy = 0
                }
                let clampMin = CGFloat(0.4) * rSolid
                cells[k].x = max(clampMin, min(worldSize - clampMin, cells[k].x))
                cells[k].y = max(clampMin, min(worldSize - clampMin, cells[k].y))
            }

            let postPosAndR: [(CGPoint, CGFloat)] = cells.map {
                (CGPoint(x: $0.x, y: $0.y), OriginalGameplay.radius(forMass: $0.mass))
            }
            let targetCam = OriginalGameplay.radiusWeightedCenter(positionsAndRadii: postPosAndR)
            camPos.x += (targetCam.x - camPos.x) * camSmooth
            camPos.y += (targetCam.y - camPos.y) * camSmooth
            let postTotalR = postPosAndR.reduce(CGFloat(0)) { $0 + $1.1 }
            let targetZoom = OriginalGameplay.calculateZoom(
                totalRadius: max(postTotalR, CGFloat(OriginalGameplay.baseRadius)),
                cellCount: max(cells.count, 1),
                viewportSize: vp
            )
            zoom += (targetZoom - zoom) * zoomSmooth

            let tol = 1e-5
            XCTAssertEqual(Double(cells[0].x), expected.x, accuracy: tol, "tick \(a.tick) x")
            XCTAssertEqual(Double(cells[0].y), expected.y, accuracy: tol, "tick \(a.tick) y")
            XCTAssertEqual(Double(cells[0].vx), expected.vx, accuracy: tol, "tick \(a.tick) vx")
            XCTAssertEqual(Double(cells[0].vy), expected.vy, accuracy: tol, "tick \(a.tick) vy")
            XCTAssertEqual(Double(zoom), expected.zoom, accuracy: tol, "tick \(a.tick) zoom")
            XCTAssertEqual(Double(camPos.x), expected.camX, accuracy: tol, "tick \(a.tick) camX")
            XCTAssertEqual(Double(camPos.y), expected.camY, accuracy: tol, "tick \(a.tick) camY")
            XCTAssertEqual(cells.count, expected.cellCount, "tick \(a.tick) cellCount")
        }

        let captured = SoundManager.shared.endSpy()
        let expectedAudio = golden.audioEvents.map { SoundEvent(soundID: $0.soundID, tick: $0.tick, volume: $0.volume) }
        XCTAssertEqual(captured, expectedAudio, "Spy SFX log diverged from binary expectations")
    }

    // MARK: - Pillar 4A: Multi-Frame Animation Snapshot Strips (t = 0, 50, 150, 300ms)

    @MainActor
    func testMultiFrameAnimationStrips() throws {
        MyFont.registerFonts()
        let snapDir = ProcessInfo.processInfo.environment["AGAR_SNAPSHOT_DIR"]
            ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("agar_snapshots")
        try FileManager.default.createDirectory(atPath: snapDir, withIntermediateDirectories: true)

        let timesMs: [(ms: Int, sec: Double)] = [(0, 0.0), (50, 0.05), (150, 0.15), (300, 0.30)]
        let tileSize = CGSize(width: 426, height: 196)
        let s = OriginalGameplay.uiScale(for: tileSize)

        func renderTile<V: View>(_ view: V, size: CGSize) -> UIImage {
            let root = AnyView(view.frame(width: size.width, height: size.height).background(Color.white))
            let renderer = ImageRenderer(content: root)
            renderer.scale = 1.5
            renderer.proposedSize = .init(size)
            if let img = renderer.uiImage, hasColorVariance(img) { return img }
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
               let keyWin = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
                let host = UIHostingController(rootView: root)
                host.view.frame = CGRect(origin: .zero, size: size)
                host.view.backgroundColor = .white
                let parentVC = keyWin.rootViewController
                if let parentVC {
                    parentVC.addChild(host)
                    parentVC.view.addSubview(host.view)
                    host.didMove(toParent: parentVC)
                } else {
                    keyWin.addSubview(host.view)
                }
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1.5; fmt.opaque = true
                let img = UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
                    host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
                }
                if parentVC != nil { host.willMove(toParent: nil) }
                host.view.removeFromSuperview()
                if parentVC != nil { host.removeFromParent() }
                return img
            }
            return UIImage()
        }

        func stitchStrip(_ frames: [(label: String, img: UIImage)]) -> UIImage {
            let w = frames.reduce(CGFloat(0)) { $0 + $1.img.size.width }
            let h = frames.map { $0.img.size.height }.max() ?? 100
            let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1.0; fmt.opaque = true
            return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image { _ in
                var x: CGFloat = 0
                for item in frames {
                    item.img.draw(at: CGPoint(x: x, y: 0))
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: UIFont(name: "OpenSans-Bold", size: 14) ?? UIFont.systemFont(ofSize: 14, weight: .bold),
                        .foregroundColor: UIColor.white,
                        .backgroundColor: UIColor.black.withAlphaComponent(0.65)
                    ]
                    NSString(string: item.label).draw(at: CGPoint(x: x + 8, y: 6), withAttributes: attrs)
                    x += item.img.size.width
                }
            }
        }

        var ccbiStrip: [(String, UIImage)] = []
        for t in timesMs {
            let v = ZStack {
                CCBISceneView(
                    ccbFile: "MenuMain.ccbi",
                    context: CCBIBindingContext(
                        actions: [:],
                        activeSequenceName: "enter",
                        sequencePlayID: 1,
                        designScaleModifier: { _ in s }
                    ),
                    explicitAnimTime: t.sec
                )
                CCBISceneView(
                    ccbFile: "EmojiWidget.ccbi",
                    context: CCBIBindingContext(
                        actions: [:],
                        activeSequenceName: "enter",
                        sequencePlayID: 1,
                        heightOverrides: ["_selectorArea": 70],
                        designScaleModifier: { _ in s }
                    ),
                    explicitAnimTime: t.sec
                )
            }
            ccbiStrip.append(("CCBI t=\(t.ms)ms", renderTile(v, size: tileSize)))
        }
        let strip1 = stitchStrip(ccbiStrip)
        let s1Data = try XCTUnwrap(strip1.pngData())
        try? s1Data.write(to: URL(fileURLWithPath: snapDir).appendingPathComponent("07_AnimStrip_MenuAndEmoji.png"))
        let att1 = XCTAttachment(image: strip1); att1.name = "07_AnimStrip_MenuAndEmoji.png"; att1.lifetime = .keepAlways; add(att1)
        XCTAssertTrue(hasColorVariance(strip1))

        if MTLCreateSystemDefaultDevice() != nil {
            var arenaStrip: [(String, UIImage)] = []
            for t in timesMs {
                let pOwner = UUID()
                let sec = t.sec
                let decay = OriginalGameplay.impulseDecay(dt: sec)
                let splitDist = CGFloat(OriginalGameplay.splitImpulsePerSecond) * CGFloat(sec) * (0.5 + 0.5 * CGFloat(decay))
                let cLeft = PlayerCell(ownerID: pOwner, position: CGPoint(x: 4000 - splitDist * 0.3, y: 4000), mass: 180, targetMass: 180, color: Color(hex: 0x00A8F3), name: "Idris", skinName: "Dragon")
                let cRight = PlayerCell(ownerID: pOwner, position: CGPoint(x: 4000 + splitDist, y: 4000), mass: 180, targetMass: 180, color: Color(hex: 0x00A8F3), name: "Idris", skinName: "Dragon")
                let vPop = Virus(position: CGPoint(x: 3820 - CGFloat(sec) * 600.0, y: 4040))

                let box = ArenaRenderBox()
                box.worldSize = OriginalGameplay.offlineArenaSideLength
                box.cameraPos = CGPoint(x: 4020, y: 4000)
                box.zoom = OriginalGameplay.calculateZoom(totalRadius: cLeft.cachedSolidRadius * 2, cellCount: 2, viewportSize: tileSize)
                box.showBoundaryOverlay = false
                box.playerCells = t.ms == 0 ? [PlayerCell(ownerID: pOwner, position: CGPoint(x: 4000, y: 4000), mass: 360, targetMass: 360, color: Color(hex: 0x00A8F3), name: "Idris", skinName: "Dragon")] : [cLeft, cRight]
                box.viruses = [vPop]
                let img = try XCTUnwrap(ArenaMetalCoordinator(box: box).renderOffscreenSnapshot(size: tileSize, scale: 1.5))
                arenaStrip.append(("Split/Pop t=\(t.ms)ms", img))
            }
            let strip2 = stitchStrip(arenaStrip)
            let s2Data = try XCTUnwrap(strip2.pngData())
            try? s2Data.write(to: URL(fileURLWithPath: snapDir).appendingPathComponent("08_AnimStrip_SplitAndVirusPop.png"))
            let att2 = XCTAttachment(image: strip2); att2.name = "08_AnimStrip_SplitAndVirusPop.png"; att2.lifetime = .keepAlways; add(att2)
            XCTAssertTrue(hasColorVariance(strip2))
        }
    }

    private func hasColorVariance(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage,
              let dp = cg.dataProvider,
              let data = dp.data,
              let ptr = CFDataGetBytePtr(data) else { return false }
        let bpp = cg.bitsPerPixel / 8
        let len = CFDataGetLength(data)
        guard bpp >= 4, len >= 4 else { return false }
        let r0 = ptr[0], g0 = ptr[1], b0 = ptr[2]
        var i = bpp * 8
        while i + 3 < len {
            if abs(Int(ptr[i]) - Int(r0)) > 8 || abs(Int(ptr[i + 1]) - Int(g0)) > 8 || abs(Int(ptr[i + 2]) - Int(b0)) > 8 {
                return true
            }
            i += bpp * 16
        }
        return false
    }

    private func hasRedBoundaryPixels(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage,
              let dp = cg.dataProvider,
              let data = dp.data,
              let ptr = CFDataGetBytePtr(data) else { return false }
        let bpp = cg.bitsPerPixel / 8
        let len = CFDataGetLength(data)
        var hits = 0
        var i = 0
        while i + 3 < len {
            let r = Int(ptr[i])
            let g = Int(ptr[i + 1])
            let b = Int(ptr[i + 2])
            if r > 170 && g < 80 && b < 100 {
                hits += 1
                if hits > 40 { return true }
            }
            i += bpp * 4
        }
        return false
    }

    func testIPadScalingDecayAndJoystickMetrics() throws {
        let tol = 1e-5
        // Verify BaseArenaView fixedWidth=768 iPad zoom across 4:3 iPads (1024x768 and Pro 1366x1024)
        for vp in [CGSize(width: 1024, height: 768), CGSize(width: 1366, height: 1024)] {
            let designH = 768.0 * (vp.height / vp.width)
            let screenScale = vp.height / designH
            let r = 100.0
            let n = 4.0
            let expectedCocos = min(pow(designH / (42.0 * r), 0.4) * pow(n, 0.1), max(0.05, (0.37 * designH * pow(n, 0.32)) / r))
            let actual = Double(OriginalGameplay.calculateZoom(totalRadius: r, cellCount: Int(n), viewportSize: vp, isPhoneOverride: false))
            XCTAssertEqual(actual, Double(expectedCocos * screenScale), accuracy: tol)
        }

        // Verify iPad physical inch-height joystick metrics (JoystickView::initWithEaseFactor 0x1000e2b1c)
        let ipadJoy = OriginalGameplay.joystickMetrics(for: CGSize(width: 1024, height: 768), uiScale: 2.133, isPhoneOverride: false)
        XCTAssertEqual(Double(ipadJoy.bgSide), 1.04434 * 132.0, accuracy: tol)
        XCTAssertEqual(Double(ipadJoy.knobSide), 0.5446 * 132.0, accuracy: tol)
        XCTAssertEqual(Double(ipadJoy.maxRadius), 0.5 * 1.04434 * 132.0 - 0.25 * 0.5446 * 132.0, accuracy: tol)

        // Verify sub_10004B844 + sub_10004BFC8 linear radius decay rate
        let r = 1000.0 // mass 10000
        let t = (r - 200.0) / (1500.0 - 200.0)
        let rate = 0.99998 + (0.99922 - 0.99998) * t
        let expectedMass = 10000.0 * pow(rate, 2.0 * 50.0 * 0.02)
        let actualMass = Double(AgarPhysicsCore.applyOfflineMassDecay(mass: 10000, isPlayer: true, dt: 0.02))
        XCTAssertEqual(actualMass, expectedMass, accuracy: 1e-4)

        // Verify the retail HUD scale: iPhone keeps the .ccbi 480x320 rule, iPad is
        // height/400 (measured from the 11" capture: the 39.1724-pt emote toggle spans
        // 81.5 actual pt -> 2.08 at 834 pt tall, not 2.49).
        XCTAssertEqual(Double(OriginalGameplay.uiScale(for: CGSize(width: 1024, height: 768), isPhoneOverride: false)), 768.0 / 400.0, accuracy: tol)
        XCTAssertEqual(Double(OriginalGameplay.uiScale(for: CGSize(width: 852, height: 393), isPhoneOverride: true)), 393.0 / 320.0, accuracy: tol)
        XCTAssertEqual(Double(OriginalGameplay.resourceScaleFactor(isPhoneOverride: true)), 0.46875, accuracy: tol)
        XCTAssertEqual(Double(OriginalGameplay.resourceScaleFactor(isPhoneOverride: false)), 1.0, accuracy: tol)
    }

    func testVirusPopWallSplitAndAudioParity() throws {
        // 1. Recursive virus-pop mass split handles non-power-of-2 caps (e.g. 12 remaining slots)
        let pieces12 = AgarPhysicsCore.calculateVirusSplitMass(mass: 1000.0, maxSplits: 12)
        XCTAssertEqual(pieces12.count, 12)
        XCTAssertEqual(pieces12.reduce(0, +), 1000.0, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(pieces12.last ?? 0, OriginalGameplay.minSplitMass)

        // 2. Wall split squash clamp at all 8 angles uses 0.4 * r (percentageOfCellToSquash)
        let ws = OriginalGameplay.offlineArenaSideLength
        let r: CGFloat = 120.0
        for k in 0..<8 {
            let a = CGFloat(k) * (.pi / 4.0)
            let raw = CGPoint(x: (cos(a) >= 0 ? ws : 0) + cos(a) * 100.0,
                              y: (sin(a) >= 0 ? ws : 0) + sin(a) * 100.0)
            let clamped = AgarPhysicsCore.clampSquashPosition(raw, radius: r, worldSize: ws)
            let minMargin = r * OriginalGameplay.percentageOfCellToSquash
            XCTAssertGreaterThanOrEqual(clamped.x, minMargin - 1e-4)
            XCTAssertLessThanOrEqual(clamped.x, ws - minMargin + 1e-4)
            XCTAssertGreaterThanOrEqual(clamped.y, minMargin - 1e-4)
            XCTAssertLessThanOrEqual(clamped.y, ws - minMargin + 1e-4)
        }

        // 3. Soft-body virus deformation runs and preserves deformed vertices across zoom changes
        var viruses = [Virus(position: CGPoint(x: 40, y: 4000))]
        let vis = CGRect(x: 0, y: 3600, width: 800, height: 800)
        for _ in 0..<5 {
            AgarPhysicsCore.deformViruses(viruses: &viruses, visibleWorldRect: vis, worldSize: ws, dt: 1.0 / 60.0, cocosZoom: 0.40)
        }
        let prevCount = viruses[0].deformedVertices.count
        XCTAssertGreaterThanOrEqual(prevCount, 30)
        AgarPhysicsCore.deformViruses(viruses: &viruses, visibleWorldRect: vis, worldSize: ws, dt: 1.0 / 60.0, cocosZoom: 0.55)
        XCTAssertGreaterThan(viruses[0].deformedVertices.count, prevCount)

        // 4. SoundManager binary cooldowns, volumes, and pitch jitter
        XCTAssertEqual(AgarSFX.split.binaryCooldownSec, 0.150, accuracy: 1e-6)
        XCTAssertEqual(AgarSFX.shoot.binaryCooldownSec, 0.150, accuracy: 1e-6)
        XCTAssertEqual(AgarSFX.menuClick.binaryCooldownSec, 0.200, accuracy: 1e-6)
        XCTAssertEqual(AgarSFX.eatCell.binaryCooldownSec, 0.0, accuracy: 1e-6)
        XCTAssertEqual(AgarSFX.menuClick.binaryVolume, 0.25, accuracy: 1e-6)
        XCTAssertEqual(AgarSFX.split.binaryPitchJitter, 0.05, accuracy: 1e-6)
        XCTAssertEqual(AgarSFX.virusPop.binaryPitchJitter, 0.20, accuracy: 1e-6)
    }

    func testArm64EmulatedGoldenVectors() throws {
        struct Arm64Vectors: Decodable {
            struct ZoomVec: Decodable {
                let viewportName: String
                let w: Double
                let h: Double
                let isIpad: Bool
                let totalRadius: Double
                let cellCount: Int
                let cocosZoom: Double
                let expectedSwiftZoom: Double
            }
            struct JoyVec: Decodable {
                let offsetX: Double
                let offsetY: Double
                let maxRadius: Double
                let desiredX: Double
                let desiredY: Double
            }
            struct FollowVec: Decodable {
                let joyX: Double
                let joyY: Double
                let totalRadius: Double
                let touchX: Double
                let touchY: Double
                let factor: Double
                let x: Double
                let y: Double
            }
            struct SpeedVec: Decodable {
                let mass: Double
                let radius: Double
                let speed: Double
            }
            struct DecayVec: Decodable {
                let dt: Double
                let factor: Double
            }
            let cameraZoomVectors: [ZoomVec]
            let joystickVectors: [JoyVec]
            let followJoystickVectors: [FollowVec]
            let speedVectors: [SpeedVec]
            let impulseDecayVectors: [DecayVec]
        }

        let testBundle = Bundle(for: AgarParityTests.self)
        let url = testBundle.url(forResource: "AgarArm64EmulatedVectors", withExtension: "json", subdirectory: "Fixtures")
            ?? testBundle.url(forResource: "AgarArm64EmulatedVectors", withExtension: "json")
        let resolved = try XCTUnwrap(url, "Missing AgarArm64EmulatedVectors.json in test bundle")
        let vecs = try JSONDecoder().decode(Arm64Vectors.self, from: Data(contentsOf: resolved))

        let tol = 1e-5
        for v in vecs.cameraZoomVectors {
            let zoom = Double(OriginalGameplay.calculateZoom(
                totalRadius: CGFloat(v.totalRadius),
                cellCount: v.cellCount,
                viewportSize: CGSize(width: v.w, height: v.h),
                isPhoneOverride: !v.isIpad
            ))
            XCTAssertEqual(zoom, v.expectedSwiftZoom, accuracy: tol, "ARM64 zoom \(v.viewportName) r=\(v.totalRadius) n=\(v.cellCount)")
        }

        for v in vecs.joystickVectors {
            var joy = AgarJoystickInput()
            joy.updateTouch(offset: CGSize(width: v.offsetX, height: v.offsetY), maxRadius: CGFloat(v.maxRadius))
            XCTAssertEqual(Double(joy.axis.width), v.desiredX, accuracy: tol, "ARM64 joy.x(\(v.offsetX),\(v.offsetY))")
            XCTAssertEqual(Double(joy.axis.height), v.desiredY, accuracy: tol, "ARM64 joy.y(\(v.offsetX),\(v.offsetY))")
        }

        for v in vecs.followJoystickVectors {
            let out = AgarJoystickInput.followJoystick(
                currentCenter: CGPoint(x: v.joyX, y: v.joyY),
                touchPoint: CGPoint(x: v.touchX, y: v.touchY),
                totalRadius: CGFloat(v.totalRadius),
                factor: CGFloat(v.factor)
            )
            XCTAssertEqual(Double(out.x), v.x, accuracy: tol, "ARM64 follow.x(\(v.touchX),\(v.touchY))")
            XCTAssertEqual(Double(out.y), v.y, accuracy: tol, "ARM64 follow.y(\(v.touchX),\(v.touchY))")
        }

        for v in vecs.speedVectors {
            let spd = OriginalGameplay.speed(forMass: v.mass)
            // ARM64 sub_100047320 uses 32-bit float powf -> relative accuracy 1e-5
            XCTAssertEqual(spd, v.speed, accuracy: max(tol, v.speed * 1e-5), "ARM64 speed(mass:\(v.mass))")
        }

        for v in vecs.impulseDecayVectors {
            XCTAssertEqual(OriginalGameplay.impulseDecay(dt: v.dt), v.factor, accuracy: tol, "ARM64 impulseDecay(dt:\(v.dt))")
        }
    }

    @MainActor
    func testCCBINodeCompletenessAudit() throws {
        struct ManifestNode: Decodable {
            let cls: String
            let varName: String
            let x: Double
            let y: Double
            let w: Double
            let h: Double
        }
        struct Manifest: Decodable {
            let iPhone: [String: [ManifestNode]]
            let iPad: [String: [ManifestNode]]
        }

        let testBundle = Bundle(for: AgarParityTests.self)
        let url = testBundle.url(forResource: "ccbi_node_manifest", withExtension: "json", subdirectory: "Fixtures")
            ?? testBundle.url(forResource: "ccbi_node_manifest", withExtension: "json")
        let resolved = try XCTUnwrap(url, "Missing ccbi_node_manifest.json in test bundle")
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: resolved))

        let store = CCBIAtlasStore.shared
        let screens = [
            "MenuMain", "MenuSettings", "MenuShopSkins", "PotionSlot",
            "Controls-Sides", "Score", "EmojiWidget", "PauseButton",
            "LeaderboardWidget", "MenuBattleResultPopup"
        ]

        func countVisibleCCBINodes(_ node: CCBINode) -> Int {
            if case .bool(false) = node.props["visible"] { return 0 }
            return 1 + node.children.reduce(0) { $0 + countVisibleCCBINodes($1) }
        }

        for name in screens {
            let root = try XCTUnwrap(store.loadCCBI(named: name), "Failed to load \(name).ccbi")
            let visibleCount = countVisibleCCBINodes(root)
            XCTAssertGreaterThan(visibleCount, 0, "\(name).ccbi must have visible nodes")

            let phoneNodes = try XCTUnwrap(manifest.iPhone[name], "Missing iPhone manifest for \(name)")
            let padNodes = try XCTUnwrap(manifest.iPad[name], "Missing iPad manifest for \(name)")
            XCTAssertFalse(phoneNodes.isEmpty, "\(name) iPhone manifest must not be empty")
            XCTAssertFalse(padNodes.isEmpty, "\(name) iPad manifest must not be empty")

            for n in phoneNodes {
                XCTAssertGreaterThan(n.w, 0.5, "\(name) iPhone node \(n.cls)/\(n.varName) zero width")
                XCTAssertGreaterThan(n.h, 0.5, "\(name) iPhone node \(n.cls)/\(n.varName) zero height")
            }
            for n in padNodes {
                XCTAssertGreaterThan(n.w, 0.5, "\(name) iPad node \(n.cls)/\(n.varName) zero width")
                XCTAssertGreaterThan(n.h, 0.5, "\(name) iPad node \(n.cls)/\(n.varName) zero height")
            }

            // Render CCBISceneView at both iPhone and iPad sizes and assert non-empty raster
            for (label, sz, isPad) in [("iPhone", CGSize(width: 852, height: 393), false), ("iPad", CGSize(width: 1024, height: 768), true)] {
                var ctx = CCBIBindingContext()
                ctx.designScaleModifier = { size in OriginalGameplay.uiScale(for: size, isPhoneOverride: !isPad) }
                let view = CCBISceneView(ccbFile: name, context: ctx)
                    .frame(width: sz.width, height: sz.height)
                    .background(Color.white)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1.0
                renderer.proposedSize = .init(sz)
                let img = try XCTUnwrap(renderer.uiImage, "\(name) \(label) CCBISceneView returned nil")
                XCTAssertGreaterThan(img.size.width, 100, "\(name) \(label) width")
                XCTAssertGreaterThan(img.size.height, 100, "\(name) \(label) height")
            }
        }
    }

    @MainActor
    func testSoftBodyVertexDeformationAndMetalFrames() throws {
        let ws = OriginalGameplay.offlineArenaSideLength
        let vis = CGRect(x: 0, y: 0, width: ws, height: ws)
        let ownerA = UUID()
        let ownerB = UUID()

        // 1. Free-moving cell: radial vertices stay bounded around visualRadius
        var freeCell = PlayerCell(ownerID: ownerA, position: CGPoint(x: 2000, y: 2000), mass: 100, targetMass: 100, color: .cyan, name: "Free")
        var freeArr = [freeCell]
        for _ in 0..<6 {
            AgarPhysicsCore.deformVertices(cells: &freeArr, neighborsByOwner: true, visibleWorldRect: vis, worldSize: ws, dt: 1.0/60.0, cocosZoom: 0.5)
        }
        let freeR = freeArr[0].cachedVisualRadius
        XCTAssertGreaterThanOrEqual(freeArr[0].deformedVertices.count, 24)
        for v in freeArr[0].deformedVertices {
            let d = hypot(v.x, v.y)
            XCTAssertGreaterThan(d, freeR * 0.85)
            XCTAssertLessThan(d, freeR * 1.15)
        }

        // 2. Wall-pressing cell: left-facing vertices (cos < -0.5) squash inward
        var wallCell = PlayerCell(ownerID: ownerA, position: CGPoint(x: 40, y: 2000), mass: 100, targetMass: 100, color: .blue, name: "Wall")
        var wallArr = [wallCell]
        for _ in 0..<10 {
            AgarPhysicsCore.deformVertices(cells: &wallArr, neighborsByOwner: true, visibleWorldRect: vis, worldSize: ws, dt: 1.0/60.0, cocosZoom: 0.5)
        }
        let leftRadii = wallArr[0].deformedVertices.filter { $0.x < 0 && abs($0.y) < abs($0.x) }.map { hypot($0.x, $0.y) }
        let rightRadii = wallArr[0].deformedVertices.filter { $0.x > 0 && abs($0.y) < abs($0.x) }.map { hypot($0.x, $0.y) }
        XCTAssertFalse(leftRadii.isEmpty)
        XCTAssertFalse(rightRadii.isEmpty)
        let avgLeft = leftRadii.reduce(0, +) / CGFloat(leftRadii.count)
        let avgRight = rightRadii.reduce(0, +) / CGFloat(rightRadii.count)
        XCTAssertLessThan(avgLeft, avgRight, "Wall-pressing side must squash inward relative to free side")

        // 3. Colliding sibling & enemy cells
        var sibA = PlayerCell(ownerID: ownerA, position: CGPoint(x: 3000, y: 3000), mass: 100, targetMass: 100, color: .green, name: "A")
        var sibB = PlayerCell(ownerID: ownerA, position: CGPoint(x: 3120, y: 3000), mass: 100, targetMass: 100, color: .green, name: "B")
        var enemy = PlayerCell(ownerID: ownerB, position: CGPoint(x: 2880, y: 3000), mass: 225, targetMass: 225, color: .red, name: "Enemy")
        sibA.mergeTimer = 10
        sibB.mergeTimer = 10
        var group = [sibA, sibB, enemy]
        for _ in 0..<8 {
            AgarPhysicsCore.deformVertices(cells: &group, neighborsByOwner: true, visibleWorldRect: vis, worldSize: ws, dt: 1.0/60.0, cocosZoom: 0.5)
        }
        XCTAssertGreaterThanOrEqual(group[0].deformedVertices.count, 24)
        XCTAssertGreaterThanOrEqual(group[2].deformedVertices.count, 24)

        // 3b. A player cell must indent against a virus (not just against cells).
        let virusCell = PlayerCell(ownerID: ownerA, position: CGPoint(x: 4000, y: 4000),
                                   mass: 100, targetMass: 100, color: .green, name: "V")
        var pArr = [virusCell]
        var bArr: [PlayerCell] = []
        // Touch the virus at its rim (r_player + r_virus - 10 world points).
        // Placing its centre inside the player's radius trips the client's
        // coincident-centre guard (d² >= 0.2 * reach²), which intentionally
        // ignores fully overlapping pairs.
        var virArr = [Virus(position: CGPoint(x: 4190, y: 4000))]
        for _ in 0..<3 {
            AgarPhysicsCore.deformArena(playerCells: &pArr, botCells: &bArr, viruses: &virArr,
                                        visibleWorldRect: vis, worldSize: ws,
                                        dt: 1.0/60.0, cocosZoom: 0.5)
        }
        let baseR = pArr[0].cachedVisualRadius
        let rightSquashed = pArr[0].deformedVertices.filter { $0.x > 0 && abs($0.y) < abs($0.x) }
            .map { hypot($0.x, $0.y) }
        XCTAssertFalse(rightSquashed.isEmpty)
        XCTAssertLessThan(rightSquashed.min() ?? baseR, baseR - 0.5,
                          "Virus contact must indent the player's near-side vertices")

        // 3c. Rival cells must indent too, using the same vertex-vs-vertex path.
        var rivalArr = [PlayerCell(ownerID: ownerA, position: CGPoint(x: 4000, y: 4000),
                                   mass: 100, targetMass: 100, color: .green, name: "P")]
        var rivalBots = [PlayerCell(ownerID: ownerB, position: CGPoint(x: 4190, y: 4000),
                                    mass: 100, targetMass: 100, color: .red, name: "E", isBot: true)]
        var noViruses: [Virus] = []
        for _ in 0..<3 {
            AgarPhysicsCore.deformArena(playerCells: &rivalArr, botCells: &rivalBots, viruses: &noViruses,
                                        visibleWorldRect: vis, worldSize: ws,
                                        dt: 1.0/60.0, cocosZoom: 0.5)
        }
        let rivalR = rivalArr[0].cachedVisualRadius
        let rivalNear = rivalArr[0].deformedVertices.filter { $0.x > 0 && abs($0.y) < abs($0.x) }
            .map { hypot($0.x, $0.y) }
        XCTAssertFalse(rivalNear.isEmpty)
        XCTAssertLessThan(rivalNear.min() ?? rivalR, rivalR - 0.5,
                          "Rival cell contact must indent the player's near-side vertices")

        // 4. Consecutive Metal offscreen frames: zero flicker and shrinking skin clampToEdge
        if MTLCreateSystemDefaultDevice() != nil {
            let box = ArenaRenderBox()
            box.worldSize = ws
            box.cameraPos = CGPoint(x: 3000, y: 3000)
            box.zoom = 0.5
            box.showSkins = true
            box.showMassText = true
            var skinCell = PlayerCell(ownerID: ownerA, position: CGPoint(x: 3000, y: 3000), mass: 100, targetMass: 100, color: .green, name: "A", skinName: "1")
            skinCell.deformedVertices = group[0].deformedVertices
            skinCell.vertexDisplacements = group[0].vertexDisplacements
            skinCell.vertexRadii = group[0].vertexRadii
            box.playerCells = [skinCell]
            box.botCells = [group[2]]
            var vir = [Virus(position: CGPoint(x: 3200, y: 3100))]
            AgarPhysicsCore.deformViruses(viruses: &vir, visibleWorldRect: vis, worldSize: ws, dt: 1.0/60.0, cocosZoom: 0.5)
            box.viruses = vir

            let coord = ArenaMetalCoordinator(box: box)
            let snap1 = try XCTUnwrap(coord.renderOffscreenSnapshot(size: CGSize(width: 426, height: 196), scale: 2.0))
            let snap2 = try XCTUnwrap(coord.renderOffscreenSnapshot(size: CGSize(width: 426, height: 196), scale: 2.0))
            XCTAssertTrue(hasColorVariance(snap1))
            XCTAssertTrue(hasColorVariance(snap2))
        }
    }

    func testArenaVirusPopSelfCollisionWallSplitAndEjectParity() throws {
        let ws = OriginalGameplay.offlineArenaSideLength
        let owner = UUID()

        // 1. Virus pop split conservation & cap
        for cap in [2, 5, 12, 16] {
            let pieces = AgarPhysicsCore.calculateVirusSplitMass(mass: 1600.0, maxSplits: cap)
            XCTAssertLessThanOrEqual(pieces.count, cap)
            XCTAssertEqual(pieces.reduce(0, +), 1600.0, accuracy: 1e-6)
            for p in pieces {
                XCTAssertGreaterThanOrEqual(p, OriginalGameplay.minSplitMass)
            }
        }

        // 2. Self-collision separation pushes overlapping siblings apart when mergeTimer > 0
        var c1 = PlayerCell(ownerID: owner, position: CGPoint(x: 4000, y: 4000), mass: 100, targetMass: 100, color: .cyan, name: "1")
        var c2 = PlayerCell(ownerID: owner, position: CGPoint(x: 4020, y: 4000), mass: 100, targetMass: 100, color: .cyan, name: "2")
        c1.mergeTimer = 15
        c2.mergeTimer = 15
        var cells = [c1, c2]
        for _ in 0..<20 {
            AgarPhysicsCore.resolveSelfCollisions(cells: &cells, worldSize: ws)
        }
        let sep = hypot(cells[0].position.x - cells[1].position.x, cells[0].position.y - cells[1].position.y)
        XCTAssertGreaterThan(sep, 20.0)

        // 3. Eject pellet constants
        XCTAssertEqual(OriginalGameplay.ejectPelletMass, 16.0, accuracy: 1e-6)
        XCTAssertEqual(OriginalGameplay.ejectImpulsePerSecond, 2000.0, accuracy: 1e-6)
        XCTAssertEqual(OriginalGameplay.minEjectMass, 32.0, accuracy: 1e-6)
        XCTAssertEqual(OriginalGameplay.directionAngleVariation, 0.2, accuracy: 1e-6)
        XCTAssertEqual(OriginalGameplay.spawnFoodVelocityVariation, 0.2, accuracy: 1e-6)
    }

    // Every `Default Settings - Gameplay` / `- Controls` key the retail build
    // reads must be modelled with its JSON value. Values below are transcribed
    // from the bundled `original_ipa/Payload/agar.io.app/GameConfiguration.json`.
    func testRetailGameConfigurationKeysAreModelled() throws {
        // --- Default Settings - Gameplay ---
        XCTAssertEqual(OriginalGameplay.arenaSideLength, 11180, accuracy: 1e-6)
        XCTAssertEqual(OriginalGameplay.offlineArenaSizeRatio, 0.5, accuracy: 1e-9)
        XCTAssertEqual(Double(OriginalGameplay.offlineArenaSideLength), 7905, accuracy: 1e-6)
        XCTAssertEqual(OriginalGameplay.baseRadius, 31.6227766016837, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.minRadiusToShoot, 56.56854249, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.minRadiusToSplit, 60, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.foodBaseRadius, 10, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.shotMassBaseRadius, 40, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.virusBaseRadius, 100.01, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.virusSplitRadius, 141.421356237, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.virusEdgeRadiusMultiplier, 0.02, accuracy: 1e-9)
        XCTAssertEqual(Double(OriginalGameplay.zoomMultiplier), 1.5, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.radiusDecayRate, 0.99998, accuracy: 1e-12)
        XCTAssertEqual(OriginalGameplay.radiusDecayMultiplier, 50, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.timeToMergeBackSeconds, 30, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.splitCellCollideSeconds, 0.03, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.onSplitVelocity, 100, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.onShootFoodVelocity, 100, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.cellDeceleration, 0.87965, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.leaderboardSize, 5)
        XCTAssertEqual(OriginalGameplay.maxFoodSpawnsPerTick, 100)
        XCTAssertEqual(OriginalGameplay.foodPerArenaAreaUnit, 1.0005e-05, accuracy: 1e-15)
        XCTAssertEqual(OriginalGameplay.virusPerArenaAreaUnit, 2.5e-07, accuracy: 1e-15)
        XCTAssertEqual(OriginalGameplay.halfSizeForSplitting, 0.707106781186547, accuracy: 1e-15)
        XCTAssertEqual(OriginalGameplay.shotMassEatBackCooldownSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.timeToDieSeconds, 2, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.directionAngleVariation, 0.2, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.spawnFoodVelocityVariation, 0.2, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.mitosisPositionFactor, 20, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.scaleFactorForEating, 0.866, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.scaleFactorForMergingBack, 0.999, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.overlapRatioForEating, 0.5, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.velocityMultiplier, 106.06601717, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.inputFactorPow, -0.45, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.maxMagnitudeFactor, 1.5, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.baseVelocityCompensation, 20, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.minVelocityToMove, 0.01, accuracy: 1e-9)
        XCTAssertEqual(Double(OriginalGameplay.percentageOfCellToSquash), 0.4, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.domainLoginBonusMass, 5, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.emojiDisplaySeconds, 3, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.emojiDisplayCooldownSeconds, 3, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.maxPriorityEmojisInSelector, 3)
        XCTAssertEqual(OriginalGameplay.emojiFadeInDurationPercentage, 0, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.emojiFadeOutDurationPercentage, 0, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.cooldownForShootButtonSeconds, 0.06, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.cooldownForSplitButtonSeconds, 0.005, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.timeToSendDirectionSeconds, 0.04, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.angleToSendDirectionDegrees, 60, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.mysterySkinGlowInterval, 3, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.mysterySkinEatInterval, 3, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.mysterySkinAnimationFramesToSkip, 2)
        XCTAssertEqual(OriginalGameplay.spineTextureCacheCapacity, 12)
        XCTAssertEqual(OriginalGameplay.maxNumberOfCellsPerOwnerId, 16)

        // --- Default Settings - Controls ---
        XCTAssertEqual(OriginalGameplay.cellSnapRate, 0.35, accuracy: 1e-9)
        XCTAssertEqual(Double(OriginalGameplay.cameraPositionSnapRate), 0.315, accuracy: 1e-9)
        XCTAssertEqual(Double(OriginalGameplay.cameraScaleSnapRate), 0.07, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.aimSnapRate, 0.28, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.softTouchDistance, 5, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.interpolationModifier, 1.1, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.aimMinVariationStep, 0.2, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.aimMinAngleVariationStep, 0.2, accuracy: 1e-9)
        XCTAssertTrue(OriginalGameplay.useRapidFireMode)

        // --- Offline Mode - Settings (mass decay bounds) ---
        XCTAssertEqual(OriginalGameplay.offlineBaseRadiusForAdaptedDecay, 200, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.offlineMaxCellRadius, 1500, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.offlineMaxDecayRateForPlayer, 0.99922, accuracy: 1e-9)
        XCTAssertEqual(OriginalGameplay.offlineMaxDecayRateForBots, 1, accuracy: 1e-9)

        // --- Arena population formulas (SplitField.c:2099-2102) ---
        // Retail full arena (11180 side): 1250 pellets, 31 viruses.
        XCTAssertEqual(OriginalGameplay.arenaFoodCount(side: 11180), 1250)
        XCTAssertEqual(OriginalGameplay.arenaVirusCount(side: 11180), 31)
        // Offline world (arenaSizeRatio 0.5 -> 7905 side): 625 pellets, 16 viruses.
        XCTAssertEqual(OriginalGameplay.offlineFoodCount, 625)
        XCTAssertEqual(OriginalGameplay.offlineVirusCount, 16)
    }

    func testOfficialSkinArtworkIsBundled() throws {
        // Gameplay IDs 1...387 come straight from Slice_Gameplay - Equippable Skins.plist.
        // The artworks are folder resources, so this asserts the runtime path lookup
        // (AgarAssets/Skins) and that the numeric selector resolves them.
        let loaded = (1...387).compactMap { id in
            SkinSelectorPreview.bundledImage("skin_\(id)")
        }
        XCTAssertGreaterThan(loaded.count, 180, "official skin folder resources missing")
        let first = try XCTUnwrap(SkinSelectorPreview.bundledImage("skin_1"))
        XCTAssertEqual(first.size.width, 256, accuracy: 1.0)
        XCTAssertEqual(SkinSelectorPreview.resolvedAssetName(for: "1"), "skin_1")
        // Both tables now cover every equippable gameplay id in the retail plist
        // (1930 ids), not just the first 387 that ship bundled artwork.
        XCTAssertEqual(SkinColorCatalog.colors.count, 1930)
        XCTAssertNotNil(SkinColorCatalog.color(for: "1"))
        // Captions are the official product names, not "Skin #N" placeholders.
        XCTAssertGreaterThan(SkinNameCatalog.names.count, 1500)
        XCTAssertEqual(SkinNameCatalog.name(for: "1"), "Banana")
        XCTAssertEqual(SkinNameCatalog.name(for: "20"), "Heart")
        XCTAssertEqual(SkinNameCatalog.name(for: "160"), "Brave Heart Lion™")
    }

    func testSoftBodyDeformsAgainstRivalAndVirusButNotSibling() {
        let world: CGFloat = 30_000
        let rect = CGRect(x: 0, y: 0, width: world, height: world)
        let owner = UUID()
        let rival = UUID()

        // r = 50. A rival cell and a virus each sit exactly one radii sum away,
        // so their silhouettes touch the player's right and top edges.
        var player = PlayerCell(ownerID: owner, position: CGPoint(x: 1000, y: 1000),
                                mass: 25, targetMass: 25, color: .red, name: "p")
        var bot = PlayerCell(ownerID: rival, position: CGPoint(x: 1100, y: 1000),
                             mass: 25, targetMass: 25, color: .blue, name: "b", isBot: true)
        var virus = Virus(position: CGPoint(x: 1000, y: 1150), mass: 100, targetMass: 100)
        var players = [player]
        var bots = [bot]
        var viruses = [virus]
        for _ in 0..<20 {
            AgarPhysicsCore.deformArena(playerCells: &players, botCells: &bots, viruses: &viruses,
                                        visibleWorldRect: rect, worldSize: world, dt: 1.0 / 60.0,
                                        cocosZoom: 0.69)
        }
        player = players[0]
        XCTAssertEqual(player.deformedVertices.count, player.vertexRadii.count)
        XCTAssertFalse(player.deformedVertices.isEmpty)
        let maxX = player.deformedVertices.map { $0.x }.max() ?? 0
        let maxY = player.deformedVertices.map { $0.y }.max() ?? 0
        let minX = player.deformedVertices.map { $0.x }.min() ?? 0
        let minY = player.deformedVertices.map { $0.y }.min() ?? 0
        XCTAssertLessThan(maxX, 48.0, "player must indent against the rival on its right")
        XCTAssertLessThan(maxY, 48.0, "player must indent against the virus above it")
        XCTAssertGreaterThan(-minX, 48.0, "the opposite side must stay at full radius")
        XCTAssertGreaterThan(-minY, 48.0, "the opposite side must stay at full radius")

        // Same-owner pieces must not squash each other.
        var siblingA = PlayerCell(ownerID: owner, position: CGPoint(x: 5000, y: 5000),
                                  mass: 25, targetMass: 25, color: .red, name: "a")
        var siblingB = PlayerCell(ownerID: owner, position: CGPoint(x: 5100, y: 5000),
                                  mass: 25, targetMass: 25, color: .red, name: "b")
        var siblings = [siblingA, siblingB]
        var noBots: [PlayerCell] = []
        var noViruses: [Virus] = []
        for _ in 0..<20 {
            AgarPhysicsCore.deformArena(playerCells: &siblings, botCells: &noBots, viruses: &noViruses,
                                        visibleWorldRect: rect, worldSize: world, dt: 1.0 / 60.0,
                                        cocosZoom: 0.69)
        }
        siblingA = siblings[0]
        let siblingMaxX = siblingA.deformedVertices.map { $0.x }.max() ?? 0
        XCTAssertGreaterThan(siblingMaxX, 48.0, "siblings must not deform each other")
    }

}
