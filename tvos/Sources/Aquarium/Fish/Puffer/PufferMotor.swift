import Foundation
import simd

// The puffer's hover gait: a nearly rigid body moved by its fins.
//
// The brain asks for a place to be and a way to face (PufferCommand). A controller turns that into the
// force and the yaw torque it needs, in the body frame; the fins can only give so much of each (a
// puffer backs up and side-slips weakly, turns on the spot well, and cannot sprint except with its
// tail), and what they give pulses with their beat. Then the fin motion is derived from what they are
// delivering, never from a loop:
//
// - dorsal and anal fins flap side to side together: forward thrust; amplitude and rate rise with the
//   forward force; they keep a slow idle flutter even at rest, as a real puffer's do;
// - pectorals fan all the time (station keeping) with a ripple down the fan; harder for backing,
//   braking, rising and sinking; the outside fin of a turn works harder (asymmetric fanning is the
//   yaw); they swing further out when braking or backing;
// - the caudal fin is folded and a little curled to one side when idle, opens with speed, steers as a
//   rudder in a moving turn, and beats only in a burst (the body wave on the rear third).
//
// Inflation lives here too (the brain triggers it): a gulping swell over about a second, buoyant and
// slow with the fins paddling fast and nearly uselessly, bobbing and rolling a little, then a slower
// deflation in spurts and a shake back into shape. The eyes are two independent PufferEye.
// Deterministic: fixed steps from a forked AquariumRandom.

/// What the brain wants this instant.
public struct PufferCommand {
    /// Where to be (true cm); nil: hold position against drift.
    public var target: SIMD3<Float>?
    /// Heading to hold (world yaw, 0 = facing +x); nil: face the way it is going.
    public var faceYaw: Float?
    /// Nose up (+) or down (-) (rad).
    public var facePitch: Float = 0
    /// Speed cap (cm/s).
    public var speed: Float = 6
    /// Allow backing up for short moves behind it instead of turning round.
    public var allowBack = true
    /// A tail burst now.
    public var burst = false
    /// Eye targets (world, true cm); nil: that eye looks about on its own.
    public var lookRight: SIMD3<Float>?
    public var lookLeft: SIMD3<Float>?
    /// Mouth open 0...1 (a peck).
    public var gape: Float = 0
    public init() {}
}

/// One eye: swivels on its own with saccades, fixates when given a target, roams when not.
struct PufferEye {
    let side: Float                  // +1 right, -1 left
    var yaw: Float = 0.15, pitch: Float = 0
    var tYaw: Float = 0.15, tPitch: Float = 0
    var wait: Float = 0.5
    var fixating = false
    static let yawRange: ClosedRange<Float> = -0.35 ... 1.0
    static let pitchRange: ClosedRange<Float> = -0.5 ... 0.55

