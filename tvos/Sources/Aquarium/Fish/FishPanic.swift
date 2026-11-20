import Foundation
import simd

// Tap the glass, round 5: the small pieces the fish brains share to bolt for cover when someone knocks
// (the model is AquariumHide.swift: the fright clock and the hide map).
//
//   - `FishPanic.id`: a stable id for an animal (from its label, the same on every run) for the clock and the claims;
//   - `FishTapWatch`: picks the knocks out of the scene's disturbances and hands each one over when its flinch reaches
//     the animal (the sweep through the water), so a stepped, seeked or replayed scene sees the same thing;
//   - `FishHide`: one animal's hide, from the bolt to the release. The brain asks `intent(for:)` while `active` and
//     calls `end()` when `holding` turns false; the animal then goes back to whatever it was doing.

enum FishPanic {
    /// FNV-1a over the label: a stable id (Swift's own hashing is seeded per run).
    static func id(_ label: String) -> Int {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in label.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        return Int(truncatingIfNeeded: h & 0x7fff_ffff)
    }
}

extension FishPanic {
    /// The C-start's snap: the body is swung most of the way toward `dir` at once (a real fast start turns in a few
    /// hundredths of a second; the gaits' own turning is gentle and took the first second of the bolt).
    static func kick(_ m: inout FishMotor, toward dir: SIMD3<Float>) {
        guard simd_length(dir) > 1e-4 else { return }
        let err = aqWrap(atan2(-dir.z, dir.x) - m.yaw)
        m.yaw = aqWrap(m.yaw + 0.7 * err)
        m.yawRate = 0
    }

    /// Is the straight swim from a to b clear of rock and wood by `margin` (a body's half thickness)? The last stretch
    /// is allowed to close in: cover behind a stone is by definition close to it.
    static func clearPath(_ scene: AquariumScene, from a: SIMD3<Float>, to b: SIMD3<Float>, margin: Float) -> Bool {
        guard let hs = scene.hardscape else { return true }
        let d = simd_length(b - a)
        let n = max(2, Int(d / 2))
        for k in 1..<n {
            let u = Float(k) / Float(n)
            let m = u < 0.75 ? margin : max(1.2, margin * (1 - u) * 4)
            if hs.distance(to: a + (b - a) * u) < m { return false }
        }
        return true
    }

    /// A hidden spot the animal can really use. The hide map's own `hideSpot` knows nothing of the animal: its best spot
    /// may be somewhere the animal's body cannot go (a 31 cm lionfish cannot reach the back wall), behind a rock the
    /// straight swim cannot pass, or hide only the animal's centre. So this scores the map's spots like `hideSpot`
    /// (close, deep, away from the knock, spread over claims) but keeps those inside the animal's own bounds (`inset`
    /// from the walls, above `minY`), with room for the body (`clearance` from rock), reachable in a straight line,
    /// and for the first that pass, with its nose, tail and flanks hidden too (`length` > 0). A tank with little
    /// cover has none of these for a big fish: then the requirements relax in two steps (the whole body hidden, then
    /// the room around it and the clear way), and nil only when the map has nothing in reach at all.
    static func reachableSpot(_ scene: AquariumScene, from p: SIMD3<Float>, band: ClosedRange<Float>, reach: Float, claim: Int,
                              margin: Float, length: Float = 0, inset: Float = 0, minY: Float = 0, clearance: Float = 0,
                              wholeBody: Bool = false, tall: Bool = false) -> SIMD3<Float>? {
        scene.buildHideMap(budget: .max)
        let map = scene.tapGlassState.hideMap
        let knock = scene.tapGlassState.fright?.tap.knock
        let tank = scene.tank
        var cands: [(Int, Float)] = []
        for (i, s) in map.spots.enumerated() where band.contains(s.aboveSand) {
            let q = s.position
            guard abs(q.x) <= tank.width / 2 - inset, q.z >= -tank.depth + inset, q.z <= -inset * 0.6, q.y >= minY else { continue }
            let d = simd_length(q - p)
            if d > reach { continue }
            var score = d - 14 * s.depth
            if let k = knock {
                let toSpot = q - p, toKnock = k - p
                let lk = simd_length(toKnock)
                // (a big fish takes cover on the knocked side too: only a nudge toward the far side)
                let kw: Float = wholeBody ? 0.2 : 1
                if lk > 1e-3, d > 1e-3 { score += 18 * kw * max(0, simd_dot(toSpot / d, toKnock / lk)) }
                score -= 0.12 * kw * simd_length(q - k)
            }
            score += 30 * Float(map.claims[i] ?? 0)      // (a school spreads over several spots; two fish never share one)
            cands.append((i, score))
        }
        cands.sort { $0.1 < $1.1 }
        func pick(length: Float, clearance: Float, margin: Float) -> Int? {
            var best: (Int, Int)?
            var need = 5
            for (i, _) in cands.prefix(wholeBody ? 400 : 80) {
                let q = map.spots[i].position
                // room for the body: a spot tight against the rock only pushes a big fish back out into view
                if clearance > 0, let hs = scene.hardscape, hs.distance(to: q) < clearance { continue }
                guard clearPath(scene, from: p, to: q, margin: margin) else { continue }
                var hidden = 5
                if length > 0 {
                    var a = q - p; a.y = 0
                    a = simd_length(a) > 1e-3 ? simd_normalize(a) : SIMD3(1, 0, 0)
                    let side = SIMD3<Float>(-a.z, 0, a.x)
                    var pts = [a * 0.4 * length, -a * 0.4 * length, side * 0.25 * length, -side * 0.25 * length]
                    if wholeBody { pts += [SIMD3(0, (tall ? 0.32 : 0.14) * length, 0), SIMD3(0, -(tall ? 0.32 : 0.14) * length, 0)] }
                    hidden = pts.filter { scene.hiddenFromCouch(q + $0) }.count + 1
                    if wholeBody { need = pts.count + 1 }
                }
                if hidden > (best?.1 ?? 0) { best = (i, hidden) }
                if hidden >= need { break }
            }
            if wholeBody, let b = best, b.1 < need { return nil }
            return best?.0
        }
        if wholeBody {
            guard let i = pick(length: length, clearance: clearance * 0.6, margin: margin * 0.7) else { return nil }
            scene.tapGlassState.hideMap.claims[i, default: 0] += 1
            return map.spots[i].position
        }
        guard let i = pick(length: length, clearance: clearance, margin: margin)
                ?? pick(length: 0, clearance: clearance, margin: margin)
                ?? pick(length: 0, clearance: clearance * 0.4, margin: margin * 0.5) else { return nil }
        scene.tapGlassState.hideMap.claims[i, default: 0] += 1
        return map.spots[i].position
    }
}

