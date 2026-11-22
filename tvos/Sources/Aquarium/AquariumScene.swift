import Foundation
import SceneKit
import Metal
import simd

// Aquarium: a life-size planted tank as a Now Playing style (docs/designs/aquarium.md).
//
// Rendering ideas (water tint by distance, caustics on everything, shafts, the surface mirror seen from
// below, drifting motes, filmic tone mapping) adapted, with permission, from the KSK BAITS Bass Aquarium
// by kskbaits (https://ksk-baits-bass-aquarium.pages.dev/).
//
// Coordinates (true centimetres, one scene unit = 1 cm):
//   origin  = centre of the bottom edge of the front glass's inner face;
//   x       = right, -72 ... +72;
//   y       = up from the tank floor, 0 ... 81 (water to `tank.waterline`);
//   z       = toward the viewer; the front glass inner face is z = 0, the back glass z = -55.
// Everything in the water hangs under `waterRoot`, which scales z by `tank.apparentDepthScale` (0.75):
// seen through a flat front glass from a distance, depth looks compressed by 1/n. Simulation code
// works in true cm and never sees the scale. Things seen through air (the light bar, the room) hang
// under `airRoot`, unscaled.
//
// The camera is fixed on the centre line, 350 cm back, with a long lens (about 13 degrees vertical),
// framing the front glass exactly at 16:9. It never moves.

/// Builds the tank and owns the update loop. Deterministic: `update(time:)` is the only clock.
public final class AquariumScene {
    public let scene = SCNScene()
    public let cameraNode = SCNNode()
    /// True-cm, apparent-depth-scaled root for everything in the water. Add components here.
    public let waterRoot = SCNNode()
    /// Unscaled root for what is seen through air above the water.
    public let airRoot = SCNNode()
    public let tank: AquariumTankSpec
    public let seed: UInt64
    public let random: AquariumRandom

    /// Camera distance from the front glass (cm).
    public let viewDistance: Float = 350
    /// The frame's height at the front glass's inner face (z = 0) over the tank's height. Overnight (shell): by default
    /// the frame is fitted so the left and right edges of a 16:9 picture fall just inside the outer faces of the end
    /// panes and the bottom edge just inside the bottom pane's lower face (`AquariumScene.fillFraming`): glass to the
    /// very edge, no black border. `AQ_FRAMING` (or a positive `AquariumOptions.framing`) gives the old centred framing
    /// at that ratio (1 the round 1 to 3 edge-to-edge water, 1.07 the round 4 pulled-back one).
    public let framing: Float
    /// Height of the camera (cm above the tank floor). The fill framing puts it a little under the tank's middle so the
    /// bottom pane's edge is the last thing at the bottom; the centred framing keeps it at the middle.
    public let cameraHeight: Float
    /// Half the frame's height at z = 0 (cm).
    public var frameHalfHeight: Float { tank.height * framing / 2 }

    /// The fill framing (overnight, shell): (framing, camera height). The picture's side edges sit `inset` cm inside the
    /// end panes' outer faces and its bottom edge `inset` cm above the bottom pane's lower face, both measured on the
    /// front pane's outer face (z = glass): the cut edges of the glass are the last thing visible on those three sides.
    static func fillFraming(tank: AquariumTankSpec, viewDistance D: Float, inset: Float = 0.05) -> (framing: Float, height: Float) {
        let g = tank.glass
        let hwOuter = tank.width / 2 + g - inset            // half width at z = g
        let hhOuter = hwOuter * 9 / 16
        let hh0 = hhOuter * D / (D - g)                     // half height at z = 0
        let camY = -(g - inset) + hhOuter
        return (2 * hh0 / tank.height, camY)
    }

    // Extension points (see AquariumExtensionPoints.swift). Set them before the first update.
    public var flowField: AquariumFlowField
    public var hardscape: AquariumHardscape? { didSet { attach(hardscape, replacing: oldValue) } }
    public var plants: AquariumPlants? { didSet { attach(plants, replacing: oldValue) } }
    public private(set) var animals: [AquariumAnimals] = []
    public var sleeve: AquariumSleeve? { didSet { attach(sleeve, replacing: oldValue) } }
    /// The sleeve component's hauling face (the crayfish drags the retired sleeve away), if it has one.
    /// Set by whoever installs the sleeve (`AquariumStage`); a wrapped sleeve cannot be found by a cast.
    public weak var sleeveHauling: AquariumSleeveHauling?
    /// Round 4 contracts (see AquariumExtensionPoints): the net in the tank, the fish it has caught, splashes.
    public var net: AquariumNetState?
    public var netCaughtFish: AquariumNetCaughtFish?
    public var splashes: [AquariumSplash] = []
    /// The album's sticker once it has peeled off (see `AquariumLooseSticker`); nil while it is on the sleeve.
    public var looseSticker: AquariumLooseSticker?
    /// How lively the fish should be (round 4, set by the tank's lighting mood, `AquariumMoodController`; the fish
    /// components read it). The contract: 1 is the daytime behaviour. Below about 0.5 it is night: cruise speed and
    /// turn rate scale with it, darting and chasing stop, schools loosen, and each fish settles low (under a third of
    /// the water height) near plants, wood or rock and hangs nearly still, fins barely moving; startles still wake
    /// them (a sleeve drop). Moonlight is 0.25, dusk 0.6, daytime moods 0.8 to 1. Change it smoothly (the mood blends).
    public var fishActivity: Float = 1
    /// The frame governor's "fewer fish" tier (integration): the fish population keeps the schools' in-view numbers
    /// at this fraction of their range (1 normal, 0.5 when the device cannot hold its frame rate).
    public var populationBudget: Float = 1
    /// Round 4c: the host anemone for the clownfish (reef layout I): crown centre (true cm) and radius; nil elsewhere.
    public var hostAnemone: (position: SIMD3<Float>, radius: Float)?
    /// Round 4f: an open-sand patch kept clear (the reef's front left): centre on the sand (true cm) and radius; nil when
    /// the layout has none. For the garden eels and the seagrass with its seahorses.
    public var openSandPatch: (center: SIMD3<Float>, radius: Float)?
    /// Round 4c: the octopus den, the hardscape cave: its mouth on the sand and a point inside (true cm), width and
    /// height; nil when the layout has no cave. Set at assembly (`AquariumStage.assemble`).
    public var octopusDen: (mouth: SIMD3<Float>, inside: SIMD3<Float>, width: Float, height: Float)?
    /// Round 4 (softbody): the latest album cover's average colour, linear (read-only for everyone but the sleeve model,
    /// which sets it when it builds a sleeve with a cover). The octopus clinging to the album shifts toward it.
    public var coverColour: SIMD3<Float>?
    public private(set) var disturbances: [AquariumDisturbance] = []
    /// Moving obstacles the fish avoid (the sleeves, resting or falling), refreshed by the sleeve component
    /// each update, before the animals move.
    public var movingObstacles: [AquariumMovingObstacle] = []
    /// Animals the fish steer round as moving boxes (the crayfish): components append each update; merged into
    /// `movingObstacles` after the sleeve's update in the next frame, then cleared.
    public var animalObstacles: [AquariumMovingObstacle] = []
    /// The sleeves only (`movingObstacles` without the animals' boxes), for everything that means "the album":
    /// the puffer's inspection and album rule, the pleco's cover outlines, the crayfish's own sleeve tests.
    public private(set) var sleeveObstacles: [AquariumMovingObstacle] = []
    private var mergedAnimalObstacles = 0
    /// Bodies the plants should bend away from this frame (fish, sleeves). Components append during their
    /// update; the plants receive them at the next update and the list is cleared. See `AquariumPlantPusher`.
    public var plantPushers: [AquariumPlantPusher] = []
    /// Stems the animals weave around, from the plants when they offer them (empty otherwise).
    public var stemObstacles: [AquariumStemObstacle] { (plants as? AquariumPlantInteraction)?.stemObstacles ?? [] }

