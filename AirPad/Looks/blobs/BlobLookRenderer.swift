// Blob pilot (2026-12-16) · the Today blobs on our own Metal path: one pipeline (`blobs_vs` / `blobs_fs`, generated from
// blobs.wgsl), Display P3 out. Stills for cards (cache, off the main thread), a live layer for the entry view and Quick
// Capture (`BlobLookSurfaceView`). Every still and every live frame is the same draw (`BlobLookRenderer.encode`).
import Foundation
import Metal
import QuartzCore
import CoreGraphics
import UIKit
import SwiftUI

final class BlobLookRenderer: @unchecked Sendable {
    static let shared = BlobLookRenderer()
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pixelFormat: MTLPixelFormat = .bgra8Unorm      // the shader writes P3-encoded values; the layer / still is tagged P3
    let pipeline: MTLRenderPipelineState
    /// Display P3 out (the default). DEBUG `-blobs.p3 NO`: sRGB out (the same colours, sRGB-encoded; for checking tools
    /// that read a layer's bytes without colour management).
    static let p3: Bool = {
        #if DEBUG
        if UserDefaults.standard.object(forKey: "blobs.p3") != nil { return UserDefaults.standard.bool(forKey: "blobs.p3") }
        #endif
        return true
    }()
    static let colorSpace = p3 ? CGColorSpace(name: CGColorSpace.displayP3)! : CGColorSpace(name: CGColorSpace.sRGB)!

    private init() {
        device = MTLCreateSystemDefaultDevice()!
        queue = device.makeCommandQueue()!
        queue.label = "BlobLook"
        let lib = device.makeDefaultLibrary()!
        let d = MTLRenderPipelineDescriptor()
        d.label = "BlobLook"
        d.vertexFunction = lib.makeFunction(name: "blobs_vs")
        d.fragmentFunction = lib.makeFunction(name: "blobs_fs")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try! device.makeRenderPipelineState(descriptor: d)
    }

    static func warmUp() { DispatchQueue.global(qos: .utility).async { _ = BlobLookRenderer.shared } }

    /// The one draw: the whole target, uniforms `u` (count = the spec's uniformCount).
    func encode(_ cb: MTLCommandBuffer, target: MTLTexture, _ u: [SIMD4<Float>]) {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        enc.setRenderPipelineState(pipeline)
        var buf = u
        enc.setFragmentBytes(&buf, length: MemoryLayout<SIMD4<Float>>.stride * buf.count, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    /// The uniforms for one frame: the inputs' values plus the runtime ones.
    static func uniforms(_ inputs: BlobLookInputs, wPx: Int, hPx: Int, scale: Double, time: Double,
                         tilt: SIMD2<Double> = .zero, origin: CGPoint = .zero, p3: Bool = BlobLookRenderer.p3) -> [SIMD4<Float>] {
        var v = inputs.values()
        v["resX"] = Double(wPx); v["resY"] = Double(hPx); v["scale"] = scale; v["time"] = time
        v["tiltX"] = tilt.x; v["tiltY"] = tilt.y; v["originX"] = Double(origin.x); v["originY"] = Double(origin.y)
        v["p3"] = p3 ? 1 : 0
        return BlobLookSpec.shared.pack(v)
    }

    /// Draw, wait, read back (any thread). `rgba` is top row first; the image is tagged Display P3 (sRGB with p3 off).
    struct Still { let image: CGImage; let rgba: [UInt8]; let gpuMs: Double }
    func renderStill(_ u: [SIMD4<Float>], w: Int, h: Int, p3: Bool = BlobLookRenderer.p3) -> Still? {
        guard w > 1, h > 1 else { return nil }
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]; td.storageMode = .private
        guard let tex = device.makeTexture(descriptor: td), let cb = queue.makeCommandBuffer() else { return nil }
        cb.label = "BlobLook.still"
        encode(cb, target: tex, u)
        let bpr = w * 4
        guard let buf = device.makeBuffer(length: bpr * h, options: .storageModeShared), let bl = cb.makeBlitCommandEncoder() else { return nil }
        bl.copy(from: tex, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                to: buf, destinationOffset: 0, destinationBytesPerRow: bpr, destinationBytesPerImage: bpr * h)
        bl.endEncoding()
        cb.commit(); cb.waitUntilCompleted()
        let p = buf.contents().bindMemory(to: UInt8.self, capacity: bpr * h)
        var rgba = [UInt8](repeating: 255, count: bpr * h)
        for i in stride(from: 0, to: bpr * h, by: 4) { rgba[i] = p[i + 2]; rgba[i + 1] = p[i + 1]; rgba[i + 2] = p[i] }
        let space = p3 ? Self.colorSpace : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr, space: space,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return Still(image: img, rgba: rgba, gpuMs: (cb.gpuEndTime - cb.gpuStartTime) * 1000)
    }
}

// MARK: - the still cache

/// Stills keyed by everything the picture depends on, drawn off the main thread one at a time, newest wanted first
/// (the Good Flow cache's rules: a dropped request leaves "in flight"; an LRU byte budget; a purge generation).
@MainActor @Observable
final class BlobLookStillCache {
    static let shared = BlobLookStillCache()
    struct Key: Hashable { let inputs: BlobLookInputs; let wPx: Int; let hPx: Int; let scale: Double; let time: Double }

