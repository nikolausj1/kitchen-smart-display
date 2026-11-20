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
    public static let keys: Set<String> = ["seahorse", "gardeneel", "mantis", "axolotl", "arowana", "stingray"]   // overnight: the hero fish (Fish/Arowana, Fish/Stingray)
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
    /// The sand the critters took at the last install (the seagrass clumps, the eel colony, the mantis burrow), true cm
    /// discs in x/z: for the layout and the album to keep clear of (or not: the eels duck round the album).
    public static var sandClaims: [(centre: SIMD2<Float>, radius: Float)] { critterClaims }
    public var seahorses: AquariumSeahorse? { animals["seahorse"] as? AquariumSeahorse }

    /// Build every critter the community (plus `extra`) asks for and add it to the scene.
    @discardableResult
    public static func install(in scene: AquariumScene, scale: Float = AquariumCast.defaultScale, community: AquariumTankCommunity?,
                               society: FishSociety?, skip: Set<String> = [], wrap: ((AquariumAnimals) -> AquariumAnimals)? = nil) -> AquariumCritters {
        let c = AquariumCritters()
        critterClaims = []
        // cost measurement: AQ_CRITTERS_OFF=1 builds none of them
        if ProcessInfo.processInfo.environment["AQ_CRITTERS_OFF"] != nil { return c }
        // the reef's open-sand patch is the eels' (the seagrass keeps off it, beside it)
        let patch = critterOpenSandPatch(scene)
        if let p = patch { critterClaims.append((SIMD2(p.center.x, p.center.z), p.radius)) }
        var want = [String: Int]()
        for m in community?.members ?? [] where keys.contains(m.species) { want[m.species, default: 0] += m.count }
        for (k, n) in extra { want[k] = n }
        let order = ["seahorse", "gardeneel", "mantis", "axolotl"]
        for k in want.keys.sorted(by: { (order.firstIndex(of: $0) ?? 9) < (order.firstIndex(of: $1) ?? 9) }) {
            if (ProcessInfo.processInfo.environment["AQ_CRITTERS_SKIP"] ?? "").split(separator: ",").contains(Substring(k)) { continue }
            guard !skip.contains(k), let n = want[k], n > 0, let a = build(k, count: n, in: scene, scale: scale, society: society) else { continue }
            scene.addAnimals(wrap?(a) ?? a)
            c.animals[k] = a
        }
        // integration: the bed the critters took is read by the sleeve planner (AquariumSandClaims), so no album rests
        // on the eel colony, a seagrass clump or the mantis's burrow (a copy: the global list is reset by the next install)
        if !critterClaims.isEmpty { scene.addAnimals(AquariumCritterSandClaims(critterClaims)) }
        return c
    }

    /// Puts a builder for every key into `AquariumCast.speciesBuilders` (a community line with one of these keys then
    /// builds it through the cast; the stage's own install skips what the cast built). Idempotent.
    public static func register() {
        for key in keys where AquariumCast.speciesBuilders[key] == nil {
            AquariumCast.speciesBuilders[key] = { scene, scale, label, count in
                // a stable seed from the label (no hashValue: it changes per run)
                let seed = label.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }
                return build(key, count: count, in: scene, scale: scale, society: nil, seed: seed % 100_000)
            }
        }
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
            let grass = AquariumSeagrass(world: world, spots: spots, count: 6, random: scene.random.fork("seagrass.\(seed)"), scale: k, medium: scene.medium)   // medium: plants worker, round 4c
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
            guard let m = AquariumMantisShrimp(scene: scene, scale: scale * 1.25, seed: seed &+ 97, world: world) else { return nil }
            for n in m.warmupNodes { scene.registerWarmup(n) }
            critterClaims.append((SIMD2(m.burrow.x, m.burrow.z), 12))
            return m
        case "axolotl":
            guard let a = AquariumAxolotl(scene: scene, scale: scale, seed: seed &+ 113, world: world) else { return nil }
            scene.registerWarmup(a.node)
            return a
        case "arowana":
            guard let a = AquariumArowana(scene: scene, scale: scale, seed: seed &+ 131, world: world) else { return nil }
            scene.registerWarmup(a.node)
            return a
        case "stingray":
            guard let a = AquariumStingray(scene: scene, scale: scale, seed: seed &+ 137, world: world) else { return nil }
            scene.registerWarmup(a.node)
            return a
        default:
            return nil
        }
    }

    /// Seagrass clumps: open sand in view, clear of stone (up the blades' height too), anemones, plants, the other
    /// critters and the album's open-sand spot; spread across the tank, toward the ends first.
    static func seagrassSpots(world: CritterWorld, scene: AquariumScene) -> [SIMD3<Float>] {
        let keep = scene.plantBed?.reef?.keepOut ?? []
        let stems = scene.stemObstacles
        let patch = critterOpenSandPatch(scene)
        var cands: [(SIMD3<Float>, Float)] = []
        var x: Float = -64
        while x <= 64 {
            var z: Float = -30
            while z <= -6 {
                let y = world.sand(x, z)
                let ok = [3, 9, 18, 28].allSatisfy { world.sdf(SIMD3(x, y + $0, z)) > 4.5 }
                    && !keep.contains(where: { simd_length(SIMD2($0.centre.x - x, $0.centre.z - z)) < $0.radius + 5 })
                    && !stems.contains(where: { simd_length(SIMD2($0.base.x - x, $0.base.z - z)) < $0.radius + 5 })
                    && !critterClaimed(x, z, margin: 8) && abs(x) > 12 && ![6, 12, 18].contains(where: { world.occluded(SIMD3(x, y + $0, z)) })
                // beside the eels' patch when the reef has one (the seahorses next to the colony)
                let nearPatch: Float = patch.map { p in max(0, 30 - simd_length(SIMD2(p.center.x - x, p.center.z - z))) } ?? 0
                if ok { cands.append((SIMD3(x, y, z), abs(x) * 0.6 - abs(z + 14) * 0.8 + nearPatch * 2)) }
                z += 2
            }
            x += 3
        }
        cands.sort { $0.1 > $1.1 }
        var out = [SIMD3<Float>]()
        for (p, _) in cands {
            if out.contains(where: { simd_length(SIMD2($0.x - p.x, $0.z - p.z)) < 30 }) { continue }
            out.append(p)
            if out.count == 3 { break }
        }
        if ProcessInfo.processInfo.environment["AQ_SEAHORSE_LOG"] != nil { print("seagrass: \(cands.count) candidates, clumps at \(out.map { SIMD2($0.x, $0.z) })") }
        return out
    }
}