    /// `dir`: unit direction to the target in the fish's model frame (nil: roam).
    mutating func step(_ h: Float, dir: SIMD3<Float>?, rng: inout AquariumRandom, alert: Float, turn: Float = 0) {
        wait -= h
        // round 4: counter-rotation, the eye holds the world while the body turns, then snaps forward into the turn
        if dir == nil {
            yaw -= side * turn * 0.85; tYaw -= side * turn * 0.85
            if tYaw < PufferEye.yawRange.lowerBound - 0.02 { tYaw = rng.range(0.3, 0.7); wait = rng.range(0.4, 1.2) }
            if tYaw > PufferEye.yawRange.upperBound + 0.02 { tYaw = rng.range(-0.2, 0.15); wait = rng.range(0.4, 1.2) }
        }
        var want: SIMD2<Float>?
        if let d = dir {
            // this eye's pole is (side * sin yaw * cos pitch, sin pitch, side * cos yaw * cos pitch)
            let y = atan2(d.x, d.z * side), p = asin(max(-1, min(1, d.y)))
            if PufferEye.yawRange.contains(y) || d.x > 0.2 {
                want = SIMD2(min(max(y, PufferEye.yawRange.lowerBound), PufferEye.yawRange.upperBound),
                             min(max(p, PufferEye.pitchRange.lowerBound), PufferEye.pitchRange.upperBound))
            }
        }
        if let w = want {
            // fixation: a saccade when the target has moved off the fovea, otherwise hold (tiny drift)
            if !fixating || abs(w.x - tYaw) > 0.07 || abs(w.y - tPitch) > 0.07 || wait <= 0 {
                tYaw = w.x + rng.range(-0.02, 0.02); tPitch = w.y + rng.range(-0.02, 0.02)
                wait = rng.range(0.25, 0.9)
            }
            fixating = true
        } else {
            fixating = false
            if wait <= 0 {
                // roaming: a new direction every so often, mostly ahead and level, sometimes far round
                // (owner, round 4: "the eyes ... need to move around like it's looking around at different places":
                // big jumps to clearly different places, each eye its own, then long holds while it studies them)
                var ny: Float, np: Float
                repeat {
                    ny = rng.range(-0.35, 1.0); np = rng.range(-0.42, 0.45)
                } while abs(ny - tYaw) + abs(np - tPitch) < 0.45
                tYaw = ny; tPitch = np
                wait = rng.range(1.2, 3.6) * (1 - 0.5 * alert)
            }
        }
        // while it holds, the eye creeps a little (it is studying the thing), so a hold is alive, not frozen
        if !fixating { tYaw += 0.05 * h * sin(wait * 1.7 + side); tPitch += 0.04 * h * cos(wait * 1.3) }
        // saccadic: fast exponential approach (about 40 ms)
        let k = min(1, h * 26)
        yaw += (tYaw - yaw) * k
        pitch += (tPitch - pitch) * k
    }
}

struct PufferMotor {
    let ps: PufferSpec
    let L: Float
    var pos: SIMD3<Float>
    var vel = SIMD3<Float>.zero
    var yaw: Float
    var pitch: Float = 0
    var roll: Float = 0
    var yawRate: Float = 0
    var pitchRate: Float = 0
    var rollRate: Float = 0
    var yawAcc: Float = 0
    // fins
    var medPhase: Float = 0, medAmp: Float = 0.15, medHz: Float = 1.6
    var pecPhaseR: Float = 0, pecPhaseL: Float = 1.3
    var pecAmpR: Float = 0.2, pecAmpL: Float = 0.2
    var pecBaseR: Float = 1.2, pecBaseL: Float = 1.2
    var caudalYaw: Float = 0, caudalSpread: Float = 0.2, caudalCurl: Float = 0.2, caudalFlutter: Float = 0.2
    var curlWait: Float = 4
    // tail burst
    var burstT: Float = -1
    var wavePhase: Float = 0, waveAmp: Float = 0
    // inflation
    enum Puff: Equatable { case none, inflating, full, deflating, shake }
    var puff: Puff = .none
    var puffT: Float = 0
    var puffHold: Float = 6
    var puffDeflate: Float = 5
    var inflate: Float = 0
    var spines: Float = 0
    var shake: Float = 0
    /// The swell, gulp by gulp: how many gulps, and the mouth for each.
    var gulps = 4
    var gulpGape: Float = 0
    /// The deflation in stages: levels to fall to, each release followed by a pause.
    var stages: [(level: Float, release: Float, pause: Float)] = []
    var stage = 0
    var stageFrom: Float = 1
    /// Water squirting out of the mouth at a release (0...1): mouth open, a little jolt backwards.
    var squirt: Float = 0
    /// Fins in a flurry while puffed (they jitter in rate and reach).
    var flurry: Float = 0
    var yawnT: Float = -1
    // life
    var breath: Float = 0
    var gape: Float = 0
    var eyeR = PufferEye(side: 1), eyeL = PufferEye(side: -1)
    var eyeLastYaw: Float?
    var alert: Float = 0
    var t: Float = 0
    var rng: AquariumRandom

    init(spec: PufferSpec, length: Float, position: SIMD3<Float>, yaw: Float, rng: AquariumRandom) {
        ps = spec; L = length; pos = position; self.yaw = yaw; self.rng = rng
        medPhase = self.rng.range(0, 6.28); pecPhaseR = self.rng.range(0, 6.28); pecPhaseL = self.rng.range(0, 6.28)
        breath = self.rng.range(0, 6.28)
        caudalCurl = self.rng.range(-0.3, 0.3)
    }