    private var results: [Key: CGImage] = [:]
    private(set) var generation = 0
    @ObservationIgnored private var order: [Key] = []
    @ObservationIgnored private var inFlight: Set<Key> = []
    @ObservationIgnored private var pending: [Key] = []
    @ObservationIgnored private var working = false
    @ObservationIgnored private let worker = DispatchQueue(label: "bloblook.stills", qos: .userInitiated)
    @ObservationIgnored var budgetBytes = 48 << 20
    @ObservationIgnored private(set) var drawn = 0
    @ObservationIgnored private(set) var gpuMsTotal = 0.0
    @ObservationIgnored private var memoryObserver: NSObjectProtocol?

    private init() {
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BlobLookStillCache.shared.purge() }
        }
    }

    func result(_ k: Key) -> CGImage? { results[k] }

    /// Snapshot stills (`blobLookSync`): drawn on the calling thread inside a view update, so they are kept apart from
    /// the observed results (no observed change during a body). A small LRU of their own.
    @ObservationIgnored private var syncResults: [Key: CGImage] = [:]
    @ObservationIgnored private var syncOrder: [Key] = []
    /// Snapshot callers keep their own pictures (MacCardPictures, the List's thumbnail cache): only a few here, for the
    /// repeated body evaluations of one ImageRenderer pass (review #4).
    @ObservationIgnored private let syncKeep = 8
    func renderNow(_ k: Key) -> CGImage? {
        if let r = syncResults[k] { return r }
        // sRGB-encoded and tagged sRGB: an ImageRenderer snapshot (the Mac card face) keeps the bytes it is given, and the
        // in-process Mac snapshot read P3 bytes as sRGB (+47–70 red on saturated slivers, blob pilot); every lobe colour is
        // inside sRGB, so the picture is the same.
        let u = BlobLookRenderer.uniforms(k.inputs, wPx: k.wPx, hPx: k.hPx, scale: k.scale, time: k.time, p3: false)
        guard let s = BlobLookRenderer.shared.renderStill(u, w: k.wPx, h: k.hPx, p3: false) else { return nil }
        drawn += 1; gpuMsTotal += s.gpuMs
        syncResults[k] = s.image; syncOrder.append(k)
        if syncOrder.count > syncKeep { syncResults[syncOrder.removeFirst()] = nil }
        return s.image
    }

    /// How many on-screen views wait for each pending key: a cancel drops the request only when none is left (review #6).
    @ObservationIgnored private var waiters: [Key: Int] = [:]

    func request(_ k: Key) {
        guard k.wPx > 1, k.hPx > 1 else { return }
        if results[k] != nil { touch(k); return }
        waiters[k, default: 0] += 1
        if inFlight.contains(k) {
            if let i = pending.firstIndex(of: k) { pending.remove(at: i); pending.append(k) }   // wanted again: to the front
            return
        }
        inFlight.insert(k); pending.append(k)
        pump()
    }
    func cancel(_ k: Key) {
        if let w = waiters[k] { if w > 1 { waiters[k] = w - 1; return }; waiters[k] = nil }
        guard let i = pending.firstIndex(of: k) else { return }
        pending.remove(at: i); inFlight.remove(k)
    }
    func purge() { results.removeAll(); order.removeAll(); syncResults.removeAll(); syncOrder.removeAll(); for k in pending { inFlight.remove(k) }; pending.removeAll(); waiters.removeAll(); generation &+= 1 }
    var pendingCount: Int { pending.count }
    var cachedBytes: Int { results.values.reduce(0) { $0 + $1.bytesPerRow * $1.height } }

    private func pump() {
        guard !working, let k = pending.popLast() else { return }
        working = true
        let u = BlobLookRenderer.uniforms(k.inputs, wPx: k.wPx, hPx: k.hPx, scale: k.scale, time: k.time)
        worker.async { [weak self] in
            let s = BlobLookRenderer.shared.renderStill(u, w: k.wPx, h: k.hPx)
            DispatchQueue.main.async {
                guard let self else { return }
                self.working = false
                self.inFlight.remove(k); self.waiters[k] = nil
                if let s { self.drawn += 1; self.gpuMsTotal += s.gpuMs; self.store(k, s.image) }
                self.pump()
            }
        }
    }
    private func touch(_ k: Key) { if let i = order.firstIndex(of: k) { order.remove(at: i) }; order.append(k) }
    private func store(_ k: Key, _ img: CGImage) {
        results[k] = img; touch(k)
        var bytes = cachedBytes
        while bytes > budgetBytes, order.count > 1 {
            let old = order.removeFirst()
            if let o = results.removeValue(forKey: old) { bytes -= o.bytesPerRow * o.height }
        }
    }
}
