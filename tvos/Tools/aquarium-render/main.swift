// aquarium-render: renders the Aquarium scene offscreen (SCNRenderer on the Metal device, no window)
// to PNG stills and mp4 clips, for look development and regression stills.
//
//   aquarium-render --still 5 --out tank.png [--size 3840x2160] [--seed 1]
//   aquarium-render --clip 0 12 --fps 30 --out clip.mp4 [--size 1920x1080] [--crf 20]
//   options: --waterline <cm>  --quality mac|tv  --aa 1|4  --keep-frames <dir>
//   fish (look development, see Sources/Aquarium/Fish/README.md):
//     --fish tetra:A|B|C|ABC [--fish-count 25] [--fish-assets dir] [--lineup]
//     --fish angelfish:A|B|C|ABC   the angelfish pair (AquariumAngelfishPair; --fish-count defaults to 2)
//     --fish may repeat (--fish tetra:B --fish angelfish:C); --cast-scale k (default 1.5) scales every species
//     --cast   the product assembly (AquariumStage.assemble): the cast through AquariumCast.install at --cast-scale (tetras,
//              angelfish pair, puffer; default builds) and the sleeve drop, on the product scene
//     --test-stems row|grove   synthetic firm plant stems (drawn as dark rods) for the stem-weaving test
//     --zoom tetraN,s | angelN,s   the crop follows that tetra or angelfish
//     --zoom anemoneN,s | urchinN,s | wormN,s | starfishN,s   a crop centred on that reef creature (AQ_OFF=dof for sharp)
//     --zoom cx,cy,scale   crop the 4K frame around (cx, cy) (frame fractions, y down) and enlarge it;
//     --zoom follow,scale  the crop follows the school (the product camera never moves: this is a crop)
//     --zoom fishN,scale   the crop follows fish N
//     --disturb t,x,y,z,strength   raise a startle at time t (true cm), repeatable
//     --tap t,side,strength   knock on the glass at time t (side left|right|front|unknown, strength 0...1; repeatable;
//                             AquariumScene.tapGlass, docs/designs/aquarium-tap-the-glass.md)
//   sleeve:  --drop cover.png@2.0 (repeat)  --title "Golden Hour" --artist "Wandering Lights" (repeat, in order)
//            --arrival lean|stack|knock|dive|glide|tumble|fork (repeat, in order)  --resting cover.png (already in the tank, repeat)
//            --sleeve-seed N  --sleeve-log  --sleeve-check <seconds> (physics only, prints the outcome)
//            --sleeve-scale 1.3 (size relative to a real 31.4 cm LP jacket; default 1.3)
//   aquascape: (default: the product's seeded pick from the open-sand pool for --seed, black)
//            --layout A|B|C|D|E|random:N  --pusher t0,t1,x0,y0,z0,x1,y1,z1,radius (synthetic plant pusher, repeat)
//            --sleeve-side cm (physics sleeve for --sleeve-check)
//            --haul t0,x0,z0,x1,z1,speed: from scene time t0 a scripted grip takes the retired sleeve by the rim point
//              nearest (x0, z0) and drags it toward (x1, z1) at speed cm/s (lets go out of view past the tank's end)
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
    /// --layout given; otherwise the product's seeded pick from the open-sand pool (AquariumStageConfig.resolvedOptions)
    var layoutGiven = false
    var fish: [String] = []
    var castScale: Float = AquariumCast.defaultScale
    var cast = false
    var testStems: String?
    var followKind: String?
    var fishCount: Int?
    var puffs: [Double] = []
    var puffInterval: ClosedRange<Float>?
    var pufferStart: SIMD3<Float>?
    var pufferApproach: SIMD3<Float>?
    var followPuffer = false
    /// round 3: --zoom pleco,s / gourami,s follow those; --pleco-glass x,y pins the pleco there; --pleco-move t lets go
    var followOther: String?
    var plecoGlass: SIMD2<Float>?
    var plecoMoves: [Double] = []
    var noPleco = false
    var fishAssets: String?
    var lineup = false
    var zoom: (cx: Double, cy: Double, scale: Double, follow: Bool)?
    var followReef: (kind: String, index: Int)?
    var followFish: Int?
    var disturb: [(Double, Float, Float, Float, Float)] = []
    /// --tap t,side,strength: a knock on the glass (repeatable)
    var taps: [(Double, AquariumGlassSide, Float)] = []
    var drops: [(String, Double)] = []
    var titles: [String] = []
    var artists: [String] = []
    var arrivals: [String] = []
    var resting: [String] = []
    var sleeveSeed: UInt64 = 1
    var sleeveScale: Float?
    var sleeveLog = false
    var sleeveCheck: Double?
    /// --haul t0,x0,z0,x1,z1,speed: a scripted grip drags the retired sleeve (the crayfish's part, for review)
    var haul: [Float]?
    var reactCheck: Double?
    /// --solid-check s (round 4): no rendering; count the bottom crew's limb points inside the bed, stone, wood, an album or the glass
    var solidCheck: Double?
    var fishSolidCheck: Double?
    /// --sleeve-side cm: the physics sleeve's side for --sleeve-check (31.4 today; 41 is 1.3x, 47 is 1.5x)
    var sleeveSide: Float?
    /// --pusher t0,t1,x0,y0,z0,x1,y1,z1,radius: a synthetic plant pusher moving in a straight line (repeatable)
    var pushers: [(Double, Double, SIMD3<Float>, SIMD3<Float>, Float)] = []
    /// bottom crew (Sources/Aquarium/Creatures): --crew installs it without the cast; --zoom crayfish,s | snail,s follows
    var crew = false
    var followCrew: String?
    var mockRetired: [Double] = []
    /// round 4: --mock-net-fish, a stand-in fish that acts out the net's catch plan (MockNetFish.swift)
    var mockNetFish = false
    var mockStickerFish = false
    var mockNet: [(AquariumNetState.CatchPlan, Double, Bool)] = []
    var feed: [Double] = []
    var forceHaul = false
    var songLength: Double?
    var songStarts: [Double] = []
    var pauses: [(Double, Double)] = []
    var crewMembers: String?
    /// round 4 (critters): --tank "Coral Reef" builds that preset's whole stage (layout, community, mood, water)
    var tank: String?
    var followCritter: (String, Int)?
    /// round 4 (softbody): --soft octopus,moon_jelly:12,sea_nettle:3 (AquariumSoftBodies); --zoom octopus,s | jellyN,s | nettleN,s
    var soft: String?
    var followSoft: String?
}

