import Foundation
import Metal
import MetalKit
import SwiftUI
import UIKit
import CoreText
import simd

// MARK: - POD Shader Structs (Must Match ArenaShaders.metal Layout)

private struct GridUniforms {
    var viewportSize: SIMD2<Float>
    var cameraPos: SIMD2<Float>
    var zoom: Float
    var cellSize: Float
    var gridGray: Float
    var lineWidthPx: Float
    var bgColor: SIMD4<Float>
}

private struct BoundaryUniforms {
    var viewportSize: SIMD2<Float>
    var cameraPos: SIMD2<Float>
    var arenaMin: SIMD2<Float>
    var arenaMax: SIMD2<Float>
    var zoom: Float
    var fadeWidth: Float
    var minAlpha: Float
    var borderLineWidth: Float
    var easePower: Float
    var blendMode: Int32
    var _pad: SIMD2<Float> = .zero
    var fillColor: SIMD4<Float>
    var lineColor: SIMD4<Float>
}

private struct SolidVertex {
    var pixelPos: SIMD2<Float>
    var color: SIMD4<Float>
}

private struct TexVertex {
    var pixelPos: SIMD2<Float>
    var texCoord: SIMD2<Float>
    var tint: SIMD4<Float>
}

// MARK: - Snapshot Passed Into MTKView

final class ArenaRenderBox {
    var worldSize: CGFloat = OriginalGameplay.arenaSideLengthCGFloat
    var cameraPos: CGPoint = .zero
    var zoom: CGFloat = 1.0
    /// `[BaseArenaView zoom]`: fixed soft-body ring resolution factor.
    var softBodyZoom: Float = 0.7
    /// Retail's arena `_zoom` (+0x0520) = `calculateZoom:cellAmount: *
    /// 1.52381`. This is what `calcCellVertexCount` multiplies the radius by, so it -
    /// not `zoom`, which is points-per-world-unit - drives every polygon count.
    var cellLodZoom: Float = 0.7
    var darkMode: Bool = false
    /// Overrides the wall clock for deterministic offline snapshots (parity tests set a
    /// fixed value; the live app leaves it nil and uses CACurrentMediaTime).
    var renderTime: Double? = nil
    var showGrid: Bool = true
    var showSkins: Bool = true
    var showMassText: Bool = true
    var showBoundaryOverlay: Bool = false
    var tokens: [Token] = []
    /// Gold star pickups (IngameTokensPeriodMultiplier).
    var starTokens: [StarToken] = []
    var foodManager: FoodManager?
    var massManager: EjectedMassManager?
    var viruses: [Virus] = []
    var playerCells: [PlayerCell] = []
    var botCells: [PlayerCell] = []
    var animatingEatenCells: [PlayerCell] = []
    var teammateOwnerID: UUID?
    var teammateOwnerIDs: Set<UUID> = []
    var localPlayerInParty: Bool = false
    var dualSkinSwapShowingSince: TimeInterval? = nil
    var dualSkinSwapShowingSinceByOwner: [UUID: TimeInterval] = [:]
    var ownerLevels: [UUID: Int] = [:]
    var consumeAnimations: [ConsumedPickupAnimation] = []
    var activeEmoteAsset: String? = nil
    var activeEmoteStartedAt: TimeInterval = 0
    var activeEmoteExpiresAt: TimeInterval = 0
}

// MARK: - Texture & Label Cache

private final class ArenaTextureCache {
    private let device: MTLDevice
    private var imageTextures: [String: MTLTexture] = [:]
    private var labelTextures: [LabelCacheKey: (texture: MTLTexture, size: CGSize, fontSize: CGFloat)] = [:]
    private var labelOrder: [LabelCacheKey] = []
    private var width30Cache: [String: Float] = [:]
    private lazy var font30: UIFont = {
        MyFont.requireCustomFont(named: "OpenSans-Bold", size: 30)
    }()
    private let maxLabelCache = 280

    func widthAt30pt(for text: String) -> Float {
        if let hit = width30Cache[text] { return hit }
        let w = Float((text as NSString).size(withAttributes: [.font: font30]).width)
        if width30Cache.count > 256 { width30Cache.removeAll(keepingCapacity: true) }
        width30Cache[text] = w
        return w
    }

    struct LabelCacheKey: Hashable {
        let text: String
        let bucketPx: Int
        let strokeKey: Int
        let strokeRGBA: UInt32
    }

    init(device: MTLDevice) {
        self.device = device
    }

    func texture(named name: String) -> MTLTexture? {
        if let hit = imageTextures[name] { return hit }
        let uiImage: UIImage? = {
            if let img = UIImage(named: name) { return img }
            if let entry = CCBIAtlasStore.shared.sprite(for: name) { return entry.image }
            return nil
        }()
        guard let img = uiImage, let tex = uploadImage(img) else { return nil }
        imageTextures[name] = tex
        return tex
    }

    /// Loads a sprite straight from the bundled AgarAssets folder so its alpha
    /// channel survives. Asset-catalog copies of a few event sprites are flattened
    /// onto white, which turned arena tokens into opaque white squares.
    func bundledSpriteTexture(named name: String) -> MTLTexture? {
        let key = "file:\(name)"
        if let hit = imageTextures[key] { return hit }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png",
                                        subdirectory: "AgarAssets/sprites"),
              let img = UIImage(contentsOfFile: url.path),
              let tex = uploadImage(img) else { return nil }
        imageTextures[key] = tex
        return tex
    }

    func skinTexture(name: String, isAlternate: Bool = false) -> MTLTexture? {
        let resolvedName = SkinSelectorPreview.resolvedAssetName(for: name)
        let key = "skin:\(resolvedName):\(isAlternate ? 1 : 0)"
        if let hit = imageTextures[key] { return hit }
        guard let img = SkinSelectorPreview.bundledImage(resolvedName) else {
            return nil
        }
        let sourceImg: UIImage = {
            if let cg = img.cgImage,
               (DualSkinCatalog.shared.isDual(name) || DualSkinCatalog.shared.isDual(resolvedName) || cg.width >= Int(CGFloat(cg.height) * 1.5)) {
                let halfW = cg.width / 2
                let cropRect = isAlternate
                    ? CGRect(x: halfW, y: 0, width: cg.width - halfW, height: cg.height)
                    : CGRect(x: 0, y: 0, width: halfW, height: cg.height)
                if let subCG = cg.cropping(to: cropRect) {
                    return UIImage(cgImage: subCG, scale: img.scale, orientation: img.imageOrientation)
                }
            }
            return img
        }()
        if let tex = uploadCircularSkinImage(sourceImg) {
            imageTextures[key] = tex
            return tex
        }
        return nil
    }

    private func rgbaKey(_ color: UIColor) -> UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let ri = UInt32(max(0, min(255, Int((r * 255).rounded()))))
        let gi = UInt32(max(0, min(255, Int((g * 255).rounded()))))
        let bi = UInt32(max(0, min(255, Int((b * 255).rounded()))))
        let ai = UInt32(max(0, min(255, Int((a * 255).rounded()))))
        return (ri << 24) | (gi << 16) | (bi << 8) | ai
    }

    func labelTexture(text: String, pixelHeight: CGFloat, strokeWidthPct: CGFloat = -6.7, strokeColor: UIColor = .black) -> (texture: MTLTexture, size: CGSize, fontSize: CGFloat)? {
        guard !text.isEmpty else { return nil }
        let quantized = max(12, min(140, Int((pixelHeight / 6.0).rounded() * 6.0)))
        let key = LabelCacheKey(text: text, bucketPx: quantized, strokeKey: Int((strokeWidthPct * 10).rounded()), strokeRGBA: rgbaKey(strokeColor))
        if let hit = labelTextures[key] {
            return hit
        }

        let fontSize = CGFloat(quantized)
        let uiFont = MyFont.requireCustomFont(named: "OpenSans-Bold", size: fontSize)

        let strokeAttrs: [NSAttributedString.Key: Any] = [
            .font: uiFont,
            .foregroundColor: UIColor.clear,
            .strokeColor: strokeColor,
            .strokeWidth: abs(strokeWidthPct) * 2.0
        ]
        let fillAttrs: [NSAttributedString.Key: Any] = [
            .font: uiFont,
            .foregroundColor: UIColor.white
        ]
        let strokeStr = NSAttributedString(string: text, attributes: strokeAttrs)
        let fillStr = NSAttributedString(string: text, attributes: fillAttrs)
        let bounds = strokeStr.boundingRect(with: CGSize(width: 1024, height: 256),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading],
                                            context: nil).integral
        let pad: CGFloat = ceil(fontSize * 0.22)
        let w = max(8, Int(bounds.width + pad * 2))
        let h = max(8, Int(bounds.height + pad * 2))
        let size = CGSize(width: w, height: h)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            ctx.cgContext.setLineJoin(.round)
            ctx.cgContext.setLineCap(.round)
            let drawRect = CGRect(x: pad - bounds.minX,
                                  y: pad - bounds.minY,
                                  width: bounds.width + 4,
                                  height: bounds.height + 4)
            strokeStr.draw(in: drawRect)
            fillStr.draw(in: drawRect)
        }
        guard let tex = uploadImage(rendered) else { return nil }

        if labelOrder.count >= maxLabelCache {
            let old = labelOrder.removeFirst()
            labelTextures.removeValue(forKey: old)
        }
        labelOrder.append(key)
        let res = (tex, size, fontSize)
        labelTextures[key] = res
        return res
    }

    private func uploadCircularSkinImage(_ image: UIImage) -> MTLTexture? {
        guard let cg = image.cgImage else { return nil }
        let side = min(max(cg.width, cg.height), 512)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        // Preserve native perimeter texels unclipped so MTLSamplerAddressMode.clampToEdge
        // stretches edge pixels cleanly on deforming/shrinking SoftBodyCellView skins.
        let unclipped = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return uploadImage(unclipped)
    }

    private func uploadImage(_ image: UIImage) -> MTLTexture? {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width
        let h = cg.height
        guard w > 0 && h > 0 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        let bytesPerRow = w * 4
        var raw = [UInt8](repeating: 0, count: bytesPerRow * h)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &raw,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: raw, bytesPerRow: bytesPerRow)
        return tex
    }
}

// MARK: - SwiftUI Wrapper & MTKView Coordinator

