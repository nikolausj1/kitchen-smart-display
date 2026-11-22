import Foundation
import simd

// The scull gait and the freshwater angelfish (Pterophyllum scalare).
//
// Real angelfish are slow and stately: the tall disc stays almost rigid and upright; they row with
// the pectoral fins (a constant alternating stroke), ripple the trailing parts of the tall dorsal and
// anal fins, steer with small tail movements and beat the tail only for a burst. The long ventral
// filaments trail and swing with a lag, the tall fins flex and trail in turns, and the fish tilt a
// little nose up or nose down as they hover.
//
// `FishMotor.stepScull` is the whole gait (FishLocomotion.step hands over to it for `.scull`):
// - thrust from the pectorals and median fins, a limited push toward the wanted velocity, pulsing with
//   each rowing stroke; the body stays still (the tail wave is a passive flutter);
// - strongly anisotropic drag of a disc: sideways motion dies fast, forward glides last seconds;
// - turning on the spot at a low, acceleration-limited yaw rate, the tail bent as a rudder;
// - gentle pitch changes (nose up or down) toward the wanted direction plus the brain's bias;
// - a dart (`scull.dartRequest`): a few real tail beats with the fins folded, then a long glide;
// - the soft parts as damped springs driven by the body's own accelerations: the tall fins' sideways
//   flex in turns, their sweep back when accelerating or fast (forward when braking), their pitch lag,
//   and the ventral filaments as a two-link pendulum in two planes (the tip lags the root).
// The shader side is FishScullShader.swift; uniforms: fs_life.w (median-fin ripple phase),
// fs_scull (fin flex, sweep, ripple amplitude, pitch lag), fs_vent (filament angles).

