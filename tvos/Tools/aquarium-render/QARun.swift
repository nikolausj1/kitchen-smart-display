// aquarium-render --qa-run: the integrated tank at real speed, one preset per process (so a trap in one tank does
// not hide the rest), as the Apple TV app runs it: the .appleTV preset, live mode, the tank built with
// AquariumStage.assembleForSwap, a new song every --song-every s (so the net visits and albums land), one feeding,
// one tap on the glass, then a swap to the next tank in the swipe order.
//
//   aquarium-render --qa-run "Cardinal Stream" [--seconds 180] [--song-every 25] [--size 1280x720]
//                   [--render-every 3] [--out dir/] [--feed-at 40] [--tap-at 70] (seconds into the run) [--frame-every 10] [--seed N]
//
// Prints one `qa-issue` line per problem it sees (NaN, out of the tank, above the water, in a stone, in the album,
// two albums resting, a net that never leaves, an empty tank) and a `qa-summary` line. Writes a frame every 10 s to
// --out (for the contact sheet). Checks run twice a second on every animal position the scene exposes.
import Foundation
import SceneKit
import Metal
import ImageIO
import UniformTypeIdentifiers
import Aquarium

func runQA() {
    var a = Array(CommandLine.arguments.dropFirst())
    var name = "", seconds = 180.0, songEvery = 25.0, w = 1280, h = 720, renderEvery = 3, out = "qa"
    var feedOffset = 40.0, tapOffset = 70.0, frameEvery = 10.0
    var seed: UInt64?
    func next() -> String { a.isEmpty ? "" : a.removeFirst() }
    while !a.isEmpty {
        switch a.removeFirst() {
        case "--qa-run": name = next()
        case "--seconds": seconds = Double(next()) ?? seconds
        case "--song-every": songEvery = Double(next()) ?? songEvery
        case "--size": let p = next().split(separator: "x").compactMap { Int($0) }; if p.count == 2 { w = p[0]; h = p[1] }
        case "--render-every": renderEvery = max(1, Int(next()) ?? 3)
        case "--out": out = next()
        case "--feed-at": feedOffset = Double(next()) ?? feedOffset
        case "--tap-at": tapOffset = Double(next()) ?? tapOffset
        case "--seed": seed = UInt64(next())
        case "--frame-every": frameEvery = max(1.0 / 30, Double(next()) ?? frameEvery)
        default: break
        }
    }
    let all = AquariumTankPreset.all
    guard let idx = all.firstIndex(where: { $0.name.lowercased() == name.lowercased() }) else {
        print("qa: unknown preset '\(name)'; presets in swipe order: " + all.map(\.name).joined(separator: ", ")); exit(2)
    }
    let preset = all[idx], nextPreset = all[(idx + 1) % all.count]
    try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { print("no Metal"); exit(1) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    AquariumAssets.searchPaths = [root.appendingPathComponent("Resources/Aquarium")]
    AquariumFishAssets.baseURL = root.appendingPathComponent("Resources/Aquarium/fish")
    let covers = ["cover_night_city", "cover_warm_abstract", "cover_pale_sky", "cover_busy_pattern"].map { n -> CGImage? in
        let u = root.appendingPathComponent("Resources/Aquarium/demo/\(n).jpg")
        return CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
    func track(_ k: Int) -> AquariumSleeveDrop.Track { AquariumSleeveDrop.Track(cover: covers[k % covers.count], title: "Song \(k + 1)", artist: "QA") }

    var base = AquariumStageConfig()
    base.quality = .appleTV
    base.live = true
    base.seed = seed ?? AquariumStageConfig.daySeed()   // the app's day seed unless --seed pins it (reproducible repros)
    print("qa: seed \(base.seed)")
    let m0 = footprintMB()
    let tb = Date()
    let st = AquariumStage.assembleForSwap(device: device, config: base, preset: preset,
                                           arrival: AquariumStage.Arrival(track: track(0), progress: 0.2, playing: true, rate: 1 / 200, song: 1, airPump: true))
    let buildS = Date().timeIntervalSince(tb)
    let aq = st.scene
    aq.liveCommandQueue = queue
    st.mood?.setLevel(1)
    let m1 = footprintMB()
    print(String(format: "qa: preset '%@' built in %.2f s, footprint %.0f -> %.0f MB, quality appleTV, %dx%d", preset.name, buildS, m0, m1, w, h))

    // offscreen target like the app's view (MSAA as the preset asks, else the FXAA + dither pass)
    let aa = base.quality.antialiasing
    func tex(_ fmt: MTLPixelFormat, samples: Int, usage: MTLTextureUsage, shared: Bool = false) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: w, height: h, mipmapped: false)
        d.usage = usage
        d.storageMode = shared ? .managed : .private
        if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples; d.storageMode = .private }
        return device.makeTexture(descriptor: d)!
    }
    let resolve = tex(.bgra8Unorm_srgb, samples: 1, usage: [.renderTarget, .shaderRead], shared: true)
    let color = aa > 1 ? tex(.bgra8Unorm_srgb, samples: aa, usage: [.renderTarget]) : resolve
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = color
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    if aa > 1 { pass.colorAttachments[0].resolveTexture = resolve; pass.colorAttachments[0].storeAction = .multisampleResolve }
    else { pass.colorAttachments[0].storeAction = .store }
    pass.depthAttachment.texture = tex(.depth32Float, samples: aa, usage: [.renderTarget])
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    pass.depthAttachment.clearDepth = 1
    let renderer = SCNRenderer(device: device, options: nil)
    renderer.isJitteringEnabled = false
    renderer.scene = aq.scene
    renderer.pointOfView = aq.cameraNode
    if base.quality.fxaa && aa <= 1 { renderer.technique = AquariumFXAA.technique(device: device) }
    aq.prepareForView = { [weak renderer] n in _ = renderer?.prepare(n, shouldAbortBlock: nil) }

    func render(_ t: Double, save: String?) -> Double {
        let cb = queue.makeCommandBuffer()!
        renderer.render(atTime: t, viewport: CGRect(x: 0, y: 0, width: w, height: h), commandBuffer: cb, passDescriptor: pass)
        if save != nil, let bl = cb.makeBlitCommandEncoder() { bl.synchronize(resource: resolve); bl.endEncoding() }
        cb.commit(); cb.waitUntilCompleted()
        let gpu = (cb.gpuEndTime - cb.gpuStartTime) * 1000
        if let path = save {
            var px = [UInt8](repeating: 0, count: w * h * 4)
            resolve.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            if let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                 provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
               let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                CGImageDestinationFinalize(dst)
            }
        }
        return gpu
    }

    // every animal position the scene exposes, with a label
    func animals() -> [(String, SIMD3<Float>)] {
        var out: [(String, SIMD3<Float>)] = []
        if let c = st.cast {
            for p in c.tetras?.positions ?? [] { out.append(("tetra", p)) }
            for p in c.angelfish?.positions ?? [] { out.append(("angelfish", p)) }
            for p in c.puffer?.positions ?? [] { out.append(("puffer", p)) }
            for s in c.community { for p in s.positions { out.append((s.species.id, p)) } }
            if let pl = c.pleco { out.append(("pleco", pl.position)) }
            for p in c.gouramis?.positions ?? [] { out.append(("gourami", p)) }
        }
        if let cr = st.bottomCrew {
            if let c = cr.crayfish { out.append(("crayfish", c.position)) }
            for p in cr.shrimp?.positions ?? [] { out.append(("shrimp", p)) }
        }
        for an in aq.animals {
            if let j = an as? AquariumJellies { for p in j.positions { out.append(("jelly", p)) } }
            if let o = an as? AquariumOctopus { out.append(("octopus", o.position)) }
            if let n = an as? AquariumNudibranchs { for p in n.positions { out.append(("nudibranch", p)) } }
            if let c = an as? AquariumClownfishPair { for p in c.positions { out.append(("clownfish", p)) } }
        }
        return out
    }

    var issues: [String: (count: Int, first: Double, example: String)] = [:]
    func issue(_ key: String, _ t: Double, _ ex: @autoclosure () -> String) {
        if var e = issues[key] { e.count += 1; issues[key] = e }
        else { let s = ex(); issues[key] = (1, t, s); print(String(format: "qa-issue t=%.1f %@: %@", t, key, s)) }
    }

    let tank = aq.tank
    let t0 = st.swapClock
    var t = t0
    var song = 1
    var nextSong = t0 + songEvery
    let feedAt = t0 + feedOffset, tapAt = t0 + tapOffset
    var fed = false, tapped = false
    if let food = AquariumFood.current { food.forced = [feedAt] } else { print("qa: no AquariumFood in this tank (no feeding)") }
    var upd: [Double] = [], gpu: [Double] = []
    var worstUpd = (0.0, 0.0)
    var counts: [Int] = []
    var netSince: Double?, netLongest = 0.0, twoSince: Double?, twoLongest = 0.0
    var frame = 0
    func stage_drop() {
        st.sleeve.drop(track(song), at: t + 1.0 / 30)
        song += 1
    }
    var lastCatch = ""
    func check(_ t: Double) {
        // the net's catch, as the fish code publishes it (a forced AQ_NET_CATCH run should show one)
        let cs = aq.netCaughtFish.map { String(format: "caught fish at (%.0f, %.0f, %.0f) L %.1f %@", $0.position.x, $0.position.y, $0.position.z, $0.length, $0.inBag ? "in the bag" : "out") } ?? ""
        if cs != lastCatch { if !cs.isEmpty { print(String(format: "qa-net t=%.1f %@", t - t0, cs)) }; lastCatch = cs }
        let an = animals()
        counts.append(an.count)
        if an.isEmpty && st.cast != nil { issue("empty tank", t, "no animal positions") }
        let netIn = aq.net != nil || aq.netCaughtFish != nil
        for (label, p) in an {
            if !(p.x.isFinite && p.y.isFinite && p.z.isFinite) { issue("NaN position \(label)", t, "\(p)"); continue }
            if abs(p.x) > tank.width / 2 + 1 || p.z > 0.5 || p.z < -tank.depth - 1 {
                issue("outside the glass \(label)", t, String(format: "(%.1f, %.1f, %.1f)", p.x, p.y, p.z))
            }
            if p.y > tank.waterline + 0.5 && !netIn { issue("above the water \(label)", t, String(format: "(%.1f, %.1f, %.1f)", p.x, p.y, p.z)) }
            let sand = aq.sandHeight(x: p.x, z: p.z)
            if p.y < sand - 1.5 { issue("under the bed \(label)", t, String(format: "(%.1f, %.1f, %.1f) sand %.1f", p.x, p.y, p.z, sand)) }
            if let hs = aq.hardscape, label != "octopus" {
                let d = hs.distance(to: p)
                if d < -2 { issue("inside hardscape \(label)", t, String(format: "(%.1f, %.1f, %.1f) depth %.1f", p.x, p.y, p.z, -d)) }
            }
            // the netted fish shares the bag with the old album: not a penetration
            let caught = aq.netCaughtFish.map { simd_length($0.position - p) < 6 } ?? false
            for o in aq.sleeveObstacles where !caught && o.distance(to: p) < -1.5 {
                issue("inside the album \(label)", t, String(format: "(%.1f, %.1f, %.1f) depth %.1f", p.x, p.y, p.z, -o.distance(to: p)))
            }
        }
        if let ns = netSince { if aq.net == nil { netLongest = max(netLongest, t - ns); netSince = nil } } else if aq.net != nil { netSince = t }
        if let ns = netSince, t - ns > 45 { issue("net never leaves", t, String(format: "in the tank %.0f s", t - ns)) }
        let resting = st.sleeve.summary().filter { $0.hasPrefix("sleeve") && $0.contains("state=resting") }.count
        if resting >= 2 { if twoSince == nil { twoSince = t } } else if let ts = twoSince { twoLongest = max(twoLongest, t - ts); twoSince = nil }
        if let ts = twoSince, t - ts > 30 { issue("two albums resting", t, String(format: "%.0f s", t - ts)) }
    }

    let end = t0 + seconds
    while t < end {
        autoreleasepool {
            if t >= nextSong { stage_drop(); nextSong += songEvery }
            if !tapped && t >= tapAt { tapped = true; let k = aq.tapGlass(side: [.left, .right, .front][idx % 3], strength: 0.8, at: t); print(String(format: "qa: tap at %.1f felt %.2f", t, k)) }
            if !fed && t >= feedAt { fed = true; print(String(format: "qa: feeding at %.1f", t)) }
            let s = DispatchTime.now().uptimeNanoseconds
            st.mood?.update(time: t)
            aq.update(time: t)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6
            upd.append(ms)
            if ms > worstUpd.0 && t > t0 + 1 { worstUpd = (ms, t) }
            if ms > 100 && t > t0 + 1 { print(String(format: "qa-hitch t=%.2f (run %.2f) update %.0f ms%@", t, t - t0, ms, aq.profiling ? " " + aq.worstReport() : "")) }
            let every = max(1, Int((frameEvery * 30).rounded()))
            let save = frame % every == 0 ? (out as NSString).appendingPathComponent(String(format: "f%07.2f.jpg", t - t0)) : nil
            if frame % renderEvery == 0 || save != nil { gpu.append(render(t, save: save)) }
            if frame % 15 == 0 { check(t) }
            frame += 1
            t += 1.0 / 30
        }
    }
    // the swap to the next tank, as the app does it (built while this one is still alive, then this one is let go)
    let m2 = footprintMB()
    let ts = Date()
    var nextStage: AquariumStage? = AquariumStage.assembleForSwap(device: device, config: base, preset: nextPreset,
                                                               arrival: AquariumStage.Arrival(track: track(song), progress: 0.1, playing: true, rate: 1 / 200, song: song, airPump: true))
    let swapS = Date().timeIntervalSince(ts)
    renderer.scene = nextStage!.scene.scene
    renderer.pointOfView = nextStage!.scene.cameraNode
    _ = render(nextStage!.swapClock, save: (out as NSString).appendingPathComponent("swap-next.jpg"))
    let m3 = footprintMB()
    nextStage = nil

    func pct(_ v: [Double], _ q: Double) -> Double { let s = v.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * q))] }
    let cmin = counts.min() ?? 0, cmax = counts.max() ?? 0
    print(String(format: "qa-summary preset='%@' songs=%d update p50 %.1f p95 %.1f worst %.1f ms (t=%.0f) | gpu p95 %.1f worst %.1f ms (%dx%d) | mem start %.0f end %.0f after-swap %.0f MB | animals %d..%d | net longest %.0f s | two albums longest %.0f s | swap to '%@' %.2f s | issues %d",
                 preset.name, song, pct(upd, 0.5), pct(upd, 0.95), worstUpd.0, worstUpd.1 - t0, pct(gpu, 0.95), gpu.max() ?? 0, w, h, m1, m2, m3, cmin, cmax,
                 netLongest, twoLongest, nextPreset.name, swapS, issues.count))
    for (k, v) in issues.sorted(by: { $0.key < $1.key }) {
        print(String(format: "qa-issue-total %@: %d times, first t=%.1f (%@)", k, v.count, v.first - t0, v.example))
    }
}

