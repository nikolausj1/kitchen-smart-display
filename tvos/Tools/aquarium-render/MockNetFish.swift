// MockNetFish (--mock-net-fish): a stand-in for the fish side of the net (round 4), so the net's side can be filmed
// before the fishlife worker's code is merged. A small orange fish that acts out the net's `catchPlan` from
// `AquariumScene.net`: nearMiss (brushed by the hoop, bolts), wriggleFree (in the bag, thrashing, out over the rim
// under water at `releaseTime`), leapFromNet (lifted out in the bag, flips out in the air at `releaseTime`, dives
// back in with a splash). It publishes `AquariumScene.netCaughtFish` as the real fish code will. Not the product.
import Foundation
import SceneKit
import simd
import AppKit
import Aquarium

final class MockNetFish: AquariumAnimals {
    let node = SCNNode()
    let air = SCNNode()
    weak var scene: AquariumScene?
    let length: Float = 6
    var pos = SIMD3<Float>(0, 40, -20)
    var vel = SIMD3<Float>(0, 0, 0)
    enum Mode { case idle, near, caught, escape, leap, swimAway }
    var mode = Mode.idle
    var modeT: Double = 0
    var lastT: Double = 0
    var heading: Float = 0
    var plan: AquariumNetState.CatchPlan = .none

    init(scene: AquariumScene) {
        self.scene = scene
        func fish(water: Bool) -> SCNNode {
            let body = SCNSphere(radius: 1)
            body.segmentCount = 20
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = NSColor(calibratedRed: 0.95, green: 0.42, blue: 0.08, alpha: 1)
            m.roughness.contents = NSNumber(value: 0.45)
            if water { scene.applyWater(to: m) }
            body.materials = [m]
            let n = SCNNode(geometry: body)
            n.simdScale = SIMD3(3.0, 1.15, 0.7)
            let tail = SCNNode(geometry: SCNPyramid(width: 0.3, height: 2.2, length: 1.6))
            tail.geometry?.materials = [m]
            tail.simdPosition = SIMD3(-3.6, 0, 0)
            tail.simdEulerAngles = SIMD3(0, 0, Float.pi / 2)
            let root = SCNNode()
            root.addChildNode(n); root.addChildNode(tail)
            return root
        }
        node.addChildNode(fish(water: true))
        air.addChildNode(fish(water: false))
        scene.airRoot.addChildNode(air)
        node.isHidden = true; air.isHidden = true
    }