/// Constants of a sculling species (all in total-length units, TL, unless the name says otherwise).
public struct FishScullSpec {
    /// How far the tall fins fold back (rad at the tip) when fully lowered in a dart.
    public var dorsalFold: Float = 0.42
    public var analFold: Float = 0.36
    /// Reach of the dorsal and anal fins beyond the body edge, and of the caudal beyond the tail base.
    public var finHeight: Float = 0.42
    public var caudalReach: Float = 0.27
    /// Median-fin ripple: wavelength along the fin (TL) and amplitude at the free edge (TL) per unit effort.
    public var rippleWavelength: Float = 0.34
    public var rippleAmp: Float = 0.03
    public var rippleHz: Float = 1.3
    /// Ventral filaments (procedural methods): root and tip (s, h), width at the root.
    public var ventralRoot = SIMD2<Float>(0.174, -0.205)
    public var ventralTip = SIMD2<Float>(0.60, -0.655)
    public var ventralWidth: Float = 0.022
    /// Ventral filaments on the Meshy mesh: root, tip, and how much of their outward splay to keep.
    public var meshVentralRoot = SIMD2<Float>(0.205, -0.15)
    public var meshVentralTip = SIMD2<Float>(0.61, -0.56)
    public var meshVentralSqueeze: Float = 0.22
    /// The Meshy mesh's own eye (s, h, |z| of the centre, radius), for the built eyes laid over it.
    public var meshEye = SIMD4<Float>(0.117, 0.039, 0.031, 0.027)
    /// Round 4: the built eye's look (nil: the angelfish's own painted eye).
    public var meshEyeLook: FishEyeLook?
    /// How much wider than the thread the filament's root membrane is (round 4: the gourami's read as a pale stub).
    public var ventralRootFlare: Float = 0.88
    /// Round 4: drop thin body and fin triangles hanging below the belly between these fractions of the length.
    public var meshStubCut: SIMD2<Float>?
    /// Round 3: lay built eyes over the mesh's painted ones (the angelfish); the gourami keeps its painted eye.
    public var meshBuiltEyes = true
    /// Round 3: the mesh build's median-fin opacity and body relief strength (the angelfish's 0.55 and 0.7).
    public var meshFinOpacity: Float = 0.55
    /// (silverdollar) the mesh build's pectoral opacity (0.1 for the others: nearly clear).
    public var meshPecOpacity: Float = 0.1
    /// (silverdollar round 2) the mesh build's membrane self-light (`fs_backlit`; 0.42 the angelfish's) and, above 0, the
    /// membrane surface's pigment mode (`fs_bright`: the pale fin's constant self-light dropped, its colour scaled by this)
    public var meshFinBacklit: Float = 0.42
    public var meshFinPigment: Float = 0
    /// (silverdollar round 2) the scale mirror instead of the sky lobe (FishScullShader.silverScaleSurface): base, band and
    /// flash gains on the silver texels' colour; nil keeps silverSurface
    public var silverScales: SIMD3<Float>?
    /// Round 3: on the mesh build, draw procedural ventral threads (from `meshVentralRoot` to `meshVentralTip`,
    /// bending through `ventralBend`) instead of the mesh's own (the gourami's came apart from the throat).
    public var meshProceduralVentrals = false
    /// Round 3: with a soft-edged fin texture (`finAlbedo`), draw the fins in the body's own skin (the gourami's
    /// dense fins) rather than as translucent membranes (the angelfish).
    public var meshFinSkin = false
    public var ventralBend = SIMD2<Float>(0.06, -0.26)
    public var ventralTint = SIMD3<Float>(1, 1, 1)
    public var ventralZ0: Float = 0.008
    public var meshNormalIntensity: Float = 0.7
    /// Overnight (brightfish): the silver skin's strength on the mesh build (FishScullShader.silverSurface): the sky
    /// lobe (`fs_sheen`), how far silver texels go toward a mirror (`fs_mirror`) and the metalness they reach
    /// (`fs_metal`). The angelfish, discus and gourami keep 0.9, 0.8, 0.5; the silver dollar is more mirror.
    public var silverSheen: Float = 0.9
    public var silverMirror: Float = 0.8
    public var silverMetal: Float = 0.5
    // gait (cm, s; BL = body lengths, i.e. total lengths)
    public var pecAccelBL: Float = 0.42
    public var glideTau: Float = 2.4
    public var lateralTau: Float = 0.22
    public var verticalTau: Float = 0.6
    public var yawAccel: Float = 1.7
    public var dartDrive: Float = 2.4
    public var dartTime: ClosedRange<Float> = 0.32...0.55
    // ---- motion 3 round 2 (the motion worker's block): the speeds (BL/s) over which the travel moves from the pectorals
    // to slow sweeps of the tail; a body-caudal cruiser (the silver dollar) uses its tail from a slower drift
    public var cruiseStartBL: Float = 0.12
    public var cruiseFullBL: Float = 0.45

    public init() {}
}

/// The scull gait's state on a FishMotor: what the brain asks for, and the soft parts' springs.
public struct FishScullState {
    // ---- set by the brain before each step
    /// Face this world yaw while hovering or drifting slowly (the partner, a leaf), instead of the travel direction.
    public var faceYaw: Float?
    /// > 0 starts a dart of this strength (0...1); the motor clears it.
    public var dartRequest: Float = 0
    /// Added to the wanted pitch (rad, + nose up): the slow tilting of a hovering angelfish.
    public var pitchBias: Float = 0
    /// Mouth gape 0...1 (a peck).
    public var gape: Float = 0
    /// Round 3 (the gourami's feelers): an extra swing of the ventral filaments' roots (rad, + back, - forward):
    /// the feelers reach out toward what it touches.
    public var ventReach: Float = 0
    /// Round 3: an extra sideways spread of the filaments (rad), the two feelers' slow exploring.
    public var ventSide: Float = 0

