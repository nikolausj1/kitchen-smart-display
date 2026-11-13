import Foundation
import SceneKit
import simd

// Round 4: eyes that move (Justin: "fish eyes should move, right?").
//
// A fish eye is a dome with a dark pupil and a bright iris ring that swivels in its socket. Each eye moves on its own:
//  - saccades: small quick jumps (about 40 ms) every second or two, then it holds;
//  - interest: at a saccade an eye may fixate something worth a look on its side (a falling sleeve, the net, a
//    disturbance, a big fish passing, a neighbour going by) and follows it while it moves, with tiny corrective jumps;
//  - counter-rotation (the vestibulo-ocular reflex): while the body turns, the eye turns the other way in its socket
//    so the gaze holds on the world; when it runs out of travel it snaps forward into the turn (the fast phase).
//
// The eye itself is a built dome (FishGeometry.eyes) laid over the painted eye of a generated mesh; the shader
// rotates it about its centre (fs_eye: right yaw, right pitch, left yaw, left pitch), so the cornea's highlight stays
// put (a sphere's normals at a fixed point do not change when it spins) while the pupil moves under it. From the
// couch that reads as a glint whose dark centre shifts; in a close-up as an eye that looks about.

/// Something worth a look this frame (true cm), shared by every fish.
public struct FishLookPoint {
    public var position: SIMD3<Float>
    public var velocity: SIMD3<Float>
    /// 0...1: how strongly it draws the eye (a falling sleeve or the net 1, a passing big fish 0.3).
    public var salience: Float
}

/// The interests of the tank, refreshed once a frame (added first by `AquariumCast.install`, so every fish sees the
/// same list in the same frame). Without it (a single species in the render tool) the eyes roam and counter-rotate.
public final class FishLookField: AquariumAnimals {
    public let node = SCNNode()
    private weak var scene: AquariumScene?
    private weak var society: FishSociety?
    /// The latest list (one scene at a time: the app and the render tool each run one).
    static var points: [FishLookPoint] = []
    /// Every fish body published last frame (the neighbours one might glance at).
    static var bodies: [FishBody] = []
    /// Round 4 (fishlife): more things worth a look, written by other components each frame (the food at feeding time).
    public static var extraPoints: [FishLookPoint] = []

    public init(scene: AquariumScene, society: FishSociety) {
        self.scene = scene; self.society = society
        node.name = "fish.lookField"
        Self.points = []; Self.bodies = []
    }

    public func update(context: AquariumContext) {
        guard let scene else { return }
        var pts: [FishLookPoint] = []
        pts.reserveCapacity(8)
        if let n = scene.net {
            // the hoop, and the bag behind it while it scoops
            pts.append(FishLookPoint(position: n.hoopCenter, velocity: n.velocity, salience: 1))
        }
        if let c = scene.netCaughtFish { pts.append(FishLookPoint(position: c.position, velocity: .zero, salience: 0.9)) }
        for o in scene.sleeveObstacles {
            pts.append(FishLookPoint(position: o.center, velocity: o.velocity, salience: o.falling ? 1 : 0.18))
        }
        for d in context.disturbances {
            let age = Float(context.time - d.time)
            if age >= 0 && age < 6 { pts.append(FishLookPoint(position: d.position, velocity: .zero, salience: 0.8 * min(1, d.strength) * (1 - age / 6))) }
        }
        Self.points = pts + Self.extraPoints
        if let s = society { Self.bodies = s.tetras + s.big + s.community }
    }
}

/// One eye: its turn in the socket (yaw + toward the nose, pitch + up, radians), the jump it is making, and what it holds.
struct FishEye {
    let side: Float                       // +1 right, -1 left
    var yaw: Float = 0.1, pitch: Float = 0
    var tYaw: Float = 0.1, tPitch: Float = 0
    var wait: Float = 0.5
    /// A world point it fixates and how it moves (followed between frames), and for how long still.
    var fix: SIMD3<Float>?
    var fixV = SIMD3<Float>.zero
    var fixLeft: Float = 0
    var fixating = false
}