/// The glass taps among the scene's disturbances, each handed over once, when it reaches the animal.
struct FishTapWatch {
    private var seen = Set<Double>()
    private var queue: [AquariumDisturbance] = []

    mutating func reset() { seen.removeAll(); queue.removeAll() }

    mutating func ingest(_ ds: [AquariumDisturbance]) {
        for d in ds where d.glassTap != nil && !seen.contains(d.time) {
            seen.insert(d.time)
            queue.append(d)
        }
    }

    /// The earliest knock whose flinch has reached `p` by scene time `t` (removed from the queue).
    mutating func next(at t: Double, position p: SIMD3<Float>) -> AquariumDisturbance? {
        guard !queue.isEmpty else { return nil }
        var best = -1
        var bestTime = Double.greatestFiniteMagnitude
        for (i, d) in queue.enumerated() {
            let arrive = d.felt(at: p).time
            if arrive <= t && arrive < bestTime { best = i; bestTime = arrive }
        }
        return best >= 0 ? queue.remove(at: best) : nil
    }
}

/// The bolt itself, scripted: a fast start along the straight way to the spot, slowing into it, then held there. A
/// real fish covers the 30 to 50 cm in about a second; the gaits' own thrust and turning took three to five (they
/// overshoot, circle and are pushed about by the territory rules), so the position follows this curve and the motor
/// only animates the swim (the line-up of the look-development tools pins fish the same way).
struct FishBolt {
    let from: SIMD3<Float>
    let to: SIMD3<Float>
    let dur: Float
    var t: Float = 0
    var done: Bool { t >= dur }

    init(from: SIMD3<Float>, to: SIMD3<Float>) {
        self.from = from; self.to = to
        dur = max(0.6, min(1.3, simd_length(to - from) / 50))
    }

    /// One step along the curve: where it is now and how fast it moves.
    mutating func advance(_ h: Float) -> (pos: SIMD3<Float>, vel: SIMD3<Float>) {
        t += h
        let u = min(1, t / dur)
        let e = 1 - pow(1 - u, 2.4)
        let de: Float = u < 1 ? 2.4 * pow(1 - u, 1.4) / dur : 0
        return (from + (to - from) * e, (to - from) * de)
    }

    mutating func drive(_ m: inout FishMotor, _ h: Float) {
        let r = advance(h)
        m.pos = r.pos; m.vel = r.vel
    }
}

/// One animal's hide: where it is bolting to, and the clock it holds there by.
struct FishHide {
    let id: Int
    let boldness: Float
    private(set) var spot: SIMD3<Float>?
    private(set) var bolt: FishBolt?
    private(set) var inMurk = false
    var murk: Float = 0
    private(set) var since: Double = 0
    var active: Bool { spot != nil }