struct ArenaMetalView: UIViewRepresentable {
    let box: ArenaRenderBox

    func makeCoordinator() -> ArenaMetalCoordinator {
        ArenaMetalCoordinator(box: box)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        view.delegate = context.coordinator
        view.preferredFramesPerSecond = 120
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.isOpaque = true
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.box = box
    }
}

final class ArenaMetalCoordinator: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let gridPipeline: MTLRenderPipelineState
    private let boundaryAlphaPipeline: MTLRenderPipelineState
    private let boundaryMultiplyPipeline: MTLRenderPipelineState
    private let solidPipeline: MTLRenderPipelineState
    private let texPipeline: MTLRenderPipelineState
    private let texCache: ArenaTextureCache
    var box: ArenaRenderBox

    /// Agar.io food palette.  Tokens are flat coloured discs, matching the
    /// eight-colour pickup set used by the Cocos arena.
    static let tokenPalette: [SIMD4<Float>] = [
        SIMD4<Float>(1.00, 0.00, 0.00, 1.0),
        SIMD4<Float>(1.00, 0.50, 0.00, 1.0),
        SIMD4<Float>(1.00, 0.92, 0.00, 1.0),
        SIMD4<Float>(0.00, 0.85, 0.00, 1.0),
        SIMD4<Float>(0.00, 0.85, 0.90, 1.0),
        SIMD4<Float>(0.00, 0.31, 1.00, 1.0),
        SIMD4<Float>(0.55, 0.00, 1.00, 1.0),
        SIMD4<Float>(1.00, 0.00, 0.85, 1.0),
    ]

    private var solidBuf: [SolidVertex] = []
    private var trigCache: [Int: [(cos: Float, sin: Float)]] = [:]
    /// `-[BaseArenaView createCell:updateRate:]` (0x1003736c4): a new cell is
    /// invisible for two update ticks, snaps to 0.1 scale, then CCEaseBackOut
    /// scales it to 1.0 over 0.5 s.  Keyed by cell UUID so splits replay it.
    private var cellSpawnTimes: [UUID: CFTimeInterval] = [:]
    /// Current cell spawn scale applied by the deformed-fan helpers.
    private var fanScale: Float = 1.0

    // Triple-buffered per-frame vertex rings to prevent CPU/GPU races and per-frame allocation flicker
    private let maxFramesInFlight = 3
    private lazy var inFlightSemaphore = DispatchSemaphore(value: maxFramesInFlight)
    private var frameRingIndex: Int = 0
    private var solidRingBuffers: [MTLBuffer] = []
    private var solidRingCursors: [Int] = [0, 0, 0]
    private var texRingBuffers: [MTLBuffer] = []
    private var texRingCursors: [Int] = [0, 0, 0]

    private func ensureRingBuffer(buffers: inout [MTLBuffer], frameIdx: Int, used: Int, neededEnd: Int) -> MTLBuffer? {
        while buffers.count < maxFramesInFlight {
            guard let b = device.makeBuffer(length: 256 * 1024, options: .storageModeShared) else { return nil }
            buffers.append(b)
        }
        if neededEnd > buffers[frameIdx].length {
            let newCap = max(neededEnd, buffers[frameIdx].length * 2)
            guard let grown = device.makeBuffer(length: newCap, options: .storageModeShared) else { return nil }
            if used > 0 {
                memcpy(grown.contents(), buffers[frameIdx].contents(), used)
            }
            buffers[frameIdx] = grown
        }
        return buffers[frameIdx]
    }

    init(box: ArenaRenderBox) {
        self.box = box
        guard let dev = MTLCreateSystemDefaultDevice(),
              let cq = dev.makeCommandQueue(),
              let lib = dev.makeDefaultLibrary() else {
            fatalError("Metal device or default library unavailable")
        }
        self.device = dev
        self.commandQueue = cq
        self.texCache = ArenaTextureCache(device: dev)

        let fullV = lib.makeFunction(name: "fullscreen_vertex")
        let gridF = lib.makeFunction(name: "grid_fragment")
        let boundF = lib.makeFunction(name: "boundary_fragment")
        let solidV = lib.makeFunction(name: "cell_solid_vertex")
        let solidF = lib.makeFunction(name: "cell_solid_fragment")
        let texV = lib.makeFunction(name: "cell_tex_vertex")
        let texF = lib.makeFunction(name: "cell_tex_fragment")

        func makePSO(v: MTLFunction?, f: MTLFunction?, blend: (MTLBlendFactor, MTLBlendFactor)?, rgbBlend: (MTLBlendFactor, MTLBlendFactor)? = nil) -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = v
            desc.fragmentFunction = f
            let att = desc.colorAttachments[0]!
            att.pixelFormat = .bgra8Unorm
            if let blend = blend {
                att.isBlendingEnabled = true
                att.sourceRGBBlendFactor = rgbBlend?.0 ?? blend.0
                att.destinationRGBBlendFactor = rgbBlend?.1 ?? blend.1
                att.rgbBlendOperation = .add
                att.sourceAlphaBlendFactor = blend.0
                att.destinationAlphaBlendFactor = blend.1
                att.alphaBlendOperation = .add
            }
            return try! dev.makeRenderPipelineState(descriptor: desc)
        }

        self.gridPipeline = makePSO(v: fullV, f: gridF, blend: nil)
        self.boundaryAlphaPipeline = makePSO(v: fullV, f: boundF, blend: (.sourceAlpha, .oneMinusSourceAlpha))
        self.boundaryMultiplyPipeline = makePSO(v: fullV, f: boundF, blend: (.one, .zero), rgbBlend: (.destinationColor, .zero))
        self.solidPipeline = makePSO(v: solidV, f: solidF, blend: (.sourceAlpha, .oneMinusSourceAlpha))
        self.texPipeline = makePSO(v: texV, f: texF, blend: (.one, .oneMinusSourceAlpha))

        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func trigRing(count: Int) -> [(cos: Float, sin: Float)] {
        let n = max(8, count)
        if let hit = trigCache[n] { return hit }
        var arr: [(Float, Float)] = []
        arr.reserveCapacity(n)
        let step = Float(2.0 * Double.pi) / Float(n)
        for i in 0..<n {
            let a = Float(i) * step
            arr.append((cosf(a), sinf(a)))
        }
        trigCache[n] = arr
        return arr
    }

    private func rgba(_ color: Color, alphaMultiplier: Float = 1.0) -> SIMD4<Float> {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return SIMD4<Float>(Float(r), Float(g), Float(b), Float(a) * alphaMultiplier)
        }
        return SIMD4<Float>(0.5, 0.5, 0.5, alphaMultiplier)
    }

    private func appendDiskFan(cx: Float, cy: Float, radius: Float, count: Int, color: SIMD4<Float>) {
        let ring = trigRing(count: count)
        let center = SolidVertex(pixelPos: SIMD2<Float>(cx, cy), color: color)
        for i in 0..<ring.count {
            let next = (i + 1) % ring.count
            let p1 = SIMD2<Float>(cx + ring[i].cos * radius, cy + ring[i].sin * radius)
            let p2 = SIMD2<Float>(cx + ring[next].cos * radius, cy + ring[next].sin * radius)
            solidBuf.append(center)
            solidBuf.append(SolidVertex(pixelPos: p1, color: color))
            solidBuf.append(SolidVertex(pixelPos: p2, color: color))
        }
    }

    /// Five-point star fan used by the retail gold arena pickup. Ten alternating
    /// outer/inner vertices around the centre; `rotation` is radians.
    private func appendStar(cx: Float, cy: Float, radius: Float, rotation: Float, color: SIMD4<Float>) {
        let center = SolidVertex(pixelPos: SIMD2<Float>(cx, cy), color: color)
        var pts = [SIMD2<Float>](repeating: .zero, count: 10)
        for i in 0..<10 {
            // Outer vertex on even indices, inner on odd. The inner radius is the
            // golden-ratio complement of the outer one, which is what gives the star
            // its sharp points without a separate texture.
            let r = (i & 1) == 0 ? radius : radius * 0.42
            let a = rotation + Float(i) * (2.0 * Float.pi / 10.0) - Float.pi / 2.0
            pts[i] = SIMD2<Float>(cx + r * cosf(a), cy + r * sinf(a))
        }
        for i in 0..<10 {
            let next = (i + 1) % 10
            solidBuf.append(center)
            solidBuf.append(SolidVertex(pixelPos: pts[i], color: color))
            solidBuf.append(SolidVertex(pixelPos: pts[next], color: color))
        }
    }

    private func appendDeformedFan(cx: Float, cy: Float, verts: [CGPoint], zoomPx: Float, radiusOffsetWorld: Float, isVirus: Bool, virusSpikeDeltaWorld: Float, color: SIMD4<Float>) {
        let n = verts.count
        guard n >= 6 else { return }
        let center = SolidVertex(pixelPos: SIMD2<Float>(cx, cy), color: color)
        var pts = [SIMD2<Float>](repeating: .zero, count: n)
        for i in 0..<n {
            let v = verts[i]
            let vx = Float(v.x)
            let vy = Float(v.y)
            let len = max(0.0001, hypotf(vx, vy))
            let spike = (isVirus && (i & 1) == 0) ? virusSpikeDeltaWorld : 0.0
            let totalOffset = (radiusOffsetWorld + spike) * zoomPx
            pts[i] = SIMD2<Float>(cx + vx * zoomPx * fanScale + (vx / len) * totalOffset * fanScale,
                                  cy + vy * zoomPx * fanScale + (vy / len) * totalOffset * fanScale)
        }
        for i in 0..<n {
            let next = (i + 1) % n
            solidBuf.append(center)
            solidBuf.append(SolidVertex(pixelPos: pts[i], color: color))
            solidBuf.append(SolidVertex(pixelPos: pts[next], color: color))
        }
    }

    /// Body pass vertices: each radius pulled toward its neighbours. The contour keeps
    /// the full soft-body wobble while the fill lags it, so the rim width breathes from
    /// frame to frame instead of being a rigid constant-width band.
    private func smoothedBodyVerts(_ verts: [CGPoint], factor: CGFloat) -> [CGPoint] {
        let n = verts.count
        guard n >= 6 else { return verts }
        var out = verts
        for i in 0..<n {
            let p = verts[(i - 1 + n) % n]
            let c = verts[i]
            let q = verts[(i + 1) % n]
            let sm = CGPoint(x: (p.x + c.x * 2 + q.x) / 4, y: (p.y + c.y * 2 + q.y) / 4)
            out[i] = CGPoint(x: sm.x * factor, y: sm.y * factor)
        }
        return out
    }

    private func appendScaledFan(cx: Float, cy: Float, verts: [CGPoint], zoomPx: Float, scale: Float, color: SIMD4<Float>) {
        let n = verts.count
        guard n >= 6 else { return }
        let center = SolidVertex(pixelPos: SIMD2<Float>(cx, cy), color: color)
        var pts = [SIMD2<Float>](repeating: .zero, count: n)
        for i in 0..<n {
            pts[i] = SIMD2<Float>(cx + Float(verts[i].x) * scale * zoomPx * fanScale,
                                  cy + Float(verts[i].y) * scale * zoomPx * fanScale)
        }
        for i in 0..<n {
            let next = (i + 1) % n
            solidBuf.append(center)
            solidBuf.append(SolidVertex(pixelPos: pts[i], color: color))
            solidBuf.append(SolidVertex(pixelPos: pts[next], color: color))
        }
    }

    /// drawFillingWithVertices on a virus: the spiked vertices are scaled uniformly by
    /// (r - 10) / r after calculateVirusEdgeRadiusDelta has been applied.
    private func appendScaledVirusFan(cx: Float, cy: Float, verts: [CGPoint], zoomPx: Float, scale: Float, spikeDeltaWorld: Float, color: SIMD4<Float>) {
        let n = verts.count
        guard n >= 6 else { return }
        let center = SolidVertex(pixelPos: SIMD2<Float>(cx, cy), color: color)
        var pts = [SIMD2<Float>](repeating: .zero, count: n)
        for i in 0..<n {
            let v = verts[i]
            let vx = Float(v.x)
            let vy = Float(v.y)
            let len = max(0.0001, hypotf(vx, vy))
            let spike = (i & 1) == 0 ? spikeDeltaWorld : 0.0
            let rr = (len + spike) * scale * zoomPx * fanScale
            pts[i] = SIMD2<Float>(cx + (vx / len) * rr, cy + (vy / len) * rr)
        }
        for i in 0..<n {
            let next = (i + 1) % n
            solidBuf.append(center)
            solidBuf.append(SolidVertex(pixelPos: pts[i], color: color))
            solidBuf.append(SolidVertex(pixelPos: pts[next], color: color))
        }
    }

    private func appendVirusFan(cx: Float, cy: Float, radiusWorld: Float, zoomPx: Float, pointCount: Int, radiusOffsetWorld: Float, spikeDeltaWorld: Float, color: SIMD4<Float>) {
        let count = max(12, pointCount & ~1)
        let ring = trigRing(count: count)
        let center = SolidVertex(pixelPos: SIMD2<Float>(cx, cy), color: color)
        var pts = [SIMD2<Float>](repeating: .zero, count: count)
        for i in 0..<count {
            let spike = (i & 1) == 0 ? spikeDeltaWorld : 0.0
            let rPx = max(1.0, (radiusWorld + radiusOffsetWorld + spike) * zoomPx * fanScale)
            pts[i] = SIMD2<Float>(cx + ring[i].cos * rPx, cy + ring[i].sin * rPx)
        }
        for i in 0..<count {
            let next = (i + 1) % count
            solidBuf.append(center)
            solidBuf.append(SolidVertex(pixelPos: pts[i], color: color))
            solidBuf.append(SolidVertex(pixelPos: pts[next], color: color))
        }
    }

    private func flushSolid(enc: MTLRenderCommandEncoder, viewportSize: SIMD2<Float>) {
        guard !solidBuf.isEmpty else { return }
        var vp = viewportSize
        enc.setRenderPipelineState(solidPipeline)
        let byteLen = solidBuf.count * MemoryLayout<SolidVertex>.stride
        enc.setVertexBytes(&vp, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        if byteLen <= 4096 {
            enc.setVertexBytes(solidBuf, length: byteLen, index: 0)
        } else {
            let alignedOffset = (solidRingCursors[frameRingIndex] + 15) & ~15
            let neededEnd = alignedOffset + byteLen
            if let buf = ensureRingBuffer(buffers: &solidRingBuffers, frameIdx: frameRingIndex, used: solidRingCursors[frameRingIndex], neededEnd: neededEnd) {
                solidBuf.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        memcpy(buf.contents().advanced(by: alignedOffset), base, byteLen)
                    }
                }
                solidRingCursors[frameRingIndex] = neededEnd
                enc.setVertexBuffer(buf, offset: alignedOffset, index: 0)
            } else {
                solidBuf.removeAll(keepingCapacity: true)
                return
            }
        }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: solidBuf.count)
        solidBuf.removeAll(keepingCapacity: true)
    }

    private func drawTexturedFan(enc: MTLRenderCommandEncoder, texture: MTLTexture, cx: Float, cy: Float, verts: [CGPoint], zoomPx: Float, radiusOffsetWorld: Float, fallbackRadiusPx: Float, baseRadiusWorld: Float, vertexScale: Float = 1.0, alpha: Float, viewportSize: SIMD2<Float>) {
        var tv: [TexVertex] = []
        let tint = SIMD4<Float>(alpha, alpha, alpha, alpha) // premultiplied alpha
        if verts.count >= 8 && baseRadiusWorld > 1 {
            let n = verts.count
            tv.reserveCapacity(n * 3)
            let center = TexVertex(pixelPos: SIMD2<Float>(cx, cy), texCoord: SIMD2<Float>(0.5, 0.5), tint: tint)
            var pxPts = [SIMD2<Float>](repeating: .zero, count: n)
            var uvs = [SIMD2<Float>](repeating: .zero, count: n)
            // Mirrors SoftBodyCellView::calcTexCoordsInto:vertexArray: (0x1003a5354):
            // texCoord = vertex / (2 * radius) + 0.5.  The old (5/r + 1) factor sampled
            // outside the skin and relied on clampToEdge, visibly stretching every skin.
            let uvScale = 1.0 / max(0.0001, baseRadiusWorld)
            for i in 0..<n {
                let v = verts[i]
                let vx = Float(v.x)
                let vy = Float(v.y)
                let len = max(0.0001, hypotf(vx, vy))
                let rr = (radiusOffsetWorld + len) * vertexScale
                pxPts[i] = SIMD2<Float>(cx + (vx / len) * rr * zoomPx,
                                        cy + (vy / len) * rr * zoomPx)
                uvs[i] = SIMD2<Float>(0.5 + 0.5 * (vx * uvScale), 0.5 + 0.5 * (vy * uvScale))
            }
            for i in 0..<n {
                let next = (i + 1) % n
                tv.append(center)
                tv.append(TexVertex(pixelPos: pxPts[i], texCoord: uvs[i], tint: tint))
                tv.append(TexVertex(pixelPos: pxPts[next], texCoord: uvs[next], tint: tint))
            }
        } else {
            let ring = trigRing(count: 32)
            tv.reserveCapacity(ring.count * 3)
            let center = TexVertex(pixelPos: SIMD2<Float>(cx, cy), texCoord: SIMD2<Float>(0.5, 0.5), tint: tint)
            for i in 0..<ring.count {
                let next = (i + 1) % ring.count
                let c1 = ring[i]; let c2 = ring[next]
                tv.append(center)
                tv.append(TexVertex(pixelPos: SIMD2<Float>(cx + c1.cos * fallbackRadiusPx * vertexScale, cy + c1.sin * fallbackRadiusPx * vertexScale),
                                    texCoord: SIMD2<Float>(0.5 + 0.5 * c1.cos, 0.5 + 0.5 * c1.sin), tint: tint))
                tv.append(TexVertex(pixelPos: SIMD2<Float>(cx + c2.cos * fallbackRadiusPx * vertexScale, cy + c2.sin * fallbackRadiusPx * vertexScale),
                                    texCoord: SIMD2<Float>(0.5 + 0.5 * c2.cos, 0.5 + 0.5 * c2.sin), tint: tint))
            }
        }
        drawTexVertices(enc: enc, verts: tv, texture: texture, viewportSize: viewportSize)
    }

    private func drawQuad(enc: MTLRenderCommandEncoder, texture: MTLTexture, centerX: Float, centerY: Float, width: Float, height: Float, alpha: Float, viewportSize: SIMD2<Float>) {
        let hw = width * 0.5
        let hh = height * 0.5
        let t = SIMD4<Float>(alpha, alpha, alpha, alpha)
        let verts: [TexVertex] = [
            TexVertex(pixelPos: SIMD2<Float>(centerX - hw, centerY - hh), texCoord: SIMD2<Float>(0, 0), tint: t),
            TexVertex(pixelPos: SIMD2<Float>(centerX + hw, centerY - hh), texCoord: SIMD2<Float>(1, 0), tint: t),
            TexVertex(pixelPos: SIMD2<Float>(centerX - hw, centerY + hh), texCoord: SIMD2<Float>(0, 1), tint: t),
            TexVertex(pixelPos: SIMD2<Float>(centerX + hw, centerY - hh), texCoord: SIMD2<Float>(1, 0), tint: t),
            TexVertex(pixelPos: SIMD2<Float>(centerX + hw, centerY + hh), texCoord: SIMD2<Float>(1, 1), tint: t),
            TexVertex(pixelPos: SIMD2<Float>(centerX - hw, centerY + hh), texCoord: SIMD2<Float>(0, 1), tint: t)
        ]
        drawTexVertices(enc: enc, verts: verts, texture: texture, viewportSize: viewportSize)
    }

    private func drawTexVertices(enc: MTLRenderCommandEncoder, verts: [TexVertex], texture: MTLTexture, viewportSize: SIMD2<Float>) {
        guard !verts.isEmpty else { return }
        var vp = viewportSize
        enc.setRenderPipelineState(texPipeline)
        let byteLen = verts.count * MemoryLayout<TexVertex>.stride
        enc.setVertexBytes(&vp, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        if byteLen <= 4096 {
            enc.setVertexBytes(verts, length: byteLen, index: 0)
        } else {
            let alignedOffset = (texRingCursors[frameRingIndex] + 15) & ~15
            let neededEnd = alignedOffset + byteLen
            if let buf = ensureRingBuffer(buffers: &texRingBuffers, frameIdx: frameRingIndex, used: texRingCursors[frameRingIndex], neededEnd: neededEnd) {
                verts.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        memcpy(buf.contents().advanced(by: alignedOffset), base, byteLen)
                    }
                }
                texRingCursors[frameRingIndex] = neededEnd
                enc.setVertexBuffer(buf, offset: alignedOffset, index: 0)
            } else {
                return
            }
        }
        enc.setFragmentTexture(texture, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: verts.count)
    }

    /// CCEaseBackOut with the Cocos2d-x default 1.70158 overshoot.
    @inline(__always)
    private func backOut(_ t: Float) -> Float {
        let s: Float = 1.70158
        let u = t - 1.0
        return 1.0 + (s + 1.0) * u * u * u + s * u * u
    }

    private func spawnScale(id: UUID, now: CFTimeInterval) -> Float {
        guard let start = cellSpawnTimes[id] else { return 1.0 }
        let age = now - start
        // CCDelayTime(2 * updateRate) at the 60 Hz arena tick.
        let delay = 2.0 / 60.0
        guard age >= delay else { return 0.0 }
        let t = Float(min(1.0, max(0.0, (age - delay) / 0.5)))
        // BaseArenaView makeCellWithCellState: CCScaleTo(0.001, 0.001) -> CCShow ->
        // CCEaseBackOut(CCScaleTo(0.5, 1.0)); the cell is effectively a point on show.
        return 0.001 + 0.999 * backOut(t)
    }

    func draw(in view: MTKView) {
        inFlightSemaphore.wait()
        guard let drawable = view.currentDrawable,
              let passDesc = view.currentRenderPassDescriptor,
              let cmdBuf = commandQueue.makeCommandBuffer() else {
            inFlightSemaphore.signal()
            return
        }
        let sem = inFlightSemaphore
        cmdBuf.addCompletedHandler { _ in sem.signal() }
        frameRingIndex = (frameRingIndex + 1) % maxFramesInFlight
        solidRingCursors[frameRingIndex] = 0
        texRingCursors[frameRingIndex] = 0
        guard renderFrame(
            passDesc: passDesc,
            drawableSize: view.drawableSize,
            boundsSize: view.bounds.size,
            contentScale: view.contentScaleFactor,
            commandBuffer: cmdBuf
        ) else {
            cmdBuf.commit()
            return
        }
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    func renderOffscreenSnapshot(size: CGSize, scale: CGFloat = 2.0) -> UIImage? {
        let w = max(1, Int((size.width * scale).rounded()))
        let h = max(1, Int((size.height * scale).rounded()))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        #if targetEnvironment(simulator)
        desc.storageMode = .shared
        #endif
        guard let tex = device.makeTexture(descriptor: desc),
              let cmdBuf = commandQueue.makeCommandBuffer() else {
            return nil
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)

        solidRingCursors[frameRingIndex] = 0
        texRingCursors[frameRingIndex] = 0
        guard renderFrame(
            passDesc: pass,
            drawableSize: CGSize(width: w, height: h),
            boundsSize: size,
            contentScale: scale,
            commandBuffer: cmdBuf
        ) else {
            return nil
        }
        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()

        let bpr = w * 4
        var bytes = [UInt8](repeating: 0, count: bpr * h)
        tex.getBytes(&bytes, bytesPerRow: bpr, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        // Swap BGRA -> RGBA for CGImage creation
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let b = bytes[i]
            bytes[i] = bytes[i + 2]
            bytes[i + 2] = b
            bytes[i + 3] = 255
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(
                  width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr,
                  space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else {
            return nil
        }
        return UIImage(cgImage: cg, scale: scale, orientation: .up)
    }

    @discardableResult
    private func renderFrame(
        passDesc: MTLRenderPassDescriptor,
        drawableSize: CGSize,
        boundsSize: CGSize,
        contentScale: CGFloat,
        commandBuffer cmdBuf: MTLCommandBuffer
    ) -> Bool {
        guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else {
            return false
        }

        let drawW = Float(drawableSize.width)
        let drawH = Float(drawableSize.height)
        guard drawW > 0 && drawH > 0 else {
            enc.endEncoding(); cmdBuf.commit(); return false
        }
        let scale = max(Float(1.0), Float(contentScale))
        let ptZoom = Float(max(0.01, box.zoom))
        let zoomPx = ptZoom * scale
        let camX = Float(box.cameraPos.x)
        let camY = Float(box.cameraPos.y)
        let vpPx = SIMD2<Float>(drawW, drawH)

        let screenOffX = -camX * zoomPx + drawW * 0.5
        let screenOffY = -camY * zoomPx + drawH * 0.5
        let worldVisible = CGRect(
            x: Double(-screenOffX / zoomPx) - 180.0,
            y: Double(-screenOffY / zoomPx) - 180.0,
            width: Double(drawW / zoomPx) + 360.0,
            height: Double(drawH / zoomPx) + 360.0
        )

        // 1. Background + Infinite 50u Grid (`OptimizedArenaBackground::draw` 0x10030e108)
        let uiScale = Float(OriginalGameplay.arenaScreenScale(for: boundsSize))
        let cocosZoom = ptZoom / uiScale
        let intensity = min(Float(0.85), max(Float(0.10), (50.0 * 50.0 * cocosZoom * cocosZoom) / 5000.0 + 0.10))
        let gridGray = box.darkMode ? intensity : (1.0 - intensity)
        let bgCol = box.darkMode ? SIMD4<Float>(0, 0, 0, 1) : SIMD4<Float>(1, 1, 1, 1)
        var gridU = GridUniforms(
            viewportSize: vpPx,
            cameraPos: SIMD2<Float>(camX, camY),
            zoom: zoomPx,
            cellSize: 50.0,
            gridGray: box.showGrid ? gridGray : (box.darkMode ? 0.0 : 1.0),
            lineWidthPx: box.darkMode ? max(2.0, scale * 1.1) : max(1.0, scale * 0.65),
            bgColor: bgCol
        )
        var vpCopy = vpPx
        enc.setRenderPipelineState(gridPipeline)
        enc.setVertexBytes(&vpCopy, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        enc.setFragmentBytes(&gridU, length: MemoryLayout<GridUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        // 2. ArenaBoundaryShaderEffect (only enabled in modes where GameConfiguration defines it)
        if box.showBoundaryOverlay {
            var boundU = BoundaryUniforms(
                viewportSize: vpPx,
                cameraPos: SIMD2<Float>(camX, camY),
                arenaMin: SIMD2<Float>(0, 0),
                arenaMax: SIMD2<Float>(Float(box.worldSize), Float(box.worldSize)),
                zoom: zoomPx,
                fadeWidth: 2.0 * Float(boundsSize.width) / max(0.01, ptZoom),
                minAlpha: 0.35,
                borderLineWidth: 5.0,
                easePower: 0.75,
                blendMode: box.darkMode ? 0 : 1,
                fillColor: box.darkMode
                    ? SIMD4<Float>(180.0 / 255.0, 180.0 / 255.0, 180.0 / 255.0, 0.863)
                    : SIMD4<Float>(90.0 / 255.0, 90.0 / 255.0, 90.0 / 255.0, 1.0),
                lineColor: SIMD4<Float>(208.0 / 255.0, 40.0 / 255.0, 60.0 / 255.0, 1.0)
            )
            enc.setRenderPipelineState(box.darkMode ? boundaryAlphaPipeline : boundaryMultiplyPipeline)
            enc.setVertexBytes(&vpCopy, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            enc.setFragmentBytes(&boundU, length: MemoryLayout<BoundaryUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        // 3. Food Pellets (10-gon vertex fan per FoodCellView, 1 batched draw, zero modulo-skip flicker)
        let foodPxR = max(0.75 * scale, Float(Food.radius) * zoomPx)
        let foodSegs = foodPxR < 4.0 ? 8 : 10
        let paletteSIMD: [SIMD4<Float>] = Food.palette.map { rgba($0) }
        box.foodManager?.forEachVisibleFood(in: worldVisible, limit: 5000, everyNth: 1) { f in
            let sx = Float(f.position.x) * zoomPx + screenOffX
            let sy = Float(f.position.y) * zoomPx + screenOffY
            let col = f.colorIndex < paletteSIMD.count ? paletteSIMD[f.colorIndex] : SIMD4<Float>(1, 0, 0, 1)
            appendDiskFan(cx: sx, cy: sy, radius: foodPxR, count: foodSegs, color: col)
        }

        // 4. Consumed Pickup Slide Animations + Sorted Drawables by (int)radius z-order (`BaseArenaView::createCell` 0x1003736c4)
        let shotR = Float(OriginalGameplay.shotMassBaseRadiusCGFloat)
        for anim in box.consumeAnimations {
            let sx = Float(anim.position.x) * zoomPx + screenOffX
            let sy = Float(anim.position.y) * zoomPx + screenOffY
            let a = Float(anim.alpha)
            let sc = Float(anim.scale)
            switch anim.kind {
            case .food(let idx):
                let r = Float(Food.radius) * sc * zoomPx
                if r >= 0.6 && idx >= 0 && idx < paletteSIMD.count {
                    var c = paletteSIMD[idx]; c.w *= a
                    appendDiskFan(cx: sx, cy: sy, radius: r, count: 8, color: c)
                }
            case .ejected(let sid):
                if let st = box.massManager?.renderStyle(for: sid) {
                    let ro = (shotR + 5.0) * sc * zoomPx
                    let ri = max(1.0, (shotR * (shotR - 5.0) / (shotR + 5.0)) * sc * zoomPx)
                    let segs = max(7, min(1000, Int(floor(max(1, shotR * box.cellLodZoom)))))
                    appendDiskFan(cx: sx, cy: sy, radius: ro, count: segs, color: rgba(st.borderColor, alphaMultiplier: a))
                    appendDiskFan(cx: sx, cy: sy, radius: ri, count: segs, color: rgba(st.color, alphaMultiplier: a))
                }
            case .token:
                break
            }
        }
        flushSolid(enc: enc, viewportSize: vpPx)

        // 5. All Arena Entities Sorted by zOrder = Int(stateRadius) (Tokens, EjectedMass, Cells, Viruses)
        // `-[AgarCell update:]` (0x10014dd18) reorders the view by
        // `isSoloLevelCell ? soloLevel : (int)self->_radius._value`, and `_radius` is the
        // *interpolated* radius filled by `handleGameArenaCellStateUpdate` - i.e. the visual
        // radius, not the physical one. Using cachedSolidRadius here ordered cells by the mass
        // radius while retail orders them by the smoothed one, so overlap order differed every
        // time a cell was growing or shrinking.
        enum RenderEntity {
            case token(Token)
            case star(StarToken)
            case ejected(EjectedMass, style: EjectedMassStyle)
            case cell(PlayerCell, isLocal: Bool)
            case virus(Virus)
            var zOrder: Int {
                switch self {
                case .token: return 20
                case .star: return 19
                case .ejected: return Int(OriginalGameplay.shotMassBaseRadiusCGFloat)
                case .cell(let c, _): return Int(c.cachedVisualRadius)
                case .virus(let v): return Int(v.radius)
                }
            }
            var tieOrder: Int {
                switch self {
                case .token: return 0
                case .star: return 0
                case .ejected(let m, _): return m.zIndex
                case .cell(let c, _): return Int(c.mass * 100)
                case .virus: return 10000
                }
            }
        }

        let nowTS = box.renderTime ?? CACurrentMediaTime()
        let rOutShot = (shotR + 5.0) * zoomPx
        let rInShot = max(1.0, (shotR * (shotR - 5.0) / (shotR + 5.0)) * zoomPx)
        let segsShot = max(7, min(1000, Int(floor(max(1, shotR * box.cellLodZoom)))))

        var drawables: [RenderEntity] = []
        drawables.reserveCapacity(box.tokens.count + box.playerCells.count + box.botCells.count + box.animatingEatenCells.count + box.viruses.count + 64)
        let myOwner = box.playerCells.first?.ownerID

        for tok in box.tokens where worldVisible.contains(tok.position) {
            drawables.append(.token(tok))
        }
        for star in box.starTokens where worldVisible.contains(star.position) {
            drawables.append(.star(star))
        }
        if let mm = box.massManager {
            mm.forEachVisibleMass(in: worldVisible) { m in
                if let st = mm.renderStyle(for: m.styleID) {
                    drawables.append(.ejected(m, style: st))
                }
            }
        }
        for c in box.animatingEatenCells {
            let r = c.cachedVisualRadius
            if worldVisible.intersects(CGRect(x: c.position.x - r, y: c.position.y - r, width: r * 2, height: r * 2)) {
                drawables.append(.cell(c, isLocal: c.ownerID == myOwner))
            }
        }
        for c in box.botCells {
            let r = c.cachedVisualRadius
            if worldVisible.intersects(CGRect(x: c.position.x - r, y: c.position.y - r, width: r * 2, height: r * 2)) {
                drawables.append(.cell(c, isLocal: false))
            }
        }
        for c in box.playerCells {
            let r = c.cachedVisualRadius
            if worldVisible.intersects(CGRect(x: c.position.x - r, y: c.position.y - r, width: r * 2, height: r * 2)) {
                drawables.append(.cell(c, isLocal: true))
            }
        }
        for v in box.viruses {
            let r = v.radius + 12
            if worldVisible.intersects(CGRect(x: v.position.x - r, y: v.position.y - r, width: r * 2, height: r * 2)) {
                drawables.append(.virus(v))
            }
        }
        drawables.sort {
            if $0.zOrder != $1.zOrder { return $0.zOrder < $1.zOrder }
            return $0.tieOrder < $1.tieOrder
        }

        let borderColVirus = SIMD4<Float>(0.0, 0.9, 0.0, 1.0)
        let fillColVirus = SIMD4<Float>(0.0, 1.0, 0.0, 1.0)
        // Default Settings - Party Mode: outer 0xFFC300, inner 0xF9F92F.
        let partyRingCol = SIMD4<Float>(1.0, 0xC3 / 255.0, 0.0, 1.0)
        let partyInnerCol = SIMD4<Float>(0xF9 / 255.0, 0xF9 / 255.0, 0x2F / 255.0, 1.0)

        for item in drawables {
            fanScale = 1.0
            switch item {
            case .star(let star):
                // Retail arena pickup: a gold five-point star. `_starColor` is a plain
                // UIColor on the pickup view, so retail paints the star flat with a
                // slightly darker outline pass rather than a textured sprite. This was a
                // brown coconut with three eyes - a home-grown shape with no retail
                // equivalent anywhere in the binary, the CCBI set, or the atlases.
                let stx = Float(star.position.x) * zoomPx + screenOffX
                let sty = Float(star.position.y) * zoomPx + screenOffY
                let sr = Float(star.radius) * zoomPx
                // Gold with a darker rim reads as the same star at both ends of the LOD.
                // No rotation: retail's pickup is a stationary view, and the spin made
                // the stars read as a HUD decoration rather than arena food.
                let gold = SIMD4<Float>(1.0, 0.80, 0.10, 1.0)
                let rim = SIMD4<Float>(0.72, 0.52, 0.02, 1.0)
                appendStar(cx: stx, cy: sty, radius: sr * 1.12, rotation: 0, color: rim)
                appendStar(cx: stx, cy: sty, radius: sr, rotation: 0, color: gold)

            case .token(let tok):
                // Food pellets in the client are flat palette-coloured discs at
                // foodBaseRadius (10 world units).  The snowflake artwork belongs to
                // the HUD currency counter, not to arena food.
                let sx = Float(tok.position.x) * zoomPx + screenOffX
                let sy = Float(tok.position.y) * zoomPx + screenOffY
                let idx = Int(tok.id.uuidString.prefix(8), radix: 16) ?? 0
                let palette = Self.tokenPalette
                // Retail's LOD applies to pellets too: `calcCellVertexCount`
                // (0x1003a590c) truncates `radius * zoom` to the segment count and floors
                // it at the small-radius minimum, so a pellet visibly drops sides as the
                // camera zooms out and gains them as it closes in. It was pinned at a
                // flat 8 here, so pellets never changed shape with zoom at all. Same
                // formula the ejected-mass and cell paths already use.
                let pelletSegs = max(7, min(1000, Int(floor(max(1, Float(tok.radius) * box.cellLodZoom)))))
                appendDiskFan(cx: sx, cy: sy,
                              radius: Float(tok.radius) * zoomPx,
                              count: pelletSegs,
                              color: palette[abs(idx) % palette.count])

            case .ejected(let m, let st):
                let sx = Float(m.renderPosition.x) * zoomPx + screenOffX
                let sy = Float(m.renderPosition.y) * zoomPx + screenOffY
                appendDiskFan(cx: sx, cy: sy, radius: rOutShot, count: segsShot, color: rgba(st.borderColor))
                appendDiskFan(cx: sx, cy: sy, radius: rInShot, count: segsShot, color: rgba(st.color))

            case .virus(let v):
                let sx = Float(v.position.x) * zoomPx + screenOffX
                let sy = Float(v.position.y) * zoomPx + screenOffY
                let rW = Float(v.radius)
                // SoftBodyCellView::calculateVirusEdgeRadiusDelta (0x1003a49fc):
                // `delta = radius * virusEdgeRadiusMultiplier + 5` in WORLD units, with
                // `virusEdgeRadiusMultiplier` = 0.02 (GameConfiguration.json). That
                // delta is the spike height: alternating vertices of the soft-body
                // polygon are pushed out by it, which is what gives the virus its
                // crenellated silhouette. It was hardcoded as `rW * 0.09` here - a bare
                // multiplier with no constant - so the spikes were 1.3x retail's height
                // on a small virus and 3.6x on a 1000-unit one (90 vs 25).
                let spikeDelta = rW * 0.02 + 5.0
                // The darker rim around the virus body. It is
                // `calculateVirusEdgeRadiusDelta`'s own value - `radius *
                // virusEdgeRadiusMultiplier + 5` in world units - so the rim grows
                // with the virus exactly as retail's does. Setting it to 0 (which a
                // previous pass did, reading the party-only ring as the whole story)
                // removed the darker border entirely and left a flat green disc.
                // Retail virus geometry, read off the call chain:
                //   drawCustom (0x1003a4654)
                //     -> calculateVirusEdgeRadiusDelta (0x1003a49fc): delta = radius * mult + 5,
                //        stored in `_currentVirusEdgeRadiusDelta` (+0x04d0)
                //     -> calcVerticesInto: (0x1003a4900): outVertex[i] = unitVertex[i] *
                //        (radius[i] + (i even && virusFlag ? delta : 0))
                //        -- so the spike height is delta on EVEN vertices only, which is
                //        what `appendDeformedFan`'s `virusSpikeDeltaWorld` already does
                //     -> drawSoftBodyCellWithVertices:scale: (0x1003a4e70): radius 100 > 18,
                //        so it tail-calls drawOutlineWithVertices:scale: (0x1003a5064)
                //     -> drawOutlineWithVertices flat branch (0x1003a5200): ONE pass at
                //        the full radius with every `_color4b` channel x 0.9
                // drawFillingWithVertices is NOT called - it is `_isVeteranLocked`-only -
                // so there is no inset core under the spikes either. The port drew three
                // discs (offset contour, body, inset core); the inset core is deleted
                // outright and the contour keeps a zero uniform offset, so the silhouette
                // is the spiked polygon itself rather than a uniformly fatter copy.
                let borderOff: Float = 0.0
                let bodyOff: Float = 0.0
                if v.deformedVertices.count >= 8 {
                    appendDeformedFan(cx: sx, cy: sy, verts: v.deformedVertices, zoomPx: zoomPx,
                                      radiusOffsetWorld: borderOff, isVirus: true, virusSpikeDeltaWorld: spikeDelta, color: borderColVirus)
                    appendDeformedFan(cx: sx, cy: sy, verts: v.deformedVertices, zoomPx: zoomPx,
                                      radiusOffsetWorld: bodyOff, isVirus: true, virusSpikeDeltaWorld: spikeDelta, color: fillColVirus)
                } else {
                    // calcCellVertexCount (0x1003a590c): the count is
                    // `clamp(minimumNumberOfPoints, 1000, even(floor(radius * zoom)))`.
                    // -minimumNumberOfPoints (0x1003a59a4) returns 30 for a virus
                    // (`_drawWithVirusOutline` + `isVirus`), 7 when the radius is at or
                    // below 20, and 10 or 30 otherwise. The warm-up loop
                    // `0x10039f1ac`..`0x10039f1c8` pre-builds unit n-gons for every side
                    // count 7..1000, which is the cache range, not the floor.
                    // The zoom that multiplies the radius is `-[self zoom]` -
                    // `SoftBodyCellView::zoom` (0x1003a63ec) forwards to the arena's
                    // `_zoom` (+0x0520), which is `_cameraScale._value * 1.52381`
                    // (written at 0x100375b70) - the LIVE interpolated camera scale.
                    // This path multiplied by `zoomPx` (camera zoom x pixel scale), so
                    // the virus carried several times retail's spikes at every zoom.
                    // Same live `ptZoom` the cell, pellet and ejected-mass paths use,
                    // and the same even rounding.
                    var rawCount = Int(floor(max(1, rW * box.cellLodZoom)))
                    rawCount += rawCount & 1
                    let vCount = max(30, min(1000, rawCount))
                    appendVirusFan(cx: sx, cy: sy, radiusWorld: rW, zoomPx: zoomPx, pointCount: vCount,
                                   radiusOffsetWorld: borderOff, spikeDeltaWorld: spikeDelta, color: borderColVirus)
                    appendVirusFan(cx: sx, cy: sy, radiusWorld: rW, zoomPx: zoomPx, pointCount: vCount,
                                   radiusOffsetWorld: bodyOff, spikeDeltaWorld: spikeDelta, color: fillColVirus)
                }
                flushSolid(enc: enc, viewportSize: vpPx)

            case .cell(let c, let isLocal):
                let spawn: Float = 1.0
                fanScale = 1.0
                let sx = Float(c.position.x) * zoomPx + screenOffX
                let sy = Float(c.position.y) * zoomPx + screenOffY
                let baseRadius = Float(c.cachedVisualRadius)
                let rW = baseRadius * spawn
                // calcCellVertexCount fallback before the soft-body arrays exist.
                let minPoints = baseRadius <= 20.0 ? 7 : 10
                let segCount = max(minPoints, min(1000, Int(floor(max(1, baseRadius * box.cellLodZoom)))))
                let isSmall = baseRadius <= 18.0
                // Retail passes for an unskinned, non-party cell, `SoftBodyCellView::drawCustom`
                // (0x1003a4654) -> `drawOutlineWithVertices` (0x1003a5064) ->
                // `drawFillingWithVertices` (0x1003a528c):
                //   * the contour is drawn AT the collision radius with every
                //     channel multiplied by 0.9 (`PlayerCell.borderColor`);
                //   * the fill is drawn at `1 - 10/(radius * zoom)` in the cell's own
                //     colour, i.e. a 10-screen-point inset;
                //   * the local player's own cell gets a 0xC0C0C0 wash over the FULL
                //     radius at alpha * 0.75.
                // There is no second body band on this path. The 5-point inner ring
                // and the 0x83 alpha band live in the `_isPartyCell` branch only, which
                // is what `showPartyBorder` gates. Painting them here as well stacked a
                // third disc under every unskinned cell and read as a border twice its
                // retail width.
                // drawSoftBodyCellWithVertices:scale: (0x1003a4e70) is the entire body pass for
                // an unskinned cell. It branches on the radius once:
                //   radius <= 18  -> ONE pass at the FULL radius in `_color4b`
                //                    (slot 0x103194dcc, no scaling of the channels)
                //   radius >  18  -> drawOutlineWithVertices:scale:, which for a
                //                    non-party, non-solo cell takes the flat branch at
                //                    0x1003a5200: ONE pass at the FULL radius with every
                //                    `_color4b` channel multiplied by 0.9
                //                    (0x1027674b4 = 0.8999999761581421)
                // `isSmall` is that same 18.0 threshold, and `PlayerCell.borderColor`
                // is already body.darker(ratio: 0.9), so the two branches below are the
                // two retail passes. There is deliberately no second disc: retail's
                // fill pass only runs under `_isVeteranLocked`.
                // drawOutlineWithVertices:scale: (0x1003a5064) - the body pass for any cell whose
                // radius exceeds the 18.0 threshold in drawSoftBodyCellWithVertices.
                // Its three branches, in order:
                //   0x1003a5090  _isPartyCell (+0x03cc)      -> party branch (0x1003a5094)
                //   0x1003a5124  !_isSoloLevellingCell       -> flat branch (0x1003a5200)
                //   0x1003a5134  _isPlayerOwned              -> flat branch
                //   0x1003a5144  arena-ownerId-int != 0      -> flat branch
                //   0x1003a5174  self-level < owner-level     -> solo outline branch
                //   otherwise                               -> flat branch (0x1003a5200)
                //
                // flat branch: TWO discs, both using `radius * -[self zoom]` (0x1003a5190,
                // `bl #0x102290ec0` = the `zoom` selector), NOT `radius * scale`:
                //   outer: vertex scale `1 + 10/(radius*zoom)` (0x1003a519c `fadd` -
                //          an OUTWARD 10-point contour), colour `_color4b` x 0.9
                //          (0x1027674b4 = 0.8999999761582421)
                //   inner: vertex scale `1 +  5/(radius*zoom)` (0x1003a51dc `fadd` -
                //          OUTWARD 5 pt), colour partySkinOuterOutlineColor with
                //          alpha 0x83 (0x1003a51f4)
                // Because the divisor is `radius*zoom`, both offsets are a CONSTANT
                // 10 and 5 SCREEN POINTS regardless of radius or zoom. In world units
                // that is `10/zoom` and `5/zoom`, so `borderOff` must be expressed in
                // screen points and converted by the caller - which is why
                // `radiusOffsetWorld` is fed `borderOff / ptZoom`.
                //
                // The solo-outline branch (0x1003a5178) is the same two discs and is
                // NOT what arena cells take: it needs `_isSoloLevellingCell`,
                // `!_isPlayerOwned`, `arenaOwnerIdInt == 0` and
                // `selfLevel < ownerLevel` all at once.
                //
                // party branch (0x1003a5094): one opaque partySkinOuterOutlineColor disc
                // at full vertex scale, then partySkinInnerOutlineColor at
                // `1 - 5/(radius*zoom)` - the only INWARD 5 in the whole function.
                //
                // The port's arena cells are neither solo-levelling nor party-owned, so
                // the flat branch is the only one that runs: `borderOff` is that outward
                // 10-point contour and `borderColor` is already body.darker(ratio: 0.9).
                let borderOff: Float = 10.0
                // Retail's fill gate, read off `drawCustom` (0x1003a4654) by hand-decoding
                // the branch targets. There are TWO entries into the fill call at
                // 0x1003a482c:
                //   0x1003a47c4  cbz w20, #0x1003a4820    ; hasSkin == 0 -> jump STRAIGHT
                //                                            to the fill call, bypassing
                //                                            the veteran check at
                //                                            0x1003a481c
                //   0x1003a481c  cbz w8,  #0x1003a4830    ; _isVeteranLocked == 0 -> skip
                // So `drawFillingWithVertices` runs iff  (hasSkin == 0) || _isVeteranLocked.
                // An earlier reading of this pass as "veteran-only" missed the
                // `cbz w20` bypass and deleted the fill for every unskinned cell - which
                // also deleted retail's brighter inner disc and with it the darker 0.9
                // body rim that the inset exposes. That is the "big border on no-skin
                // cells" report, and it is retail behaviour, so it is restored here.
                //
                // `_isVeteranLocked` (+0x03d5) marks a veteran-locked skin; the port has no
                // state for it, so a skinned cell takes the no-fill branch and the
                // condition collapses to `skinTex == nil`.
                let showVeteranFill = false
                // `drawFillingWithVertices` non-veteran branch (0x1003a52fc):
                //   s0 = _radius * scale ; s0 = 1.0f + (-10.0f / s0)
                //   colour = `_color4b` UNCHANGED
                // so the inset is exactly `1 - 10/(radius * scale)` in the cell's own
                // colour. The veteran branch (0x1003a52bc) instead draws 0xC0C0C0 at
                // `alpha * 0.75` over the full radius - which is what the port's older
                // `isLocal` wash was trying to approximate, and it is not "is the local
                // player".
                // `drawFillingWithVertices` non-veteran branch (0x1003a52fc) divides by
                // `radius * scale`, and `scale` here is NOT the camera zoom:
                // `-[SoftBodyCellView scale]` (0x1003a5734) returns
                //   s0 = 1.0f + 5.0f / _radius
                // so `radius * scale == radius + 5.0f` exactly and the vertex scale is
                //   s0 = 1.0f + (-10.0f / (radius + 5.0f))
                // = `1 - 10/(radius+5)`, i.e. a CONSTANT-SIZE inset in world units,
                // not a constant screen-point one. The port had been using
                // `1 - 10/(radius*zoom)`, which on an iPhone 15 Pro portrait
                // (screenScale 2.6625) inset the disc by `10/2.6625 = 3.756` world units
                // where retail insets `10/(31.62+5) = 2.73` world units - about 1.4x too
                // deep at mass 10, and the ratio drifts with both radius and zoom.
                //
                // The veteran branch (0x1003a52bc) instead draws 0xC0C0C0 at
                // `alpha * 0.75` over the full radius - which is what the port's older
                // `isLocal` wash was trying to approximate, and it is not "is the local
                // player".
                let innerScale: Float = max(0.0, 1.0 - 10.0 / max(0.001, baseRadius + 5.0))
                let isTeammate = box.teammateOwnerID == c.ownerID || box.teammateOwnerIDs.contains(c.ownerID)
                let showPartyBorder = isTeammate || (isLocal && box.localPlayerInParty)
                let fillSIMD = rgba(c.color)
                let skinTex: MTLTexture? = {
                    guard box.showSkins, let sName = c.skinName else { return nil }
                    return texCache.skinTexture(name: sName)
                }()
                // drawBackgroundForTextureTransparency: (0x1003a56d0) is invoked from
                // inside drawSkinTextureWithVertices, AFTER the body pass, and only when
                // the cell opacity byte is not 255.  Arena cells are fully opaque, so no
                // extra disc may be painted over the skin/body.

                // Party cells use the dedicated branch in drawOutlineWithVertices:
                // an opaque partySkinOuterOutlineColor disc at r, then
                // partySkinInnerOutlineColor at r-5pt.  The skin is then shrunk by
                // 6pt, leaving the 5pt orange ring and a 1pt yellow seam.
                if showPartyBorder {
                    let outerCol = SIMD4<Float>(partyRingCol.x, partyRingCol.y, partyRingCol.z, fillSIMD.w)
                    let innerCol = SIMD4<Float>(partyInnerCol.x, partyInnerCol.y, partyInnerCol.z, fillSIMD.w)
                    // Both bands are 5 screen points: drawOutlineWithVertices scales the
                    // inner ring by `1 - 5/(radius*zoom)`, and the skin is shrunk by 6
                    // points on top of that, which is what leaves the 5 pt ring and the
                    // 1 pt seam. This was 3, so the party ring read as half its retail
                    // width.
                    let partyBand: Float = 5.0
                    let innerPartyScale = max(0.0, 1.0 - partyBand / max(0.001, baseRadius * ptZoom))
                    if c.deformedVertices.count >= 8 {
                        appendDeformedFan(cx: sx, cy: sy, verts: c.deformedVertices, zoomPx: zoomPx,
                                          radiusOffsetWorld: 0, isVirus: false, virusSpikeDeltaWorld: 0, color: outerCol)
                        appendScaledFan(cx: sx, cy: sy, verts: c.deformedVertices, zoomPx: zoomPx,
                                        scale: innerPartyScale, color: innerCol)
                    } else {
                        appendDiskFan(cx: sx, cy: sy, radius: max(1.5, rW * zoomPx), count: segCount, color: outerCol)
                        appendDiskFan(cx: sx, cy: sy, radius: max(1.5, (rW - partyBand / max(0.01, ptZoom) * spawn) * zoomPx),
                                      count: segCount, color: innerCol)
                    }
                    // An UNSKINNED party cell also gets the fill: `drawCustom` skips only
                    // the body pass when `_isPartyCell && hasSkinToRender` (0x1003a47c4's
                    // `tbnz w8`), and the fill gate is `(hasSkin == 0) || veteran`, so it
                    // runs. A party cell WITH a skin takes the skin-only path and no fill.
                    if skinTex == nil {
                        if c.deformedVertices.count >= 8 {
                            let fillVerts = innerScale >= 0.999
                                ? c.deformedVertices
                                : smoothedBodyVerts(c.deformedVertices, factor: CGFloat(innerScale))
                            appendScaledFan(cx: sx, cy: sy, verts: fillVerts,
                                            zoomPx: zoomPx, scale: spawn, color: fillSIMD)
                        } else {
                            appendDiskFan(cx: sx, cy: sy, radius: max(1.5, rW * innerScale * spawn * zoomPx),
                                          count: segCount, color: fillSIMD)
                        }
                        flushSolid(enc: enc, viewportSize: vpPx)
                    }
                } else {
                    if isSmall {
                        if c.deformedVertices.count >= 8 {
                            appendDeformedFan(cx: sx, cy: sy, verts: c.deformedVertices, zoomPx: zoomPx,
                                              radiusOffsetWorld: 0, isVirus: false, virusSpikeDeltaWorld: 0, color: fillSIMD)
                        } else {
                            appendDiskFan(cx: sx, cy: sy, radius: max(1.5, rW * zoomPx), count: segCount, color: fillSIMD)
                        }
                    } else {
                        let borderSIMD = SIMD4<Float>(rgba(c.borderColor).x, rgba(c.borderColor).y, rgba(c.borderColor).z, fillSIMD.w)
                        // Skinned cells: drawSoftBodyCellWithVertices paints the skin on
                        // the full soft-body polygon and the skin art carries its own
                        // rim. The contour disc is only for untextured bodies, so a
                        // skinned cell must not grow a second halo (retail capture shows
                        // the skin edge itself as the outer border).
                        // `borderOff` is in SCREEN POINTS (10 pt); `radiusOffsetWorld` is world units,
                        // so convert by the points-per-world-unit camera zoom. The vertex
                        // scale in the binary is `1 + 10/(radius*zoom)`, i.e.
                        // `(radius + 10/zoom) / radius`, which is exactly
                        // `radiusOffsetWorld = radius + 10/ptZoom`.
                        let cellBorderOff = borderOff / max(0.001, ptZoom)
                        if c.deformedVertices.count >= 8 {
                            appendDeformedFan(cx: sx, cy: sy, verts: c.deformedVertices, zoomPx: zoomPx,
                                              radiusOffsetWorld: cellBorderOff, isVirus: false, virusSpikeDeltaWorld: 0,
                                              color: borderSIMD)
                        } else {
                            appendDiskFan(cx: sx, cy: sy, radius: (rW + cellBorderOff * spawn) * zoomPx, count: segCount,
                                          color: borderSIMD)
                        }
                        // The flat branch's SECOND disc (0x1003a51d8..0x1003a5268) is deliberately NOT
                        // emitted. Its colour is built exactly like the outer one and resolves
                        // differently than it first reads:
                        //   0x1003a51f0  ldrb  w8, [x20, x21]      ; partySkinOuterOutlineColor
                        //   0x1003a51f4  mov   w9, #0x83
                        //   0x1003a51f8  orr   x3, x9, w8, lsl #24
                        // so RGB is the literal `0x83` base and the ivar byte lands in bits
                        // 31:24 - the ALPHA position. The ivar is `partySkinOuterOutlineColor`,
                        // a 4-byte colour at +0x040c whose RGB twin sits at +0x0408 (proved by
                        // the packing at 0x100eca548, `orr x26, x9, x8, lsl #32`, where x9 is
                        // the +0x0408 word and x8 the +0x040c byte). The port models no party
                        // state, so the ivar reads 0 and the disc is fully opaque WHITE,
                        // nested inside another fully opaque white disc at +5 pt - invisible.
                        //
                        // So the visible rim on a no-skin cell comes from exactly two retail
                        // discs: the 0.9-darkened contour at r+10 pt, and the un-darkened fill
                        // at r-10/(radius+5) world units. Emitting the third would be a
                        // wasted draw call, and the earlier commit that added it was drawing it
                        // in the CELL's colour at alpha 0x83, which is not what the binary
                        // computes - both the colour and the alpha were wrong.
                    }
                    flushSolid(enc: enc, viewportSize: vpPx)

                    // `drawFillingWithVertices` (0x1003a528c), the LAST retail pass for an unskinned
                    // cell. Runs iff `(hasSkin == 0) || _isVeteranLocked` - the
                    // `cbz w20` at 0x1003a47c4 jumps unskinned cells straight to the
                    // call, bypassing the veteran check at 0x1003a481c. The port has no
                    // veteran state, so this collapses to `skinTex == nil`.
                    // Non-veteran branch (0x1003a52fc): vertex scale
                    // `1 - 10/(radius*scale)`, colour `_color4b` UNCHANGED - the cell's
                    // own colour, NOT the 0.9 rim and not the 0.51 edge. So the final
                    // stack on screen, back to front, is:
                    //   r+10pt  contour   body.darker(0.9)     [drawOutlineWithVertices]
                    //   r+5pt   edge      colour @ 0x83 alpha  [drawOutlineWithVertices]
                    //   r      body      body.darker(0.9)      [via the +10 contour's core]
                    //   r-10pt fill      colour, full alpha    [drawFillingWithVertices]
                    // which reads as a dark outer rim, a pale inner edge, and a bright core.
                    if skinTex == nil {
                        if c.deformedVertices.count >= 8 {
                            let fillVerts = innerScale >= 0.999
                                ? c.deformedVertices
                                : smoothedBodyVerts(c.deformedVertices, factor: CGFloat(innerScale))
                            appendScaledFan(cx: sx, cy: sy, verts: fillVerts,
                                            zoomPx: zoomPx, scale: spawn, color: fillSIMD)
                        } else {
                            appendDiskFan(cx: sx, cy: sy, radius: max(1.5, rW * innerScale * spawn * zoomPx),
                                          count: segCount, color: fillSIMD)
                        }
                        flushSolid(enc: enc, viewportSize: vpPx)
                    }
                }
                if let skinTex {
                    // The (r + 10) outline disc was painted first, so the skin is inset
                    // to leave the 10 pt rim visible: retail's non-party skin art stops
                    // 3 pt inside the collision radius, and party cells inset 6 pt so the
                    // 5 pt orange ring and 1 pt yellow seam stay visible
                    // (`shrinkGLForPartyCell` 0x1003a56f0 scales party skin geometry by
                    // 1 - 6/(r*zoom)).
                    let skinInset: Float = showPartyBorder ? 6.0 : 3.0
                    let skinRadius: Float = max(0.001, baseRadius * ptZoom)
                    let skinBaseScale: Float = 1.0 - skinInset / skinRadius
                    let vertexScale: Float = max(0.5, skinBaseScale) * spawn
                    let rFallback = max(1.5, baseRadius * zoomPx)
                    drawTexturedFan(enc: enc, texture: skinTex, cx: sx, cy: sy,
                                    verts: c.deformedVertices, zoomPx: zoomPx,
                                    radiusOffsetWorld: 0, fallbackRadiusPx: rFallback,
                                    baseRadiusWorld: baseRadius, vertexScale: vertexScale,
                                    alpha: fillSIMD.w, viewportSize: vpPx)

                    let altSince: TimeInterval? = isLocal
                        ? box.dualSkinSwapShowingSince
                        : box.dualSkinSwapShowingSinceByOwner[c.ownerID]
                    if let since = altSince, let sName = c.skinName, DualSkinCatalog.shared.isDual(sName),
                       let altTex = texCache.skinTexture(name: sName, isAlternate: true) {
                        let age = nowTS - since
                        let fade = age < 0.14 ? Float(age / 0.14) : 1.0
                        drawTexturedFan(enc: enc, texture: altTex, cx: sx, cy: sy,
                                        verts: c.deformedVertices, zoomPx: zoomPx,
                                        radiusOffsetWorld: 0, fallbackRadiusPx: rFallback,
                                        baseRadiusWorld: baseRadius, vertexScale: vertexScale,
                                        alpha: min(fillSIMD.w, max(0.0, fade)), viewportSize: vpPx)
                    }
                }

                // drawFillingWithVertices (0x1003a528c) is reached ONLY through the
                // `_isVeteranLocked` branch of drawCustom (0x1003a4654): at
                // 0x1003a4810 drawCustom loads ivar +0x03d5 and `cbz`s to
                // 0x1003a4830 when it is clear, which skips the fill call entirely.
                // So an unskinned, non-veteran cell is drawn by exactly ONE pass -
                // the body pass - and there is no inset disc to leave a rim behind.
                //
                // The port was painting that inset disc under every unskinned cell,
                // which is a 10-screen-point ring of darker colour retail never draws.
                // That is the "big border on no-skin cells" report, and it is now gone.
                //
                // `_isVeteranLocked` marks a veteran-locked skin; the port does not
                // model it, so the fill pass (0xC0C0C0 wash over the full radius at
                // alpha*0.75, per the disassembly) stays off for every cell.
                if showVeteranFill {
                    if c.deformedVertices.count >= 8 {
                        appendScaledFan(cx: sx, cy: sy, verts: c.deformedVertices,
                                        zoomPx: zoomPx, scale: 1.0,
                                        color: SIMD4<Float>(0xC0 / 255.0, 0xC0 / 255.0, 0xC0 / 255.0, fillSIMD.w * 0.75))
                    } else {
                        appendDiskFan(cx: sx, cy: sy, radius: max(1.5, rW * zoomPx), count: segCount,
                                      color: SIMD4<Float>(0xC0 / 255.0, 0xC0 / 255.0, 0xC0 / 255.0, fillSIMD.w * 0.75))
                    }
                    flushSolid(enc: enc, viewportSize: vpPx)
                }

                // Emote bubble over local cells clipped to the cell polygon (`CellOverlayImage::drawWithVertices` 0x1002e2ae8)
                // Drawn BEFORE name/mass/badge labels (`SoftBodyCellView` z:2 child order) so text stays readable on top.
                if isLocal, let emoteName = box.activeEmoteAsset, nowTS < box.activeEmoteExpiresAt,
                   let emoteTex = texCache.texture(named: emoteName) {
                    let elapsed = nowTS - box.activeEmoteStartedAt
                    let remaining = box.activeEmoteExpiresAt - nowTS
                    let alpha = Float(min(1.0, min(elapsed / 0.12, remaining / 0.2)))
                    let rFallback = max(1.5, baseRadius * zoomPx)
                    // The bubble is clipped to the cell's *skin* area, not to its contour:
                    // drawn at the full radius it painted over the skin border ring.
                    let emoteInset: Float = max(2.0, baseRadius * 0.07)
                    let emoteScale: Float = spawn * max(0.5, 1.0 - emoteInset / max(0.001, baseRadius))
                    if alpha > 0.01 && rFallback > 4 {
                        drawTexturedFan(enc: enc, texture: emoteTex, cx: sx, cy: sy,
                                        verts: c.deformedVertices, zoomPx: zoomPx,
                                        radiusOffsetWorld: 0, fallbackRadiusPx: rFallback,
                                        baseRadiusWorld: baseRadius, vertexScale: emoteScale,
                                        alpha: alpha, viewportSize: vpPx)
                    }
                }

                // Cell labels + League Badges + friend-pfp (SoftBodyCellView: OpenSans-Bold white w/ outline, z:2)
                let screenSolidR = Float(c.cachedSolidRadius) * spawn * zoomPx
                if screenSolidR > 12.0 * scale {
                    let level = box.ownerLevels[c.ownerID]
                    let rWFloat = Float(c.cachedSolidRadius) * spawn
                    let w30 = c.name.isEmpty ? Float(0) : texCache.widthAt30pt(for: c.name)
                    let nameScale = max(Float(0.8), (3.24 * rWFloat) / (w30 + 161.0))
                    let fontPx = max(8.0 * scale, 30.0 * nameScale * zoomPx)
                    let baseScale = c.name.isEmpty ? max(Float(1.0), ((rWFloat - 47.0) * 0.6) / 50.0 + 1.0) : nameScale
                    let h30: Float = 41.0
                    let targetMassScale = min(3.0 / max(cocosZoom, 0.05), (0.5 * rWFloat) / h30)
                    let massScale = min(2.0 * baseScale, targetMassScale)
                    let massPx = max(8.0 * scale, 30.0 * massScale * zoomPx * Float(c.massFontScale))
                    let centeredMassPx = max(8.0 * scale, 30.0 * min(2.0 * max(Float(1.0), baseScale), targetMassScale) * zoomPx * Float(c.massFontScale))
                    let massInt = max(10, Int(round(c.mass)))
                    let badgeAspect = Float(LeagueBadge.imageAspect)

                    func drawBadge(lvl: Int, cx: Float, cy: Float, hPx: Float) {
                        let asset = LeagueBadge.assetName(forLevel: lvl)
                        guard let bTex = texCache.texture(named: asset) else { return }
                        let wPx = hPx * badgeAspect
                        drawQuad(enc: enc, texture: bTex, centerX: cx, centerY: cy, width: wPx, height: hPx, alpha: 1.0, viewportSize: vpPx)
                        let clamped = LeagueBadge.clamp(lvl)
                        let digitPx = hPx * (clamped >= 100 ? 0.32 : 0.40)
                        let stCol = LeagueBadge.strokeColor(forAsset: asset)
                        if let dlbl = texCache.labelTexture(text: "\(clamped)", pixelHeight: CGFloat(digitPx), strokeWidthPct: -8.0, strokeColor: stCol) {
                            let sr = digitPx / Float(max(1.0, dlbl.fontSize))
                            let dW = Float(dlbl.size.width) * sr
                            let dH = Float(dlbl.size.height) * sr
                            drawQuad(enc: enc, texture: dlbl.texture, centerX: cx, centerY: cy, width: dW, height: dH, alpha: 1.0, viewportSize: vpPx)
                        }
                    }

                    func drawNameAndBadge(text: String, lvl: Int?, cx: Float, cy: Float, targetFontPx: Float) {
                        guard let lbl = texCache.labelTexture(text: text, pixelHeight: CGFloat(targetFontPx), strokeWidthPct: -6.7, strokeColor: .black) else {
                            if let lvl { drawBadge(lvl: lvl, cx: cx, cy: cy, hPx: screenSolidR * 1.3) }
                            return
                        }
                        let sr = targetFontPx / Float(max(1.0, lbl.fontSize))
                        let rawW = Float(lbl.size.width) * sr
                        let rawH = Float(lbl.size.height) * sr
                        let fitScale = rawW > screenSolidR * 2.15 ? (screenSolidR * 2.15 / max(1.0, rawW)) : 1.0
                        let textW = rawW * fitScale
                        let finalH = rawH * fitScale
                        if let lvl {
                            let bH = targetFontPx * 1.1475
                            let bW = bH * badgeAspect
                            let nameCX = cx + (bW - targetFontPx * 0.06) * 0.5
                            drawQuad(enc: enc, texture: lbl.texture, centerX: nameCX, centerY: cy, width: textW, height: finalH, alpha: 1.0, viewportSize: vpPx)
                            let badgeCX = nameCX - textW * 0.5 - bW * 0.5 + targetFontPx * 0.06
                            drawBadge(lvl: lvl, cx: badgeCX, cy: cy, hPx: bH)
                        } else {
                            drawQuad(enc: enc, texture: lbl.texture, centerX: cx, centerY: cy, width: textW, height: finalH, alpha: 1.0, viewportSize: vpPx)
                        }
                    }

                    func drawMassNumber(_ px: Float, cx: Float, cy: Float) {
                        guard let mlbl = texCache.labelTexture(text: "\(massInt)", pixelHeight: CGFloat(px), strokeWidthPct: -6.7, strokeColor: .black) else { return }
                        let sr = px / Float(max(1.0, mlbl.fontSize))
                        let w = Float(mlbl.size.width) * sr
                        let h = Float(mlbl.size.height) * sr
                        drawQuad(enc: enc, texture: mlbl.texture, centerX: cx, centerY: cy, width: w, height: h, alpha: 1.0, viewportSize: vpPx)
                    }

                    if isTeammate {
                        if let pfpTex = texCache.texture(named: "friend-pfp") {
                            let pfpSide = max(4.0 * scale, screenSolidR * 0.40) * 1.35
                            drawQuad(enc: enc, texture: pfpTex, centerX: sx, centerY: sy - screenSolidR * 0.40,
                                     width: pfpSide, height: pfpSide, alpha: 1.0, viewportSize: vpPx)
                        }
                        if !c.name.isEmpty {
                            drawNameAndBadge(text: c.name, lvl: level, cx: sx, cy: sy + screenSolidR * 0.28, targetFontPx: fontPx * 0.85)
                        } else if let level {
                            drawBadge(lvl: level, cx: sx, cy: sy + screenSolidR * 0.28, hPx: screenSolidR * 0.85)
                        }
                    } else if !isLocal {
                        if !c.name.isEmpty {
                            drawNameAndBadge(text: c.name, lvl: level, cx: sx, cy: sy, targetFontPx: fontPx)
                        } else if let level {
                            drawBadge(lvl: level, cx: sx, cy: sy, hPx: screenSolidR * 1.3)
                        }
                    } else if c.name.isEmpty {
                        if let level {
                            drawBadge(lvl: level, cx: sx, cy: sy, hPx: screenSolidR * 1.3)
                            if box.showMassText { drawMassNumber(massPx, cx: sx, cy: sy + screenSolidR * 0.65) }
                        } else if box.showMassText {
                            drawMassNumber(centeredMassPx, cx: sx, cy: sy)
                        }
                    } else {
                        let nameY = box.showMassText ? (sy - screenSolidR * 0.10) : sy
                        drawNameAndBadge(text: c.name, lvl: level, cx: sx, cy: nameY, targetFontPx: fontPx)
                        if box.showMassText { drawMassNumber(massPx, cx: sx, cy: sy + screenSolidR * 0.65) }
                    }
                }
            }
        }

        flushSolid(enc: enc, viewportSize: vpPx)
        enc.endEncoding()
        return true
    }
}
