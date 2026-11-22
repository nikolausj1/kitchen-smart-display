import Foundation
import simd

// Locomotion for one fish, species-neutral: a small rigid-body model in true tank centimetres.
//
// - Thrust comes only from the tail beat: drive (how hard it beats) sets the beat frequency and
//   amplitude, and the thrust pulses twice per beat. Speed is never set directly, so a burst
//   accelerates, a coast decays with water resistance (a glide time constant plus quadratic drag),
//   and the body straightens while it coasts.
// - Drag is anisotropic: sideways and vertical slip die out fast, forward motion slowly, so the
//   velocity swings round behind the heading through a turn (KSK slip).
// - Turning: yaw rate is capped by what the fish is doing (a beating fish turns hard, a coasting
//   one gently), turns start on a kick, and the spine bends into the turn (`bend`, the path
//   curvature in body lengths) rather than the body rotating rigidly.
// - Gaits: burst-and-coast (tetras), steady undulation; hooks for hover-sculling and bottom-hopping.
// - The C-start escape: a sharp C bend that turns the head away (stage 1), the tail stroke back
//   that throws the fish forward (stage 2), then a fast burst-and-coast flight.
// - Small life: pectorals fold in a burst, open in a coast and scull in a hover with irregular
//   flicks; median fins fold when bursting; gill and mouth breathing; eye saccades that lead turns.
//
// Deterministic: stepped with a fixed `h` from a forked AquariumRandom. Swim numbers adapted, with
// permission, from the KSK BAITS Bass Aquarium by kskbaits (docs/designs/aquarium-ksk-notes.md 5).

/// What the brain asks for this instant.
public struct FishIntent {
    public var direction = SIMD3<Float>(1, 0, 0)
    /// Wanted cruising speed (cm/s).
    public var speed: Float = 0
    public var gait: FishGait = .burstCoast
    /// 0 relaxed ... 1 fleeing: shorter coasts, harder kicks.
    public var urgency: Float = 0
    /// Overnight motion pass: a steeper nose-up or nose-down than the species' cruising limit (a peck at the sand
    /// tips the head down), nil for the species' own.
    public var pitchLimit: Float? = nil
    /// Overnight motion pass: backing off on the pectorals (cm/s) while hovering, without turning round.
    public var back: Float = 0
    /// Motion 3: 0...1, a resting fish's idle stir (the tail sways in slow, uneven pulses while it lies still).
    public var stir: Float = 0
}

struct FishEscape {
    var t: Float = 0
    var turn: Float            // signed yaw change (rad)
    var strength: Float
    var yawRate1: Float = 0
    var yawRate2: Float = 0
}

@inline(__always) func aqWrap(_ a: Float) -> Float {
    var x = a.truncatingRemainder(dividingBy: 2 * .pi)
    if x > .pi { x -= 2 * .pi } else if x < -.pi { x += 2 * .pi }
    return x
}
@inline(__always) func aqSstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t)
}

public struct FishMotor {
    public let sp: FishSpecies
    /// Total length (cm).
    public let L: Float
    // body state
    public var pos: SIMD3<Float>
    public var vel = SIMD3<Float>.zero
    public var yaw: Float
    public var pitch: Float = 0
    public var roll: Float = 0
    public internal(set) var yawRate: Float = 0
    var pitchRate: Float = 0
    // tail
    public var drive: Float = 0
    var driveTarget: Float = 0
    public var phase: Float = 0
    public var amp: Float = 0
    public internal(set) var freq: Float = 0
    public var bend: Float = 0
    var cstart: Float = 0
    var headLift: Float = 0
    // gait
    var beating = false
    var beatLeft: Float = 0
    var coastTime: Float = 0
    var coastFloor: Float = 0
    var burstDrive: Float = 1
    // life
    var pecR: Float = 0.6, pecL: Float = 0.6
    var pecPhase: Float = 0
    var flick: Float = 0          // remaining time of a pectoral flick
    var flickWait: Float = 1
    var erect: Float = 1
    var flutter: Float = 0
    var breath: Float = 0
    var exert: Float = 0
    var eyeYaw: Float = 0, eyePitch: Float = 0
    var eyeTarget = SIMD2<Float>(0, 0)
    var eyeWait: Float = 0.5
    /// Round 4: the two eyes, each on its own (Eyes/FishGaze.swift); its own random stream.
    var gaze: FishGaze
    /// Third pass: its own colouring and how frightened it looks (Eyes/FishLook.swift).
    var look: FishLook
    var flash: Float = 0
    var escape: FishEscape?
    var rng: AquariumRandom
    /// The scull gait's own state (FishScull.swift).
    var scull = FishScullState()
    // ---- idle life set by the brain (round 2)
    /// Mouth open 0...1 on top of the breathing (a peck).
    public var gapeBias: Float = 0
    /// Extra roll (rad): lying over to scratch a flank on the sand.
    public var rollBias: Float = 0
    /// A yawn in progress (s since it began; < 0 none): the jaw drops wide, the gill covers flare, the
    /// fins spread, then everything snaps shut.
    var yawnT: Float = -1