    // ---- dynamics
    public internal(set) var finPhase: Float = 0
    var ripple: Float = 0.006
    var effort: Float = 0
    var pecAmp: Float = 0.2
    var lat: Float = 0, latV: Float = 0
    var sweep: Float = 0, sweepV: Float = 0
    var pitchLag: Float = 0, pitchLagV: Float = 0
    var ventLat = SIMD2<Float>.zero, ventLatV = SIMD2<Float>.zero
    var ventFore = SIMD2<Float>.zero, ventForeV = SIMD2<Float>.zero
    public internal(set) var dart: Float = 0
    var dartStrength: Float = 0
    /// Overnight motion pass: 0 hovering on the pectorals ... 1 travelling on slow tail sweeps.
    var cruise: Float = 0
    var prevVel = SIMD3<Float>.zero
    var prevYawRate: Float = 0
    var accSmooth = SIMD3<Float>.zero
    var started = false
    // ---- motion 3 (idle life of a fish that has stopped): the heading it holds while hovering (it wanders about this and
    // is corrected back), and a seed for its own drift
    var idleYaw: Float?
    var idleSeed: Float = 0

    public init() {}

    /// fs_scull: x sideways flex of the fin tips (TL), y sweep back (rad), z ripple amplitude (TL), w pitch lag (rad).
    var finUniform: SIMD4<Float> { SIMD4(lat, sweep, ripple, pitchLag) }
    /// fs_vent: sideways angle at the root and the tip, sweep-back angle at the root and the tip (rad).
    var ventUniform: SIMD4<Float> { SIMD4(ventLat.x, ventLat.y, ventFore.x, ventFore.y) }
}

extension FishSpecies {
    /// Freshwater angelfish, Pterophyllum scalare: about 15 cm tall with the fins at 13 cm total length.
    /// Measurements read off the side plate (art-src/aquarium/fish/angelfish/side.png) on the nose to
    /// tail-base axis, in total-length units (body fraction 0.724).
    public static var angelfish: FishSpecies {
        var s = FishSpecies(id: "angelfish", lengthCM: 13, lengthSpread: 0.04,
                            pectoral: FishPectoralSpec(hinge: SIMD3(0.19, -0.072, 0.038), length: 0.15, spread: 0.36, droop: 0.12, rays: 11))
        // a body-caudal swimmer with a rigid disc: tiny, slow, long-wave body motion; real beats only in a dart
        s.waveE0 = 0.02
        s.wavelength = 1.3
        s.tailAmp = 0.075
        s.beatF0 = 1.1
        s.beatF1 = 2.3
        s.beatFMax = 8
        s.caudalLag = 0.6
        s.pivot = 0.36
        s.thrustBL = 2.4
        s.glideTau = 1.8
        s.slipTau = 0.22
        s.quadDrag = 0.012
        s.turnBeat = 4.0
        s.turnCoast = 1.2
        s.turnHover = 0.7
        s.pitchMax = 0.38
        s.gait = .scull
        s.maxDrive = 3
        s.breathHz = 1.25
        s.pecHz = 2.4
        s.gillS = 0.19
        s.mouthS = 0.035
        s.eye = SIMD4(0.084, 0.012, 0.027, 0.034)
        s.depthBand = 40...64   // the upper water (round 2; round 3 44 cm up; round 4 at 1.3x 40 cm up): the puffer keeps low
        s.cruiseBL = 0.45
        s.escapeSpeedBL = 3
        s.sectionPow = SIMD3(0.7, 0.66, 0.8)
        s.meshPecScale = 0.8
        s.meshTailFlatten = 1
        // tall fins, read off the plate: dorsal and anal from the body edge to the apex and back to the
        // rear corner by the peduncle; the caudal's two lobes
        s.fins = [
            FishFinSpec(kind: .dorsal, base0: SIMD2(0.296, -0.012), base1: SIMD2(0.628, -0.012), followBody: true,
                        tip0: SIMD2(0.835, 0.495), tipMid: SIMD2(0.69, 0.262), tip1: SIMD2(0.62, 0.062), rays: 16, nt: 18, nr: 14,
                        baseAlpha: 0.55, tipAlpha: 0.3),
            FishFinSpec(kind: .anal, base0: SIMD2(0.30, 0.012), base1: SIMD2(0.645, 0.012), followBody: true,
                        tip0: SIMD2(0.905, -0.66), tipMid: SIMD2(0.742, -0.33), tip1: SIMD2(0.668, -0.118), rays: 18, nt: 18, nr: 16,
                        baseAlpha: 0.6, tipAlpha: 0.32),
            FishFinSpec(kind: .caudal, base0: SIMD2(0.718, -0.05), base1: SIMD2(0.718, 0.047), followBody: false,
                        tip0: SIMD2(0.995, -0.236), tipMid: SIMD2(0.872, -0.045), tip1: SIMD2(0.988, 0.148), rays: 18, nt: 20, nr: 10,
                        baseAlpha: 0.32, tipAlpha: 0.12)
        ]
        s.scull = FishScullSpec()
        // fishlook round 3: smoky membranes, not white paper. The generated fins' pale grey carried a constant self-light
        // (0.42) that read as glowing paper against dark water; pigment mode darkens them to 0.55 and drops the constant,
        // so only light coming through the sheet glows
        s.scull?.meshFinBacklit = 0.14
        s.scull?.meshFinPigment = 0.55
        return s
    }

