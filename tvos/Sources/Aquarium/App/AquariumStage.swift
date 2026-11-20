import Foundation
import SceneKit
import Metal
import simd

// AquariumStage: the tank exactly as the Apple TV app shows it (round 2 owner picks), assembled in ONE
// place so the app (AquariumView), the Mac bench (`aquarium-render --app-bench`) and the render tool's
// default and `--cast` scenes (the review captures) build the same thing:
//
// - the layout: a seeded pick from the open-sand pool (`AquariumLayoutChoice.random(seed:)`, the app passes
//   the day), black background;
// - the sleeve size (`AquariumOptions.sleeveScale`, 1.5 by default) reaches the scape (landing spots and the
//   plant clear zones are resolved for it) and the sleeve physics alike;
// - the cast at 1.8x (`AquariumCast.install`): the tetras, the angelfish pair and the puffer;
// - the sleeve drop component.
//
// Platform neutral, like the rest of the library. Built off the main thread (scene construction is
// expensive); after that, only the render thread touches the scene (see AquariumView.swift).

/// What the app builds. Defaults are the owner's picks of 2026-11-11 (docs/designs/aquarium.md,
/// "Justin's picks"): open-sand layout, black background, fish at 1.5x, sleeves at 1.3x; round 3 (same day, after the round 2 review): the bigger of each, fish 1.8x, sleeves 1.5x.
public struct AquariumStageConfig {
    public var quality: AquariumScene.Quality = .appleTV
    /// Scene seed. The app passes `daySeed()`, so the tank is the same all day and different tomorrow.
    public var seed: UInt64 = 1
    /// Seed of the layout pick from the open-sand pool (nil: `seed`).
    public var layoutSeed: UInt64?
    /// Look development: replace the product options (layout, background, sleeve size) outright.
    public var options: AquariumOptions?
    public var background: AquariumBackground = .black
    /// The larger animals (angelfish, puffer); the tetras stay life size.
    public var castScale: Float = AquariumCast.defaultScale
    /// Sleeve size relative to a real 31.4 cm jacket (ignored when `options` is given: its `sleeveScale` wins).
    public var sleeveScale: Float = AquariumSleevePhysics.defaultScale
    public var fish = true
    /// Tetras built (nil: the cast's community decides; round 4).
    public var tetraCount: Int? = nil
    /// Round 4: the fish community (back-of-tank traffic); the swipe presets can set their own.
    public var community: AquariumCommunity? = AquariumCast.defaultCommunity
    /// Round 4 tank presets (`AquariumTankPresets.swift`): the preset's roster (fish, bottom crew, soft-bodied animals).
    /// When set it decides the fish community (`AquariumTankCommunity.fishCommunity`) and the bottom crew.
    public var tankCommunity: AquariumTankCommunity?
    /// The lighting mood (nil: midday, no mood controller).
    public var mood: AquariumMood?
    /// Round 4b: the tank's water (tint, haze, particles, flow, surface); nil: clear.
    public var water: AquariumWaterStyle?
    /// Round 4f: the mangrove's roots through the surface and overhanging leaves (Mangrove preset).
    public var canopy = false
    /// Round 4g: the moon's glow seen through the top left of the tank (Moon Pool).
    public var moonDisc = false
    /// Round 4 (extras): put the treasure chest in this tank (a preset field). `AQ_CHEST=1|0` overrides it.
    public var treasureChest = false
    /// The sleeve drop's own seed (nil: `seed`), physics overrides (look development; its scale is replaced by
    /// the scene's sleeve size) and whether it builds visuals (off for the physics-only checks).
    public var sleeveSeed: UInt64?
    public var sleevePhysics: AquariumSleevePhysics?
    public var sleeveVisuals = true
    /// The live app: the sleeve's art and plans are made off the render thread, and with
    /// `scene.liveCommandQueue` set the GPU work in the update never waits (`AquariumScene.live`). Off for
    /// the render tool (synchronous, deterministic).
    public var live = false

