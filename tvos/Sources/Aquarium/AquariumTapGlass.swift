import Foundation
import simd

// Tap the glass (round 4, docs/designs/aquarium-tap-the-glass.md). Someone knocks on the TV (a Zigbee vibration
// sensor on its frame, through Home Assistant and the hub), or picks "Tap the Glass" in Settings, and the tank does
// what a real tank does when someone knocks on it:
//
//   - every animal startles at once, nearest the knock first, the flinch sweeping across the tank in a few hundred
//     ms (`AquariumGlassTap.sweepSpeed`); each one fast-starts away from the struck glass. This is the ordinary
//     disturbance machinery: ONE `AquariumDisturbance` whose `glassTap` is set. Readers that ask
//     `d.felt(at: position)` per animal (the tetras, the angelfish, the gouramis, the pleco, the puffer, the bottom
//     crew, the reef) get a point startle just behind each animal; a reader that does not still sees a point
//     startle at the knock;
//   - so the schools bolt for their refuge on the far side, shy fish hide longest (their own fear time constants),
//     the puffer may puff, the crayfish freezes or tail-flips, the shrimp flick, the snail clamps, the anemones and
//     the feather dusters pull in, and everyone comes back warily over the next 20 to 60 s by boldness;
//   - a faint ring of fine ripples runs out over the surface from the struck pane, and the tall plants shiver as
//     the vibration passes them;
//   - round 5 (AquariumHide.swift): every knock is a full scare, whatever its strength (the sensor cannot tell a light
//     tap from a firm one, and a light tap should do it). Every animal bolts into cover, holds 6 to 8 s, the bold peek
//     out first and the rest follow over 20 to 30 s. A knock while they hide restarts the clock (no habituation: it
//     was in round 4, and a run of knocks made the reaction too weak to see).
//
// Deterministic: the knock happens at the scene time given (or at the last update's time), and the plant shiver is
// a function of scene time. The app calls it on the render thread before the frame's update (AquariumDirector).

/// The knocks the scene remembers (habituation) and the plant shiver in flight. Owned by `AquariumScene`.
struct AquariumTapGlassState {
    struct Knock { var time: Double; var strength: Float; var tap: AquariumGlassTap }
    var knocks: [Knock] = []
    /// The tall stems that shiver (chosen once, the first time a knock needs them).
    var shiverStems: [AquariumStemObstacle]?
    /// Round 5: the last knock (the fright clock) and the hide map (AquariumHide.swift).
    var fright: AquariumFright?
    var hideMap = AquariumHideMap()
}

extension AquariumScene {
    /// How fast the flinch sweeps through the tank from the knock (cm/s): the far end of the 144 cm tank about
    /// 0.35 s after the struck end.
    public static let tapSweepSpeed: Float = 420

    /// Knock on the glass. `strength` 0 (barely) ... 1 (a firm knuckle rap); `side` is the pane that was struck
    /// (`.unknown` is treated as the middle of the front glass). `time` defaults to the last update's time; the
    /// render tool passes its own. Returns the strength the animals feel after habituation.
    @discardableResult
    public func tapGlass(side: AquariumGlassSide, strength: Float, at time: TimeInterval? = nil) -> Float {
        let now = time ?? lastUpdateTime ?? 0
        guard strength > 0.01 else { return 0 }
        // round 5: every knock is a full scare (no strength grading, no habituation; see the header)
        let s0: Float = 1
        let felt: Float = 1
        tapGlassState.knocks.removeAll { now - $0.time > 120 || $0.time > now }
        let tap = AquariumScene.glassTap(side: side, tank: tank)
        tapGlassState.knocks.append(.init(time: now, strength: s0, tap: tap))
        startFright(time: now, tap: tap)
        var d = AquariumDisturbance(position: tap.knock, strength: felt, time: now)
        d.glassTap = tap
        disturb(d)
        // a faint ring of fine ripples from the struck pane (the surface and the caustics both show them)
        if let c = caustics {
            let cx = max(-tank.width / 2 + 2, min(tank.width / 2 - 2, tap.knock.x))
            let cz = max(-tank.depth + 2, min(-2, tap.knock.z))
            let amp = 0.0025 + 0.007 * felt
            c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(cx, cz), t0: Float(now), amp: amp, k: 4.2, speed: 30, decay: 1.1, width: 0.8))
            c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(cx, cz), t0: Float(now) + 0.09, amp: amp * 0.6, k: 5.4, speed: 34, decay: 1.4, width: 0.7))
        }
        return felt
    }

    /// Where each pane is struck and which way is into the tank (true cm).
    static func glassTap(side: AquariumGlassSide, tank: AquariumTankSpec) -> AquariumGlassTap {
        let y = tank.waterline * 0.5
        switch side {
        case .left:
            return AquariumGlassTap(side: side, knock: SIMD3(-tank.width / 2 + 0.5, y, -tank.depth * 0.35), inward: SIMD3(1, 0, 0), sweepSpeed: tapSweepSpeed)
        case .right:
            return AquariumGlassTap(side: side, knock: SIMD3(tank.width / 2 - 0.5, y, -tank.depth * 0.35), inward: SIMD3(-1, 0, 0), sweepSpeed: tapSweepSpeed)
        case .front, .unknown:
            return AquariumGlassTap(side: side, knock: SIMD3(0, y, -0.5), inward: SIMD3(0, 0, -1), sweepSpeed: tapSweepSpeed)
        }
    }

    /// Per update, before the plants: the tall stems shiver as the vibration passes them (a short alternating push
    /// held for a quarter second; the plant springs ring it down).
    func stepTapGlass(time: TimeInterval) {
        stepHideMap()
        guard let last = tapGlassState.knocks.last, time - last.time < 1.2, time >= last.time else { return }
        if tapGlassState.shiverStems == nil {
            let stems = stemObstacles.filter { $0.height > 12 }.sorted { $0.height > $1.height }
            // spread over the tank: the tallest, then any at least 18 cm from those already picked
            var pick: [AquariumStemObstacle] = []
            for s in stems where pick.count < 5 && pick.allSatisfy({ simd_length(SIMD2($0.base.x - s.base.x, $0.base.z - s.base.z)) > 18 }) { pick.append(s) }
            tapGlassState.shiverStems = pick
        }
        for k in tapGlassState.knocks where time - k.time < 1.2 && time >= k.time {
            for st in tapGlassState.shiverStems ?? [] {
                let mid = st.base + SIMD3(0, st.height * 0.6, 0)
                let a = Float(time - k.time) - simd_length(mid - k.tap.knock) / k.tap.sweepSpeed
                guard a >= 0, a < 0.25 else { continue }
                let flip: Float = sin(2 * .pi * 11 * a) >= 0 ? 1 : -1
                // small: a tremor in the leaves, not a body pushing through them (a 7 cm pusher swung a whole sword
                // leaf into view)
                plantPushers.append(AquariumPlantPusher(position: mid, radius: 1.8 + 1.4 * k.strength,
                                                        velocity: k.tap.inward * (10 + 14 * k.strength) * flip))
            }
        }
    }
}
