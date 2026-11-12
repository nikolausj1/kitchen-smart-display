// MockRetiredSleeve: a stand-in for the real sleeve component's hauling face (AquariumSleeveHauling), for look
// development of the crayfish's haul before the sleeve worker's side is merged. A dusty dark square lies face down
// on the sand from each `appearAt` time; when held it trails behind the grip like a towed board (it scrapes along at
// the grip's distance, turning to follow), lifts its held edge a little; let go out of view, it is removed.
import Foundation
import SceneKit
import simd
import AppKit
import Aquarium

final class MockRetiredSleeve: AquariumAnimals, AquariumSleeveHauling {
    let node = SCNNode()
    let board: SCNNode
    weak var scene: AquariumScene?
    let side: Float
    let appearAt: [Double]
    var id = 0
    var pos = SIMD3<Float>.zero
    var yaw: Float = 0.3
    var held = false
    var gone = true
    var since: Double = 0
    var reach: Float = 0
    var lift: Float = 0
    var log: [String] = []

    init(scene: AquariumScene, appearAt: [Double], side: Float) {
        self.scene = scene; self.appearAt = appearAt.sorted(); self.side = side
        let box = SCNBox(width: CGFloat(side), height: 0.3, length: CGFloat(side), chamferRadius: 0.4)
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(calibratedRed: 0.24, green: 0.21, blue: 0.17, alpha: 1)
        m.roughness.contents = NSNumber(value: 0.9)
        scene.applyWater(to: m)
        box.materials = [m]
        board = SCNNode(geometry: box)
        node.addChildNode(board)
        node.isHidden = true
    }

    var retiredSleeve: AquariumRetiredSleeve? {
        guard !gone, !held else { return nil }
        return AquariumRetiredSleeve(id: id, position: pos, orientation: simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0)),
                                     side: side, buried: 0.1)
    }
    func beginHaul(id: Int) -> Bool {
        guard !gone, !held, id == self.id else { return false }
        held = true; reach = -1
        print("mock sleeve: beginHaul \(id)")
        return true
    }
    func haul(id: Int, grip: SIMD3<Float>, velocity: SIMD3<Float>) {
        guard held, id == self.id else { return }
        var off = pos - grip; off.y = 0
        if reach < 0 { reach = simd_length(off) }
        let l = simd_length(off)
        if l > reach {
            // towed: the board follows at the grip's distance, turning about the grip
            let dir = off / l
            let newPos = grip + dir * reach
            let a0 = atan2(-off.z, off.x)
            let moved = newPos - SIMD3(pos.x, grip.y, pos.z)
            pos.x = newPos.x; pos.z = newPos.z
            var off2 = pos - grip; off2.y = 0
            yaw += (atan2(-off2.z, off2.x) - a0) * 0.6
            _ = moved
        }
        lift = min(1, simd_length(velocity) / 4)
    }
    func endHaul(id: Int, outOfView: Bool) {
        guard id == self.id else { return }
        print("mock sleeve: endHaul \(id) outOfView=\(outOfView) at (\(pos.x), \(pos.z))")
        held = false
        if outOfView { gone = true; node.isHidden = true }
    }

    func update(context: AquariumContext) {
        let t = context.time
        if let a = appearAt.last(where: { $0 <= t }), a > since || (gone && a > since) {
            if a > since {
                since = a; id += 1; gone = false; held = false
                // where a sleeve that fell over would lie: the open sand in front, a little to one side
                pos = SIMD3(Float(id % 2 == 0 ? -14 : 10), 0, -21)
                yaw = Float(id) * 0.4
                node.isHidden = false
            }
        }
        guard !gone else { return }
        pos.y = context.sandHeight(pos.x, pos.z) + 0.2
        node.simdPosition = pos
        node.simdOrientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
        board.simdEulerAngles = SIMD3(0, 0, 0)
    }
}