    /// The product options for this config: the seeded open-sand layout, the background, the sleeve size.
    public var resolvedOptions: AquariumOptions {
        if let o = options { return o }
        var o = AquariumOptions()
        o.layout = AquariumLayoutChoice.random(seed: layoutSeed ?? seed)
        o.background = background
        o.sleeveScale = sleeveScale
        return o
    }
    /// Wrap the plants, the fish and the sleeve in timers (bench only; costs nothing when off).
    public var profile = false
    public init() {}

    /// A seed that changes once a day (local calendar): 20261111 on 11 November 2026.
    public static func daySeed(_ date: Date = Date(), calendar: Calendar = .current) -> UInt64 {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return UInt64((c.year ?? 2026) * 10_000 + (c.month ?? 1) * 100 + (c.day ?? 1))
    }
}

/// Per-subsystem CPU time inside `AquariumScene.update` (milliseconds, summed; divide by `frames`).
public final class AquariumUpdateProfile {
    public var plants = 0.0, fish = 0.0, sleeve = 0.0
    public var frames = 0
    public init() {}
    public func reset() { plants = 0; fish = 0; sleeve = 0; frames = 0 }
}

public final class AquariumStage {
    public let scene: AquariumScene
    public let sleeve: AquariumSleeveDrop
    public let cast: AquariumCast?
    /// The bottom crew (crayfish, the progress snail): `Creatures/AquariumBottomCrew.swift`.
    public internal(set) var bottomCrew: AquariumBottomCrew?
    /// Round 4 (critters): seahorses, garden eels, the mantis shrimp, the axolotl, by community key
    /// (`Creatures/CritterKit/AquariumCritters.swift`).
    public internal(set) var critters: AquariumCritters?
    /// The lighting mood and the tank light's level (round 4); call `mood?.update(time:)` before each scene update.
    public internal(set) var mood: AquariumMoodController?
    /// Round 4: the scene time a swapped-in stage was warmed to (`assembleForSwap`); its clock carries on from here.
    public internal(set) var swapClock: Double = 1.0 / 30
    public let config: AquariumStageConfig
    public let profile: AquariumUpdateProfile?
    /// Wall time of `assemble` (scene, aquascape, fish, sleeve component), seconds.
    public let buildSeconds: Double

    private init(scene: AquariumScene, sleeve: AquariumSleeveDrop, cast: AquariumCast?, config: AquariumStageConfig,
                 profile: AquariumUpdateProfile?, buildSeconds: Double) {
        self.scene = scene; self.sleeve = sleeve; self.cast = cast; self.config = config; self.profile = profile; self.buildSeconds = buildSeconds
    }

    public var airPumpOn: Bool {
        get { scene.equipment?.airPumpOn ?? false }
        set { scene.equipment?.airPumpOn = newValue }
    }

    // MARK: - THE scene assembly

