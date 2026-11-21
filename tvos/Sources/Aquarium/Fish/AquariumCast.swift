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
    /// Round 4 (species stream, folded into the community at integration): the schools built from `speciesBuilders`.
    public var community: [AquariumFishSchool] { extras.values.compactMap { $0 as? AquariumFishSchool }.sorted { $0.species.id < $1.species.id } }

    /// The build per species (round 2): the generated mesh everywhere. The tetra and the angelfish with the
    /// mesh's own maps (C: the tetra's decimated mesh, re-baked, looked cleaner than the photo re-projected
    /// onto it, D, which smears the photo's fins into the belly), the puffer with its photo skin (D).
    public static var defaultMethods: (tetra: FishMethod, angelfish: FishMethod, puffer: PufferBuild) = (.mesh, .mesh, .meshPhoto)
    /// Round 4 (Justin 2026-11-12): "make the fish smaller (1.3?) and have more and more variety". Was 1.8 (round 3)
    /// and 1.5 (round 2). The bottom crew follows it too (AquariumBottomCrew.install's default).
    public static let defaultScale: Float = 1.3
    /// Round 3 additions in the default cast (see Fish/README.md, "Round 3", for the verdicts).
    public static var plecoInDefaultCast = true
    public static var gouramiInDefaultCast = true
    /// The gouramis' size relative to life (round 3 1.4 while the rest was 1.8x; round 4 with the cast).
    public static var gouramiScale: Float = 1.3
    /// Round 4: back-of-tank traffic (AquariumCommunity.swift). The community the app installs; nil installs
    /// everyone in view, the round 3 way. `AQ_COMMUNITY=everyone` (look development) does the same.
    public static var defaultCommunity: AquariumCommunity? = .standard
    /// Round 4: builders for species added later (the `species` worker's new fish, keyed like the community's
    /// members). Each gets the scene, the cast scale, a seed label and the member's count, and returns its
    /// component (an AquariumVisitorGroup takes part in the traffic; anything else just lives in view).
    public static var speciesBuilders: [String: (_ scene: AquariumScene, _ scale: Float, _ label: String, _ count: Int) -> AquariumAnimals?] =
        AquariumCommunity.schoolBuilders()
    /// Round 4: the population manager (nil without a community) and the extra species built from `speciesBuilders`.
    public internal(set) var population: AquariumPopulation?
    public internal(set) var extras: [String: AquariumAnimals] = [:]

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
                               tetraCount: Int? = nil, tetraMethod: FishMethod? = nil, angelfishMethod: FishMethod? = nil,
                               pufferBuild: PufferBuild? = nil, pleco: Bool? = nil, gourami: Bool? = nil,
                               community: AquariumCommunity? = defaultCommunity,
                               wrap: ((AquariumAnimals) -> AquariumAnimals)? = nil) -> AquariumCast? {
        let salt = seed == 0 ? "" : ".\(seed)"
        let society = FishSociety()
        // round 4 (species stream): what the eyes look at (the net, falling sleeves, disturbances, other fish), refreshed first each frame
        scene.addAnimals(FishLookField(scene: scene, society: society))
        // round 4: feeding time (AquariumFood), before the fish so they see this frame's food
        let food = AquariumFood(scene: scene, label: "fish.food" + salt)
        scene.addAnimals(food)
        society.food = food
        let envC = ProcessInfo.processInfo.environment["AQ_COMMUNITY"]
        // (a named community by AQ_COMMUNITY=name for look development; the lean preset builds each member's countLean)
        let lean = scene.baseQuality.appleTVPreset
        let community: AquariumCommunity? = envC == "everyone" ? nil : (envC.flatMap { AquariumCommunity.named[$0] } ?? community)?.lean(lean)
        // counts: the community's when there is one (a member missing from it is not built), else round 3's
        func count(_ sp: String, _ fallback: Int) -> Int { community.map { $0.member(sp)?.count ?? 0 } ?? fallback }
        let tetraCount = tetraCount ?? count("tetra", 30)
        let angelCount = count("angelfish", 2), pufferCount = count("puffer", 1)
        let tetra = tetraCount > 0
            ? AquariumFishSchool(scene: scene, species: FishSpecies.cardinalTetra.scaled(by: scale),
                                 methods: [tetraMethod ?? defaultMethods.tetra], count: tetraCount,
                                 center: SIMD3(0, 34, -24), label: "fish.tetra" + salt)
            : nil
        let angels = angelCount > 0
            ? AquariumAngelfishPair(scene: scene, species: FishSpecies.angelfish.scaled(by: scale),
                                    methods: [angelfishMethod ?? defaultMethods.angelfish], count: angelCount,
                                    label: "fish.angelfish" + salt)
            : nil
        let puff = pufferCount > 0
            ? AquariumPuffer(scene: scene, methods: [pufferBuild ?? defaultMethods.puffer], count: pufferCount,
                             spec: PufferSpec().scaled(by: scale),
                             start: SIMD3(32, 36, -10), label: "fish.puffer" + salt)   // across the tank from the pair
            : nil
        // (round 4: a community may have none of these three; the cast is nil only if nothing at all was built, below)
        tetra?.society = society
        if lean { tetra?.mirrored = false }   // round 4: the big school stays out of the mirror passes on the lean preset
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
        let plecoOn = !off.contains("pleco") && (on.contains("pleco") || (pleco ?? (plecoInDefaultCast && count("pleco", 1) > 0)))
        let gouramiOn = !off.contains("gourami") && (on.contains("gourami") || (gourami ?? (gouramiInDefaultCast && count("gourami", 2) > 0)))
        if plecoOn, let pl = AquariumPleco(scene: scene, scale: scale, seed: "fish.pleco" + salt) {
            pl.society = society
            scene.addAnimals(wrap?(pl) ?? pl)
            cast.pleco = pl
        }
        if gouramiOn,
           let gp = AquariumGouramiPair(scene: scene, species: FishSpecies.pearlGourami.scaled(by: gouramiScale), methods: [.mesh],
                                        count: max(1, count("gourami", 2)), label: "fish.gourami" + salt) {
            gp.society = society
            scene.addAnimals(wrap?(gp) ?? gp)
            cast.gouramis = gp
        }
        // round 4: species registered later (AquariumCast.speciesBuilders), in the community's order
        for m in community?.members ?? [] where m.count > 0 && !off.contains(m.species) {
            guard let b = speciesBuilders[m.species], let c = b(scene, scale, "fish.\(m.species)" + salt, m.count) else { continue }
            if let s = c as? AquariumFishSchool { s.society = society; if lean { s.mirrored = false } }   // (lean: out of the mirrors)
            if let fs = c as? FishSocial, !(c is AquariumFishSchool) { fs.society = society }
            if let cr = c as? AquariumCritterSocial { cr.critterSociety = society }   // round 4 (critters)
            if let sm = c as? FishSocietyMember { sm.society = society }   // (species pass 3: lionfish, archerfish, betta)
            scene.addAnimals(wrap?(c) ?? c)
            cast.extras[m.species] = c
        }
        if tetra == nil && angels == nil && puff == nil && cast.gouramis == nil && cast.extras.isEmpty { return nil }
        // look development (brightfish-2): AQ_LINEUP_ANGEL / AQ_LINEUP_RAM = "x,y,z;x,y,z" pins those fish side-on
        // there (true cm), to judge their skins in a still frame
        func pts(_ k: String) -> [SIMD3<Float>]? {
            guard let s = env[k] else { return nil }
            let p = s.split(separator: ";").compactMap { q -> SIMD3<Float>? in
                let c = q.split(separator: ",").compactMap { Float($0) }
                return c.count == 3 ? SIMD3(c[0], c[1], c[2]) : nil
            }
            return p.isEmpty ? nil : p
        }
        // (silverdollar round 3) Bright Water: the angelfish pair stays in front of the stem curtain at the back (layout D's
        // rotala and ludwigia from z -47; leaves reach a few cm forward), so stems never cross an angel's body
        if community?.name == "brightwater" { angels?.backLimit = -38 }
        if let p = pts("AQ_LINEUP_ANGEL") { angels?.lineup = p }
        if let p = pts("AQ_LINEUP_RAM"), let r = cast.extras["ram"] as? AquariumFishSchool { r.lineup = p }
        // (silverdollar) AQ_LINEUP_SILVER pins silver dollars (the odd ones face left: both flanks in one still),
        // AQ_LINEUP_GOURAMI the pearl gouramis beside them
        if let p = pts("AQ_LINEUP_SILVER"), let r = cast.extras["silverdollar"] as? AquariumFishSchool {
            r.lineupGait = .scull; r.lineupFlipOdd = true; r.lineup = p
        }
        if let p = pts("AQ_LINEUP_GOURAMI") { cast.gouramis?.lineup = p }
        // round 4: the population manager last, so it sees every fish after its own update this frame
        if let community {
            let pop = AquariumPopulation(scene: scene, community: community, label: "fish.population" + salt)
            func join(_ g: AquariumVisitorGroup?, _ sp: String) {
                guard let g, let m = community.member(sp), m.role != .resident, m.role != .host, m.inView.lowerBound < m.count else { return }
                pop.add(g, as: m)
            }
            join(tetra, "tetra"); join(angels, "angelfish"); join(puff, "puffer"); join(cast.gouramis, "gourami")
            // integration: in the community's order, not the dictionary's (Swift randomises dictionary order per
            // process: the population differed run to run, a determinism break)
            for m in community.members { if let c = cast.extras[m.species] { join(c as? AquariumVisitorGroup, m.species) } }
            scene.addAnimals(pop)
            cast.population = pop
        }
        return cast
    }

    /// All the fish positions (true cm), for framing.
    public var positions: [SIMD3<Float>] { (tetras?.positions ?? []) + (angelfish?.positions ?? []) + (puffer?.positions ?? []) + community.flatMap { $0.positions } }
}
