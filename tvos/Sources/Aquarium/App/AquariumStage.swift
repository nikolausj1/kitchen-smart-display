import Foundation
import SceneKit
import Metal
import simd

// AquariumStage: the tank exactly as the Apple TV app shows it (round 2 owner picks), assembled in ONE
// place so the app (AquariumView) and the Mac bench (`aquarium-render --app`) build the same scene.
//
// Platform neutral, like the rest of the library. Built off the main thread (scene construction is
// expensive); after that, only the render thread touches the scene (see AquariumView.swift).

/// What the app builds. Defaults are the owner's picks of 2026-11-11 (docs/designs/aquarium.md,
/// "Justin's picks"): open-sand layout, black background, fish at 1.5x, sleeves at 1.3x.
public struct AquariumStageConfig {
    public var quality: AquariumScene.Quality = .appleTV
    /// Scene seed. The app passes `daySeed()`, so the tank is the same all day and different tomorrow.
    public var seed: UInt64 = 1
    public var background: AquariumBackground = .black
    /// The larger animals (angelfish, puffer); the tetras stay life size.
    public var castScale: Float = 1.5
    /// Sleeve size (not wired yet, see the TODO in `assemble`).
    public var sleeveScale: Float = 1.3
    public var fish = true
    public var tetraCount = 25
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
    public let config: AquariumStageConfig
    public let profile: AquariumUpdateProfile?
    /// Wall time of `assemble` (scene, aquascape, fish, sleeve component), seconds.
    public let buildSeconds: Double

    private init(scene: AquariumScene, sleeve: AquariumSleeveDrop, config: AquariumStageConfig,
                 profile: AquariumUpdateProfile?, buildSeconds: Double) {
        self.scene = scene; self.sleeve = sleeve; self.config = config; self.profile = profile; self.buildSeconds = buildSeconds
    }

    public var airPumpOn: Bool {
        get { scene.equipment?.airPumpOn ?? false }
        set { scene.equipment?.airPumpOn = newValue }
    }

    // MARK: - THE scene assembly (one function; round 2 hooks are marked TODO)

    /// Builds the tank the app shows. Expensive (about a second on the Mac, more on the A15): call it off
    /// the main thread.
    public static func assemble(device: MTLDevice?, config: AquariumStageConfig) -> AquariumStage {
        let t0 = Date()
        var options = AquariumOptions()
        // TODO(aquascape worker): more open-sand layouts chosen at random. Replace the next line with the
        // seeded pick, e.g. `options.layout = AquariumLayoutChoice.openSand(seed: config.seed)`. Layout A is
        // today's only open-sand layout; the seed already varies its planting.
        options.layout = .a
        options.background = config.background
        let aq = AquariumScene(device: device, seed: config.seed, quality: config.quality, options: options)
        let profile = config.profile ? AquariumUpdateProfile() : nil

        if config.fish {
            // TODO(fish worker): replace this block with
            //     AquariumCast.install(in: aq, scale: config.castScale, seed: config.seed)
            // Until then: the cast as `aquarium-render --fish tetra:C --fish angelfish:C --fish puffer:D
            // --cast-scale 1.5` builds it (the generated mesh for every species, the puffer with its photo skin).
            var added: [AquariumAnimals] = []
            let school = AquariumFishSchool(scene: aq, species: .cardinalTetra, methods: [.mesh], count: config.tetraCount)
            if let s = school { added.append(s) }
            if let a = AquariumAngelfishPair(scene: aq, species: .angelfish, methods: [.mesh], count: 2, scale: config.castScale) {
                added.append(a)
            }
            var ps = PufferSpec()
            ps.lengthCM *= config.castScale
            if let p = AquariumPuffer(scene: aq, methods: [.meshPhoto], count: 1, spec: ps) {
                if let s = school {
                    p.interestSources.append { [weak s] in
                        guard let s else { return [] }
                        return s.positions.enumerated().compactMap { i, q in i % 5 == 0 ? (q, 0.3) : nil }
                    }
                }
                added.append(p)
            }
            for a in added { aq.addAnimals(profile.map { TimedAnimals(a, $0) } ?? a) }
        }

        // TODO(sleeve worker): pass the sleeve scale here once AquariumSleeveDrop takes one, e.g.
        //     AquariumSleeveDrop(scene: aq, seed: config.seed, scale: config.sleeveScale)
        let drop = AquariumSleeveDrop(scene: aq, seed: config.seed)
        aq.sleeve = profile.map { TimedSleeve(drop, $0) } ?? drop
        if let p = profile, let plants = aq.plants, let pi = plants as? AquariumPlantInteraction {
            aq.plants = TimedPlants(plants, pi, p)
        }
        return AquariumStage(scene: aq, sleeve: drop, config: config, profile: profile,
                             buildSeconds: Date().timeIntervalSince(t0))
    }
}

// MARK: - Timing wrappers (bench only)

private func ms(since t: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6 }

private final class TimedAnimals: AquariumAnimals {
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