    var forward: SIMD3<Float> { SIMD3(cos(yaw) * cos(pitch), sin(pitch), -sin(yaw) * cos(pitch)) }
    var right: SIMD3<Float> { SIMD3(sin(yaw), 0, cos(yaw)) }
    var up: SIMD3<Float> { simd_cross(right, forward) }
    var puffing: Bool { puff != .none }

    /// Start a puff (ignored while one is running).
    mutating func startPuff() {
        guard puff == .none else { return }
        puff = .inflating; puffT = 0
        puffHold = rng.range(1.5, 3)   // (motion 3: brief, was 4.5 to 8.5 s held as a spiky ball)
        gulps = rng.unit() < 0.5 ? 3 : 4
        // the water goes out in three or four spurts, each a quick release and then a pause, the last the
        // longest; the whole deflation takes four to seven seconds
        let n = rng.unit() < 0.55 ? 3 : 4
        var levels: [Float] = []
        var l: Float = 1
        for k in 0..<n {
            let left = Float(n - k)
            l -= l / left * rng.range(0.75, 1.2)
            levels.append(k == n - 1 ? 0 : max(0.05, l))
        }
        stages = levels.enumerated().map { k, lv in (lv, rng.range(0.28, 0.5), k == n - 1 ? 0.3 : rng.range(0.7, 1.6)) }
        stage = 0
        puffDeflate = stages.reduce(0) { $0 + $1.release + $1.pause }
    }

    /// Start a yawn (the mouth wide, the fins spread), ignored while puffing.
    mutating func yawn() { if yawnT < 0 && puff == .none { yawnT = 0 } }
    var yawnOpen: Float {
        guard yawnT >= 0 else { return 0 }
        let x = yawnT / 1.3
        return x < 0.4 ? aqSstep(0, 0.4, x) : (x < 0.72 ? 1 : 1 - aqSstep(0.72, 0.9, x))
    }

    /// Eye's world position (for aiming).
    func eyeWorld(_ side: Float, eyeSH: SIMD2<Float>, eyeZ: Float) -> SIMD3<Float> {
        let local = SIMD3<Float>(0.5 - eyeSH.x, eyeSH.y, side * eyeZ) * L
        return pos + forward * local.x + up * local.y + right * local.z
    }

    /// Unit direction in model space from an eye to a world point.
    func modelDir(from eye: SIMD3<Float>, to p: SIMD3<Float>) -> SIMD3<Float> {
        let d = p - eye
        let l = simd_length(d)
        guard l > 1e-4 else { return SIMD3(1, 0, 0) }
        let w = d / l
        return SIMD3(simd_dot(w, forward), simd_dot(w, up), simd_dot(w, right))
    }

