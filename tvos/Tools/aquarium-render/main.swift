// aquarium-render: renders the Aquarium scene offscreen (SCNRenderer on the Metal device, no window)
// to PNG stills and mp4 clips, for look development and regression stills.
//
//   aquarium-render --still 5 --out tank.png [--size 3840x2160] [--seed 1]
//   aquarium-render --clip 0 12 --fps 30 --out clip.mp4 [--size 1920x1080] [--crf 20]
//   options: --waterline <cm>  --quality mac|tv  --aa 1|4  --keep-frames <dir>
//   fish (look development, see Sources/Aquarium/Fish/README.md):
//     --fish tetra:A|B|C|ABC [--fish-count 25] [--fish-assets dir] [--lineup]
//     --zoom cx,cy,scale   crop the 4K frame around (cx, cy) (frame fractions, y down) and enlarge it;
//     --zoom follow,scale  the crop follows the school (the product camera never moves: this is a crop)
//     --zoom fishN,scale   the crop follows fish N
//     --disturb t,x,y,z,strength   raise a startle at time t (true cm), repeatable
//   puffer (Sources/Aquarium/Fish/Puffer): --fish puffer:A|B|C|D|ABCD (D: the mesh with the photo skin; repeat --fish for a mixed tank,
//     e.g. --fish puffer:B --fish tetra:B), [--puff t] (force a puff at t, repeatable),
//     [--puff-interval a,b] (unprompted puff spacing, s), [--puffer-start x,y,z], [--puffer-approach x,y,z]
//     (start by swimming slowly to that point and face the glass); --zoom puffer,scale follows it
//
// Deterministic: the same seed and time give the same image.
import Foundation
import SceneKit
import Metal
import ImageIO
import UniformTypeIdentifiers
import AppKit
import Aquarium

struct Options {
    var still: Double?
    var clip: (Double, Double)?
    var fps = 30.0
    var out = "aquarium.png"
    var width = 3840, height = 2160
    var seed: UInt64 = 1
    var waterline: Float?
    var quality = "mac"
    var aa = 4
    var crf = 20
    var keepFrames: String?
    var options = AquariumOptions()
    var fish: [String] = []
    var puffs: [Double] = []
    var puffInterval: ClosedRange<Float>?
    var pufferStart: SIMD3<Float>?
    var pufferApproach: SIMD3<Float>?
    var followPuffer = false
    var fishCount = 25
    var fishAssets: String?
    var lineup = false
    var zoom: (cx: Double, cy: Double, scale: Double, follow: Bool)?
    var followFish: Int?
    var disturb: [(Double, Float, Float, Float, Float)] = []
}

func usage() -> Never {
    print("""
    usage: aquarium-render --still <t> --out <png> | --clip <start> <duration> --out <mp4>
           [--fps 30] [--size 3840x2160|1920x1080] [--seed N] [--waterline cm] [--quality mac|tv]
           [--aa 1|4] [--crf 20] [--keep-frames dir]
           [--layout A|B] [--background black|frosted] [--stone dragon|seiryu] [--bare]
    """)
    exit(2)
}

