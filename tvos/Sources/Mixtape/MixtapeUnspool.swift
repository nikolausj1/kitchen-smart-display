import SwiftUI
import simd

// MixtapeUnspool - the "unspool" gag (look-development prototype).
//
// The owner knocks on the TV: the deck door pops open, the cassette's tape
// springs out of its bottom edge in a loose mess and sits there; a yellow
// pencil comes in from the lower right, sticks into the right hub and twirls
// the tape back in; the pencil leaves, the door closes, the reels resume.
// Music keeps playing (nothing goes to Sonos); while the gag runs the reels,
// VU needles and tape counter stand still (MixtapeAnimatedLayer).
//
// Pieces, all in this file:
//   - UnspoolTimeline: the beats, and pure functions of t (door, pencil, wind);
//   - UnspoolTuning: every number of the ribbon simulation and its drawing,
//     with the three mess sizes (ported from the Python tuning prototype
//     proto/ribbon.py; keep the two in step);
//   - UnspoolRibbon: the ribbon itself, a Verlet chain with bending toward a
//     seeded rest curl, emitted from the two exits and wound in through the
//     right one. Plain loops over raw buffers (fast enough even at -Onone);
//   - MixtapeUnspool: one running gag (start time, seed, the ribbon), stepped
//     from the TimelineView like MixtapeClock;
//   - the drawing: UnspoolRibbonCanvas (shadow + twisted ribbon) and
//     UnspoolPencilCanvas (the pencil, its facets turning with the spin).
//
// Units: the simulation and every length here are px in a 1920 x 1080 frame,
// y down (the prototype's), mapped onto the view through MixFrame.
// By default the tape and pencil on screen are the pre-rendered Blender video
// (MixtapeUnspoolVideo.swift); the live ribbon and drawn pencil here are the
// debug fallback (debug.mixtapeLiveRibbon YES, or no video in the bundle).
// The real knock comes from the hub's tap queue (MixtapeModel.realKnock,
// `mixtape.knockEnabled`, default on). Debug hooks: debug.mixtapeKnock,
// debug.mixtapeMess, debug.mixtapeSeed, debug.mixtapeHoldAt,
// debug.mixtapeRibbon, debug.mixtapeLiveRibbon; and `debug.remote knock`.

extension Notification.Name {
    /// Sim debug: `debug.remote knock` (RootView) asks the Mixtape deck for the gag.
    static let mixtapeKnock = Notification.Name("mixtapeKnock")
}

// MARK: - Timeline

enum UnspoolTimeline {
    // Door: a damped spring to fully open. First overshoot peak at doorPeak,
    // its size set by doorZeta (0.62 = about 8% past open), settled by ~0.6 s.
    static let doorPeak = 0.30
    static let doorZeta = 0.62
    // Tape starts springing out (it ends at the size's burstEnd, UnspoolTuning).
    static let burst = 0.12
    // Pencil: slides in along its axis, seats with a small clunk.
    static let pencilIn = 4.0
    static let seat = 4.9
    static let slideInShape = 2.5      // slide = travel (1 - u^shape)^2
    static let clunkTime = 0.14
    static let clunkDepth = 5.0        // frame px, the push past the seat
    static let clunkKick = 7.0         // frame px, the eraser end's jolt
    // Twirl: about 8 turns clockwise, ramping in and out over twirlRamp.
    static let twirlEnd = 8.9
    static let turns = 8.0
    static let twirlRamp = 0.55
    static let windEnd = 8.7           // all tape in by here
    // Pencil leaves the way it came.
    static let pencilOut = 9.7
    // Door closes (smoothstep, like the normal door), and the gag ends.
    static let doorClose = 9.6
    static let end = 10.2
    /// How far along its axis the pencil starts / leaves (frame px): enough
    /// to clear the bottom edge of the frame from the right hub.
    static let pencilTravel = 1150.0
    /// The eraser end's twirl wobble radius (frame px) at full spin speed.
    static let wobbleRadius = 22.0

    static func smooth(_ u: Double) -> Double { let c = min(1, max(0, u)); return c * c * (3 - 2 * c) }

    /// Door open amount, 0 shut, 1 open; overshoots past 1 once on the pop.
    static func doorOpen(_ t: Double) -> Double {
        guard t > 0, t < end else { return 0 }
        let wd = Double.pi / doorPeak
        let w = wd / sqrt(1 - doorZeta * doorZeta)
        let s = doorZeta * w
        var x = 1 - exp(-s * t) * (cos(wd * t) + s / wd * sin(wd * t))
        if t > doorClose { x *= 1 - smooth((t - doorClose) / (end - doorClose)) }
        return x
    }

    /// Twirl angle in radians, clockwise on screen: 0 before the seat, the
    /// full turns after twirlEnd (a whole number of turns, so the hub lands
    /// where it started). Trapezoidal speed: ramp in, steady, ramp out.
    static func spin(_ t: Double) -> Double {
        let T = twirlEnd - seat, r = twirlRamp
        let total = turns * 2 * .pi
        let vmax = total / (T - r)
        let tau = t - seat
        if tau <= 0 { return 0 }
        if tau >= T { return total }
        if tau < r { return 0.5 * vmax * tau * tau / r }
        if tau < T - r { return 0.5 * vmax * r + vmax * (tau - r) }
        let rem = T - tau
        return total - 0.5 * vmax * rem * rem / r
    }

    /// Spin speed, 0...1 of the steady rate (drives the wobble).
    static func spinRate(_ t: Double) -> Double {
        let T = twirlEnd - seat, r = twirlRamp, tau = t - seat
        if tau <= 0 || tau >= T { return 0 }
        if tau < r { return tau / r }
        if tau > T - r { return (T - tau) / r }
        return 1
    }

    struct PencilPose {
        /// Distance (frame px) the tip sits back along the axis from the hub
        /// centre (0 = seated; negative = pushed past it by the clunk).
        var slide: Double
        /// Twirl angle, radians, clockwise.
        var spin: Double
        /// Wobble amount 0...1 (the eraser end circles once per turn).
        var wobble: Double
        /// Eraser-end jolt across the axis (frame px), the seat's clunk.
        var jolt: Double
    }

    /// The pencil at time t, nil while it is off-screen.
    static func pencil(_ t: Double) -> PencilPose? {
        guard t > pencilIn, t < pencilOut else { return nil }
        var slide = 0.0, jolt = 0.0
        if t < seat {
            let u = (t - pencilIn) / (seat - pencilIn)
            // Steady at first, then decelerating into the hub: at 4.6 about
            // 40% of the travel is still to go.
            slide = pencilTravel * pow(1 - pow(u, slideInShape), 2)
        } else if t > twirlEnd {
            let u = (t - twirlEnd) / (pencilOut - twirlEnd)
            slide = pencilTravel * pow(u, 2.2)              // eases in, away
        }
        if t >= seat && t < seat + clunkTime {
            let k = (t - seat) / clunkTime
            slide -= clunkDepth * sin(.pi * k) * (1 - k)
            jolt = clunkKick * sin(2 * .pi * k) * (1 - k)
        }
        return PencilPose(slide: slide, spin: spin(t), wobble: spinRate(t), jolt: jolt)
    }
}

// MARK: - Tuning

/// One mess size (SIZES[...] in proto/tune/ribbon4.py).
struct UnspoolSizeSpec {
    var length: Double                     // L, nominal tape length (px); the nest decides N
    var loops: ClosedRange<Int>            // loop count range
    var dmax: Double                       // axis length of the longest straight-down loop
    var sideShort: Double                  // side_short: outer loops shorter (+) or longer (-)
    var wfrac: ClosedRange<Double>         // loop width as a share of its length...
    var wmin: Double, wmax: Double         // ...clamped to this
    var curlChance: Double                 // curl_p: small curl at a loop tip
    var box: (x0: Double, y0: Double, x1: Double, y1: Double)   // where the chain may lie
    var want: (w: Double, h: Double)       // bbox the scorer pushes toward
    var cover: Double                      // target of the cover proxy
    var burstEnd: Double                   // burst, emission ends (s)
    var margin: Double = 26.0              // MARGIN, the nest is built inside box inset by this...
    var marginBottom: Double? = nil        // mbot, ...and this at the bottom (default: margin)
}

/// Every tunable number of the ribbon: the nest generator, the dynamics and
/// the drawing. Mirrors proto/tune/ribbon4.py; comments name its constants.
/// The nest generator is UnspoolNest, the size table the `size` field and
/// the presets below, the twist layout UnspoolRibbon.makeTwist.
struct UnspoolTuning {
    var size: UnspoolSizeSpec

    // Geometry (ELL, TW, PIN_L, PIN_R, frame W/H).
    var ell = 9.0
    var tapeWidth = 29.0
    var pinL = SIMD2<Double>(868, 652)
    var pinR = SIMD2<Double>(1052, 652)
    var frameW = 1920.0
    var frameH = 1080.0
    var fps = 60.0

    // Nest generation, v4 bouquet (region, cr_centripetal, nest_route,
    // loop_pts, approx_cover, nest_score, build_nest, respace, unkink).
    var nestTries = 24                       // build_nest tries
    var nMax = 1300                          // N_MAX, longest tape (points)
    var lengthCap = 1.15                     // L_CAP, x nominal L before a route is rejected
    var neckY: ClosedRange<Double> = 10...32 // NECK_Y, necks this far below the pin line
    var neckR = 30.0                         // NECK_R, keyhole turn radius
    var neckSpread = 40.0                    // NECK_SPREAD, beyond the pins in x
    var neckJitter = 18.0
    var fanDeg = 65.0                        // FAN_DEG, loop axes fan +-this from straight down
    var fanJitterDeg = 9.0
    var fanClampExtraDeg = 5.0
    var singleLoopDeg = 20.0                 // one loop: axis within +-this
    var swapChance = 0.3                     // neighbouring axes swapped (loops overlap)
    var droop: ClosedRange<Double> = 0.25...0.55   // DROOP
    var loopBaseDrop = 14.0                  // loop axis starts this far below the neck midpoint
    var loopFracBase = 0.45                  // loop length share: base + span * rank
    var loopFracSpan = 0.55
    var tearChance = 0.6                     // teardrop (else U) template
    var curlRadius: ClosedRange<Double> = 28...46
    var curlOffset = 0.6                     // curl centre past the axis end (x radius)
    var curlPoints = 7
    var fitShrinkIters = 20                  // shrink a loop until it fits the region
    var fitShrinkD = 0.92
    var fitShrinkW = 0.95
    var keyholeTop = 1.2                     // keyhole top 1.2 R above the higher strand
    var keyholeShoulder = 0.6
    var phantom = 90.0                       // leave PIN_L / arrive at PIN_R vertically
    var crPerPx = 0.7                        // spline samples per px
    var nestSmoothPx = 30.0                  // SMOOTH_PX
    var respaceRounds = 5                    // alternate respace / unkink until clean
    var cleanTurn = 0.45
    var kinkTh = 0.35                        // KINK_TH
    var unkinkIters = 120
    var coverStep = 12.0                     // approx_cover cells
    var coverHalf = 12.0
    var scoreOut = 50.0
    var scoreDenseOver = 1500.0
    var scoreDenseDev = 60.0
    var scoreLength = 60.0
    var scoreOverLen = 1.1
    var scoreOverWeight = 1500.0
    var scoreKinkTh = 0.30
    var scoreKink = 800.0
    /// Loop templates in the loop's frame: (s along the axis, w across, - = outbound).
    var loopTear: [(Double, Double)] = [(0.10, -0.20), (0.38, -0.62), (0.68, -0.95), (0.90, -0.80), (1.00, 0.00),
                                        (0.90, 0.80), (0.68, 0.95), (0.38, 0.62), (0.10, 0.20)]
    var loopU: [(Double, Double)] = [(0.10, -0.55), (0.42, -0.85), (0.78, -0.95), (0.96, -0.55), (1.00, 0.00),
                                     (0.96, 0.55), (0.78, 0.95), (0.42, 0.85), (0.10, 0.55)]