    mutating func step(_ h: Float, cmd: PufferCommand, flow: SIMD3<Float>, eyeSH: SIMD2<Float>, eyeZ: Float) {
        t += h
        let L = self.L, ps = self.ps
        stepPuff(h)
        let infl = inflate
        let auth = 1 - 0.85 * infl                       // what the fins can still do while inflated
        var fwd = forward, rt = right, upv = up

        // ---- where it wants to go
        var vDes = SIMD3<Float>.zero
        var behind = false
        if let tg = cmd.target, !puffing || puff == .shake {
            let e = tg - pos
            let dist = simd_length(e)
            if dist > 1e-3 {
                let sp = min(cmd.speed, max(0, dist - 0.15) * 0.85)
                vDes = e / dist * sp
                behind = simd_dot(e, fwd) < -0.2 * dist && dist < 1.4 * L
            }
        }
        let aDes = (vDes - vel) / 0.75
        // ---- heading
        var wantYaw = yaw
        if let fy = cmd.faceYaw { wantYaw = fy }
        else if simd_length(SIMD2(vDes.x, vDes.z)) > 0.12 * L && !(behind && cmd.allowBack) { wantYaw = atan2(-vDes.z, vDes.x) }
        if puffing && puff != .shake { wantYaw = yaw }
        let err = aqWrap(wantYaw - yaw)
        // ---- body-frame demand, limited to what the fins can give
        var ax = simd_dot(aDes, fwd), az = simd_dot(aDes, rt), ay = simd_dot(aDes, upv)
        // turn first, then go: little forward thrust while facing well off the way
        if cmd.faceYaw == nil && abs(err) > 0.6 && ax > 0 { ax *= 0.3 }
        ax = min(max(ax, -ps.accelBack * L * auth), ps.accelForward * L * auth)
        az = min(max(az, -ps.accelSide * L * auth), ps.accelSide * L * auth)
        ay = min(max(ay, -ps.accelVertical * L * auth), ps.accelVertical * L * auth)
        var yawA = min(max(err * 5.0 - yawRate * 3.2, -ps.yawAccel * auth), ps.yawAccel * auth)
        if puffing && puff != .shake { yawA = 0 }
        // ---- tail burst
        if cmd.burst && burstT < 0 && !puffing { burstT = 0 }
        var bursting = false
        if burstT >= 0 {
            burstT += h
            if burstT < 0.42 {
                bursting = true
                ax = max(ax, ps.burstBL * L / 0.45)
            } else { burstT = -1 }
        }
        // ---- the fins' beat pulses the thrust
        let pulse = 1 + 0.28 * sin(2 * medPhase)
        var acc = fwd * ax * (ax > 0 ? pulse : 1) + rt * az + upv * ay
        // buoyant while inflated; a slight sink when the fins pause (it is close to neutral)
        acc.y += 2.4 * infl
        // each gulp draws it forward a little, each spurt of water out of the mouth jolts it back
        acc += fwd * (gulpGape * 0.5 - squirt * 2.2) * L
        // the water is never quite still: small smooth pushes the fins must correct
        let tn = t * 0.37
        acc += SIMD3(AQNoise.fbm(tn, 1.7, octaves: 2, seed: 301) - 0.5, AQNoise.fbm(tn, 5.3, octaves: 2, seed: 302) - 0.5,
                     AQNoise.fbm(tn, 9.1, octaves: 2, seed: 303) - 0.5) * 0.9
        vel += acc * h
        // ---- drag, anisotropic and much higher inflated
        let dk = 1 + 3.5 * infl
        var vf = simd_dot(vel, fwd), vs = simd_dot(vel, rt), vv = simd_dot(vel, upv)
        vf *= exp(-h * dk / ps.dragForward); vs *= exp(-h * dk / ps.dragSide); vv *= exp(-h * dk / ps.dragVertical)
        let quad: Float = 0.012
        vf -= quad * vf * abs(vf) * h
        vel = fwd * vf + rt * vs + upv * vv
        // round 3: the fins hold it in the current (a third of the drift reaches it); puffed up it is carried
        pos += (vel + flow * (0.45 + 0.4 * infl) * (0.3 + 0.7 * infl)) * h

        // ---- yaw, pitch, roll
        yawAcc = yawA
        yawRate += yawA * h
        yawRate *= exp(-h * 1.6 * dk)
        if puffing && puff != .shake {
            // the ball turns slowly and helplessly; a fin flurry kicks it round a little
            yawRate += ((AQNoise.fbm(t * 0.25, 3.3, octaves: 2, seed: 304) - 0.5) * 0.5 + (flurry - 0.5) * 0.35) * h * infl
        }
        yawRate = min(max(yawRate, -ps.yawRateMax), ps.yawRateMax)
        yaw = aqWrap(yaw + yawRate * h)
        var wantPitch = min(max(cmd.facePitch, -ps.pitchDown), ps.pitchUp)
        let vh = simd_length(SIMD2(vDes.x, vDes.z))
        if cmd.facePitch == 0 && vh > 0.1 * L { wantPitch += max(-0.2, min(0.2, atan2(vDes.y, vh) * 0.3)) }
        var wantRoll = max(-0.2, min(0.2, -yawRate * max(0, vf) / L * 0.05))
        if puffing && puff != .shake {
            // a ball bobs and rolls awkwardly; it cannot hold its trim, and the fins' flurries tip it about
            wantPitch = infl * (0.26 * (AQNoise.fbm(t * 0.45, 7.1, octaves: 2, seed: 305) - 0.5) * 2 + 0.1 * sin(t * 1.9) * flurry)
            wantRoll = infl * (0.42 * (AQNoise.fbm(t * 0.38, 2.6, octaves: 2, seed: 306) - 0.5) * 2 + 0.12 * sin(t * 2.3 + 1) * flurry)
        }
        pitchRate += ((wantPitch - pitch) * 2.4 - pitchRate * 2.2) * h * 3
        pitch += pitchRate * h
        rollRate += ((wantRoll - roll) * 3 - rollRate * 2.5) * h * 3
        roll += rollRate * h
        fwd = forward; rt = right; upv = up
        _ = rt; _ = upv

        // ---- fins from what they deliver
        let fD = max(0, ax) / (ps.accelForward * L), bD = max(0, -ax) / (ps.accelBack * L)
        let sD = abs(az) / (ps.accelSide * L), vD = abs(ay) / (ps.accelVertical * L)
        let yD = yawA / ps.yawAccel
        let spd = simd_length(vel) / L
        // (motion 3 round 2: never below 0.3 rad, was 0.12: a puffer's dorsal and anal scull all the time, harder to go)
        var medA = 0.3 + 0.4 * min(1, fD) + 0.16 * min(1, bD) + 0.14 * min(1, abs(yD)) + 0.08 * sD
        var medF = ps.medianHz.lowerBound + (ps.medianHz.upperBound - ps.medianHz.lowerBound) * min(1, 0.85 * fD + 0.25 * vD + 0.3 * abs(yD))
        let pd = 0.22 + 0.5 * min(1, bD) + 0.35 * min(1, vD) + 0.22 * min(1, fD) + 0.25 * sD
        // (motion 3 round 2: the pectorals fan wider, 0.42 rad at rest from 0.3, and a turn on the spot is fin work: the
        // outside fan beats harder)
        var pR = 0.42 + 0.4 * pd + 0.4 * max(0, yD) + 0.15 * max(0, -az / (ps.accelSide * L))
        var pL = 0.42 + 0.4 * pd + 0.4 * max(0, -yD) + 0.15 * max(0, az / (ps.accelSide * L))
        var pF = ps.pecHz.lowerBound + (ps.pecHz.upperBound - ps.pecHz.lowerBound) * min(1, pd)
        var baseR = 0.95 + 0.35 * min(1, bD + vD * 0.5) - 0.3 * min(1, fD) + 0.12 * max(0, yD)
        var baseL = 0.95 + 0.35 * min(1, bD + vD * 0.5) - 0.3 * min(1, fD) + 0.12 * max(0, -yD)
        if bursting { medA = 0.12; pR = 0.05; pL = 0.05; baseR = 0.35; baseL = 0.35 }
        if infl > 0.05 {
            // fins stick out of the ball and paddle frantically, to little effect, in irregular flurries
            let k = min(1, infl * 1.4)
            flurry = AQNoise.fbm(t * 1.1, 8.8, octaves: 2, seed: 307)
            let fr = 0.75 + 0.5 * flurry
            medA += (0.62 * fr - medA) * k; medF += (8.5 * fr / ps.timeScale - medF) * k
            pR += (0.66 * fr - pR) * k; pL += (0.6 * (1.6 - fr) - pL) * k; pF += (13.5 * fr / ps.timeScale - pF) * k
            // (swung out about 65 degrees, not straight out: a fan square to the flank is edge on from the side and vanishes)
            baseR += (1.12 - baseR) * k; baseL += (1.12 - baseL) * k
        }
        if yawnT >= 0 {
            // a yawn: fins spread wide while the mouth gapes
            yawnT += h
            let y = yawnOpen
            baseR += 0.45 * y; baseL += 0.45 * y; medA += 0.15 * y
            if yawnT > 1.3 { yawnT = -1 }
        }
        if shake > 0 { pF += 4 * shake; pR += 0.3 * shake; pL += 0.3 * shake }
        let fk = min(1, h * 5)
        medAmp += (medA - medAmp) * fk; medHz += (medF - medHz) * fk
        pecAmpR += (pR - pecAmpR) * fk; pecAmpL += (pL - pecAmpL) * fk
        pecBaseR += (baseR - pecBaseR) * min(1, h * 4); pecBaseL += (baseL - pecBaseL) * min(1, h * 4)
        medPhase += 2 * .pi * medHz * h
        // each pectoral keeps its own rhythm, nudged by noise (they beat independently)
        let jR = 0.9 + 0.2 * AQNoise.value(t * 0.6, 1.1, seed: 311), jL = 0.9 + 0.2 * AQNoise.value(t * 0.6, 4.4, seed: 312)
        pecPhaseR += 2 * .pi * pF * jR * h
        pecPhaseL += 2 * .pi * pF * jL * h
        if medPhase > 3000 { medPhase -= 2 * .pi * 400 }
        if pecPhaseR > 3000 { pecPhaseR -= 2 * .pi * 400 }
        if pecPhaseL > 3000 { pecPhaseL -= 2 * .pi * 400 }
        // caudal: folded and curled at rest; opens with speed; a rudder in a moving turn
        curlWait -= h
        if curlWait <= 0 { caudalCurl = rng.range(-0.32, 0.32); curlWait = rng.range(4, 14) }
        let moving = min(1, spd / 0.45)
        let rudder = max(-0.6, min(0.6, 0.35 * yawRate + 0.12 * yD)) * (0.35 + 0.65 * moving)
        var cy = rudder + caudalCurl * (1 - moving) * (1 - infl)
        var spread = 0.18 + 0.5 * moving + 0.3 * min(1, fD)
        if bursting { spread = 1; cy = 0 }
        if infl > 0.05 { spread += (0.85 - spread) * infl; cy += 0.25 * sin(medPhase * 0.5) * infl }
        caudalYaw += (cy - caudalYaw) * min(1, h * 4)
        caudalSpread += (spread - caudalSpread) * min(1, h * 5)
        caudalFlutter = 0.25 + 1.2 * moving + 2 * infl
        // tail-burst body wave (and the shake)
        let wa: Float = bursting ? 0.085 : (shake > 0 ? 0.06 * shake : 0.0)
        waveAmp += (wa - waveAmp) * min(1, h * (wa > waveAmp ? 20 : 6))
        wavePhase += 2 * .pi * (bursting ? 4.2 : 6.0) * h
        if wavePhase > 3000 { wavePhase -= 2 * .pi * 400 }

        // ---- breathing, the mouth, the eyes
        breath += 2 * .pi * (1.05 + 1.2 * alert + 0.8 * infl) * h
        gape += (max(max(cmd.gape, gulpGape), max(squirt * 0.9, yawnOpen * 1.3)) - gape) * min(1, h * 16)
        alert *= exp(-h / 6)
        let eR = eyeWorld(1, eyeSH: eyeSH, eyeZ: eyeZ), eL = eyeWorld(-1, eyeSH: eyeSH, eyeZ: eyeZ)
        // round 4: with nothing to watch from the brain, each eye takes the most striking thing on its side (the net, a
        // falling sleeve, a fresh splash: Eyes/FishGaze.swift FishLookField) and follows it
        let turn = eyeLastYaw.map { aqWrap(yaw - $0) } ?? 0
        eyeLastYaw = yaw
        func interest(_ e: SIMD3<Float>, _ side: Float) -> SIMD3<Float>? {
            var best: (SIMD3<Float>, Float)?
            for p in FishLookField.points where p.salience > 0.45 {
                let d = modelDir(from: e, to: p.position)
                guard d.z * side > -0.3 || d.x > 0.5 else { continue }
                let sc = p.salience / (1 + simd_length(p.position - e) / 80)
                if sc > (best?.1 ?? 0) { best = (p.position, sc) }
            }
            return best?.0
        }
        let lr = cmd.lookRight ?? interest(eR, 1), ll = cmd.lookLeft ?? interest(eL, -1)
        eyeR.step(h, dir: lr.map { modelDir(from: eR, to: $0) }, rng: &rng, alert: alert, turn: turn)
        eyeL.step(h, dir: ll.map { modelDir(from: eL, to: $0) }, rng: &rng, alert: alert, turn: turn)
    }

