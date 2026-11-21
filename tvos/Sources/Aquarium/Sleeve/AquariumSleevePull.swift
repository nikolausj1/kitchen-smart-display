import Foundation
import simd

/// The pull exit (overnight build, Justin 2026-11-20: "The album just gets magically pulled out of the water quickly,
/// no hand, just like an invisible force is pulling it straight out of the water. It can leave water turbulence and
/// bubbles behind, like somebody actually did grab it and pull it out").
///
/// What happens, on a fixed 120 Hz step from the scene clock (the same song gives the same pull):
/// - the grip: a small tug (up a few millimetres, a jolt toward the room and back) that knocks a puff of silt and a
///   few grains off the bed along the edge it rests on;
/// - the rise: it accelerates straight up (about 280 cm/s^2 to about 125 cm/s). Held a little above its centre, it
///   swings from its lean toward hanging upright (a damped swing that overshoots once), the water's drag rocks it
///   about its face and its height (vortex shedding: a 2 to 3 Hz wobble that grows with its speed) and pushes it off
///   any stone it would brush;
/// - behind it: the air trapped under it escapes from where it lay (a burst, then a trickle for a few seconds),
///   mixed-size bubbles shed off its lower edge and faces swirl up its path in a counter-rotating pair, and fine silt
///   is drawn up off the bed into the wake; the fish see it as a moving net and get out of its way;
/// - the surface: a splash as its top edge breaks out, water streaming and dripping off its lower edges, a bigger
///   splash and a plume of air dragged under as the water closes behind it, drops falling back with small rings.
/// It leaves the top of the frame about a second and a half after the grip.
final class AquariumSleevePull {
    private(set) var active = false
    weak var album: AquariumSleeveDrop.Sleeve?
    private(set) var albumOut = false
    /// When the album was out of the water for good (the one-album gate), -1 before.
    private(set) var albumHiddenTime: Float = -1
    private(set) var startTime: Float = 0
    private(set) var invariantFaults = 0

