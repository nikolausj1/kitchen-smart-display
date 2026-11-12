import Foundation
import SceneKit
import simd

public final class AquariumSnail: AquariumAnimals {
    public let node = SCNNode()
    public var position = SIMD3<Float>(0, 6, -1)
    public var playbackSource: ((Double) -> (progress: Float?, playing: Bool, rate: Float, song: Int))?
    public init(scene: AquariumScene, scale: Float, seed: UInt64) {}
    public func update(context: AquariumContext) {}
}