    private mutating func stepPuff(_ h: Float) {
        puffT += h
        gulpGape = 0
        squirt = max(0, squirt - h * 3)
        switch puff {
        case .none:
            inflate += (0 - inflate) * min(1, h * 3)
            flurry = 0
        case .inflating:
            // gulps: the mouth opens, a gulp of water goes in and the body jumps a size, three or four times
            // over about a second, each gulp a little smaller than the last
            let T: Float = 0.3 * Float(gulps) * ps.timeScale
            let g = min(Float(gulps) - 1e-4, puffT / T * Float(gulps))
            let k = Float(Int(g)), fr = g - k
            let share: (Float) -> Float = { j in 1 - pow(0.62, j) }
            let total = share(Float(gulps))
            let lo = share(k) / total, hi = share(k + 1) / total
            gulpGape = fr < 0.55 ? 0.95 * sin(Float.pi * fr / 0.55) : 0
            inflate = max(inflate, lo + (hi - lo) * aqSstep(0.15, 0.7, fr))
            if puffT >= T { puff = .full; puffT = 0; inflate = 1 }
        case .full:
            // taut: a slight breathing of the ball as the fins work
            inflate = 1 - 0.02 * (1 - cos(puffT * 2.2))
            if puffT >= puffHold { puff = .deflating; puffT = 0; stage = 0; stageFrom = inflate }
        case .deflating:
            guard stage < stages.count else { puff = .shake; puffT = 0; inflate = 0; break }
            let st = stages[stage]
            if puffT < st.release {
                // a spurt: the mouth opens and the body drops a size, fast at first
                let x = puffT / st.release
                inflate = stageFrom + (st.level - stageFrom) * (1 - pow(1 - x, 2.2))
                squirt = max(squirt, sin(Float.pi * min(1, x * 1.15)))
            } else {
                inflate = st.level + 0.012 * sin((puffT - st.release) * 9) * exp(-(puffT - st.release) * 4) * st.level
            }
            if puffT >= st.release + st.pause {
                stageFrom = st.level; stage += 1; puffT = 0
                if stage >= stages.count { puff = .shake; puffT = 0; inflate = 0 }
            }
        case .shake:
            inflate = 0
            shake = max(0, 1 - puffT / 0.8)
            if puffT >= 0.8 { puff = .none; shake = 0 }
        }
        spines += (aqSstep(0.35, 0.95, inflate) - spines) * min(1, h * 3)
    }