    public init(species: FishSpecies, length: Float, position: SIMD3<Float>, yaw: Float, rng: AquariumRandom) {
        sp = species; L = length; pos = position; self.yaw = yaw; self.rng = rng
        gaze = FishGaze(rng: rng.fork("gaze"))
        look = FishLook(species: species, rng: rng.fork("look"))
        phase = self.rng.range(0, 2 * .pi)
        pecPhase = self.rng.range(0, 2 * .pi)
        breath = self.rng.range(0, 2 * .pi)
        coastFloor = species.cruiseBL * length * 0.6
    }

    public var forward: SIMD3<Float> { SIMD3(cos(yaw) * cos(pitch), sin(pitch), -sin(yaw) * cos(pitch)) }

    /// Motion 3, shared by every tail gait: the most the spine may bend in a turn (rad per body length; 0.95 is about a
    /// 55 degree C from nose to tail), and the tightest turning radius of a swimming fish (body lengths; the yaw rate is
    /// held to (speed + 0.5 L) / (radius L), so a fish at rest turns at about 1.4 rad/s and one at 2 L/s at about 7).
    static let maxTurnBend: Float = 0.95
    static let turnRadiusBL: Float = 0.35
    /// The largest |bend| reached since the last read (look development: AQ_MOTION_LOG).
    var bendPeak: Float = 0

    /// Start a C-start toward `awayYaw` (world yaw to flee along). Ignored while one is running.
    /// Start a yawn (ignored while one runs).
    mutating func yawn() { if yawnT < 0 { yawnT = 0 } }
    /// 0...1 how wide the current yawn is.
    var yawnOpen: Float {
        guard yawnT >= 0 else { return 0 }
        let T = 1.1 * sp.timeScale, x = yawnT / T
        // a slow opening, a held stretch, a quick snap shut
        return x < 0.45 ? aqSstep(0, 0.45, x) : (x < 0.75 ? 1 : 1 - aqSstep(0.75, 0.88, x))
    }

    mutating func startle(awayYaw: Float, strength: Float) {
        if let e = escape, e.t < 0.2 { return }
        var turn = aqWrap(awayYaw - yaw)
        // a C-start rarely turns less than about 40 degrees
        if abs(turn) < 0.7 { turn = (turn >= 0 ? 1 : -1) * 0.7 }
        escape = FishEscape(turn: turn, strength: strength)
        exert = min(1, exert + 0.5 * strength)
        flash = 1
    }