/// The two eyes of one fish. Stepped with the motor (fixed steps, its own random stream: deterministic).
struct FishGaze {
    var r = FishEye(side: 1), l = FishEye(side: -1)
    var rng: AquariumRandom
    /// Travel in the socket (rad): back ... forward, and up/down.
    var yawRange: ClosedRange<Float> = -0.28 ... 0.4
    var pitchRange: ClosedRange<Float> = -0.3 ... 0.3
    /// Size of the roaming jumps (1 a tetra; the puffer's famous eyes roam wider and more often).
    var roam: Float = 1
    /// Seconds between saccades (scaled by the species' time scale).
    var waitRange: ClosedRange<Float> = 0.6 ... 2.2
    /// How much of a body turn the eye cancels (fish: most of it).
    var vor: Float = 0.85
    /// How far it looks for interests (cm) and how readily it takes one (0...1).
    var reach: Float = 60
    var curiosity: Float = 0.65
    private var lastYaw: Float?
    private var lastPitch: Float = 0

    init(rng: AquariumRandom) {
        self.rng = rng
        r.wait = self.rng.range(0.1, 1.2); l.wait = self.rng.range(0.1, 1.2)
        r.yaw = self.rng.range(0, 0.25); l.yaw = self.rng.range(0, 0.25); r.tYaw = r.yaw; l.tYaw = l.yaw
    }

    /// The fs_eye uniform: the shader's per-eye yaw (the right eye's + is forward; the left eye's sign flips) and pitch.
    var shader: SIMD4<Float> { SIMD4(r.yaw, r.pitch, -l.yaw, l.pitch) }

