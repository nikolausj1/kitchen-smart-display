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
    /// An animal's body (the crayfish), not a sleeve. Code that means "the album" reads
    /// `AquariumScene.sleeveObstacles`, which leaves these out.
    public var animal: Bool
    public init(center: SIMD3<Float>, orientation: simd_quatf, half: SIMD3<Float>, velocity: SIMD3<Float>, falling: Bool, animal: Bool = false) {
        self.center = center; self.orientation = orientation; self.half = half; self.velocity = velocity; self.falling = falling
        self.animal = animal
    }

    /// Signed distance from p to the box (cm, positive outside), the box moved on by `ahead` seconds.
    public func distance(to p: SIMD3<Float>, ahead: Float = 0) -> Float {
        let q = orientation.inverse.act(p - (center + velocity * ahead))
        let d = abs(q) - half
        let outside = simd_length(simd_max(d, .zero))
        return outside + min(max(d.x, max(d.y, d.z)), 0)
    }
}

/// The plants' stems (`AquariumScene.stemObstacles`) in a coarse grid over the floor, for quick lookups.
/// Rebuilt when the list changes (the plants are static, so in practice once).
public final class FishStemIndex {
    /// Look development: synthetic stems added to whatever the plants offer (`--test-stems`), so the
    /// weaving can be tested on a branch whose plants do not publish stems yet.
    public static var testStems: [AquariumStemObstacle] = []

    private(set) var stems: [AquariumStemObstacle] = []
    private var cells: [Int: [Int32]] = [:]
    private let cell: Float = 10
    private var signature: (Int, Float) = (-1, 0)

    func update(_ list: [AquariumStemObstacle]) {
        let all = list + FishStemIndex.testStems
        let sig = (all.count, all.first.map { $0.base.x + $0.base.z * 7 + $0.radius * 13 } ?? 0)
        if sig == signature { return }
        signature = sig
        // only stems a fish should weave round: very soft ones (leaves) just part (AquariumPlantPusher)
        stems = all.filter { $0.softness < 0.85 && $0.height > 1 }
        cells.removeAll(keepingCapacity: true)
        for (i, st) in stems.enumerated() {
            let r = st.radius + 0.5
            let x0 = Int(floor((st.base.x - r) / cell)), x1 = Int(floor((st.base.x + r) / cell))
            let z0 = Int(floor((st.base.z - r) / cell)), z1 = Int(floor((st.base.z + r) / cell))
            for cx in x0...x1 { for cz in z0...z1 { cells[cx &* 4099 &+ cz, default: []].append(Int32(i)) } }
        }
    }

    var isEmpty: Bool { stems.isEmpty }

    /// The nearest stem surface within `reach` of p: distance (cm, from the stem's surface, made a little
    /// longer for softer stems so fish brush them) and the outward normal. Firm stems only if `firmOnly`.
    @inline(__always) func nearest(_ p: SIMD3<Float>, reach: Float, firmOnly: Bool = false) -> (d: Float, n: SIMD3<Float>)? {
        guard !stems.isEmpty, reach.isFinite else { return nil }
        let reach = max(0.5, reach)      // (a probe already inside wood or rock asks with a negative reach)
        let r = reach + 2
        let x0 = Int(floor((p.x - r) / cell)), x1 = Int(floor((p.x + r) / cell))
        let z0 = Int(floor((p.z - r) / cell)), z1 = Int(floor((p.z + r) / cell))
        var best: Float = reach, bestN = SIMD3<Float>.zero, found = false
        for cx in x0...x1 {
            for cz in z0...z1 {
                guard let list = cells[cx &* 4099 &+ cz] else { continue }
                for k in list {
                    let st = stems[Int(k)]
                    if firmOnly && st.softness > 0.3 { continue }
                    let top = st.base.y + st.height
                    if p.y < st.base.y - 1 { continue }
                    let dx = p.x - st.base.x, dz = p.z - st.base.z
                    let hd = sqrt(dx * dx + dz * dz)
                    var d: Float, n: SIMD3<Float>
                    if p.y <= top {
                        d = hd - st.radius
                        n = hd > 1e-4 ? SIMD3(dx / hd, 0, dz / hd) : SIMD3(1, 0, 0)
                    } else {
                        // over the tip: a round cap
                        let dy = p.y - top
                        let l = sqrt(hd * hd + dy * dy)
                        d = l - st.radius
                        n = l > 1e-4 ? SIMD3(dx, dy, dz) / l : SIMD3(0, 1, 0)
                    }
                    d += st.softness * 1.5
                    if d < best { best = d; bestN = n; found = true }
                }
            }
        }
        return found ? (best, bestN) : nil
    }
}