    /// The shader uniforms for this instant (eyes set per side by the caller).
    func uniforms() -> (wave: SIMD4<Float>, bend: SIMD4<Float>, fins: SIMD4<Float>, fin: SIMD4<Float>, pec: SIMD4<Float>) {
        let shakeBend = shake > 0 ? 0.35 * shake * sin(t * 2 * .pi * 6) : 0
        let bendK = max(-0.4, min(0.4, -yawRate * 0.12)) + shakeBend
        let gill = 0.5 + 0.5 * sin(breath)
        let g = max(gape, max(0, sin(breath - 1.0)) * 0.12)
        return (SIMD4(wavePhase, waveAmp, 2 * .pi / 1.1, 0.9),
                SIMD4(bendK, 0, medPhase, caudalSpread),
                SIMD4(pecBaseR, pecBaseL, gill * (0.6 + 0.8 * alert), g),
                SIMD4(medAmp, caudalYaw, caudalFlutter * 0.02, 0),
                SIMD4(pecPhaseR, pecPhaseL, pecAmpR, pecAmpL))
    }

    /// The node's orientation: yaw, pitch, roll, plus the shake.
    var orientation: simd_quatf {
        let sy = shake > 0 ? 0.16 * shake * sin(t * 2 * .pi * 6) : 0
        return simd_quatf(angle: yaw + sy, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(0, 0, 1))
            * simd_quatf(angle: roll, axis: SIMD3(1, 0, 0))
    }
}