    let medium: AquariumMedium
    let sand: AquariumSand
    let water: AquariumWater
    let tankGlass: AquariumTank
    let lighting: AquariumLighting
    /// The tank's photographic grade (light balance, water, camera; `AquariumGrade.swift`). Set by `applyGrade`.
    public internal(set) var grade = AquariumGrade.neutral
    public let options: AquariumOptions
    /// The default aquascape's pieces (nil when `options.scape` is off or replaced through the slots).
    public private(set) var scape: AquariumScape?
    public private(set) var plantBed: AquariumPlantBed?
    /// Filter pipes, heater, airstone and bubbles, thermometer. `equipment?.airPumpOn` is the play state.
    public private(set) var equipment: AquariumEquipment?
    /// Round 4 (extras): the algae film on the inside of the glass, as tank state the cleaners graze
    /// (`AquariumGlassGrazer`); see `AquariumGlassFilm.swift`.
    public private(set) var glassAlgae: AquariumGlassAlgae?
    var glassFilm: AquariumGlassFilm?
    /// Round 4 (extras): the treasure chest prop when this tank has one (an obstacle and a perch; `lastBurst`).
    public weak var treasureChest: AquariumTreasureChest?
    private var baseKeyIntensity: CGFloat = 1
    public let caustics: AquariumCaustics?
    let surfaceMirror: AquariumSurfaceMirror?
    let sideMirrors: [AquariumSurfaceMirror]
    /// The quality the scene was built with (the frame governor's tier 0, `applyPerformanceTier`).
    public let baseQuality: Quality
    /// The crew's nodes and their category masks while the governor keeps them out of the mirrors.
    var crewMirrorMasks: [(SCNNode, Int)] = []
    private var lastTime: TimeInterval?
    private var updateStart: UInt64 = 0
    /// Live only (round 4): CPU ms into the update after which a due mirror refresh waits a frame (half of it
    /// for a second pass in the same frame). `AQ_MIRROR_BUDGET` overrides it for experiments.
    public var mirrorBudgetMs = Double(ProcessInfo.processInfo.environment["AQ_MIRROR_BUDGET"] ?? "") ?? 4.0

    /// Live rendering (the app): set before the components are built (`AquariumStage` does). The sleeve
    /// prepares its art and plans its drops off the render thread, and with `liveCommandQueue` the caustics
    /// and mirror passes are queued on the view's own queue instead of waiting for the GPU. Offline (the
    /// render tool, the default) everything is synchronous and deterministic.
    public var live = false
    /// The SCNView's (or SCNRenderer's) `commandQueue`, live only: GPU work in `update` goes there, ahead of
    /// the frame that samples it, and the update never blocks on the GPU.
    public var liveCommandQueue: MTLCommandQueue?
    /// Live: compiles a node's materials and uploads its textures for the main view (the app sets it to the
    /// SCNView's `prepare`). Called off the render thread with a new sleeve before it enters.
    public var prepareForView: ((SCNNode) -> Void)?

    /// Compile and upload `node` for every renderer that will draw it (the mirror passes, and the view through
    /// `prepareForView`). Blocking; call it off the render thread.
    public func prepare(_ node: SCNNode) {
        var done = Set<ObjectIdentifier>()
        for m in sideMirrors + [surfaceMirror].compactMap({ $0 }) where done.insert(ObjectIdentifier(m.renderer)).inserted {
            _ = m.renderer.prepare(node, shouldAbortBlock: nil)
        }
        prepareForView?(node)
        if node === scene.rootNode {
            for w in warmupHolder.childNodes { prepare(w) }
            // and really draw the whole tank once in each mirror's own pass (see AquariumSurfaceMirror.warm)
            for m in sideMirrors + [surfaceMirror].compactMap({ $0 }) { m.warm(main: cameraNode, time: lastTime ?? 0) }
        }
    }

