import Foundation
import SceneKit
import simd

/// How the plants answer bodies moving through them (`AquariumPlantInteraction.setPushers`).
///
/// The GPU bends every flexible vertex near a slot away from it and along its drag (AQPlantShaders); this
/// class decides what the slots hold. Each slot is a pair of damped springs that follows one pusher:
/// `amount` (0 ... 1, how far the leaves are held aside) and `drag` (a displacement along the body's motion,
/// cm). While a body is there the springs are driven toward it quickly; when it leaves the slot stays where
/// the body last was and the springs ring down underdamped, so leaves swing back past rest once and settle.
/// A fast pass drags the leaves after it and lets them flick back.
///
/// Only pushers that are actually among plants count (a coarse map of plant tops over the bed), the
/// biggest and fastest first; the rest are dropped. Integrated in fixed 1/60 s steps from the scene's dt.
final class AquariumPlantPushers {
    struct Slot {
        var pos = SIMD3<Float>.zero
        var radius: Float = 0
        var amount: Float = 0, amountV: Float = 0
        var drag = SIMD3<Float>.zero, dragV = SIMD3<Float>.zero
        var held = false
        var targetDrag = SIMD3<Float>.zero
        /// The body's velocity (cm/s, eased), for the per-stem delay in the shader (round 4c).
        var vel = SIMD3<Float>.zero
        var energy: Float { abs(amount) + abs(amountV) * 0.2 + simd_length(drag) * 0.1 + simd_length(dragV) * 0.02 }
    }

    private(set) var slots: [Slot]
    static let debug = ProcessInfo.processInfo.environment["AQ_PUSH_DEBUG"] != nil
    private var pending: [AquariumPlantPusher] = []
    private var acc: Double = 0
    /// Plant tops on a 3 cm grid over the bed (true cm above the floor, 0 where nothing grows).
    private var top: [Float]
    private let gx0: Float = -72, gz0: Float = -55, gstep: Float = 3
    private let gw: Int, gh: Int

    init(slots n: Int) {
        slots = Array(repeating: Slot(), count: max(0, min(AQPlantShaders.maxSlots, n)))
        gw = Int(144 / gstep) + 1; gh = Int(55 / gstep) + 1
        top = [Float](repeating: 0, count: gw * gh)
    }

    /// Record that plants reach up to `y` around (x, z) within `r`.
    func markPlant(x: Float, z: Float, r: Float, y: Float) {
        let i0 = max(0, Int((x - r - gx0) / gstep)), i1 = min(gw - 1, Int((x + r - gx0) / gstep))
        let j0 = max(0, Int((z - r - gz0) / gstep)), j1 = min(gh - 1, Int((z + r - gz0) / gstep))
        guard i0 <= i1, j0 <= j1 else { return }
        for j in j0...j1 { for i in i0...i1 { top[j * gw + i] = max(top[j * gw + i], y) } }
    }

    private func plantTop(_ x: Float, _ z: Float) -> Float {
        let i = max(0, min(gw - 1, Int((x - gx0) / gstep))), j = max(0, min(gh - 1, Int((z - gz0) / gstep)))
        return top[j * gw + i]
    }

    func set(_ p: [AquariumPlantPusher]) { pending = p }

    /// Advance the springs by dt and push the slots into the materials.
    func update(dt: Double, materials: [SCNMaterial]) {
        guard !slots.isEmpty else { return }
        if dt <= 0 { for i in slots.indices { slots[i] = Slot() } }
        // which pushers are among plants
        let live = pending.filter { p in
            let r = p.radius
            var t: Float = 0
            for dz in [-r, 0, r] { for dx in [-r, 0, r] { t = max(t, plantTop(p.position.x + dx, p.position.z + dz)) } }
            return t > 0 && p.position.y - r < t
        }.sorted { ($0.radius * (1 + simd_length($0.velocity) / 12)) > ($1.radius * (1 + simd_length($1.velocity) / 12)) }
        // a matched slot follows its body; with the no-steal rule below the biggest, fastest bodies already in the
        // plants keep their slots and newcomers wait (deterministic: the order above is stable for equal keys)
        for i in slots.indices { slots[i].held = false }
        for p in live.prefix(slots.count * 2) {
            // the slot already following this body, else the quietest free one
            var best = -1
            var bd: Float = 1e9
            for (i, s) in slots.enumerated() where !s.held && s.radius > 0 {
                let d = simd_distance(s.pos, p.position)
                if d < max(s.radius, p.radius) * 1.6 && d < bd { bd = d; best = i }
            }
            if best < 0 {
                // round 4c (a school of 60 saturates 8 slots): never steal a slot that is still moving plants
                // somewhere else; its position would jump and the stems it holds would snap back in one frame
                // (a pop). Take a free or nearly settled slot, or leave this body out until one settles.
                var be: Float = 1e9
                for (i, s) in slots.enumerated() where !s.held && (s.radius == 0 || s.energy < 0.04) && s.energy < be { be = s.energy; best = i }
            }
            guard best >= 0 else { continue }
            var s = slots[best]
            s.held = true
            s.pos = p.position
            s.radius = p.radius
            var dv = p.velocity * 0.12
            let l = simd_length(dv), lim = min(p.radius * 0.9, 5)   // the drag stays a few cm for big fish too
            if l > lim { dv *= lim / l }
            s.targetDrag = dv
            s.vel = simd_mix(s.vel, p.velocity, SIMD3(repeating: 0.5))
            slots[best] = s
        }
        acc += max(0, min(0.1, dt))
        let h: Float = 1.0 / 60
        while acc >= Double(h) {
            acc -= Double(h)
            for i in slots.indices {
                var s = slots[i]
                let target: Float = s.held ? 1 : 0
                // pushing in: quick and nearly critically damped; letting go: slower, underdamped (overshoot)
                let w: Float = s.held ? 2 * .pi * 2.2 : 2 * .pi * 0.9
                let z: Float = s.held ? 0.85 : 0.28
                s.amountV += (w * w * (target - s.amount) - 2 * z * w * s.amountV) * h
                s.amount += s.amountV * h
                let tdrag = s.held ? s.targetDrag : .zero
                let wd: Float = 2 * .pi * 1.3, zd: Float = 0.22
                s.dragV += (wd * wd * (tdrag - s.drag) - 2 * zd * wd * s.dragV) * h
                s.drag += s.dragV * h
                if !s.held { s.vel *= 0.985 }
                if !s.held && s.energy < 0.003 { s = Slot() }
                slots[i] = s
            }
        }
        if AquariumPlantPushers.debug, let s = slots.first {
            print(String(format: "pushers: %d pending, %d live, slot0 pos (%.1f,%.1f,%.1f) r %.1f amount %.2f drag %.2f", pending.count, live.count, s.pos.x, s.pos.y, s.pos.z, s.radius, s.amount, simd_length(s.drag)))
        }
        for m in materials {
            for (i, s) in slots.enumerated() {
                m.setValue(NSValue(scnVector4: SCNVector4(s.pos.x, s.pos.y, s.pos.z, s.radius > 0 ? s.radius : 0)), forKey: "aq_pu\(i)")
                m.setValue(NSValue(scnVector4: SCNVector4(s.drag.x, s.drag.y, s.drag.z, s.amount)), forKey: "aq_pv\(i)")
            }
        }
    }
}
