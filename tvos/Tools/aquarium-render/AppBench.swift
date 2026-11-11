// aquarium-render --app-bench: the tank exactly as the Apple TV app builds it (AquariumStage.assemble), timed
// frame by frame for the frame budget (docs/designs/aquarium.md, "Apple TV frame budget").
//
//   aquarium-render --app-bench [--quality appletv|tv|mac] [--size 1920x1080] [--aa 1|2|4] [--frames 90]
//                   [--at 24] [--drop 12] [--seed N] [--nofish] [--still out.jpg] [--upscale 3840x2160]
//
// GPU time is the main pass's command buffer (gpuEndTime - gpuStartTime): SceneKit encodes the whole frame
// (shadows, opaque, transparent, SSAO, DOF, bloom, tone map) into the buffer it is handed. The mirror passes
// and the caustic compute run inside `AquariumScene.update` on their own queues and wait for the GPU there,
// so their cost shows up in the update time, not in the GPU column. Effects switch off with the usual
// AQ_OFF list; AQ_Q=key=value,... overrides any Quality field for experiments.
import Foundation
import SceneKit
import Metal
import ImageIO
import UniformTypeIdentifiers
import Aquarium

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
}

func benchQuality(_ name: String) -> AquariumScene.Quality {
    var q: AquariumScene.Quality
    switch name {
    case "mac": q = .mac
    case "tv1": q = .appleTVRound1   // the preset before the round 2 budget
    default: q = .appleTV
    }
    for k in (ProcessInfo.processInfo.environment["AQ_OFF"] ?? "").split(separator: ",") {
        switch k {
        case "shafts": q.shafts = false
        case "particles": q.particles = 0
        case "mirrors": q.mirrors = false
        case "gobo": q.causticGobo = false
        case "ao": q.ambientOcclusion = false
        case "dof": q.depthOfField = false
        case "surface": q.surfaceMirror = false
        case "bloom": q.bloom = false
        case "silt", "fish", "sleeve": break
        default: print("AQ_OFF: unknown \(k)")
        }
    }
    for kv in (ProcessInfo.processInfo.environment["AQ_Q"] ?? "").split(separator: ",") {
        let p = kv.split(separator: "=").map(String.init)
        guard p.count == 2 else { continue }
        let b = p[1] == "1" || p[1] == "true"
        switch p[0] {
        case "mirrorWidth": q.mirrorWidth = Int(p[1]) ?? q.mirrorWidth
        case "mirrorRefreshInterval": q.mirrorRefreshInterval = Int(p[1]) ?? q.mirrorRefreshInterval
        case "particles": q.particles = Int(p[1]) ?? q.particles
        case "causticSize": q.causticSize = Int(p[1]) ?? q.causticSize
        case "plantDensity": q.plantDensity = Float(p[1]) ?? q.plantDensity
        case "shaftSheets": q.shaftSheets = Int(p[1]) ?? q.shaftSheets
        case "shadowMapSize": q.shadowMapSize = Int(p[1]) ?? q.shadowMapSize
        case "shadowSamples": q.shadowSamples = Int(p[1]) ?? q.shadowSamples
        case "sideMirrors": q.mirrors = b
        case "surfaceMirror": q.surfaceMirror = b
        case "ao": q.ambientOcclusion = b
        case "dof": q.depthOfField = b
        case "bloom": q.bloom = b
        default: print("AQ_Q: unknown \(p[0])")
        }
    }
    return q
}