    // Twist along the tape (phi): long plateaus with a quick half-twist every
    // 250..450 px, plus a slow wobble; and the depth.
    var phiFace = 0.0                        // PHI_FACE
    var phiGap: ClosedRange<Double> = 250...450   // PHI_GAP
    var phiFlip = 90.0                       // PHI_FLIP
    var phiWobble = 0.35                     // PHI_WOB
    var phiWobbleWavelength: ClosedRange<Double> = 300...700
    var phiFirst: ClosedRange<Double> = 0.3...1.0   // first flip at this x PHI_GAP.lower
    var depthWavelength: ClosedRange<Double> = 500...900

    // Dynamics.
    var gravity = 520.0                      // GRAV
    var kSpring = 380.0                      // K_SPRING
    var kRest = 900.0                        // K_REST
    var kRamp = (0.03, 0.16)                 // K_RAMP
    var tauEmit = 0.06                       // TAU_EMIT
    var tauEmitEnd = (-0.24, -0.04)          // TAU_EMIT_END, relative to burstEnd
    var tauFree = 0.35                       // TAU_FREE
    var tauRest = 0.04                       // TAU_REST
    var tauRamp = (1.05, 1.65)               // TAU_RAMP
    var tauWind = 0.06                       // TAU_WIND
    var windEat = 0.6                        // WIND_EAT
    var windTaper = 0.15                     // WIND_TAPER
    var windTaperEase = 0.4                  // the taper eases in over this after the seat
    var windEarly = 0.08                     // wind_count ends this much before windEnd
    var windBisectIters = 14
    var kWind = 600.0                        // K_WIND
    var kb = 0.15                            // KB
    var thMax = 0.5                          // TH_MAX
    var emitVMax = 3500.0                    // EMIT_VMAX
    var emitAim = 0.7                        // EMIT_AIM
    var emitSpeedFactor = 0.5                // speed = rate * ELL * this
    var emitCountExp = 2.2                   // target_count ease-out exponent
    var emitAngleLDeg = 108.0
    var emitAngleRDeg = 72.0
    var emitFanAmp = 0.5
    var emitFanFreqL = 9.0
    var emitFanFreqR = 7.3
    var emitGuard = 8                        // points per side-alternation loop, per substep
    var pinRamp = 3.0                        // PIN_RAMP
    var swayAmp = 2.5                        // SWAY_AMP (px at swayHang below the pins)
    var swayHz = 0.32                        // SWAY_HZ
    var swayRamp = (1.0, 2.0)
    var swayHang = 400.0
    var iterations = 5
    var substepsEarly = 16                   // until substepSwitch, then substeps
    var substepSwitch = 1.8
    var substeps = 8
    var boundsPad = 10.0                     // clip x to [pad, W - pad], y to [pad, H + boundsBottom]
    var boundsBottom = 40.0
    var minLastRest = 0.5

    // Drawing (draw()).
    var minWidth = 2.6
    var depthWidth = 0.18
    var taperPoints = 6.0
    var taperFloor = 0.35
    var phiWobbleAmp = 0.25
    var phiWobbleFreq = 1.3
    // Shadow, two layers (the prototype had one: offset 8+16d, 12+22d, blur
    // 9, alpha 0.365, which read far too weak on the live deck): a tight dark
    // one for tape lying close and a wide soft one further out. Offsets are
    // base + depth * perDepth (frame px, down-right). (SwiftUI's blur also
    // thins a narrow shape's alpha a lot, so these alphas are well above the
    // darkening they give.)
    var shadowNearOffset0 = SIMD2<Double>(6, 10)
    var shadowNearOffsetDepth = SIMD2<Double>(10, 14)
    var shadowNearBlur = 3.0
    var shadowNearAlpha = 0.58
    var shadowFarOffset0 = SIMD2<Double>(14, 22)
    var shadowFarOffsetDepth = SIMD2<Double>(26, 36)
    var shadowFarBlur = 10.0
    var shadowFarAlpha = 0.36
    var glossRGB = SIMD3<Double>(38, 24, 17)
    var matteRGB = SIMD3<Double>(84, 56, 38)
    var edgeRGB = SIMD3<Double>(120, 92, 70)
    /// apparent_width: a ribbon only bends about its width axis, so where its
    /// path curves tightly as seen from the front it shows edge-on. Bend
    /// factor 1 / (1 + (kappa R_REF)^2), kappa = |turn| / segment, smoothed
    /// along the tape (two passes of a CURV_WIN-point box); ceff = cos(phi +
    /// sway) * bend drives width, shade and the thin-edge test, the sign of
    /// cos(phi) still picks the face.
    var rRef = 115.0                               // R_REF (px)
    var curvWin = 9                                // CURV_WIN (points)
    var edgeC = 0.12                               // EDGE_C, |ceff| under this: the lit thin edge
    var lightDir = SIMD2<Double>(-0.55, -0.83)
    var lambertBase = 0.72
    var lambertGain = 0.28
    // Anisotropic sheen. The prototype's 0.85 + 0.35 across lifted both faces
    // up to 1.2x, which made the matte face milky; held near 1 now.
    var acrossBase = 0.78
    var acrossGain = 0.22
    var specMinWidth = 7.0
    var specPower = 6.0
    var specPhase = 0.9
    var specAcrossBase = 0.35
    var specAcrossGain = 0.65
    var specMatte = 0.35
    var specMin = 0.03
    var specBand = SIMD2<Double>(0.20, 0.38)       // across the width
    var specRGB = SIMD3<Double>(255, 226, 190)
    var specAlpha = 230.0 / 255
    /// Colour quantisation: all segments of one shade share one path, and the
    /// stripes one path per strength step (see the draw for why).
    var shadeStep = 0.04
    var specStep = 1.0 / 14
    /// The ribbon fades out over the end of the wind-in (the last straight
    /// span between the pins would otherwise pop out of existence).
    var fadeStart = 8.45
    var fadeEnd = 8.70

    static let small = UnspoolTuning(size: UnspoolSizeSpec(
        length: 800, loops: 2...3, dmax: 125, sideShort: -0.3, wfrac: 0.55...0.85, wmin: 80, wmax: 150,
        curlChance: 0.2, box: (720, 560, 1200, 800), want: (380, 170), cover: 0.24, burstEnd: 0.55))
    static let medium = UnspoolTuning(size: UnspoolSizeSpec(
        length: 3000, loops: 5...6, dmax: 320, sideShort: -0.35, wfrac: 0.45...0.75, wmin: 110, wmax: 250,
        curlChance: 0.3, box: (600, 540, 1320, 1010), want: (650, 380), cover: 0.24, burstEnd: 0.62,
        margin: 36, marginBottom: 26))
    static let large = UnspoolTuning(size: UnspoolSizeSpec(
        length: 9000, loops: 8...12, dmax: 370, sideShort: -0.8, wfrac: 0.4...0.65, wmin: 120, wmax: 300,
        curlChance: 0.3, box: (260, 470, 1660, 1075), want: (1250, 540), cover: 0.24, burstEnd: 0.72,
        margin: 75, marginBottom: 55))
}

enum UnspoolSize: String, CaseIterable {
    case small, medium, large
    var tuning: UnspoolTuning {
        switch self {
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        }
    }
}

// MARK: - Seeded random

/// SplitMix64: small, seeded, deterministic (the same seed gives the same mess;
/// not the same mess as numpy's generator in the prototype for that seed).
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform in [0, 1).
    mutating func unit() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992) }
    mutating func uniform(_ r: ClosedRange<Double>) -> Double { r.lowerBound + (r.upperBound - r.lowerBound) * unit() }
    mutating func uniform(_ lo: Double, _ hi: Double) -> Double { lo + (hi - lo) * unit() }
    /// Integer in the closed range.
    mutating func int(_ r: ClosedRange<Int>) -> Int { r.lowerBound + Int(next() % UInt64(r.upperBound - r.lowerBound + 1)) }
}

@inline(__always) func unspoolSmoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    let u = min(1, max(0, (x - e0) / (e1 - e0)))
    return u * u * (3 - 2 * u)
}

/// A polyline as two coordinate arrays.
struct UnspoolCurve {
    var x: [Double]
    var y: [Double]
    var count: Int { x.count }

    func length() -> Double {
        var s = 0.0
        x.withUnsafeBufferPointer { xs in y.withUnsafeBufferPointer { ys in
            for i in 1..<xs.count { let dx = xs[i] - xs[i - 1], dy = ys[i] - ys[i - 1]; s += sqrt(dx * dx + dy * dy) }
        } }
        return s
    }

    /// Turning angle at each point (0 at the ends), turn_angles().
    func turnAngles() -> [Double] {
        let n = count
        var th = [Double](repeating: 0, count: n)
        guard n > 2 else { return th }
        for i in 1..<(n - 1) {
            let abx = x[i] - x[i - 1], aby = y[i] - y[i - 1], bcx = x[i + 1] - x[i], bcy = y[i + 1] - y[i]
            th[i] = atan2(abx * bcy - aby * bcx, abx * bcx + aby * bcy)
        }
        return th
    }

    /// n points evenly spaced along the curve's length (np.interp on arc length).
    func resampled(_ n: Int) -> UnspoolCurve {
        let m = count
        var s = [Double](repeating: 0, count: m)
        for i in 1..<m { let dx = x[i] - x[i - 1], dy = y[i] - y[i - 1]; s[i] = s[i - 1] + sqrt(dx * dx + dy * dy) }
        let total = s[m - 1]
        var ox = [Double](repeating: 0, count: n), oy = ox
        var j = 0
        for k in 0..<n {
            let tgt = n == 1 ? 0 : total * Double(k) / Double(n - 1)
            while j < m - 2 && s[j + 1] < tgt { j += 1 }
            let seg = s[j + 1] - s[j]
            let f = seg > 0 ? min(1, max(0, (tgt - s[j]) / seg)) : 0
            ox[k] = x[j] + (x[j + 1] - x[j]) * f
            oy[k] = y[j] + (y[j + 1] - y[j]) * f
        }
        return UnspoolCurve(x: ox, y: oy)
    }
}

// MARK: - Nest (the target the mess settles into)

/// Builds the target nest X[0..N-1] (ribbon4.py, v4 "bouquet"): every loop
/// leaves from and returns to the opening between the pins. PIN_L -> loop 1
/// -> neck 1 -> loop 2 -> ... -> loop K -> PIN_R; each loop runs out along an
/// axis fanned from straight down, droops, turns round (teardrop or U, some
/// with a small curl at the tip) and comes back up through a keyhole joint
/// to the next neck. One centripetal Catmull-Rom spline joins it all; it is
/// smoothed, respaced and unkinked; the best of `nestTries` candidates by
/// score wins, and its length decides the tape's point count.
enum UnspoolNest {
    typealias V = SIMD2<Double>

