import Foundation
import simd

// The standard cast of the Aquarium, in one call (what the app uses):
//
//   AquariumFishAssets.baseURL = bundle's Aquarium/fish
//   let cast = AquariumCast.install(in: aq, scale: 1.5, seed: 0)
//
// adds the cardinal tetra school (25), the angelfish pair and the puffer, every species built from its
// generated mesh (`defaultMethods`), all at `scale` times life size (1.5 by default, Justin 2026-11-11:
// "at least 1.5x"; revisit on the TV), dynamically similar (FishSpecies.scaled(by:)), and wires them to
// each other through one FishSociety (the tetras part round the big fish, the angelfish chase a
// loitering tetra, the puffer watches everyone).

public final class AquariumCast {
    public let tetras: AquariumFishSchool?
    public let angelfish: AquariumAngelfishPair?
    public let puffer: AquariumPuffer?
    /// Round 3: the bristlenose pleco on the front glass.
    public internal(set) var pleco: AquariumPleco?
    /// Round 3: the pearl gourami pair, near the top and in the plants.
    public internal(set) var gouramis: AquariumGouramiPair?
    public let society: FishSociety
    public let scale: Float
    /// Round 4 (species stream): the community schools (Community/AquariumCommunity.swift), from `community:` or the
    /// environment (AQ_COMMUNITY / AQ_SPECIES); empty by default.
    public internal(set) var community: [AquariumFishSchool] = []
    /// Round 4: the community list the default cast installs (nil: none; e.g. AquariumCommunity.presets["gentle"]).
    public static var defaultCommunity: [(String, Int)]? = nil

    /// The build per species (round 2): the generated mesh everywhere. The tetra and the angelfish with the
    /// mesh's own maps (C: the tetra's decimated mesh, re-baked, looked cleaner than the photo re-projected
    /// onto it, D, which smears the photo's fins into the belly), the puffer with its photo skin (D).
    public static var defaultMethods: (tetra: FishMethod, angelfish: FishMethod, puffer: PufferBuild) = (.mesh, .mesh, .meshPhoto)
    public static let defaultScale: Float = 1.8   // Justin 2026-11-11 after round 2: "keep bigger fish" (was 1.5)
    /// Round 3 additions in the default cast (see Fish/README.md, "Round 3", for the verdicts).
    public static var plecoInDefaultCast = true
    public static var gouramiInDefaultCast = true
    /// The gouramis' size relative to life (their own knob: the midwater is busy at 1.8x).
    public static var gouramiScale: Float = 1.4

    init(tetras: AquariumFishSchool?, angelfish: AquariumAngelfishPair?, puffer: AquariumPuffer?, society: FishSociety, scale: Float) {
        self.tetras = tetras; self.angelfish = angelfish; self.puffer = puffer; self.society = society; self.scale = scale
    }

    /// Build the standard cast and add it to the scene. Returns nil if no species could be built (the fish
    /// assets are missing); a species whose assets are missing is left out.
    /// - Parameters:
    ///   - scale: size relative to life (the tetras 3.5 cm, the angelfish 13 cm long, the puffer 20 cm).
    ///   - seed: 0 keeps the scene's own random streams (the same tank for the same scene seed); any other
    ///     value gives the cast its own streams.
    @discardableResult
    public static func install(in scene: AquariumScene, scale: Float = defaultScale, seed: UInt64 = 0,
                               tetraCount: Int = 25, tetraMethod: FishMethod? = nil, angelfishMethod: FishMethod? = nil,
                               pufferBuild: PufferBuild? = nil, pleco: Bool? = nil, gourami: Bool? = nil,
                               community: [(String, Int)]? = nil,
                               wrap: ((AquariumAnimals) -> AquariumAnimals)? = nil) -> AquariumCast? {
        let salt = seed == 0 ? "" : ".\(seed)"
        let society = FishSociety()
        // round 4: what the eyes look at (the net, falling sleeves, disturbances, other fish), refreshed first each frame
        scene.addAnimals(FishLookField(scene: scene, society: society))
        let tetra = tetraCount > 0
            ? AquariumFishSchool(scene: scene, species: FishSpecies.cardinalTetra.scaled(by: scale),
                                 methods: [tetraMethod ?? defaultMethods.tetra], count: tetraCount,
                                 center: SIMD3(0, 34, -24), label: "fish.tetra" + salt)
            : nil
        let angels = AquariumAngelfishPair(scene: scene, species: FishSpecies.angelfish.scaled(by: scale),
                                           methods: [angelfishMethod ?? defaultMethods.angelfish], count: 2,
                                           label: "fish.angelfish" + salt)
        let puff = AquariumPuffer(scene: scene, methods: [pufferBuild ?? defaultMethods.puffer], count: 1,
                                  spec: PufferSpec().scaled(by: scale),
                                  start: SIMD3(32, 36, -10), label: "fish.puffer" + salt)   // across the tank from the pair
        if tetra == nil && angels == nil && puff == nil { return nil }
        tetra?.society = society
        angels?.society = society
        puff?.society = society
        // the big fish first, so the tetras see where they are this frame
        // (`wrap`: the bench's timers)
        if let p = puff { scene.addAnimals(wrap?(p) ?? p) }
        if let a = angels { scene.addAnimals(wrap?(a) ?? a) }
        if let t = tetra { scene.addAnimals(wrap?(t) ?? t) }
        let cast = AquariumCast(tetras: tetra, angelfish: angels, puffer: puff, society: society, scale: scale)
        // look development and the bench: AQ_CAST_OFF=pleco,gourami leaves those out; AQ_CAST_ON=... adds them
        let env = ProcessInfo.processInfo.environment
        let off = Set((env["AQ_CAST_OFF"] ?? "").split(separator: ",").map(String.init))
        let on = Set((env["AQ_CAST_ON"] ?? "").split(separator: ",").map(String.init))
        let plecoOn = !off.contains("pleco") && (on.contains("pleco") || (pleco ?? plecoInDefaultCast))
        let gouramiOn = !off.contains("gourami") && (on.contains("gourami") || (gourami ?? gouramiInDefaultCast))
        if plecoOn, let pl = AquariumPleco(scene: scene, scale: scale, seed: "fish.pleco" + salt) {
            pl.society = society
            scene.addAnimals(wrap?(pl) ?? pl)
            cast.pleco = pl
        }
        if gouramiOn,
           let gp = AquariumGouramiPair(scene: scene, species: FishSpecies.pearlGourami.scaled(by: gouramiScale), methods: [.mesh],
                                        count: 2, label: "fish.gourami" + salt) {
            gp.society = society
            scene.addAnimals(wrap?(gp) ?? gp)
            cast.gouramis = gp
        }
        // round 4 (species stream): the community schools
        if let list = AquariumCommunity.fromEnvironment() ?? community ?? defaultCommunity {
            cast.community = AquariumCommunity.install(list, in: scene, society: society, scale: scale, salt: salt, wrap: wrap)
        }
        return cast
    }

    /// All the fish positions (true cm), for framing.
    public var positions: [SIMD3<Float>] { (tetras?.positions ?? []) + (angelfish?.positions ?? []) + (puffer?.positions ?? []) + community.flatMap { $0.positions } }
}