func parse() -> Options {
    var o = Options()
    var a = Array(CommandLine.arguments.dropFirst())
    func next() -> String { guard !a.isEmpty else { usage() }; return a.removeFirst() }
    while !a.isEmpty {
        switch a.removeFirst() {
        case "--still": o.still = Double(next())
        case "--clip": let s = Double(next()), d = Double(next()); if let s, let d { o.clip = (s, d) } else { usage() }
        case "--fps": o.fps = Double(next()) ?? 30
        case "--out": o.out = next()
        case "--size":
            let p = next().split(separator: "x").compactMap { Int($0) }
            guard p.count == 2 else { usage() }
            o.width = p[0]; o.height = p[1]
        case "--seed": o.seed = UInt64(next()) ?? 1
        case "--waterline": o.waterline = Float(next())
        case "--quality": o.quality = next()
        case "--aa": o.aa = Int(next()) ?? 4
        case "--crf": o.crf = Int(next()) ?? 20
        case "--keep-frames": o.keepFrames = next()
        case "--layout": guard let l = AquariumLayoutChoice(rawValue: next().uppercased()) else { usage() }; o.options.layout = l
        case "--background": guard let b = AquariumBackground(rawValue: next().lowercased()) else { usage() }; o.options.background = b
        case "--stone": guard let s = AquariumStone(rawValue: next().lowercased()) else { usage() }; o.options.stone = s
        case "--bare": o.options.scape = false
        case "--fish": o.fish.append(next())
        case "--puff": o.puffs.append(Double(next()) ?? 0)
        case "--puff-interval":
            let p = next().split(separator: ",").compactMap { Float($0) }
            if p.count == 2 { o.puffInterval = p[0]...p[1] }
        case "--puffer-start":
            let p = next().split(separator: ",").compactMap { Float($0) }
            if p.count == 3 { o.pufferStart = SIMD3(p[0], p[1], p[2]) }
        case "--puffer-approach":
            let p = next().split(separator: ",").compactMap { Float($0) }
            if p.count == 3 { o.pufferApproach = SIMD3(p[0], p[1], p[2]) }
        case "--fish-count": o.fishCount = Int(next()) ?? 25
        case "--fish-assets": o.fishAssets = next()
        case "--lineup": o.lineup = true
        case "--zoom":
            let p = next().split(separator: ",").map(String.init)
            guard p.count == 3 || p.count == 2 else { usage() }
            if p[0] == "follow" { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true) }
            else if p[0] == "puffer" { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followPuffer = true }
            else if p[0].hasPrefix("fish") { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followFish = Int(p[0].dropFirst(4)) ?? 0 }
            else { o.zoom = (Double(p[0]) ?? 0.5, Double(p[1]) ?? 0.5, Double(p[2]) ?? 4, false) }
        case "--disturb":
            let p = next().split(separator: ",").compactMap { Double($0) }
            guard p.count == 5 else { usage() }
            o.disturb.append((p[0], Float(p[1]), Float(p[2]), Float(p[3]), Float(p[4])))
        case "-h", "--help": usage()
        default: usage()
        }
    }
    if o.still == nil && o.clip == nil { usage() }
    return o
}

/// Clip frames are staged as JPEG (quality 0.95): a 1080p PNG sequence runs to gigabytes.
func writeJPEG(_ image: NSImage, to path: String) -> Bool {
    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
    guard let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
    return CGImageDestinationFinalize(dst)
}

func writePNG(_ image: NSImage, to path: String) -> Bool {
    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
    let url = URL(fileURLWithPath: path)
    guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(dst, cg, nil)
    return CGImageDestinationFinalize(dst)
}

let opt = parse()
guard let device = MTLCreateSystemDefaultDevice() else { print("no Metal device"); exit(1) }
var tank = AquariumTankSpec()
if let w = opt.waterline { tank.waterline = w }
var quality: AquariumScene.Quality = opt.quality == "tv" ? .appleTV : .mac
// AQ_OFF=shafts,particles,mirrors,gobo,ao,dof switches effects off (cost checks, debugging)
for k in (ProcessInfo.processInfo.environment["AQ_OFF"] ?? "").split(separator: ",") {
    switch k {
    case "shafts": quality.shafts = false
    case "particles": quality.particles = 0
    case "mirrors": quality.mirrors = false
    case "gobo": quality.causticGobo = false
    case "ao": quality.ambientOcclusion = false
    case "dof": quality.depthOfField = false
    case "surface": quality.surfaceMirror = false
    default: print("AQ_OFF: unknown \(k)")
    }
}