    static func build(_ rng: inout SplitMix64, tu: UnspoolTuning) -> UnspoolCurve {
        var best: [V]?
        var bs = Double.greatestFiniteMagnitude
        var shortestTooLong: [V]?
        let P = tu.size
        for _ in 0..<tu.nestTries {
            let W = route(&rng, tu: tu)
            var c = crCentripetal(W, perPx: tu.crPerPx)
            let sp = length(c) / Double(c.count - 1)
            c = boxSmooth(c, win: Int(tu.nestSmoothPx / sp) | 1)
            if length(c) > Double(tu.nMax - 1) * tu.ell {
                if shortestTooLong == nil || length(c) < length(shortestTooLong!) { shortestTooLong = c }
                continue
            }
            var X = respace(c, ell: tu.ell)
            for _ in 0..<tu.respaceRounds {        // re-spacing can re-cut a kink: alternate until clean
                X = respace(unkink(X, tu: tu), ell: tu.ell)
                if maxAbsTurn(X) < tu.cleanTurn { break }
            }
            X[0] = tu.pinL; X[X.count - 1] = tu.pinR
            var sc = score(X, tu: tu)
            if Double(X.count - 1) * tu.ell > tu.lengthCap * P.length { sc += 1e6 }   // too long: last resort
            if sc < bs { bs = sc; best = X }
        }
        // (The prototype assumes some route fits under N_MAX; if none did, the
        // shortest one is resampled to N_MAX points, a little over ELL apart.)
        var X = best ?? resampleCount(shortestTooLong!, tu.nMax)
        X[0] = tu.pinL; X[X.count - 1] = tu.pinR
        return UnspoolCurve(x: X.map(\.x), y: X.map(\.y))
    }

    // MARK: Route

    static func region(_ tu: UnspoolTuning) -> (x0: Double, y0: Double, x1: Double, y1: Double) {
        let P = tu.size
        return (P.box.x0 + P.margin, P.box.y0 + P.margin, P.box.x1 - P.margin, P.box.y1 - (P.marginBottom ?? P.margin))
    }

    /// One candidate bouquet (nest_route): waypoints including the phantom ends.
    static func route(_ rng: inout SplitMix64, tu: UnspoolTuning) -> [V] {
        let P = tu.size
        let R = region(tu)
        let K = rng.int(P.loops)
        let pinL = tu.pinL, pinR = tu.pinR
        // Necks m_0 = PIN_L .. m_K = PIN_R, spread along and just below the cassette edge.
        var necks: [V] = [pinL]
        if K > 1 {
            for k in 1..<K {
                let x = pinL.x - tu.neckSpread + (pinR.x - pinL.x + 2 * tu.neckSpread) * Double(k) / Double(K)
                    + rng.uniform(-tu.neckJitter, tu.neckJitter)
                necks.append(V(x, pinL.y + rng.uniform(tu.neckY)))
            }
        }
        necks.append(pinR)
        // Loop axis angles fanned left -> right, jittered; a few neighbours swapped.
        var th: [Double]
        if K > 1 {
            th = (0..<K).map { k in
                let base = -tu.fanDeg + 2 * tu.fanDeg * Double(k) / Double(K - 1)
                return (base + rng.uniform(-tu.fanJitterDeg, tu.fanJitterDeg)) * .pi / 180
            }
        } else {
            th = [rng.uniform(-tu.singleLoopDeg, tu.singleLoopDeg) * .pi / 180]
        }
        let lim = (tu.fanDeg + tu.fanClampExtraDeg) * .pi / 180
        th = th.map { min(lim, max(-lim, $0)) }
        if K > 1 { for k in 0..<(K - 1) where rng.unit() < tu.swapChance { th.swapAt(k, k + 1) } }
        // Lengths: clearly different, vertical ones longest (a random rank per loop).
        var rank = Array(0..<K)
        for i in stride(from: K - 1, to: 0, by: -1) { rank.swapAt(i, rng.int(0...i)) }
        let fan = tu.fanDeg * .pi / 180
        var loops: [[V]] = []
        for k in 0..<K {
            let a = necks[k], b = necks[k + 1]
            let base = (a + b) * 0.5 + V(0, tu.loopBaseDrop)
            let tilt = abs(th[k]) / fan
            let frac = tu.loopFracBase + tu.loopFracSpan * (Double(rank[k]) + rng.unit()) / Double(K)
            var D = P.dmax * frac * (1 - P.sideShort * pow(tilt, 1.5))
            var Wd = min(P.wmax, max(P.wmin, rng.uniform(P.wfrac) * D))
            let tear = rng.unit() < tu.tearChance
            let droop = rng.uniform(tu.droop)
            let curlR = rng.unit() < P.curlChance ? rng.uniform(tu.curlRadius) : 0
            // Outbound side faces the previous neck, return side the next one.
            let ac = V(cos(th[k]), -sin(th[k]))
            let flip = ((b - a) * ac).sum() < 0
            var pts: [V] = []
            for _ in 0..<tu.fitShrinkIters {                    // shrink until it fits the region
                pts = loopPoints(base, th[k], D, Wd, tear, droop, curlR, flip, tu: tu)
                let xs = pts.map(\.x), ys = pts.map(\.y)
                if xs.min()! >= R.x0 && xs.max()! <= R.x1 && ys.max()! <= R.y1 && ys.min()! >= R.y0 { break }
                D *= tu.fitShrinkD
                Wd *= tu.fitShrinkW
            }
            loops.append(pts)
        }
        var W: [V] = [pinL + V(0, -tu.phantom), pinL]
        for k in 0..<K {
            W += loops[k]
            if k < K - 1 {
                // Back up to neck k+1 and over into the next loop: a keyhole arc
                // whose top sits 1.2 R above the higher strand and whose
                // shoulders bulge R to each side (never tighter than about R).
                let p0 = loops[k].last!, p1 = loops[k + 1].first!
                let d: Double = p1.x >= p0.x ? 1 : -1
                let cx = 0.5 * (p0.x + p1.x)
                let half = max(tu.neckR, abs(p1.x - p0.x) / 2)
                let top = min(p0.y, p1.y, necks[k + 1].y + tu.neckR) - tu.keyholeTop * tu.neckR
                W += [V(cx - d * half, top + tu.keyholeShoulder * tu.neckR), V(cx, top),
                      V(cx + d * half, top + tu.keyholeShoulder * tu.neckR)]
            }
        }
        W += [pinR, pinR + V(0, -tu.phantom)]
        return W
    }

    /// Waypoints of one loop (loop_pts). base: start of the axis; theta: axis
    /// angle from straight down (+ = toward +x); D: axis length; Wd: full
    /// width; droop: share of theta lost at the tip; curlR: tip curl radius
    /// (0 = none); flip: swap the out and back sides.
    static func loopPoints(_ base: V, _ theta: Double, _ D: Double, _ Wd: Double, _ tear: Bool,
                           _ droop: Double, _ curlR: Double, _ flip: Bool, tu: UnspoolTuning) -> [V] {
        func frame(_ sf: Double) -> (V, V, V) {
            // Integrate the drooping axis: angle(s) = theta (1 - droop s).
            let n = 12
            var x = base.x, y = base.y
            for j in 0..<n {
                let u = (Double(j) + 0.5) / Double(n) * sf
                let a = theta * (1 - droop * u)
                x += sin(a) * D * sf / Double(n)
                y += cos(a) * D * sf / Double(n)
            }
            let a = theta * (1 - droop * sf)
            let ax = V(sin(a), cos(a))
            return (V(x, y), ax, V(ax.y, -ax.x))              // point, axis, across
        }
        let tpl = tear ? tu.loopTear : tu.loopU
        let sgn: Double = flip ? -1 : 1
        var pts: [V] = []
        for (sf, wf) in tpl {
            let (c, ax, ac) = frame(sf)
            if sf >= 1.0 && curlR > 0 {
                // A small curl at the tip: one turn just past the axis end.
                let cc = c + ax * curlR * tu.curlOffset
                let a0 = atan2(-ac.y * sgn, -ac.x * sgn)
                let dir: Double = theta >= 0 ? 1 : -1
                for k in 0..<tu.curlPoints {
                    let ang = a0 + sgn * Double(k) * 2 * .pi / Double(tu.curlPoints - 1) * dir
                    pts.append(cc + curlR * V(cos(ang), sin(ang)))
                }
                continue
            }
            pts.append(c + ac * (wf * sgn * Wd / 2))
        }
        return pts
    }

    /// Centripetal Catmull-Rom (alpha 0.5, Barry-Goldman) through W[1..n-2];
    /// W[0] and W[n-1] are phantoms that set the end tangents.
    static func crCentripetal(_ W: [V], perPx: Double) -> [V] {
        var out: [V] = []
        func dist(_ a: V, _ b: V) -> Double { let d = b - a; return sqrt(d.x * d.x + d.y * d.y) }
        for k in 1..<(W.count - 2) {
            let p0 = W[k - 1], p1 = W[k], p2 = W[k + 1], p3 = W[k + 2]
            let t0 = 0.0
            let t1 = t0 + max(1e-3, dist(p0, p1).squareRoot())
            let t2 = t1 + max(1e-3, dist(p1, p2).squareRoot())
            let t3 = t2 + max(1e-3, dist(p2, p3).squareRoot())
            let n = max(4, Int(dist(p1, p2) * perPx))
            for j in 0..<n {
                let t = t1 + (t2 - t1) * Double(j) / Double(n)
                let a1 = (t1 - t) / (t1 - t0) * p0 + (t - t0) / (t1 - t0) * p1
                let a2 = (t2 - t) / (t2 - t1) * p1 + (t - t1) / (t2 - t1) * p2
                let a3 = (t3 - t) / (t3 - t2) * p2 + (t - t2) / (t3 - t2) * p3
                let b1 = (t2 - t) / (t2 - t0) * a1 + (t - t0) / (t2 - t0) * a2
                let b2 = (t3 - t) / (t3 - t1) * a2 + (t - t1) / (t3 - t1) * a3
                out.append((t2 - t) / (t2 - t1) * b1 + (t - t1) / (t2 - t1) * b2)
            }
        }
        out.append(W[W.count - 2])
        return out
    }

    // MARK: Polyline helpers

    static func length(_ c: [V]) -> Double {
        var s = 0.0
        for i in 1..<c.count { let d = c[i] - c[i - 1]; s += sqrt(d.x * d.x + d.y * d.y) }
        return s
    }

    static func turn(_ X: [V], _ i: Int) -> Double {
        let ab = X[i] - X[i - 1], bc = X[i + 1] - X[i]
        return atan2(ab.x * bc.y - ab.y * bc.x, ab.x * bc.x + ab.y * bc.y)
    }

    static func maxAbsTurn(_ X: [V]) -> Double {
        var m = 0.0
        if X.count > 2 { for i in 1..<(X.count - 1) { m = max(m, abs(turn(X, i))) } }
        return m
    }

    /// box_smooth: two passes of a centred moving average whose half-width
    /// shrinks to 0 at the ends (the ends stay put).
    static func boxSmooth(_ c0: [V], win: Int) -> [V] {
        guard win >= 3 else { return c0 }
        let h = win / 2, n = c0.count
        var c = c0
        var cs = [V](repeating: .zero, count: n + 1)
        for _ in 0..<2 {
            for i in 0..<n { cs[i + 1] = cs[i] + c[i] }
            for i in 0..<n {
                let hw = min(h, min(i, n - 1 - i))
                c[i] = (cs[i + hw + 1] - cs[i - hw]) / Double(2 * hw + 1)
            }
        }
        return c
    }