    // MARK: Warm-up registry (round 4)
    //
    // Every pipeline the tank will ever draw should be compiled before the tank is on screen: SceneKit compiles a
    // material variant the first time it draws it, on the render thread (tens to hundreds of ms on the A15: the
    // first puff, the first silt cloud, the first splash, the net). Anything that is not in the scene at load but
    // will be later registers a node here at build: `scene.registerWarmup(node)`. The scene keeps a CLONE (same
    // geometry and materials, so the same pipelines) parked a hair under the sand, shrunk, for the first
    // `warmupFrames` updates: the view and the mirror passes really draw it (with the real lights, shadows and
    // sample count), then it is removed. `prepare(rootNode)` (the stage, live) and the host's `view.prepare` see it
    // too. Register with the same category mask the real node will have (the clone keeps it).

    /// Parent of the warm-up clones (in the water root while warming up).
    public let warmupHolder = SCNNode()
    /// Updates the clones stay in the scene (about 3 s at 30 fps).
    public var warmupFrames = 90
    private var warmupLeft = -1

    /// Register a node (or a hierarchy) whose materials should be compiled at load. Call during the build, before
    /// the first update; later calls still work (the clone is drawn for `warmupFrames` from then).
    public func registerWarmup(_ node: SCNNode) {
        let c = node.clone()
        c.isHidden = false
        c.enumerateHierarchy { n, _ in n.isHidden = false }
        c.simdPosition = .zero
        warmupHolder.addChildNode(c)
        if warmupHolder.parent == nil {
            warmupHolder.name = "warmup"
            // under the sand's surface in the middle of the bed: drawn (the pipelines compile), never seen
            warmupHolder.simdPosition = SIMD3(0, max(0.2, sand.height(x: 0, z: -tank.depth * 0.5) - 1.5), -tank.depth * 0.5)
            warmupHolder.simdScale = SIMD3(repeating: 0.02)
            waterRoot.addChildNode(warmupHolder)
        }
        warmupLeft = warmupFrames
    }

    private func stepWarmup() {
        guard warmupLeft >= 0 else { return }
        if warmupLeft == 0 {
            warmupHolder.removeFromParentNode()
            for c in warmupHolder.childNodes { c.removeFromParentNode() }
        }
        warmupLeft -= 1
    }

    /// AQ_STATS: CPU time per part of `update(time:)` (ms, summed over `profileFrames` frames).
    public var profiling = ProcessInfo.processInfo.environment["AQ_STATS"] != nil
    public private(set) var profile: [(String, Double)] = []
    public private(set) var profileFrames = 0
    private var profT: UInt64 = 0
    private var frameParts: [(String, Double)] = []
    /// The slowest single update since the last report, part by part (time, ms per part).
    public private(set) var worstFrame: (time: Double, parts: [(String, Double)]) = (0, [])
    @inline(__always) private func mark(_ name: String) {
        guard profiling else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let dt = Double(now - profT) * 1e-6
        profT = now
        if let i = profile.firstIndex(where: { $0.0 == name }) { profile[i].1 += dt } else { profile.append((name, dt)) }
        frameParts.append((name, dt))
    }
    static let hitchMs = Double(ProcessInfo.processInfo.environment["AQ_HITCH_MS"] ?? "")
    private func endFrame(_ time: Double) {
        guard profiling else { return }
        let total = frameParts.reduce(0, { $0 + $1.1 })
        if time > 1, total > worstFrame.parts.reduce(0, { $0 + $1.1 }) { worstFrame = (time, frameParts) }
        // AQ_HITCH_MS=ms (with AQ_STATS): print every update slower than that, part by part
        if let h = AquariumScene.hitchMs, total > h {
            print(String(format: "hitch: update %.1f ms at t=%.2f: ", total, time) + frameParts.filter { $0.1 > 0.5 }.map { String(format: "%@ %.1f", $0.0, $0.1) }.joined(separator: ", "))
        }
        frameParts.removeAll(keepingCapacity: true)
    }
    public func worstReport() -> String {
        let total = worstFrame.parts.reduce(0) { $0 + $1.1 }
        defer { worstFrame = (0, []) }
        return String(format: "worst update %.2f ms at t=%.2f: ", total, worstFrame.time) + worstFrame.parts.map { String(format: "%@ %.2f", $0.0, $0.1) }.joined(separator: ", ")
    }
    /// One line per part: mean ms per frame since the last reset.
    public func profileReport(reset: Bool = true) -> String {
        let n = Double(max(1, profileFrames))
        let total = profile.reduce(0) { $0 + $1.1 } / n
        let parts = profile.map { String(format: "%@ %.2f", $0.0, $0.1 / n) }.joined(separator: ", ")
        if reset { profile = profile.map { ($0.0, 0) }; profileFrames = 0 }
        return String(format: "update %.2f ms/frame: ", total) + parts
    }

    /// Category bit for things the mirrors (surface, side glass) reflect.
    public static let reflectedCategory = 1 << 1
    /// Category bit of the surface underside (seen by the side mirrors, not by its own mirror).
    static let surfaceCategory = 1 << 5
    /// Category bit of the sleeves: lit by the gobo-free key (`AquariumLighting.keyClean`), not the caustic one.
    public static let sleeveCategory = 1 << 7

    /// Give a sleeve's nodes the sleeve category (reflected in the mirrors, lit by the gobo-free key).
    public func markSleeve(_ node: SCNNode) {
        node.enumerateHierarchy { n, _ in n.categoryBitMask = AquariumScene.sleeveCategory | AquariumScene.reflectedCategory }
    }