    /// Builds the tank the app shows. Expensive (about a second on the Mac, more on the A15): call it off
    /// the main thread. Set `AquariumFishAssets.baseURL` and `AquariumAssets.searchPaths` first.
    public static func assemble(device: MTLDevice?, tank: AquariumTankSpec = AquariumTankSpec(), config: AquariumStageConfig) -> AquariumStage {
        let t0 = Date()
        let options = config.resolvedOptions
        AquariumAssets.maxTextureSize = config.quality.maxTextureSize   // round 4: before anything loads
        let aq = AquariumScene(device: device, seed: config.seed, tank: tank, quality: config.quality, options: options)
        // round 4c: what the clownfish and the octopus look for
        aq.hostAnemone = aq.plantBed?.reef?.host
        if let o = aq.scape?.comp.openSandPatch { aq.openSandPatch = (SIMD3(o.x, aq.sandHeight(x: o.x, z: o.y), o.y), o.z) }
        // integration: the clownfish home on the reef's host anemone
        AquariumClownfishPair.hostProvider = { $0.hostAnemone }
        if let c = aq.scape?.cave, c.width > 0 { aq.octopusDen = c }
        aq.live = config.live
        let profile = config.profile ? AquariumUpdateProfile() : nil
        var cast: AquariumCast?
        AquariumCritters.register()   // round 4 (critters): seahorse, gardeneel, mantis, axolotl in AquariumCast.speciesBuilders
        // round 4 integration: a preset's roster decides the fish community and the bottom crew
        let plan = config.tankCommunity.map { AquariumCommunityAdapter.plan($0) }
        let fishCommunity = config.tankCommunity.map { $0.fishCommunity(name: "preset") } ?? config.community
        if config.fish && config.castScale > 0 && (plan?.anyFish ?? true) {
            cast = AquariumCast.install(in: aq, scale: config.castScale, tetraCount: config.tetraCount, community: fishCommunity,
                                        wrap: { a in profile.map { TimedAnimals(a, $0) } ?? a })
        }
        let crew = config.fish && config.castScale > 0 ? AquariumBottomCrew.install(in: aq, scale: config.castScale, cast: cast, members: plan?.crew,
                                                                                     wrap: { a in profile.map { TimedAnimals(a, $0) } ?? a }) : nil
        // round 4 (softbody): the octopus and the jellyfish, by community key (Creatures/AquariumSoftBodies.swift)
        // (integration: from the preset's roster; "jelly" is the moon jelly)
        if config.fish, let c = config.tankCommunity {
            for m in c.members {
                let key = m.species == "jelly" ? "moon_jelly" : m.species
                if AquariumSoftBodies.builders[key] != nil { AquariumSoftBodies.build(key, count: m.count, in: aq) }
            }
        }
        if let spec = AquariumSoftBodies.environmentSpec { AquariumSoftBodies.install(spec: spec, in: aq) }
        let chestEnv = ProcessInfo.processInfo.environment["AQ_CHEST"]
        if chestEnv.map({ $0 == "1" }) ?? config.treasureChest, let chest = AquariumTreasureChest.install(in: aq, seed: config.seed) {
            if let at = ProcessInfo.processInfo.environment["AQ_CHEST_AT"].flatMap(Double.init) { chest.openAt(at) }
        }
        var phys = config.sleevePhysics ?? AquariumSleevePhysics()
        phys.scale = options.sleeveScale
        let drop = AquariumSleeveDrop(scene: aq, seed: config.sleeveSeed ?? config.seed, physics: phys, buildVisuals: config.sleeveVisuals)
        aq.sleeve = profile.map { TimedSleeve(drop, $0) } ?? drop
        aq.sleeveHauling = drop as? AquariumSleeveHauling
        if let p = profile, let plants = aq.plants, let pi = plants as? AquariumPlantInteraction {
            aq.plants = TimedPlants(plants, pi, p)
        }
        // live: compile every material for the mirror renderers now (off the render thread), puff and all, so
        // nothing first seen later (the puffed puffer, a grain sprite) compiles inside an update
        // round 4c: marine tanks keep their equipment in the sump (none in view); the jellyfish tank also loses the
        // gravel strip at the front glass and gets its blue backlight
        if options.layout == .i || options.layout == .j { aq.equipment?.node.isHidden = true }
        if options.layout == .j {
            aq.scene.rootNode.childNode(withName: "sand.frontSection", recursively: true)?.isHidden = true
            aq.waterRoot.addChildNode(AquariumLeafLitter.jellyGlow(in: aq))
        }
        // round 4f: the mangrove canopy (in the air strip and over the water: the airRoot, unscaled)
        if config.canopy { aq.airRoot.addChildNode(AquariumLeafLitter.mangroveCanopy(in: aq, seed: config.seed)) }
        if config.moonDisc { aq.airRoot.addChildNode(AquariumLeafLitter.moonGlow(in: aq)) }
        // round 4c: the blackwater creek's bed of fallen leaves
        if options.layout == .f { aq.waterRoot.addChildNode(AquariumLeafLitter.build(in: aq, seed: config.seed)) }
        if config.live { aq.prepare(aq.scene.rootNode) }
        let stage = AquariumStage(scene: aq, sleeve: drop, cast: cast, config: config, profile: profile,
                                  buildSeconds: Date().timeIntervalSince(t0))
        stage.bottomCrew = crew
        if config.fish && config.castScale > 0 {
            stage.critters = AquariumCritters.install(in: aq, scale: config.castScale, community: config.tankCommunity, society: cast?.society,
                                                      skip: Set(cast?.extras.keys.map { $0 } ?? []),
                                                      wrap: { a in profile.map { TimedAnimals(a, $0) } ?? a })
        }
        // overnight render pass: the tank's photographic grade (light balance, water, camera) before the mood
        // controller, which takes the camera and the medium as its base; then anisotropic filtering on everything built
        aq.applyGrade(AquariumGrade.for(mood: config.mood, water: config.water, background: options.background))
        aq.applyTextureFiltering(maxAnisotropy: config.quality.anisotropy)
        // device-2 measurements: `-debug.aqDense 0` takes the reef's dense layers out entirely
        if UserDefaults.standard.object(forKey: "debug.aqDense") != nil, UserDefaults.standard.integer(forKey: "debug.aqDense") == 0 {
            var dense: [SCNNode] = []
            aq.scene.rootNode.enumerateHierarchy { n, _ in if (n.name ?? "").hasSuffix(".dense") { dense.append(n) } }
            dense.forEach { $0.removeFromParentNode() }
        }
        if let m = config.mood { stage.mood = AquariumMoodController(scene: aq, mood: m, water: config.water ?? .clear) }
        return stage
    }
}