    /// n points evenly along the polyline's length.
    static func resampleCount(_ c: [V], _ n: Int) -> [V] {
        var s = [Double](repeating: 0, count: c.count)
        for i in 1..<c.count { let d = c[i] - c[i - 1]; s[i] = s[i - 1] + sqrt(d.x * d.x + d.y * d.y) }
        let total = s[c.count - 1]
        var out = [V](repeating: .zero, count: n)
        var j = 0
        for k in 0..<n {
            let tg = n == 1 ? 0 : total * Double(k) / Double(n - 1)
            while j < c.count - 2 && s[j + 1] < tg { j += 1 }
            let seg = s[j + 1] - s[j]
            let f = seg > 0 ? min(1, max(0, (tg - s[j]) / seg)) : 0
            out[k] = c[j] + (c[j + 1] - c[j]) * f
        }
        return out
    }

    /// respace: as many points as makes the spacing closest to ELL.
    static func respace(_ c: [V], ell: Double) -> [V] {
        resampleCount(c, Int((length(c) / ell).rounded()) + 1)
    }

    /// unkink: relax only the points around sharp turns toward their
    /// neighbours' midpoint (all at once, from the previous positions), then
    /// resample evenly to the same count.
    static func unkink(_ X0: [V], tu: UnspoolTuning) -> [V] {
        var X = X0
        let n = X.count
        guard n > 4 else { return X0 }
        var mask = [Bool](repeating: false, count: n)
        for _ in 0..<tu.unkinkIters {
            for i in 0..<n { mask[i] = false }
            var any = false
            for i in 1..<(n - 1) where abs(turn(X, i)) > tu.kinkTh {
                any = true
                for d in -2...2 { mask[min(n - 2, max(1, i + d))] = true }
            }
            if !any { break }
            let S = X
            for i in 1..<(n - 1) where mask[i] { X[i] += 0.5 * (0.5 * (S[i - 1] + S[i + 1]) - S[i]) }
        }
        return resampleCount(X, n)
    }

    // MARK: Score

