// Good Flow 1 · the shared Metal state and THE draw (every still and every live frame goes through `GoodFlowDraw`, so a
// still and its live surface cannot differ by construction). Carried from the spike (GFRenderer.swift): the variants,
// the pass-1 scratch, the pass-1 rectangle. Not carried: the in-shader hash and its function constant, the runtime
// shader variants, the bench batch.
import Foundation
import Metal
import QuartzCore
import CoreGraphics

/// The cheaper routes (spike design §2 B and D, one knob): A = the faithful one pass; B = the body once into an
/// offscreen picture at the slot's size, then the fringe's three taps; BD75 / BD50 = the same picture at 0.75 / 0.5 ×.
/// BD50 is the one that passed on the Mac (2.88 / 3.17 ms by T's hand, spike §1).
enum GoodFlowVariant: String, CaseIterable {
    case A, B, BD75, BD50
    var passScale: Double? {
        switch self { case .A: return nil; case .B: return 1; case .BD75: return 0.75; case .BD50: return 0.5 }
    }
}

/// One device, one queue, the pipelines (compiled into the app's metallib: a shader error fails the build).
final class GoodFlowRenderer {
    static let shared = GoodFlowRenderer()
    let device: MTLDevice
    let queue: MTLCommandQueue
    let lib: MTLLibrary
    let pixelFormat: MTLPixelFormat = .bgra8Unorm   // NOT _srgb: the shader writes the bench's gamma-encoded value
    private var pipes: [String: MTLRenderPipelineState] = [:]
    private let lock = NSLock()

    private init() {
        device = MTLCreateSystemDefaultDevice()!
        queue = device.makeCommandQueue()!
        queue.label = "GoodFlow"
        lib = device.makeDefaultLibrary()!
    }

    /// Builds the three pipelines off the main thread (the first entry opened after the look is on would otherwise
    /// compile them inside its layout pass).
    static func warmUp() {
        DispatchQueue.global(qos: .utility).async {
            let R = GoodFlowRenderer.shared
            for f in ["gf_fragment", "gf_body", "gf_fringe"] { _ = R.pipe(f) }
        }
    }

    /// `fragment` ∈ gf_fragment (A), gf_body (pass 1: rgba16Float + r16Float), gf_fringe (pass 2).
    func pipe(_ fragment: String) -> MTLRenderPipelineState {
        lock.lock(); defer { lock.unlock() }
        if let p = pipes[fragment] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.label = "GoodFlow." + fragment
        d.vertexFunction = lib.makeFunction(name: "gf_vertex")
        d.fragmentFunction = lib.makeFunction(name: fragment)
        if fragment == "gf_body" {
            d.colorAttachments[0].pixelFormat = .rgba16Float
            d.colorAttachments[1].pixelFormat = .r16Float
        } else {
            d.colorAttachments[0].pixelFormat = pixelFormat
        }
        let p = try! device.makeRenderPipelineState(descriptor: d)
        pipes[fragment] = p
        return p
    }

    /// 2d · stage 3 · 3.2 — whether `fragment`'s pipeline is built (the Map fills only with warm pipelines).
    func hasPipe(_ fragment: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return pipes[fragment] != nil
    }

