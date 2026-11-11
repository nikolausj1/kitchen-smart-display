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
}

extension AquariumScene {
    /// Bend the leaves round a fish (`AquariumPlantPusher`): the plants read the list at their next update.
    func pushPlants(at p: SIMD3<Float>, radius: Float, velocity: SIMD3<Float>) {
        plantPushers.append(AquariumPlantPusher(position: p, radius: radius, velocity: velocity))
    }
}