    /// approx_cover: the share of 12 px cells in the bounding box the tape
    /// covers, the tape taken as 2 half wide (four offset strands).
    static func approxCover(_ X: [V], tu: UnspoolTuning) -> Double {
        let step = tu.coverStep, half = tu.coverHalf
        let n = X.count
        var lo = V(.greatestFiniteMagnitude, .greatestFiniteMagnitude), hi = -lo
        for p in X { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
        lo -= half; hi += half
        let nx = Int((hi.x - lo.x) / step) + 1, ny = Int((hi.y - lo.y) / step) + 1
        var grid = [Bool](repeating: false, count: nx * ny)
        for i in 0..<n {
            var t: V
            if i == 0 { t = X[1] - X[0] } else if i == n - 1 { t = X[n - 1] - X[n - 2] } else { t = (X[i + 1] - X[i - 1]) / 2 }
            t /= sqrt(t.x * t.x + t.y * t.y) + 1e-9
            let nrm = V(-t.y, t.x)
            for o in [-half * 0.8, -half * 0.3, half * 0.3, half * 0.8] {
                let q = X[i] + nrm * o
                let gi = min(nx - 1, max(0, Int(floor((q.x - lo.x) / step))))
                let gj = min(ny - 1, max(0, Int(floor((q.y - lo.y) / step))))
                grid[gj * nx + gi] = true
            }
        }
        return Double(grid.filter { $0 }.count) / Double(grid.count)
    }

    /// nest_score: out of the region, short of the wanted size, cover off its
    /// target (denser is worse), length off nominal (longer is worse), kinks.
    static func score(_ X: [V], tu: UnspoolTuning) -> Double {
        let P = tu.size
        let R = region(tu)
        var lo = V(.greatestFiniteMagnitude, .greatestFiniteMagnitude), hi = -lo
        for p in X { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
        let out = max(0, R.x0 - lo.x) + max(0, hi.x - R.x1) + max(0, R.y0 - lo.y) + max(0, hi.y - R.y1)
        let fill = max(0, P.want.w - (hi.x - lo.x)) + max(0, P.want.h - (hi.y - lo.y))
        let cov = approxCover(X, tu: tu)
        let dense = max(0, cov - P.cover) * tu.scoreDenseOver + abs(cov - P.cover) * tu.scoreDenseDev
        let L = Double(X.count - 1) * tu.ell
        let kink = max(0, maxAbsTurn(X) - tu.scoreKinkTh)
        let over = max(0, L - tu.scoreOverLen * P.length) / P.length * tu.scoreOverWeight
        return out * tu.scoreOut + fill + dense + abs(L - P.length) / P.length * tu.scoreLength + over + kink * tu.scoreKink
    }
}

// MARK: - Ribbon

final class UnspoolRibbon: @unchecked Sendable {
    let tu: UnspoolTuning
    let n: Int
    let span: Int
    private(set) var a: Int
    private(set) var b: Int
    private(set) var t = 0.0
    private var side = 0
    private var pull = 0.0         // fraction of ELL already pulled in at the right pin
    private let fanL: Double, fanR: Double, swayPh: Double
    /// Seconds the nest took to build (for the log).
    private(set) var buildSeconds = 0.0
    // Chain positions (current, previous).
    let px: UnsafeMutablePointer<Double>
    let py: UnsafeMutablePointer<Double>
    private let qx: UnsafeMutablePointer<Double>
    private let qy: UnsafeMutablePointer<Double>
    // The nest X, its turn angles th0, its offset O from the pin line.
    private let nx: UnsafeMutablePointer<Double>
    private let ny: UnsafeMutablePointer<Double>
    private let th0: UnsafeMutablePointer<Double>
    private let ox: UnsafeMutablePointer<Double>
    private let oy: UnsafeMutablePointer<Double>
    // The previous substep's targets (global index), and this substep's
    // targets and turn angles (local index, the active window).
    private let zpx: UnsafeMutablePointer<Double>
    private let zpy: UnsafeMutablePointer<Double>
    private let zx: UnsafeMutablePointer<Double>
    private let zy: UnsafeMutablePointer<Double>
    private let thw: UnsafeMutablePointer<Double>
    private let wbx: UnsafeMutablePointer<Double>     // wind-in scratch: base, offset
    private let wby: UnsafeMutablePointer<Double>
    private let wox: UnsafeMutablePointer<Double>
    private let woy: UnsafeMutablePointer<Double>
    let phi: UnsafeMutablePointer<Double>
    let depth: UnsafeMutablePointer<Double>

    init(tuning tu: UnspoolTuning, seed: UInt64) {
        self.tu = tu
        var rng = SplitMix64(seed: seed)
        // The nest decides the tape length (N = its point count, at most nMax).
        let t0 = Date()
        let X = UnspoolNest.build(&rng, tu: tu)
        buildSeconds = Date().timeIntervalSince(t0)
        let n = X.count
        self.n = n
        func buf() -> UnsafeMutablePointer<Double> {
            let p = UnsafeMutablePointer<Double>.allocate(capacity: n)
            p.initialize(repeating: 0, count: n)
            return p
        }
        px = buf(); py = buf(); qx = buf(); qy = buf()
        nx = buf(); ny = buf(); th0 = buf(); ox = buf(); oy = buf()
        zpx = buf(); zpy = buf(); zx = buf(); zy = buf(); thw = buf()
        wbx = buf(); wby = buf(); wox = buf(); woy = buf()
        phi = buf(); depth = buf()

        let th = X.turnAngles()
        for i in 0..<n {
            nx[i] = X.x[i]; ny[i] = X.y[i]; th0[i] = th[i]
            let u = Double(i) / Double(n - 1)
            ox[i] = X.x[i] - (tu.pinL.x + (tu.pinR.x - tu.pinL.x) * u)
            oy[i] = X.y[i] - (tu.pinL.y + (tu.pinR.y - tu.pinL.y) * u)
            zpx[i] = X.x[i]; zpy[i] = X.y[i]
        }
        Self.makeTwist(&rng, tu: tu, n: n, phi: phi, depth: depth)
        swayPh = rng.uniform(0, 6.28)
        // The straight span between the exits, mid-chain.
        let d = tu.pinR - tu.pinL
        span = Int((sqrt(d.x * d.x + d.y * d.y) / tu.ell).rounded()) + 1
        a = n / 2 - span / 2
        b = a + span
        for i in a..<b {
            let u = Double(i - a) / Double(span - 1)
            px[i] = tu.pinL.x + d.x * u
            py[i] = tu.pinL.y + d.y * u
        }
        for i in 0..<n { qx[i] = px[i]; qy[i] = py[i] }
        fanL = rng.uniform(0, 6.28)
        fanR = rng.uniform(0, 6.28)
    }

    deinit {
        for p in [px, py, qx, qy, nx, ny, th0, ox, oy, zpx, zpy, zx, zy, thw, wbx, wby, wox, woy, phi, depth] {
            p.deallocate()
        }
    }

    /// The twist layout along the tape (phi: long plateaus showing a broad
    /// face, a quick half-twist every phiGap px over phiFlip px, plus a slow
    /// wobble) and the depth (shadow offset, width).
    static func makeTwist(_ rng: inout SplitMix64, tu: UnspoolTuning, n: Int,
                          phi: UnsafeMutablePointer<Double>, depth: UnsafeMutablePointer<Double>) {
        let send = Double(n - 1) * tu.ell
        let start = tu.phiFace + (rng.unit() < 0.5 ? Double.pi : 0)
        for i in 0..<n { phi[i] = start }
        var sk = rng.uniform(tu.phiFirst) * tu.phiGap.lowerBound
        while sk < send {
            for i in 0..<n {
                let u = min(1, max(0, (Double(i) * tu.ell - (sk - tu.phiFlip / 2)) / tu.phiFlip))
                phi[i] += Double.pi * u * u * (3 - 2 * u)
            }
            sk += rng.uniform(tu.phiGap)
        }
        let wl = rng.uniform(tu.phiWobbleWavelength), wo = rng.uniform(0, 6.28)
        for i in 0..<n { phi[i] += tu.phiWobble * sin(2 * .pi * Double(i) * tu.ell / wl + wo) }
        let dwl = rng.uniform(tu.depthWavelength), doff = rng.uniform(0, 6.28)
        for i in 0..<n { depth[i] = 0.5 + 0.5 * sin(2 * .pi * Double(i) * tu.ell / dwl + doff) }
    }

    /// Points currently out (between and including the two exits).
    var count: Int { b - a }

    private func targetCount(_ t: Double) -> Double {
        let u = min(1, max(0, (t - UnspoolTimeline.burst) / (tu.size.burstEnd - UnspoolTimeline.burst)))
        let e = 1 - pow(1 - u, tu.emitCountExp)
        return Double(span) + Double(n - span) * e
    }

    private func windCount(_ t: Double) -> Double {
        let s = UnspoolTimeline.seat
        let u = min(1, max(0, (t - s) / (UnspoolTimeline.windEnd - tu.windEarly - s)))
        let e = 0.35 * (u * u * (3 - 2 * u)) + 0.65 * u      // mostly steady, soft ends
        return Double(n) - Double(n - span) * e
    }

    /// Launch direction: the fan angle blended toward the point's own target.
    private func launchDir(_ ang: Double, _ tx: Double, _ ty: Double) -> SIMD2<Double> {
        var f = SIMD2<Double>(cos(ang), sin(ang))
        let lt = sqrt(tx * tx + ty * ty)
        if lt > 1e-3 { f = f * (1 - tu.emitAim) + SIMD2(tx, ty) / lt * tu.emitAim }
        return f / (sqrt(f.x * f.x + f.y * f.y) + 1e-9)
    }

    /// Targets for the active window (update_targets): before the wind-in the
    /// nest itself; during it, the nest eaten from the left end, its offset
    /// from the pin line tapered in from PIN_L and scaled so the remaining
    /// length fits, material sliding toward PIN_R. Plus a slow sway.
    private func updateTargets() {
        let a = self.a, cnt = b - a
        let sw = tu.swayAmp * sin(2 * .pi * tu.swayHz * t + swayPh) * unspoolSmoothstep(tu.swayRamp.0, tu.swayRamp.1, t)
        let winding = t >= UnspoolTimeline.seat
        if !winding {
            for i in 0..<cnt { zx[i] = nx[a + i]; zy[i] = ny[a + i]; thw[i] = th0[a + i] }
        } else {
            let nf = Double(cnt) - pull
            let u0 = tu.windEat * (1 - nf / Double(n))
            let ease = unspoolSmoothstep(UnspoolTimeline.seat, UnspoolTimeline.seat + tu.windTaperEase, t)
            for i in 0..<cnt {
                let v = min(1, Double(i) / max(1, nf - 1))
                let fi = (u0 + (1 - u0) * v) * Double(n - 1)
                let k0 = min(n - 2, max(0, Int(fi))), f = min(1, max(0, fi - Double(k0)))
                let oxi = ox[k0] + (ox[k0 + 1] - ox[k0]) * f
                let oyi = oy[k0] + (oy[k0 + 1] - oy[k0]) * f
                var tap = min(1, v / tu.windTaper)
                tap = tap * tap * (3 - 2 * tap)
                tap = 1 - (1 - tap) * ease
                wox[i] = oxi * tap; woy[i] = oyi * tap
                wbx[i] = tu.pinL.x + (tu.pinR.x - tu.pinL.x) * v
                wby[i] = tu.pinL.y + (tu.pinR.y - tu.pinL.y) * v
            }
            let want = (nf - 1) * tu.ell
            var lo = 0.0, hi = 1.0
            for _ in 0..<tu.windBisectIters {
                let g = 0.5 * (lo + hi)
                var len = 0.0
                var lx = wbx[0] + wox[0] * g, ly = wby[0] + woy[0] * g
                for i in 1..<cnt {
                    let x = wbx[i] + wox[i] * g, y = wby[i] + woy[i] * g
                    len += sqrt((x - lx) * (x - lx) + (y - ly) * (y - ly))
                    lx = x; ly = y
                }
                if len < want { lo = g } else { hi = g }
            }
            let g = 0.5 * (lo + hi)
            for i in 0..<cnt { zx[i] = wbx[i] + wox[i] * g; zy[i] = wby[i] + woy[i] * g }
        }
        for i in 0..<cnt { zx[i] += sw * max(0, zy[i] - tu.pinL.y) / tu.swayHang }
        if winding {
            thw[0] = 0; thw[cnt - 1] = 0
            if cnt > 2 {
                for i in 1..<(cnt - 1) {
                    let abx = zx[i] - zx[i - 1], aby = zy[i] - zy[i - 1], bcx = zx[i + 1] - zx[i], bcy = zy[i + 1] - zy[i]
                    thw[i] = atan2(abx * bcy - aby * bcx, abx * bcx + aby * bcy)
                }
            }
        }
    }

    private func substep(_ dt: Double) {
        let pinL = tu.pinL, pinR = tu.pinR, ell = tu.ell
        let winding = t >= UnspoolTimeline.seat
        if !winding {
            // Emission at both pins, alternating sides (kept across substeps).
            let want = targetCount(t)
            let rate = (targetCount(t + 1e-3) - want) / 1e-3          // points / s, both sides
            let speed = min(rate * ell * tu.emitSpeedFactor, tu.emitVMax)
            var guardN = 0
            while Double(b - a) < want && guardN < tu.emitGuard {
                guardN += 1
                if side == 0 && a > 0 {
                    a -= 1
                    let i = a
                    let ang = tu.emitAngleLDeg * .pi / 180 + tu.emitFanAmp * sin(fanL + t * tu.emitFanFreqL)
                    let d = launchDir(ang, nx[i + 1] - pinL.x, ny[i + 1] - pinL.y)
                    px[i] = pinL.x; py[i] = pinL.y; qx[i] = pinL.x; qy[i] = pinL.y
                    px[i + 1] = pinL.x + d.x * ell; py[i + 1] = pinL.y + d.y * ell
                    qx[i + 1] = px[i + 1] - d.x * speed * dt; qy[i + 1] = py[i + 1] - d.y * speed * dt
                } else if side == 1 && b < n {
                    b += 1
                    let i = b - 1
                    let ang = tu.emitAngleRDeg * .pi / 180 + tu.emitFanAmp * sin(fanR + t * tu.emitFanFreqR)
                    let d = launchDir(ang, nx[i - 1] - pinR.x, ny[i - 1] - pinR.y)
                    px[i] = pinR.x; py[i] = pinR.y; qx[i] = pinR.x; qy[i] = pinR.y
                    px[i - 1] = pinR.x + d.x * ell; py[i - 1] = pinR.y + d.y * ell
                    qx[i - 1] = px[i - 1] - d.x * speed * dt; qy[i - 1] = py[i - 1] - d.y * speed * dt
                } else if a == 0 && b == n {
                    break
                }
                side ^= 1
            }
        } else {
            // Wind in through the right pin.
            let want = windCount(t)
            let out = Double(b - a) - pull
            if out > want {
                pull += out - want
                while pull >= 1 && b - a > span {
                    pull -= 1
                    b -= 1
                }
                if b - a <= span { pull = 0 }
            }
        }
        let a = self.a, b = self.b, cnt = b - a
        updateTargets()
        // Spring and damping schedules.
        let k: Double, tau: Double
        if winding {
            k = tu.kWind
            tau = tu.tauWind
        } else {
            let e = unspoolSmoothstep(tu.tauRamp.0, tu.tauRamp.1, t)
            k = (tu.kSpring + (tu.kRest - tu.kSpring) * e) * unspoolSmoothstep(tu.kRamp.0, tu.kRamp.1, t)
            let e0 = unspoolSmoothstep(tu.size.burstEnd + tu.tauEmitEnd.0, tu.size.burstEnd + tu.tauEmitEnd.1, t)
            tau = tu.tauEmit * pow(tu.tauFree / tu.tauEmit, e0) * pow(tu.tauRest / tu.tauFree, e)
        }
        let damp = exp(-dt / tau)
        let allOut = (a == 0 && b == n) || winding
        // Integrate the free points: damping relative to the target's own
        // velocity, gravity, and the spring toward the target (its weight
        // ramps up away from an active end).
        let g = tu.gravity * dt * dt, dt2 = dt * dt
        if cnt > 2 {
            for li in 1..<(cnt - 1) {
                let gi = a + li
                let w = allOut ? 1 : min(1, Double(min(li, cnt - 1 - li)) / tu.pinRamp)
                let vzx = zx[li] - zpx[gi], vzy = zy[li] - zpy[gi]
                let vx = vzx + ((px[gi] - qx[gi]) - vzx) * damp
                let vy = vzy + ((py[gi] - qy[gi]) - vzy) * damp
                let ax = (zx[li] - px[gi]) * k * w, ay = (zy[li] - py[gi]) * k * w
                qx[gi] = px[gi]; qy[gi] = py[gi]
                px[gi] += vx + ax * dt2
                py[gi] += vy + ay * dt2 + g
            }
        }
        let lastRest = max(tu.minLastRest, ell * (1 - pull))
        let kb = tu.kb, thMax = tu.thMax
        for _ in 0..<tu.iterations {
            // Bending toward the target turn: B moves toward the point that
            // makes the turn A-B-C equal th (the sagitta off the AC midpoint),
            // A and C give way; three colours so no two updates in a sweep
            // touch the same point.
            for par in 0..<3 {
                var li = 1 + par
                while li < cnt - 1 {
                    let gi = a + li
                    let ax = px[gi - 1], ay = py[gi - 1], bx = px[gi], by = py[gi], cx = px[gi + 1], cy = py[gi + 1]
                    let th = min(thMax, max(-thMax, thw[li]))
                    let ddx = cx - ax, ddy = cy - ay
                    let ld = sqrt(ddx * ddx + ddy * ddy) + 1e-6
                    let nxv = -ddy / ld, nyv = ddx / ld
                    let h = ell * sin(th * 0.5)
                    let bsx = (ax + cx) * 0.5 - nxv * h, bsy = (ay + cy) * 0.5 - nyv * h
                    let dbx = (bsx - bx) * kb, dby = (bsy - by) * kb
                    px[gi] += dbx * (2.0 / 3.0); py[gi] += dby * (2.0 / 3.0)
                    px[gi - 1] -= dbx * (1.0 / 3.0); py[gi - 1] -= dby * (1.0 / 3.0)
                    px[gi + 1] -= dbx * (1.0 / 3.0); py[gi + 1] -= dby * (1.0 / 3.0)
                    li += 3
                }
            }
            px[a] = pinL.x; py[a] = pinL.y
            px[b - 1] = pinR.x; py[b - 1] = pinR.y
            // Distance (two colours); the segment into the right pin is short
            // by what has already been pulled in.
            for par in 0..<2 {
                var gi = a + par
                while gi < b - 1 {
                    let dx = px[gi + 1] - px[gi], dy = py[gi + 1] - py[gi]
                    let L = sqrt(dx * dx + dy * dy) + 1e-6
                    let rest = gi == b - 2 ? lastRest : ell
                    let f = (L - rest) / L * 0.5
                    px[gi] += dx * f; py[gi] += dy * f
                    px[gi + 1] -= dx * f; py[gi + 1] -= dy * f
                    gi += 2
                }
            }
            px[a] = pinL.x; py[a] = pinL.y
            px[b - 1] = pinR.x; py[b - 1] = pinR.y
        }
        for li in 0..<cnt { zpx[a + li] = zx[li]; zpy[a + li] = zy[li] }
        // Safety bounds (frame).
        let x0 = tu.boundsPad, x1 = tu.frameW - tu.boundsPad, y0 = tu.boundsPad, y1 = tu.frameH + tu.boundsBottom
        for i in a..<b {
            px[i] = min(x1, max(x0, px[i]))
            py[i] = min(y1, max(y0, py[i]))
        }
        t += dt
    }

    /// One fixed simulation frame (1 / fps), split into substeps.
    func advanceFrame() {
        let dtf = 1 / tu.fps
        let ns = t < tu.substepSwitch ? tu.substepsEarly : tu.substeps
        for _ in 0..<ns { substep(dtf / Double(ns)) }
    }
}

// MARK: - One gag

/// A running gag. It starts at the knock (the door pops at once); the ribbon
/// (the nest build is the costly part) is built off the main thread, brought
/// up to the gag's current time there, and only then handed over, so the
/// main thread never waits for it.
final class MixtapeUnspool: @unchecked Sendable {
    let size: UnspoolSize
    let seed: UInt64
    /// Freeze at this many seconds in (debug stills); the gag never ends.
    let holdAt: Double?
    /// false: door, freeze and hub turning only (debug.mixtapeRibbon NO).
    let drawsOverlay: Bool
    let start: Date
    private let lock = NSLock()
    private var built: UnspoolRibbon?

    init(size: UnspoolSize, seed: UInt64, holdAt: Double?, drawsOverlay: Bool, start: Date = Date()) {
        self.size = size
        self.seed = seed
        self.holdAt = holdAt
        self.drawsOverlay = drawsOverlay
        self.start = start
    }

    /// The ribbon, once built and caught up (nil before, or with no overlay).
    var ribbon: UnspoolRibbon? { lock.lock(); defer { lock.unlock() }; return built }

    /// Off the main thread: build the nest, fast-forward to the gag's current
    /// time (or the hold time), hand over. Returns (build s, caught-up gag t).
    func buildRibbon(prebuilt: UnspoolRibbon? = nil) -> (build: Double, readyAt: Double) {
        let r = prebuilt ?? UnspoolRibbon(tuning: size.tuning, seed: seed)
        let half = 0.5 / r.tu.fps
        while true {
            let target = min(time(Date()), UnspoolTimeline.end)
            if r.t + half >= target { break }
            r.advanceFrame()
        }
        lock.lock(); built = r; lock.unlock()
        return (r.buildSeconds, r.t)
    }

    /// Hands over a ribbon built ahead of the knock (at t = 0; the draws
    /// catch it up a few frames at a time).
    func adopt(_ r: UnspoolRibbon) { lock.lock(); built = r; lock.unlock() }

    /// Seconds into the gag.
    func time(_ now: Date) -> Double { holdAt ?? now.timeIntervalSince(start) }

    private var lastDraw: Date?
    private(set) var frames = 0
    private(set) var maxGap = 0.0
    private(set) var longGaps = 0
    private(set) var stepSeconds = 0.0
    /// Frames drawn in each second of the gag.
    private(set) var perSecond = [Int](repeating: 0, count: 11)

    /// Brings the ribbon up to time t in fixed frames (at most 4 per draw, so
    /// a hitch slows the mess down instead of stalling the UI).
    func step(to t: Double) {
        // Frame pacing, for the log when the gag ends (draws of the deck, not
        // of a recording).
        let now = Date()
        if let l = lastDraw {
            let g = now.timeIntervalSince(l)
            frames += 1; maxGap = max(maxGap, g); if g > 0.05 { longGaps += 1 }
            let sec = Int(now.timeIntervalSince(start))
            if sec >= 0 && sec < perSecond.count { perSecond[sec] += 1 }
        }
        lastDraw = now
        guard holdAt == nil, let r = ribbon else { return }
        var k = 0
        let t0 = CFAbsoluteTimeGetCurrent()
        while r.t + 0.5 / r.tu.fps < min(t, UnspoolTimeline.end) && k < 4 {
            r.advanceFrame()
            k += 1
        }
        stepSeconds += CFAbsoluteTimeGetCurrent() - t0
    }

    /// The right hub's extra turn from the pencil, degrees clockwise.
    static func hubSpinDegrees(_ t: Double) -> Double { UnspoolTimeline.spin(t) * 180 / .pi }
}

// MARK: - Drawing: ribbon

/// 1920-frame px -> view points.
struct UnspoolMap {
    let F: MixFrame
    let s: Double
    init(_ F: MixFrame, frameW: Double = 1920) { self.F = F; s = Double(F.W) / frameW }
    @inline(__always) func pt(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: Double(F.frameRect.minX) + x * s, y: Double(F.frameRect.minY) + y * s)
    }
}

struct UnspoolRibbonCanvas: View {
    let ribbon: UnspoolRibbon
    let t: Double
    let F: MixFrame

