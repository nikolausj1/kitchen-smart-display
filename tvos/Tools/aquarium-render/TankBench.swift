// aquarium-render tank presets (round 4): stills of each preset in each mood, a filmed tank change, and the
// swap memory bench. The stage is built exactly as the app builds a new tank (`AquariumStage.assembleForSwap`).
//
//   aquarium-render --preset "Stone Garden" [--mood Dusk|all] [--at 10] --out dir/   stills (jpg) of one preset
//   aquarium-render --preset all --mood all --out dir/                               every preset in every mood
//   aquarium-render --swap-clip "Cardinal Stream,Moon Pool" --out swap.mp4           a tank change, filmed
//   aquarium-render --swap-bench 20                                                  swap 20 times, footprint per swap
//   common: [--quality tv|mac] (tv) [--size 1920x1080] [--cover file.jpg] [--crf 27]
//
// The tv preset renders as the app does (no MSAA, the FXAA pass); mac uses 4x MSAA.
import Foundation
import SceneKit
import Metal
import ImageIO
import UniformTypeIdentifiers
import Aquarium

private final class Offscreen {
    let device: MTLDevice, queue: MTLCommandQueue
    let renderer: SCNRenderer
    let w: Int, h: Int
    let pass = MTLRenderPassDescriptor()
    let resolve: MTLTexture
    init(device: MTLDevice, w: Int, h: Int, aa: Int, fxaa: Bool) {
        self.device = device; self.w = w; self.h = h
        queue = device.makeCommandQueue()!
        func tex(_ fmt: MTLPixelFormat, samples: Int, usage: MTLTextureUsage, shared: Bool = false) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: w, height: h, mipmapped: false)
            d.usage = usage
            d.storageMode = shared ? .managed : .private
            if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples; d.storageMode = .private }
            return device.makeTexture(descriptor: d)!
        }
        resolve = tex(.bgra8Unorm_srgb, samples: 1, usage: [.renderTarget, .shaderRead], shared: true)
        let color = aa > 1 ? tex(.bgra8Unorm_srgb, samples: aa, usage: [.renderTarget]) : resolve
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        if aa > 1 { pass.colorAttachments[0].resolveTexture = resolve; pass.colorAttachments[0].storeAction = .multisampleResolve }
        else { pass.colorAttachments[0].storeAction = .store }
        pass.depthAttachment.texture = tex(.depth32Float, samples: aa, usage: [.renderTarget])
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        renderer = SCNRenderer(device: device, options: nil)
        renderer.isJitteringEnabled = false
        if fxaa && aa <= 1 { renderer.technique = AquariumFXAA.technique(device: device) }
    }
    func show(_ stage: AquariumStage) {
        renderer.scene = stage.scene.scene
        renderer.pointOfView = stage.scene.cameraNode
        stage.scene.liveCommandQueue = queue
    }
    /// Render the current scene at `t`; returns the RGBA bytes when `read`.
    @discardableResult
    func frame(_ t: Double, read: Bool) -> [UInt8]? {
        let cb = queue.makeCommandBuffer()!
        renderer.render(atTime: t, viewport: CGRect(x: 0, y: 0, width: w, height: h), commandBuffer: cb, passDescriptor: pass)
        if read, let bl = cb.makeBlitCommandEncoder() { bl.synchronize(resource: resolve); bl.endEncoding() }
        cb.commit(); cb.waitUntilCompleted()
        guard read else { return nil }
        var bgra = [UInt8](repeating: 0, count: w * h * 4)
        resolve.getBytes(&bgra, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        for i in stride(from: 0, to: bgra.count, by: 4) { bgra.swapAt(i, i + 2) }
        return bgra
    }
    func jpeg(_ rgba: [UInt8], to path: String) {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                          provider: CGDataProvider(data: Data(rgba) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        CGImageDestinationFinalize(dst)
    }
}

private func slug(_ s: String) -> String { s.lowercased().replacingOccurrences(of: " ", with: "-") }

func runTankBench() {
    var a = Array(CommandLine.arguments.dropFirst())
    var presetArg: String?, moodArg: String?, at = 10.0, out = "tank", qname = "tv", w = 1920, h = 1080, crf = 27
    var swapClip: (String, String)?, swapBench: Int?, cover: String?, level: Float = 1
    var presetClip: String?, seconds = 20.0
    func next() -> String { a.isEmpty ? "" : a.removeFirst() }
    while !a.isEmpty {
        switch a.removeFirst() {
        case "--preset": presetArg = next()
        case "--mood": moodArg = next()
        case "--at": at = Double(next()) ?? at
        case "--out": out = next()
        case "--quality": qname = next()
        case "--size": let p = next().split(separator: "x").compactMap { Int($0) }; if p.count == 2 { w = p[0]; h = p[1] }
        case "--crf": crf = Int(next()) ?? crf
        case "--cover": cover = next()
        case "--level": level = Float(next()) ?? 1
        case "--swap-clip": let p = next().split(separator: ",").map(String.init); if p.count == 2 { swapClip = (p[0], p[1]) }
        case "--swap-bench": swapBench = Int(next()) ?? 20
        case "--seconds": seconds = Double(next()) ?? seconds
        case "--preset-clip": presetClip = next()
        default: break
        }
    }
    guard let device = MTLCreateSystemDefaultDevice() else { print("no Metal"); exit(1) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    AquariumAssets.searchPaths = [root.appendingPathComponent("Resources/Aquarium")]
    AquariumFishAssets.baseURL = root.appendingPathComponent("Resources/Aquarium/fish")
    let coverURL = cover.map { URL(fileURLWithPath: $0) } ?? root.appendingPathComponent("Resources/Aquarium/demo/cover_warm_abstract.jpg")
    let coverImg = CGImageSourceCreateWithURL(coverURL as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    let track = AquariumSleeveDrop.Track(cover: coverImg, title: "Golden Hour", artist: "Wandering Lights")
    let tv = qname != "mac"
    var base = AquariumStageConfig()
    base.quality = tv ? .appleTV : .mac
    base.live = true    // as the app: the sleeve's art and plans off the update, GPU work queued without waits
    let off = Offscreen(device: device, w: w, h: h, aa: tv ? 1 : 4, fxaa: tv)
    func arrival(_ p: Float, song: Int = 1) -> AquariumStage.Arrival {
        AquariumStage.Arrival(track: track, progress: p, playing: true, rate: 1 / 240, song: song, airPump: true)
    }
    func build(_ p: AquariumTankPreset, progress: Float = 0.35) -> (AquariumStage, Double) {
        let s = Date()
        let st = AquariumStage.assembleForSwap(device: device, config: base, preset: p, arrival: arrival(progress))
        if let nm = ProcessInfo.processInfo.environment["AQ_DUMP_MODS"] {
            st.scene.scene.rootNode.enumerateHierarchy { n, _ in
                guard n.name == nm else { return }
                for m in n.geometry?.materials ?? [] {
                    print("mods \(nm): keys \(m.shaderModifiers?.keys.map { $0.rawValue } ?? []), substrate \(m.shaderModifiers?.values.contains { $0.contains("aq_substrate") } ?? false), hidden \(n.isHidden), geomID \(ObjectIdentifier(n))")
                }
            }
        }
        // AQ_HIDE=name,name: hide nodes by name (look development: which node is that?)
        for nm in (ProcessInfo.processInfo.environment["AQ_HIDE"] ?? "").split(separator: ",") {
            st.scene.scene.rootNode.enumerateHierarchy { n, _ in if n.name == String(nm) { n.isHidden = true } }
        }
        return (st, Date().timeIntervalSince(s))
    }
    /// Advance a stage to `t` at 30 Hz from `from`, without rendering the main pass.
    func run(_ st: AquariumStage, from: Double, to t: Double) {
        var x = from
        while x < t { autoreleasepool { st.mood?.update(time: x); st.scene.update(time: x) }; x += 1.0 / 30 }
    }

    // MARK: a clip of one preset (--preset-clip NAME [--seconds 20] [--mood M])
    if let pc = presetClip {
        guard let p = AquariumTankPreset.named(pc) else { print("unknown preset"); exit(2) }
        let (st, _) = build(p)
        off.show(st)
        st.mood?.setLevel(1)
        if let m = moodArg.flatMap({ AquariumMood.named($0) }) { st.mood?.set(m) }
        run(st, from: st.swapClock, to: at)
        let ff = Process()
        ff.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        ff.arguments = ["-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(w)x\(h)", "-framerate", "30", "-i", "-",
                        "-c:v", "libx264", "-preset", "medium", "-crf", String(crf), "-pix_fmt", "yuv420p", "-movflags", "+faststart", out]
        let pipe = Pipe(); ff.standardInput = pipe
        try? ff.run()
        var t = at
        for _ in 0..<Int(seconds * 30) {
            autoreleasepool { st.mood?.update(time: t); st.scene.update(time: t); off.frame(t, read: true)!.withUnsafeBytes { pipe.fileHandleForWriting.write(Data($0)) } }
            t += 1.0 / 30
        }
        try? pipe.fileHandleForWriting.close()
        ff.waitUntilExit()
        print(ff.terminationStatus == 0 ? "wrote \(out)" : "ffmpeg failed")
        return
    }

    // MARK: stills
    if let pa = presetArg, swapClip == nil, swapBench == nil {
        let presets = pa == "all" ? AquariumTankPreset.all : [AquariumTankPreset.named(pa)].compactMap { $0 }
        guard !presets.isEmpty else { print("unknown preset \(pa); presets: " + AquariumTankPreset.all.map(\.name).joined(separator: ", ")); exit(2) }
        try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        for p in presets {
            autoreleasepool {
                let (st, bt) = build(p)
                off.show(st)
                st.mood?.setLevel(1)
                run(st, from: st.swapClock, to: at)
                let moods: [AquariumMood] = moodArg == "all" ? AquariumMood.all : [moodArg.flatMap { AquariumMood.named($0) } ?? p.mood]
                for m in moods {
                    st.mood?.set(m)
                    st.mood?.setLevel(level)
                    st.mood?.update(time: at)
                    st.scene.update(time: at)
                    off.frame(at, read: false)   // the mirrors and shadows catch up with the new light
                    let px = off.frame(at, read: true)!
                    let file = (out as NSString).appendingPathComponent("\(slug(p.name))_\(slug(m.name))\(m == p.mood ? "_preset" : "").jpg")
                    off.jpeg(px, to: file)
                    print(String(format: "%@ / %@ -> %@ (build %.2f s)", p.name, m.name, file, bt))
                }
                let un = AquariumCommunityAdapter.unsupported(p.community)
                if !un.isEmpty { print("  community not honoured yet: " + un.joined(separator: ", ")) }
                off.renderer.scene = nil
            }
        }
        return
    }

    // MARK: the filmed swap
    if let (fa, fb) = swapClip {
        guard let pa = AquariumTankPreset.named(fa), let pb = AquariumTankPreset.named(fb) else { print("unknown preset"); exit(2) }
        let fps = 30.0
        let ff = Process()
        ff.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        ff.arguments = ["-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(w)x\(h)", "-framerate", "30", "-i", "-",
                        "-c:v", "libx264", "-preset", "medium", "-crf", String(crf), "-pix_fmt", "yuv420p", "-movflags", "+faststart", out]
        let pipe = Pipe(); ff.standardInput = pipe
        try? ff.run()
        func emit(_ px: [UInt8]) { px.withUnsafeBytes { pipe.fileHandleForWriting.write(Data($0)) } }
        let (A, _) = build(pa, progress: 0.30)
        off.show(A)
        A.mood?.setLevel(1)
        let t0 = at
        run(A, from: A.swapClock, to: t0)
        // 2.5 s of the first tank, the swipe, then the new tank is built (the app builds it in the background
        // while this one keeps running; here the build is timed and the first tank keeps running over that time)
        var t = t0
        var moodMs: [Double] = []
        func frameA() {
            autoreleasepool {
                let s0 = DispatchTime.now().uptimeNanoseconds
                A.mood?.update(time: t)
                moodMs.append(Double(DispatchTime.now().uptimeNanoseconds - s0) / 1e6)
                A.scene.update(time: t); emit(off.frame(t, read: true)!)
            }
            t += 1 / fps
        }
        for _ in 0..<Int(2.5 * fps) { frameA() }
        let (B, bt) = build(pb, progress: 0.30 + Float(2.5 + 1) / 240)
        print(String(format: "swap: new tank '%@' built in %.2f s (off the render thread in the app)", pb.name, bt))
        // the swipe lands: (the name card is the app's) the light dims over 0.9 s
        A.mood?.dim(to: 0, seconds: 0.9)
        for _ in 0..<Int(1.0 * fps) { frameA() }
        // swap while dark, then the new tank's light strikes
        off.show(B)
        var tb = B.swapClock + 1 / fps
        B.mood?.lightUp()
        for _ in 0..<Int(5.0 * fps) {
            autoreleasepool { B.mood?.update(time: tb); B.scene.update(time: tb); emit(off.frame(tb, read: true)!) }
            tb += 1 / fps
        }
        let steady = moodMs.prefix(Int(2.5 * fps)), dim = moodMs.suffix(Int(1.0 * fps))
        print(String(format: "mood controller per frame: steady %.3f ms mean, during the dim %.2f ms mean, %.2f ms worst",
                     steady.reduce(0, +) / Double(max(1, steady.count)), dim.reduce(0, +) / Double(max(1, dim.count)), dim.max() ?? 0))
        try? pipe.fileHandleForWriting.close()
        ff.waitUntilExit()
        print(ff.terminationStatus == 0 ? "wrote \(out)" : "ffmpeg failed")
        return
    }

    // MARK: swap memory bench
    if let n = swapBench {
        var current: AquariumStage?
        var idx = 0
        // weak references to every retired stage's parts: what is still alive after it was let go
        var ghosts: [(name: String, stage: Weak<AquariumStage>, scene: Weak<SCNScene>, aq: Weak<AquariumScene>)] = []
        let m0 = footprintMB()
        print(String(format: "swap bench: %d swaps, %@ quality, %dx%d; footprint at start %.0f MB", n, qname, w, h, m0))
        print("swap | preset | build s | footprint MB | retired stages still alive (stage/scene/AquariumScene)")
        for i in 0...n {
            autoreleasepool {
                let p = AquariumTankPreset.all[idx]
                let (st, bt) = build(p)
                if let c = current { ghosts.append((p.name, Weak(c), Weak(c.scene.scene), Weak(c.scene))) }
                // AQ_SWAP_PREPARE=1: compile the new scene on the renderer first, as the app's SCNView.prepare does
                if ProcessInfo.processInfo.environment["AQ_SWAP_PREPARE"] == "1" { _ = off.renderer.prepare(st.scene.scene, shouldAbortBlock: nil) }
                // AQ_SWAP_PREPARE=2: compile it on a throwaway renderer instead (what the app does since round 4)
                if ProcessInfo.processInfo.environment["AQ_SWAP_PREPARE"] == "2" {
                    autoreleasepool { let r = SCNRenderer(device: device, options: nil); _ = r.prepare(st.scene.scene, shouldAbortBlock: nil) }
                }
                off.show(st)
                current = st
                var t = st.swapClock
                st.mood?.lightUp()
                for _ in 0..<60 { autoreleasepool { st.mood?.update(time: t); st.scene.update(time: t); off.frame(t, read: false) }; t += 1.0 / 30 }
                idx = AquariumTankPreset.step(idx, by: 1)
                _ = bt
                print(String(format: "%4d | %@ | %.2f | %.0f", i, p.name.padding(toLength: 15, withPad: " ", startingAt: 0), bt, footprintMB()), terminator: "")
            }
            let alive = ghosts.reduce((0, 0, 0)) { ($0.0 + ($1.stage.value != nil ? 1 : 0), $0.1 + ($1.scene.value != nil ? 1 : 0), $0.2 + ($1.aq.value != nil ? 1 : 0)) }
            print(" | \(alive.0)/\(alive.1)/\(alive.2)")
        }
        print(String(format: "footprint end %.0f MB (start %.0f)", footprintMB(), m0))
        if ProcessInfo.processInfo.environment["AQ_SWAP_PAUSE"] != nil { print("pid \(getpid()) paused for leaks"); sleep(600) }
        return
    }
}

final class Weak<T: AnyObject> { weak var value: T?; init(_ v: T) { value = v } }