    mutating func step(_ h: Float, intent: FishIntent, flow: SIMD3<Float>) {
        if intent.gait == .scull { stepScull(h, intent: intent, flow: flow); return }   // FishScull.swift
        let sp = self.sp, L = self.L
        let K = sp.thrustBL * L
        var fwd = forward
        var vf = simd_dot(vel, fwd)

        // ---- desired heading
        let d = simd_length(intent.direction) > 1e-5 ? simd_normalize(intent.direction) : fwd
        let wantYaw = atan2(-d.z, d.x)
        let pMax = intent.pitchLimit ?? sp.pitchMax
        let wantPitch = max(-pMax, min(pMax, asin(max(-1, min(1, d.y)))))
        let err = aqWrap(wantYaw - yaw)

        // ---- C-start escape overrides steering and drive
        var escaping = false
        var cstartT: Float = 0
        if var e = escape {
            let T1: Float = 0.06 * sp.timeScale, T2: Float = 0.15 * sp.timeScale
            e.t += h
            let kc = -(e.turn >= 0 ? 1 : -1) * min(2.7, 1.1 + abs(e.turn) * 1.1) * (0.6 + 0.4 * e.strength)
            if e.t < T1 {
                cstartT = kc * sin(Float.pi / 2 * e.t / T1)
                yawRate = 0.55 * e.turn / T1
                driveTarget = 0
                escaping = true
            } else if e.t < T2 {
                let q = (e.t - T1) / (T2 - T1)
                cstartT = kc * cos(Float.pi * q) * (1 - 0.4 * q)
                yawRate = 0.45 * e.turn / (T2 - T1)
                // the return stroke throws the fish forward
                vel += fwd * (sp.escapeSpeedBL * L * (0.5 + 0.5 * e.strength) / (T2 - T1)) * h * aqSstep(0, 0.3, q)
                driveTarget = sp.maxDrive
                escaping = true
            }
            if e.t >= T2 + 0.25 * sp.timeScale { escape = nil } else { escape = e }
            if e.t >= T2 { escaping = false }
        }

        // ---- gait: how hard to beat
        let urgent = intent.urgency
        if !escaping {
            switch intent.gait {
            case .burstCoast, .bottomHop:
                if beating {
                    beatLeft -= h
                    driveTarget = burstDrive
                    if beatLeft <= 0 { beating = false; coastTime = 0; coastFloor = intent.speed * rng.range(sp.coastLow.lowerBound, sp.coastLow.upperBound) * (1 - 0.3 * urgent) }
                } else {
                    coastTime += h
                    driveTarget = 0
                    let needTurn = abs(err) > 0.55 && coastTime > 0.12
                    let tooSlow = vf < coastFloor && coastTime > 0.08
                    let hurry = intent.speed > max(vf, 0) * 2.2 + L && coastTime > 0.05
                    if (tooSlow || needTurn || hurry) && intent.speed > 0.05 * L {
                        let target = intent.speed * rng.range(sp.coastHigh.lowerBound, sp.coastHigh.upperBound) * (1 + 0.25 * urgent)
                        let dv = max(0.3 * L, target - max(0, vf))
                        burstDrive = min(sp.maxDrive, 0.7 + dv / (1.1 * L) + 1.2 * urgent)
                        let f = min(sp.beatFMax, sp.beatF0 + sp.beatF1 * burstDrive)
                        let beats: Float = dv < 1.2 * L ? 1 : (dv < 2.6 * L ? 1.5 : 2.5)
                        beatLeft = (beats + rng.range(-0.25, 0.35)) / f
                        beating = true
                    }
                }
            case .steady:
                driveTarget = max(0, min(sp.maxDrive, intent.speed / (K * sp.glideTau) + (intent.speed - vf) * 0.25 / L))
                beating = driveTarget > 0.3
            case .hover:
                // HOOK (puffer, angelfish): pectoral and dorsal sculling with a still body; see README notes.
                driveTarget = 0.04
                beating = false
            case .scull:
                break   // stepped by stepScull
            }
        }
        let rising = driveTarget > drive
        drive += (driveTarget - drive) * min(1, h * (rising ? 32 : 12))

        // ---- steering (yaw, pitch)
        if !escaping {
            let cap: Float
            if escape != nil { cap = sp.turnBeat * 1.5 }
            else if intent.gait == .hover { cap = sp.turnHover }
            else { cap = drive > 0.4 ? sp.turnBeat : sp.turnCoast + (sp.turnBeat - sp.turnCoast) * min(1, drive / 0.4) }
            let gain: Float = intent.gait == .hover ? 1.2 : (drive > 0.4 ? 5 : 3)
            // motion 3 (the archer's hairpin "on a pin"): a swimming fish turns on a radius. Its yaw rate is held to what its
            // way through the water allows, (speed + a little) over a minimum radius of FishMotor.turnRadiusBL lengths, so a
            // slow fish asking for a hairpin bursts (needTurn above) and sweeps round in an arc instead of spinning about its
            // middle. A hovering fish keeps its own small hover rate; an escape is not limited.
            // (round 2, sweep 8: an archer reversed in 0.4 s, rolling onto its side: at the 0.35 L radius a fish at 1.5 L/s may
            // turn at 5.5 rad/s. That radius is now for urgency; a calm fish turns on 0.9 L, its bank with it)
            let rBL = Self.turnRadiusBL + (0.9 - Self.turnRadiusBL) * (1 - min(1, intent.urgency / 0.6))
            let radiusCap = intent.gait == .hover ? cap : (max(0, vf) + 0.5 * L) / (rBL * L)
            let capR = escape != nil ? cap : min(cap, max(sp.turnHover, radiusCap))
            let want = max(-capR, min(capR, err * gain))
            yawRate += (want - yawRate) * min(1, h * (drive > 0.4 ? 16 : 7))
        }
        yaw = aqWrap(yaw + yawRate * h)
        // (a hovering fish tips its nose with the pectorals and needs no speed for it: picking at the sand it points its
        // head down at the spot instead of sinking level like a lift)
        let pitchCap = intent.gait == .hover && intent.pitchLimit != nil ? pMax : 0.12 + (pMax - 0.12) * min(1, max(0, vf) / (2.5 * L))
        let wp = max(-pitchCap, min(pitchCap, wantPitch))
        pitchRate += ((wp - pitch) * 3 - pitchRate) * min(1, h * 6)
        pitch += pitchRate * h

        // ---- tail beat (integrated phase: frequency changes never pop)
        // motion 3, no slide without a stroke: a hovering fish that is moving through the water at more than a creep (the
        // fin push in the hover branch below carried loaches and pecking fish along at up to a body length a second with a
        // dead-straight body) beats its tail for it, and a fish turning hard on little way sweeps its tail through the turn
        let vThrough = simd_length(vel)
        let slide = intent.gait == .hover ? aqSstep(0.15 * L, 0.9 * L, vThrough) : 0
        let turnSweep = escaping ? 0 : aqSstep(0.6, 2.4, abs(yawRate)) * (1 - min(1, drive / 0.8))
        let effDrive = max(drive, 0.45 * slide, 0.35 * turnSweep)
        freq = min(sp.beatFMax, sp.beatF0 + sp.beatF1 * effDrive)
        var ampT = sp.tailAmp * pow(min(1, drive / 0.6), 0.7) * (0.82 + 0.18 * min(1, drive / 3))
        if intent.gait == .hover { ampT = max(ampT, sp.tailAmp * 0.06) }
        ampT = max(ampT, sp.tailAmp * 0.035)   // never quite still: a passive flutter while coasting
        ampT = max(ampT, sp.tailAmp * (0.55 * slide + 0.4 * turnSweep))
        if intent.stir > 0 {
            let pulse = max(0, AQNoise.value(breath * 0.09, 6.6, seed: 71) * 1.6 - 0.6)
            ampT = max(ampT, sp.tailAmp * 0.35 * intent.stir * pulse)
        }
        amp += (ampT - amp) * min(1, h * (ampT > amp ? 22 : 9))
        phase += 2 * .pi * freq * h
        if phase > 2000 { phase -= 2 * .pi * 300 }

        // ---- forces
        fwd = forward
        let thrust = K * drive * (0.5 + sin(phase) * sin(phase))
        vel += fwd * thrust * h
        vf = simd_dot(vel, fwd)
        var lateral = vel - fwd * vf
        let dragF = vf / sp.glideTau + sp.quadDrag * vf * abs(vf)
        vf -= dragF * h
        if intent.gait == .hover {
            // fins brake and scull toward the wanted point
            vf *= exp(-h * 2.5)
            lateral *= exp(-h * 3)
            vel = fwd * vf + lateral + d * intent.speed * h * 3 - fwd * intent.back * h * 3
        } else {
            lateral *= exp(-h / sp.slipTau)
            vel = fwd * vf + lateral
        }
        pos += (vel + flow * 0.6) * h

        // ---- spine bend into the turn (path curvature in body lengths), plus the C-start
        let speedForBend = max(abs(vf), 1.3 * L)
        // motion 3: an upper limit on the turning bend (rad per body length, FishMotor.maxTurnBend); at 1.5 a slow archer in a
        // hairpin folded into a sharp kink. The C-start keeps its own, larger bend (cstart below).
        let bendT = max(-Self.maxTurnBend, min(Self.maxTurnBend, -yawRate * L / speedForBend * 0.85))
        bend += (bendT - bend) * min(1, h * 14)
        bendPeak = max(bendPeak, abs(bend))
        cstart += (cstartT - cstart) * min(1, h * (escaping ? 60 : 18))
        headLift += ((pitch - wp) * -0.4 - headLift) * min(1, h * 4)

        // ---- banking into turns; the escape roll flashes the flank
        // (motion 3: a little more bank in a tight turn, 0.045 from 0.03; the cap is unchanged)
        var rollT = max(-0.45, min(0.45, -yawRate * max(0, vf) / L * 0.045))
        if let e = escape, e.t < 0.35 * sp.timeScale { rollT += (e.turn >= 0 ? 1 : -1) * 0.65 * sin(Float.pi * min(1, e.t / (0.35 * sp.timeScale))) }
        rollT += rollBias
        roll += (rollT - roll) * min(1, h * 10)
        flash *= exp(-h * 3)

        // ---- pectorals: folded in a burst, open in a coast (braking), sculling in a hover, with flicks
        let jit = 0.85 + 0.3 * AQNoise.value(pecPhase * 0.07, 3.3, seed: 77)
        let hover = intent.gait == .hover || vf < 0.4 * L
        pecPhase += 2 * .pi * sp.pecHz * jit * h * (hover ? 1.15 : 0.8)
        var base: Float = drive > 1.2 ? 0.22 : (0.55 + 0.25 * min(1, coastTime / 0.4))
        if vf > intent.speed * 1.15 && !beating { base += 0.25 }          // braking at the end of a glide
        var sculR: Float = 0, sculL: Float = 0
        if hover {
            base = 0.85
            sculR = 0.32 * sin(pecPhase); sculL = 0.32 * sin(pecPhase + 2.6)
        } else {
            sculR = 0.08 * sin(pecPhase); sculL = 0.08 * sin(pecPhase + 1.9)
        }
        flickWait -= h
        let flickT = 0.14 * sp.timeScale
        if flickWait <= 0 && !beating { flick = flickT; flickWait = rng.range(0.4, 2.2) * sp.timeScale }
        if flick > 0 { flick -= h; let f = sin(Float.pi * max(0, flick) / flickT) * 0.45; sculR += f; sculL += f }
        if yawnT >= 0 {
            yawnT += h
            let y = yawnOpen
            sculR += 0.7 * y; sculL += 0.7 * y
            if yawnT > 1.1 * sp.timeScale { yawnT = -1 }
        }
        let turnIn = max(-0.4, min(0.4, yawRate * 0.12))
        let tR = base + sculR + max(0, -turnIn), tL = base + sculL + max(0, turnIn)
        let pk = min(1, h * (drive > 1.2 ? 18 : 12))
        pecR += (tR - pecR) * pk; pecL += (tL - pecL) * pk
        erect += ((1 - 0.7 * aqSstep(1.0, 3.5, drive)) - erect) * min(1, h * 7)
        erect = max(erect, yawnOpen)
        flutter += h * 2 * .pi * (2.2 + 0.4 * drive)

        // ---- breathing and eyes
        exert *= exp(-h / 10)
        if beating { exert = min(1, exert + h * 0.05 * drive) }
        breath += 2 * .pi * sp.breathHz * (1 + 1.2 * exert) * h
        // round 4: the eyes jump, fixate, follow and counter-rotate on their own (Eyes/FishGaze.swift)
        gaze.step(h, pos: pos, yaw: yaw, pitch: pitch, L: L, ts: sp.timeScale, alert: min(1, exert * 2 + flash))
        look.step(h, fright: max(intent.urgency, escape != nil ? 1 : 0))
    }

    /// The shader uniforms for this instant.
    var uniforms: FishSwimUniforms {
        var u = FishSwimUniforms()
        u.wave = SIMD4(phase, amp, 2 * .pi / sp.wavelength, sp.caudalLag)
        u.bend = SIMD4(bend + cstart, headLift, flutter, erect)
        let gill = 0.5 + 0.5 * sin(breath)
        let yo = yawnOpen
        let gape = max(max(0, sin(breath - 1.0)) * (0.25 + 0.5 * exert), max(gapeBias, yo * 1.6))
        u.fins = SIMD4(pecR, pecL, gill * (0.6 + 0.6 * exert) + 1.4 * yo, gape)
        u.life = SIMD4(eyeYaw, eyePitch, 0, 0)
        u.flash = flash
        u.eye = gaze.shader
        u.look = look.uniform(exert: exert)
        return u
    }
}