    func encode(_ enc: MTLRenderCommandEncoder, _ u: GFUniforms, pipeline p: MTLRenderPipelineState) {
        var u = u
        enc.setRenderPipelineState(p)
        enc.setFragmentBytes(&u, length: MemoryLayout<GFUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}

/// The pass-1 pictures of one drawer (a live surface, the still renderer). Reused while the size holds; Metal orders the
/// reuse across command buffers on one queue (tracked resources).
final class GoodFlowScratch {
    private(set) var col: MTLTexture?
    private(set) var glow: MTLTexture?
    func ensure(_ w: Int, _ h: Int) -> (MTLTexture, MTLTexture) {
        if let c = col, let g = glow, c.width == w, c.height == h { return (c, g) }
        let dev = GoodFlowRenderer.shared.device
        func make(_ f: MTLPixelFormat) -> MTLTexture {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
            td.usage = [.renderTarget, .shaderRead]; td.storageMode = .private
            return dev.makeTexture(descriptor: td)!
        }
        col = make(.rgba16Float); glow = make(.r16Float)
        return (col!, glow!)
    }
    func release() { col = nil; glow = nil }
    var bytes: Int { (col?.allocatedSize ?? 0) + (glow?.allocatedSize ?? 0) }
}

enum GoodFlowDraw {
    /// The pass-1 picture's rectangle in the slot's y-up pixels: every point the three taps can reach (the slot scaled by
    /// 1 ± fr about the field's centre), plus two texels for the bilinear taps. x0 / y1 whole pixels.
    static func pass1Rect(_ u: GFUniforms, s: Double) -> (x0: Double, y1: Double, w: Int, h: Int) {
        let W = Double(u.res.x), H = Double(u.res.y)
        let fr = Double(u.fringe) * 0.04 * (1 + 0.6 * Double(u.patina))
        let cx = W * 0.5 + Double(u.ctr.x), cy = H * 0.5 + Double(u.ctr.y)
        var xs: [Double] = [], ys: [Double] = []
        for k in [1 - fr, 1.0, 1 + fr] {
            for x in [0, W] { xs.append(cx + (x - cx) * k) }
            for y in [0, H] { ys.append(cy + (y - cy) * k) }
        }
        var m = 2.0 / s + 1
        if u.glass == 2 { m += 20 * Double(u.pt) }            // the flutes move p sideways
        // The edge bend moves p inward by up to band·1.5·lens·px (in field units) near the edges: the taps stay inside
        // the slot's own span, which the rectangle already covers.
        let x0 = floor(xs.min()! - m), x1 = ceil(xs.max()! + m), y0 = floor(ys.min()! - m), y1 = ceil(ys.max()! + m)
        return (x0, y1, max(2, Int(ceil((x1 - x0) * s))), max(2, Int(ceil((y1 - y0) * s))))
    }

    /// Encodes the picture `u` into `target` (the whole target; `u.res` / `u.org` place the slot in it).
    static func encode(_ cb: MTLCommandBuffer, target: MTLTexture, _ u: GFUniforms, _ variant: GoodFlowVariant, scratch: GoodFlowScratch) {
        let R = GoodFlowRenderer.shared
        guard let s = variant.passScale, u.flat == 0 else {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = target; rp.colorAttachments[0].loadAction = .dontCare; rp.colorAttachments[0].storeAction = .store
            let enc = cb.makeRenderCommandEncoder(descriptor: rp)!
            R.encode(enc, u, pipeline: R.pipe("gf_fragment"))
            enc.endEncoding()
            return
        }
        let r = pass1Rect(u, s: s)
        let (tc, tg) = scratch.ensure(r.w, r.h)
        var u1 = u
        u1.r1 = SIMD4(Float(r.x0), Float(r.y1), Float(s), 0); u1.r1Size = SIMD2(Float(r.w), Float(r.h)); u1.fwScale = Float(s)
        var u2 = u1; u2.fwScale = 1
        let rp1 = MTLRenderPassDescriptor()
        rp1.colorAttachments[0].texture = tc; rp1.colorAttachments[0].loadAction = .dontCare; rp1.colorAttachments[0].storeAction = .store
        rp1.colorAttachments[1].texture = tg; rp1.colorAttachments[1].loadAction = .dontCare; rp1.colorAttachments[1].storeAction = .store
        let e1 = cb.makeRenderCommandEncoder(descriptor: rp1)!
        R.encode(e1, u1, pipeline: R.pipe("gf_body"))
        e1.endEncoding()
        let rp2 = MTLRenderPassDescriptor()
        rp2.colorAttachments[0].texture = target; rp2.colorAttachments[0].loadAction = .dontCare; rp2.colorAttachments[0].storeAction = .store
        let e2 = cb.makeRenderCommandEncoder(descriptor: rp2)!
        e2.setFragmentTexture(tc, index: 0); e2.setFragmentTexture(tg, index: 1)
        R.encode(e2, u2, pipeline: R.pipe("gf_fringe"))
        e2.endEncoding()
    }
}

/// Offscreen stills: the same draw into a private texture, read back as a CGImage (sRGB, top row first).
final class GoodFlowStillRenderer: @unchecked Sendable {   // used from one serial queue at a time
    struct Result { let image: CGImage; let gpuMs: Double; let rgba: [UInt8] }
    private let scratch = GoodFlowScratch()

    /// Draw, wait, read back. Callable from any thread (one renderer per thread / queue owner).
    func render(_ u: GFUniforms, variant: GoodFlowVariant) -> Result? {
        let R = GoodFlowRenderer.shared
        let w = Int(u.res.x), h = Int(u.res.y)
        guard w > 1, h > 1 else { return nil }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: R.pixelFormat, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]; td.storageMode = .private
        guard let tex = R.device.makeTexture(descriptor: td), let cb = R.queue.makeCommandBuffer() else { return nil }
        cb.label = "GoodFlow.still"
        GoodFlowDraw.encode(cb, target: tex, u, variant, scratch: scratch)
        let bpr = w * 4
        guard let buf = R.device.makeBuffer(length: bpr * h, options: .storageModeShared), let bl = cb.makeBlitCommandEncoder() else { return nil }
        bl.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                to: buf, destinationOffset: 0, destinationBytesPerRow: bpr, destinationBytesPerImage: bpr * h)
        bl.endEncoding()
        cb.commit(); cb.waitUntilCompleted()
        let gpu = (cb.gpuEndTime - cb.gpuStartTime) * 1000
        let p = buf.contents().bindMemory(to: UInt8.self, capacity: bpr * h)
        var rgba = [UInt8](repeating: 255, count: bpr * h)
        for i in stride(from: 0, to: bpr * h, by: 4) {   // BGRA → RGBA
            rgba[i] = p[i + 2]; rgba[i + 1] = p[i + 1]; rgba[i + 2] = p[i]
        }
        let data = Data(rgba) as CFData
        guard let provider = CGDataProvider(data: data),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return Result(image: img, gpuMs: gpu, rgba: rgba)
    }
}