func usage() -> Never {
    print("""
    usage: aquarium-render --still <t> --out <png> | --clip <start> <duration> --out <mp4>
           [--fps 30] [--size 3840x2160|1920x1080] [--seed N] [--waterline cm] [--quality mac|tv]
           [--aa 1|4] [--crf 20] [--keep-frames dir]
           [--layout A|B|C|D|E|random:N] [--background black|frosted] [--stone dragon|seiryu] [--bare]
           [--fish species:methods ...] [--fish-count N] [--cast-scale 1.5] [--lineup] [--zoom ...] [--disturb t,x,y,z,s] [--tap t,side,s]
           [--drop cover.png@t ...] [--title T ...] [--artist A ...] [--arrival lean|stack|knock|dive|glide|tumble|fork ...]
           [--resting cover.png ...] [--sleeve-seed N] [--sleeve-scale 1.3] [--sleeve-log] [--sleeve-check seconds]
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
        case "--layout":
            // A|B|C|D|E, or random:N (the seeded pick from the open-sand pool, as the app does per day)
            let v = next()
            o.layoutGiven = true
            if v.lowercased().hasPrefix("random") {
                let seed = UInt64(v.split(separator: ":").last.flatMap { UInt64($0) } ?? 1)
                o.options.layout = AquariumLayoutChoice.random(seed: seed)
                print("layout: random:\(seed) -> \(o.options.layout.rawValue) (\(o.options.layout.summary))")
            } else {
                guard let l = AquariumLayoutChoice(rawValue: v.uppercased()) else { usage() }; o.options.layout = l
            }
        case "--sleeve-side": o.sleeveSide = Float(next())
        case "--background": guard let b = AquariumBackground(rawValue: next().lowercased()) else { usage() }; o.options.background = b
        case "--stone": guard let s = AquariumStone(rawValue: next().lowercased()) else { usage() }; o.options.stone = s
        case "--bare": o.options.scape = false
        case "--fish": o.fish.append(next())
        case "--cast-scale": o.castScale = Float(next()) ?? AquariumCast.defaultScale
        case "--cast": o.cast = true
        case "--test-stems": o.testStems = next()
        case "--fish-count": o.fishCount = Int(next())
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
        case "--fish-assets": o.fishAssets = next()
        case "--pleco-glass":
            let p = next().split(separator: ",").compactMap { Float($0) }
            if p.count == 2 { o.plecoGlass = SIMD2(p[0], p[1]) }
        case "--pleco-move": o.plecoMoves.append(Double(next()) ?? 0)
        case "--no-pleco": o.noPleco = true
        case "--lineup": o.lineup = true
        case "--zoom":
            let p = next().split(separator: ",").map(String.init)
            guard p.count == 3 || p.count == 2 else { usage() }
            if p[0] == "follow" { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true) }
            else if p[0] == "puffer" { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followPuffer = true }
            else if p[0] == "octopus" || p[0].hasPrefix("jelly") || p[0].hasPrefix("nettle") || p[0].hasPrefix("nudi") || p[0] == "cuttlefish" { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followSoft = p[0] }
            else if p[0] == "crayfish" || p[0] == "snail" || p[0] == "cory" || p[0].hasPrefix("shrimp") { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followCrew = p[0] }
            else if let k = ["seahorse", "eel", "mantis", "axolotl"].first(where: { p[0].hasPrefix($0) }) {
                o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followCritter = (k, Int(p[0].dropFirst(k.count)) ?? 0)
            }
            else if p[0] == "pleco" || p[0].hasPrefix("gourami") { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followOther = p[0] }
            else if p[0].hasPrefix("fish") { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followFish = Int(p[0].dropFirst(4)) ?? 0 }
            else if let k = ["anemone", "urchin", "worm", "starfish", "zoanthid"].first(where: { p[0].hasPrefix($0) }) {
                // the reef: a crop centred on that creature (AQ_OFF=dof for sharp close-ups)
                o.zoom = (0.5, 0.5, Double(p[1]) ?? 6, true); o.followReef = (k, Int(p[0].dropFirst(k.count)) ?? 0)
            }
            else if p[0].hasPrefix("betta") { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followOther = "betta" }
            else if p[0].hasPrefix("archerfish") { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followOther = "archerfish" }
            else if p[0].hasPrefix("lionfish") { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followOther = "lionfish" }
            else if p[0].hasPrefix("clownfish") { o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followOther = p[0] }
            else if let id = AquariumCommunity.speciesIDs.first(where: { p[0].hasPrefix($0) }) {
                // round 4: a community school of the cast (AQ_COMMUNITY / AQ_SPECIES): --zoom rummynose3,10
                o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followOther = p[0]; _ = id
            }
            else if p[0].hasPrefix("tetra") || p[0].hasPrefix("angel") {
                let kind = p[0].hasPrefix("tetra") ? "tetra" : "angel"
                o.zoom = (0.5, 0.5, Double(p[1]) ?? 4, true); o.followKind = kind
                o.followFish = Int(p[0].dropFirst(kind.count)) ?? 0
            }
            else { o.zoom = (Double(p[0]) ?? 0.5, Double(p[1]) ?? 0.5, Double(p[2]) ?? 4, false) }
        case "--disturb":
            let p = next().split(separator: ",").compactMap { Double($0) }
            guard p.count == 5 else { usage() }
            o.disturb.append((p[0], Float(p[1]), Float(p[2]), Float(p[3]), Float(p[4])))
        case "--tap":
            let p = next().split(separator: ",").map(String.init)
            guard p.count == 3, let t = Double(p[0]), let side = AquariumGlassSide(rawValue: p[1].lowercased()), let k = Float(p[2]) else { usage() }
            o.taps.append((t, side, k))
        case "--drop":
            let v = next()
            guard let at = v.lastIndex(of: "@"), let t = Double(v[v.index(after: at)...]) else { usage() }
            o.drops.append((String(v[..<at]), t))
        case "--title": o.titles.append(next())
        case "--artist": o.artists.append(next())
        case "--arrival": o.arrivals.append(next())
        case "--resting": o.resting.append(next())
        case "--sleeve-seed": o.sleeveSeed = UInt64(next()) ?? 1
        case "--sleeve-scale": o.sleeveScale = Float(next())
        case "--sleeve-log": o.sleeveLog = true
        case "--sleeve-check": o.sleeveCheck = Double(next())
        case "--haul": o.haul = next().split(separator: ",").compactMap { Float($0) }
        case "--react-check": o.reactCheck = Double(next())
        case "--solid-check": o.solidCheck = Double(next())
        case "--fish-solid-check": o.fishSolidCheck = Double(next())   // round 4 (fishlife): fish body-point penetrations over s seconds
        case "--pusher":
            let p = next().split(separator: ",").compactMap { Float($0) }
            guard p.count == 9 else { usage() }
            o.pushers.append((Double(p[0]), Double(p[1]), SIMD3(p[2], p[3], p[4]), SIMD3(p[5], p[6], p[7]), p[8]))
        case "--soft": o.soft = next()
        case "--crew": o.crew = true
        case "--tank": o.tank = next()
        case "--critters": setenv("AQ_CRITTERS", next(), 1)
        case "--crew-members": o.crewMembers = next()
        case "--mock-retired-sleeve": o.mockRetired.append(Double(next()) ?? 5)
        case "--mock-net-fish": o.mockNetFish = true
        case "--mock-sticker-fish": o.mockStickerFish = true
        case "--feed": o.feed.append(Double(next()) ?? 5)   // round 4: feeding time at t (repeatable)
        case "--mock-net":
            // round 4: plan,t0[,R] (plan none|nearMiss|wriggleFree|leapFromNet; R: the same path from the right), repeatable
            let v = next().split(separator: ",")
            let plans: [String: AquariumNetState.CatchPlan] = ["none": .none, "nearMiss": .nearMiss, "wriggleFree": .wriggleFree, "leapFromNet": .leapFromNet]
            guard v.count >= 2, let pl = plans[String(v[0])], let t0 = Double(v[1]) else { usage() }
            o.mockNet.append((pl, t0, v.count > 2 && v[2] == "R"))
        case "--force-haul": o.forceHaul = true
        case "--song-length": o.songLength = Double(next())
        case "--song-start": o.songStarts.append(Double(next()) ?? 0)
        case "--pause":
            let p = next().split(separator: ",").compactMap { Double($0) }
            if p.count == 2 { o.pauses.append((p[0], p[1])) }
        case "-h", "--help": usage()
        default: usage()
        }
    }
    if o.still == nil && o.clip == nil && o.sleeveCheck == nil && o.reactCheck == nil && o.solidCheck == nil && o.fishSolidCheck == nil { usage() }
    if o.cast && o.fish.isEmpty { o.fish = ["cast"] }
    // the product's scene unless asked otherwise: the seeded open-sand layout, black, the default sleeve size
    if !o.layoutGiven {
        var c = AquariumStageConfig(); c.seed = o.seed
        o.options.layout = c.resolvedOptions.layout
        print("layout: the product pick for seed \(o.seed) -> \(o.options.layout.rawValue) (\(o.options.layout.summary))")
    }
    if let side = o.sleeveSide { o.sleeveScale = side / AquariumSleevePhysics.lpSide }
    if let sc = o.sleeveScale { o.options.sleeveScale = sc }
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
    let jpg = path.lowercased().hasSuffix(".jpg") || path.lowercased().hasSuffix(".jpeg")
    guard let dst = CGImageDestinationCreateWithURL(url as CFURL, (jpg ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(dst, cg, jpg ? [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary : nil)
    return CGImageDestinationFinalize(dst)
}

setvbuf(stdout, nil, _IOLBF, 0)
// --app-bench: the scene as the Apple TV app builds it, timed (AppBench.swift)
if CommandLine.arguments.contains("--app-bench") { runAppBench(); exit(0) }
// --qa-run NAME: one preset at real speed with songs, a feeding, a tap and a swap, checked (QARun.swift)
if CommandLine.arguments.contains("--qa-run") { runQA(); exit(0) }
// round 4 tank presets: stills per preset and mood, the filmed swap, the swap memory bench (TankBench.swift)
// round 4 (gravel): the preset stills need the shipped assets too (they ran before this was set: no gravel, no textures)
AquariumAssets.searchPaths = [URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Resources/Aquarium")]
if CommandLine.arguments.contains(where: { ["--preset", "--swap-clip", "--swap-bench", "--preset-clip"].contains($0) }) { runTankBench(); exit(0) }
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

// shipped assets (textures) straight from the source tree
AquariumAssets.searchPaths = [URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Resources/Aquarium")]
let t0 = Date()
let fishAssetsPath = opt.fishAssets ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Resources/Aquarium/fish").path
AquariumFishAssets.baseURL = URL(fileURLWithPath: fishAssetsPath)
// the physics-only checks build the scene without a Metal device (no caustics, mirrors or dent texture: they
// only cost GPU round trips there and change nothing the checks measure)
let checkOnly = opt.sleeveCheck != nil || opt.reactCheck != nil || opt.solidCheck != nil || opt.fishSolidCheck != nil
// --cast: the product assembly (AquariumStage.assemble: the scene, the cast at --cast-scale, the sleeve
// drop), exactly what the app builds; anything else builds the scene alone and adds what the flags ask for
var sleevePhys = AquariumSleevePhysics(scale: opt.options.sleeveScale)
sleevePhys.apply(overrides: ProcessInfo.processInfo.environment["AQ_SLEEVE_PHYS"] ?? "")
if let mm = opt.crewMembers {
    var m: AquariumBottomCrew.Members = []
    for k in mm.split(separator: ",") { switch k { case "crayfish": m.insert(.crayfish); case "snail": m.insert(.snail); case "cory", "corydoras": m.insert(.corydoras); case "shrimp": m.insert(.shrimp); default: print("crew: unknown member \(k)") } }
    AquariumBottomCrew.defaultMembers = m
}
let show: AquariumStage? = {
    guard opt.fish == ["cast"] || opt.tank != nil else { return nil }
    var c = AquariumStageConfig()
    c.quality = quality; c.seed = opt.seed; c.options = opt.options; c.castScale = opt.castScale
    if let tn = opt.tank {
        guard let p = AquariumTankPreset.named(tn) else { print("unknown tank \(tn)"); exit(2) }
        c.apply(p)
        if opt.layoutGiven { c.options?.layout = opt.options.layout }
    }
    c.sleeveSeed = opt.sleeveSeed; c.sleevePhysics = sleevePhys; c.sleeveVisuals = opt.sleeveCheck == nil
    return AquariumStage.assemble(device: checkOnly ? nil : device, tank: tank, config: c)
}()
let aq = show?.scene ?? AquariumScene(device: checkOnly ? nil : device, seed: opt.seed, tank: tank, quality: quality, options: opt.options)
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
    FishProfiler.enabled = true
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
var angels: AquariumAngelfishPair?
var puffer: AquariumPuffer?
/// What the zoom follows and the log reads, whichever fish component is in the tank.
var fishCentroid: (() -> SIMD3<Float>)?
var fishPositions: (() -> [SIMD3<Float>])?
var fishDebug: ((Int) -> [Float])?
// --test-stems: synthetic firm stems the fish must weave round (the plant worker publishes the real ones
// through AquariumScene.stemObstacles), drawn as dark rods so the test reads in a clip.
if let ts = opt.testStems {
    var stems: [AquariumStemObstacle] = []
    func ground(_ x: Float, _ z: Float) -> Float { aq.sandHeight(x: x, z: z) }
    if ts == "grove" {
        var r = AquariumRandom(seed: 99)
        for _ in 0..<26 {
            let x = r.range(-40, 40), z = r.range(-36, -12)
            stems.append(AquariumStemObstacle(base: SIMD3(x, ground(x, z), z), height: r.range(40, 62), radius: r.range(0.35, 0.8), softness: r.range(0, 0.35)))
        }
    } else {
        for k in 0..<11 {
            let x = Float(k - 5) * 8, z: Float = -22 + (k % 2 == 0 ? 0 : 5)
            stems.append(AquariumStemObstacle(base: SIMD3(x, ground(x, z), z), height: 62, radius: 0.6, softness: 0.1))
        }
    }
    FishStemIndex.testStems = stems
    let mat = SCNMaterial()
    mat.lightingModel = .physicallyBased
    mat.diffuse.contents = NSColor(calibratedRed: 0.16, green: 0.22, blue: 0.1, alpha: 1)
    mat.roughness.contents = NSNumber(value: 0.7)
    for st in stems {
        let c = SCNCylinder(radius: CGFloat(st.radius), height: CGFloat(st.height))
        c.radialSegmentCount = 10
        c.materials = [mat]
        let n = SCNNode(geometry: c)
        n.simdPosition = st.base + SIMD3(0, st.height / 2, 0)
        aq.waterRoot.addChildNode(n)
    }
    print("test stems: \(stems.count) (\(ts))")
}
// --fish may repeat (tetra:B --fish angelfish:C); the zoom and the log follow the first one given. Every
// species is built at --cast-scale (default 1.5) and they share one FishSociety (they see each other).
let society = FishSociety()
for spec in opt.fish {
    let parts = spec.split(separator: ":").map(String.init)
    let tf = Date()
    if parts[0] == "cast" {
        guard let cast = show?.cast else { print("fish: could not build the cast from \(fishAssetsPath)"); exit(1) }
        school = cast.tetras; angels = cast.angelfish; puffer = cast.puffer
        if let p = cast.puffer { p.forcedPuffs = opt.puffs }
        if let pl = cast.pleco {
            if opt.noPleco { pl.node.isHidden = true }
            pl.pinGlass = opt.plecoGlass
            pl.forcedMoves = opt.plecoMoves
            print("fish: pleco \(pl.triangleCount) tris, \(String(format: "%.1f", pl.lengthCM)) cm")
        }
        if opt.puffInterval != nil { print("fish: --puff-interval applies to --fish puffer only (the cast keeps its own spacing)") }
        fishCentroid = { let ps = cast.positions; return ps.reduce(SIMD3<Float>.zero, +) / Float(max(1, ps.count)) }
        fishPositions = { cast.positions }
        fishDebug = { cast.tetras?.debugState($0) ?? [] }
        print(String(format: "fish: the cast at %.2fx built in %.2f s (tetra %@ %@ tris, angelfish %@, puffer %@)", opt.castScale, Date().timeIntervalSince(tf),
                     AquariumCast.defaultMethods.tetra.rawValue, cast.tetras.map { "\($0.triangleCounts.first ?? 0)" } ?? "-",
                     AquariumCast.defaultMethods.angelfish.rawValue, AquariumCast.defaultMethods.puffer.rawValue))
        continue
    }
    if parts[0] == "puffer" {
        let builds = (parts.count > 1 ? parts[1] : AquariumCast.defaultMethods.puffer.rawValue).compactMap { PufferBuild(rawValue: String($0)) }
        var ps = PufferSpec().scaled(by: opt.castScale)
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
            p.lineup = (0..<n).map { i in SIMD3<Float>((Float(i) - (nn - 1) / 2) * 30 * opt.castScale, 38, -12) }
        }
        p.forcedPuffs = opt.puffs
        p.society = society
        aq.addAnimals(p)
        puffer = p
        if fishCentroid == nil { fishCentroid = { p.centroid }; fishPositions = { p.positions }; fishDebug = { p.debugState($0) } }
        print(String(format: "fish: puffer x%d (%@) built in %.2f s", n, builds.map { $0.rawValue }.joined(), Date().timeIntervalSince(tf)))
        continue
    }
    let sp0 = FishSpecies.named(parts.first ?? "tetra") ?? .cardinalTetra
    let sp = sp0.scaled(by: opt.castScale)
    if sp.gait == .scull {
        let methods = (parts.count > 1 ? parts[1] : AquariumCast.defaultMethods.angelfish.rawValue).compactMap { FishMethod(rawValue: String($0)) }
        let n = opt.lineup ? max(1, methods.count) : (opt.fishCount ?? 2)
        guard let a = AquariumAngelfishPair(scene: aq, species: sp, methods: methods.isEmpty ? [.mesh] : methods, count: n) else {
            print("fish: could not build \(spec) from \(fishAssetsPath)"); exit(1)
        }
        if opt.lineup {
            let k = Float(n)
            if let y = ProcessInfo.processInfo.environment["AQ_LINEUP_YAW"], let v = Float(y) { a.lineupYaw = v }
            let gap = sp.lengthCM * 1.45
            a.lineup = (0..<n).map { i in SIMD3<Float>((Float(i) - (k - 1) / 2) * gap, 58, -14) }
        }
        a.society = society
        aq.addAnimals(a)
        angels = a
        if fishCentroid == nil { fishCentroid = { a.centroid }; fishPositions = { a.positions }; fishDebug = { a.debugState($0) } }
        print(String(format: "fish: %@ x%d (%@) built in %.2f s", sp.id, n, methods.map { $0.rawValue }.joined(), Date().timeIntervalSince(tf)))
    } else {
        let methods = (parts.count > 1 ? parts[1] : AquariumCast.defaultMethods.tetra.rawValue).compactMap { FishMethod(rawValue: String($0)) }
        let n = opt.lineup ? max(1, methods.count) : (opt.fishCount ?? 25)
        guard let s = AquariumFishSchool(scene: aq, species: sp, methods: methods.isEmpty ? [.mesh] : methods, count: n) else {
            print("fish: could not build \(spec) from \(fishAssetsPath)"); exit(1)
        }
        if opt.lineup {
            let k = Float(n)
            if let y = ProcessInfo.processInfo.environment["AQ_LINEUP_YAW"], let v = Float(y) { s.lineupYaw = v }
            s.lineup = (0..<n).map { i in SIMD3<Float>((Float(i) - (k - 1) / 2) * 5.5 * opt.castScale, 38, -4) }
        }
        s.society = society
        aq.addAnimals(s)
        school = s
        if fishCentroid == nil { fishCentroid = { s.centroid }; fishPositions = { s.positions }; fishDebug = { s.debugState($0) } }
        print(String(format: "fish: %@ x%d (%@, %@ tris each) built in %.2f s", sp.id, n, methods.map { $0.rawValue }.joined(),
                     s.triangleCounts.map(String.init).joined(separator: "/"), Date().timeIntervalSince(tf)))
    }
}
// the bottom crew: the stage's (with --cast), or installed here with --crew
let crew: AquariumBottomCrew? = show?.bottomCrew ?? (opt.crew ? AquariumBottomCrew.install(in: aq, scale: opt.castScale, cast: nil) : nil)
// AQ_STATS=1 (round 4): the bottom crew's draw calls per pass (main, shadow, per mirror)
if ProcessInfo.processInfo.environment["AQ_STATS"] != nil, let c = crew {
    func count(_ name: String, _ n: SCNNode?) {
        guard let n else { return }
        var calls = 0, sh = 0, mi = 0, tris = 0
        n.enumerateHierarchy { x, _ in
            guard let g = x.geometry, !x.isHidden else { return }
            calls += g.elements.count
            for e in g.elements { tris += e.primitiveCount }
            if x.castsShadow { sh += g.elements.count }
            if x.categoryBitMask & AquariumScene.reflectedCategory != 0 { mi += g.elements.count }
        }
        print("stats crew \(name): \(calls) draws main, \(sh) shadow, \(mi) per mirror, \(tris) tris")
    }
    count("crayfish", c.crayfish?.node); count("corydoras", c.corydoras?.node); count("shrimp", c.shrimp?.node)
    count("snail", c.snail?.node)
}
if let c = crew?.crayfish {
    c.forceHaul = opt.forceHaul
    print("crew: crayfish \(c.triangleCount) tris")
}
var followTarget: (() -> SIMD3<Float>)?
if opt.followCrew == "crayfish", let c = crew?.crayfish { followTarget = { c.position + SIMD3(0, 2, 0) } }
if opt.followCrew == "snail", let s = crew?.snail { followTarget = { s.position } }
if opt.followCrew == "cory", let c = crew?.corydoras { followTarget = { c.centroid } }
if let (k, n) = opt.followCritter, let cr = show?.critters {
    switch k {
    case "seahorse": if let s = cr.seahorses { followTarget = { (s.positions.indices.contains(n) ? s.positions[n] : s.positions[0]) - SIMD3(0, 3.5, 0) } }
    default:
        let key = ["eel": "gardeneel"][k] ?? k
        if let a = cr.animals[key] as? AquariumCritterFollow { followTarget = { a.followPoint(n) } }
    }
}
if let f = opt.followCrew, f.hasPrefix("shrimp"), let s = crew?.shrimp { let n = Int(f.dropFirst(6)) ?? 0; followTarget = { s.positions.indices.contains(n) ? s.positions[n] : s.centroid } }
// --soft: the octopus and the jellyfish (Sources/Aquarium/Creatures/AquariumSoftBodies.swift)
let softBodies: [AquariumAnimals] = opt.soft.map { AquariumSoftBodies.install(spec: $0, in: aq) } ?? []
for a in softBodies {
    if let o = a as? AquariumOctopus { print("soft: octopus \(o.triangleCount) tris"); if opt.followSoft == "octopus" { followTarget = { o.position } } }
    if let nb = a as? AquariumNudibranchs, let f = opt.followSoft, f.hasPrefix("nudi") {
        let n = Int(f.dropFirst(4)) ?? 0
        print("soft: nudibranchs \(nb.triangleCount) tris")
        followTarget = { nb.positions.indices.contains(n) ? nb.positions[n] : .zero }
    }
    if let c = a as? AquariumCuttlefish { print("soft: cuttlefish \(c.triangleCount) tris"); if opt.followSoft == "cuttlefish" { followTarget = { c.position } } }
    if let j = a as? AquariumJellies {
        print("soft: \(j.kind.rawValue) x\(j.positions.count), \(j.triangleCount) tris each")
        let pre = j.kind == .moon ? "jelly" : "nettle"
        if let f = opt.followSoft, f.hasPrefix(pre) {
            let n = Int(f.dropFirst(pre.count)) ?? -1
            followTarget = { n >= 0 && n < j.positions.count ? j.positions[n] : j.centroid }
        }
    }
}
// --mock-retired-sleeve t: a dusty square lying face down from time t that implements AquariumSleeveHauling (the
// crayfish's haul before the real sleeve side is merged)
var mockSleeve: MockRetiredSleeve?
if opt.mockNetFish { aq.addAnimals(MockNetFish(scene: aq)) }
if opt.mockStickerFish { aq.addAnimals(MockStickerFish(scene: aq)) }
if !opt.mockNet.isEmpty { aq.addAnimals(MockNet(scene: aq, runs: opt.mockNet)) }
if !opt.feed.isEmpty, let food = AquariumFood.current { food.forced = (food.forced + opt.feed).sorted() }
// round 4 (fishlife): AQ_FISH_ACTIVITY=0.25 holds the fish at night activity (look development; a mood sets it in the app)
if let v = ProcessInfo.processInfo.environment["AQ_FISH_ACTIVITY"].flatMap({ Float($0) }) { aq.fishActivity = v }
if !opt.mockRetired.isEmpty {
    let m = MockRetiredSleeve(scene: aq, appearAt: opt.mockRetired, side: AquariumSleevePhysics.lpSide * opt.options.sleeveScale)
    aq.addAnimals(m)
    aq.sleeveHauling = m
    mockSleeve = m
}
// --song-length s: drive the snail as the app would (songs start at 0 and at every --song-start, --pause a,b)
if let len = opt.songLength, let sn = crew?.snail {
    let starts = ([0] + opt.songStarts).sorted()
    sn.playbackSource = { t in
        let st = starts.last { $0 <= t } ?? 0
        let paused = opt.pauses.contains { t >= $0.0 && t < $0.1 }
        var played = t - st
        for (a, b) in opt.pauses where a >= st && a < t { played -= min(t, b) - a }
        return (Float(min(1, max(0, played / len))), !paused, paused ? 0 : Float(1 / len), starts.firstIndex(of: st) ?? 0)
    }
}
// the zoom can follow one tetra or one angelfish (--zoom tetraN,s / angelN,s)
if let kind = opt.followKind {
    if kind == "tetra", let s = school { fishPositions = { s.positions } }
    if kind == "angel", let a = angels { fishPositions = { a.positions } }
}
// (the puffer watches the tetras and the angelfish through the shared FishSociety)
// AQ_FISH_LOG=file.csv: fish 0's motion per rendered frame (t, speed, drive, amp, Hz, yawRate, bend, x, y, z)
let fishLog: FileHandle? = ProcessInfo.processInfo.environment["AQ_FISH_LOG"].flatMap { p in
    FileManager.default.createFile(atPath: p, contents: nil); return FileHandle(forWritingAtPath: p) }
var pendingDisturb = opt.disturb.sorted { $0.0 < $1.0 }
var pendingTaps = opt.taps.sorted { $0.0 < $1.0 }
/// --tap: knocks on the glass due by t, at their own times.
func feedTaps(_ t: Double) {
    while let k = pendingTaps.first, k.0 <= t {
        pendingTaps.removeFirst()
        let felt = aq.tapGlass(side: k.1, strength: k.2, at: k.0)
        print(String(format: "tap t=%.2f side %@ strength %.2f, felt %.2f", k.0, k.1.rawValue, k.2, felt))
    }
}

// The sleeve drop (Sleeve/AquariumSleeveDrop.swift)
func loadImage(_ path: String) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { print("cannot read \(path)"); return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}
var sleeveDrop: AquariumSleeveDrop?
if show != nil || !opt.drops.isEmpty || !opt.resting.isEmpty {
    let off = (ProcessInfo.processInfo.environment["AQ_OFF"] ?? "").split(separator: ",")
    let d = show?.sleeve ?? AquariumSleeveDrop(scene: aq, seed: opt.sleeveSeed, physics: sleevePhys, buildVisuals: opt.sleeveCheck == nil)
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
    // the crayfish hauls the real retired sleeve (the mock stands in only when asked for)
    if mockSleeve == nil, show == nil { aq.sleeveHauling = d }
}
/// --haul: the scripted grip (state carried between frames)
var haulID: Int?
var haulGrip = SIMD3<Float>(repeating: 0)
var haulLastT = 0.0
var haulDone = false
func driveHaul(_ t: Double) {
    guard let h = opt.haul, h.count >= 6, let d = sleeveDrop, !haulDone, t >= Double(h[0]) else { return }
    let target = SIMD3<Float>(h[3], 0, h[4])
    if haulID == nil {
        guard let r = d.retiredSleeve, d.beginHaul(id: r.id) else { return }
        haulID = r.id
        // the rim point nearest (x0, z0), on the sand
        let l = r.orientation.inverse.act(SIMD3(h[1], r.position.y, h[2]) - r.position)
        let a = r.side / 2
        var g = SIMD3<Float>(max(-a, min(a, l.x)), max(-a, min(a, l.y)), 0)
        if abs(abs(g.x) - a) > abs(abs(g.y) - a) { g.y = g.y < 0 ? -a : a } else { g.x = g.x < 0 ? -a : a }
        haulGrip = r.position + r.orientation.act(g)
        haulLastT = t
    }
    guard let id = haulID else { return }
    let dt = Float(t - haulLastT); haulLastT = t
    var to = target - haulGrip; to.y = 0
    let dist = simd_length(to)
    let v = dist > 1e-3 ? to / dist * h[5] : .zero
    // a crayfish pulls in tugs: a little surge and pause in the speed
    let tug: Float = 0.75 + 0.45 * sin(Float(t) * 5.5)
    haulGrip += v * tug * min(dt, dist / max(h[5], 1e-3))
    haulGrip.y = aq.sandHeight(x: haulGrip.x, z: haulGrip.z) + 2.5
    d.haul(id: id, grip: haulGrip, velocity: v * tug)
    if dist < 1 {
        // (the board itself cannot leave the tank here, so it is let go in view and goes back to burying; the
        // crayfish lets go out of view behind the hardscape)
        d.endHaul(id: id, outOfView: false)
        haulDone = true
    }
}

if let secs = opt.sleeveCheck, let d = sleeveDrop {
    let s = Date()
    var t = 0.0
    while t <= secs { feedPushers(t); driveHaul(t); aq.update(time: t); t += 1.0 / 30 }
    for line in d.summary() { print(line) }
    print(String(format: "checked %.0f s of drop physics in %.2f s", secs, Date().timeIntervalSince(s)))
    exit(0)
}
// --solid-check s (round 4): no rendering; at 30 steps a second, every limb probe of the bottom crew (crayfish feet,
// knees, claw tips, antennae, body, tail; corydoras snout, belly, tail; shrimp; snail) tested against the bed, stone and
// wood, the albums (sleeveObstacles) and the glass. A probe deeper than 1.5 mm counts as a penetration.
if let secs = opt.solidCheck {
    var t = 0.0, frames = 0
    var byKind: [String: Int] = [:]
    var count: [String: Int] = [:], frameHits: [String: Int] = [:], worst: [String: (Float, String, SIMD3<Float>, Double)] = [:]
    func pen(_ p: SIMD3<Float>, animals: Bool = false) -> (Float, String) {
        var best: (Float, String) = (p.y - aq.sandHeight(x: p.x, z: p.z), "bed")
        if animals { for o in aq.movingObstacles where o.animal { let d = o.distance(to: p); if d < best.0 { best = (d, "crayfish") } } }
        if let n = aq.net { let d = AquariumBottomCrew.netDistance(n, p); if d < best.0 { best = (d, "net") } }
        if let h = aq.hardscape { let d = h.distance(to: p); if d < best.0 { best = (d, "stone/wood") } }
        for o in aq.sleeveObstacles { let d = o.distance(to: p); if d < best.0 { best = (d, "album") } }
        let g = min(aq.tank.width / 2 - abs(p.x), -p.z, aq.tank.depth + p.z)
        if g < best.0 { best = (g, "glass") }
        return best
    }
    while t <= secs {
        feedPushers(t); driveHaul(t); aq.update(time: t)
        var groups: [(String, [SIMD3<Float>])] = []
        if let c = crew?.crayfish { groups.append(("crayfish", c.limbPoints)) }
        if let c = crew?.corydoras { groups.append(("corydoras", c.limbPoints)) }
        if let c = crew?.shrimp { groups.append(("shrimp", c.limbPoints)) }
        if let c = crew?.snail { groups.append(("snail", c.limbPoints)) }
        for (name, pts) in groups {
            var hit = false
            for (pi, p) in pts.enumerated() where t >= 1 {
                let (d, what) = pen(p, animals: name == "shrimp" || name == "corydoras")
                if d < -0.15 {
                    count[name, default: 0] += 1; hit = true
                    byKind["\(name) probe \(pi) in \(what)", default: 0] += 1
                    if d < (worst[name]?.0 ?? 0) { worst[name] = (d, what, p, t) }
                }
            }
            if hit { frameHits[name, default: 0] += 1 }
        }
        frames += 1; t += 1.0 / 30
    }
    for name in ["crayfish", "corydoras", "shrimp", "snail"] {
        let w = worst[name]
        print(String(format: "solid %@: %d penetrating probes, %d of %d frames%@", name, count[name] ?? 0, frameHits[name] ?? 0, frames,
                     w.map { String(format: ", worst %.2f cm into %@ at (%.1f %.1f %.1f) t=%.1f", $0.0, $0.1, $0.2.x, $0.2.y, $0.2.z, $0.3) } ?? ""))
    }
    for (k, v) in byKind.sorted(by: { $0.value > $1.value }).prefix(24) { print("  \(k): \(v)") }
    exit(0)
}
// --react-check s: no rendering; once a second print how the fish stand toward the sleeve (look development
// of the reaction) and the deepest any fish got into wood, rock or a sleeve (should never be below zero).
// --fish-solid-check s (round 4, fishlife): no rendering; every frame every fish's body points (nose, tail, and for tall fish the top and
// the bottom of the disc) against the hardscape, the sleeves, the glass, the sand and the other fish, and prints the
// penetrations per kind (body point more than 0.3 cm inside; fish pairs overlapping more than a third of their bodies).
if let secs = opt.fishSolidCheck, let soc = show?.cast?.society {
    var t = 0.0
    var hits: [String: Int] = [:], worst: [String: Float] = [:], at: [String: SIMD3<Float>] = [:]
    var cur = SIMD3<Float>.zero
    var frames = 0
    func hit(_ k: String, _ depth: Float) { hits[k, default: 0] += 1; if depth >= (worst[k] ?? 0) { worst[k] = depth; at[k] = cur } }
    while t <= secs {
        aq.update(time: t)
        frames += 1
        if ProcessInfo.processInfo.environment["AQ_SOLID_DEBUG"] != nil, frames % 300 == 1, let r = soc.schools["rummynose"] {
            print(String(format: "t=%.0f rummynose %d bodies, lowest y %.1f", t, r.count, r.map { $0.position.y }.min() ?? 0),
                  show?.cast?.population?.summary ?? "")
            if let sc = show?.cast?.community.first(where: { $0.species.id == "rummynose" }) {
                var line = ""
                for i in 0..<sc.visitorCount { let d = sc.debugState(i); if d.count > 8 && d[7] < 12 { line += String(format: " [%d %@ pos %.1f %.1f %.1f v %.2f]", i, String(describing: sc.visitState(i)), d[6], d[7], d[8], d[0]) } }
                print("   low rummies:" + line)
            }
        }
        var bodies: [(FishBody, String)] = soc.tetras.map { ($0, "tetra") }
        for (k, v) in soc.schools { bodies += v.map { ($0, k) } }
        bodies += soc.angelfish.map { ($0, "angelfish") } + soc.puffers.map { ($0, "puffer") } + soc.gouramis.map { ($0, "gourami") }
        let tall: Set<String> = ["angelfish", "discus"]
        for (b, k) in bodies {
            let f = simd_length(b.forward) > 1e-3 ? simd_normalize(b.forward) : SIMD3<Float>(1, 0, 0)
            var pts = [b.position + f * b.radius * 0.95, b.position - f * b.radius * 0.95, b.position]
            if tall.contains(k) { pts += [b.position + SIMD3(0, b.radius * 0.75, 0), b.position - SIMD3(0, b.radius * 0.75, 0)] }
            for p in pts {
                cur = b.position
                if let h = aq.scape { let d = h.distance(to: p); if d < -0.3 { hit("hardscape:" + k, -d) } }
                for o in aq.sleeveObstacles { let d = o.distance(to: p); if d < -0.3 { hit("album:" + k, -d) } }
                if abs(p.x) > aq.tank.width / 2 + 0.3 || p.z > 0.3 || p.z < -aq.tank.depth - 0.3 { hit("glass:" + k, 1) }
                if p.y < aq.sandHeight(x: p.x, z: p.z) - 0.5 { hit("sand:" + k, aq.sandHeight(x: p.x, z: p.z) - p.y) }
            }
        }
        // fish through fish (centres closer than a third of the summed body radii; big fish only, the schools touch)
        let bigs = bodies.filter { $0.0.radius > 4 }
        for a in 0..<bigs.count { for c in (a + 1)..<max(a + 1, bigs.count) {
            let d = simd_length(bigs[a].0.position - bigs[c].0.position)
            if d < (bigs[a].0.radius + bigs[c].0.radius) * 0.33 { hit("fish:" + bigs[a].1 + "/" + bigs[c].1, 1) }
        } }
        t += 1.0 / 30
    }
    print(String(format: "solid check: %.0f s, %d frames", secs, frames))
    for k in hits.keys.sorted() { let a = at[k] ?? .zero; print(String(format: "  %@: %d body-point frames (deepest %.1f cm, fish at %.0f %.0f %.0f)", k, hits[k]!, worst[k] ?? 0, a.x, a.y, a.z)) }
    if hits.isEmpty { print("  no penetrations") }
    exit(0)
}
if let secs = opt.reactCheck {
    FishProfiler.enabled = true
    if !opt.taps.isEmpty { print(aq.hideMapSummary()) }
    var t = 0.0, next = 0.0
    var worstHS: Float = 1e3, worstSleeve: Float = 1e3, worstStem: Float = 1e3
    var stemHits = 0
    // the big fish on screen: seconds the puffer's and an angelfish's screen discs (half a body length) overlap,
    // and the longest the puffer stays within 20 cm of the newest resting sleeve's surface
    var overlapFrames = 0, frames = 0, overlapRun = 0, overlapLongest = 0, artFrames = 0
    var artBy = [Int](repeating: 0, count: 4)   // puffer, angel 0, angel 1, gouramis
    var artBottom = [Int](repeating: 0, count: 3)   // crayfish, pleco, snail (in front of the art, 2 cm or more)
    var nearRun = 0, nearLongest = 0, nearLongestAll: [Double] = []
    var lastRestCenter: SIMD3<Float>?
    func screen(_ p: SIMD3<Float>) -> (SIMD2<Float>, Float) {
        let k = aq.viewDistance / (aq.viewDistance - p.z * aq.tank.apparentDepthScale)
        return (SIMD2(p.x * k, (p.y - aq.tank.height / 2) * k), k)
    }
    func stats(_ ps: [SIMD3<Float>], _ c: SIMD3<Float>?) -> String {
        guard let c, !ps.isEmpty else { return "-" }
        let d = ps.map { simd_length(SIMD2($0.x - c.x, $0.z - c.z)) }
        return String(format: "mean %5.1f min %5.1f near<25 %2d", d.reduce(0, +) / Float(d.count), d.min()!, d.filter { $0 < 25 }.count)
    }
    var tapCostMax = 0.0, calmCostMax = 0.0
    while t <= secs {
        while let d = pendingDisturb.first, d.0 <= t {
            pendingDisturb.removeFirst()
            aq.disturb(AquariumDisturbance(position: SIMD3(d.1, d.2, d.3), strength: d.4, time: d.0))
        }
        feedTaps(t)
        let u0 = DispatchTime.now().uptimeNanoseconds
        aq.update(time: t)
        let uMs = Double(DispatchTime.now().uptimeNanoseconds - u0) / 1e6
        // round 5: the knock's cost (every animal picks cover at once): the slowest update near a tap vs elsewhere
        if opt.taps.contains(where: { t >= $0.0 && t < $0.0 + 2 }) { tapCostMax = max(tapCostMax, uMs) } else if t > 3 { calmCostMax = max(calmCostMax, uMs) }
        FishProfiler.frame()
        let all = (school?.positions ?? []) + (angels?.positions ?? []) + (puffer?.positions ?? [])
        for p in all {
            if let h = aq.scape { worstHS = min(worstHS, h.distance(to: p)) }
            for o in aq.sleeveObstacles { worstSleeve = min(worstSleeve, o.distance(to: p)) }
            for st in FishStemIndex.testStems + aq.stemObstacles where st.softness < 0.3 && p.y > st.base.y && p.y < st.base.y + st.height {
                let d = simd_length(SIMD2(p.x - st.base.x, p.z - st.base.z)) - st.radius
                worstStem = min(worstStem, d)
                if d < 0.5 { stemHits += 1 }
            }
        }
        frames += 1
        // round 3, the album rule: frames a large fish sits in front of a resting sleeve's art on screen (beyond a
        // quick pass: its disc at least 4 cm into the art rectangle)
        do {
            let obs = aq.sleeveObstacles
            var big: [(SIMD3<Float>, Float)] = []
            if let p = puffer { big += p.positions.map { ($0, 0.45 * p.spec.lengthCM) } }
            if let a = angels { big += a.positions.map { ($0, 0.5 * FishSpecies.angelfish.scaled(by: opt.castScale).lengthCM) } }
            if let g = show?.cast?.gouramis { big += g.positions.map { ($0, 0.5 * g.species.lengthCM) } }
            var hitAny = false
            for (k, b) in big.enumerated() where FishSociety.artExit(b.0, radius: b.1, obstacles: obs, margin: 0).map({ $0.depth > 4 }) ?? false {
                hitAny = true; artBy[min(k, 3)] += 1
            }
            if hitAny { artFrames += 1 }
            let small: [(SIMD3<Float>, Float)?] = [crew?.crayfish.map { ($0.position + SIMD3(0, 2, 0), 6 * opt.castScale / 1.8) },
                                                  show?.cast?.pleco.map { ($0.position, 0.4 * $0.lengthCM) },
                                                  crew?.snail.map { ($0.position, 2) }]
            for (k, b) in small.enumerated() {
                if let b, FishSociety.artExit(b.0, radius: b.1, obstacles: obs, margin: 0).map({ $0.depth > 2 }) ?? false { artBottom[k] += 1 }
            }
        }
        if let pf = puffer?.positions.first, let ap = angels?.positions {
            let Lp = puffer!.spec.lengthCM, La = FishSpecies.angelfish.scaled(by: opt.castScale).lengthCM
            let (sp, kp) = screen(pf)
            let hit = ap.contains { a in let (sa, ka) = screen(a); return simd_length(sa - sp) < 0.5 * Lp * kp + 0.5 * La * ka }
            if hit { overlapFrames += 1; overlapRun += 1; overlapLongest = max(overlapLongest, overlapRun) } else { overlapRun = 0 }
        }
        if let pf = puffer?.positions.first, let o = aq.sleeveObstacles.last, !o.falling, o.velocity == .zero {
            if lastRestCenter == nil || simd_length(lastRestCenter! - o.center) > 3 { lastRestCenter = o.center; if nearLongest > 0 { nearLongestAll.append(Double(nearLongest) / 30) }; nearRun = 0; nearLongest = 0 }
            if o.distance(to: pf) < 20 { nearRun += 1; nearLongest = max(nearLongest, nearRun) } else { nearRun = 0 }
        }
        if t >= next - 1e-6, !opt.taps.isEmpty {
            // tap the glass: where the fish stand (mean x, mean depth, mean height) and how many are in cover-ish
            // spots (low or at the back), once a second
            let ps = all + (show?.cast?.gouramis?.positions ?? [])
            if !ps.isEmpty {
                let n = Float(ps.count)
                let mx = ps.map(\.x).reduce(0, +) / n, mz = ps.map(\.z).reduce(0, +) / n, my = ps.map(\.y).reduce(0, +) / n
                let hid = ps.filter { aq.hiddenFromCouch($0) }.count   // round 5: really out of sight (rock or plants)
                print(String(format: "tap-check t=%5.1f fish %d  mean x %6.1f  z %6.1f  y %5.1f  hiding %d", t, ps.count, mx, mz, my, hid))
            }
            // round 5: the rest of the tank (crew, soft bodies, critters, the reef), hidden/total by what the camera cannot see
            var parts: [String] = [], hidAll = 0, totAll = 0
            func tally(_ name: String, _ ps: [SIMD3<Float>]) {
                guard !ps.isEmpty else { return }
                let h = ps.filter { aq.hiddenFromCouch($0) }.count
                hidAll += h; totAll += ps.count; parts.append("\(name) \(h)/\(ps.count)")
            }
            func counted(_ name: String, _ h: Int, _ n: Int) { hidAll += h; totAll += n; parts.append("\(name) \(h)/\(n)") }
            for a in aq.animals {
                switch a {
                case let c as AquariumCrayfish: tally("crayfish", [c.position])
                case let c as AquariumCorydoras: tally("cory", c.positions)
                case let c as AquariumShrimp: tally("shrimp", c.positions)
                case let c as AquariumOctopus: counted("octopus", c.inDen || aq.hiddenFromCouch(c.position) ? 1 : 0, 1)
                case let c as AquariumCuttlefish: tally("cuttle", [c.position])
                case let c as AquariumSeahorse: tally("seahorse", c.positions)
                case let c as AquariumAxolotl: tally("axolotl", [c.headPosition])
                case let c as AquariumMantisShrimp: counted("mantis", c.inBurrow ? 1 : 0, 1)
                case let c as AquariumGardenEels: counted("eels", c.burrowedCount, c.eelCount)
                case let c as AquariumSnail: parts.append("snail \(c.isClamped ? "clamped" : "out")")
                case let c as AquariumNudibranchs: parts.append("nudi \(c.positions.count)")
                default: break
                }
            }
            if let r = aq.plantBed?.reef, r.retractorCount > 0 { counted("reef", r.heldShutCount, r.retractorCount) }
            if !parts.isEmpty { print(String(format: "tap-crew  t=%5.1f hidden %d/%d  ", t, hidAll, totAll) + parts.joined(separator: "  ")) }
        }
        if t >= next - 1e-6 {
            let c = aq.sleeveObstacles.last.map { $0.center }
            let falling = aq.sleeveObstacles.last?.falling ?? false
            var pf = puffer.map { p in String(format: " | puffer %@ %@ inflate %.2f", stats(p.positions, c), p.debugAct(0), p.inflation.first ?? 0) } ?? ""
            if let pl = show?.cast?.pleco { pf += String(format: " | pleco (%.0f,%.0f,%.1f) %@", pl.position.x, pl.position.y, pl.position.z, pl.debugMode) }
            if let g = show?.cast?.gouramis { pf += " | gouramis " + g.positions.map { String(format: "(%.0f,%.0f,%.0f)", $0.x, $0.y, $0.z) }.joined() + " " + g.debugActs }
            if let pop = show?.cast?.population { pf += " | in view: " + pop.summary }
            print(String(format: "t=%5.1f sleeve %@ | tetras %@ | angels %@%@", t, c == nil ? "none   " : (falling ? "falling" : "rest   "),
                         stats(school?.positions ?? [], c), stats(angels?.positions ?? [], c), pf))
            // AQ_REACT_POS=1: where the big fish are (true cm) and their acts
            if ProcessInfo.processInfo.environment["AQ_REACT_POS"] != nil {
                func f3(_ p: SIMD3<Float>) -> String { String(format: "(%.0f,%.0f,%.0f)", p.x, p.y, p.z) }
                print("    pos puffer " + (puffer?.positions.map(f3).joined() ?? "-") + " " + (puffer?.debugAct(0) ?? "")
                      + " | angels " + (angels?.positions.map(f3).joined(separator: " ") ?? "-") + " " + (angels?.debugActs ?? ""))
            }
            next += 1
        }
        t += 1.0 / 30
    }
    print(FishProfiler.report())
    if nearLongest > 0 { nearLongestAll.append(Double(nearLongest) / 30) }
    print(String(format: "big fish: puffer and an angelfish overlap on screen %.1f s per 60 s (longest %.1f s)", Double(overlapFrames) / Double(max(1, frames)) * 60, Double(overlapLongest) / 30))
    print(String(format: "album (bottom and glass): in front of the cover art, s per 60 s: crayfish %.1f, pleco %.1f, snail %.1f",
                 Double(artBottom[0]) / Double(max(1, frames)) * 60, Double(artBottom[1]) / Double(max(1, frames)) * 60, Double(artBottom[2]) / Double(max(1, frames)) * 60))
    print(String(format: "album: a large fish across the cover art %.1f s per 60 s (puffer %.1f, angelfish %.1f / %.1f, gouramis %.1f)", Double(artFrames) / Double(max(1, frames)) * 60,
                 Double(artBy[0]) / Double(max(1, frames)) * 60, Double(artBy[1]) / Double(max(1, frames)) * 60, Double(artBy[2]) / Double(max(1, frames)) * 60, Double(artBy[3]) / Double(max(1, frames)) * 60))
    if !nearLongestAll.isEmpty { print("puffer: longest stay within 20 cm of each new resting sleeve: " + nearLongestAll.map { String(format: "%.1f s", $0) }.joined(separator: ", ")) }
    print(String(format: "closest any fish got: hardscape %.2f cm, sleeve %.2f cm, firm stem %.2f cm (centre of body; %d fish-frames within 0.5 cm of a stem)", worstHS, worstSleeve, worstStem, stemHits))
    if !opt.taps.isEmpty { print(String(format: "tap-cost: slowest update within 2 s of a knock %.1f ms, elsewhere %.1f ms", tapCostMax, calmCostMax)) }
    exit(0)
}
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
    if z.follow, let fr = opt.followReef, let reef = aq.plantBed?.reef {
        let list = fr.kind == "anemone" ? reef.anemoneCrowns : reef.creatureCentres.filter { $0.kind == fr.kind }.map { $0.centre }
        if list.indices.contains(fr.index) { followC = list[fr.index]; zoomCenter = nil } else { print("zoom: no \(fr.kind) \(fr.index)") }
    }
    else if z.follow, let ft = followTarget { followC = ft() }
    else if z.follow, opt.followPuffer, let p = puffer { followC = p.centroid }
    else if z.follow, opt.followOther == "pleco", let p = show?.cast?.pleco { followC = p.position }
    else if z.follow, opt.followOther == "lionfish", let lf = AquariumCommunity.lionfish { followC = lf.centroid }
    else if z.follow, opt.followOther == "archerfish", let af = AquariumCommunity.archerfish { followC = af.focus }
    else if z.follow, opt.followOther == "betta", let b = AquariumCommunity.betta { followC = b.centroid }
    else if z.follow, let fo = opt.followOther, fo.hasPrefix("clownfish"), let cp = AquariumCommunity.clownfish {
        let k = Int(fo.dropFirst("clownfish".count)) ?? 0
        followC = cp.positions.indices.contains(k) ? cp.positions[k] : cp.centroid
    }
    else if z.follow, let fo = opt.followOther, let id = AquariumCommunity.speciesIDs.first(where: { fo.hasPrefix($0) }),
            let sc = show?.cast?.community.first(where: { $0.species.id == id }) {
        let k = Int(fo.dropFirst(id.count)) ?? 0
        followC = sc.positions.indices.contains(k) ? sc.positions[k] : sc.centroid
    }
    else if z.follow, let fo = opt.followOther, fo.hasPrefix("gourami"), let g = show?.cast?.gouramis {
        let k = Int(fo.dropFirst("gourami".count)) ?? 0
        followC = g.positions.indices.contains(k) ? g.positions[k] : g.centroid
    }
    else if z.follow, let cen = fishCentroid, let pos = fishPositions {
        followC = cen()
        if let fi = opt.followFish, pos().indices.contains(fi) { followC = pos()[fi] }
    }
    if let c = followC {
        let cam = aq.cameraNode.simdWorldPosition
        let zw = Double(c.z) * Double(aq.tank.apparentDepthScale)
        let dz = Double(cam.z) - zw
        let ndc = SIMD2(f / aspect * (Double(c.x) - Double(cam.x)) / dz, f * (Double(c.y) - Double(cam.y)) / dz)
        target = SIMD2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5)
    }
    var cz = zoomCenter ?? target
    if opt.followReef != nil { cz = target }
    cz += (target - cz) * (opt.followFish != nil ? 0.25 : (opt.followPuffer || followTarget != nil ? 0.12 : 0.08))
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

/// --pusher: synthetic bodies the plants (and the reef) react to, as a fish or a sleeve will at integration.
func feedPushers(_ t: Double) {
    for (t0, t1, a, b, r) in opt.pushers where t >= t0 && t <= t1 {
        let f = Float((t - t0) / max(1e-3, t1 - t0))
        aq.plantPushers.append(AquariumPlantPusher(position: a + (b - a) * f, radius: r, velocity: (b - a) / Float(max(1e-3, t1 - t0))))
    }
}

func render(at t: Double) -> NSImage {
    feedPushers(t)
    driveHaul(t)
    while let d = pendingDisturb.first, d.0 <= t {
        pendingDisturb.removeFirst()
        aq.disturb(AquariumDisturbance(position: SIMD3(d.1, d.2, d.3), strength: d.4, time: d.0))
    }
    feedTaps(t)
    let s0 = Date()
    show?.mood?.update(time: t)
    aq.update(time: t)
    FishProfiler.frame()
    if fishCentroid != nil { fishUpdateTime += Date().timeIntervalSince(s0); fishUpdates += 1 }
    if debugTop, let cen = fishCentroid { let c = cen(); debugCam.simdPosition = SIMD3(c.x, 76, c.z * aq.tank.apparentDepthScale) }
    else { applyZoom() }
    if let lg = fishLog, let dbg = fishDebug { lg.write((String(format: "%.3f,", t) + dbg(0).map { String(format: "%.3f", $0) }.joined(separator: ",") + "\n").data(using: .utf8)!) }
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
    // With a drop the fish and the sleeve talk to each other frame by frame: step the scene up to the
    // still's time at 15 Hz (as a clip would) rather than in one jump.
    if sleeveDrop != nil {
        var tt = 0.0
        while tt < t - 0.1 { driveHaul(tt); aq.update(time: tt); tt += 1.0 / 15 }
    }
    _ = render(at: max(0, t - 1 / 30))   // warm-up: shaders compile, mirrors fill
    _ = aq.profileReport(reset: true)
    // AQ_BENCH=N: average N frames (render only, no PNG encode)
    let bench = Int(ProcessInfo.processInfo.environment["AQ_BENCH"] ?? "1") ?? 1
    let s = Date()
    var img = render(at: t)
    for i in 1..<max(1, bench) { img = render(at: t + Double(i) / 30) }
    let dt = Date().timeIntervalSince(s) / Double(max(1, bench))
    guard writePNG(img, to: opt.out) else { print("failed to write \(opt.out)"); exit(1) }
    print(String(format: "still t=%.2f -> %@ (%dx%d) in %.4f s", t, opt.out, opt.width, opt.height, dt))
    if ProcessInfo.processInfo.environment["AQ_SLEEVE_PROF"] != nil, let d = sleeveDrop, let line = d.summary().first { print(line) }
    if fishCentroid != nil { print(String(format: "scene update incl. fish (avg of %d): %.2f ms", fishUpdates, fishUpdateTime / Double(max(1, fishUpdates)) * 1000)) }
    if aq.profiling { print("stats: " + aq.profileReport()) }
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
    if fishCentroid != nil { print(String(format: "scene update incl. fish (avg of %d): %.2f ms", fishUpdates, fishUpdateTime / Double(max(1, fishUpdates)) * 1000)) }
    if FishProfiler.enabled { print(FishProfiler.report()) }
    if aq.profiling { print("stats: " + aq.profileReport()) }
    try pipe.fileHandleForWriting.close()
    ff.waitUntilExit()
    print(ff.terminationStatus == 0 ? "wrote \(opt.out)" : "ffmpeg failed (\(ff.terminationStatus))")
}
