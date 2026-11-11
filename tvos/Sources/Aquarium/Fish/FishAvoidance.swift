import Foundation
import simd

// Obstacle avoidance shared by every fish brain: the hardscape's baked signed distance field (wood and
// rock) and the sleeves (`AquariumScene.movingObstacles`, resting or falling).
//
// Two layers:
// 1. Steering (`steer`): probes along the way the fish wants to go, at its body, a little ahead and
//    farther ahead (scaled by speed). Near a surface the wanted direction loses its component into the
//    surface (the fish slides along the wood instead of bouncing off it) and gains a push out along the
//    surface normal that grows as the gap closes. Head-on, it turns to a consistent side. A falling
//    sleeve is also probed where it will be a moment later, and its whole path below it is kept clear.
// 2. A hard limit (`resolve`): after each motor step a fish that has still got inside its body radius of
//    a surface is put back out along the normal and loses its inward velocity. So no fish ever swims
//    through wood, rock or a sleeve, whatever the brain asks.

/// A box-shaped obstacle that moves (the sleeves), in true cm.
public struct AquariumMovingObstacle {
    public var center: SIMD3<Float>
    public var orientation: simd_quatf
    /// Half extents in the box's frame (x right, y up the cover, z through it).
    public var half: SIMD3<Float>
    public var velocity: SIMD3<Float>
    /// Still falling: fish keep well clear of it and of the water below it.
    public var falling: Bool
    public init(center: SIMD3<Float>, orientation: simd_quatf, half: SIMD3<Float>, velocity: SIMD3<Float>, falling: Bool) {
        self.center = center; self.orientation = orientation; self.half = half; self.velocity = velocity; self.falling = falling
    }

    /// Signed distance from p to the box (cm, positive outside), the box moved on by `ahead` seconds.
    public func distance(to p: SIMD3<Float>, ahead: Float = 0) -> Float {
        let q = orientation.inverse.act(p - (center + velocity * ahead))
        let d = abs(q) - half
        let outside = simd_length(simd_max(d, .zero))
        return outside + min(max(d.x, max(d.y, d.z)), 0)
    }
}

struct FishObstacleField {
    let hardscape: ((SIMD3<Float>) -> Float)?
    let moving: () -> [AquariumMovingObstacle]

    init(scene: AquariumScene) {
        if let hs = scene.hardscape { hardscape = { hs.distance(to: $0) } } else { hardscape = nil }
        moving = { [weak scene] in scene?.movingObstacles ?? [] }
    }

    /// Distance to the nearest obstacle and its outward normal (central differences on the field).
    func probe(_ p: SIMD3<Float>, obstacles: [AquariumMovingObstacle], ahead: Float = 0) -> (d: Float, n: SIMD3<Float>, falling: Bool) {
        var best: Float = 1e3, bestN = SIMD3<Float>(0, 1, 0), falling = false
        if let hs = hardscape {
            let d = hs(p)
            if d < 30 {
                let e: Float = 0.75
                let g = SIMD3(hs(p + SIMD3(e, 0, 0)) - hs(p - SIMD3(e, 0, 0)),
                              hs(p + SIMD3(0, e, 0)) - hs(p - SIMD3(0, e, 0)),
                              hs(p + SIMD3(0, 0, e)) - hs(p - SIMD3(0, 0, e)))
                best = d
                bestN = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 1, 0)
            }
        }
        for o in obstacles {
            let d = o.distance(to: p, ahead: o.falling ? ahead : 0)
            if d < best {
                let e: Float = 0.5
                let g = SIMD3(o.distance(to: p + SIMD3(e, 0, 0), ahead: ahead) - o.distance(to: p - SIMD3(e, 0, 0), ahead: ahead),
                              o.distance(to: p + SIMD3(0, e, 0), ahead: ahead) - o.distance(to: p - SIMD3(0, e, 0), ahead: ahead),
                              o.distance(to: p + SIMD3(0, 0, e), ahead: ahead) - o.distance(to: p - SIMD3(0, 0, e), ahead: ahead))
                best = d
                bestN = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 1, 0)
                falling = o.falling
            }
        }
        return (best, bestN, falling)
    }

    /// The wanted direction bent around the obstacles. `range` is how far (cm) the fish starts to care,
    /// `radius` its body half-thickness, `side` +1 / -1 picks which way it turns when it meets a surface
    /// head-on. Returns the new (unnormalised) desire.
    func steer(position: SIMD3<Float>, velocity: SIMD3<Float>, forward: SIMD3<Float>, desire: SIMD3<Float>,
               length L: Float, radius: Float, range: Float, side: Float, fallingRange: Float = 26) -> SIMD3<Float> {
        let obs = moving()
        var want = desire
        let wl = simd_length(want)
        let dir = wl > 1e-4 ? want / wl : forward
        let speed = max(0, simd_dot(velocity, forward))
        let look = 1.2 * L + speed * 0.7
        var push = SIMD3<Float>.zero
        // probes: at the body, then ahead along the blend of heading and wanted direction
        let heading = simd_normalize(forward * 0.6 + dir * 0.4 + SIMD3(0, 1e-4, 0))
        for k in 0..<4 {
            let f = Float(k) / 3
            let p = position + heading * (look * f)
            let pr = probe(p, obstacles: obs, ahead: 0.25 + 0.5 * f)
            let r = pr.falling ? fallingRange : range
            let gap = pr.d - radius
            guard gap < r else { continue }
            let w = (r - max(gap, 0)) / r          // 0 at the edge of the range, 1 at contact
            let near = 1 - 0.55 * f                 // nearer probes count more
            let n = pr.n
            // slide: drop the component of the wish that runs into the surface
            let into = simd_dot(want, n)
            if into < 0 { want -= n * into * min(1, w * 1.6) * near }
            // head-on: turn to a side along the surface
            if simd_dot(dir, n) < -0.7 {
                var t = simd_cross(n, SIMD3(0, 1, 0))
                if simd_length(t) < 0.2 { t = simd_cross(n, SIMD3(1, 0, 0)) }
                t = simd_normalize(t) * side
                push += t * w * near * 1.2
            }
            push += n * w * w * near * (pr.falling ? 5 : 3)
        }
        // a falling sleeve: keep out of the water column below it (it is coming down there)
        for o in obs where o.falling {
            var dh = SIMD2(position.x - o.center.x, position.z - o.center.z)
            let below = o.center.y - position.y
            guard below > -10 else { continue }
            let rCol = max(o.half.x, o.half.y) + 12
            let l = simd_length(dh)
            if l < rCol {
                if l < 1e-3 { dh = SIMD2(side, 0); }
                let k = (1 - l / rCol) * min(1, (below + 10) / 25)
                let out = simd_normalize(dh)
                push += SIMD3(out.x, 0, out.y) * k * 3
            }
        }
        return want + push
    }

    /// Put a fish that has got inside an obstacle back out along the normal; its velocity into the
    /// surface is removed. `radius` is its body half-thickness.
    func resolve(position p: inout SIMD3<Float>, velocity v: inout SIMD3<Float>, radius: Float) {
        let obs = moving()
        for _ in 0..<2 {
            let pr = probe(p, obstacles: obs)
            guard pr.d < radius else { return }
            p += pr.n * (radius - pr.d)
            let vn = simd_dot(v, pr.n)
            if vn < 0 { v -= pr.n * vn }
        }
    }
}
