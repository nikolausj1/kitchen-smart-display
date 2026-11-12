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
    /// Round 3: the bristlenose pleco (on the glass, a stone or swimming between them) and the pearl gouramis.
    public var plecos: [FishBody] = []
    public var gouramis: [FishBody] = []
    /// Round 3: bodies other fish must never swim through, as capsules (the pleco on the glass: a tetra slipping
    /// between it and the glass was drawn over its belly).
    public var solids: [(a: SIMD3<Float>, b: SIMD3<Float>, r: Float)] = []
    public init() {}

    /// Put a fish of body radius `radius` that got inside a solid back out; its velocity into it is removed.
    func resolveSolids(_ p: inout SIMD3<Float>, _ v: inout SIMD3<Float>, radius: Float) {
        for s in solids {
            let ab = s.b - s.a
            let t = max(0, min(1, simd_dot(p - s.a, ab) / max(simd_dot(ab, ab), 1e-6)))
            let c = s.a + ab * t
            let d = p - c
            let l = simd_length(d)
            let need = s.r + radius
            guard l < need else { continue }
            let n = l > 1e-4 ? d / l : SIMD3<Float>(0, 0, -1)
            p = c + n * need
            let vn = simd_dot(v, n)
            if vn < 0 { v -= n * vn }
        }
    }

    /// The big fish others give room to.
    var big: [FishBody] { angelfish + puffers + plecos + gouramis }

    /// Round 3: territories. At 1.8x two 23 cm angelfish and a 36 cm puffer placed at random in a 144 x 81 cm
    /// picture overlap on screen about 45 percent of the time, so the big fish split the picture: the pair owns
    /// one half (and the upper water), the puffer the other (and the lower water). The halves swap every few
    /// minutes (the puffer goes along the bottom while the pair cross above it). A pure function of scene time.
    public static func angelSide(at t: Double) -> Float {
        let period = 330.0
        return sin(2 * Double.pi * (t / period) + 0.7) >= 0 ? -1 : 1
    }
    /// How far a point is into the pair's half of the picture (cm, negative: in the puffer's half).
    public static func intoAngelHalf(_ x: Float, at t: Double) -> Float { x * angelSide(at: t) }

    /// Where a point lands on the TV, in centimetres of front glass (x right, y up from the middle): the fixed
    /// camera 350 cm back on the centre line, depth seen compressed to 0.75 (AquariumScene). Two fish whose
    /// screen discs overlap read as one blob however far apart they are in depth, so the big fish keep their
    /// room in this plane as well as in the tank.
    public static func screen(_ p: SIMD3<Float>) -> SIMD2<Float> {
        let k = 350 / (350 - p.z * 0.75)
        return SIMD2(p.x * k, (p.y - 40.5) * k)
    }

    /// Round 3, the give-way rule: where `a` should head to clear `b`'s screen disc, or nil when the two discs
    /// (`ra`, `rb` true cm, plus `margin`) are apart. The way out is along the screen line between them, turned
    /// toward `prefer` (+1 up, -1 down, 0 either) and away from the side walls; the point is in true cm at a's depth.
    public static func giveWay(_ a: SIMD3<Float>, _ ra: Float, from b: SIMD3<Float>, _ rb: Float, margin: Float,
                               prefer: Float, halfWidth: Float) -> SIMD3<Float>? {
        let d = screen(a) - screen(b)
        let R = ra + rb + margin
        let l = simd_length(d)
        guard l < R else { return nil }
        var dir = l > 1e-3 ? d / l : SIMD2<Float>(a.x >= b.x ? 1 : -1, 0)
        dir.y += prefer * 0.6
        if abs(a.x) > halfWidth - 1.5 * ra && dir.x * a.x > 0 { dir.x = -dir.x * 0.5 }
        dir = simd_normalize(dir + SIMD2(1e-4, 0))
        let k = (350 - a.z * 0.75) / 350
        let gap = (R - l + 4) * k
        return a + SIMD3(dir.x, dir.y, 0) * gap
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
