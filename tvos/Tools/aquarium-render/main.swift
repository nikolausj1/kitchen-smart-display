// aquarium-render: renders the Aquarium scene offscreen (SCNRenderer on the Metal device, no window)
// to PNG stills and mp4 clips, for look development and regression stills.
//
//   aquarium-render --still 5 --out tank.png [--size 3840x2160] [--seed 1]
//   aquarium-render --clip 0 12 --fps 30 --out clip.mp4 [--size 1920x1080] [--crf 20]
//   options: --waterline <cm>  --quality mac|tv  --aa 1|4  --keep-frames <dir>
//   sleeve:  --drop cover.png@2.0 (repeat)  --title "Golden Hour" --artist "Wandering Lights" (repeat, in order)
//            --arrival lean|stack|knock (repeat, in order)  --resting cover.png (already in the tank, repeat)
//            --sleeve-seed N  --sleeve-log  --sleeve-check <seconds> (physics only, prints the outcome)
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
    var drops: [(String, Double)] = []
    var titles: [String] = []
    var artists: [String] = []
    var arrivals: [String] = []
    var resting: [String] = []
    var sleeveSeed: UInt64 = 1
    var sleeveLog = false
    var sleeveCheck: Double?
}

func usage() -> Never {
    print("""
    usage: aquarium-render --still <t> --out <png> | --clip <start> <duration> --out <mp4>
           [--fps 30] [--size 3840x2160|1920x1080] [--seed N] [--waterline cm] [--quality mac|tv]
           [--aa 1|4] [--crf 20] [--keep-frames dir]
           [--drop cover.png@t ...] [--title T ...] [--artist A ...] [--arrival lean|stack|knock ...]
           [--resting cover.png ...] [--sleeve-seed N] [--sleeve-log] [--sleeve-check seconds]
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
        case "--drop":
            let v = next()
            guard let at = v.lastIndex(of: "@"), let t = Double(v[v.index(after: at)...]) else { usage() }
            o.drops.append((String(v[..<at]), t))
        case "--title": o.titles.append(next())
        case "--artist": o.artists.append(next())
        case "--arrival": o.arrivals.append(next())
        case "--resting": o.resting.append(next())
        case "--sleeve-seed": o.sleeveSeed = UInt64(next()) ?? 1
        case "--sleeve-log": o.sleeveLog = true
        case "--sleeve-check": o.sleeveCheck = Double(next())
        case "-h", "--help": usage()
        default: usage()
        }
    }
    if o.still == nil && o.clip == nil && o.sleeveCheck == nil { usage() }
    return o
}

func writePNG(_ image: NSImage, to path: String) -> Bool {
    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
    let url = URL(fileURLWithPath: path)
    let jpg = path.lowercased().hasSuffix(".jpg") || path.lowercased().hasSuffix(".jpeg")
    guard let dst = CGImageDestinationCreateWithURL(url as CFURL, (jpg ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(dst, cg, jpg ? [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary : nil)
    return CGImageDestinationFinalize(dst)
}

setvbuf(stdout, nil, _IOLBF, 0)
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
    case "silt": break
    default: print("AQ_OFF: unknown \(k)")
    }
}

let t0 = Date()
let aq = AquariumScene(device: device, seed: opt.seed, tank: tank, quality: quality)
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
// The sleeve drop (Sleeve/AquariumSleeveDrop.swift)
func loadImage(_ path: String) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { print("cannot read \(path)"); return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}
var sleeveDrop: AquariumSleeveDrop?
if !opt.drops.isEmpty || !opt.resting.isEmpty {
    let off = (ProcessInfo.processInfo.environment["AQ_OFF"] ?? "").split(separator: ",")
    var phys = AquariumSleevePhysics()
    phys.apply(overrides: ProcessInfo.processInfo.environment["AQ_SLEEVE_PHYS"] ?? "")
    let d = AquariumSleeveDrop(scene: aq, seed: opt.sleeveSeed, physics: phys, buildVisuals: opt.sleeveCheck == nil)
    d.log = opt.sleeveLog || opt.sleeveCheck != nil
    if off.contains("silt") { d.siltEnabled = false }
    let names = ["Golden Hour", "Paper Moons", "Slow Tide", "Night Drive"]
    let artists = ["Wandering Lights", "The Lanterns", "Harbor Lights", "Coastline"]
    var k = 0
    func track(_ path: String) -> AquariumSleeveDrop.Track {
        let t = k < opt.titles.count ? opt.titles[k] : names[k % names.count]
        let a = k < opt.artists.count ? opt.artists[k] : artists[k % artists.count]
        k += 1
        return AquariumSleeveDrop.Track(cover: loadImage(path), title: t, artist: a)
    }
    for r in opt.resting { d.place(track(r)) }
    for (i, (path, t)) in opt.drops.enumerated() {
        let arr = i < opt.arrivals.count ? AquariumSleeveDrop.Arrival(rawValue: opt.arrivals[i]) : (opt.arrivals.count == 1 ? AquariumSleeveDrop.Arrival(rawValue: opt.arrivals[0]) : nil)
        d.drop(track(path), at: t, arrival: arr)
    }
    aq.sleeve = d
    sleeveDrop = d
}
for k in (ProcessInfo.processInfo.environment["AQ_OFF"] ?? "").split(separator: ",") where k == "silt" { _ = k }
if let secs = opt.sleeveCheck, let d = sleeveDrop {
    let s = Date()
    var t = 0.0
    while t <= secs { aq.update(time: t); t += 1.0 / 30 }
    for line in d.summary() { print(line) }
    print(String(format: "checked %.0f s of drop physics in %.2f s", secs, Date().timeIntervalSince(s)))
    exit(0)
}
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
    // Frames go straight into ffmpeg's stdin as raw RGBA (no frame files on disk). --keep-frames still
    // writes PNGs for debugging, if asked.
    let fm = FileManager.default
    let n = Int((dur * opt.fps).rounded())
    let ff = Process()
    ff.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    ff.arguments = ["-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(opt.width)x\(opt.height)",
                    "-framerate", String(opt.fps), "-i", "-",
                    "-c:v", "libx264", "-preset", "slow", "-crf", String(opt.crf), "-pix_fmt", "yuv420p", "-movflags", "+faststart", opt.out]
    let pipe = Pipe()
    ff.standardInput = pipe
    try ff.run()
    let w = opt.width, h = opt.height
    var buf = [UInt8](repeating: 0, count: w * h * 4)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    if let dir = opt.keepFrames { try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    _ = render(at: start)
    let s = Date()
    for i in 0..<n {
        let t = start + Double(i) / opt.fps
        let img = render(at: t)
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { print("no image"); exit(1) }
        buf.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        buf.withUnsafeBytes { pipe.fileHandleForWriting.write(Data($0)) }
        if let dir = opt.keepFrames { _ = writePNG(img, to: (dir as NSString).appendingPathComponent(String(format: "f%05d.png", i))) }
        if i % 30 == 0 { print(String(format: "frame %d/%d t=%.2f (%.2f s/frame)", i, n, t, Date().timeIntervalSince(s) / Double(i + 1))) }
    }
    let per = Date().timeIntervalSince(s) / Double(max(1, n))
    print(String(format: "rendered %d frames, %.2f s/frame", n, per))
    try pipe.fileHandleForWriting.close()
    ff.waitUntilExit()
    print(ff.terminationStatus == 0 ? "wrote \(opt.out)" : "ffmpeg failed (\(ff.terminationStatus))")
}