    public struct Quality {
        public var mirrors = true
        public var shafts = true
        public var particles = 320
        public var causticSize = 1024
        public var ambientOcclusion = true
        public var depthOfField = true
        public var causticGobo = true
        public var surfaceMirror = true
        public var mirrorWidth = 3840
        public var mirrorRefreshInterval = 1
        /// MSAA samples in the mirror passes (round 4; the TV's half-width bands were blocky and crawled).
        public var mirrorSamples = 4
        /// Fraction of the plant instances to build (stems, carpet tufts): the A15 gets fewer.
        public var plantDensity: Float = 1
        /// Light-shaft sheets when `shafts` is on (fill rate: each is a full-height additive sheet).
        public var shaftSheets = 14
        /// Key light shadow map (square) and its PCF taps; the sleeves' gobo-free key gets half of each.
        public var shadowMapSize = 4096
        public var shadowSamples = 24
        public var bloom = true
        /// Bodies (fish, sleeves) the plants bend away from at once: pusher slots in the plant shader.
        public var plantPushers = 8
        /// Fraction of the living decor (anemones, tube worms, urchins, starfish); 0 builds none.
        public var reefDensity: Float = 1
        /// Gravel (round 4, `AquariumSand`): parallax occlusion steps (0: normal-mapped only) and how far back from the
        /// front glass (cm) the parallax reaches before it fades out.
        public var gravelParallaxSteps = 14
        public var gravelParallaxReach: Float = 80
        /// Round 6 (ground): the gravel's top layer as real stones from the front glass back this far (cm; 0 none).
        public var gravelPebbleReach: Float = 55
        /// Round 4 (species stream): the fish's level of detail. 0 the full generated meshes; 1 the cheaper meshes and
        /// atlases shipped for the A15 (`fish.json` `mesh.tv`), where a species has one.
        public var fishLOD = 0
        /// Round 4 (fishlife, integration): this is the Apple TV preset (the fish community builds its lean counts and
        /// keeps the big school out of the mirror passes). Explicit, not inferred from the plant density.
        public var appleTVPreset = false
        // Hints for the host view (the scene itself does not read these): MSAA samples (1, 2, 4), the drawable
        // as a fraction of the panel's native 3840 x 2160, and the frame-rate cap.
        public var antialiasing = 4
        public var renderScale: Float = 1
        public var framesPerSecond = 60
        /// Host hint: put the FXAA post pass (`AquariumFXAA.technique`) on the view. The TV preset (no MSAA) uses
        /// it: +0.4 ms at 1080p on the M1 Pro against +1.1 ms for MSAA 2x, and the thin blades lose their steps.
        public var fxaa = false
        /// Host hint (round 4): a dither post pass before the 8-bit store, against banding in the dark water's
        /// gradient (`AquariumFXAA.technique(device:fxaa:)`; folded into the FXAA pass when that is on).
        public var dither = true
        /// Longest side of any shipped texture as decoded (0: as authored); see `AquariumAssets.maxTextureSize`.
        public var maxTextureSize = 0
        /// Bubbles the bubbler may hold at once (round 4, extras): its stream, fines, bursts and the outflow's micro-bubbles.
        public var bubbleBudget = 700
        /// Overnight render pass: the per-tank colour grade as a lookup table on the camera (`AquariumGrade`; one
        /// texture lookup per pixel inside SceneKit's HDR pass). `AQ_GRADE_LUT=0` turns it off at launch.
        public var colorGrade = false   // off: unverified (see AquariumGrade.lookupTable); AQ_GRADE_LUT=1 tries it
        /// Anisotropic filtering on every image texture (1 off). Static, set at build.
        public var anisotropy = 16
        /// Overnight render pass: SceneKit's ambient occlusion and depth of field at the governor's tier 0 only
        /// (`applyPerformanceTier` turns both off from tier 1). Strength of each.
        public var aoIntensity: Float = 0.75
        public var dofFStop: Float = 0.0016
        /// Fishlook (2026-11-21): the live caustics rippling over the fishes' upper bodies (FishSkinLight; two texture taps
        /// per skin fragment, built into the skin shaders at template build). `-debug.aqFishCaustics 0` leaves it out.
        public var fishCaustics = true
        public init() {}
        public static let mac = Quality()
        /// Apple TV 4K (A15), round 2 frame budget (tvos/Sources/Aquarium/README.md, "In the app"): 30 fps at 1080p
        /// (the TV upscales; 1440p measured about 20% over the budget), MSAA 4x since round 4, no SSAO or depth of field, 8 shaft
        /// sheets, 960-wide mirrors refreshed every other frame, half the plants, a 2048 shadow map with 8 taps.
        public static var appleTV: Quality {
            var q = Quality()
            // round 4: mirrors 1440 wide (was 960) with MSAA 4x (memoryless on Apple GPUs): the reflected blades in
            // the side panes were blocky stair-steps magnified 2x; the extra GPU was lost in the noise on the Mac
            q.mirrorWidth = 1440; q.mirrorRefreshInterval = 2; q.mirrorSamples = 4
            // overnight render pass (2026-11-20): the Apple TV 4K (4th generation) gets the photographic extras at tier 0;
            // the A15 starts at tier 5 (`firstLaunchTier`), where the governor has already shed AO, depth of field and the
            // big shadow map. The caustic texture cannot change at runtime, so it is chosen by the box here.
            q.causticSize = AQDevice.isNewerAppleTV ? 1024 : 512
            q.ambientOcclusion = true; q.depthOfField = true
            q.anisotropy = 8
            q.plantDensity = 0.5
            q.shaftSheets = 8
            q.particles = AQDevice.isNewerAppleTV ? 420 : 240
            // 4096 with 16 taps at tier 0 (the governor halves the map and the taps from tier 2)
            q.shadowMapSize = 4096; q.shadowSamples = 16
            // round 4 (edges): MSAA 4x at 1080p, no FXAA. FXAA could not hold the album's long, slowly moving
            // straight edges (they crawled) nor the sub-pixel blades; MSAA 4x does, for +2.3 ms GPU on the M1 Pro
            // (FXAA +0.16, MSAA 2x +0.9, a 1440p drawable +2.4 and still steppier than MSAA). The frame governor
            // trades it down (4x, 2x, FXAA) before it touches the drawable. Dither pass on (banding).
            q.antialiasing = 4; q.renderScale = 0.5
            // device package (2026-11-20): 60 fps was measured on the Apple TV 4K (4th generation) in Night Reef and the
            // governor fell to tier 8 (720p) to reach 58 fps (44 to 49 fps at tiers 4 to 6), so the cap stays at 30
            // until the tier-0 effects are cut; `-debug.aquariumFPS 60` to try again
            q.framesPerSecond = 30
            q.fxaa = false
            q.maxTextureSize = 1024   // round 4 memory: the 2048 fish maps decode at 1024 (no visible change at 1080p)
            q.plantPushers = 4; q.reefDensity = 0.75
            q.gravelParallaxSteps = 8; q.gravelParallaxReach = 15   // gravel: parallax on the front 15 cm only
            q.gravelPebbleReach = 40   // round 6: real stones on the front 40 cm (about 45 k stones, ~0.9 M triangles)
            q.fishLOD = 1
            q.appleTVPreset = true
            q.bubbleBudget = 480   // a faster Apple TV arrives soon: kept generous
            if AQDevice.isNewerAppleTV {
                // device-3 (measured on the Apple TV 4K, 4th gen, 2026-11-20, Cardinal Stream, the worst tank): a locked
                // 30 between songs needed the gravel stones off, the plants at 0.2, 512 caustics and a 900p drawable
                // (tier 6: 29 to 30 fps, p95 33.4 ms; one dip to 27.5 in an album exit). At 1080p it was 24 to 30.
                q.renderScale = 1600.0 / 3840
                // device-4 (separated, same night): the plants were not the cost (0.5 locks 30); stones on the front 13 cm
                // cost nothing measurable, at 25 cm Bright Water dropped to 27.5 and stepped to tier 7
                q.gravelPebbleReach = 13
                q.plantDensity = 0.5
                q.causticSize = 512
            }
            q.applyDebugOverrides()
            return q
        }
        /// Device measurements (device-2 package): launch-argument overrides of the costly parts, so one build can be
        /// measured on the TV with relaunches only. `-debug.aq<Name> <value>`; unset keys leave the preset alone.
        public mutating func applyDebugOverrides() {
            let d = UserDefaults.standard
            func i(_ k: String) -> Int? { d.object(forKey: "debug.aq" + k) != nil ? d.integer(forKey: "debug.aq" + k) : nil }
            func f(_ k: String) -> Float? { d.object(forKey: "debug.aq" + k) != nil ? Float(d.double(forKey: "debug.aq" + k)) : nil }
            if let v = i("Mirrors") { mirrors = v != 0; surfaceMirror = v != 0 }
            if let v = i("SideMirrors") { mirrors = v != 0 }
            if let v = i("MirrorWidth") { mirrorWidth = v }
            if let v = i("MirrorEvery") { mirrorRefreshInterval = v }
            if let v = i("MirrorAA") { mirrorSamples = v }
            if let v = i("Shadow") { shadowMapSize = v }      // 0: the key casts no shadow
            if let v = i("ShadowTaps") { shadowSamples = v }
            if let v = i("Shafts") { shafts = v > 0; shaftSheets = max(0, v) }
            if let v = i("Caustics") { causticSize = v }
            if let v = f("Pebbles") { gravelPebbleReach = v }   // 0: no gravel stones
            if let v = i("Particles") { particles = v }
            if let v = i("AO") { ambientOcclusion = v != 0 }
            if let v = i("DoF") { depthOfField = v != 0 }
            if let v = f("Plants") { plantDensity = v }
            if let v = f("Reef") { reefDensity = v }
            if let v = i("GravelPOM") { gravelParallaxSteps = v }
            if let v = i("FishCaustics") { fishCaustics = v != 0 }   // fishlook
        }
        /// The preset before the round 2 budget (render tool `--quality tv` history).
        public static var appleTVRound1: Quality { var q = Quality(); q.mirrorWidth = 1920; q.mirrorRefreshInterval = 2; q.causticSize = 512; q.depthOfField = false; q.plantDensity = 0.5; return q }
    }