// shipped assets (textures) straight from the source tree
AquariumAssets.searchPaths = [URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Resources/Aquarium")]
let t0 = Date()
let aq = AquariumScene(device: device, seed: opt.seed, tank: tank, quality: quality, options: opt.options)
// AQ_EXP: ad hoc experiments on the built scene (look development only)
for k in (ProcessInfo.processInfo.environment["AQ_EXP"] ?? "").split(separator: ",") {
    let key = aq.scene.rootNode.childNode(withName: "lighting.key", recursively: true)?.light
    switch k {
    case "noshadow": key?.castsShadow = false
    case "nogoboimg": key?.gobo?.contents = nil
    case "keyonly": aq.scene.lightingEnvironment.intensity = 0; aq.scene.rootNode.childNode(withName: "lighting.bar", recursively: true)?.light?.intensity = 0
    case "fstop01": aq.cameraNode.camera?.fStop = CGFloat(Double(ProcessInfo.processInfo.environment["AQ_FSTOP"] ?? "0.01") ?? 0.01)
    case "x100": key?.intensity *= 100
    case "noatt": key?.attenuationFalloffExponent = 0
    case "dir": key?.type = .directional; key?.orthographicScale = 90
    case "dir30": key?.type = .directional; key?.orthographicScale = 30
    case "gobotest":
        var px = [UInt8](repeating: 255, count: 256 * 256 * 4)
        for y in 0..<256 { for x in 0..<256 {
            let o = (y * 256 + x) * 4
            if x % 32 == 0 || y % 32 == 0 { px[o] = 0; px[o + 1] = 0; px[o + 2] = 0 }
            if x < 64 && y < 64 { px[o + 1] = 0; px[o + 2] = 0 }      // red: first column, first row
            if x >= 192 && y < 64 { px[o] = 0; px[o + 2] = 0 }        // green: last column, first row
        } }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let img = CGImage(width: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 1024, space: cs,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                          provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        key?.gobo?.contents = img
    default: print("AQ_EXP: unknown \(k)")
    }
}
// AQ_STATS=1: triangles and draw calls in the main pass (each geometry element is one draw call; shadow
// casters draw again in the shadow pass, reflected nodes again in each mirror pass)
if ProcessInfo.processInfo.environment["AQ_STATS"] != nil {
    var tris = 0, calls = 0, shadowCalls = 0, mirrorCalls = 0
    aq.scene.rootNode.enumerateHierarchy { n, _ in
        guard let g = n.geometry, !n.isHidden else { return }
        for e in g.elements { tris += e.primitiveType == .triangles ? e.primitiveCount : 0 }
        calls += g.elements.count
        if n.castsShadow { shadowCalls += g.elements.count }
        if n.categoryBitMask & AquariumScene.reflectedCategory != 0 { mirrorCalls += g.elements.count }
    }
    print("stats: \(tris) triangles, \(calls) draw calls in the main pass (+\(shadowCalls) shadow, +\(mirrorCalls) per mirror pass x 3 mirrors)")
    if let e = aq.equipment { print("stats: equipment \(e.triangleCount) tris") }
    if let p = aq.plantBed { print("stats: plants \(p.triangleCount) tris, \(p.drawCalls) draw calls") }
    if let h = aq.scape { print("stats: hardscape \(h.triangleCount) tris") }
}
// AQ_PUMP_OFF=t: switch the air pump off at scene time t (the bubble column dies away)
if let t = Double(ProcessInfo.processInfo.environment["AQ_PUMP_OFF"] ?? "") { aq.equipment?.airPumpSchedule = [(t, false)] }
// Fish (look development): --fish species:methods (repeatable)
var school: AquariumFishSchool?
var puffer: AquariumPuffer?
let fishAssetsPath = opt.fishAssets ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Resources/Aquarium/fish").path
AquariumFishAssets.baseURL = URL(fileURLWithPath: fishAssetsPath)
for spec in opt.fish {
    let parts = spec.split(separator: ":").map(String.init)
    let methods = (parts.count > 1 ? parts[1] : "A").compactMap { FishMethod(rawValue: String($0)) }
    let tf = Date()
    if parts[0] == "puffer" {
        let builds = (parts.count > 1 ? parts[1] : "D").compactMap { PufferBuild(rawValue: String($0)) }
        var ps = PufferSpec()
        if let iv = opt.puffInterval { ps.puffInterval = iv }
        let n = opt.lineup ? max(1, builds.count) : 1
        guard let p = AquariumPuffer(scene: aq, methods: builds.isEmpty ? [.meshPhoto] : builds, count: n, spec: ps,
                                     start: opt.pufferStart ?? SIMD3(-20, 34, -9)) else {
            print("fish: could not build \(spec) from \(fishAssetsPath)"); exit(1)
        }
        p.approach = opt.pufferApproach
        if let y = ProcessInfo.processInfo.environment["AQ_PUFFER_APPROACH_YAW"], let v = Float(y) { p.approachYaw = v }
        if opt.lineup {
            if let y = ProcessInfo.processInfo.environment["AQ_LINEUP_YAW"], let v = Float(y) { p.lineupYaw = v }
            let nn = Float(n)
            p.lineup = (0..<n).map { i in SIMD3<Float>((Float(i) - (nn - 1) / 2) * 30, 38, -12) }
        }
        p.forcedPuffs = opt.puffs
        aq.addAnimals(p)
        puffer = p
        print(String(format: "fish: puffer x%d (%@) built in %.2f s", n, builds.map { $0.rawValue }.joined(), Date().timeIntervalSince(tf)))
        continue
    }
    let sp: FishSpecies = .cardinalTetra
    if let s = AquariumFishSchool(scene: aq, species: sp, methods: methods.isEmpty ? [.procedural] : methods,
                                  count: opt.lineup ? max(1, methods.count) : opt.fishCount) {
        if opt.lineup {
            let n = Float(max(1, methods.count))
            if let y = ProcessInfo.processInfo.environment["AQ_LINEUP_YAW"], let v = Float(y) { s.lineupYaw = v }
            s.lineup = (0..<Int(n)).map { i in SIMD3<Float>((Float(i) - (n - 1) / 2) * 5.5, 38, -4) }
        }
        aq.addAnimals(s)
        school = s
        print(String(format: "fish: %@ x%d (%@) built in %.2f s", sp.id, opt.lineup ? methods.count : opt.fishCount,
                     methods.map { $0.rawValue }.joined(), Date().timeIntervalSince(tf)))
    } else {
        print("fish: could not build \(spec) from \(fishAssetsPath)")
        exit(1)
    }
}
// the puffer watches passing tetras
if let p = puffer, let s = school {
    p.interestSources.append { [weak s] in
        guard let s = s else { return [] }
        return s.positions.enumerated().compactMap { i, q in i % 5 == 0 ? (q, 0.3) : nil }
    }
}
// AQ_FISH_LOG=file.csv: fish 0's motion per rendered frame (t, speed, drive, amp, Hz, yawRate, bend, x, y, z)
let fishLog: FileHandle? = ProcessInfo.processInfo.environment["AQ_FISH_LOG"].flatMap { p in
    FileManager.default.createFile(atPath: p, contents: nil); return FileHandle(forWritingAtPath: p) }
var pendingDisturb = opt.disturb.sorted { $0.0 < $1.0 }

let renderer = SCNRenderer(device: device, options: nil)
renderer.scene = aq.scene
renderer.pointOfView = aq.cameraNode
// AQ_DEBUGCAM=top: kinematics check only (never the product view): an orthographic camera looking
// straight down on the fish, AQ_DEBUGCAM_SCALE cm half-height (default 12).
let debugTop = ProcessInfo.processInfo.environment["AQ_DEBUGCAM"] == "top"
let debugCam = SCNNode()
if debugTop {
    let c = SCNCamera()
    c.usesOrthographicProjection = true
    c.orthographicScale = Double(ProcessInfo.processInfo.environment["AQ_DEBUGCAM_SCALE"] ?? "12") ?? 12
    c.zNear = 1; c.zFar = 200
    c.wantsHDR = true
    debugCam.camera = c
    debugCam.simdEulerAngles = SIMD3(-Float.pi / 2, 0, 0)
    aq.scene.rootNode.addChildNode(debugCam)
    renderer.pointOfView = debugCam
}
renderer.isJitteringEnabled = false
let size = CGSize(width: opt.width, height: opt.height)
let aaMode: SCNAntialiasingMode = opt.aa >= 4 ? .multisampling4X : (opt.aa >= 2 ? .multisampling2X : .none)
print(String(format: "scene built in %.2f s (%@)", Date().timeIntervalSince(t0), device.name))

// Look-development crop: the same camera, its projection narrowed to a window of the 4K frame.
let baseCam = aq.cameraNode.camera!
var zoomCenter: SIMD2<Double>?
var fishUpdateTime = 0.0, fishUpdates = 0
func applyZoom() {
    guard let z = opt.zoom else { return }
    let aspect = 16.0 / 9.0
    let fov = Double(baseCam.fieldOfView) * Double.pi / 180
    let f = 1 / tan(fov / 2)
    let n = Double(baseCam.zNear), fa = Double(baseCam.zFar)
    var target = SIMD2(z.cx, z.cy)
    var followC: SIMD3<Float>?
    if z.follow, opt.followPuffer || school == nil, let p = puffer { followC = p.centroid }
    else if z.follow, let s = school {
        followC = s.centroid
        if let fi = opt.followFish, s.positions.indices.contains(fi) { followC = s.positions[fi] }
    }
    if let c = followC {
        let cam = aq.cameraNode.simdWorldPosition
        let zw = Double(c.z) * Double(aq.tank.apparentDepthScale)
        let dz = Double(cam.z) - zw
        let ndc = SIMD2(f / aspect * (Double(c.x) - Double(cam.x)) / dz, f * (Double(c.y) - Double(cam.y)) / dz)
        target = SIMD2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5)
    }
    var cz = zoomCenter ?? target
    cz += (target - cz) * (opt.followFish != nil ? 0.25 : (opt.followPuffer ? 0.12 : 0.08))
    let half = 0.5 / z.scale
    cz.x = min(1 - half, max(half, cz.x)); cz.y = min(1 - half, max(half, cz.y))
    zoomCenter = cz
    let ncx = cz.x * 2 - 1, ncy = 1 - cz.y * 2
    let S = z.scale
    // column-major: crop * perspective
    func fl(_ v: Double) -> Float { Float(v) }
    let p = simd_float4x4(columns: (SIMD4(fl(f / aspect * S), 0, 0, 0), SIMD4(0, fl(f * S), 0, 0),
                                    SIMD4(fl(ncx * S), fl(ncy * S), fl((fa + n) / (n - fa)), -1), SIMD4(0, 0, fl(2 * fa * n / (n - fa)), 0)))
    baseCam.projectionTransform = SCNMatrix4(p)
}

func render(at t: Double) -> NSImage {
    while let d = pendingDisturb.first, d.0 <= t {
        pendingDisturb.removeFirst()
        aq.disturb(AquariumDisturbance(position: SIMD3(d.1, d.2, d.3), strength: d.4, time: d.0))
    }
    let s0 = Date()
    aq.update(time: t)
    if school != nil || puffer != nil { fishUpdateTime += Date().timeIntervalSince(s0); fishUpdates += 1 }
    if debugTop, let s = school { let c = s.centroid; debugCam.simdPosition = SIMD3(c.x, 76, c.z * aq.tank.apparentDepthScale) }
    else { applyZoom() }
    if let lg = fishLog, let p = puffer {
        lg.write((String(format: "%.3f,", t) + p.debugState(0).map { String(format: "%.3f", $0) }.joined(separator: ",") + "," + p.debugAct(0) + "\n").data(using: .utf8)!)
    } else if let lg = fishLog, let s = school { lg.write((String(format: "%.3f,", t) + s.debugState(0).map { String(format: "%.3f", $0) }.joined(separator: ",") + "\n").data(using: .utf8)!) }
    return renderer.snapshot(atTime: t, with: size, antialiasingMode: aaMode)
}

if let path = ProcessInfo.processInfo.environment["AQ_DUMP_CAUSTIC"], let t = opt.still {
    aq.update(time: t)
    if let img = aq.caustics?.debugImage(), let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(dst, img, nil); CGImageDestinationFinalize(dst)
        print("caustic texture -> \(path)")
    }
}

