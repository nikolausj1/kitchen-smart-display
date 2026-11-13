import Foundation
import simd

// Round 4: how the fish see the green net that lifts the old album out (AquariumNetState, written by the net's
// owner every frame; the fish never see its code). The hoop and the bag are one moving obstacle: a tapered
// elliptic tube from the hoop (local x/y) back along local -z for `bagDepth`, narrowing to 40 percent.
// Everyone uses `FishNetView` to know how far the net is, whether it is coming their way and which way is out.

public struct FishNetView {
    public let net: AquariumNetState
    let inv: simd_quatf
    let fwd: SIMD3<Float>
    public init(_ net: AquariumNetState) {
        self.net = net
        inv = net.hoopOrientation.inverse
        fwd = net.hoopOrientation.act(SIMD3(0, 0, 1))
    }

    /// The net's own frame: x, y in the hoop, z out of the hoop's mouth (the bag is at z < 0).
    public func local(_ p: SIMD3<Float>) -> SIMD3<Float> { inv.act(p - net.hoopCenter) }
    public func world(_ q: SIMD3<Float>) -> SIMD3<Float> { net.hoopCenter + net.hoopOrientation.act(q) }

    /// Approximate distance (cm) from p to the hoop-and-bag volume (negative inside the bag).
    public func distance(_ p: SIMD3<Float>) -> Float {
        let q = local(p)
        let depth = max(net.bagDepth, 1)
        let zc = max(-depth, min(0, q.z))
        let taper = 1 - 0.6 * (-zc / depth)
        let hx = max(net.hoopHalf.x * taper, 0.5), hy = max(net.hoopHalf.y * taper, 0.5)
        let e = simd_length(SIMD2(q.x / hx, q.y / hy))
        let radial = (e - 1) * min(hx, hy)
        let along = q.z > 0 ? q.z : (q.z < -depth ? -depth - q.z : 0)
        if radial < 0 && along == 0 {
            // inside: the nearest wall or the mouth
            return max(radial, -min(q.z.magnitude, (q.z + depth).magnitude))
        }
        return simd_length(SIMD2(max(radial, 0), along))
    }

    /// A point inside the bag (u, v in -1...1 across it, w 0 at the mouth ... 1 at the bottom).
    public func bagPoint(u: Float, v: Float, w: Float) -> SIMD3<Float> {
        let taper = 1 - 0.6 * w
        return world(SIMD3(u * net.hoopHalf.x * taper, v * net.hoopHalf.y * taper, -w * net.bagDepth))
    }
    /// The top of the rim (the hoop's +y edge in world: whichever edge is highest).
    public func rimTop() -> SIMD3<Float> {
        var best = net.hoopCenter, by: Float = -1e9
        for k in 0..<16 {
            let a = Float(k) / 16 * 2 * .pi
            let p = world(SIMD3(cos(a) * net.hoopHalf.x, sin(a) * net.hoopHalf.y, 0))
            if p.y > by { by = p.y; best = p }
        }
        return best
    }

    /// Seconds until the net is closest to p on its present course (0 if moving away), and how close it gets.
    public func approach(_ p: SIMD3<Float>) -> (time: Float, miss: Float) {
        let v = net.velocity
        let v2 = simd_dot(v, v)
        guard v2 > 1 else { return (0, distance(p)) }
        let tc = max(0, min(3, simd_dot(p - net.hoopCenter, v) / v2))
        return (tc, distance(p - v * tc))
    }

    /// Which way is out of the net's path from p: sideways off its course and away from the volume, mostly level.
    public func escape(_ p: SIMD3<Float>, side: Float) -> SIMD3<Float> {
        var r = p - net.hoopCenter
        let v = net.velocity
        let sp = simd_length(v)
        if sp > 1 {
            let u = v / sp
            r -= u * simd_dot(r, u) * 0.85     // off its line, not ahead of it
        }
        r.y *= 0.5
        if simd_length(r) < 1 { r = SIMD3(side, 0, 0) }
        var d = simd_normalize(r)
        if net.hoopCenter.y > p.y { d.y -= 0.3 }   // fish dive away from a net coming down
        return simd_normalize(d)
    }

    /// The net is in the water (any part of the hoop below the waterline).
    public func inWater(waterline: Float) -> Bool { net.hoopCenter.y - max(net.hoopHalf.x, net.hoopHalf.y) < waterline }
}

/// A fish caught by the net (the school drives it; see FishSchool's net section).
struct FishNetCatch {
    enum Stage { case marked, drawn, inBag, squirt, air, dive, bob, done }
    var fish: Int
    var plan: AquariumNetState.CatchPlan
    var stage: Stage = .marked
    var t: Float = 0                         // time in this stage
    var from = SIMD3<Float>.zero              // where a blend or flight started
    var pos = SIMD3<Float>.zero
    var vel = SIMD3<Float>.zero
    var bagUV = SIMD3<Float>(0, -0.3, 0.55)   // its spot in the bag (u, v, w)
    var thrash: Float = 0
    var yaw: Float = 0
    var pitch: Float = 0
    var flipDir: Float = 1
    var flips: Float = 2
    var exitSplashed = false
}

/// For the big fish (angelfish, gouramis, puffer): notice the net coming into the water once (a disturbance at the
/// hoop for their own `react(to:)`: they dart to cover) and turn away early from its path while it is about.
struct FishNetWatch {
    private var wasIn = false
    /// A disturbance the first time the net is in the water this visit; nil otherwise.
    mutating func firstSight(_ scene: AquariumScene?, time: Double) -> AquariumDisturbance? {
        guard let n = scene?.net, let s = scene else { wasIn = false; return nil }
        let inW = FishNetView(n).inWater(waterline: s.tank.waterline)
        defer { if inW { wasIn = true } }
        guard inW && !wasIn else { return nil }
        return AquariumDisturbance(position: n.hoopCenter, strength: 0.6, time: time)
    }
    /// Which way to turn (and how urgently, 0...1) to stay out of the net's way; nil when it is no concern.
    static func turnAway(_ scene: AquariumScene?, position p: SIMD3<Float>, length L: Float) -> (dir: SIMD3<Float>, urgency: Float)? {
        guard let n = scene?.net, let s = scene else { return nil }
        let nv = FishNetView(n)
        guard nv.inWater(waterline: s.tank.waterline) else { return nil }
        let d = nv.distance(p)
        let ap = nv.approach(p)
        let reach = 1.5 * L + 22          // big fish turn away early, well before it is close
        let inPath = ap.miss < L + 10 && ap.time < 2.5
        guard d < reach || inPath else { return nil }
        let k = max(1 - d / reach, inPath ? 0.6 : 0)
        return (nv.escape(p, side: p.x >= n.hoopCenter.x ? 1 : -1), min(1, k))
    }
}