    func update(context: AquariumContext) {
        guard let sc = scene else { return }
        let t = context.time
        let dt = Float(min(0.1, max(0, t - lastT))); lastT = t
        let wl = context.tank.waterline
        let net = sc.net
        if let n = net, mode == .idle, n.phase == .scooping || n.phase == .reaching {
            plan = n.catchPlan
            if plan != .none, n.phase == .scooping {
                mode = plan == .nearMiss ? .near : .caught; modeT = t
                pos = n.hoopCenter + n.hoopOrientation.act(SIMD3(0, -n.hoopHalf.y * 0.4, -n.bagDepth * 0.5))
            }
        }
        var caught: AquariumNetCaughtFish?
        switch mode {
        case .idle:
            break
        case .near:
            // brushed by the hoop: a flick, then a bolt away from it
            guard let n = net else { mode = .swimAway; break }
            let away = simd_normalize(pos - n.hoopCenter + SIMD3(0.01, 0, 0))
            if t - modeT < 0.25 { pos = n.hoopCenter + n.hoopOrientation.act(SIMD3(n.hoopHalf.x + 2, -2, 2)) }
            else { vel = away * 70 + SIMD3(0, 5, 0); mode = .swimAway; modeT = t }
        case .caught:
            guard let n = net else { mode = .swimAway; break }
            // in the bag: low in it, thrashing
            let w = Float(t * 9)
            pos = n.hoopCenter + n.hoopOrientation.act(SIMD3(sin(w * 0.7) * 3, -n.hoopHalf.y * 0.45 + sin(w) * 0.8, -n.bagDepth * 0.62))
            heading = sin(w * 1.3) * 1.2
            caught = AquariumNetCaughtFish(position: pos, length: length, thrash: 0.75 + 0.25 * sin(w * 0.37), inBag: true)
            if t >= n.releaseTime {
                modeT = t
                if plan == .leapFromNet {
                    mode = .leap
                    vel = n.hoopOrientation.act(SIMD3(0, 0, 1)) * 35 + SIMD3(0, 90, 0)
                } else {
                    mode = .escape
                }
            }
        case .escape:
            // out over the rim under water, then off
            guard let n = net else { mode = .swimAway; break }
            let rim = n.hoopCenter + n.hoopOrientation.act(SIMD3(0, n.hoopHalf.y * 0.2, 3))
            pos += (rim - pos) * min(1, dt * 8)
            caught = AquariumNetCaughtFish(position: pos, length: length, thrash: 1, inBag: false)
            if t - modeT > 0.4 { vel = n.hoopOrientation.act(SIMD3(0, 0, 1)) * 60; mode = .swimAway; modeT = t }
        case .leap:
            // a flip out of the bag in the air and back in
            let wasAbove = pos.y > wl
            vel.y -= 981 * dt
            pos += vel * dt
            heading += dt * 14
            caught = AquariumNetCaughtFish(position: pos, length: length, thrash: 1, inBag: false)
            if wasAbove && pos.y <= wl {
                sc.splashes.append(AquariumSplash(x: pos.x, z: pos.z, strength: 0.3, entering: true))
                vel *= 0.35
                mode = .swimAway; modeT = t
            }
        case .swimAway:
            vel += (SIMD3(vel.x, -6, vel.z) * 0.6 - vel) * min(1, dt * 1.5)
            pos += vel * dt
            if t - modeT > 2.5 { mode = .idle; plan = .none }
        }
        sc.netCaughtFish = caught
        let show = mode != .idle
        let up = pos.y > wl
        node.isHidden = !show || up
        air.isHidden = !show || !up
        let face = simd_length(SIMD2(vel.x, vel.z)) > 3 ? atan2(-vel.z, vel.x) : heading
        for n in [node, air] {
            n.simdPosition = pos
            n.simdEulerAngles = SIMD3(0, face + (mode == .caught ? heading * 0.4 : 0), mode == .leap ? heading : 0)
        }
    }
}

// MockStickerFish (--mock-sticker-fish): a stand-in for the fish side of the loose sticker (round 4): once the sticker
// is loose it swims to `grip`, claims it (`claimedBy`), and carries it off into the back of the tank, writing
// `carriedTo` (its mouth) every frame. Not the product.
final class MockStickerFish: AquariumAnimals {
    let node = SCNNode()
    weak var scene: AquariumScene?
    var pos = SIMD3<Float>(-60, 45, -25)
    var lastT: Double = 0
    var carrying = false
    init(scene: AquariumScene) {
        self.scene = scene
        let body = SCNSphere(radius: 1); body.segmentCount = 16
        let m = SCNMaterial(); m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(calibratedRed: 0.2, green: 0.45, blue: 0.95, alpha: 1)
        scene.applyWater(to: m); body.materials = [m]
        let n = SCNNode(geometry: body); n.simdScale = SIMD3(3.4, 1.4, 0.8)
        node.addChildNode(n)
    }
    func update(context: AquariumContext) {
        guard let sc = scene else { return }
        let dt = Float(min(0.1, max(0, context.time - lastT))); lastT = context.time
        guard var ls = sc.looseSticker else { node.isHidden = true; return }
        node.isHidden = false
        let target: SIMD3<Float>
        if !carrying {
            target = ls.grip + SIMD3(0, 1, 2)
            if simd_length(pos - target) < 2.5 { carrying = true; ls.claimedBy = 77 }
        } else {
            target = SIMD3(pos.x * 0.98 + 0.3, 30 + 6 * sin(Float(context.time)), -context.tank.depth + 1)
        }
        var d = target - pos
        let L = simd_length(d)
        if L > 1e-3 { d /= L }
        pos += d * min(L, (carrying ? 14 : 22) * dt)
        node.simdPosition = pos
        node.simdEulerAngles = SIMD3(0, atan2(-d.z, d.x), 0)
        if carrying { ls.claimedBy = 77; ls.carriedTo = pos + d * 3.2 }
        sc.looseSticker = ls
    }
}