if let t = opt.still {
    _ = render(at: max(0, t - 1 / 30))   // warm-up: shaders compile, mirrors fill
    // AQ_BENCH=N: average N frames (render only, no PNG encode)
    let bench = Int(ProcessInfo.processInfo.environment["AQ_BENCH"] ?? "1") ?? 1
    let s = Date()
    var img = render(at: t)
    for i in 1..<max(1, bench) { img = render(at: t + Double(i) / 30) }
    let dt = Date().timeIntervalSince(s) / Double(max(1, bench))
    guard writePNG(img, to: opt.out) else { print("failed to write \(opt.out)"); exit(1) }
    print(String(format: "still t=%.2f -> %@ (%dx%d) in %.4f s", t, opt.out, opt.width, opt.height, dt))
    if school != nil || puffer != nil { print(String(format: "scene update incl. fish (avg of %d): %.2f ms", fishUpdates, fishUpdateTime / Double(max(1, fishUpdates)) * 1000)) }
}

if let (start, dur) = opt.clip {
    let fm = FileManager.default
    let dir = opt.keepFrames ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("aquarium-frames-\(getpid())")
    try? fm.removeItem(atPath: dir)
    try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let n = Int((dur * opt.fps).rounded())
    _ = render(at: start)
    let s = Date()
    for i in 0..<n {
        let t = start + Double(i) / opt.fps
        let img = render(at: t)
        let path = (dir as NSString).appendingPathComponent(String(format: "f%05d.jpg", i))
        guard writeJPEG(img, to: path) else { print("failed frame \(i)"); exit(1) }
        if i % 30 == 0 { print(String(format: "frame %d/%d t=%.2f (%.2f s/frame)", i, n, t, Date().timeIntervalSince(s) / Double(i + 1))) }
    }
    let per = Date().timeIntervalSince(s) / Double(max(1, n))
    print(String(format: "rendered %d frames, %.2f s/frame", n, per))
    if school != nil || puffer != nil { print(String(format: "scene update incl. fish (avg of %d): %.2f ms", fishUpdates, fishUpdateTime / Double(max(1, fishUpdates)) * 1000)) }
    let ff = Process()
    ff.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    ff.arguments = ["-y", "-loglevel", "error", "-framerate", String(opt.fps), "-i", (dir as NSString).appendingPathComponent("f%05d.jpg"),
                    "-c:v", "libx264", "-preset", "slow", "-crf", String(opt.crf), "-pix_fmt", "yuv420p", "-movflags", "+faststart", opt.out]
    try ff.run()
    ff.waitUntilExit()
    if opt.keepFrames == nil { try? fm.removeItem(atPath: dir) }
    print(ff.terminationStatus == 0 ? "wrote \(opt.out)" : "ffmpeg failed (\(ff.terminationStatus))")
}