// MARK: - Timing wrappers (bench only)

private func ms(since t: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6 }

private final class TimedAnimals: AquariumAnimals, AquariumGlassGrazer {
    var glassGrazePoints: [SIMD4<Float>] { (inner as? AquariumGlassGrazer)?.glassGrazePoints ?? [] }
    let inner: AquariumAnimals
    let profile: AquariumUpdateProfile
    init(_ inner: AquariumAnimals, _ profile: AquariumUpdateProfile) { self.inner = inner; self.profile = profile }
    var node: SCNNode { inner.node }
    func update(context: AquariumContext) {
        let t = DispatchTime.now().uptimeNanoseconds
        inner.update(context: context)
        profile.fish += ms(since: t)
    }
}

private final class TimedSleeve: AquariumSleeve {
    let inner: AquariumSleeve
    let profile: AquariumUpdateProfile
    init(_ inner: AquariumSleeve, _ profile: AquariumUpdateProfile) { self.inner = inner; self.profile = profile }
    var node: SCNNode { inner.node }
    func update(context: AquariumContext) {
        let t = DispatchTime.now().uptimeNanoseconds
        inner.update(context: context)
        profile.sleeve += ms(since: t)
        profile.frames += 1
    }
}

private final class TimedPlants: AquariumPlants, AquariumPlantInteraction {
    let inner: AquariumPlants
    let interaction: AquariumPlantInteraction
    let profile: AquariumUpdateProfile
    init(_ inner: AquariumPlants, _ interaction: AquariumPlantInteraction, _ profile: AquariumUpdateProfile) {
        self.inner = inner; self.interaction = interaction; self.profile = profile
    }
    var node: SCNNode { inner.node }
    var coverPoints: [(position: SIMD3<Float>, radius: Float)] { inner.coverPoints }
    var stemObstacles: [AquariumStemObstacle] { interaction.stemObstacles }
    func setPushers(_ pushers: [AquariumPlantPusher]) { interaction.setPushers(pushers) }
    func update(context: AquariumContext) {
        let t = DispatchTime.now().uptimeNanoseconds
        inner.update(context: context)
        profile.plants += ms(since: t)
    }
}