    public init(device: MTLDevice?, seed: UInt64 = 1, tank: AquariumTankSpec = AquariumTankSpec(), quality: Quality = .mac,
                options: AquariumOptions = AquariumOptions()) {
        self.options = options
        self.seed = seed
        if let f = Float(ProcessInfo.processInfo.environment["AQ_FRAMING"] ?? "") ?? (options.framing > 0 ? options.framing : nil) {
            framing = max(0.8, min(1.5, f)); cameraHeight = tank.height / 2
        } else {
            let fill = AquariumScene.fillFraming(tank: tank, viewDistance: 350)   // = viewDistance (self is not ready yet)
            framing = fill.framing; cameraHeight = fill.height
        }
        baseQuality = quality
        self.tank = tank
        self.random = AquariumRandom(seed: seed)
        medium = AquariumMedium(tank: tank)
        medium.configure(for: options.background)
        sand = AquariumSand(tank: tank, random: random)
        water = AquariumWater(tank: tank, random: random)
        tankGlass = AquariumTank(tank: tank)
        lighting = AquariumLighting(tank: tank)
        flowField = AquariumConstantFlow(waterline: tank.waterline)
        let rect = lighting.causticRect()
        if let d = device {
            caustics = AquariumCaustics(device: d, tank: tank, random: random, causticSize: quality.causticSize,
                                        causticOrigin: rect.origin, causticExtent: rect.extent)
        } else {
            caustics = nil
        }

        scene.rootNode.name = "aquarium"
        waterRoot.name = "waterRoot"
        waterRoot.simdScale = SIMD3(1, 1, tank.apparentDepthScale)
        airRoot.name = "airRoot"
        scene.rootNode.addChildNode(waterRoot)
        scene.rootNode.addChildNode(airRoot)

        // The aquascape: the layout shapes the sand, the hardscape rests on it and darkens it.
        var comp: AquariumComposition?
        sand.style = AquariumSand.style(for: options.layout)   // round 6: before the scape (the reef's ripples are in its heights)
        if options.scape {
            let c = AquariumComposition(choice: options.layout, stone: options.stone, random: random)
            sand.mounds = c.mounds
            let o = c.openSand
            sand.scoop = SIMD4((o.x + o.y) / 2, (o.z + o.w) / 2 - 2, max(20, (o.y - o.x) / 2), 11)
            let hs = AquariumScape(composition: c, tank: tank, sandHeight: { [sand] x, z in sand.height(x: x, z: z) })
            hs.sleeveSide = AquariumSleevePhysics.lpSide * options.sleeveScale
            hs.detail = quality.appleTVPreset ? 1 : 2   // hardscape round: the densest wood on the top tier only
            hs.build(medium: medium)
            sand.contacts = hs.contacts
            scape = hs
            comp = c
        }
        sand.configure(parallaxSteps: quality.gravelParallaxSteps, reach: quality.gravelParallaxReach, pebbleReach: quality.gravelPebbleReach)
        sand.build()
        sand.applyMedium(medium)   // round 4: the gravel's surface modifiers go in with the medium's fragment
        waterRoot.addChildNode(sand.node)

        var sides = [AquariumSurfaceMirror]()
        // one renderer and queue for every mirror (memory: each SCNRenderer holds its own copy of the scene's GPU data)
        var mirrorShared: (renderer: SCNRenderer, queue: MTLCommandQueue)?
        if let d = device, quality.mirrors || quality.surfaceMirror, let q = d.makeCommandQueue() {
            let r = SCNRenderer(device: d, options: nil); r.scene = scene
            mirrorShared = (r, q)
        }
        if let d = device, quality.mirrors {
            let D = viewDistance, zs = tank.apparentDepthScale
            let back = D / (D + tank.depth * zs)
            // NDC x of the end pane's front edge (1 / framing when the tank's aspect is 16:9)
            let edge = (tank.width / 2) / (tank.height * framing / 2 * 16 / 9)
            for sgn: Float in [-1, 1] {
                if let m = AquariumSurfaceMirror(device: d, scene: scene, axis: .x, plane: sgn * tank.width / 2,
                                                 width: quality.mirrorWidth, bandCenter: sgn * (1 + back) / 2 * edge,
                                                 bandHalf: (1 - back) / 2 * edge + 0.02,
                                                 categoryMask: AquariumScene.reflectedCategory | AquariumScene.surfaceCategory,
                                                 samples: quality.mirrorSamples, shared: mirrorShared) {
                    m.refreshInterval = quality.mirrorRefreshInterval
                    m.refreshPhase = AquariumScene.sidePhase(index: sides.count, interval: quality.mirrorRefreshInterval)
                    sides.append(m)
                }
            }
        }
        sideMirrors = sides
        tankGlass.build(medium: medium, random: random, mirrors: sides, background: options.background)
        waterRoot.addChildNode(tankGlass.waterNode)
        airRoot.addChildNode(tankGlass.airNode)
        tankGlass.addWallLight(caustics: caustics)
        let algae = AquariumGlassAlgae(tank: tank, device: device, random: random, sandHeight: { [sand] x, z in sand.height(x: x, z: z) })
        let film = AquariumGlassFilm(tank: tank, algae: algae, seed: seed)
        if ProcessInfo.processInfo.environment["AQ_FILM_OFF"] == nil { waterRoot.addChildNode(film.node) }
        glassAlgae = algae; glassFilm = film

        water.particleCount = quality.particles
        water.shaftSheets = quality.shafts ? quality.shaftSheets : 0
        water.shaftGain = options.background == .black ? 0.0055 : 0.010
        if let d = device, quality.surfaceMirror {
            let D = viewDistance, zs = tank.apparentDepthScale
            let hh = tank.height * framing / 2, cy = cameraHeight
            let front = (tank.waterline - cy) / hh
            let back = (tank.waterline - cy) * D / (D + tank.depth * zs) / hh
            surfaceMirror = AquariumSurfaceMirror(device: d, scene: scene, axis: .y, plane: tank.waterline, width: quality.mirrorWidth,
                                                  bandCenter: (front + back) / 2, bandHalf: (front - back) / 2 + 0.035,
                                                  categoryMask: AquariumScene.reflectedCategory, samples: quality.mirrorSamples, shared: mirrorShared)
            surfaceMirror?.refreshInterval = quality.mirrorRefreshInterval
            surfaceMirror?.refreshPhase = 0   // the side panes refresh on the other frames
        } else {
            surfaceMirror = nil
        }
        water.build(medium: medium, caustics: caustics, mirror: surfaceMirror)
        waterRoot.addChildNode(water.node)

        lighting.build(scene: scene, caustics: quality.causticGobo ? caustics : nil, background: options.background)
        if quality.shadowMapSize <= 0 { lighting.key.castsShadow = false; lighting.keyClean.castsShadow = false }
        // overnight (shell): SceneKit draws an area light's rectangle; the old bar housing hid it, the new fixture does not
        lighting.bar.drawsArea = false
        // quality: shadow maps and taps (the defaults are what AquariumLighting builds: 4096 / 24, 2048 / 16)
        if quality.shadowMapSize > 0 && (quality.shadowMapSize != 4096 || quality.shadowSamples != 24) {
            let s = CGFloat(quality.shadowMapSize)
            lighting.key.shadowMapSize = CGSize(width: s, height: s)
            lighting.key.shadowSampleCount = quality.shadowSamples
            lighting.keyClean.shadowMapSize = CGSize(width: s / 2, height: s / 2)
            lighting.keyClean.shadowSampleCount = max(1, quality.shadowSamples * 2 / 3)
        }
        scene.rootNode.addChildNode(lighting.node)

        // Opaque things in the water are what the mirrors show.
        sand.node.enumerateHierarchy { c, _ in c.categoryBitMask = 1 | AquariumScene.reflectedCategory }
        if let hs = scape, var c = comp {
            c.airstone = AquariumEquipment.chooseAirstone(comp: c, scape: hs, tank: tank, sandHeight: { [sand] x, z in sand.height(x: x, z: z) })
            hardscape = hs; attach(hs, replacing: nil)
            let f = AquariumFilterFlow(tank: tank, outflow: c.outflow, direction: c.outflowDir, intake: c.intake)
            flowField = f
            let pb = AquariumPlantBed(composition: c, tank: tank, flow: f, scape: hs, random: random,
                                      sandHeight: { [sand] x, z in sand.height(x: x, z: z) })
            pb.density = quality.plantDensity
            pb.pusherSlots = quality.plantPushers
            pb.reefDensity = quality.reefDensity
            pb.floaterCount = Int((12 * options.floatingPlants).rounded())
            // the bubbler's plume, baked into the GPU flow the plants sway in (AquariumFilterFlow.bakedPlume)
            AquariumFilterFlow.bakedPlume = SIMD4(c.airstone.x, c.airstone.y, sand.height(x: c.airstone.x, z: c.airstone.y) + 1,
                                                  AquariumEquipment.plumeSpeed * 0.6)
            defer { AquariumFilterFlow.bakedPlume = nil }
            pb.build(medium: medium)
            plantBed = pb
            // round 5: the reef's retractors stay shut on the shared fright clock (AquariumHide.swift)
            pb.reef?.frightClock = { [unowned self] id, b in self.frightRelease(id: id, boldness: b) }
            plants = pb; attach(pb, replacing: nil)
            let eq = AquariumEquipment(composition: c, tank: tank, flow: f, random: random,
                                       sandHeight: { [sand] x, z in sand.height(x: x, z: z) })
            eq.bubbleBudget = quality.bubbleBudget
            eq.scene = self
            let thermo = eq.build(medium: medium, device: device)
            thermo.enumerateHierarchy { n, _ in n.castsShadow = false }
            for m in eq.airLitMaterials { tankGlass.registerAirLit(m) }
            airRoot.addChildNode(thermo)
            waterRoot.addChildNode(eq.node)
            eq.node.enumerateHierarchy { n, _ in n.categoryBitMask |= 1 | AquariumScene.reflectedCategory }
            equipment = eq
            caustics?.agitation = SIMD4(c.outflow.x, c.outflow.z, 11, 0.7)
            water.flow = f
        }
        tankGlass.waterNode.childNodes.filter { $0.name == "tank.backFilm" || $0.name == "tank.seam" }
            .forEach { $0.categoryBitMask = 1 | AquariumScene.reflectedCategory }
        // the motes and the shafts show in the mirrors too; the surface underside shows in the side panes
        water.node.childNodes.forEach {
            $0.categoryBitMask = $0.name == "water.surfaceUnderside" ? 1 | AquariumScene.surfaceCategory : 1 | AquariumScene.reflectedCategory
        }

        // Only the bed and what rests on it cast shadows: the surface, the glass, the light bar, the
        // shafts and the motes must not block the key light.
        for n in [tankGlass.waterNode, tankGlass.airNode, water.node] {
            n.enumerateHierarchy { c, _ in c.castsShadow = false }
        }

        buildCamera(quality: quality)
        baseKeyIntensity = max(1, lighting.key.intensity)
        update(time: 0)
    }