    init(label: String, salt: Int = 0) {
        id = FishPanic.id(label) &+ salt &* 7919
        boldness = AquariumScene.boldness(id: id)
    }

    /// The knock reached the animal at `p`: choose cover. `band`: the heights above the sand it may hide at; `reach`:
    /// how far it will swim. Nothing hidden in reach: the far back corner, low (the old behaviour).
    mutating func start(scene: AquariumScene, from p: SIMD3<Float>, band: ClosedRange<Float>, reach: Float = 80, bodyLength: Float,
                        inset: Float? = nil, minY: Float = 0, tall: Bool = false, at t: Double) {
        since = t
        let c = FishPanic.cover(scene, from: p, band: band, reach: reach, claim: id, length: bodyLength, tall: tall,
                                inset: inset ?? 0.5 * bodyLength, minY: minY)
        spot = c.spot
        inMurk = c.murk
        bolt = FishBolt(from: p, to: spot!)
    }

    /// The fade (a `FishShade` multiply) while it holds in the murk at the back; eases off when it comes out.
    mutating func stepMurk(position p: SIMD3<Float>, scene: AquariumScene?, dt: Float) {
        guard let sc = scene else { return }
        FishPanic.murkStep(&murk, hiding: active, inMurk: inMurk, atBack: p.z < -sc.tank.depth + 0.8 * 15 + 12, dt: dt)
    }

    /// Per step, right after the motor's own step: the scripted position and velocity.
    mutating func drive(_ m: inout FishMotor, _ h: Float) { bolt?.drive(&m, h) }

    /// Still frightened (the shared clock says stay in cover)?
    func holding(scene: AquariumScene?, at t: Double) -> Bool {
        scene?.isFrightened(id: id, boldness: boldness, at: t) ?? false
    }

    mutating func end() { spot = nil; bolt = nil }

    /// Has it reached the spot (within `r`)?
    func arrived(_ p: SIMD3<Float>, within r: Float) -> Bool {
        guard let s = spot else { return false }
        return simd_length(s - p) < r
    }

    /// What the motor animates while the bolt carries it: tail beats toward the spot, then still.
    func intent(for m: FishMotor) -> FishIntent {
        var it = FishIntent()
        guard let s = spot else { return it }
        let to = s - m.pos, d = simd_length(to)
        it.direction = d > 1e-3 ? to / d : m.forward
        if let b = bolt, !b.done {
            it.speed = 4 * m.L
            it.gait = .burstCoast
            it.urgency = 1
        } else {
            it.speed = 0
            it.gait = .hover
        }
        return it
    }

    /// Where its flinch turns it: the way to the spot.
    func awayYaw(from p: SIMD3<Float>) -> Float {
        guard let s = spot else { return 0 }
        let to = s - p
        return atan2(-to.z, to.x)
    }
}

/// Where a big animal hides: a spot that hides its whole body from the couch (nose, tail, flanks, top and bottom of a
/// tall disc) if the tank has one in reach, taking cover on the knocked side too; else the murk at the back (low, against
/// the back glass), where it holds darkened by its own fade (`FishShade`, the look the visitors leave by) and comes back
/// out of the dark when the clock releases it.
struct FishCover {
    var spot: SIMD3<Float>
    var murk: Bool
}

extension FishPanic {
    static func cover(_ scene: AquariumScene, from p: SIMD3<Float>, band: ClosedRange<Float>, reach: Float, claim: Int, length: Float,
                      tall: Bool = false, inset: Float, minY: Float = 0, clearance: Float? = nil) -> FishCover {
        if let s = reachableSpot(scene, from: p, band: band, reach: reach, claim: claim, margin: 0.3 * length, length: length, inset: inset,
                                 minY: minY, clearance: clearance ?? 0.25 * length, wholeBody: true, tall: tall) {
            return FishCover(spot: s, murk: false)
        }
        let kx = scene.fright?.tap.knock.x ?? 0
        let w = scene.tank.width / 2 - inset
        let x = max(-w, min(w, p.x * 0.7 + (kx > 0 ? -1 : 1) * 12 * Float(claim & 3)))
        let z = -scene.tank.depth + max(inset, 0.3 * length)
        let y = max(minY, scene.sandHeight(x: x, z: z) + max(band.lowerBound, 0.5 * length) + 2)
        return FishCover(spot: SIMD3(x, y, z), murk: true)
    }

    /// The fade while hiding: in the murk it closes over the animal once it is at the back; otherwise none.
    static func murkStep(_ murk: inout Float, hiding: Bool, inMurk: Bool, atBack: Bool, dt: Float) {
        // (overnight motion pass: only a little shade at the back glass; a fish never fades out in open water)
        let target: Float = hiding && inMurk ? (atBack ? 0.35 : 0) : 0
        murk += max(-dt * 0.45, min(dt * 0.5, target - murk))
    }
}