    /// Look-up by the render tool's species name.
    public static func named(_ id: String) -> FishSpecies? {
        switch id.lowercased() {
        case "tetra", "cardinal", "cardinaltetra": return .cardinalTetra
        case "angelfish", "angel": return .angelfish
        case "gourami", "pearlgourami": return .pearlGourami
        // round 4: the community species
        case "rummynose", "rummy": return .rummyNose
        case "harlequin": return .harlequin
        case "tigerbarb", "barb": return .tigerBarb
        case "zebradanio", "danio": return .zebraDanio
        case "ram", "germanblueram": return .germanBlueRam
        case "clownloach", "loach": return .clownLoach
        case "discus": return .discus
        case "silverdollar", "metynnis": return .silverDollar
        case "hatchet", "hatchetfish": return .hatchetfish
        case "kuhli", "kuhliloach": return .kuhliLoach
        case "clownfish", "clown": return .clownfish
        case "bluetang", "tang": return .blueTang
        case "lionfish": return .lionfish
        case "betta": return .betta
        case "mandarin": return .mandarin
        case "archerfish", "archer": return .archerfish
        default: return nil
        }
    }
}

extension FishMotor {
    /// The scull gait: see the file header. Same state and the same integration as `step`.
    mutating func stepScull(_ h: Float, intent: FishIntent, flow: SIMD3<Float>) {
        let sp = self.sp, L = self.L
        let sc = sp.scull ?? FishScullSpec()
        if !scull.started { scull.started = true; scull.prevVel = vel; scull.finPhase = rng.range(0, 2 * .pi); scull.idleSeed = rng.range(0, 100) }
        let urgent = intent.urgency

        // ---- a dart: a few real tail beats
        if scull.dartRequest > 0 {
            scull.dartStrength = min(1, scull.dartRequest)
            scull.dart = rng.range(sc.dartTime.lowerBound, sc.dartTime.upperBound) * (0.8 + 0.4 * scull.dartStrength)
            scull.dartRequest = 0
            exert = min(1, exert + 0.4 * scull.dartStrength)
        }
        let darting = scull.dart > 0
        if darting { scull.dart -= h }

        // ---- heading: face what the brain asks, or the way it is going
        let dRaw = intent.direction
        var d = simd_length(dRaw) > 1e-5 ? simd_normalize(dRaw) : forward
        let moving = intent.speed > 0.12 * L
        // fish fix: a disc cannot row itself straight up or down (its fins push up and down at 0.4, and the pitch is
        // capped), so a brain goal mostly above or below left the discus and the angelfish rowing in place for tens of
        // seconds. Like a real one it swims there on a slant: forward way on, the depth changing as it goes.
        if moving && !darting && scull.faceYaw == nil && abs(d.y) > 0.45 {
            var hz = SIMD3<Float>(d.x, 0, d.z)
            if simd_length(hz) < 0.15 { hz = SIMD3(forward.x, 0, forward.z) }
            hz = simd_length(hz) > 1e-4 ? simd_normalize(hz) : SIMD3(1, 0, 0)
            d = simd_normalize(hz * 0.8 + SIMD3(0, d.y > 0 ? 0.6 : -0.6, 0))
        }
        var wantYaw = yaw
        // motion 3, idle life ("both angels hang almost motionless"): a hovering fish never holds a pose dead still. Its
        // heading wanders a little about the one it stopped on and is corrected back, it drifts a few millimetres a second
        // on the water and the fins bring it back, and it tips its nose up and down a touch. idleT is the noise clock.
        let idleT = scull.finPhase * 0.05 + scull.idleSeed
        let hovering = !moving && !darting
        if hovering { if scull.idleYaw == nil { scull.idleYaw = yaw } } else { scull.idleYaw = nil }
        if darting || (moving && scull.faceYaw == nil) { wantYaw = atan2(-d.z, d.x) }
        else if let fy = scull.faceYaw { wantYaw = fy + 0.12 * (AQNoise.value(idleT * 0.7, 2.9, seed: 61) - 0.5) * 2 }
        else if moving { wantYaw = atan2(-d.z, d.x) }
        else if let iy = scull.idleYaw { wantYaw = iy + 0.28 * (AQNoise.value(idleT * 0.6, 8.3, seed: 61) - 0.5) * 2 }
        let err = aqWrap(wantYaw - yaw)
        // (motion 3 round 2, sweep 8: a discus "turns on the spot like a coin on a turntable": a fish without way on turns
        // more slowly, 0.7 of its hover rate, and the turn is fin work that carries it forward and curves the body, below)
        let cap = darting ? sp.turnBeat : sp.turnHover * (1 + 0.6 * urgent) * (moving ? 1 : 0.7)
        let wantRate = max(-cap, min(cap, err * (darting ? 4 : 1.3)))
        let yAcc = darting ? 14 : sc.yawAccel * (1 + urgent)
        yawRate += max(-yAcc * h, min(yAcc * h, wantRate - yawRate))
        yaw = aqWrap(yaw + yawRate * h)

        // ---- pitch: slow, toward the wanted climb plus the brain's tilt
        let climb = asin(max(-1, min(1, d.y)))
        let idlePitch: Float = hovering ? 0.07 * (AQNoise.value(idleT * 0.8, 5.1, seed: 63) - 0.5) * 2 : 0
        let wp = max(-sp.pitchMax, min(sp.pitchMax, climb * (moving ? 0.8 : 0.3) + scull.pitchBias + idlePitch))
        pitchRate += ((wp - pitch) * 1.1 - pitchRate) * min(1, h * 2.2)
        pitch += pitchRate * h

        // ---- body frame
        var fwd = forward
        let side = SIMD3<Float>(sin(yaw), 0, cos(yaw))
        let up = simd_normalize(simd_cross(side, fwd))

        // ---- fin thrust: pectorals and median fins push toward the wanted velocity, limited and pulsed
        // (overnight motion pass: the rowing rate wanders, stroke to stroke, so it never reads as a metronome)
        let tNoise = AQNoise.value(scull.finPhase * 0.11 + 3.1, Float(sp.id.count) * 1.7, seed: 57) - 0.5
        pecPhase += 2 * .pi * sp.pecHz * (0.85 + 0.45 * scull.effort) * (1 + 0.35 * tNoise) * h
        var vDes = d * intent.speed
        if !darting && intent.speed < 0.35 * L {
            // turning with little way on: the sculling fins and the tail that turn it also push it forward a little
            vDes += forward * (0.3 * L * min(1, abs(yawRate) / 0.35))
        }
        if hovering {
            // the drift the fins keep correcting (a slow wander of 0.12 L/s at most, mostly level)
            let dx = AQNoise.value(idleT * 0.9, 11.7, seed: 67) - 0.5, dy = AQNoise.value(idleT * 0.9, 17.3, seed: 67) - 0.5
            let dz = AQNoise.value(idleT * 0.9, 23.9, seed: 67) - 0.5
            vDes += SIMD3(dx, dy * 0.5, dz) * (0.24 * L)
        }
        var aFin = (vDes - vel) / 1.3
        let along = simd_dot(aFin, fwd)
        // a disc rows forward well, backs up poorly, and can barely push itself sideways
        // ... and brakes gently: a glide is let run out
        let alongK: Float = along >= 0 ? 1 : (simd_dot(vel, fwd) > 0.2 * L ? 0.22 + 0.6 * urgent : 0.45)
        aFin = fwd * along * alongK + (aFin - fwd * along) * 0.4
        let aMax = sc.pecAccelBL * L * (0.7 + 0.6 * urgent)
        let aLen = simd_length(aFin)
        if aLen > aMax { aFin *= aMax / aLen }
        let stroke = 0.62 + 0.38 * abs(sin(pecPhase))
        let effortT = darting ? 0 : min(1, aLen / max(1e-3, aMax))
        scull.effort += (effortT - scull.effort) * min(1, h * 2)
        // overnight motion pass (Justin: "the body mechanics and the swimming mechanics of them look very fake"): a real
        // angelfish travelling at an easy pace swims with slow, wide sweeps of the tail and the rear of the body, the
        // pectorals only trimming; it rows on the pectorals alone when it hovers or creeps. `cruise` is how much of the
        // travel the tail does; the forward push then surges with each sweep of the tail instead of gliding evenly.
        let vfNow = simd_dot(vel, fwd)
        let cruiseT: Float = darting ? 0 : min(1, max(0, (max(vfNow, along > 0 ? intent.speed * 0.6 : 0) - sc.cruiseStartBL * L) / (sc.cruiseFullBL * L)))
        scull.cruise += (cruiseT - scull.cruise) * min(1, h * 1.5)
        let fwdPart = fwd * simd_dot(aFin, fwd)
        let surge = 1 + 0.55 * scull.cruise * (sin(phase) * sin(phase) * 2 - 1)
        var acc = darting ? aFin * 0.3 : (aFin - fwdPart) * stroke + fwdPart * (stroke * (1 - scull.cruise) + surge * scull.cruise)

        // ---- the tail: a rudder and a passive flutter; real beats only in a dart
        driveTarget = darting ? sc.dartDrive * (0.6 + 0.4 * scull.dartStrength) : 0
        let rising = driveTarget > drive
        drive += (driveTarget - drive) * min(1, h * (rising ? 22 : 5))
        // the cruising sweeps: about 1 to 2 a second, wide at the tail, faster with speed; each sweep's beat wanders a little
        let cruiseHz = (0.9 + 1.1 * min(1, max(0, vfNow) / (0.9 * L))) * (1 + 0.18 * tNoise) / sp.timeScale.squareRoot()
        freq = max(min(sp.beatFMax, sp.beatF0 + sp.beatF1 * drive), cruiseHz * scull.cruise + sp.beatF0 * (1 - scull.cruise))
        var ampT = sp.tailAmp * pow(min(1, drive / 1.2), 0.8)
        ampT = max(ampT, sp.tailAmp * (0.05 + 0.08 * min(1, abs(yawRate) / 0.6)))   // steering flicks of the tail
        // motion 3: a hovering fish trims with slow, small sweeps of the tail and the rear of the body (never a rigid plate)
        if hovering { ampT = max(ampT, sp.tailAmp * (0.14 + 0.06 * (AQNoise.value(idleT * 1.3, 4.4, seed: 69)))) }
        ampT = max(ampT, sp.tailAmp * (0.42 + 0.25 * min(1, max(0, vfNow) / (0.9 * L))) * scull.cruise)
        amp += (ampT - amp) * min(1, h * (ampT > amp ? 14 : 3))
        phase += 2 * .pi * freq * h
        if phase > 2000 { phase -= 2 * .pi * 300 }
        let K = sp.thrustBL * L
        acc += fwd * (K * drive * (0.5 + sin(phase) * sin(phase)))
        vel += acc * h

        // ---- drag of a tall disc: broadside motion dies fast, edgewise slowly
        fwd = forward
        var vf = simd_dot(vel, fwd), vs = simd_dot(vel, side), vu = simd_dot(vel, up)
        vf -= (vf / sc.glideTau + sp.quadDrag * vf * abs(vf)) * h
        vs *= exp(-h / sc.lateralTau)
        vu *= exp(-h / sc.verticalTau)
        vel = fwd * vf + side * vs + up * vu
        // round 3: a hovering angelfish holds its place in the current (the sculling fins do it); only a quarter
        // of the drift reaches it, all of it in a dart. A slow 1.8x fish with the full drift was carried for tens
        // of centimetres between brain updates.
        pos += (vel + flow * 0.5 * (darting ? 1 : 0.25)) * h

        // ---- spine: a slight bend into the turn, the tail as the rudder
        // (motion 3 round 2: a slow turn curves the body more, 0.55 rad per rad/s with little way on, was 0.32)
        let slowTurn: Float = 0.32 + 0.23 * (1 - scull.cruise)
        let bendT = max(-0.45, min(0.45, -yawRate * slowTurn - (yawRate - scull.prevYawRate) / h * 0.04))
        bend += (bendT - bend) * min(1, h * 6)
        cstart *= exp(-h * 18)
        headLift += (0 - headLift) * min(1, h * 4)

        // ---- stays upright; a slight lean in a fast turn and in the dart
        let rollT = max(-0.18, min(0.18, -yawRate * max(0, vf) / L * 0.05)) + rollBias
        roll += (rollT - roll) * min(1, h * 3)

        // ---- accelerations in the body frame (smoothed a little: the strokes jitter)
        let aW = (vel - scull.prevVel) / h
        scull.prevVel = vel
        scull.accSmooth += (aW - scull.accSmooth) * min(1, h * 12)
        let aF = simd_dot(scull.accSmooth, fwd) / L, aS = simd_dot(scull.accSmooth, side) / L, aU = simd_dot(scull.accSmooth, up) / L
        let yawAccNow = (yawRate - scull.prevYawRate) / h
        scull.prevYawRate = yawRate

        // ---- pectorals: alternating rowing, harder with effort and on the outside of a turn; folded in a dart
        // (motion 3: the hovering stroke is wider, 0.3 rad from 0.16: a hovering angelfish fans its pectorals all the time)
        var base: Float = 0.95, pa: Float = ((hovering ? 0.3 : 0.16) + 0.42 * scull.effort) * (1 - 0.55 * scull.cruise) + 0.18 * min(1, abs(yawRate) / 0.5)
        base -= 0.25 * scull.cruise           // travelling: the pectorals held closer to the body
        if vf > intent.speed + 0.15 * L && !darting { base += 0.35 }    // braking: both fins forward
        if darting { base = 0.18; pa = 0.04 }
        scull.pecAmp += (pa - scull.pecAmp) * min(1, h * 4)
        let asym = max(-0.3, min(0.3, yawRate * 0.35))
        var yo: Float = 0
        if yawnT >= 0 { yawnT += h; yo = yawnOpen; if yawnT > 1.1 * sp.timeScale { yawnT = -1 } }
        let tR = base + scull.pecAmp * sin(pecPhase) + max(0, asym) + 0.6 * yo
        let tL = base + scull.pecAmp * sin(pecPhase + .pi) + max(0, -asym) + 0.6 * yo
        let pk = min(1, h * (darting ? 20 : 14))
        pecR += (tR - pecR) * pk; pecL += (tL - pecL) * pk
        flutter += h * 2 * .pi * (1.6 + 0.6 * scull.effort + 1.5 * drive)

        // ---- median fins: lowered a little in a dart, rippling all the time (harder when holding station)
        let erectT: Float = darting ? 0.25 : 1
        erect += (erectT - erect) * min(1, h * (darting ? 10 : 2.5))
        scull.finPhase += 2 * .pi * sc.rippleHz * (0.75 + 0.7 * scull.effort) * (1 + 0.25 * tNoise) * h
        if scull.finPhase > 2000 { scull.finPhase -= 2 * .pi * 300 }
        // (motion 3: the dorsal and anal ripple never drops below 0.6 of its amplitude while hovering, was 0.38)
        let ripT = darting ? sc.rippleAmp * 0.15 : sc.rippleAmp * ((hovering ? 0.6 : 0.38) + 0.62 * scull.effort)
        scull.ripple += (ripT - scull.ripple) * min(1, h * 2)

        // ---- the tall fins as damped springs: tips trail the body's rotation and acceleration
        let tsc = sp.timeScale
        func spring(_ x: inout Float, _ v: inout Float, _ target: Float, hz: Float, zeta: Float) {
            let w = 2 * Float.pi * hz / tsc
            v += (w * w * (target - x) - 2 * zeta * w * v) * h
            x += v * h
        }
        // (capped below the gap between the dorsal tip and the caudal lobe: in a hard turn the tip used to
        // swing across the tail's plane)
        let latT = max(-0.085, min(0.085, -0.075 * yawRate - 0.02 * yawAccNow - 0.14 * aS))
        spring(&scull.lat, &scull.latV, latT, hz: 1.5, zeta: 0.32)
        let sweepT = max(-0.25, min(0.75, 0.32 * min(1, max(0, vf) / (2.2 * L)) + 0.16 * aF + (1 - erect) * sc.dorsalFold))
        spring(&scull.sweep, &scull.sweepV, sweepT, hz: 1.1, zeta: 0.4)
        let plT = max(-0.3, min(0.3, -0.35 * pitchRate - 0.05 * aU))
        spring(&scull.pitchLag, &scull.pitchLagV, plT, hz: 1.2, zeta: 0.35)

        // ---- ventral filaments: a two-link pendulum in two planes, light damping, the tip lagging the root
        let tw = AQNoise.value(scull.finPhase * 0.21, 5.5, seed: 31) - 0.5
        let rootLatT = max(-0.6, min(0.6, -0.16 * aS - 0.25 * yawRate - 0.05 * yawAccNow + tw * 0.08 + scull.ventSide))
        spring(&scull.ventLat.x, &scull.ventLatV.x, rootLatT, hz: 0.9, zeta: 0.2)
        spring(&scull.ventLat.y, &scull.ventLatV.y, scull.ventLat.x, hz: 0.65, zeta: 0.16)
        let rootForeT = max(-0.7, min(0.7, 0.5 * min(1, max(0, vf) / (2.5 * L)) + 0.2 * aF - 0.12 * aU + 0.3 * pitch + scull.ventReach))
        spring(&scull.ventFore.x, &scull.ventForeV.x, rootForeT, hz: 0.8, zeta: 0.22)
        spring(&scull.ventFore.y, &scull.ventForeV.y, scull.ventFore.x, hz: 0.6, zeta: 0.18)
        scull.ventLat = simd_clamp(scull.ventLat, SIMD2(repeating: -0.7), SIMD2(repeating: 0.7))
        scull.ventFore = simd_clamp(scull.ventFore, SIMD2(repeating: -0.75), SIMD2(repeating: 0.8))

        // ---- breathing and eyes (slow, calm; faster after a dart)
        exert *= exp(-h / 12)
        breath += 2 * .pi * sp.breathHz * (1 + 1.0 * exert) * h
        // round 4: each eye on its own (Eyes/FishGaze.swift)
        gaze.step(h, pos: pos, yaw: yaw, pitch: pitch, L: L, ts: sp.timeScale, alert: min(1, exert * 2))
        look.step(h, fright: max(intent.urgency, scull.dartRequest > 0 ? 0.6 : 0))
        scull.gape += (0 - scull.gape) * min(1, h * 6)
    }

    /// The shader uniforms for a sculling fish: the shared set plus the ripple phase in fs_life.w and the gape.
    var scullUniforms: FishSwimUniforms {
        var u = uniforms
        u.life.w = scull.finPhase
        u.fins.w = max(u.fins.w * 0.5, max(scull.gape, gapeBias))
        return u
    }
}