    private func buildCamera(quality: Quality) {
        let cam = SCNCamera()
        cam.projectionDirection = .vertical
        cam.fieldOfView = CGFloat(2 * atan(tank.height * framing / 2 / viewDistance) * 180 / Float.pi)
        cam.zNear = 100
        cam.zFar = 800
        cam.wantsHDR = true
        cam.wantsExposureAdaptation = false
        cam.exposureOffset = 0.55
        cam.averageGray = 0.18
        cam.whitePoint = 2.4
        cam.minimumExposure = -10
        cam.maximumExposure = 10
        cam.bloomIntensity = quality.bloom ? 0.18 : 0
        cam.bloomThreshold = 0.95
        cam.bloomBlurRadius = 10
        // overnight render pass: a wider, softer bloom (two spread iterations) round the fixture and the glints,
        // the way a lens and the front glass spread a bright highlight; restrained by the grade's intensity
        cam.bloomIterationCount = quality.bloom ? 2 : 1
        cam.bloomIterationSpread = 0.6
        cam.vignettingPower = 0.25
        cam.vignettingIntensity = 0.35
        cam.saturation = 1.0
        cam.contrast = 0.0
        if quality.ambientOcclusion {
            // contact shade where things meet: fish over the bed, rock into gravel, plants at their base (cm)
            cam.screenSpaceAmbientOcclusionIntensity = CGFloat(quality.aoIntensity)
            cam.screenSpaceAmbientOcclusionRadius = 3.0
            cam.screenSpaceAmbientOcclusionBias = 0.08
            cam.screenSpaceAmbientOcclusionDepthThreshold = 0.6
            cam.screenSpaceAmbientOcclusionNormalThreshold = 0.3
        }
        if quality.depthOfField {
            cam.wantsDepthOfField = true
            // SceneKit's lens maths treats a scene unit as a metre; ours is a centimetre, so the f-number
            // that gives a believable, slight softening of the back glass is tiny. Focus mid-tank (apparent depth).
            cam.focusDistance = CGFloat(viewDistance + tank.depth * tank.apparentDepthScale * 0.4)
            cam.fStop = CGFloat(quality.dofFStop)
            cam.apertureBladeCount = 7
            cam.focalBlurSampleCount = 10
        }
        cameraNode.camera = cam
        cameraNode.name = "camera"
        cameraNode.simdPosition = SIMD3(0, cameraHeight, viewDistance)
        scene.rootNode.addChildNode(cameraNode)
    }

