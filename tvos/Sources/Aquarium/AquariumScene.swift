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
    /// How lively the fish should be (round 4, set by the tank's lighting mood, `AquariumMoodController`; the fish
    /// components read it). The contract: 1 is the daytime behaviour. Below about 0.5 it is night: cruise speed and
    /// turn rate scale with it, darting and chasing stop, schools loosen, and each fish settles low (under a third of
    /// the water height) near plants, wood or rock and hangs nearly still, fins barely moving; startles still wake
    /// them (a sleeve drop). Moonlight is 0.25, dusk 0.6, daytime moods 0.8 to 1. Change it smoothly (the mood blends).
    public var fishActivity: Float = 1
    /// Round 4c: the host anemone for the clownfish (reef layout I): crown centre (true cm) and radius; nil elsewhere.
    public var hostAnemone: (position: SIMD3<Float>, radius: Float)?
    /// Round 4c: the octopus den, the hardscape cave: its mouth on the sand and a point inside (true cm), width and
    /// height; nil when the layout has no cave. Set at assembly (`AquariumStage.assemble`).
    public var octopusDen: (mouth: SIMD3<Float>, inside: SIMD3<Float>, width: Float, height: Float)?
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
    public let options: AquariumOptions
    /// The default aquascape's pieces (nil when `options.scape` is off or replaced through the slots).
    public private(set) var scape: AquariumScape?
    public private(set) var plantBed: AquariumPlantBed?
    /// Filter pipes, heater, airstone and bubbles, thermometer. `equipment?.airPumpOn` is the play state.
    public private(set) var equipment: AquariumEquipment?
    public let caustics: AquariumCaustics?
    let surfaceMirror: AquariumSurfaceMirror?
    let sideMirrors: [AquariumSurfaceMirror]
    /// The quality the scene was built with (the frame governor's tier 0, `applyPerformanceTier`).
    public let baseQuality: Quality
    /// The crew's nodes and their category masks while the governor keeps them out of the mirrors.
    var crewMirrorMasks: [(SCNNode, Int)] = []
    private var lastTime: TimeInterval?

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
        for m in sideMirrors + [surfaceMirror].compactMap({ $0 }) { _ = m.renderer.prepare(node, shouldAbortBlock: nil) }
        prepareForView?(node)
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
    private func endFrame(_ time: Double) {
        guard profiling else { return }
        if time > 1, frameParts.reduce(0, { $0 + $1.1 }) > worstFrame.parts.reduce(0, { $0 + $1.1 }) { worstFrame = (time, frameParts) }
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
        // Hints for the host view (the scene itself does not read these): MSAA samples (1, 2, 4), the drawable
        // as a fraction of the panel's native 3840 x 2160, and the frame-rate cap.
        public var antialiasing = 4
        public var renderScale: Float = 1
        public var framesPerSecond = 60
        /// Host hint: put the FXAA post pass (`AquariumFXAA.technique`) on the view. The TV preset (no MSAA) uses
        /// it: +0.4 ms at 1080p on the M1 Pro against +1.1 ms for MSAA 2x, and the thin blades lose their steps.
        public var fxaa = false
        public init() {}
        public static let mac = Quality()
        /// Apple TV 4K (A15), round 2 frame budget (tvos/Sources/Aquarium/README.md, "In the app"): 30 fps at 1080p
        /// (the TV upscales; 1440p measured about 20% over the budget), no MSAA, no SSAO or depth of field, 8 shaft
        /// sheets, 960-wide mirrors refreshed every other frame, half the plants, a 2048 shadow map with 8 taps.
        public static var appleTV: Quality {
            var q = Quality()
            q.mirrorWidth = 960; q.mirrorRefreshInterval = 2
            q.causticSize = 512
            q.ambientOcclusion = false; q.depthOfField = false
            q.plantDensity = 0.5
            q.shaftSheets = 8
            q.particles = 240
            q.shadowMapSize = 2048; q.shadowSamples = 8
            q.antialiasing = 1; q.renderScale = 0.5; q.framesPerSecond = 30
            q.fxaa = true
            q.plantPushers = 4; q.reefDensity = 0.75
            return q
        }
        /// The preset before the round 2 budget (render tool `--quality tv` history).
        public static var appleTVRound1: Quality { var q = Quality(); q.mirrorWidth = 1920; q.mirrorRefreshInterval = 2; q.causticSize = 512; q.depthOfField = false; q.plantDensity = 0.5; return q }
    }

    public init(device: MTLDevice?, seed: UInt64 = 1, tank: AquariumTankSpec = AquariumTankSpec(), quality: Quality = .mac,
                options: AquariumOptions = AquariumOptions()) {
        self.options = options
        self.seed = seed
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
        if options.scape {
            let c = AquariumComposition(choice: options.layout, stone: options.stone, random: random)
            sand.mounds = c.mounds
            let o = c.openSand
            sand.scoop = SIMD4((o.x + o.y) / 2, (o.z + o.w) / 2 - 2, max(20, (o.y - o.x) / 2), 11)
            let hs = AquariumScape(composition: c, tank: tank, sandHeight: { [sand] x, z in sand.height(x: x, z: z) })
            hs.sleeveSide = AquariumSleevePhysics.lpSide * options.sleeveScale
            hs.build(medium: medium)
            sand.contacts = hs.contacts
            scape = hs
            comp = c
        }
        sand.build()
        for m in sand.node.childNodes.compactMap({ $0.geometry?.firstMaterial }) { medium.apply(to: m) }
        waterRoot.addChildNode(sand.node)

        var sides = [AquariumSurfaceMirror]()
        if let d = device, quality.mirrors {
            let D = viewDistance, zs = tank.apparentDepthScale
            let back = D / (D + tank.depth * zs)
            for sgn: Float in [-1, 1] {
                if let m = AquariumSurfaceMirror(device: d, scene: scene, axis: .x, plane: sgn * tank.width / 2,
                                                 width: quality.mirrorWidth, bandCenter: sgn * (1 + back) / 2,
                                                 bandHalf: (1 - back) / 2 + 0.02,
                                                 categoryMask: AquariumScene.reflectedCategory | AquariumScene.surfaceCategory) {
                    m.refreshInterval = quality.mirrorRefreshInterval
                    sides.append(m)
                }
            }
        }
        sideMirrors = sides
        tankGlass.build(medium: medium, random: random, mirrors: sides, background: options.background)
        waterRoot.addChildNode(tankGlass.waterNode)
        airRoot.addChildNode(tankGlass.airNode)

        water.particleCount = quality.particles
        water.shaftSheets = quality.shafts ? quality.shaftSheets : 0
        water.shaftGain = options.background == .black ? 0.0055 : 0.010
        if let d = device, quality.surfaceMirror {
            let D = viewDistance, zs = tank.apparentDepthScale
            let half = tank.height / 2
            let front = (tank.waterline - half) / half
            let back = (tank.waterline - half) * D / (D + tank.depth * zs) / half
            surfaceMirror = AquariumSurfaceMirror(device: d, scene: scene, axis: .y, plane: tank.waterline, width: quality.mirrorWidth,
                                                  bandCenter: (front + back) / 2, bandHalf: (front - back) / 2 + 0.035,
                                                  categoryMask: AquariumScene.reflectedCategory)
            surfaceMirror?.refreshInterval = quality.mirrorRefreshInterval
            surfaceMirror?.refreshPhase = 0   // the side panes refresh on the other frames
        } else {
            surfaceMirror = nil
        }
        water.build(medium: medium, caustics: caustics, mirror: surfaceMirror)
        waterRoot.addChildNode(water.node)

        lighting.build(scene: scene, caustics: quality.causticGobo ? caustics : nil, background: options.background)
        // quality: shadow maps and taps (the defaults are what AquariumLighting builds: 4096 / 24, 2048 / 16)
        if quality.shadowMapSize != 4096 || quality.shadowSamples != 24 {
            let s = CGFloat(quality.shadowMapSize)
            lighting.key.shadowMapSize = CGSize(width: s, height: s)
            lighting.key.shadowSampleCount = quality.shadowSamples
            lighting.keyClean.shadowMapSize = CGSize(width: s / 2, height: s / 2)
            lighting.keyClean.shadowSampleCount = max(1, quality.shadowSamples * 2 / 3)
        }
        scene.rootNode.addChildNode(lighting.node)

        // Opaque things in the water are what the mirrors show.
        sand.node.enumerateHierarchy { c, _ in c.categoryBitMask = 1 | AquariumScene.reflectedCategory }
        if let hs = scape, let c = comp {
            hardscape = hs; attach(hs, replacing: nil)
            let f = AquariumFilterFlow(tank: tank, outflow: c.outflow, direction: c.outflowDir, intake: c.intake)
            flowField = f
            let pb = AquariumPlantBed(composition: c, tank: tank, flow: f, scape: hs, random: random,
                                      sandHeight: { [sand] x, z in sand.height(x: x, z: z) })
            pb.density = quality.plantDensity
            pb.pusherSlots = quality.plantPushers
            pb.reefDensity = quality.reefDensity
            pb.build(medium: medium)
            plantBed = pb
            plants = pb; attach(pb, replacing: nil)
            let eq = AquariumEquipment(composition: c, tank: tank, flow: f, random: random,
                                       sandHeight: { [sand] x, z in sand.height(x: x, z: z) })
            let thermo = eq.build(medium: medium)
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
        update(time: 0)
    }

    private func buildCamera(quality: Quality) {
        let cam = SCNCamera()
        cam.projectionDirection = .vertical
        cam.fieldOfView = CGFloat(2 * atan(tank.height / 2 / viewDistance) * 180 / Float.pi)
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
        cam.vignettingPower = 0.25
        cam.vignettingIntensity = 0.35
        cam.saturation = 1.0
        cam.contrast = 0.0
        if quality.ambientOcclusion {
            cam.screenSpaceAmbientOcclusionIntensity = 0.7
            cam.screenSpaceAmbientOcclusionRadius = 2.5
            cam.screenSpaceAmbientOcclusionBias = 0.05
            cam.screenSpaceAmbientOcclusionDepthThreshold = 0.5
            cam.screenSpaceAmbientOcclusionNormalThreshold = 0.3
        }
        if quality.depthOfField {
            cam.wantsDepthOfField = true
            // SceneKit's lens maths treats a scene unit as a metre; ours is a centimetre, so the f-number
            // that gives a believable, slight softening of the back glass is tiny.
            cam.focusDistance = CGFloat(viewDistance + 12)
            cam.fStop = 0.0012
            cam.apertureBladeCount = 7
            cam.focalBlurSampleCount = 12
        }
        cameraNode.camera = cam
        cameraNode.name = "camera"
        cameraNode.simdPosition = SIMD3(0, tank.height / 2, viewDistance)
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
    public func disturb(_ d: AquariumDisturbance) { disturbances.append(d) }

    /// Advance every animation to `time` (seconds). Deterministic: the same seed and time give the same
    /// frame. Call once per rendered frame.
    public func update(time: TimeInterval) {
        let dt = lastTime.map { max(0, min(0.1, time - $0)) } ?? 0
        lastTime = time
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
        (plants as? AquariumPlantInteraction)?.setPushers(plantPushers)
        plantPushers.removeAll(keepingCapacity: true)
        plants?.update(context: ctx)
        mark("plants+reef")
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
        equipment?.update(context: ctx)
        mark("equipment")
        SCNTransaction.commit()
        mark("commit")
        if let m = surfaceMirror {
            m.update(time: time, main: cameraNode, liveQueue: live ? liveCommandQueue : nil)
            water.updateSurface(mirror: m)
        }
        for m in sideMirrors { m.update(time: time, main: cameraNode, liveQueue: live ? liveCommandQueue : nil) }
        tankGlass.updateMirrors()
        mark("mirrors")
        endFrame(time)
    }

    private func attach(_ c: AquariumComponent?, replacing old: AquariumComponent?) {
        old?.node.removeFromParentNode()
        if let c { waterRoot.addChildNode(c.node); markReflected(c.node) }
    }

    /// Install the water medium on a material a component built (tint and haze by distance through the water).
    public func applyWater(to material: SCNMaterial) { medium.apply(to: material) }
}
