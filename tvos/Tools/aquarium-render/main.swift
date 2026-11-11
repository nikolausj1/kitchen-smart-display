// aquarium-render: renders the Aquarium scene offscreen (SCNRenderer on the Metal device, no window)
// to PNG stills and mp4 clips, for look development and regression stills.
//
//   aquarium-render --still 5 --out tank.png [--size 3840x2160] [--seed 1]
//   aquarium-render --clip 0 12 --fps 30 --out clip.mp4 [--size 1920x1080] [--crf 20]
//   options: --waterline <cm>  --quality mac|tv  --aa 1|4  --keep-frames <dir>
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
        case "-h", "--help": usage()
        default: usage()
        }
    }
    if o.still == nil && o.clip == nil { usage() }
    return o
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
let renderer = SCNRenderer(device: device, options: nil)
renderer.scene = aq.scene
renderer.pointOfView = aq.cameraNode
renderer.isJitteringEnabled = false
let size = CGSize(width: opt.width, height: opt.height)
let aaMode: SCNAntialiasingMode = opt.aa >= 4 ? .multisampling4X : (opt.aa >= 2 ? .multisampling2X : .none)
print(String(format: "scene built in %.2f s (%@)", Date().timeIntervalSince(t0), device.name))

func render(at t: Double) -> NSImage {
    aq.update(time: t)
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
        let path = (dir as NSString).appendingPathComponent(String(format: "f%05d.png", i))
        guard writePNG(img, to: path) else { print("failed frame \(i)"); exit(1) }
        if i % 30 == 0 { print(String(format: "frame %d/%d t=%.2f (%.2f s/frame)", i, n, t, Date().timeIntervalSince(s) / Double(i + 1))) }
    }
    let per = Date().timeIntervalSince(s) / Double(max(1, n))
    print(String(format: "rendered %d frames, %.2f s/frame", n, per))
    let ff = Process()
    ff.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    ff.arguments = ["-y", "-loglevel", "error", "-framerate", String(opt.fps), "-i", (dir as NSString).appendingPathComponent("f%05d.png"),
                    "-c:v", "libx264", "-preset", "slow", "-crf", String(opt.crf), "-pix_fmt", "yuv420p", "-movflags", "+faststart", opt.out]
    try ff.run()
    ff.waitUntilExit()
    if opt.keepFrames == nil { try? fm.removeItem(atPath: dir) }
    print(ff.terminationStatus == 0 ? "wrote \(opt.out)" : "ffmpeg failed (\(ff.terminationStatus))")
}