struct FishObstacleField {
    let hardscape: ((SIMD3<Float>) -> Float)?
    let moving: () -> [AquariumMovingObstacle]
    let stemList: () -> [AquariumStemObstacle]
    let stems = FishStemIndex()

    init(scene: AquariumScene) {
        if let hs = scene.hardscape { hardscape = { hs.distance(to: $0) } } else { hardscape = nil }
        moving = { [weak scene] in scene?.movingObstacles ?? [] }
        stemList = { [weak scene] in scene?.stemObstacles ?? [] }
        stems.update(stemList())
    }

    /// Pick up the plants' stems (cheap when unchanged). Call once per think.
    func refreshStems() { stems.update(stemList()) }

    /// Distance to the nearest obstacle and its outward normal. The normal (central differences on the
    /// hardscape field, six more lookups) is only worked out when the distance is under `normalWithin`;
    /// beyond it the caller does not use it.
    func probe(_ p: SIMD3<Float>, obstacles: [AquariumMovingObstacle], ahead: Float = 0, normalWithin: Float = 30,
               stemsToo: Bool = true, firmStemsOnly: Bool = false) -> (d: Float, n: SIMD3<Float>, falling: Bool) {
        var best: Float = 1e3, bestN = SIMD3<Float>(0, 1, 0), falling = false
        if let hs = hardscape {
            let d = hs(p)
            if d < normalWithin {
                let e: Float = 0.75
                let g = SIMD3(hs(p + SIMD3(e, 0, 0)) - hs(p - SIMD3(e, 0, 0)),
                              hs(p + SIMD3(0, e, 0)) - hs(p - SIMD3(0, e, 0)),
                              hs(p + SIMD3(0, 0, e)) - hs(p - SIMD3(0, 0, e)))
                bestN = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 1, 0)
            }
            best = d
        }
        for o in obstacles {
            let d = o.distance(to: p, ahead: o.falling ? ahead : 0)
            if d < best {
                best = d
                falling = o.falling
                if d < normalWithin {
                    let e: Float = 0.5
                    let g = SIMD3(o.distance(to: p + SIMD3(e, 0, 0), ahead: ahead) - o.distance(to: p - SIMD3(e, 0, 0), ahead: ahead),
                                  o.distance(to: p + SIMD3(0, e, 0), ahead: ahead) - o.distance(to: p - SIMD3(0, e, 0), ahead: ahead),
                                  o.distance(to: p + SIMD3(0, 0, e), ahead: ahead) - o.distance(to: p - SIMD3(0, 0, e), ahead: ahead))
                    bestN = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 1, 0)
                }
            }
        }
        if stemsToo, let st = stems.nearest(p, reach: min(best, normalWithin), firmOnly: firmStemsOnly), st.d < best {
            best = st.d; bestN = st.n; falling = false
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
        // round 3: the reach is a clearance, not a field: it stops growing past a few centimetres plus a third of
        // a body (at 1.8x a 23 cm angelfish cared about everything within 28 cm, which in a planted tank is
        // everywhere, and was pushed out of the scape against the glass and the surface); the push is in
        // proportion to how hard the fish wants to go (a hovering fish's wish is small, the push was not)
        let range = min(range, 6 + 0.35 * L)
        let pushK = min(1, max(0.35, wl))
        let dir = wl > 1e-4 ? want / wl : forward
        let speed = max(0, simd_dot(velocity, forward))
        let look = 1.2 * L + speed * 0.7
        var push = SIMD3<Float>.zero
        // probes: at the body, then ahead along the blend of heading and wanted direction
        let heading = simd_normalize(forward * 0.6 + dir * 0.4 + SIMD3(0, 1e-4, 0))
        for k in 0..<4 {
            let f = Float(k) / 3
            let p = position + heading * (look * f)
            // round 3: wood, rock and sleeves at the full range; plant stems separately (below), at a short range
            // and sideways only. With the stems in the same probe, a 1.8x fish (range and body radius grow with
            // its length) felt the stem field below it as a floor 25 cm up from the stem tips and lived pinned
            // against the surface.
            var pr = probe(p, obstacles: obs, ahead: 0.25 + 0.5 * f, normalWithin: max(range, fallingRange) + radius, stemsToo: false)
            let rS = min(range, 3 + 0.25 * L), radS = min(radius, 0.18 * L)
            var r = pr.falling ? fallingRange : range
            var rad = radius
            if let st = stems.nearest(p, reach: rS + radS), st.d - radS < rS, st.d - radS < pr.d - radius {
                var n = st.n; n.y = 0
                n = simd_length(n) > 1e-3 ? simd_normalize(n) : SIMD3(1, 0, 0)
                pr = (st.d, n, false); r = rS; rad = radS
            }
            let radius = rad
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
                push += t * w * near * 1.2 * pushK
            }
            push += n * w * w * near * (pr.falling ? 5 : 3 * pushK)
        }
        // a falling sleeve: keep out of the water column below it (it is coming down there)
        // (albumfish r2: only one that is coming down; a board held above the water is looming, FishAlbumFear)
        for o in obs where o.falling && o.velocity.y < -3 {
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

    /// Round 3: the way out for a wedged fish (a sleeve came down on it against a stone, and the two hard limits
    /// cancel each other): of 26 directions, the one whose point `reach` cm away has the most room from wood,
    /// rock and sleeves, preferring up and toward the room.
    func escapeDirection(from p: SIMD3<Float>, reach: Float) -> SIMD3<Float> {
        let obs = moving()
        var best = SIMD3<Float>(0, 1, 0), bestRoom = -Float.infinity
        for dx in -1...1 { for dy in -1...1 { for dz in -1...1 where dx != 0 || dy != 0 || dz != 0 {
            let d = simd_normalize(SIMD3(Float(dx), Float(dy), Float(dz)))
            let q = p + d * reach
            var room = probe(q, obstacles: obs, normalWithin: 0, stemsToo: false).d
            room += 0.05 * reach * d.z
            if room > bestRoom { bestRoom = room; best = d }
        } } }
        return best
    }

    /// Put a fish that has got inside an obstacle back out along the normal; its velocity into the
    /// surface is removed. `radius` is its body half-thickness.
    func resolve(position p: inout SIMD3<Float>, velocity v: inout SIMD3<Float>, radius: Float) {
        let obs = moving()
        for _ in 0..<2 {
            // only firm stems are a hard limit; softer ones bend aside (the plants' pushers)
            let pr = probe(p, obstacles: obs, normalWithin: radius, firmStemsOnly: true)
            guard pr.d < radius else { return }
            let board = obs.first(where: { !$0.animal && $0.falling && simd_length($0.velocity) > 3 && $0.distance(to: p) < radius })
            if FishAlbumFear.trace, let o = board { FishAlbumFear.noteContact(o.velocity, at: p, board: o.center) }
            // (albumfish r3: a board on the move pushes no faster than the animal's own burst, unless its centre is inside)
            var push = radius - pr.d
            if let o = board, FishAlbumFear.enabled, o.distance(to: p) > 0, push > FishAlbumFear.pushLimit { push = FishAlbumFear.pushLimit }
            else if board != nil, push > FishAlbumFear.pushLimit * 1.05 { FishAlbumFear.noteShove() }
            p += pr.n * push
            let vn = simd_dot(v, pr.n)
            if vn < 0 { v -= pr.n * vn }
        }
    }
}