    /// - Parameters: `pos`, `yaw`, `pitch`: the body (world, the motor's convention); `L` its length (cm);
    ///   `ts` the species' time scale; `lead` a forward glance into a turn (rad); `alert` 0...1 (more, faster jumps).
    mutating func step(_ h: Float, pos: SIMD3<Float>, yaw: Float, pitch: Float, L: Float, ts: Float, lead: Float = 0, alert: Float = 0) {
        // counter-rotation: hold the world direction through the body's turn
        let dy = lastYaw.map { aqWrap(yaw - $0) } ?? 0
        let dp = pitch - lastPitch
        lastYaw = yaw; lastPitch = pitch
        let q = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(0, 0, 1))
        let qi = q.inverse
        let head = pos + q.act(SIMD3(0.36 * L, 0, 0))
        var er = r, el = l
        stepEye(&er, h, dy: dy, dp: dp, qi: qi, head: head, L: L, ts: ts, lead: lead, alert: alert)
        stepEye(&el, h, dy: dy, dp: dp, qi: qi, head: head, L: L, ts: ts, lead: lead, alert: alert)
        r = er; l = el
    }

    /// Socket angles of a model-frame direction for an eye (nil: outside its field).
    private func angles(_ d: SIMD3<Float>, side: Float) -> SIMD2<Float>? {
        let y = atan2(d.x, d.z * side), p = asin(max(-1, min(1, d.y)))
        // its own side, or ahead where both eyes see
        guard y > yawRange.lowerBound - 0.5 && y < 1.35 else { return nil }
        return SIMD2(min(max(y, yawRange.lowerBound), yawRange.upperBound), min(max(p, pitchRange.lowerBound), pitchRange.upperBound))
    }

    private mutating func stepEye(_ e: inout FishEye, _ h: Float, dy: Float, dp: Float, qi: simd_quatf, head: SIMD3<Float>,
                                  L: Float, ts: Float, lead: Float, alert: Float) {
        e.wait -= h
        // the reflex: the eye turns against the body (right eye: a yaw increase swings its view back)
        e.yaw -= e.side * dy * vor; e.tYaw -= e.side * dy * vor
        e.pitch -= dp * vor; e.tPitch -= dp * vor
        // fixation: follow the target
        var want: SIMD2<Float>?
        if var p = e.fix {
            p += e.fixV * h
            e.fix = p
            e.fixLeft -= h
            let d = p - head, dl = simd_length(d)
            if dl > 1e-3, e.fixLeft > 0, dl < reach * 1.4, let a = angles(qi.act(d / dl), side: e.side) {
                want = a
            } else {
                e.fix = nil
            }
        }
        if let w = want {
            // a corrective jump when the target slides off the fovea, else hold with a tiny drift
            if !e.fixating || abs(w.x - e.tYaw) > 0.06 || abs(w.y - e.tPitch) > 0.06 || e.wait <= 0 {
                e.tYaw = w.x + rng.range(-0.015, 0.015); e.tPitch = w.y + rng.range(-0.015, 0.015)
                e.wait = rng.range(0.25, 0.8)
            }
            e.fixating = true
        } else {
            e.fixating = false
            if e.wait <= 0 {
                e.wait = rng.range(waitRange.lowerBound, waitRange.upperBound) * ts * (1 - 0.5 * alert)
                if !pickInterest(&e, head: head, qi: qi, L: L) {
                    // roaming: a small jump, mostly ahead and level, now and then far round
                    let far = rng.unit() < 0.2 * roam
                    e.tYaw = far ? rng.range(yawRange.lowerBound, yawRange.upperBound) : 0.12 + roam * rng.range(-0.18, 0.28)
                    e.tPitch = rng.range(-0.16, 0.16) * (0.6 + 0.6 * roam)
                }
                e.tYaw += lead
            }
        }
        // the fast phase: out of travel during a turn, snap forward into the turn
        if e.tYaw < yawRange.lowerBound - 0.02 { e.tYaw = rng.range(0.25, 0.5); e.fix = nil; e.wait = rng.range(0.3, 0.9) * ts }
        if e.tYaw > yawRange.upperBound + 0.02 { e.tYaw = rng.range(-0.12, 0.08); e.fix = nil; e.wait = rng.range(0.3, 0.9) * ts }
        e.tPitch = min(max(e.tPitch, pitchRange.lowerBound), pitchRange.upperBound)
        // the saccade itself: a fast exponential approach (about 40 ms)
        let k = min(1, h * 26)
        e.yaw += (e.tYaw - e.yaw) * k
        e.pitch += (e.tPitch - e.pitch) * k
        e.yaw = min(max(e.yaw, yawRange.lowerBound - 0.05), yawRange.upperBound + 0.05)
    }

    /// At a saccade: take the most interesting thing on this eye's side, if any is worth it.
    private mutating func pickInterest(_ e: inout FishEye, head: SIMD3<Float>, qi: simd_quatf, L: Float) -> Bool {
        var best: (FishLookPoint, Float)?
        for p in FishLookField.points {
            let d = p.position - head, dl = simd_length(d)
            guard dl > 1e-3, dl < reach * (0.6 + 0.8 * p.salience) else { continue }
            guard angles(qi.act(d / dl), side: e.side) != nil else { continue }
            let s = p.salience / (1 + dl / reach)
            if s > (best?.1 ?? 0) { best = (p, s) }
        }
        // a neighbour going by: the nearest moving body within a few lengths (only now and then)
        if best == nil, rng.unit() < 0.35 * curiosity {
            var nb: (FishBody, Float)?
            for b in FishLookField.bodies {
                let d = b.position - head, dl = simd_length(d)
                guard dl > 0.6 * L, dl < 5 * L + 3 * b.radius else { continue }
                if dl < (nb?.1 ?? .infinity), angles(qi.act(d / dl), side: e.side) != nil { nb = (b, dl) }
            }
            if let n = nb {
                best = (FishLookPoint(position: n.0.position, velocity: n.0.velocity, salience: 0.3), 0.3)
            }
        }
        guard let b = best, rng.unit() < curiosity + 0.4 * b.0.salience else { return false }
        e.fix = b.0.position; e.fixV = b.0.velocity
        e.fixLeft = rng.range(0.7, 2.0) * (1 + 1.5 * b.0.salience)
        return true
    }
}