    // The shadow is its own Canvas blurred by SwiftUI: a GraphicsContext
    // blur filter drew nothing at all in the tvOS simulator. Every Canvas is
    // sized to the tape's bounding box (plus the widest shadow and its
    // blur), not the screen: full-screen blurred canvases held the deck to
    // about 35 fps in the simulator.
    var body: some View {
        let map = UnspoolMap(F, frameW: ribbon.tu.frameW)
        let tu = ribbon.tu
        let fade = 1 - unspoolSmoothstep(tu.fadeStart, tu.fadeEnd, t)
        let box = Self.bounds(ribbon, map: map)
        ZStack(alignment: .topLeading) {
            UnspoolBoxCanvas(rect: box) { ctx in Self.draw(&ctx, ribbon, t: t, map: map, shadow: 2) }
                .blur(radius: tu.shadowFarBlur * map.s)
                .opacity(tu.shadowFarAlpha * fade)
            UnspoolBoxCanvas(rect: box) { ctx in Self.draw(&ctx, ribbon, t: t, map: map, shadow: 1) }
                .blur(radius: tu.shadowNearBlur * map.s)
                .opacity(tu.shadowNearAlpha * fade)
            UnspoolBoxCanvas(rect: box) { ctx in Self.draw(&ctx, ribbon, t: t, map: map, shadow: 0) }
                .opacity(fade)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// The tape's bounding box in view points, padded for its width, the far
    /// shadow's offset and the blur.
    static func bounds(_ r: UnspoolRibbon, map: UnspoolMap) -> CGRect {
        let tu = r.tu
        var x0 = Double.greatestFiniteMagnitude, y0 = x0, x1 = -x0, y1 = -x0
        for i in r.a..<r.b {
            x0 = min(x0, r.px[i]); x1 = max(x1, r.px[i]); y0 = min(y0, r.py[i]); y1 = max(y1, r.py[i])
        }
        let w = tu.tapeWidth * (1 + tu.depthWidth)
        let o = tu.shadowFarOffset0 + tu.shadowFarOffsetDepth
        let blur = 3 * tu.shadowFarBlur
        let p0 = map.pt(x0 - w - blur, y0 - w - blur), p1 = map.pt(x1 + w + o.x + blur, y1 + w + o.y + blur)
        return CGRect(x: p0.x, y: p0.y, width: max(1, p1.x - p0.x), height: max(1, p1.y - p0.y)).integral
    }

    static func draw(_ ctx: inout GraphicsContext, _ r: UnspoolRibbon, t: Double, map: UnspoolMap, shadow layer: Int) {
        let tu = r.tu
        let a = r.a, n = r.count
        guard n >= 2, t < tu.fadeEnd else { return }
        let px = r.px + a, py = r.py + a, phiB = r.phi + a, depthB = r.depth + a
        // Per point: tangent (np.gradient), normal, width, edge points.
        var lx = [Double](repeating: 0, count: n), ly = lx, rx = lx, ry = lx
        var tx = lx, ty = lx, cosp = lx, phis = lx, ws = lx, ceff = lx
        let wob = tu.phiWobbleAmp * sin(t * tu.phiWobbleFreq)
        // Curvature of the live chain, smoothed (apparent_width).
        var kap = [Double](repeating: 0, count: n)
        if n >= 3 {
            for i in 1..<(n - 1) {
                let abx = px[i] - px[i - 1], aby = py[i] - py[i - 1], bcx = px[i + 1] - px[i], bcy = py[i + 1] - py[i]
                let ang = atan2(abx * bcy - aby * bcx, abx * bcx + aby * bcy)
                let seg = 0.5 * (sqrt(abx * abx + aby * aby) + sqrt(bcx * bcx + bcy * bcy)) + 1e-6
                kap[i] = abs(ang) / seg
            }
            kap[0] = kap[1]; kap[n - 1] = kap[n - 2]
            var cs = [Double](repeating: 0, count: n + 1)
            let h = tu.curvWin / 2
            for _ in 0..<2 {
                for i in 0..<n { cs[i + 1] = cs[i] + kap[i] }
                for i in 0..<n {
                    let hw = min(h, min(i, n - 1 - i))
                    kap[i] = (cs[i + hw + 1] - cs[i - hw]) / Double(2 * hw + 1)
                }
            }
        }
        for i in 0..<n {
            var gx: Double, gy: Double
            if i == 0 { gx = px[1] - px[0]; gy = py[1] - py[0] }
            else if i == n - 1 { gx = px[i] - px[i - 1]; gy = py[i] - py[i - 1] }
            else { gx = (px[i + 1] - px[i - 1]) / 2; gy = (py[i + 1] - py[i - 1]) / 2 }
            let gl = sqrt(gx * gx + gy * gy) + 1e-6
            gx /= gl; gy /= gl
            tx[i] = gx; ty[i] = gy
            let ph = phiB[i] + wob
            phis[i] = ph
            let c = cos(ph)
            cosp[i] = c
            let kr = kap[i] * tu.rRef
            let ce = c / (1 + kr * kr)
            ceff[i] = ce
            var w = max(tu.minWidth, tu.tapeWidth * abs(ce)) * (1 + tu.depthWidth * depthB[i])
            let ramp = min(1, Double(min(i, n - 1 - i)) / tu.taperPoints)
            w *= tu.taperFloor + (1 - tu.taperFloor) * ramp
            ws[i] = w
            let nx = -gy, ny = gx
            lx[i] = px[i] + nx * w / 2; ly[i] = py[i] + ny * w / 2
            rx[i] = px[i] - nx * w / 2; ry[i] = py[i] - ny * w / 2
        }

        func quad(_ path: inout Path, _ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) {
            // Always the same winding, so merged quads never cancel (nonzero fill).
            let area = (p1.x - p0.x) * (p2.y - p0.y) - (p2.x - p0.x) * (p1.y - p0.y)
                     + (p2.x - p0.x) * (p3.y - p0.y) - (p3.x - p0.x) * (p2.y - p0.y)
            path.move(to: p0)
            if area >= 0 { path.addLine(to: p1); path.addLine(to: p2); path.addLine(to: p3) }
            else { path.addLine(to: p3); path.addLine(to: p2); path.addLine(to: p1) }
            path.closeSubpath()
        }

        // 1. Shadow (layer 1 near, 2 far): the whole ribbon offset by its
        //    depth, one path (the view blurs it and sets its opacity).
        if layer > 0 {
        let base = layer == 1 ? tu.shadowNearOffset0 : tu.shadowFarOffset0
        let per = layer == 1 ? tu.shadowNearOffsetDepth : tu.shadowFarOffsetDepth
        var shadow = Path()
        for i in 0..<(n - 1) {
            let o0 = base + per * depthB[i]
            let o1 = base + per * depthB[i + 1]
            quad(&shadow, map.pt(lx[i] + o0.x, ly[i] + o0.y), map.pt(lx[i + 1] + o1.x, ly[i + 1] + o1.y),
                 map.pt(rx[i + 1] + o1.x, ry[i + 1] + o1.y), map.pt(rx[i] + o0.x, ry[i] + o0.y))
        }
        ctx.fill(shadow, with: .color(.black))
        return
        }

        // 2. The ribbon. Every fill is a separate path for the renderer, and
        //    the renderer, not this code, was the cost: about 240 fills a
        //    frame (one per colour run, one gradient per stripe segment) held
        //    a large mess to 15-20 fps in the simulator, while the closure
        //    itself took well under a millisecond. So all segments of one
        //    (quantised) colour go into one path, and the stripes into one
        //    path per (quantised) strength, about 30 fills a frame. Each
        //    segment's quad reaches a quarter of the way into the next one,
        //    so a colour boundary lies on tape, never on the deck. The cost:
        //    where the tape crosses itself, which strand is on top follows the
        //    colour order, not the chain order, and a stripe can show across
        //    the strand above it.
        let ldx = tu.lightDir.x, ldy = tu.lightDir.y
        func across(_ i: Int) -> Double { abs(tx[i] * ldy + ty[i] * -ldx) }
        var spec = [Double](repeating: 0, count: n)
        for i in 0..<n where ws[i] > tu.specMinWidth {
            var v = pow(max(0, cos(phis[i] * 2 - tu.specPhase)), tu.specPower)
                * (tu.specAcrossBase + tu.specAcrossGain * across(i))
            if cosp[i] <= 0 { v *= tu.specMatte }
            spec[i] = v
        }
        // Point along the tape between i and i+1 (f in 0...1), on the left,
        // right or a fraction across.
        func edge(_ i: Int, _ f: Double, _ u: Double) -> CGPoint {
            let j = min(n - 1, i + 1)
            let l0x = lx[i] + (lx[j] - lx[i]) * f, l0y = ly[i] + (ly[j] - ly[i]) * f
            let r0x = rx[i] + (rx[j] - rx[i]) * f, r0y = ry[i] + (ry[j] - ry[i]) * f
            return map.pt(l0x + (r0x - l0x) * u, l0y + (r0y - l0y) * u)
        }
        var bodies: [Int: Path] = [:]
        var colours: [Int: Color] = [:]
        for i in 0..<(n - 1) {
            let c = ceff[i]                      // twist x bend: how much of the face shows
            let gloss = cosp[i] > 0              // the face is still picked by the twist alone
            let key: Int
            if abs(c) < tu.edgeC {
                key = -1
                if colours[key] == nil {
                    colours[key] = Color(red: tu.edgeRGB.x / 255, green: tu.edgeRGB.y / 255, blue: tu.edgeRGB.z / 255)
                }
            } else {
                let lam = tu.lambertBase + tu.lambertGain * abs(c)
                let f = lam * (tu.acrossBase + tu.acrossGain * across(i))
                let q = Int((f / tu.shadeStep).rounded())
                key = (gloss ? 0 : 1000) + q
                if colours[key] == nil {
                    let rgb = (gloss ? tu.glossRGB : tu.matteRGB) * (Double(q) * tu.shadeStep)
                    colours[key] = Color(red: min(255, rgb.x) / 255, green: min(255, rgb.y) / 255, blue: min(255, rgb.z) / 255)
                }
            }
            // To i+1, plus a quarter of the next segment (not past the end).
            let (j, fe) = i + 1 < n - 1 ? (i + 1, 0.25) : (i, 1.0)
            var p = bodies[key] ?? Path()
            quad(&p, edge(i, 0, 0), edge(j, fe, 0), edge(j, fe, 1), edge(i, 0, 1))
            bodies[key] = p
        }
        // Edge colour first (under the faces), then the faces.
        for k in bodies.keys.sorted() { ctx.fill(bodies[k]!, with: .color(colours[k]!)) }
        // Stripes: each segment split in two halves, each with its strength
        // interpolated and quantised, merged by strength.
        let specColor = Color(red: tu.specRGB.x / 255, green: tu.specRGB.y / 255, blue: tu.specRGB.z / 255)
        var stripes: [Int: Path] = [:]
        let u0 = tu.specBand.x, u1 = tu.specBand.y
        for i in 0..<(n - 1) where spec[i] > tu.specMin || spec[i + 1] > tu.specMin {
            for h in 0..<2 {
                let f0 = Double(h) * 0.5, f1 = f0 + 0.5
                let v = spec[i] + (spec[i + 1] - spec[i]) * (f0 + 0.25)
                let lv = Int((min(1, v * tu.specAlpha) / tu.specStep).rounded())
                guard lv > 0 else { continue }
                var p = stripes[lv] ?? Path()
                quad(&p, edge(i, f0, u0), edge(i, f1, u0), edge(i, f1, u1), edge(i, f0, u1))
                stripes[lv] = p
            }
        }
        for (lv, p) in stripes { ctx.fill(p, with: .color(specColor.opacity(min(1, Double(lv) * tu.specStep)))) }
        UnspoolRibbonCanvas.fills += bodies.count + stripes.count
    }

    /// Fills issued (for the end-of-gag log).
    nonisolated(unsafe) static var fills = 0
}

/// A Canvas covering only `rect` (view points), drawing in view coordinates.
struct UnspoolBoxCanvas: View {
    let rect: CGRect
    let draw: (inout GraphicsContext) -> Void
    /// Seconds spent in the gag's Canvas closures (for the end-of-gag log).
    nonisolated(unsafe) static var drawSeconds = 0.0
    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, _ in
            let t0 = CFAbsoluteTimeGetCurrent()
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            draw(&ctx)
            UnspoolBoxCanvas.drawSeconds += CFAbsoluteTimeGetCurrent() - t0
        }
        .frame(width: rect.width, height: rect.height)
        .offset(x: rect.minX, y: rect.minY)
    }
}

// MARK: - Drawing: pencil

/// The pencil's look (frame px at 1920 wide, measured from the tip).
enum UnspoolPencilLook {
    static let angleDeg = 44.0          // below horizontal, toward the lower right
    static let length = 760.0           // on screen (it tilts toward the viewer)
    static let widthTip = 54.0          // body width near the tip
    static let widthEnd = 80.0          // at the eraser (perspective)
    static let tiltDeg = 40.0           // axis tilt toward the viewer (shading, end cap)
    static let graphite = 20.0          // graphite tip length
    static let graphiteR = 5.5          // its radius where the wood starts
    static let paint = 104.0            // where the paint's corners start
    static let scallop = 13.0           // facet middles reach this much nearer the tip
    static let ferrule = 682.0          // metal ferrule from here...
    static let eraser = 724.0           // ...to here, then the eraser to `length`
    static let letterFrom = 300.0       // foil lettering along facet 0
    static let yellow = SIMD3<Double>(0.98, 0.76, 0.10)
    /// Facet colour runs from ochre (turned away) to lit yellow by its light.
    static let ochre = SIMD3<Double>(0.46, 0.27, 0.02)
    static let yellowLit = SIMD3<Double>(1.0, 0.84, 0.20)
    static let facetGamma = 1.25
    /// Thin lacquer highlight along the most lit facet (fraction across it).
    static let lacquerAt = 0.22
    static let lacquerWidth = 2.2
    static let lacquerAlpha = 0.8
    /// Darkening toward the far underside edge (down-left), over this fraction of the width.
    static let undersideAlpha = 0.38
    static let undersideReach = 0.38
    /// Wood grain lines on the cone (they turn with the pencil).
    static let grainLines = 11
    static let grainRGB = SIMD3<Double>(0.42, 0.26, 0.11)
    static let grainAlpha = 0.30
    /// Dark contact where the tip enters the hub (frame px radius, alpha).
    static let contactRadius = 13.0
    static let contactAlpha = 0.75
    static let wood = SIMD3<Double>(0.90, 0.70, 0.47)
    static let foil = SIMD3<Double>(0.04, 0.27, 0.13)
    static let pink = SIMD3<Double>(0.93, 0.52, 0.53)
    static let metal = SIMD3<Double>(0.80, 0.80, 0.78)
    /// Light from the upper left, toward the viewer (screen x, y down, z out).
    static let light = SIMD3<Double>(-0.62, -0.48, 0.62)
    /// Shadow on the deck: offset and blur at the tip and the eraser. Mostly
    /// downward (a touch right): an offset along the pencil's own axis hides
    /// under it, so the shadow falls out on its lower-left side and reads.
    static let shadowOffTip = SIMD2<Double>(2, 6)
    static let shadowOffEnd = SIMD2<Double>(20, 140)
    static let shadowSpread = 0.7       // half-width grows to (1 + this) at the eraser
    static let shadowBlurs: [Double] = [2, 6, 13]
    static let shadowAlphas: [Double] = [0.9, 0.74, 0.6]
}

struct UnspoolPencilCanvas: View {
    let pose: UnspoolTimeline.PencilPose
    /// The right hub centre, view points.
    let hub: CGPoint
    let F: MixFrame

