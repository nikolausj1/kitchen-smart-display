// aquarium-render --app-bench: the tank exactly as the Apple TV app builds it (AquariumStage.assemble), timed
// frame by frame for the frame budget (docs/designs/aquarium.md, "Apple TV frame budget").
//
//   aquarium-render --app-bench [--quality appletv|tv|mac] [--size 1920x1080] [--aa 1|2|4] [--frames 90]
//                   [--at 24] [--drop 12] [--seed N] [--nofish] [--still out.jpg] [--upscale 3840x2160] [--layout A..E]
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
        case "mirrorSamples": q.mirrorSamples = Int(p[1]) ?? q.mirrorSamples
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
        case "reefDensity": q.reefDensity = Float(p[1]) ?? q.reefDensity
        default: print("AQ_Q: unknown \(p[0])")
        }
    }
    return q
}

func runAppBench() {
    var a = Array(CommandLine.arguments.dropFirst()).filter { $0 != "--app-bench" }
    var qname = "appletv", w = 1920, h = 1080, aa = -1, frames = 90, at = 24.0, seed: UInt64 = 20261111
    var drop: Double?, fish = true, still: String?, upscale: (Int, Int)?, layout: AquariumLayoutChoice?
    // round 4 (edges): --clip out.mp4 films the bench window exactly as the TV preset renders it; --present WxH
    // resamples each frame to the panel (bilinear, as the TV's compositor does: 1080p and 1440p drawables both end
    // up on a 3840 x 2160 panel); --crop x,y,w,h (in presented pixels) and --zoomk K enlarge a crop with
    // nearest-neighbour pixels so edge crawl is visible; --arrival picks the drop's arrival
    var presetName: String?
    var clip: String?, present: (Int, Int)?, crop: [Int] = [], zoomK = 1, arrival: AquariumSleeveDrop.Arrival = .lean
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
        case "--layout": layout = AquariumLayoutChoice(rawValue: next().uppercased())   // A..E instead of the seeded pick
        case "--clip": clip = next()
        case "--present": present = size(next())
        case "--crop": crop = next().split(separator: ",").compactMap { Int($0) }
        case "--zoomk": zoomK = max(1, Int(next()) ?? 1)
        case "--arrival": arrival = AquariumSleeveDrop.Arrival(rawValue: next()) ?? .lean
        case "--preset": presetName = next()   // integration: bench a swipe tank (AquariumTankPreset name)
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
    if aa < 0 { aa = cfg.quality.antialiasing }   // round 4: the preset's MSAA unless --aa says otherwise
    cfg.seed = seed
    cfg.fish = fish
    cfg.profile = true
    if let l = layout { var o = cfg.resolvedOptions; o.layout = l; cfg.options = o; print("layout: \(l.rawValue)") }
    if let pn = presetName {
        guard let p = AquariumTankPreset.named(pn) ?? AquariumTankPreset.catalog.first(where: { $0.name.lowercased().hasPrefix(pn.lowercased()) }) else { print("unknown preset \(pn)"); exit(2) }
        cfg.apply(p); print("preset: \(p.name)")
    }
    // live like the app (the sleeve prepares and plans off this thread, GPU work queued without waits);
    // AQ_LIVE=0 runs it the offline way (everything inside update, as the render tool does)
    cfg.live = ProcessInfo.processInfo.environment["AQ_LIVE"] != "0"
    let m0 = footprintMB()
    let stage = AquariumStage.assemble(device: device, config: cfg)
    let m1 = footprintMB()
    let aq = stage.scene
    if cfg.live { aq.liveCommandQueue = queue }
    if off.contains("silt") { stage.sleeve.siltEnabled = false }
    print(String(format: "build: %.2f s, footprint %.0f -> %.0f MB (+%.0f)", stage.buildSeconds, m0, m1, m1 - m0))
    if ProcessInfo.processInfo.environment["AQ_MEMREPORT"] != nil { memoryInventory(aq) }

    if let t = drop, !off.contains("sleeve") {
        let coverURL = root.appendingPathComponent("Resources/Aquarium/demo/cover_night_city.jpg")
        let cover = CGImageSourceCreateWithURL(coverURL as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        let s = Date()
        stage.sleeve.drop(AquariumSleeveDrop.Track(cover: cover, title: "Night Drive", artist: "Coastline"), at: t, arrival: arrival)
        print(String(format: "sleeve: drop() (art and sleeve build) %.0f ms", Date().timeIntervalSince(s) * 1000))
    }

    // Warm up to the bench window at 30 Hz, no main-pass rendering (the mirrors still render inside update).
    let start = max(0, at - Double(frames) / 30)
    var t = 0.0
    var worst = (0.0, 0.0), worstDrop = (0.0, 0.0)
    while t < start {
        let s = DispatchTime.now().uptimeNanoseconds
        aq.update(time: t)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6
        if ms > worst.0 && t > 1 { worst = (ms, t) }
        // the drop: from its time until the sleeve has landed and rests
        if let d = drop, t >= d - 0.05, t < d + 12, ms > worstDrop.0 { worstDrop = (ms, t) }
        t += 1.0 / 30
    }
    if aq.profiling { print("stats: " + aq.worstReport()) }
    if start > 0 { print(String(format: "warm-up (%@): worst update after the first second %.1f ms at t=%.2f; during the drop (its time to 12 s on) %.1f ms at t=%.2f", cfg.live ? "live" : "offline", worst.0, worst.1, worstDrop.0, worstDrop.1)) }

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
    // live like the app: a new sleeve's nodes are compiled for the main pass off the render thread too
    if cfg.live { aq.prepareForView = { [weak renderer] n in _ = renderer?.prepare(n, shouldAbortBlock: nil) } }
    // the FXAA post pass as the app puts it on (Quality.fxaa, no MSAA); AQ_FXAA=0 / 1 forces it off / on
    // round 4: the post pass as the app's view gets it (AquariumHost): FXAA + dither when the preset asks for FXAA
    // and has no MSAA, else dither alone (Quality.dither). AQ_FXAA=0 / 1 forces FXAA off / on, AQ_POST=none no pass.
    let env0 = ProcessInfo.processInfo.environment
    let wantFX = env0["AQ_FXAA"] == "1" || (cfg.quality.fxaa && aa <= 1 && env0["AQ_FXAA"] != "0")
    if env0["AQ_POST"] != "none" && (wantFX || cfg.quality.dither) {
        renderer.technique = AquariumFXAA.technique(device: device, fxaa: wantFX)
        print("post pass: \(wantFX ? "fxaa + dither" : "dither")\(renderer.technique == nil ? " FAILED" : "")")
    }
    let viewport = CGRect(x: 0, y: 0, width: w, height: h)
    let benchRepeat = Int(ProcessInfo.processInfo.environment["AQ_REPEAT"] ?? "1") ?? 1
    func frame(_ t: Double) -> (gpu: Double, update: Double, encode: Double) {
        let s0 = DispatchTime.now().uptimeNanoseconds
        aq.update(time: t)
        let s1 = DispatchTime.now().uptimeNanoseconds
        let cb = queue.makeCommandBuffer()!
        renderer.render(atTime: t, viewport: viewport, commandBuffer: cb, passDescriptor: pass)
        if still != nil || clip != nil, let bl = cb.makeBlitCommandEncoder() { bl.synchronize(resource: resolve); bl.endEncoding() }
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
    // AQ_GOVERNOR=seconds: the frame governor on the live path, wall clock, vsync at 30 Hz emulated; AQ_GPU_X=K renders
    // the main pass K times a frame (a slower GPU), AQ_SLOW_MS=ms sleeps in each update (a slower CPU)
    if let gs = Double(ProcessInfo.processInfo.environment["AQ_GOVERNOR"] ?? "") {
        runGovernorTest(aq: aq, renderer: renderer, queue: queue, device: device, w: w, h: h, t0: t, seconds: gs,
                        stage: stage, root: root, msaa: aa, presetFX: cfg.quality.fxaa)
        return
    }
    // Warm-up frames (pipelines compile, mirrors fill), then the profile starts clean.
    for i in 0..<3 { _ = frame(t + Double(i) / 30) }
    t += 3.0 / 30
    if ProcessInfo.processInfo.environment["AQ_AB"] != nil {
        runAB(aq: aq, renderer: renderer, queue: queue, device: device, w: w, h: h, t: t, frames: frames, basePass: pass)
        return
    }
    stage.profile?.reset()
    var gpu = [Double](), upd = [Double](), enc = [Double]()
    // --clip: frames to ffmpeg's stdin (BGRA), resampled to the panel, cropped, enlarged
    var ffmpeg: Process?, ffPipe: Pipe?
    var clipBuf = [UInt8]()
    if let out = clip {
        var vf = [String]()
        if let (pw, ph) = present, pw != w || ph != h { vf.append("scale=\(pw):\(ph):flags=bilinear") }
        if crop.count == 4 { vf.append("crop=\(crop[2]):\(crop[3]):\(crop[0]):\(crop[1])") }
        if zoomK > 1 { vf.append("scale=iw*\(zoomK):ih*\(zoomK):flags=neighbor") }
        vf.append("scale=trunc(iw/2)*2:trunc(ih/2)*2")
        let ff = Process()
        ff.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        ff.arguments = ["-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(w)x\(h)", "-framerate", "30", "-i", "-",
                        "-vf", vf.joined(separator: ","), "-c:v", "libx264", "-preset", "medium", "-crf", "18", "-pix_fmt", "yuv420p",
                        "-movflags", "+faststart", out]
        let pp = Pipe(); ff.standardInput = pp
        try? ff.run()
        ffmpeg = ff; ffPipe = pp
        clipBuf = [UInt8](repeating: 0, count: w * h * 4)
    }
    // AQ_DROP_EVERY=s: a new song every s seconds through the window (memory over many songs: the footprint is
    // printed every 30 s of scene time)
    let dropEvery = Double(ProcessInfo.processInfo.environment["AQ_DROP_EVERY"] ?? "") ?? 0
    let coverNames = ["cover_night_city", "cover_warm_abstract", "cover_pale_sky", "cover_busy_pattern"]
    var nextDrop = t + 1, songs = 0
    for i in 0..<frames {
        let ft = t + Double(i) / 30
        if dropEvery > 0, ft >= nextDrop {
            nextDrop += dropEvery; songs += 1
            let u = root.appendingPathComponent("Resources/Aquarium/demo/\(coverNames[songs % 4]).jpg")
            let img = CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            stage.sleeve.drop(AquariumSleeveDrop.Track(cover: img, title: "Song \(songs)", artist: "Demo"), at: ft + 0.05)
        }
        if dropEvery > 0 || ProcessInfo.processInfo.environment["AQ_MEM"] != nil, i % 900 == 0 { print(String(format: "memory: t=%.0f s, %d songs, footprint %.0f MB", ft, songs, footprintMB())) }
        // drained every frame, as the app's render thread does (without it SceneKit's autoreleased geometry data
        // piles up here and looks like a leak)
        let r = autoreleasepool { frame(ft) }
        gpu.append(r.gpu); upd.append(r.update); enc.append(r.encode)
        if let pp = ffPipe {
            resolve.getBytes(&clipBuf, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            clipBuf.withUnsafeBytes { pp.fileHandleForWriting.write(Data($0)) }
        }
    }
    if let ff = ffmpeg, let pp = ffPipe {
        try? pp.fileHandleForWriting.close(); ff.waitUntilExit()
        print(ff.terminationStatus == 0 ? "clip -> \(clip!)" : "ffmpeg failed")
    }
    let tEnd = t + Double(frames - 1) / 30
    // AQ_BENCH_WORST=N: the N slowest updates in the window, with their scene time (where a hitch comes from)
    if let nw = Int(ProcessInfo.processInfo.environment["AQ_BENCH_WORST"] ?? "") {
        let worstFrames = upd.enumerated().sorted { $0.element > $1.element }.prefix(nw)
        if aq.profiling { print("stats (window): " + aq.worstReport()) }
        print("worst updates: " + worstFrames.map { String(format: "%.1f ms at t=%.2f", $0.element, t + Double($0.offset) / 30) }.joined(separator: ", "))
    }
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
    if ProcessInfo.processInfo.environment["AQ_MIRROR_GPU"] != nil { print(AquariumSurfaceMirror.gpuReport()) }
    if ProcessInfo.processInfo.environment["AQ_STATS"] != nil {
        var tris = 0, calls = 0
        // (integration: a node under a hidden parent does not draw either)
        func shown(_ n: SCNNode) -> Bool { var c: SCNNode? = n; while let x = c { if x.isHidden || x.opacity <= 0 { return false }; c = x.parent }; return true }
        aq.scene.rootNode.enumerateHierarchy { nd, _ in
            guard let g = nd.geometry, shown(nd) else { return }
            for e in g.elements { tris += e.primitiveType == .triangles ? e.primitiveCount : 0 }
            calls += g.elements.count
        }
        print("stats: \(tris) triangles, \(calls) draw calls in the main pass")
        // by component (the child of waterRoot / airRoot / root the node hangs under)
        var by = [String: (Int, Int)]()
        for top in [aq.waterRoot, aq.airRoot, aq.scene.rootNode] {
            for c in top.childNodes where c !== aq.waterRoot && c !== aq.airRoot {
                var t = 0, k = 0
                c.enumerateHierarchy { nd, _ in
                    guard let g = nd.geometry, shown(nd) else { return }
                    for e in g.elements { t += e.primitiveType == .triangles ? e.primitiveCount : 0 }
                    k += g.elements.count
                }
                let key = c.name ?? "?"
                let o = by[key] ?? (0, 0); by[key] = (o.0 + t, o.1 + k)
            }
        }
        for (k, v) in by.sorted(by: { $0.value.0 > $1.value.0 }) where v.0 > 0 { print("stats:   \(k): \(v.0) tris, \(v.1) draws") }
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

// AQ_AB=1: paired A/B costs of the main pass. Every frame renders the same scene state once per variant
// (each the fastest of 3 back-to-back renders), switching one thing on the live scene, so a busy GPU (other
// work on the machine) hits every variant alike. Reported: the median per-frame difference to the baseline.
// The mirrors and the caustic compute render inside update (their own passes): measure them with AQ_OFF runs.
func runAB(aq: AquariumScene, renderer: SCNRenderer, queue: MTLCommandQueue, device: MTLDevice, w: Int, h: Int,
           t: Double, frames: Int, basePass: MTLRenderPassDescriptor) {
    let root = aq.scene.rootNode
    func nodes(_ pred: (String) -> Bool) -> [SCNNode] {
        var out = [SCNNode]()
        root.enumerateHierarchy { n, _ in if let nm = n.name, pred(nm) { out.append(n) } }
        return out
    }
    func hide(_ ns: [SCNNode]) -> (() -> Void, () -> Void) { ({ ns.forEach { $0.isHidden = true } }, { ns.forEach { $0.isHidden = false } }) }
    let cam = aq.cameraNode.camera!
    let key = root.childNode(withName: "lighting.key", recursively: true)?.light
    let bar = root.childNode(withName: "lighting.bar", recursively: true)?.light
    let shafts = nodes { $0.hasPrefix("water.shaft") }.sorted { $0.name! < $1.name! }
    // passes for other sample counts and sizes
    func makePass(samples: Int, pw: Int, ph: Int) -> MTLRenderPassDescriptor {
        func tex(_ f: MTLPixelFormat, _ s: Int) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: pw, height: ph, mipmapped: false)
            d.usage = [.renderTarget]; d.storageMode = .private
            if s > 1 { d.textureType = .type2DMultisample; d.sampleCount = s }
            return device.makeTexture(descriptor: d)!
        }
        let p = MTLRenderPassDescriptor()
        let res = tex(.bgra8Unorm_srgb, 1)
        p.colorAttachments[0].texture = samples > 1 ? tex(.bgra8Unorm_srgb, samples) : res
        p.colorAttachments[0].loadAction = .clear
        if samples > 1 { p.colorAttachments[0].resolveTexture = res; p.colorAttachments[0].storeAction = .multisampleResolve }
        else { p.colorAttachments[0].storeAction = .store }
        p.depthAttachment.texture = tex(.depth32Float, samples)
        p.depthAttachment.loadAction = .clear; p.depthAttachment.storeAction = .dontCare; p.depthAttachment.clearDepth = 1
        return p
    }
    let msaa2 = makePass(samples: 2, pw: w, ph: h), msaa4 = makePass(samples: 4, pw: w, ph: h)
    struct V { let name: String; let on: () -> Void; let off: () -> Void; var pass: MTLRenderPassDescriptor? = nil; var size: (Int, Int)? = nil }
    var vs: [V] = [V(name: "baseline", on: {}, off: {})]
    func add(_ name: String, _ p: (() -> Void, () -> Void)) { vs.append(V(name: name, on: p.0, off: p.1)) }
    add("no shafts (all sheets)", hide(shafts))
    if shafts.count > 8 { add("shafts: 8 sheets", hide(Array(shafts.dropFirst(8)))) }
    add("no motes (water.particles)", hide(nodes { $0 == "water.particles" }))
    add("no surface underside", hide(nodes { $0 == "water.surfaceUnderside" }))
    add("no plants (all)", hide(nodes { $0 == "plants" }))
    add("no hardscape (all)", hide(nodes { $0 == "hardscape" }))
    add("no fish (all)", hide(nodes { $0.hasPrefix("fish.") }))
    add("no sleeves + silt", hide(nodes { $0 == "sleeveDrop" }))
    add("no silt only", hide(nodes { $0 == "sleeve.silt" }))
    add("no bubbles (equipment)", hide(nodes { $0 == "equipment.bubbles" }))
    let ssao = cam.screenSpaceAmbientOcclusionIntensity
    if ssao > 0 { add("no SSAO", ({ cam.screenSpaceAmbientOcclusionIntensity = 0 }, { cam.screenSpaceAmbientOcclusionIntensity = ssao })) }
    else { add("SSAO on", ({ cam.screenSpaceAmbientOcclusionIntensity = 0.7; cam.screenSpaceAmbientOcclusionRadius = 2.5 }, { cam.screenSpaceAmbientOcclusionIntensity = 0 })) }
    if !cam.wantsDepthOfField {
        add("DOF on", ({ cam.wantsDepthOfField = true; cam.focusDistance = 362; cam.fStop = 0.0012; cam.focalBlurSampleCount = 12 }, { cam.wantsDepthOfField = false }))
    } else { add("no DOF", ({ cam.wantsDepthOfField = false }, { cam.wantsDepthOfField = true })) }
    let bloom = cam.bloomIntensity
    if bloom > 0 { add("no bloom", ({ cam.bloomIntensity = 0 }, { cam.bloomIntensity = bloom })) }
    if let k = key {
        let g = k.gobo?.contents
        add("no caustic gobo", ({ k.gobo?.contents = nil }, { k.gobo?.contents = g }))
        let sc = k.shadowSampleCount
        add("key shadow 8 taps (from \(sc))", ({ k.shadowSampleCount = 8 }, { k.shadowSampleCount = sc }))
        add("key shadow 4 taps", ({ k.shadowSampleCount = 4 }, { k.shadowSampleCount = sc }))
        add("no key shadow", ({ k.castsShadow = false }, { k.castsShadow = true }))
    }
    if let b = bar { let i = b.intensity; add("no area light (bar)", ({ b.intensity = 0 }, { b.intensity = i })) }
    let env = aq.scene.lightingEnvironment.intensity
    _ = env
    vs.append(V(name: "MSAA 2x", on: {}, off: {}, pass: msaa2))
    vs.append(V(name: "MSAA 4x", on: {}, off: {}, pass: msaa4))
    // round 4: the anti-aliasing options (the baseline runs without a technique when AQ_FXAA=0)
    let tech = renderer.technique
    let fx = AquariumFXAA.technique(device: device)
    if tech == nil {
        vs.append(V(name: "FXAA", on: { renderer.technique = fx }, off: { renderer.technique = nil }))
        vs.append(V(name: "MSAA 4x + FXAA", on: { renderer.technique = fx }, off: { renderer.technique = nil }, pass: msaa4))
    }
    if let extra = ProcessInfo.processInfo.environment["AQ_AB_MSAA_SIZES"] {
        for s in extra.split(separator: ",") {
            let p = s.split(separator: "x").compactMap { Int($0) }
            guard p.count == 3 else { continue }
            vs.append(V(name: "size \(p[0])x\(p[1]) MSAA \(p[2])x", on: {}, off: {}, pass: makePass(samples: p[2], pw: p[0], ph: p[1]), size: (p[0], p[1])))
        }
    }
    if let extra = ProcessInfo.processInfo.environment["AQ_AB_SIZES"] {
        for s in extra.split(separator: ",") {
            let p = s.split(separator: "x").compactMap { Int($0) }
            guard p.count == 2 else { continue }
            vs.append(V(name: "size \(p[0])x\(p[1])", on: {}, off: {}, pass: makePass(samples: 1, pw: p[0], ph: p[1]), size: (p[0], p[1])))
        }
    }

    func gpu(_ tt: Double, _ p: MTLRenderPassDescriptor, _ size: (Int, Int)) -> Double {
        var cbs = [MTLCommandBuffer]()
        for _ in 0..<3 {
            let cb = queue.makeCommandBuffer()!
            renderer.render(atTime: tt, viewport: CGRect(x: 0, y: 0, width: size.0, height: size.1), commandBuffer: cb, passDescriptor: p)
            cb.commit(); cbs.append(cb)
        }
        cbs.last!.waitUntilCompleted()
        return cbs.map { ($0.gpuEndTime - $0.gpuStartTime) * 1000 }.min()!
    }
    var res = [[Double]](repeating: [], count: vs.count)
    for i in 0..<frames {
        let tt = t + Double(i) / 30
        aq.update(time: tt)
        // a throwaway render first: the first render after an update carries the per-frame uploads (motes,
        // bubbles, silt geometry), which would otherwise all be charged to the baseline
        _ = gpu(tt, basePass, (w, h))
        for (j, v) in vs.enumerated() {
            // flush: without a run loop, SceneKit only sees model-tree changes at an explicit commit
            v.on(); SCNTransaction.flush()
            res[j].append(gpu(tt, v.pass ?? basePass, v.size ?? (w, h)))
            v.off(); SCNTransaction.flush()
        }
    }
    func med(_ a: [Double]) -> Double { let s = a.sorted(); return s[s.count / 2] }
    let base = res[0]
    print(String(format: "ab: %dx%d, %d frames, baseline main pass p50 %.2f ms (min %.2f)", w, h, frames, med(base), base.min()!))
    for (j, v) in vs.enumerated() where j > 0 {
        let d = zip(res[j], base).map { $0 - $1 }
        // min: the least-contended sample of each (robust when other work shares the GPU)
        print(String(format: "ab: %-32@ p50 %6.2f ms   delta %+6.2f ms   min %6.2f   delta-min %+6.2f", v.name as NSString,
                     med(res[j]), med(d), res[j].min()!, res[j].min()! - base.min()!))
    }
}


func runGovernorTest(aq: AquariumScene, renderer: SCNRenderer, queue: MTLCommandQueue, device: MTLDevice, w: Int, h: Int, t0: Double, seconds: Double,
                     stage: AquariumStage, root: URL, msaa: Int, presetFX: Bool) {
    let env = ProcessInfo.processInfo.environment
    let gpuX = max(1, Int(env["AQ_GPU_X"] ?? "1") ?? 1)
    let slow = Double(env["AQ_SLOW_MS"] ?? "0") ?? 0
    let gov = AquariumFrameGovernor(targetFPS: 30, pinned: env["AQ_TIER"].flatMap { Int($0) })
    if let p = gov.pinned { aq.applyPerformanceTier(p) }
    var passes = [Int: MTLRenderPassDescriptor]()
    // round 4: the pass follows the governor's anti-aliasing for the tier (MSAA samples), as the app's view does
    func pass(_ pw: Int, _ ph: Int, _ samples: Int) -> MTLRenderPassDescriptor {
        if let p = passes[pw * 8 + samples] { return p }
        func tex(_ f: MTLPixelFormat, _ n: Int) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: pw, height: ph, mipmapped: false)
            d.usage = [.renderTarget]; d.storageMode = .private
            if n > 1 { d.textureType = .type2DMultisample; d.sampleCount = n }
            return device.makeTexture(descriptor: d)!
        }
        let p = MTLRenderPassDescriptor()
        let res = tex(.bgra8Unorm_srgb, 1)
        p.colorAttachments[0].texture = samples > 1 ? tex(.bgra8Unorm_srgb, samples) : res
        p.colorAttachments[0].loadAction = .clear
        if samples > 1 { p.colorAttachments[0].resolveTexture = res; p.colorAttachments[0].storeAction = .multisampleResolve }
        else { p.colorAttachments[0].storeAction = .store }
        p.depthAttachment.texture = tex(.depth32Float, samples); p.depthAttachment.loadAction = .clear; p.depthAttachment.storeAction = .dontCare
        passes[pw * 8 + samples] = p
        return p
    }
    let fxTech = AquariumFXAA.technique(device: device)
    let basePost = renderer.technique   // the preset's own post pass (dither, or FXAA + dither)
    let dropEvery = Double(env["AQ_DROP_EVERY"] ?? "") ?? 0
    let coverNames = ["cover_night_city", "cover_warm_abstract", "cover_pale_sky", "cover_busy_pattern"]
    var nextDrop = t0 + 2, songs = 0
    var missed = 0, frames = 0, worstWork = (0.0, 0.0), worstUpd = (0.0, 0.0), worstInterval = (0.0, 0.0)
    var slowFrames = [(Double, Double, Double)]()
    // round 4: compile the pipelines for every anti-aliasing the governor can pick (a sample count SceneKit has
    // not drawn with yet costs it 1 to 1.5 s of compiling at the tier change), as the app's host does while the
    // tank is still hidden. AQ_NO_AA_WARM=1 skips it (to see the stall).
    if env["AQ_NO_AA_WARM"] == nil {
        let w0 = DispatchTime.now().uptimeNanoseconds
        for tier in [6, 5, 0] {
            let a = AquariumFrameGovernor.antialiasing(tier: tier, preset: msaa, presetFXAA: presetFX)
            renderer.technique = a.fxaa ? fxTech : basePost
            for _ in 0..<2 {
                let cb = queue.makeCommandBuffer()!
                renderer.render(atTime: t0, viewport: CGRect(x: 0, y: 0, width: w, height: h), commandBuffer: cb, passDescriptor: pass(w, h, a.msaa))
                cb.commit(); cb.waitUntilCompleted()
            }
        }
        print(String(format: "anti-aliasing warm-up (MSAA 1 + FXAA, 2, %d): %.0f ms", msaa, Double(DispatchTime.now().uptimeNanoseconds - w0) / 1e6))
    }
    print("governor test: \(Int(seconds)) s wall clock, main pass x\(gpuX), update sleep \(slow) ms")
    let wall0 = DispatchTime.now().uptimeNanoseconds
    var clock = t0, last = wall0, nextLog = 10.0
    var updEMA = 0.0
    while true {
        let now0 = DispatchTime.now().uptimeNanoseconds
        let el = Double(now0 - wall0) / 1e9
        if el > seconds { break }
        let scale = AquariumFrameGovernor.renderScale(tier: gov.tier).map { Double($0) / 0.5 } ?? 1
        let pw = Int(Double(w) * scale), ph = Int(Double(h) * scale)
        let aaT = AquariumFrameGovernor.antialiasing(tier: gov.tier, preset: msaa, presetFXAA: presetFX)
        if dropEvery > 0, clock >= nextDrop {
            nextDrop += dropEvery; songs += 1
            let u = root.appendingPathComponent("Resources/Aquarium/demo/\(coverNames[songs % 4]).jpg")
            let img = CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            stage.sleeve.drop(AquariumSleeveDrop.Track(cover: img, title: "Song \(songs)", artist: "Demo"), at: clock + 0.05)
        }
        aq.update(time: clock)
        if slow > 0 { usleep(useconds_t(slow * 1000)) }
        let u1 = DispatchTime.now().uptimeNanoseconds
        let upd = Double(u1 - now0) / 1e6
        updEMA = updEMA == 0 ? upd : updEMA * 0.9 + upd * 0.1
        var last_cb: MTLCommandBuffer?
        renderer.technique = aaT.fxaa ? fxTech : basePost
        for _ in 0..<gpuX {
            let cb = queue.makeCommandBuffer()!
            renderer.render(atTime: clock, viewport: CGRect(x: 0, y: 0, width: pw, height: ph), commandBuffer: cb, passDescriptor: pass(pw, ph, aaT.msaa))
            cb.commit(); last_cb = cb
        }
        let enc = Double(DispatchTime.now().uptimeNanoseconds - u1) / 1e6
        last_cb?.waitUntilCompleted()
        // vsync: the next frame starts on the next 33.3 ms boundary after the work is done
        let done = DispatchTime.now().uptimeNanoseconds
        let work = Double(done - now0) / 1e9
        let slots = max(1, ceil(work / (1.0 / 30) - 1e-3))
        let target = now0 + UInt64(slots / 30 * 1e9)
        if target > done { usleep(useconds_t(Double(target - done) / 1000)) }
        let t = DispatchTime.now().uptimeNanoseconds
        let interval = Double(t - last) / 1e9
        last = t
        clock += min(0.1, interval)
        let elapsed = Double(t - wall0) / 1e9
        // round 4: the worst frames (a frame over one vsync is a visible hitch), after the first 8 s (pipelines)
        if elapsed > 8 {
            frames += 1
            if interval > 1.5 / 30 { missed += 1; slowFrames.append((elapsed, interval * 1000, upd)) }
            if work * 1000 > worstWork.0 { worstWork = (work * 1000, elapsed) }
            if upd > worstUpd.0 { worstUpd = (upd, elapsed) }
            if interval * 1000 > worstInterval.0 { worstInterval = (interval * 1000, elapsed) }
        }
        if let nt = gov.frame(time: elapsed, interval: interval, cpuMs: upd + enc) {
            if nt <= AquariumFrameGovernor.lastSceneTier || gov.tier >= AquariumFrameGovernor.lastSceneTier { aq.applyPerformanceTier(min(nt, AquariumFrameGovernor.lastSceneTier)) }
            print(String(format: "governor: t=%5.1f s -> tier %d (%@) at %.1f fps", elapsed, nt, AquariumFrameGovernor.tierNames[nt], gov.fps))
        }
        if elapsed >= nextLog { nextLog += 10; print(String(format: "governor: t=%5.1f s ", elapsed) + gov.summary(updateMs: updEMA) + String(format: ", drawable %dx%d, MSAA %d, FXAA %@", pw, ph, aaT.msaa, aaT.fxaa ? "on" : "off")) }
    }
    print(String(format: "governor result: %d frames after 8 s, %d songs, %d missed a vsync (%.2f%%); worst frame work %.1f ms at %.0f s, worst interval %.1f ms at %.0f s, worst update %.1f ms at %.0f s",
                 frames, songs, missed, 100 * Double(missed) / Double(max(1, frames)), worstWork.0, worstWork.1, worstInterval.0, worstInterval.1, worstUpd.0, worstUpd.1))
    if !slowFrames.isEmpty { print("missed: " + slowFrames.prefix(40).map { String(format: "%.1fs %.0fms (upd %.1f)", $0.0, $0.1, $0.2) }.joined(separator: ", ")) }
    if aq.profiling { print("stats: " + aq.worstReport()) }
}


// AQ_MEMREPORT=1 (round 4): what the scene holds, by kind and by node. Textures: CGImage contents as SceneKit
// will upload them (RGBA8 plus mips, about w x h x 4 x 1.33; the CPU copy SceneKit keeps of an image is on top),
// MTLTextures by allocatedSize. Geometry: the sources' data. Shared contents are counted once.
func memoryInventory(_ aq: AquariumScene) {
    var seen = Set<ObjectIdentifier>()
    var tex = [(String, Double, String)]()      // owner, MB, description
    var geo = [String: Double]()
    func top(_ n: SCNNode) -> String {
        var c: SCNNode? = n; var name = n.name ?? "?"
        while let p = c?.parent, p !== aq.waterRoot, p !== aq.airRoot, p !== aq.scene.rootNode { c = p; name = p.name ?? name }
        return c?.name ?? name
    }
    func add(_ contents: Any?, owner: String, what: String) {
        guard let c = contents else { return }
        let o = c as AnyObject
        guard !seen.contains(ObjectIdentifier(o)) else { return }
        seen.insert(ObjectIdentifier(o))
        if CFGetTypeID(o) == CGImage.typeID {
            let img = c as! CGImage
            tex.append((owner, Double(img.width * img.height * 4) * 1.333 / 1_048_576, "\(what) CGImage \(img.width)x\(img.height)"))
        } else if let t = o as? MTLTexture {
            tex.append((owner, Double(t.allocatedSize) / 1_048_576, "\(what) MTLTexture \(t.width)x\(t.height) \(t.pixelFormat.rawValue) mips \(t.mipmapLevelCount)"))
        }
    }
    aq.scene.rootNode.enumerateHierarchy { n, _ in
        let owner = top(n)
        if let g = n.geometry, !seen.contains(ObjectIdentifier(g)) {
            seen.insert(ObjectIdentifier(g))
            var b = g.sources.reduce(0) { $0 + $1.data.count }
            b += g.elements.reduce(0) { $0 + $1.data.count }
            geo[owner, default: 0] += Double(b) / 1_048_576
        }
        for m in n.geometry?.materials ?? [] {
            let props: [(String, SCNMaterialProperty)] = [("diffuse", m.diffuse), ("normal", m.normal), ("roughness", m.roughness), ("metalness", m.metalness),
                ("ao", m.ambientOcclusion), ("emission", m.emission), ("transparent", m.transparent), ("specular", m.specular), ("multiply", m.multiply),
                ("displacement", m.displacement), ("clearCoatNormal", m.clearCoatNormal)]
            for (k, p) in props { add(p.contents, owner: owner, what: k) }
            for key in ["aq_mirror", "sl_coat", "sl_caus", "aq_caus", "aq_dent", "aq_grain", "aq_detailTex"] {
                if let p = m.value(forKey: key) as? SCNMaterialProperty { add(p.contents, owner: owner, what: key) }
            }
        }
        if let l = n.light { add(l.gobo?.contents, owner: owner, what: "gobo") }
    }
    let texSum = tex.reduce(0) { $0 + $1.1 }, geoSum = geo.values.reduce(0, +)
    print(String(format: "memreport: textures %.1f MB in %d (counted once), geometry %.1f MB", texSum, tex.count, geoSum))
    var byOwner = [String: Double]()
    for t in tex { byOwner[t.0, default: 0] += t.1 }
    for (k, v) in byOwner.sorted(by: { $0.value > $1.value }).prefix(14) { print(String(format: "memreport:   textures %-22@ %6.1f MB", k as NSString, v)) }
    for t in tex.sorted(by: { $0.1 > $1.1 }).prefix(25) { print(String(format: "memreport:   %6.1f MB  %@  (%@)", t.1, t.2, t.0)) }
    for (k, v) in geo.sorted(by: { $0.value > $1.value }).prefix(12) { print(String(format: "memreport:   geometry %-22@ %6.1f MB", k as NSString, v)) }
}