    let tank: AquariumTankSpec
    let drops: AquariumAirDrops
    var sand: (Float, Float) -> Float = { _, _ in 0 }
    var hard: (SIMD3<Float>) -> Float = { _ in 1e3 }
    var siltImpact: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, Float) -> Void = { _, _, _, _ in }
    var siltPuff: (SIMD3<Float>, SIMD3<Float>, Float, Float) -> Void = { _, _, _, _ in }
    var grains: (SIMD3<Float>, SIMD3<Float>, Float, Int) -> Void = { _, _, _, _ in }
    var bubble: (SIMD3<Float>, SIMD3<Float>, Float) -> Void = { _, _, _ in }
    var plume: (SIMD3<Float>, SIMD3<Float>, Float, SIMD3<Float>, Int) -> Void = { _, _, _, _, _ in }
    var disturb: (SIMD3<Float>, Float) -> Void = { _, _ in }
    var splash: (AquariumSplash) -> Void = { _ in }
    var log = false

    // timing (clock seconds)
    private let tTug: Float = 0.55
    private var clock: Float = 0
    private var acc: Float = 0
    private var sceneTime: Float = 0
    private var rng = AquariumRandom(seed: 1)

    // the album
    private var half: Float = 23.5, thick: Float = 0.55
    private var x0 = SIMD3<Float>(repeating: 0), q0 = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
    private var rh = SIMD3<Float>(1, 0, 0), nh = SIMD3<Float>(0, 0, 1)
    private var lean0: Float = 0            // rad back from upright at rest
    private var p = SIMD3<Float>(repeating: 0), v = SIMD3<Float>(repeating: 0)
    private var tilt: Float = 0, tiltV: Float = 0      // forward of upright (rad), about rh
    private var roll: Float = 0, rollV: Float = 0      // about the face normal
    private var yaw: Float = 0, yawV: Float = 0        // about the vertical
    private var drift = SIMD2<Float>(0, 0)
    private var shedPhase: Float = 0
    private var shedRate: Float = 2.6
    private var vMax: Float = 125
    private var accel: Float = 280
    private var footLine: (SIMD3<Float>, SIMD3<Float>) = (.zero, .zero)
    private var crossedTop = false
    private var crossedAll = false
    private var leftBed = false
    private var disturbClock: Float = 0
    private var bubbleCarry: Float = 0
    private var trickleCarry: Float = 0
    private var dripCarry: Float = 0
    private var siltClock: Float = 0
    private var tick = 0

    /// The light over the tank and the clearance kept in front of it (cm).
    private let fixture: AquariumTank.Fixture
    private let laneMargin: Float = 2.0
    private var laneFault = false

    init(tank: AquariumTankSpec, drops: AquariumAirDrops) {
        self.tank = tank
        self.drops = drops
        fixture = AquariumTank.fixture(tank)
    }

    /// The album's backmost z (its face's corners, plus half its thickness) in pose `q` at the current centre.
    private func lowestZ(_ q: simd_quatf) -> Float {
        let pts = [SIMD3<Float>(-half, -half, 0), SIMD3(half, -half, 0), SIMD3(half, half, 0), SIMD3(-half, half, 0)].map { p + q.act($0) }
        return (pts.map(\.z).min() ?? p.z) - thick / 2
    }

    // MARK: the visit

    func start(album s: AquariumSleeveDrop.Sleeve, at time: Float, seed: UInt64, half: Float, thick: Float) {
        album = s
        self.half = half; self.thick = thick
        rng = AquariumRandom(seed: seed).fork("pull")
        active = true
        albumOut = false
        albumHiddenTime = -1
        startTime = time; sceneTime = time
        clock = 0; acc = 0; tick = 0
        crossedTop = false; crossedAll = false; leftBed = false; laneFault = false
        bubbleCarry = 0; trickleCarry = 0; dripCarry = 0; disturbClock = 0; siltClock = 0
        x0 = s.body.x; q0 = s.body.q
        p = x0; v = .zero
        let u0 = q0.act(SIMD3(0, 1, 0)), n0 = q0.act(SIMD3(0, 0, 1)), r0 = q0.act(SIMD3(1, 0, 0))
        var n = SIMD3<Float>(n0.x, 0, n0.z); n = simd_length(n) > 0.1 ? simd_normalize(n) : SIMD3(0, 0, 1)
        var r = SIMD3<Float>(r0.x, 0, r0.z); r = simd_length(r) > 0.1 ? simd_normalize(r) : SIMD3(1, 0, 0)
        nh = n; rh = r
        // lean back from upright (a flat album lies at about 90 degrees from upright)
        lean0 = Float.pi / 2 - asin(max(-1, min(1, u0.y)))
        tilt = 0; tiltV = 0
        roll = 0; rollV = 0; yaw = 0; yawV = 0
        drift = SIMD2(rng.range(-1, 1), rng.range(-0.4, 0.4)) * 3
        shedPhase = rng.range(0, 6.283)
        shedRate = rng.range(2.2, 3.0)
        vMax = rng.range(115, 135)
        accel = rng.range(250, 310)
        // the edge it rests on (the lowest one), on the bed
        let cs = corners()
        let order = (0..<4).sorted { cs[$0].y < cs[$1].y }
        let a = cs[order[0]], b = cs[order[1]]
        footLine = (SIMD3(a.x, sand(a.x, a.z), a.z), SIMD3(b.x, sand(b.x, b.z), b.z))
        if log { print(String(format: "  pull: album %d at (%.1f, %.1f, %.1f), lean %.0f deg from upright, t=%.2f", s.id, x0.x, x0.y, x0.z, lean0 * 180 / .pi, time)) }
    }

    private func corners() -> [SIMD3<Float>] {
        guard let b = album?.body else { return [] }
        return [SIMD3<Float>(-half, -half, 0), SIMD3(half, -half, 0), SIMD3(half, half, 0), SIMD3(-half, half, 0)].map { b.world($0) }
    }

    /// Advance to scene time `time` in fixed 1/120 s steps.
    func update(time: Float) {
        guard active else { if time > sceneTime { sceneTime = time }; return }
        let h: Float = 1.0 / 120
        if time < sceneTime { return }
        acc += time - sceneTime
        sceneTime = time
        var n = 0
        while acc >= h && n < 2400 && active {
            acc -= h; n += 1
            step(h, now: sceneTime - acc)
        }
        if n == 2400 { acc = 0 }
    }

    private func pose() -> simd_quatf {
        // back to its lean at tilt = -lean0; upright at 0; forward beyond
        let qt = simd_quatf(angle: lean0 + tilt, axis: rh) * q0
        let nNow = qt.act(SIMD3(0, 0, 1))
        let qr = simd_quatf(angle: roll, axis: nNow) * qt
        return simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * qr
    }

    private func step(_ dt: Float, now: Float) {
        guard let s = album else { active = false; return }
        tick += 1
        clock += dt
        let wl = tank.waterline
        let b = s.body
        let prevX = b.x
        if clock < tTug {
            // the grip: a tug, the album rocks on its edge
            let u = clock / tTug
            let jolt = sin(min(1, u * 3.2) * Float.pi) * (1 - u)
            tilt = -lean0 + 0.025 * jolt
            p = x0 + SIMD3(0, 0.55 * jolt, 0) + nh * (0.35 * jolt)
            if tick == 6 {
                let out = nh
                siltImpact(footLine.0, footLine.1, out, 0.45)
                grains((footLine.0 + footLine.1) * 0.5, out, 9, 5)
                disturb(x0, 0.5)
            }
        } else {
            let t = clock - tTug
            // straight up: accelerate to the top speed, a little slower while it breaks the surface (the water's weight)
            let cs = corners()
            let lowY = cs.map(\.y).min() ?? p.y
            let hiY = cs.map(\.y).max() ?? p.y
            let breaking = hiY > wl && lowY < wl
            // net-3: once its top is out the lift eases (a hand slows as the weight comes clear of the water), so the
            // album is seen leaving the top of the picture whole, not gone from one frame to the next
            let outFrac = max(0, min(1, (hiY - wl) / 20))
            let target = (breaking ? vMax * 0.8 : vMax) * (1 - 0.55 * outFrac)
            if v.y < target { v.y = min(target, v.y + accel * dt) } else { v.y += (target - v.y) * min(1, dt * 5) }
            // a slight drift, settling
            let d = drift * exp(-t * 1.5)
            v.x = rh.x * d.x + nh.x * d.y
            v.z = rh.z * d.x + nh.z * d.y
            p += v * dt
            // the swing toward hanging upright (held a little above its centre), a touch forward with speed (drag
            // on the lower half), overshooting once
            let sp = simd_length(v)
            let tiltTarget = min(0.14, sp * 0.001)
            tiltV += (-38 * (tilt - tiltTarget) - 7.5 * tiltV) * dt
            tilt += tiltV * dt
            // vortex shedding: a rock about the face and the height, growing with the speed (under water only)
            let under = lowY < wl
            shedPhase += dt * shedRate * 2 * .pi * (0.4 + 0.6 * min(1, sp / 100))
            let kick: Float = under ? min(1, sp / 110) : 0
            rollV += (-30 * roll - 4 * rollV + kick * 2.2 * sin(shedPhase)) * dt
            roll += rollV * dt
            yawV += (-22 * yaw - 3.5 * yawV + kick * 1.8 * sin(shedPhase * 0.5 + 1.3)) * dt
            yaw += yawV * dt
            // album fixture (overnight): the lift comes forward into the open strip in front of the light as it
            // rises (the way a hand lifting it out draws it toward the room), so no part of it is behind the bar's
            // front face once it is near the bar's height. Eased in while under water; exact from just below the bar
            let need = fixture.laneBack(laneMargin) - lowestZ(pose())
            if need > 0 {
                let nearBar = hiY > fixture.yBottom - laneMargin - 6
                p.z += nearBar ? need : need * min(1, dt * 7)
            }
        }
        var q = pose()
        // never into the bed, never through the glass, off any stone it would brush
        do {
            let pts = [SIMD3<Float>(-half, -half, 0), SIMD3(half, -half, 0), SIMD3(half, half, 0), SIMD3(-half, half, 0)].map { p + q.act($0) }
            var low: Float = 1e3
            var front: Float = -1e3, back: Float = 1e3, left: Float = 1e3, right: Float = -1e3
            for c in pts {
                low = min(low, c.y - sand(c.x, c.z) - thick / 2 - 0.1)
                front = max(front, c.z); back = min(back, c.z); left = min(left, c.x); right = max(right, c.x)
            }
            if low < 0 { p.y -= low }
            if front > -0.8 { p.z -= front + 0.8 }
            if back < -tank.depth + 0.8 { p.z += -tank.depth + 0.8 - back }
            if left < -tank.width / 2 + 0.8 { p.x += -tank.width / 2 + 0.8 - left }
            if right > tank.width / 2 - 0.8 { p.x -= right - (tank.width / 2 - 0.8) }
            if tick % 2 == 0 && p.y - half < tank.waterline {
                // stone and wood: sample the plate, step out along the field's gradient where it is touching
                for l in [SIMD3<Float>(-half, half, 0), SIMD3(0, half, 0), SIMD3(half, half, 0), SIMD3(-half, 0, 0), SIMD3(half, 0, 0),
                          SIMD3(-half, -half, 0), SIMD3(0, -half, 0), SIMD3(half, -half, 0), SIMD3(0, 0, 0)] {
                    let w = p + q.act(l)
                    let dd = hard(w)
                    guard dd < thick / 2 + 0.4 else { continue }
                    let e: Float = 0.6
                    var g = SIMD3<Float>(hard(w + SIMD3(e, 0, 0)) - dd, hard(w + SIMD3(0, e, 0)) - dd, hard(w + SIMD3(0, 0, e)) - dd)
                    g = simd_length(g) > 1e-5 ? simd_normalize(g) : nh
                    p += g * (thick / 2 + 0.4 - dd)
                }
            }
            q = pose()
        }
        b.x = p; b.q = q
        b.v = (p - prevX) / dt; b.w = .zero
        // (the lane check: any of it at the bar's height and behind its front face is a fault, logged once a pull)
        if !laneFault {
            let pts = [SIMD3<Float>(-half, -half, 0), SIMD3(half, -half, 0), SIMD3(half, half, 0), SIMD3(-half, half, 0)].map { p + q.act($0) }
            if let w = pts.first(where: { fixture.intrusion($0, margin: 0) > 0 }) {
                laneFault = true; invariantFaults += 1
                print(String(format: "Aquarium: INVARIANT the pulled album meets the light at (%.1f, %.1f, %.1f), t=%.2f", w.x, w.y, w.z, now))
            }
        }
        effects(s, dt: dt, now: now)
        // out of the top of the frame: done
        let lowY = corners().map(\.y).min() ?? p.y
        if lowY > wl + 0.5 && albumHiddenTime < 0 { albumHiddenTime = now }
        if lowY > tank.height + 6 {
            albumOut = true
            active = false
            if log { print(String(format: "  pull: album %d out of the frame t=%.2f (%.2f s)", s.id, now, now - startTime)) }
        }
        if clock > 12 && active {
            invariantFaults += 1
            print(String(format: "Aquarium: INVARIANT the pull ran 12 s with the album still in view (t=%.2f)", now))
            albumOut = true; active = false
        }
    }

    private func count(_ x: Float) -> Int {
        guard x > 0, x.isFinite else { return 0 }
        let n = floor(min(x, 60)); return Int(n) + (rng.unit() < x - n ? 1 : 0)
    }

    private func bubbleRadius() -> Float {
        let u = rng.unit()
        return u < 0.35 ? rng.range(0.02, 0.06) : (u < 0.72 ? rng.range(0.06, 0.16) : (u < 0.93 ? rng.range(0.16, 0.34) : rng.range(0.34, 0.6)))
    }

    private func effects(_ s: AquariumSleeveDrop.Sleeve, dt: Float, now: Float) {
        let b = s.body
        let wl = tank.waterline
        let cs = corners()
        let lowY = cs.map(\.y).min()!, hiY = cs.map(\.y).max()!
        let rising = clock >= tTug
        let sp = simd_length(b.v)
        // the air that was trapped under it: a burst as it leaves the bed, then a trickle from where it lay
        let restMid = (footLine.0 + footLine.1) * 0.5
        let restAlong = footLine.1 - footLine.0
        if rising && !leftBed {
            leftBed = true
            for _ in 0..<170 {
                let f = rng.unit()
                let at = footLine.0 + restAlong * f + nh * rng.range(-3, 6) + SIMD3(0, rng.range(0.2, 2), 0)
                bubble(at, SIMD3(rng.gauss() * 4, rng.range(4, 18), rng.gauss() * 4), bubbleRadius())
            }
            // the silt under and along it lifts into the space it leaves (two-sided: the water rushes in from both)
            siltImpact(footLine.0, footLine.1, nh, 0.7)
            disturb(restMid, 0.7)
        }
        if rising {
            let tt = clock - tTug
            let rate: Float = 110 * exp(-tt / 1.8)
            trickleCarry += rate * dt
            while trickleCarry >= 1 {
                trickleCarry -= 1
                let at = footLine.0 + restAlong * rng.unit() + nh * rng.range(-2, 5)
                bubble(SIMD3(at.x, sand(at.x, at.z) + 0.3, at.z), SIMD3(rng.gauss() * 2, rng.range(2, 10), rng.gauss() * 2),
                       rng.unit() < 0.55 ? rng.range(0.03, 0.1) : rng.range(0.1, 0.3))
            }
            // fine silt drawn up into the wake while the album is still near the bed
            siltClock -= dt
            if siltClock <= 0 && lowY - restMid.y < 30 && tt < 1.4 {
                siltClock = 0.03
                let at = footLine.0 + restAlong * rng.unit() + nh * rng.range(-4, 8)
                siltPuff(SIMD3(at.x, sand(at.x, at.z) + 0.8, at.z), SIMD3(rng.gauss() * 4, rng.range(10, 26), rng.gauss() * 4) + nh * rng.range(-3, 5),
                         rng.range(1.4, 2.8), rng.range(0.35, 0.7))
            }
        }
        // the wake: bubbles shed off the lower edge and the faces, swirling up its path in a counter-rotating pair
        if rising && lowY < wl - 0.5 && sp > 15 {
            bubbleCarry += min(800, sp * 6) * dt
            let n = b.normal, r = b.right, up = b.up
            while bubbleCarry >= 1 {
                bubbleCarry -= 1
                let lx = rng.range(-1, 1) * half
                let ly: Float = rng.unit() < 0.6 ? -half + rng.range(0, 3) : rng.range(-1, 0.4) * half
                let face: Float = rng.unit() < 0.5 ? 1 : -1
                let at = b.x + r * lx + up * ly + n * (face * (thick / 2 + 0.3))
                guard at.y < wl - 0.3 else { continue }
                // the swirl: round the path's axis, one way on each side of it
                let side: Float = lx >= 0 ? 1 : -1
                let swirl = simd_normalize(simd_cross(SIMD3(0, 1, 0), r * side) + SIMD3(1e-4, 0, 0)) * rng.range(6, 18) * side
                let vel = b.v * rng.range(0.15, 0.5) + swirl + r * (side * rng.range(2, 8)) + SIMD3(rng.gauss(), rng.gauss(), rng.gauss()) * 4
                bubble(at, vel, bubbleRadius())
            }
            disturbClock -= dt
            if disturbClock <= 0 { disturbClock = 0.15; disturb(b.x, 0.7) }
        }
        // the surface
        if rising && !crossedTop && hiY > wl && b.v.y > 0 {
            crossedTop = true
            let top = cs.max { $0.y < $1.y }!
            splash(AquariumSplash(x: top.x, z: top.z, strength: 0.75, entering: false))
        }
        if crossedTop && !crossedAll && lowY > wl {
            crossedAll = true
            splash(AquariumSplash(x: b.x.x, z: b.x.z, strength: 1.1, entering: false))
            disturb(SIMD3(b.x.x, wl - 2, b.x.z), 0.8)
            // the water closing in behind it drags air under
            plume(SIMD3(b.x.x, wl - 1.2, b.x.z), rh, half * 1.4, SIMD3(0, -26, 0), 110)
        }
        if hiY > wl {
            // water streaming off the lower edges, then dripping (most from the lowest corner)
            var lo = 0
            for i in 1..<4 where cs[i].y < cs[lo].y { lo = i }
            let lp = cs[lo]
            let outFor = max(0, lp.y - wl)
            let crossing = lp.y < wl + 0.5
            let rate: Float = crossing ? 320 : 200 * exp(-outFor / 14)
            dripCarry += rate * dt
            while dripCarry >= 1 {
                dripCarry -= 1
                let e = rng.unit() < 0.5 ? (lo + 1) % 4 : (lo + 3) % 4
                let tt = pow(rng.unit(), 2.2)
                let at = lp + (cs[e] - lp) * tt * 0.9
                guard at.y > wl + 0.2 else { continue }
                drops.emit(p: at + b.normal * (rng.unit() < 0.5 ? 0.3 : -0.3),
                           v: b.v * rng.range(0.55, 0.85) + SIMD3(rng.gauss() * 3, rng.range(-8, 0), rng.gauss() * 3),
                           r: rng.unit() < 0.25 ? rng.range(0.16, 0.3) : rng.range(0.06, 0.16))
            }
        }
    }

    // MARK: published

    /// The fish read the rising album as a net coming through (its plate as the hoop, no bag), so they get out of
    /// its way and flinch from its path. nil before it rises and once it is out of the water.
    var state: AquariumNetState? {
        guard active, clock >= tTug - 0.15, let b = album?.body, b.x.y - half < tank.waterline else { return nil }
        return AquariumNetState(phase: .lifting, phaseTime: clock - tTug, hoopCenter: b.x, hoopOrientation: b.q,
                                hoopHalf: SIMD2(half, half), bagDepth: 2, velocity: b.v, catchPlan: .none, releaseTime: 0)
    }

    /// Clear for the new album: the old one is out of the water (or out of the frame). Fallback 12 s.
    func clearForDrop(targetX: Float?) -> Bool {
        if sceneTime - startTime > 12 { return true }
        guard active || albumHiddenTime >= 0 else { return true }
        // (a beat after it is out, so the wake it leaves is seen before the next one comes down)
        return albumHiddenTime >= 0 && sceneTime - albumHiddenTime > 1.5
    }
}