    /// Height of the sand (true cm) at (x, z).
    public func sandHeight(x: Float, z: Float) -> Float { sand.height(x: x, z: z) }

    public func addAnimals(_ a: AquariumAnimals) { animals.append(a); waterRoot.addChildNode(a.node); markReflected(a.node) }

    /// Components show in the mirrors (surface underside, side panes). Done for them on attach; call it
    /// again for nodes a component adds later.
    public func markReflected(_ node: SCNNode) {
        node.enumerateHierarchy { n, _ in n.categoryBitMask |= 1 | AquariumScene.reflectedCategory }
    }

    /// Raise a startle (sleeve splash, landing). Kept for 90 s.
    public func disturb(_ d: AquariumDisturbance) {
        disturbances.append(d)
        if AQMotionLog.on { AQMotionLog.write(d.time, "disturb", String(format: "strength %.2f tap %d", d.strength, d.glassTap != nil ? 1 : 0), d.position) }
    }

    /// Round 4, tap the glass (AquariumTapGlass.swift): recent knocks (habituation) and the plant shiver in flight.
    var tapGlassState = AquariumTapGlassState()
    /// The time of the last update (nil before the first).
    var lastUpdateTime: TimeInterval? { lastTime }

    /// Advance every animation to `time` (seconds). Deterministic: the same seed and time give the same
    /// frame. Call once per rendered frame.
    public func update(time: TimeInterval) {
        let dt = lastTime.map { max(0, min(0.1, time - $0)) } ?? 0
        lastTime = time
        updateStart = DispatchTime.now().uptimeNanoseconds
        disturbances.removeAll { time - $0.time > 90 || $0.time > time }
        if profiling { profT = DispatchTime.now().uptimeNanoseconds; profileFrames += 1 }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        caustics?.update(time: time, on: live ? liveCommandQueue : nil)
        mark("caustics")
        water.update(time: time)
        mark("water")
        let ctx = AquariumContext(time: time, dt: dt, tank: tank, flow: flowField, disturbances: disturbances,
                                  sandHeight: { [sand] x, z in sand.height(x: x, z: z) })
        hardscape?.update(context: ctx)
        stepTapGlass(time: time)
        (plants as? AquariumPlantInteraction)?.setPushers(plantPushers)
        plantPushers.removeAll(keepingCapacity: true)
        plants?.update(context: ctx)
        mark("plants+reef")
        // round 4 (extras): splashes (consumed by the sleeve below) and the net coming out wet the glass under the bar
        if let gf = glassFilm {
            gf.decay(to: time)
            for sp in splashes where !sp.entering || sp.strength > 0.5 { gf.splash(x: sp.x, strength: sp.strength, time: time) }
            if let n = net, n.phase == .leaving || n.phase == .lifting, n.hoopCenter.y > tank.waterline, dt > 0 {
                gf.splash(x: n.hoopCenter.x, strength: Float(dt) * 0.4, time: time, base: 0)
            }
            gf.pushWet()
        }
        // the sleeve first: its disturbances and obstacles reach the fish in the same frame
        movingObstacles.removeLast(min(mergedAnimalObstacles, movingObstacles.count))
        sleeve?.update(context: ctx)
        sleeveObstacles = movingObstacles.filter { !$0.animal }
        movingObstacles += animalObstacles; mergedAnimalObstacles = animalObstacles.count; animalObstacles.removeAll(keepingCapacity: true)
        mark("sleeve")
        let ctxFish = AquariumContext(time: time, dt: dt, tank: tank, flow: flowField, disturbances: disturbances,
                                      sandHeight: { [sand] x, z in sand.height(x: x, z: z) })
        for a in animals { a.update(context: ctxFish) }
        mark("fish")
        if let ga = glassAlgae {
            ga.live = live
            ga.update(time: time, dt: dt, grazers: animals.compactMap { $0 as? AquariumGlassGrazer })
            glassFilm?.setLight(Float(lighting.key.intensity / baseKeyIntensity))
            tankGlass.setWallLight(Float(lighting.key.intensity / baseKeyIntensity))
        }
        pushFixtureLight()
        mark("glass")
        equipment?.update(context: ctx)
        mark("equipment")
        stepWarmup()
        SCNTransaction.commit()
        mark("commit")
        // Round 4: the mirror passes are the update's biggest CPU item (SceneKit encodes the reflected scene again
        // for each). Live, a frame that is already heavy (a landing, a song's first frames) defers a due refresh
        // by one frame, and a second pass in one frame only goes if the frame is still light. Offline (the render
        // tool) nothing is deferred: deterministic.
        let lq = live ? liveCommandQueue : nil
        var passes = 0
        func allow() -> Bool {
            guard live else { return true }
            let spent = Double(DispatchTime.now().uptimeNanoseconds &- updateStart) / 1e6
            return passes == 0 ? spent < mirrorBudgetMs : spent < mirrorBudgetMs * 0.5
        }
        if let m = surfaceMirror {
            if m.update(time: time, main: cameraNode, liveQueue: lq, allowRefresh: allow()) { passes += 1 }
            if m.viewProjectionChanged { water.updateSurface(mirror: m); m.markViewProjectionUsed() }
        }
        var sideVP = false
        for m in sideMirrors {
            if m.update(time: time, main: cameraNode, liveQueue: lq, allowRefresh: allow()) { passes += 1 }
            if m.viewProjectionChanged { sideVP = true; m.markViewProjectionUsed() }
        }
        if sideVP { tankGlass.updateMirrors() }
        mark("mirrors")
        endFrame(time)
    }

