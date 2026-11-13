import Foundation
import SceneKit
import simd

// Round 4 (critters): the animals the owner picked from the list of ideas, each built by its string key (the preset
// communities' identifiers): `seahorse` (marine, 2 or 3, with their seagrass), `gardeneel` (marine, a colony of 6 to
// 10), `mantis` (marine, 1), `axolotl` (freshwater, 1 or 2). One installer until the fish worker's
// `AquariumCast.speciesBuilders` / `AquariumCommunity` roster takes over (register `AquariumCritters.build` there):
//
//   let critters = AquariumCritters.install(in: aq, scale: 1.8, community: cfg.community, society: cast?.society)
//   // or one species by key:
//   AquariumCritters.build("seahorse", count: 3, in: aq, scale: 1.8, society: society)
//
// `AQ_CRITTERS=seahorse:3,gardeneel:8` (environment) adds species to whatever the community asks for (look
// development, the render tool's `--critters`).

public final class AquariumCritters {
    /// The keys this installer builds.
    public static let keys: Set<String> = ["seahorse", "gardeneel", "mantis", "axolotl"]
    /// Look development: species and counts added to every install (`AQ_CRITTERS`, the render tool's `--critters`).
    public static var extra: [String: Int] = {
        var out = [String: Int]()
        for p in (ProcessInfo.processInfo.environment["AQ_CRITTERS"] ?? "").split(separator: ",") {
            let kv = p.split(separator: ":")
            out[String(kv[0])] = kv.count > 1 ? Int(kv[1]) ?? 1 : 1
        }
        return out
    }()

    public private(set) var animals: [String: AquariumAnimals] = [:]
    public var seahorses: AquariumSeahorse? { animals["seahorse"] as? AquariumSeahorse }

    /// Build every critter the community (plus `extra`) asks for and add it to the scene.
    @discardableResult
    public static func install(in scene: AquariumScene, scale: Float = AquariumCast.defaultScale, community: AquariumTankCommunity?,
                               society: FishSociety?, wrap: ((AquariumAnimals) -> AquariumAnimals)? = nil) -> AquariumCritters {
        let c = AquariumCritters()
        critterClaims = []
        var want = [String: Int]()
        for m in community?.members ?? [] where keys.contains(m.species) { want[m.species, default: 0] += m.count }
        for (k, n) in extra { want[k] = n }
        let order = ["seahorse", "gardeneel", "mantis", "axolotl"]
        for k in want.keys.sorted(by: { (order.firstIndex(of: $0) ?? 9) < (order.firstIndex(of: $1) ?? 9) }) {
            guard let n = want[k], n > 0, let a = build(k, count: n, in: scene, scale: scale, society: society) else { continue }
            scene.addAnimals(wrap?(a) ?? a)
            c.animals[k] = a
        }
        return c
    }

    /// One species by its key (not added to the scene). nil: unknown key, or nothing to build it with.
    public static func build(_ key: String, count: Int, in scene: AquariumScene, scale: Float = AquariumCast.defaultScale,
                             society: FishSociety?, seed: UInt64 = 0) -> AquariumAnimals? {
        let world = CritterWorld(scene: scene)
        world.society = society
        let k = scale / 1.8
        switch key {
        case "seahorse":
            let spots = seagrassSpots(world: world, scene: scene)
            guard !spots.isEmpty else { print("Aquarium: seahorse: no room for seagrass"); return nil }
            let grass = AquariumSeagrass(world: world, spots: spots, count: 6, random: scene.random.fork("seagrass.\(seed)"), scale: k)
            guard let s = AquariumSeahorse(scene: scene, scale: scale, count: max(1, min(4, count)), seed: seed &+ 71, grass: grass, world: world) else { return nil }
            s.node.addChildNode(grass.node)
            for p in spots { critterClaims.append((SIMD2(p.x, p.z), 7)) }
            if let w = s.warmupNode { scene.registerWarmup(w) }
            scene.registerWarmup(grass.node)
            return s
        case "gardeneel":
            guard let e = AquariumGardenEels(scene: scene, scale: scale, count: max(3, min(12, count)), seed: seed &+ 83, world: world) else { return nil }
            scene.registerWarmup(e.node)
            critterClaims.append((SIMD2(e.colonyCentre.x, e.colonyCentre.z), e.colonyRadius + 2))
            return e
        case "mantis":
            guard let m = AquariumMantisShrimp(scene: scene, scale: scale, seed: seed &+ 97, world: world) else { return nil }
            for n in m.warmupNodes { scene.registerWarmup(n) }
            critterClaims.append((SIMD2(m.burrow.x, m.burrow.z), 12))
            return m
        default:
            return nil
        }
    }

    /// Seagrass clumps: open sand in view, clear of stone, anemones and the album's open-sand spot.
    static func seagrassSpots(world: CritterWorld, scene: AquariumScene) -> [SIMD3<Float>] {
        let prefs: [SIMD2<Float>] = [SIMD2(-58, -15), SIMD2(60, -13), SIMD2(-30, -15), SIMD2(-27, -18), SIMD2(57, -18), SIMD2(64, -22),
                                     SIMD2(-62, -26), SIMD2(-34, -14)]
        let keep = scene.plantBed?.reef?.keepOut ?? []
        var out = [SIMD3<Float>]()
        for p in prefs {
            let y = world.sand(p.x, p.y)
            let q = SIMD3(p.x, y + 6, p.y)
            if world.sdf(q) < 4.5 { if ProcessInfo.processInfo.environment["AQ_SEAHORSE_LOG"] != nil { print("seagrass: \(p) too near stone") }; continue }
            if out.contains(where: { simd_length(SIMD2($0.x - p.x, $0.z - p.y)) < 25 }) { continue }
            if keep.contains(where: { simd_length(SIMD2($0.centre.x - p.x, $0.centre.z - p.y)) < $0.radius + 6 }) { continue }
            if critterClaimed(p.x, p.y, margin: 8) { continue }
            out.append(SIMD3(p.x, y, p.y))
            if out.count == 3 { break }
        }
        return out
    }
}

/// What the render tool's `--zoom <key>N,scale` follows.
public protocol AquariumCritterFollow: AnyObject {
    func followPoint(_ index: Int) -> SIMD3<Float>
}
