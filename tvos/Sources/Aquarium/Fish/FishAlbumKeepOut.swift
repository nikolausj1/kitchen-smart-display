import Foundation
import simd

/// Fish fix 2: the album (every sleeve in the water, resting, falling, sinking, rising, in the net, and the net itself,
/// as `AquariumScene.sleeveObstacles` publishes them) is a solid for every animal with its own brain. Most brains only
/// kept their body's centre a few centimetres off it (`FishObstacleField.resolve`, radius about 0.3 L), so a nose, a
/// tail or a wide fin passed through the thin board (the lionfish's fans were cut in half by its edge).
///
/// The body is tested as a capsule along its axis (nose, middle, tail) whose radius is the body's own half height plus
/// the reach of its fins, with a centimetre to spare; any overlap pushes the whole fish out along the board's normal
/// and takes away the speed into it. `steer` bends a wish away from an album ahead first, so the push is a last resort.
enum FishAlbumKeepOut {
    /// Signed distance from p to the nearest album or net box (cm, positive outside); 1e4 with none in the water.
    static func distance(_ scene: AquariumScene?, _ p: SIMD3<Float>) -> Float {
        var d: Float = 1e4
        for o in scene?.sleeveObstacles ?? [] { d = min(d, o.distance(to: p)) }
        return d
    }

    /// Least clearance between the body's capsule and any album (cm; negative: overlapping).
    static func clearance(_ scene: AquariumScene?, pos: SIMD3<Float>, forward: SIMD3<Float>, halfLength: Float, reach: Float) -> Float {
        var c: Float = 1e4
        for s: Float in [-1, -0.5, 0, 0.5, 1] { c = min(c, distance(scene, pos + forward * (s * halfLength)) - reach) }
        return c
    }

    /// Out of every album: the whole fish is moved along the board's normal until the capsule (axis +-`halfLength`
    /// along `forward`, radius `reach` + 1 cm) clears it, and the speed into the board is taken away.
    @discardableResult
    static func resolve(_ scene: AquariumScene?, pos: inout SIMD3<Float>, vel: inout SIMD3<Float>, forward: SIMD3<Float>,
                        halfLength: Float, reach: Float, zMax: Float = -0.5, yMin: Float = 1, xAbs: Float = 71.5) -> Float {
        guard let obs = scene?.sleeveObstacles, !obs.isEmpty else { return 0 }
        let offs: [SIMD3<Float>] = [-1, -0.5, 0, 0.5, 1].map { forward * ($0 * halfLength) }
        return resolveCore(obs, pos: &pos, vel: &vel, offsets: offs, reaches: [Float](repeating: reach + 1, count: 5), zMax: zMax, yMin: yMin, xAbs: xAbs)
    }

    /// Motion 3 (a clown loach's red tail showed on the front of the album, apart from its body): the body tested along
    /// its real, bent spine, nose to tail TIP, not a straight capsule that stops short of the tail. Five points from the
    /// nose to the tail tip, each moved sideways by the turning bend (`bend`, rad per body length, about the pivot at
    /// `pivot` of the length), each with the body's reach plus, toward the tail, the swing of the tail beat (`amp`, TL).
    /// Same push as `resolve`; `L` the total length (cm), `reach` the half height plus fin reach (cm).
    @discardableResult
    static func resolveBody(_ scene: AquariumScene?, pos: inout SIMD3<Float>, vel: inout SIMD3<Float>, forward: SIMD3<Float>, L: Float,
                            bend: Float, amp: Float, pivot: Float = 0.35, reach: Float, zMax: Float = -0.5, yMin: Float = 1, xAbs: Float = 71.5) -> Float {
        guard let obs = scene?.sleeveObstacles, !obs.isEmpty else { return 0 }
        var right = SIMD3<Float>(-forward.z, 0, forward.x)
        right = simd_length(right) > 1e-4 ? simd_normalize(right) : SIMD3(0, 0, 1)
        var offs: [SIMD3<Float>] = [], rs: [Float] = []
        for sm: Float in [0.03, 0.26, 0.5, 0.74, 0.98] {
            let d = sm - pivot
            let lat = 0.5 * bend * d * d * L
            offs.append(forward * ((0.5 - sm) * L) + right * lat)
            rs.append(reach + 1 + abs(amp) * sm * sm * L)
        }
        return resolveCore(obs, pos: &pos, vel: &vel, offsets: offs, reaches: rs, zMax: zMax, yMin: yMin, xAbs: xAbs)
    }