func runAppBench() {
    var a = Array(CommandLine.arguments.dropFirst()).filter { $0 != "--app-bench" }
    var qname = "appletv", w = 1920, h = 1080, aa = 1, frames = 90, at = 24.0, seed: UInt64 = 20261111
    var drop: Double?, fish = true, still: String?, upscale: (Int, Int)?
    func next() -> String { a.isEmpty ? "" : a.removeFirst() }
    func size(_ s: String) -> (Int, Int) { let p = s.split(separator: "x").compactMap { Int($0) }; return p.count == 2 ? (p[0], p[1]) : (1920, 1080) }
    while !a.isEmpty {
        switch a.removeFirst() {
        case "--quality": qname = next()
        case "--size": (w, h) = size(next())
        case "--aa": aa = Int(next()) ?? 1
        case "--frames": frames = Int(next()) ?? 90
        case "--at": at = Double(next()) ?? 24
        case "--drop": drop = Double(next())
        case "--seed": seed = UInt64(next()) ?? seed
        case "--nofish": fish = false
        case "--still": still = next()
        case "--upscale": upscale = size(next())
        default: print("app-bench: unknown argument"); exit(2)
        }
    }
    let off = (ProcessInfo.processInfo.environment["AQ_OFF"] ?? "").split(separator: ",").map(String.init)
    if off.contains("fish") { fish = false }
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { print("no Metal"); exit(1) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    AquariumAssets.searchPaths = [root.appendingPathComponent("Resources/Aquarium")]
    AquariumFishAssets.baseURL = root.appendingPathComponent("Resources/Aquarium/fish")

    var cfg = AquariumStageConfig()
    cfg.quality = benchQuality(qname)
    cfg.seed = seed
    cfg.fish = fish
    cfg.profile = true
    let m0 = footprintMB()
    let stage = AquariumStage.assemble(device: device, config: cfg)
    let m1 = footprintMB()
    let aq = stage.scene
    print(String(format: "build: %.2f s, footprint %.0f -> %.0f MB (+%.0f)", stage.buildSeconds, m0, m1, m1 - m0))

    if let t = drop, !off.contains("sleeve") {
        let coverURL = root.appendingPathComponent("Resources/Aquarium/demo/cover_night_city.jpg")
        let cover = CGImageSourceCreateWithURL(coverURL as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        let s = Date()
        stage.sleeve.drop(AquariumSleeveDrop.Track(cover: cover, title: "Night Drive", artist: "Coastline"), at: t, arrival: .lean)
        print(String(format: "sleeve: drop() (art and sleeve build) %.0f ms", Date().timeIntervalSince(s) * 1000))
    }

    // Warm up to the bench window at 30 Hz, no main-pass rendering (the mirrors still render inside update).
    let start = max(0, at - Double(frames) / 30)
    var t = 0.0
    var worst = (0.0, 0.0)
    while t < start {
        let s = DispatchTime.now().uptimeNanoseconds
        aq.update(time: t)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6
        if ms > worst.0 { worst = (ms, t) }
        t += 1.0 / 30
    }
    if start > 0 { print(String(format: "warm-up: worst update %.1f ms at t=%.2f", worst.0, worst.1)) }

    // Targets: MSAA colour + depth, resolved into a single-sample texture we can read back.
    func tex(_ fmt: MTLPixelFormat, samples: Int, usage: MTLTextureUsage, shared: Bool = false) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: w, height: h, mipmapped: false)
        d.usage = usage
        d.storageMode = shared ? .managed : .private
        if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples; d.storageMode = .private }
        return device.makeTexture(descriptor: d)!
    }
    let resolve = tex(.bgra8Unorm_srgb, samples: 1, usage: [.renderTarget, .shaderRead], shared: true)
    let color = aa > 1 ? tex(.bgra8Unorm_srgb, samples: aa, usage: [.renderTarget]) : resolve
    let depth = tex(.depth32Float, samples: aa, usage: [.renderTarget])
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = color
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    if aa > 1 { pass.colorAttachments[0].resolveTexture = resolve; pass.colorAttachments[0].storeAction = .multisampleResolve }
    else { pass.colorAttachments[0].storeAction = .store }
    pass.depthAttachment.texture = depth
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 1

    let renderer = SCNRenderer(device: device, options: nil)
    renderer.scene = aq.scene
    renderer.pointOfView = aq.cameraNode
    renderer.isJitteringEnabled = false
    let viewport = CGRect(x: 0, y: 0, width: w, height: h)
    let benchRepeat = Int(ProcessInfo.processInfo.environment["AQ_REPEAT"] ?? "1") ?? 1
    func frame(_ t: Double) -> (gpu: Double, update: Double, encode: Double) {
        let s0 = DispatchTime.now().uptimeNanoseconds
        aq.update(time: t)
        let s1 = DispatchTime.now().uptimeNanoseconds
        let cb = queue.makeCommandBuffer()!
        renderer.render(atTime: t, viewport: viewport, commandBuffer: cb, passDescriptor: pass)
        if still != nil, let bl = cb.makeBlitCommandEncoder() { bl.synchronize(resource: resolve); bl.endEncoding() }
        cb.commit()
        let s2 = DispatchTime.now().uptimeNanoseconds
        // AQ_REPEAT=N: render the same frame N - 1 more times back to back, so the GPU stays busy and its
        // clock stays up (a lone frame per update lets it idle and down-clock: noisy, pessimistic numbers).
        // The frame's GPU time is the fastest of the N.
        var cbs = [cb]
        for _ in 1..<max(1, benchRepeat) {
            let c2 = queue.makeCommandBuffer()!
            renderer.render(atTime: t, viewport: viewport, commandBuffer: c2, passDescriptor: pass)
            c2.commit()
            cbs.append(c2)
        }
        cbs.last!.waitUntilCompleted()
        let g = cbs.map { ($0.gpuEndTime - $0.gpuStartTime) * 1000 }.min()!
        return (g, Double(s1 - s0) / 1e6, Double(s2 - s1) / 1e6)
    }
    // Warm-up frames (pipelines compile, mirrors fill), then the profile starts clean.
    for i in 0..<3 { _ = frame(t + Double(i) / 30) }
    t += 3.0 / 30
    stage.profile?.reset()
    var gpu = [Double](), upd = [Double](), enc = [Double]()
    for i in 0..<frames {
        let r = frame(t + Double(i) / 30)
        gpu.append(r.gpu); upd.append(r.update); enc.append(r.encode)
    }
    let tEnd = t + Double(frames - 1) / 30
    // The caustic compute alone (it runs inside update and waits for the GPU).
    var caus = 0.0
    if let c = aq.caustics {
        let s = DispatchTime.now().uptimeNanoseconds
        for i in 0..<20 { c.update(time: tEnd + Double(i) / 30) }
        caus = Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6 / 20
    }
    func stat(_ v: [Double]) -> String {
        let s = v.sorted()
        let mean = v.reduce(0, +) / Double(max(1, v.count))
        return String(format: "mean %6.2f  p50 %6.2f  p95 %6.2f  max %6.2f", mean, s[s.count / 2], s[min(s.count - 1, Int(Double(s.count) * 0.95))], s.last ?? 0)
    }
    let p = stage.profile!
    let n = Double(max(1, p.frames))
    print("config: quality=\(qname) size=\(w)x\(h) aa=\(aa) fish=\(fish) seed=\(seed) off=\(off.joined(separator: ",")) Q=\(ProcessInfo.processInfo.environment["AQ_Q"] ?? "")")
    print("gpu ms:    " + stat(gpu))
    print("update ms: " + stat(upd))
    print("encode ms: " + stat(enc))
    print(String(format: "update split ms: plants %.2f  fish %.2f  sleeve %.2f  caustics %.2f  rest %.2f",
                 p.plants / n, p.fish / n, p.sleeve / n, caus,
                 upd.reduce(0, +) / Double(upd.count) - (p.plants + p.fish + p.sleeve) / n - caus))
    print(String(format: "footprint after frames: %.0f MB", footprintMB()))
    if ProcessInfo.processInfo.environment["AQ_STATS"] != nil {
        var tris = 0, calls = 0
        aq.scene.rootNode.enumerateHierarchy { nd, _ in
            guard let g = nd.geometry, !nd.isHidden else { return }
            for e in g.elements { tris += e.primitiveType == .triangles ? e.primitiveCount : 0 }
            calls += g.elements.count
        }
        print("stats: \(tris) triangles, \(calls) draw calls in the main pass")
    }

    if let out = still {
        // read the last frame back
        var px = [UInt8](repeating: 0, count: w * h * 4)
        resolve.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info.rawValue),
              var img = ctx.makeImage() else { print("readback failed"); exit(1) }
        if let (uw, uh) = upscale, uw != w {
            // the TV's scaler, approximated by a high-quality (Lanczos-like) resample
            let up = CGContext(data: nil, width: uw, height: uh, bitsPerComponent: 8, bytesPerRow: uw * 4, space: cs,
                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            up.interpolationQuality = .high
            up.draw(img, in: CGRect(x: 0, y: 0, width: uw, height: uh))
            img = up.makeImage()!
        }
        let jpg = out.lowercased().hasSuffix(".jpg")
        let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, (jpg ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, img, jpg ? [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary : nil)
        CGImageDestinationFinalize(dst)
        print(String(format: "still t=%.2f -> %@", tEnd, out))
    }
}
