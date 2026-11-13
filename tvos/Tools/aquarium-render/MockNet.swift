// Round 4: MockNet, a stand-in for the net worker's net (look development of the fish's side of the contract,
// `--mock-net plan,t0`, repeatable; plan = none|nearMiss|wriggleFree|leapFromNet). It writes `AquariumScene.net`
// along a fixed path (down into the water at the left, a sweep to the right at mid height, up and out), draws a
// plain green hoop and bag, and logs and empties `AquariumScene.splashes` (AQ_NET_LOG=1 prints them).
import Foundation
import SceneKit
import simd
import AppKit
import Aquarium

final class MockNet: AquariumAnimals {
    let node = SCNNode()
    weak var scene: AquariumScene?
    let runs: [(plan: AquariumNetState.CatchPlan, t0: Double, mirror: Bool)]
    let hoop: SCNNode
    let half = SIMD2<Float>(15, 11)
    let depth: Float = 22
    var log: [String] = []

    init(scene: AquariumScene, runs: [(AquariumNetState.CatchPlan, Double, Bool)]) {
        self.scene = scene; self.runs = runs.map { (plan: $0.0, t0: $0.1, mirror: $0.2) }
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(calibratedRed: 0.10, green: 0.42, blue: 0.16, alpha: 1)
        m.roughness.contents = NSNumber(value: 0.6)
        let ring = SCNTorus(ringRadius: CGFloat(half.y), pipeRadius: 0.35)
        ring.materials = [m]
        let rn = SCNNode(geometry: ring)
        rn.simdScale = SIMD3(half.x / half.y, 1, 1)
        rn.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0))   // torus lies in x/z: stand it in x/y
        let bm = SCNMaterial()
        bm.lightingModel = .constant
        bm.diffuse.contents = NSColor(calibratedRed: 0.12, green: 0.35, blue: 0.15, alpha: 0.28)
        bm.isDoubleSided = true
        bm.writesToDepthBuffer = false
        let bag = SCNCone(topRadius: CGFloat(half.y), bottomRadius: CGFloat(half.y * 0.4), height: CGFloat(depth))
        bag.materials = [bm]
        let bn = SCNNode(geometry: bag)
        bn.simdScale = SIMD3(half.x / half.y, 1, 1)
        bn.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0))   // cone axis y -> -z
        bn.simdPosition = SIMD3(0, 0, -depth / 2)
        hoop = SCNNode()
        hoop.addChildNode(rn); hoop.addChildNode(bn)
        node.addChildNode(hoop)
        hoop.isHidden = true
    }

    /// The path: (phase, phase time, centre, orientation) at time s since t0, or nil outside the run.
    func pose(_ s: Double) -> (AquariumNetState.Phase, Float, SIMD3<Float>, simd_quatf)? {
        let side = simd_quatf(angle: .pi / 2, axis: SIMD3(0, 1, 0))             // mouth toward +x
        let up = simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0)) * side        // mouth toward +y (lifting)
        func lerp(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ k: Double) -> SIMD3<Float> { a + (b - a) * Float(max(0, min(1, k))) }
        func ease(_ k: Double) -> Double { let t = max(0, min(1, k)); return t * t * (3 - 2 * t) }
        let a = SIMD3<Float>(-48, 98, -24), b = SIMD3<Float>(-48, 30, -24), c = SIMD3<Float>(-34, 30, -22)
        let d = SIMD3<Float>(12, 30, -20), e = SIMD3<Float>(18, 100, -20), f = SIMD3<Float>(30, 130, -20)
        switch s {
        case ..<0: return nil
        case ..<1.6: return (.entering, Float(s), lerp(a, b, ease(s / 1.6)), side)
        case ..<3.0: return (.reaching, Float(s - 1.6), lerp(b, c, ease((s - 1.6) / 1.4)), side)
        case ..<4.6: return (.scooping, Float(s - 3), lerp(c, d, (s - 3) / 1.6), side)
        case ..<7.4:
            let k = ease((s - 4.6) / 2.8)
            return (.lifting, Float(s - 4.6), lerp(d, e, k), simd_slerp(side, up, Float(min(1, k * 1.6))))
        case ..<8.9: return (.leaving, Float(s - 7.4), lerp(e, f, (s - 7.4) / 1.5), up)
        default: return nil
        }
    }

    func update(context: AquariumContext) {
        guard let scene else { return }
        for sp in scene.splashes { log.append(String(format: "t=%.2f splash x %.1f z %.1f strength %.2f %@", context.time, sp.x, sp.z, sp.strength, sp.entering ? "in" : "out")) }
        if ProcessInfo.processInfo.environment["AQ_NET_LOG"] != nil { for l in log { print("net: " + l) } }
        log.removeAll()
        scene.splashes.removeAll()
        guard let run = runs.last(where: { context.time >= $0.t0 }), var p = pose(context.time - run.t0) else {
            scene.net = nil; hoop.isHidden = true; return
        }
        let dt: Double = 1.0 / 30
        var p2 = pose(context.time - run.t0 + dt).map { $0.2 } ?? p.2
        if run.mirror {
            // the same path from the right: x mirrored, the mouth facing -x
            p.2.x = -p.2.x; p2.x = -p2.x
            p.3 = simd_quatf(angle: .pi, axis: SIMD3(0, 1, 0)) * p.3
        }
        let release = run.t0 + (run.plan == .leapFromNet ? 6.9 : 5.2)
        scene.net = AquariumNetState(phase: p.0, phaseTime: p.1, hoopCenter: p.2, hoopOrientation: p.3, hoopHalf: half,
                                     bagDepth: depth, velocity: (p2 - p.2) / Float(dt), catchPlan: run.plan, releaseTime: release)
        hoop.isHidden = false
        hoop.simdPosition = p.2
        hoop.simdOrientation = p.3
        if ProcessInfo.processInfo.environment["AQ_NET_LOG"] != nil, let c = scene.netCaughtFish {
            print(String(format: "net: t=%.2f caught fish (%.0f cm) at (%.1f, %.1f, %.1f) thrash %.2f %@", context.time, c.length, c.position.x, c.position.y, c.position.z, c.thrash, c.inBag ? "in bag" : "out"))
        }
    }
}
