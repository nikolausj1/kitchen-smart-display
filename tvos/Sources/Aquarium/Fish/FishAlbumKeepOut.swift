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
        let r = reach + 1
        var moved: Float = 0
        for _ in 0..<3 {
            var worst: Float = 0, n = SIMD3<Float>.zero, hit: AquariumMovingObstacle? = nil, hitQ = pos
            for o in obs {
                for s: Float in [-1, -0.5, 0, 0.5, 1] {
                    let q = pos + forward * (s * halfLength)
                    // (a falling or moving board is met where it will be a quarter second on, so the fish clears out of
                    // its way before it arrives instead of being run through)
                    let d = o.falling ? min(o.distance(to: q), o.distance(to: q, ahead: 0.25), o.distance(to: q, ahead: 0.4)) : o.distance(to: q)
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
            // caught between the board and the front glass (or the gravel), the way out along the normal is shut: it
            // darts out sideways along the board instead, toward its nearer edge, half a centimetre a tick
            let np = pos + n * (-worst + 0.02)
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
                    pos += way * 0.4 + n * min(-worst, 0.25)
                    moved += 0.4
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
                let step: Float = 0.35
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
            moved += -worst
            let vn = simd_dot(vel, n); if vn < 0 { vel -= n * vn }
        }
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
