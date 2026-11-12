import Foundation
import simd

// How the species see each other. Each fish component publishes its bodies here at the end of its
// update; the others read them when they think (so what they react to is at most one frame old; the
// coupling runs at the frame rate, like the fish and the sleeve already do).
//
// - Tetras part round the angelfish and the puffer (a personal space that grows in front of a moving
//   big fish and round an inflated puffer), and are put to flight by a fish coming at them fast, as when
//   an angelfish chases them off its patch.
// - The angelfish keep clear of the puffer and, when calm, now and then posture to each other or chase a
//   tetra that loiters in front of them.
// - The puffer watches and follows whatever moves (tetras, the angelfish).

public struct FishBody {
    public var position: SIMD3<Float>
    public var velocity: SIMD3<Float>
    public var forward: SIMD3<Float>
    /// Half the body length plus half its girth for a puffed puffer (cm).
    public var radius: Float
    /// 0 going about its business ... 1 coming at others (a chase, an inflated puffer).
    public var threat: Float
    public init(position: SIMD3<Float>, velocity: SIMD3<Float>, forward: SIMD3<Float>, radius: Float, threat: Float) {
        self.position = position; self.velocity = velocity; self.forward = forward; self.radius = radius; self.threat = threat
    }
}

public final class FishSociety {
    public var tetras: [FishBody] = []
    public var angelfish: [FishBody] = []
    public var puffers: [FishBody] = []
    public init() {}

    /// The big fish others give room to.
    var big: [FishBody] { angelfish + puffers }

    /// Where a point lands on the TV, in centimetres of front glass (x right, y up from the middle): the fixed
    /// camera 350 cm back on the centre line, depth seen compressed to 0.75 (AquariumScene). Two fish whose
    /// screen discs overlap read as one blob however far apart they are in depth, so the big fish keep their
    /// room in this plane as well as in the tank.
    public static func screen(_ p: SIMD3<Float>) -> SIMD2<Float> {
        let k = 350 / (350 - p.z * 0.75)
        return SIMD2(p.x * k, (p.y - 40.5) * k)
    }

    /// Screen-plane separation of two big fish, as a push for `a` (true cm in x and y, zero when their discs,
    /// `ra` and `rb` (true cm), plus `margin` do not touch).
    static func screenPush(_ a: SIMD3<Float>, _ ra: Float, from b: SIMD3<Float>, _ rb: Float, margin: Float) -> SIMD3<Float> {
        let d = screen(a) - screen(b)
        let R = ra + rb + margin
        let l = simd_length(d)
        guard l < R else { return .zero }
        let dir = l > 1e-3 ? d / l : SIMD2<Float>(a.x >= b.x ? 1 : -1, 0)
        let w = 1 - l / R
        return SIMD3(dir.x, dir.y, 0) * w
    }
}

extension AquariumScene {
    /// Bend the leaves round a fish (`AquariumPlantPusher`): the plants read the list at their next update.
    func pushPlants(at p: SIMD3<Float>, radius: Float, velocity: SIMD3<Float>) {
        plantPushers.append(AquariumPlantPusher(position: p, radius: radius, velocity: velocity))
    }
}