    // Shadow in three pieces, each its own blurred Canvas (tight at the tip,
    // soft at the eraser end); see UnspoolRibbonCanvas on why not a filter,
    // and why each Canvas covers only the pencil's box.
    var body: some View {
        let s = Double(F.W) / 1920
        let box = bounds(s: s)
        ZStack(alignment: .topLeading) {
            ForEach(0..<UnspoolPencilLook.shadowBlurs.count, id: \.self) { j in
                UnspoolBoxCanvas(rect: box) { ctx in Self.draw(&ctx, pose: pose, hub: hub, s: s, shadowPiece: j) }
                    .blur(radius: UnspoolPencilLook.shadowBlurs[j] * s)
                    .opacity(UnspoolPencilLook.shadowAlphas[j])
            }
            UnspoolBoxCanvas(rect: box) { ctx in Self.draw(&ctx, pose: pose, hub: hub, s: s, shadowPiece: nil) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// The pencil (tip to eraser, wobble, widest part) and its shadow, padded
    /// for the blur, in view points.
    private func bounds(s: Double) -> CGRect {
        typealias L = UnspoolPencilLook
        let a0 = L.angleDeg * .pi / 180
        let d0 = SIMD2<Double>(cos(a0), sin(a0))
        let tip = d0 * (pose.slide - 20), end = d0 * (pose.slide + L.length)
        let pad = L.widthEnd + UnspoolTimeline.wobbleRadius + abs(pose.jolt) + 3 * (L.shadowBlurs.max() ?? 0)
        let x0 = min(tip.x, end.x) - pad, y0 = min(tip.y, end.y) - pad
        let x1 = max(tip.x, end.x) + pad + L.shadowOffEnd.x, y1 = max(tip.y, end.y) + pad + L.shadowOffEnd.y
        return CGRect(x: Double(hub.x) + x0 * s, y: Double(hub.y) + y0 * s,
                      width: (x1 - x0) * s, height: (y1 - y0) * s).integral
    }

    static func draw(_ ctx: inout GraphicsContext, pose: UnspoolTimeline.PencilPose, hub: CGPoint, s: Double,
                     shadowPiece: Int?) {
        typealias L = UnspoolPencilLook
        let a0 = L.angleDeg * .pi / 180
        let d0 = SIMD2<Double>(cos(a0), sin(a0))
        let p0 = SIMD2<Double>(-d0.y, d0.x)
        // Tip on the hub (back along the axis by the slide); the eraser end
        // circles once per turn (the twirl wobble) and jolts on the clunk.
        let T = d0 * pose.slide
        let wob = L.length > 0 ? UnspoolTimeline.wobbleRadius * pose.wobble : 0
        let E = T + d0 * L.length + SIMD2(cos(pose.spin), sin(pose.spin)) * wob + p0 * pose.jolt
        var d = E - T
        let len = sqrt(d.x * d.x + d.y * d.y)
        d /= len
        let m = SIMD2<Double>(d.y, -d.x)                      // across, up-right
        let k = len / L.length                                // stretch of the zones
        func P(_ u: Double, _ lat: Double) -> CGPoint {
            let v = T + d * u + m * lat
            return CGPoint(x: Double(hub.x) + v.x * s, y: Double(hub.y) + v.y * s)
        }
        func R(_ u: Double) -> Double { (L.widthTip + (L.widthEnd - L.widthTip) * u / len) / 2 }
        let beta = L.tiltDeg * .pi / 180
        let lightV = simd_normalize(L.light)
        // The surface normal facing the viewer, and the across direction, in 3D.
        let N0 = SIMD3<Double>(-sin(beta) * d.x, -sin(beta) * d.y, cos(beta))
        let M3 = SIMD3<Double>(m.x, m.y, 0)
        func lambert(_ mu: Double) -> Double { max(0, simd_dot(N0 * cos(mu) + M3 * sin(mu), lightV)) }
        func col(_ c: SIMD3<Double>, _ f: Double, alpha: Double = 1) -> Color {
            Color(red: min(1, c.x * f), green: min(1, c.y * f), blue: min(1, c.z * f)).opacity(alpha)
        }
        let uG = L.graphite * k, uP = L.paint * k, uF = L.ferrule * k, uE = L.eraser * k

        // Shadow: tight at the tip, wider and further down-right at the eraser.
        let segs: [(Double, Double)] = [(0, 0.36), (0.33, 0.70), (0.66, 1.0)]
        if let j = shadowPiece {
            let sg = segs[j]
            var path = Path()
            let steps = 6
            var top: [CGPoint] = [], bot: [CGPoint] = []
            for q in 0...steps {
                let f = sg.0 + (sg.1 - sg.0) * Double(q) / Double(steps)
                let u = f * len
                let off = L.shadowOffTip + (L.shadowOffEnd - L.shadowOffTip) * f
                let r = u < uG ? L.graphiteR * u / max(1, uG)
                    : u < uP ? L.graphiteR + (R(uP) - L.graphiteR) * (u - uG) / max(1, uP - uG) : R(u)
                let c = T + d * u + off
                let rr = r * (1 + L.shadowSpread * f)
                let tp = c + m * rr, bp = c - m * rr
                top.append(CGPoint(x: Double(hub.x) + tp.x * s, y: Double(hub.y) + tp.y * s))
                bot.append(CGPoint(x: Double(hub.x) + bp.x * s, y: Double(hub.y) + bp.y * s))
            }
            path.addLines(top + bot.reversed())
            path.closeSubpath()
            ctx.fill(path, with: .color(.black))
            return
        }

        // Dark contact where the tip goes into the hub (fades in as it seats).
        let seated = max(0, 1 - pose.slide / 24)
        if seated > 0 {
            let cr = L.contactRadius * s
            let hc = P(0, 0)
            ctx.fill(Path(ellipseIn: CGRect(x: hc.x - cr, y: hc.y - cr, width: 2 * cr, height: 2 * cr)),
                     with: .radialGradient(Gradient(colors: [Color.black.opacity(L.contactAlpha * seated), .clear]),
                                           center: hc, startRadius: 0, endRadius: cr))
        }

        // Graphite tip.
        var gp = Path()
        gp.addLines([P(0, 0), P(uG, -L.graphiteR), P(uG, L.graphiteR)])
        gp.closeSubpath()
        ctx.fill(gp, with: .linearGradient(Gradient(colors: [Color(white: 0.30), Color(white: 0.12)]),
                                           startPoint: P(uG, -L.graphiteR), endPoint: P(uG, L.graphiteR)))

        // Hex body: vertices at spin + k 60 deg; a facet shows when it faces
        // the viewer; its width across is R (sin a_k+1 - sin a_k).
        let spin = pose.spin
        let alphas = (0..<7).map { spin + Double($0) * .pi / 3 }
        let rP = R(uP)
        let lats = alphas.map { sin($0) }
        let minLat = lats.min()! * rP, maxLat = lats.max()! * rP

        // Sharpened wood cone (round), shaded across its width.
        var cone = Path()
        cone.addLines([P(uG, -L.graphiteR), P(uP, minLat), P(uP, maxLat), P(uG, L.graphiteR)])
        cone.closeSubpath()
        ctx.fill(cone, with: .linearGradient(
            Gradient(colors: [col(L.wood, 0.45 + 0.7 * lambert(-1.2)), col(L.wood, 0.45 + 0.7 * lambert(0)),
                              col(L.wood, 0.45 + 0.7 * lambert(1.2))]),
            startPoint: P((uG + uP) / 2, minLat), endPoint: P((uG + uP) / 2, maxLat)))
        // Grain / knife-cut lines from the graphite to the paint, turning
        // with the pencil (only the ones on the side facing the viewer).
        for j in 0..<L.grainLines {
            let a = spin + Double(j) * 2 * .pi / Double(L.grainLines) + 0.37 * Double(j % 3)
            let facing = cos(a)
            guard facing > 0.05 else { continue }
            let v = sin(a)
            var gl = Path()
            gl.move(to: P(uG + 3 * k, v * L.graphiteR * 0.9))
            gl.addLine(to: P(uP - L.scallop * k * 0.6, v * rP * 0.93))
            ctx.stroke(gl, with: .color(col(L.grainRGB, 1, alpha: L.grainAlpha * facing)),
                       lineWidth: (j % 2 == 0 ? 1.3 : 0.8) * s)
        }

        // Facets.
        for f in 0..<6 {
            let mu = alphas[f] + .pi / 6
            guard cos(mu) > 0.0 else { continue }
            let s0 = lats[f], s1 = lats[f + 1]
            let lam = lambert(mu)
            let tl = pow(min(1, lam), L.facetGamma)
            let fc = L.ochre + (L.yellowLit - L.ochre) * tl
            var path = Path()
            // Paint edge against the wood: corners at uP, the facet middle
            // nearer the tip (the cone cuts a hex prism in a curve).
            var edge: [CGPoint] = []
            for q in 0...6 {
                let v = Double(q) / 6
                let u = uP - L.scallop * k * (1 - (2 * v - 1) * (2 * v - 1))
                edge.append(P(u, R(u) * (s0 + (s1 - s0) * v)))
            }
            path.addLines(edge + [P(uF, R(uF) * s1), P(uF, R(uF) * s0)])
            path.closeSubpath()
            ctx.fill(path, with: .color(col(fc, 1)))
            // A soft sheen and a thin bright lacquer line on the lit facets.
            if lam > 0.6 {
                let g = min(1, (lam - 0.6) / 0.35)
                var sh = Path()
                let a = s0 + (s1 - s0) * 0.25, b = s0 + (s1 - s0) * 0.6
                sh.addLines([P(uP + 20 * k, R(uP + 20 * k) * a), P(uF - 8 * k, R(uF) * a),
                             P(uF - 8 * k, R(uF) * b), P(uP + 20 * k, R(uP + 20 * k) * b)])
                sh.closeSubpath()
                ctx.fill(sh, with: .color(Color(red: 1, green: 0.97, blue: 0.85).opacity(0.16 * g)))
                let v = s0 + (s1 - s0) * L.lacquerAt
                var lq = Path()
                lq.move(to: P(uP + 14 * k, R(uP + 14 * k) * v)); lq.addLine(to: P(uF - 5 * k, R(uF) * v))
                ctx.stroke(lq, with: .linearGradient(
                    Gradient(colors: [.white.opacity(0), .white.opacity(L.lacquerAlpha * g),
                                      .white.opacity(L.lacquerAlpha * g * 0.7), .white.opacity(0)]),
                    startPoint: P(uP + 14 * k, 0), endPoint: P(uF - 5 * k, 0)),
                    lineWidth: L.lacquerWidth * s)
            }
            // The ridges: a fine darker line on each visible edge.
            var ridge = Path()
            ridge.move(to: P(uP, rP * s0)); ridge.addLine(to: P(uF, R(uF) * s0))
            ctx.stroke(ridge, with: .color(Color(red: 0.45, green: 0.30, blue: 0).opacity(0.35)), lineWidth: 1.1 * s)
            // Foil lettering on facet 0: comes round once per turn.
            if f == 0 {
                let w = R(L.letterFrom * k) * (s1 - s0)       // facet width there
                if w > 4 {
                    var lc = ctx
                    let u0 = L.letterFrom * k
                    let origin = P(u0, R(u0) * s1)
                    // Text space: x along the axis, y down across the facet
                    // (from its s1 edge to its s0 edge), squashed to its width.
                    let q = w / 30
                    lc.transform = CGAffineTransform(a: d.x * s, b: d.y * s, c: -m.x * s * q, d: -m.y * s * q,
                                                     tx: origin.x, ty: origin.y)
                    let ink = col(L.foil, 0.75 + 0.5 * lam)
                    lc.draw(Text("NIKOLAUS  \u{2022}  HB  No. 2  \u{2022}  MADE FOR THE DECK")
                                .font(.system(size: 17, weight: .heavy, design: .default))
                                .foregroundColor(ink),
                            at: CGPoint(x: 0, y: 15), anchor: .leading)
                }
            }
        }

        // The far underside edge (down-left, away from the light) darkens.
        let lo0 = lats.min()!, hi0 = lats.max()!
        var under = Path()
        under.addLines([P(uP, R(uP) * lo0), P(uF, R(uF) * lo0), P(uF, R(uF) * hi0), P(uP, R(uP) * hi0)])
        under.closeSubpath()
        let um = (uP + uF) / 2
        ctx.fill(under, with: .linearGradient(
            Gradient(stops: [.init(color: Color.black.opacity(L.undersideAlpha), location: 0),
                             .init(color: .clear, location: L.undersideReach)]),
            startPoint: P(um, R(um) * lo0), endPoint: P(um, R(um) * hi0)))

        // Ferrule: round, metal, with crimped rings.
        let rF0 = R(uF) * 1.01, rF1 = R(uE) * 1.01
        var fer = Path()
        fer.addLines([P(uF, -rF0), P(uE, -rF1), P(uE, rF1), P(uF, rF0)])
        fer.closeSubpath()
        ctx.fill(fer, with: .linearGradient(
            Gradient(stops: [.init(color: col(L.metal, 0.35 + 0.8 * lambert(-1.3)), location: 0),
                             .init(color: col(L.metal, 0.35 + 0.8 * lambert(-0.4)), location: 0.35),
                             .init(color: col(L.metal, 1.25), location: 0.5),
                             .init(color: col(L.metal, 0.35 + 0.8 * lambert(0.5)), location: 0.65),
                             .init(color: col(L.metal, 0.35 + 0.8 * lambert(1.3)), location: 1)]),
            startPoint: P((uF + uE) / 2, -rF0), endPoint: P((uF + uE) / 2, rF0)))
        for f in [0.12, 0.24, 0.76, 0.88] {
            let u = uF + (uE - uF) * f
            var ring = Path()
            ring.move(to: P(u, -R(u))); ring.addLine(to: P(u, R(u)))
            ctx.stroke(ring, with: .color(Color.black.opacity(0.35)), lineWidth: 2 * s)
        }

        // Eraser, with its end face seen as an ellipse (it faces the viewer).
        let rE = R(len) * 0.97
        var er = Path()
        er.addLines([P(uE, -rF1 * 0.97), P(len, -rE), P(len, rE), P(uE, rF1 * 0.97)])
        er.closeSubpath()
        let eraserFill = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [col(L.pink, 0.5 + 0.6 * lambert(-1.2)), col(L.pink, 0.5 + 0.6 * lambert(0)),
                              col(L.pink, 0.5 + 0.6 * lambert(1.2))]),
            startPoint: P(len, -rE), endPoint: P(len, rE))
        ctx.fill(er, with: eraserFill)
        var cap = ctx
        let c = P(len, 0)
        cap.transform = CGAffineTransform(a: m.x * s, b: m.y * s, c: d.x * s * sin(beta), d: d.y * s * sin(beta),
                                          tx: c.x, ty: c.y)
        let ell = Path(ellipseIn: CGRect(x: -rE, y: -rE, width: 2 * rE, height: 2 * rE))
        cap.fill(ell, with: .color(col(L.pink, 0.85 + 0.35 * max(0, simd_dot(SIMD3(d.x * cos(beta), d.y * cos(beta), sin(beta)), lightV)))))
        cap.stroke(ell, with: .color(Color.black.opacity(0.18)), lineWidth: 1)
    }
}
