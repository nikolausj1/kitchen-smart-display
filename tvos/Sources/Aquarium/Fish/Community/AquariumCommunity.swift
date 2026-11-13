import Foundation
import simd

// Round 4: the community species, and named communities that look good together.
//
// Every round 4 species is built the way the cardinal tetra is: FishTemplate (method C, the generated mesh; the cheaper
// `mesh.tv` level under `Quality.fishLOD` 1) inside an AquariumFishSchool, with its own FishSpecies numbers (gait, school
// shape, depth band, darts, eye). `install` adds the round 4 members of a list to the scene; the list may name the older
// species too (tetra, angelfish, gourami, puffer, pleco, cory), which stay the cast's own (AquariumCast.install).
//
//   AQ_COMMUNITY=amazon          one of `presets` (any build: the cast reads it)
//   AQ_SPECIES=rummynose:14,ram:2   an ad hoc list

public enum AquariumCommunity {
    /// Named species lists with counts (all species, old and new), for the cast and integration to choose from.
    public static let presets: [String: [(String, Int)]] = [
        // South American soft water: the two red tetras school at different heights, the discus glide above
        "amazon": [("tetra", 25), ("rummynose", 14), ("hatchet", 8), ("discus", 3), ("angelfish", 2), ("pleco", 1), ("cory", 6)],
        // South-east Asian stream: copper harlequins mid water, danios racing at the top, loaches on the sand
        "asian": [("harlequin", 14), ("zebradanio", 8), ("clownloach", 3), ("kuhli", 4), ("gourami", 2), ("pleco", 1)],
        // A lively barb tank: no long-finned fish (barbs nip them)
        "barbs": [("tigerbarb", 7), ("zebradanio", 8), ("clownloach", 3), ("pleco", 1), ("cory", 6)],
        // The gentle planted community: small schools, a pair of rams on the sand, the angelfish over them
        "gentle": [("tetra", 20), ("harlequin", 12), ("ram", 2), ("hatchet", 7), ("angelfish", 2), ("pleco", 1), ("cory", 6)],
        // Saltwater (the reef layouts only): the hosting clownfish pair and the blue tang sweeping past
        "reef": [("clownfish", 2), ("bluetang", 1), ("mandarin", 1)],
        // a bigger reef: the lionfish (it would eat clownfish), the tang and a mandarin pair on the rock
        "reefbig": [("lionfish", 1), ("bluetang", 1), ("mandarin", 2)],
        // Brackish-feeling surface show: the archerfish shooting at bugs over the water, hatchetfish beside them
        "archers": [("archerfish", 3), ("hatchet", 7), ("tetra", 18), ("pleco", 1), ("cory", 6)],
        // Everything peaceful at once (the show reel; busier than a real tank of this size would be)
        "showcase": [("tetra", 18), ("rummynose", 12), ("harlequin", 10), ("ram", 2), ("clownloach", 3), ("discus", 2),
                     ("gourami", 2), ("pleco", 1)],
    ]

    /// The clownfish pair of the last install (look development framing).
    public static var clownfish: AquariumClownfishPair?
    public static var lionfish: AquariumLionfish?
    public static var archerfish: AquariumArcherfish?
    /// The round 4 species ids this installer builds.
    public static let speciesIDs = ["rummynose", "harlequin", "tigerbarb", "zebradanio", "discus", "ram", "clownloach", "hatchet", "kuhli", "bluetang", "mandarin"]

    /// The list asked for by the environment (AQ_SPECIES wins over AQ_COMMUNITY), else nil.
    public static func fromEnvironment() -> [(String, Int)]? {
        let env = ProcessInfo.processInfo.environment
        if let s = env["AQ_SPECIES"], !s.isEmpty {
            return s.split(separator: ",").compactMap { p in
                let kv = p.split(separator: ":")
                guard let id = kv.first else { return nil }
                return (String(id), kv.count > 1 ? Int(kv[1]) ?? 6 : 6)
            }
        }
        if let n = env["AQ_COMMUNITY"], let p = presets[n] { return p }
        return nil
    }

    /// Where a species' school starts (true cm): the middle of its band, spread across the tank so schools do not
    /// begin on top of each other.
    static func start(for sp: FishSpecies, index: Int) -> SIMD3<Float> {
        let xs: [Float] = [-38, 30, -10, 45, -50, 12, 0]
        let y = (sp.depthBand.lowerBound + sp.depthBand.upperBound) / 2
        return SIMD3(xs[index % xs.count], max(8, y), index % 2 == 0 ? -26 : -18)
    }

    /// Build and add the round 4 members of `list` (others are skipped), all at `scale` times life size, sharing the
    /// cast's society. Returns the schools in the order added.
    @discardableResult
    public static func install(_ list: [(String, Int)], in scene: AquariumScene, society: FishSociety, scale: Float,
                               salt: String = "", wrap: ((AquariumAnimals) -> AquariumAnimals)? = nil) -> [AquariumFishSchool] {
        var out: [AquariumFishSchool] = []
        var k = 0
        if list.contains(where: { $0.0 == "lionfish" && $0.1 > 0 }), let lf = AquariumLionfish(scene: scene, scale: scale, label: "fish.lionfish" + salt) {
            lf.society = society
            scene.addAnimals(wrap?(lf) ?? lf)
            lionfish = lf
        }
        if let n = list.first(where: { $0.0 == "archerfish" })?.1, n > 0,
           let af = AquariumArcherfish(scene: scene, scale: scale, count: n, label: "fish.archerfish" + salt) {
            if let t = ProcessInfo.processInfo.environment["AQ_ARCHER_SHOT"].flatMap({ Float($0) }) { af.forcedShot = t }
            af.society = society
            scene.addAnimals(wrap?(af) ?? af)
            archerfish = af
        }
        // the clownfish are a hosting pair with their own brain (Clownfish/AquariumClownfishPair.swift)
        if list.contains(where: { $0.0 == "clownfish" && $0.1 > 0 }), let cp = AquariumClownfishPair(scene: scene, species: FishSpecies.clownfish.scaled(by: scale),
                                                                                              label: "fish.clownfish" + salt) {
            cp.society = society
            scene.addAnimals(wrap?(cp) ?? cp)
            clownfish = cp
        }
        for (id, n) in list where speciesIDs.contains(id) && n > 0 {
            guard let sp0 = FishSpecies.named(id) else { continue }
            let sp = sp0.scaled(by: scale)
            guard let s = AquariumFishSchool(scene: scene, species: sp, methods: [.mesh], count: n,
                                             center: start(for: sp, index: k), label: "fish.\(id)" + salt) else { continue }
            s.society = society
            scene.addAnimals(wrap?(s) ?? s)
            out.append(s)
            k += 1
        }
        return out
    }
}
