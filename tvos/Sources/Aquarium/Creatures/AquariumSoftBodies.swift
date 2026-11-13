import Foundation
import SceneKit
import simd

// The soft-bodied animals (round 4, `softbody`): the octopus and the jellyfish, built by string key so the community
// roster can add them (see Creatures/README.md, "Soft bodies"):
//
//   AquariumSoftBodies.build("octopus", count: 1, in: scene, seed: 0)      // -> AquariumAnimals?, already added
//   AquariumSoftBodies.build("moon_jelly", count: 12, in: scene, seed: 0)
//
// Look development: `AQ_SOFT=octopus,moon_jelly:12,sea_nettle:3` in the environment, or the render tool's
// `--soft octopus,moon_jelly:12`.

public enum AquariumSoftBodies {
    /// Level of detail for the soft bodies' meshes: 1 full (default), 0 the cheaper level (about half the
    /// triangles: fewer bell segments and fringe tentacles, fewer sides round the octopus's arms). Set before building;
    /// `AQ_SOFT_LOD=0` in the environment.
    public static var detail: Float = Float(ProcessInfo.processInfo.environment["AQ_SOFT_LOD"] ?? "") ?? 1
    static var full: Bool { detail >= 0.5 }
    /// Keys the builders know, with each one's default count.
    public static let defaults: [String: Int] = ["octopus": 1, "moon_jelly": 12, "sea_nettle": 3, "nudibranch": 3, "cuttlefish": 1]

    /// Builders by key (the community's species key). Each builds, adds to the scene (`addAnimals`) and returns the
    /// component, or nil for an unknown key.
    public static let builders: [String: (AquariumScene, Int, UInt64) -> AquariumAnimals?] = [
        "octopus": { scene, _, seed in
            let o = AquariumOctopus(scene: scene, seed: 91 &+ seed)
            scene.addAnimals(o)
            return o
        },
        "moon_jelly": { scene, n, seed in
            let j = AquariumJellies(scene: scene, count: n, kind: .moon, seed: 71 &+ seed)
            scene.addAnimals(j)
            j.excludeFromLights()
            return j
        },
        "cuttlefish": { scene, _, seed in
            let c = AquariumCuttlefish(scene: scene, seed: 101 &+ seed)
            scene.addAnimals(c)
            return c
        },
        "nudibranch": { scene, n, seed in
            let s = AquariumNudibranchs(scene: scene, count: n, seed: 97 &+ seed)
            scene.addAnimals(s)
            return s
        },
        "sea_nettle": { scene, n, seed in
            let j = AquariumJellies(scene: scene, count: n, kind: .nettle, seed: 83 &+ seed)
            scene.addAnimals(j)
            j.excludeFromLights()
            return j
        },
    ]

    @discardableResult
    public static func build(_ key: String, count: Int? = nil, in scene: AquariumScene, seed: UInt64 = 0) -> AquariumAnimals? {
        guard let b = builders[key] else { return nil }
        return b(scene, max(1, count ?? defaults[key] ?? 1), seed)
    }

    /// "octopus,moon_jelly:12" -> built components.
    @discardableResult
    public static func install(spec: String, in scene: AquariumScene, seed: UInt64 = 0) -> [AquariumAnimals] {
        var out = [AquariumAnimals]()
        for part in spec.split(separator: ",") {
            let kv = part.split(separator: ":")
            let key = String(kv[0])
            let n = kv.count > 1 ? Int(kv[1]) : nil
            if let a = build(key, count: n, in: scene, seed: seed) { out.append(a) } else { print("soft bodies: unknown \(key)") }
        }
        return out
    }

    /// The environment's `AQ_SOFT`, if set.
    public static var environmentSpec: String? { ProcessInfo.processInfo.environment["AQ_SOFT"] }
}