/// Critters that read the fish (eyes, threats): the cast hands them its society when it builds them by key.
public protocol AquariumCritterSocial: AnyObject {
    var critterSociety: FishSociety? { get set }
}

/// What the render tool's `--zoom <key>N,scale` follows.
public protocol AquariumCritterFollow: AnyObject {
    func followPoint(_ index: Int) -> SIMD3<Float>
}

extension AquariumSeahorse: AquariumCritterSocial {
    public var critterSociety: FishSociety? { get { world.society } set { world.society = newValue } }
}
extension AquariumGardenEels: AquariumCritterSocial {
    public var critterSociety: FishSociety? { get { world.society } set { world.society = newValue } }
}
extension AquariumMantisShrimp: AquariumCritterSocial {
    public var critterSociety: FishSociety? { get { world.society } set { world.society = newValue } }
}


/// The critters' claimed bed for the sleeve planner (integration; `AquariumSandClaims`).
final class AquariumCritterSandClaims: AquariumAnimals, AquariumSandClaims {
    let node = SCNNode()
    let sandClaimDiscs: [(center: SIMD3<Float>, radius: Float)]
    init(_ claims: [(centre: SIMD2<Float>, radius: Float)]) { sandClaimDiscs = claims.map { (SIMD3($0.centre.x, 0, $0.centre.y), $0.radius) } }
    func update(context: AquariumContext) {}
}