    /// Overnight (shell): the light fixture, the glass edges and everything else above the water follow the bar light
    /// (the mood's colour and the level), as the wall light does. Cheap: a colour read; materials only when it changes.
    private func pushFixtureLight() {
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        #if os(macOS)
        (lighting.bar.color as? AQColor)?.usingColorSpace(.sRGB)?.getRed(&r, green: &g, blue: &b, alpha: &a)
        #else
        _ = (lighting.bar.color as? AQColor)?.getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        tankGlass.setFixtureLight(color: SIMD3(Float(r), Float(g), Float(b)), level: Float(lighting.bar.intensity / 900))
    }

    private func attach(_ c: AquariumComponent?, replacing old: AquariumComponent?) {
        old?.node.removeFromParentNode()
        if let c { waterRoot.addChildNode(c.node); markReflected(c.node) }
    }

    /// Refresh phases (round 4): the surface on phase 0, the left pane on 1, the right pane on 2 when the
    /// interval allows (else 0, with the surface): at most two passes in a frame, never all three.
    static func sidePhase(index: Int, interval: Int) -> Int { index == 0 ? 1 : (interval >= 3 ? 2 : 0) }

    /// Install the water medium on a material a component built (tint and haze by distance through the water).
    public func applyWater(to material: SCNMaterial) { medium.apply(to: material) }
}