    /// Least clearance of the bent body (as `resolveBody` tests it) to any album (cm; negative: overlapping).
    static func clearanceBody(_ scene: AquariumScene?, pos: SIMD3<Float>, forward: SIMD3<Float>, L: Float, bend: Float, amp: Float,
                              pivot: Float = 0.35, reach: Float) -> Float {
        var c: Float = 1e4
        var right = SIMD3<Float>(-forward.z, 0, forward.x)
        right = simd_length(right) > 1e-4 ? simd_normalize(right) : SIMD3(0, 0, 1)
        for sm: Float in [0.03, 0.26, 0.5, 0.74, 0.98] {
            let d = sm - pivot
            let q = pos + forward * ((0.5 - sm) * L) + right * (0.5 * bend * d * d * L)
            c = min(c, distance(scene, q) - reach - abs(amp) * sm * sm * L)
        }
        return c
    }

    private static func resolveCore(_ obs: [AquariumMovingObstacle], pos: inout SIMD3<Float>, vel: inout SIMD3<Float>, offsets: [SIMD3<Float>],
                                    reaches: [Float], zMax: Float, yMin: Float, xAbs: Float) -> Float {
        var moved: Float = 0
        // (albumfish r3: a board on the move may push an animal no faster than the animal's own burst: past that it would
        // read as a slide, the bulldozer. Getting out of its way is swum, much earlier, in FishAlbumFear. A body actually
        // inside the board is still put out at once.)
        let limit = FishAlbumFear.enabled ? FishAlbumFear.pushLimit : Float(1e3)
        var limited = false
        for _ in 0..<3 {
            var worst: Float = 0, n = SIMD3<Float>.zero, hit: AquariumMovingObstacle? = nil, hitQ = pos
            for o in obs {
                for (si, off) in offsets.enumerated() {
                    let q = pos + off
                    let r = reaches[si]
                    // (albumfish: a moving board is met only where it will be a few frames on. It was met where it would be
                    // 0.25 and 0.4 s on, which shoved fish half a metre below a board still breaking the surface sideways
                    // through the water at once: the bulldozer. Getting out of its path ahead of time is now swum, by the
                    // berth in FishAlbumFear; this is only the hard limit.)
                    let dNow = o.distance(to: q)
                    let d = !o.falling ? dNow : (FishAlbumFear.enabled ? min(dNow, o.distance(to: q, ahead: 0.06))
                                                                      : min(dNow, o.distance(to: q, ahead: 0.25), o.distance(to: q, ahead: 0.4)))
                    if d - r < worst {
                        worst = d - r
                        let e: Float = 0.25
                        var g = SIMD3<Float>(o.distance(to: q + SIMD3(e, 0, 0)) - o.distance(to: q - SIMD3(e, 0, 0)),
                                             o.distance(to: q + SIMD3(0, e, 0)) - o.distance(to: q - SIMD3(0, e, 0)),
                                             o.distance(to: q + SIMD3(0, 0, e)) - o.distance(to: q - SIMD3(0, 0, e)))
                        if simd_length(g) < 1e-5 { g = q - o.center }
                        n = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 0, 1)
                        hit = o; hitQ = q
                    }
                }
            }
            if worst >= 0 { break }
            // (albumfish trace: pushed by a board on the move, whether it touched or was shoved out of where it would be)
            if let o = hit, o.falling, simd_length(o.velocity) > 3 { FishAlbumFear.noteContact(o.velocity, at: pos, board: o.center) }
            // caught between the board and the front glass (or the gravel), the way out along the normal is shut: it
            // darts out sideways along the board instead, toward its nearer edge, half a centimetre a tick
            let movingHit = hit.map { $0.falling && simd_length($0.velocity) > 3 } ?? false
            let bodyIn = hit.map { $0.distance(to: pos) < 0 } ?? false
            // (every board, resting ones too: a settling board tips about its foot, its corners sweep fast while its
            // centre hardly moves)
            // (r5: a resting board may push four times harder, or a fish wedged between it and the rock behind it, pushed
            // back by the rock at up to four body lengths a second, ended inside it: the lionfish under a leaning album)
            let budget: Float = bodyIn ? 1e3 : max(0, (movingHit ? limit : 4 * limit) - moved)
            if budget <= 1e-4 { limited = true; break }
            let np = pos + n * min(-worst + 0.02, budget)
            if -worst + 0.02 > budget { limited = true }
            // a board sweeping through (the album rising in the net, a falling one): carried along by it the fish would
            // be pinned under the surface or on the gravel, so it slips out sideways across the board's path, carried
            // only a little
            if let o = hit, o.falling, simd_length(o.velocity) > 3 {
                let vh = simd_normalize(o.velocity)
                if simd_dot(n, vh) > 0.5 {
                    var lat = hitQ - o.center
                    lat -= vh * simd_dot(lat, vh); lat.y *= 0.3
                    if simd_length(lat) < 1e-3 { lat = SIMD3(pos.x >= o.center.x ? 1 : -1, 0, 0) }
                    var way = simd_normalize(lat)
                    let t1 = pos + way * 0.4
                    if abs(t1.x) > xAbs || t1.z > zMax || t1.y < yMin { way = -way }
                    let k = min(1, budget / 0.45)
                    pos += (way * 0.4 + n * min(-worst, 0.25)) * k
                    moved += 0.45 * k
                    let vn = simd_dot(vel, n); if vn < 0 { vel -= n * vn }
                    break
                }
            }
            if let o = hit, np.z > zMax || np.y < yMin || abs(np.x) > xAbs {
                let bn = o.orientation.act(SIMD3<Float>(0, 0, 1))
                var lat = hitQ - o.center
                lat -= bn * simd_dot(lat, bn)
                lat.y = min(lat.y, 0) * 0.3 + max(lat.y, 0)
                if simd_length(lat) < 1e-3 { lat = SIMD3(pos.x >= o.center.x ? 1 : -1, 0, 0) }
                let step: Float = min(0.35, budget)
                // (the first way along the board that stays in the water and off the glass: toward the nearer edge,
                // up the board, or the other way)
                var up = o.orientation.act(SIMD3<Float>(0, 1, 0)); up -= bn * simd_dot(up, bn); if up.y < 0 { up = -up }
                var way = simd_normalize(lat)
                for c in [simd_normalize(lat), simd_length(up) > 1e-3 ? simd_normalize(up) : SIMD3(0, 1, 0), -simd_normalize(lat)] {
                    let t = pos + c * step
                    if abs(t.x) <= xAbs && t.z <= zMax && t.y >= yMin { way = c; break }
                }
                pos += way * step
                moved += step
                let vl = simd_dot(vel, n); if vl < 0 { vel -= n * vl }
                break
            }
            pos = np
            moved += min(-worst + 0.02, budget)
            let vn = simd_dot(vel, n); if vn < 0 { vel -= n * vn }
        }
        // (trace: a push faster than its own burst, the slide a viewer sees)
        if moved > limit * 1.05 { FishAlbumFear.noteShove() }
        _ = limited
        return moved
    }

    /// A wish bent away from an album ahead (within `look` cm of the capsule's reach along the wish): the part of the
    /// wish into the board is taken off and a sideways part added, so the fish turns along it instead of meeting it.
    static func steer(_ scene: AquariumScene?, pos: SIMD3<Float>, dir: SIMD3<Float>, reach: Float, look: Float) -> SIMD3<Float> {
        guard let obs = scene?.sleeveObstacles, !obs.isEmpty, simd_length(dir) > 1e-5 else { return dir }
        let d0 = simd_normalize(dir)
        var out = dir
        for o in obs {
            for k in 1...3 {
                let q = pos + d0 * (look * Float(k) / 3)
                let d = o.distance(to: q) - reach - 1
                if d >= 2 { continue }
                let e: Float = 0.3
                var g = SIMD3<Float>(o.distance(to: q + SIMD3(e, 0, 0)) - o.distance(to: q - SIMD3(e, 0, 0)),
                                     o.distance(to: q + SIMD3(0, e, 0)) - o.distance(to: q - SIMD3(0, e, 0)),
                                     o.distance(to: q + SIMD3(0, 0, e)) - o.distance(to: q - SIMD3(0, 0, e)))
                if simd_length(g) < 1e-5 { continue }
                g = simd_normalize(g)
                let into = simd_dot(out, g)
                if into < 0 { out -= g * into }
                out += g * simd_length(dir) * min(1, (2 - d) / 4) * 0.6
                break
            }
        }
        return out
    }

    /// The way out of the path of a board on the move (rising in the net, falling, knocked) when it will reach the body
    /// within about half a second: across its path, away from its middle, never into the glass; nil when none threatens.
    static func dodge(_ scene: AquariumScene?, pos: SIMD3<Float>, reach: Float, L: Float) -> SIMD3<Float>? {
        guard let sc = scene else { return nil }
        let halfW = sc.tank.width / 2
        for o in sc.sleeveObstacles where o.falling && simd_length(o.velocity) > 3 {
            var d: Float = 1e4
            for k in 0...3 { d = min(d, o.distance(to: pos, ahead: Float(k) * 0.18)) }
            guard d - reach < 6 else { continue }
            let vh = simd_normalize(o.velocity)
            var away = pos - o.center
            away -= vh * simd_dot(away, vh)
            away.y *= 0.3
            if o.velocity.y < -3 { away.y = min(away.y, 0) }   // (albumfish r2: never up into a falling board's path)
            if simd_length(away) < 1e-3 { away = SIMD3(pos.x > 0 ? -1 : 1, 0, 0) }
            away = simd_normalize(away)
            if abs(pos.x) > halfW - 0.9 * L && away.x * pos.x > 0 { away.x = -away.x }
            if pos.z > -0.9 * L && away.z > 0 { away.z = -abs(away.z) - 0.3 }
            if pos.y > sc.tank.waterline - 0.9 * L && away.y > 0 { away.y = -0.3 }
            return simd_normalize(away)
        }
        return nil
    }

    // MARK: look development (AQ_MOTION_LOG)

    private static var least: [String: Float] = [:]
    private static var lastLog: [String: Double] = [:]

    /// The least clearance seen so far for `who` (one log line whenever a new low under 6 cm is reached, and one every
    /// 10 s with the running low).
    static func track(_ who: String, _ scene: AquariumScene?, pos: SIMD3<Float>, forward: SIMD3<Float>, halfLength: Float, reach: Float, t: Double) {
        guard AQMotionLog.on, !(scene?.sleeveObstacles.isEmpty ?? true) else { return }
        let c = clearance(scene, pos: pos, forward: forward, halfLength: halfLength, reach: reach)
        let low = least[who] ?? 1e4
        if t < 0.05 { least[who] = c; lastLog[who] = t; return }
        if c < low - 0.2 && c < 6 {
            least[who] = c
            AQMotionLog.write(t, who, String(format: "album clearance %.1f (reach %.1f) new low", c, reach), pos)
        }
        if t - (lastLog[who] ?? -100) > 10 {
            lastLog[who] = t
            AQMotionLog.write(t, who, String(format: "album clearance now %.1f low %.1f (reach %.1f)", c, min(low, c), reach), pos)
        }
    }

    /// Lowest point of a body against the bed (cm; negative: in the gravel): one line every 10 s with the running low.
    private static var lowBed: [String: Float] = [:]
    private static var lastBed: [String: Double] = [:]
    static func trackBed(_ who: String, gap: Float, pos: SIMD3<Float>, t: Double) {
        guard AQMotionLog.on else { return }
        if t < 0.05 { lowBed[who] = gap; lastBed[who] = t; return }
        let low = min(lowBed[who] ?? 1e4, gap)
        lowBed[who] = low
        if t - (lastBed[who] ?? -100) > 10 {
            lastBed[who] = t
            AQMotionLog.write(t, who, String(format: "bed gap now %.1f low %.1f", gap, low), pos)
        }
    }
}
