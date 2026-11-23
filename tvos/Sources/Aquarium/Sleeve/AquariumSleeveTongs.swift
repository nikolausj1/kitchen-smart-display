import Foundation
import SceneKit
import simd

/// The tongs exit (Justin, 2026-11-22: the album leaves in a pair of long green aquarium tongs, held by a person who
/// is never seen). The default exit; the pull and the net stay selectable (`AquariumSleeveExit`).
///
/// The tool: long-reach scissor tongs as sold for planted tanks. Two slim flat arms of mid-green plastic run down
/// from a pivot and the handles (always above the top of the frame) in a narrow V to two small ribbed jaw pads; the
/// tips open about 7 cm. The look and the two copies (water and air, split at the waterline) are in
/// `AquariumTongsModel.swift`.
///
/// The visit (a person tidying a tank): the open jaws come down through the open strip in front of the light bar,
/// through the surface, to the album's top edge 25 to 40 percent in from one top corner, one jaw in front of the cover
/// and one behind the board; they close on the edge; a beat; the hand takes the weight and lifts at a hand's pace;
/// the album comes off its lean and leaves through the surface and out of the top of the frame with the tool.
///
/// The album is a passive rigid plate hung from the grip point: it moves only because the closed jaws move, plus
/// gravity less buoyancy, the water's drag and added mass (`stepAlbum`), and the gravel, stone, wood and glass
/// pushing back (`contacts`). Broadside in water its swing is slow and heavily damped; in the air it is a lightly
/// damped pendulum (about 1.1 s for this plate hung from its edge); gripped off centre it hangs corner-down.
///
/// The whole visit is simulated when it starts (`plan`), exactly as it will run, on the fixed 120 Hz step, and
/// checked: no part of the tool or the album inside rock, wood, glass, the bed or the light bar, the grip on the jaws,
/// the album out of the frame at the end. The first grip that passes is recorded and replayed; if none does (rock
/// behind the edge, a wall), the next point along the top edge is tried, then the upper part of either side edge;
/// a flat album is taken by an edge with room under it. Only if nothing at all passes does the owner use the pull.
final class AquariumSleeveTongs {
    enum Style: String { case quick, careful }
    enum Phase: Int { case approach, descend, close, take, slip, lift, done }

    /// One 120 Hz step of the recorded visit.
    struct Frame {
        var j: SIMD3<Float>          // the jaw point: the grip point on the album's edge once closed
        var d: SIMD3<Float>          // the arms' direction, jaws to pivot
        var open: Float              // gap between the pad faces (cm)
        var padQ: simd_quatf         // the pads' frame: x along the edge, y out of the edge, z the board's normal
        var ax: SIMD3<Float>         // the album
        var aq: simd_quatf
        var phase: Phase
        var held: Bool
        var free: Bool               // a slip: the album out of the jaws, falling back
    }

    // MARK: what the owner reads

    private(set) var active = false
    weak var album: AquariumSleeveDrop.Sleeve?
    private(set) var albumOut = false
    private(set) var albumHiddenTime: Float = -1
    private(set) var startTime: Float = 0
    private(set) var invariantFaults = 0
    /// Why the last `start` found no grip (for the log).
    private(set) var refusal = ""

    let tank: AquariumTankSpec
    let drops: AquariumAirDrops
    let fixture: AquariumTank.Fixture
    let model: AquariumTongsModel?

    // the world (set by the owner before `start`)
    var sand: (Float, Float) -> Float = { _, _ in 0 }
    var hard: (SIMD3<Float>) -> Float = { _ in 1e3 }
    /// Soft bodies and corals the tool keeps clear of: (base, height, radius) upright cylinders.
    var avoid: [(SIMD3<Float>, Float, Float)] = []

    // effects the owner provides (the pull's set, plus ripples)
    var siltImpact: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, Float) -> Void = { _, _, _, _ in }
    var siltPuff: (SIMD3<Float>, SIMD3<Float>, Float, Float) -> Void = { _, _, _, _ in }
    var grains: (SIMD3<Float>, SIMD3<Float>, Float, Int) -> Void = { _, _, _, _ in }
    var bubble: (SIMD3<Float>, SIMD3<Float>, Float) -> Void = { _, _, _ in }
    var plume: (SIMD3<Float>, SIMD3<Float>, Float, SIMD3<Float>, Int) -> Void = { _, _, _, _, _ in }
    var ripple: (AquariumCaustics.Ripple) -> Void = { _ in }
    var disturb: (SIMD3<Float>, Float) -> Void = { _, _ in }
    var splash: (AquariumSplash) -> Void = { _ in }
    var log = false
    let trace = ProcessInfo.processInfo.environment["AQ_TONGS_TRACE"] != nil
    /// AQ_TONGS_LOG=<path>: the tongs' lines are also appended to this file (the simulator's stdout is not always kept).
    private static let logPath = ProcessInfo.processInfo.environment["AQ_TONGS_LOG"]
    private static let sayLock = NSLock()
    static func say(_ line: String) {
        sayLock.lock(); defer { sayLock.unlock() }
        print(line); fflush(stdout)
        guard let path = logPath, let data = (line + "\n").data(using: .utf8) else { return }
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(data); h.closeFile() }
        else { FileManager.default.createFile(atPath: path, contents: data) }
    }

    // the tool (true cm)
    /// Jaws to the pivot. Long enough to reach an album lying on the bed with the pivot above the frame.
    let reach: Float = 118
    let openMax: Float = 7
    static let padLen: Float = 13.0, padWidth: Float = 2.1, padThick: Float = 0.45
    static let armWidth: Float = 1.9, armThick: Float = 0.6, armLen: Float = 150

    // the album
    private var half: Float = 23.5, thick: Float = 0.55
    private var mass: Float = 1450, volume: Float = 1220
    private var x0 = SIMD3<Float>(repeating: 0), q0 = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))

    // the recorded visit
    private var frames: [Frame] = []
    private var gl = SIMD3<Float>(repeating: 0)        // grip point, album local
    private var eOutL = SIMD3<Float>(0, 1, 0)          // out of the gripped edge, album local
    private var style: Style = .quick
    private var side: Float = 1
    private var slipPlanned = false
    private var gripKind = ""
    private var gripFrac: Float = 0
    private var gripIns: Float = 0
    /// Planning tier (round 4): soft bodies are hard limits only in the first; the gravel plough limit (cm).
    private var softStrict = true
    private var plowTol: Float = 1.3
    private var slideMax: Float = 12
    private var visits = 0
    private var planMs: Double = 0
    private var tries = 0

    // the replay
    private var clock: Float = 0
    private var acc: Float = 0
    private var sceneTime: Float = 0
    private var idx = 0
    private var rng = AquariumRandom(seed: 1)
    private var outTime: Float = -1
    private var clearedInView = false

    // live effects state
    private var tipsUnder = false
    private var rippleClock: Float = 0
    private var siltClock: Float = 0
    private var footOnBed = true
    private var leftBed = false
    private var leftBedTime: Float = -1
    private var crossedTop = false
    private var crossedAll = false
    private var trickleCarry: Float = 0
    private var dripCarry: Float = 0
    private var toolDripCarry: Float = 0
    private var tipsOutTime: Float = -1
    private var wasFree = false
    private var footLine: (SIMD3<Float>, SIMD3<Float>) = (.zero, .zero)
    private var traceClock: Float = 0

    // trace counts (this visit)
    private var cMovedEarly = 0, cFaster = 0, cGripGap = 0, cToolSolid = 0, cAlbumSolid = 0, cBar = 0, cInView = 0
    private var maxGap: Float = 0
    private var jawsOutTime: Float = -1, lastOutTime: Float = -1
    private var livePen: [Float] = [], livePos: [SIMD3<Float>] = []
    private var prevJ = SIMD3<Float>(repeating: 0), prevGrip = SIMD3<Float>(repeating: 0)

    /// AQ_STDERR_LOG=<path>: the app's stderr goes to this file (the simulator's console capture came back empty; the
    /// fish worker's AQ_ALBUM_FEAR_TRACE writes to stderr). Test runs only.
    private static let stderrOnce: Void = {
        if let p = ProcessInfo.processInfo.environment["AQ_STDERR_LOG"] { _ = freopen(p, "a", stderr); setvbuf(stderr, nil, _IONBF, 0) }
    }()

    init(scene: AquariumScene, drops: AquariumAirDrops, buildVisuals: Bool) {
        _ = AquariumSleeveTongs.stderrOnce
        tank = scene.tank
        self.drops = drops
        fixture = AquariumTank.fixture(scene.tank)
        model = buildVisuals ? AquariumTongsModel(scene: scene) : nil
    }

    // MARK: choices

    /// Seeded per song. Overrides for filming: AQ_TONGS_SIDE=1|-1, AQ_TONGS_STYLE=quick|careful, AQ_TONGS_SLIP=1|0.
    static func choose(seed: UInt64) -> (Style, Float, Bool) {
        var r = AquariumRandom(seed: seed).fork("tongs.plan")
        let env = ProcessInfo.processInfo.environment
        var style: Style = r.unit() < 0.55 ? .quick : .careful
        var side: Float = r.unit() < 0.5 ? 1 : -1
        var slip = r.unit() < 1.0 / 7
        if let s = env["AQ_TONGS_STYLE"].flatMap(Style.init(rawValue:)) { style = s }
        if let s = env["AQ_TONGS_SIDE"].flatMap(Float.init) { side = s < 0 ? -1 : 1 }
        if let s = env["AQ_TONGS_SLIP"] { slip = s == "1" }
        return (style, side, slip)
    }

    // MARK: the visit

    /// Plan a visit for the resting `album` and start it. False (nothing changes) when no grip anywhere passes the
    /// checks: the owner uses the pull.
    /// Round 2 (lead: no frame may spend more than about 2 ms on planning): `begin` takes the album's pose, a copy
    /// of the bed under it and the seeded choices on the render thread (well under a millisecond), and the grip
    /// search with its simulated visits runs on a background queue. The tongs appear when the plan is ready (in the
    /// simulator 15 to 250 ms later); `update` picks it up. While it plans the album stays as it rests, `pending`.
    /// If no grip passes, `onNoGrip` hands the album to the owner (the pull).
    private(set) var pending = false
    var onNoGrip: ((AquariumSleeveDrop.Sleeve, UInt64) -> Void)?
    private var pendingSeed: UInt64 = 0
    private let planLock = NSLock()
    private var planDone: Bool?
    private static let planQueue = DispatchQueue(label: "aquarium.tongs.plan", qos: .userInitiated)
    /// The worst time a single frame spent on this visit's planning (begin and the pick-up), ms.
    private var frameMs: Double = 0

    func begin(album s: AquariumSleeveDrop.Sleeve, at time: Float, seed: UInt64, half: Float, thick: Float,
               mass: Float, volume: Float, dents: @escaping (Float, Float) -> Float, base: @escaping (Float, Float) -> Float) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        self.half = half; self.thick = thick; self.mass = mass; self.volume = volume
        x0 = s.body.x; q0 = s.body.q
        samples = AquariumSleeveTongs.makeSamples(half: half)
        (style, side, slipPlanned) = AquariumSleeveTongs.choose(seed: seed)
        // a copy of the dents in the bed round the album (they change as silt settles; the plan reads its own copy)
        let x0c = x0
        let gx0 = x0c.x - 60, gz0 = -tank.depth, step: Float = 1.5
        let nx = 81, nz = Int(tank.depth / step) + 2
        var grid = [Float](repeating: 0, count: nx * nz)
        for iz in 0..<nz { for ix in 0..<nx { grid[iz * nx + ix] = dents(gx0 + Float(ix) * step, gz0 + Float(iz) * step) } }
        let snap = grid
        sand = { x, z in
            let fx = (x - gx0) / step, fz = (z - gz0) / step
            guard fx >= 0, fz >= 0, fx < Float(nx - 1), fz < Float(nz - 1) else { return base(x, z) }
            let ix = Int(fx), iz = Int(fz), ux = fx - Float(ix), uz = fz - Float(iz)
            let a = snap[iz * nx + ix], b = snap[iz * nx + ix + 1], c = snap[(iz + 1) * nx + ix], d = snap[(iz + 1) * nx + ix + 1]
            return base(x, z) + (a + (b - a) * ux) * (1 - uz) + (c + (d - c) * ux) * uz
        }
        album = s
        albumOut = false
        albumHiddenTime = -1
        pending = true
        pendingSeed = seed
        planLock.lock(); planDone = nil; planLock.unlock()
        frameMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        AquariumSleeveTongs.planQueue.async { [self] in
            let ok = self.plan(seed: seed)
            self.planLock.lock(); self.planDone = ok; self.planLock.unlock()
        }
    }

    /// The grip search (background queue): reads the configuration `begin` set, writes `frames`, `gl`, the counts.
    private func plan(seed: UInt64) -> Bool {
        let t0 = DispatchTime.now().uptimeNanoseconds
        var r = AquariumRandom(seed: seed).fork("tongs.motion")
        let motion = Motion(r: &r, style: style)
        tries = 0
        refusal = ""
        var why: [String] = []
        var ok = false
        if trace { let u = q0.act(SIMD3<Float>(0, 1, 0)), n = q0.act(SIMD3<Float>(0, 0, 1)); AquariumSleeveTongs.say(String(format: "  tongs plan album at (%.1f %.1f %.1f) up (%.2f %.2f %.2f) n (%.2f %.2f %.2f)", x0.x, x0.y, x0.z, u.x, u.y, u.z, n.x, n.y, n.z)) }
        let base = candidates(seed: seed)
        var all: [Candidate] = []
        // the top edge at every depth first (the deepest first), then the side edges: a top grip hangs the board straight
        for kind in ["top", "side", "flat"] {
            for ins: Float in [12, 8, 4.5, 1.5] { for inPlane in [true, false] { for var c in base where c.kind == kind { c.ins = ins; c.inPlane = inPlane; all.append(c) } } }
        }
        // the other two ways in, after the first has been tried everywhere
        for appr in [1, 2] { for var c in all where c.appr == 0 { c.appr = appr; all.append(c) } }
        // round 4 (zero fall-backs): (a) clear of rock, wood and the soft bodies; (b) brushing soft bodies (tentacles and
        // leaves part round a short brush; rock, wood and glass still never cut); (c) as (b), the foot ploughing deeper
        // through gravel as it is dragged clear (a furrow and silt, as a real board does)
        // round 7: (d) as (c), over small variations of every grip (the grip a centimetre and a half either way along the
        // edge, the hover 3 cm higher, the arms turned 6 degrees either way) and a longer slide toward the glass where
        // the bed is open: a pose on a knife edge (one passed, another 3 mm away failed) is taken by its neighbours
        var varied: [Candidate] = []
        for c in all where c.appr != 2 {
            for (jit, hov, yaw) in [(Float(1.5), Float(0), Float(0)), (-1.5, 0, 0), (0, 3, 0), (0, 0, 0.1), (0, 0, -0.1), (1.5, 3, 0.1), (-1.5, 3, -0.1)] {
                var v = c; v.jit = jit; v.hov = hov; v.yaw = yaw; varied.append(v)
            }
        }
        search: for tier in 0..<4 {
          softStrict = tier == 0
          plowTol = tier >= 2 ? 2.2 : 1.3
          slideMax = tier == 3 ? 25 : 12
          let names = ["", "brushing soft bodies", "ploughing deeper", "varying the grip"]
          if tier > 0 && trace { AquariumSleeveTongs.say("  tongs: no clean path, tier \(tier) (\(names[tier]))") }
          let tierEnd: Double = [1200, 2200, 3800, 7000][tier]
          tierLoop: for c in (tier == 3 ? varied : all) {
            for hv in handVariants(c) {
                // (cheap first: the open jaws at the edge and at the hover above it, before the whole visit is run)
                if !staticOK(c, hv) { continue }
                tries += 1
                if simulate(c, hand: hv, motion: motion) { ok = true; gripKind = c.kind + (tier > 0 ? "/t\(tier)" : ""); gripFrac = c.frac; gripIns = c.ins; break search }
                if why.count < 6 { why.append(c.kind + String(format: " %.2f: ", c.frac) + refusal) }
                if trace { AquariumSleeveTongs.say(String(format: "  tongs try %d %@ %.2f d=(%.2f %.2f %.2f): %@", tries, c.kind, c.frac, hv.x, hv.y, hv.z, refusal)) }
                if Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6 > tierEnd { why.append("tier \(tier) out of time"); break tierLoop }
            }
          }
        }
        planMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        if !ok { refusal = why.joined(separator: "; "); frames = [] }
        return ok
    }

    /// The render thread: the plan is in; start the visit (or hand the album back).
    private func pickUp(at time: Float) {
        planLock.lock(); let done = planDone; planLock.unlock()
        guard let ok = done else { return }
        let t0 = DispatchTime.now().uptimeNanoseconds
        pending = false
        guard ok, let s = album else {
            if let s = album { onNoGrip?(s, pendingSeed) }
            album = nil
            return
        }
        visits += 1
        active = true
        albumOut = false
        albumHiddenTime = -1
        outTime = -1
        clearedInView = false
        startTime = time; sceneTime = time
        clock = 0; acc = 0; idx = 0
        rng = AquariumRandom(seed: pendingSeed).fork("tongs.fx")
        tipsUnder = false; rippleClock = 0; siltClock = 0; footOnBed = true; leftBed = false; leftBedTime = -1
        crossedTop = false; crossedAll = false; trickleCarry = 0; dripCarry = 0; toolDripCarry = 0; tipsOutTime = -1
        wasFree = false; traceClock = 0; jawsOutTime = -1; lastOutTime = -1
        cMovedEarly = 0; cFaster = 0; cGripGap = 0; cToolSolid = 0; cAlbumSolid = 0; cBar = 0; cInView = 0; maxGap = 0
        prevJ = frames[0].j; prevGrip = x0 + q0.act(gl)
        // the edge it rests on (the lowest), on the bed
        let cs = corners(x0, q0)
        let order = (0..<4).sorted { cs[$0].y < cs[$1].y }
        let a = cs[order[0]], b = cs[order[1]]
        footLine = (SIMD3(a.x, sand(a.x, a.z), a.z), SIMD3(b.x, sand(b.x, b.z), b.z))
        frameMs = max(frameMs, Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
        let dur = Float(frames.count) / 120
        AquariumSleeveTongs.say(String(format: "Aquarium: tongs %@ from the %@, album %d at (%.1f, %.1f, %.1f), grip %@ %.2f (jaws %.0f cm in)%@, visit %.2f s, t=%.2f (planned in %.1f ms off the frame, %d tries)",
                     style.rawValue, side > 0 ? "right" : "left", s.id, x0.x, x0.y, x0.z, gripKind, gripFrac, gripIns, slipPlanned ? ", a slip" : "",
                     dur, time, planMs, tries))
    }

    /// Seeded motion of the hand for one visit.
    struct Motion {
        var ts: Float            // pace (1 quick ... 1.3 careful)
        var vLift: Float         // cm/s
        var phases: [Float]      // wobble phases
        var appCurve: Float      // sideways bow of the approach (cm)
        var twistPhase: Float
        var kick: Float          // the rock as the jaws close (rad/s)
        init(r: inout AquariumRandom, style: Style) {
            ts = style == .quick ? r.range(0.82, 0.94) : r.range(1.05, 1.18)
            vLift = style == .quick ? r.range(31, 35) : r.range(26, 30)
            phases = (0..<12).map { _ in r.range(0, 6.283) }
            appCurve = r.range(-5, 5)
            twistPhase = r.range(0, 6.283)
            kick = r.range(0.25, 0.45) * (r.unit() < 0.5 ? 1 : -1)
        }
        /// A hand's drift (slow, a few mm) and tremor (fast, a fraction of a mm).
        func wobble(_ t: Float, _ k: Float) -> SIMD3<Float> {
            let p = phases
            let drift = SIMD3<Float>(sin(t * 1.32 + p[0]) + 0.6 * sin(t * 2.1 + p[1]),
                                     sin(t * 1.71 + p[2]) * 0.7 + 0.4 * sin(t * 2.6 + p[3]),
                                     sin(t * 1.17 + p[4]) + 0.5 * sin(t * 2.4 + p[5])) * (0.28 * k)
            let tremor = SIMD3<Float>(sin(t * 46 + p[6]) + sin(t * 57 + p[7]) * 0.6,
                                      sin(t * 51 + p[8]) * 0.8 + sin(t * 39 + p[9]) * 0.5,
                                      sin(t * 43 + p[10]) + sin(t * 61 + p[11]) * 0.5) * (0.018 * k)
            return drift + tremor
        }
    }

    // MARK: grips

    struct Candidate {
        var gl: SIMD3<Float>       // local grip point on the rim
        var eOut: SIMD3<Float>     // local, out of that edge
        var kind: String
        var frac: Float
        /// How far the 13 cm jaws are slid in over the edge (cm): as deep as there is room for the back jaw.
        var ins: Float = 12
        /// The last 15 cm in along the board's own plane (true) or along the arms (false: from in front and above,
        /// for a board leaning back toward the light bar, where the in-plane way in runs into the bar's lane).
        var inPlane = true
        /// How the open jaws come in to the hover: 0 down in front and straight back in, 1 a curve in from the front,
        /// 2 straight down along the arms.
        var appr = 0
        /// Round 7 variations (the last tier): the grip slid along the edge (cm), the hover higher (cm), the arms
        /// turned about the vertical (rad).
        var jit: Float = 0
        var hov: Float = 0
        var yaw: Float = 0
        /// The grip point with its slide along the edge, kept on the rim.
        var glJ: SIMD3<Float> {
            guard jit != 0 else { return gl }
            let t = SIMD3<Float>(-eOut.y, eOut.x, 0)
            var g = gl + t * jit
            g.x = max(-23, min(23, g.x)); g.y = max(-23, min(23, g.y))
            return g
        }
    }

    /// Where the jaws may take it, best first: the top edge 25 to 40 percent in from the seeded corner, the rest of
    /// the top edge, the upper part of either side edge. A flat album: its edges, the one with most room under it first.
    private func candidates(seed: UInt64) -> [Candidate] {
        var r = AquariumRandom(seed: seed).fork("tongs.grip")
        let up = q0.act(SIMD3(0, 1, 0))
        let edges: [SIMD3<Float>] = [SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(-1, 0, 0)]
        func mid(_ e: SIMD3<Float>) -> SIMD3<Float> { x0 + q0.act(e * half) }
        let sorted = edges.sorted { mid($0).y > mid($1).y }
        var out: [Candidate] = []
        // the point at fraction f in from the corner on `cornerSide` of an edge
        func along(_ e: SIMD3<Float>, _ f: Float, _ cornerSide: Float) -> SIMD3<Float> {
            let t = SIMD3<Float>(-e.y, e.x, 0)          // along the edge (local)
            // which end of the edge is on the seeded side of the picture (world x)
            let endA = mid(e) + q0.act(t * half)
            let s: Float = (endA.x - x0.x) * cornerSide >= 0 ? 1 : -1
            return e * half + t * (s * half * (1 - 2 * f))
        }
        let flat = abs(up.y) < 0.5
        if !flat {
            let top = sorted[0]
            let first = r.range(0.25, 0.4)
            let fs: [Float] = [first, 0.3, 0.35, 0.25, 0.4, 0.2, 0.45, 0.15, 0.5]
            for cs in [side, -side] {
                for f in fs { out.append(Candidate(gl: along(top, f, cs), eOut: top, kind: "top", frac: f)) }
            }
            // the side edges: the upper part, near the top corner
            let sides = edges.filter { abs(simd_dot($0, top)) < 0.5 }
            let ordered = sides.sorted { (mid($0).x - x0.x) * side > (mid($1).x - x0.x) * side }
            for e in ordered {
                let t = SIMD3<Float>(-e.y, e.x, 0)
                // the end of this edge nearer the top edge
                let s: Float = simd_dot(t, top) > 0 ? 1 : -1
                // (round 6: 0.45 and 0.55 last: nearer the middle of the side, further forward on a board leaning back under
                // a branch)
                for f: Float in [0.12, 0.2, 0.28, 0.35, 0.45, 0.55] {
                    out.append(Candidate(gl: e * half + t * (s * half * (1 - 2 * f)), eOut: e, kind: "side", frac: f))
                }
            }
        } else {
            // a flat album: by an edge with room under it for the lower jaw (the raised one first), peeled up
            for e in sorted {
                for f: Float in [0.5, 0.35, 0.65, 0.25, 0.75] {
                    out.append(Candidate(gl: along(e, f, side), eOut: e, kind: "flat", frac: f))
                }
            }
        }
        return out
    }

    /// The arms' direction for a grip: the hand above and in front of the tank on the visit's side, the arms leaving
    /// the edge outward and close to the board's plane (so the jaws close across the board).
    private func handVariants(_ c: Candidate) -> [SIMD3<Float>] {
        let n = q0.act(SIMD3(0, 0, 1)), e = q0.act(c.eOut)
        var out: [SIMD3<Float>] = []
        // (the last ones lean well toward the room: in under a branch or past a coral over the album, the pads
        // swivelling to lie on the board)
        let tries: [(Float, Float, Float)] = [(side * 0.22, 0.28, 0.3), (side * 0.22, 0.45, 0.45), (-side * 0.15, 0.3, 0.45), (0, 0.15, 0.2),
                                              (side * 0.15, 0.62, 0.62), (-side * 0.15, 0.62, 0.62), (side * 0.1, 0.85, 0.78), (-side * 0.25, 0.85, 0.78),
                                              // (round 7: leaning hard to the side, for a side grip low on the edge under a branch)
                                              (0.85, 0.25, 0.78), (-0.85, 0.25, 0.78)]
        for (hx, hz, lim) in tries {
            var d = simd_normalize(SIMD3<Float>(hx, 1, hz))
            for _ in 0..<4 {
                let dn = simd_dot(d, n)
                if abs(dn) > lim { d -= n * (dn - max(-lim, min(lim, dn))) }
                let de = simd_dot(d, e)
                if de < 0.4 { d += e * (0.4 - de) }
                if d.z < 0 { d.z = 0 }
                if d.y < 0.55 { d.y = 0.55 }
                d = simd_normalize(d)
            }
            if c.yaw != 0 { d = simd_normalize(simd_quatf(angle: c.yaw, axis: SIMD3(0, 1, 0)).act(d)) }
            if !out.contains(where: { simd_length($0 - d) < 0.03 }) { out.append(d) }
        }
        return out
    }

    /// The tool at the grip (open and closed) and at the hover above it clear of everything: most grips that cannot
    /// work fail here, for a few hundred field samples instead of a whole simulated visit.
    private func staticOK(_ c: Candidate, _ d: SIMD3<Float>) -> Bool {
        let n0 = q0.act(SIMD3(0, 0, 1)), e0 = q0.act(c.eOut)
        let g0 = x0 + q0.act(c.glJ) - e0 * 0.3 + e0 * (AquariumSleeveTongs.padLen - 0.4 - c.ins)
        let t0v = simd_normalize(simd_cross(e0, n0))
        let pq = simd_quatf(simd_float3x3(columns: (t0v, e0, n0)))
        var dIn = d - n0 * simd_dot(d, n0)
        dIn = simd_length(dIn) > 0.2 ? simd_normalize(dIn) : e0
        if simd_dot(dIn, e0) < 0.25 { dIn = simd_normalize(dIn + e0 * (0.25 - simd_dot(dIn, e0))) }
        let way = c.inPlane ? e0 * (c.ins + 3 + c.hov) + d * 1 : dIn * (c.ins + 3 + c.hov)
        var pts: [(SIMD3<Float>, Float)] = [(g0, openMax), (g0, thick), (g0 + way, openMax), (g0 + way * 0.5, openMax)]
        if c.appr == 0 { pts += [(g0 + way + n0 * 12 + SIMD3(0, 2, 0), openMax), (g0 + way + n0 * 6 + SIMD3(0, 1, 0), openMax)] }
        for (j, o) in pts {
            let f = Frame(j: j, d: d, open: o, padQ: pq, ax: x0, aq: q0, phase: .descend, held: false, free: false)
            if toolFault(f) != nil { return false }
            if o > thick + 0.1, padsInAlbum(f) != nil { return false }
        }
        return true
    }

    // MARK: the plan (the whole visit, simulated and checked)

    private func qAngle(_ q: simd_quatf) -> Float { let a = q.angle; return min(a, 2 * .pi - a) }

    private func ease(_ u: Float) -> Float { let v = max(0, min(1, u)); return v * v * v * (v * (v * 6 - 15) + 10) }

    /// The album's dynamic state while simulated.
    private struct Plate {
        var q: simd_quatf
        var w: SIMD3<Float>
        var x: SIMD3<Float>
    }

    /// Run the visit for grip `c` with arms along `hand`. Records `frames` and returns true when every check passes.
    private func simulate(_ c: Candidate, hand d0: SIMD3<Float>, motion m: Motion) -> Bool {
        let dt: Float = 1.0 / 120
        let n0 = q0.act(SIMD3(0, 0, 1))
        let e0 = q0.act(c.eOut)
        // the jaw point: where the arms meet the jaws, above the edge by as much of the 13 cm jaws as is not slid over it
        let g0 = x0 + q0.act(c.glJ) - e0 * 0.3 + e0 * (AquariumSleeveTongs.padLen - 0.4 - c.ins)
        let t0v = simd_normalize(simd_cross(e0, n0))
        let gripFrame = simd_quatf(simd_float3x3(columns: (t0v, e0, n0)))
        // the hover above the edge, the start above the frame
        // round 3 (lead: long jaws clamp deep): the jaws are 13 cm long, so the tool hovers 15 cm above the edge in the
        // board's plane and slides the open jaws down over it, one on the cover and one behind the board
        // (the second way in: along the arms' direction laid into the board's plane, so the long jaws still slide over
        // the edge in its plane: from the side, under a branch that hangs over the top)
        var dIn = d0 - n0 * simd_dot(d0, n0)
        dIn = simd_length(dIn) > 0.2 ? simd_normalize(dIn) : e0
        if simd_dot(dIn, e0) < 0.25 { dIn = simd_normalize(dIn + e0 * (0.25 - simd_dot(dIn, e0))) }
        // (round 4: only as far above the edge as the jaws will slide in, plus a little: under a branch there is no
        // 15 cm of room)
        let hd = c.ins + 3 + c.hov
        let hover = c.inPlane ? g0 + e0 * hd + d0 * 1 : g0 + dIn * hd
        var uS = simd_normalize(d0 + SIMD3(0, 0.6, 0.12))
        if uS.z < 0 { uS.z = 0; uS = simd_normalize(uS) }
        let kS = max(10, (tank.height + 22 - hover.y) / max(0.3, uS.y))
        let startP = hover + uS * kS
        var lat = simd_cross(d0, SIMD3(0, 0, 1)); lat = simd_length(lat) > 1e-3 ? simd_normalize(lat) : SIMD3(1, 0, 0)
        // (round 4: down in front of the board, 12 cm out, then straight back in to the hover: the open jaws never sweep
        // across the board)
        let front = hover + n0 * 12 + SIMD3(0, 2, 0)
        let ctrl1: SIMD3<Float>
        let ctrl2: SIMD3<Float>
        switch c.appr {
        case 0: ctrl1 = SIMD3<Float>(front.x, max(front.y + 14, (startP.y + front.y) * 0.5), front.z) + lat * m.appCurve; ctrl2 = front
        case 1: ctrl1 = startP + (hover - startP) * 0.4 + lat * m.appCurve; ctrl2 = hover + n0 * 9 + SIMD3(0, 4, 0)
        default: ctrl1 = startP + (hover - startP) * 0.4 + lat * m.appCurve; ctrl2 = hover + d0 * 6
        }
        // (the jaws come to the hover from in front of the board and a little above, not straight down from above it)
        var dStart = simd_quatf(angle: side * 0.12, axis: SIMD3(0, 1, 0)).act(d0)
        dStart = simd_normalize(dStart + SIMD3(0, 0, 0.05))
        let ts = m.ts
        let tApp: Float = 1.7 * ts, tDesc: Float = 0.75 * ts, tSettle: Float = 0.22, tClose: Float = 0.25
        let tBeat: Float = 0.3 * ts, tTake: Float = 0.85 * ts
        var hn = SIMD3<Float>(n0.x, 0, n0.z); hn = simd_length(hn) > 0.2 ? simd_normalize(hn) : SIMD3(0, 0, 1)

        // the hand: a spring-damped follower of the target, plus drift and tremor
        var target = startP
        var J = startP, Jv = SIMD3<Float>(repeating: 0)
        var Jout = startP, JoutPrev = startP, vPrev = SIMD3<Float>(repeating: 0)
        let wn: Float = 16, zeta: Float = 0.72
        var phase: Phase = .approach
        var pt: Float = 0                // time in phase
        var t: Float = 0
        var open: Float = 2.5
        var d = dStart
        var held = false, free = false
        var plate = Plate(q: q0, w: .zero, x: x0)
        var glLocal = c.glJ
        var gripJ = g0
        var slipDone = false
        var slipFrom = (x: x0, q: q0)
        var slipT: Float = 0
        var slipLanded: Float = -1
        var regrip = false
        var anchor = g0
        var liftY: Float = 0
        var latOff = SIMD3<Float>(repeating: 0)
        var corr = SIMD3<Float>(repeating: 0)
        let frames0D = d0
        var steered = false
        var softNear = false
        var drainT: Float = -1, briskT: Float = 0
        let drainLen: Float = 0.55
        var takeSoft = false, takeHold: Float = 0, takeClear = SIMD3<Float>(repeating: 0)
        var sag: Float = 0
        var outFrac: Float = 0
        var baseGap: Float = 0
        var basePen = [Float](repeating: 0, count: samples.count)
        var basePos = [SIMD3<Float>](repeating: .zero, count: samples.count)
        var recs: [Frame] = []
        recs.reserveCapacity(1400)
        var step = 0
        func fail(_ why: String) -> Bool { refusal = String(format: "%@ at %.2f s (%@)", why, t, "\(phase)"); return false }

        while true {
            step += 1
            t += dt; pt += dt
            if t > 18 { return fail("too long") }
            // --- the hand's target and the jaws, per phase
            var wk: Float = 1
            switch phase {
            case .approach:
                let u = ease(pt / tApp)
                let a = 1 - u
                target = startP * (a * a * a) + ctrl1 * (3 * a * a * u) + ctrl2 * (3 * a * u * u) + hover * (u * u * u)
                d = simd_normalize(dStart + (d0 - dStart) * u)
                open = 2.5 + (openMax - 2.5) * ease((pt / tApp - 0.35) / 0.45)
                if pt >= tApp { phase = .descend; pt = 0; anchor = target }
            case .descend:
                let u = pt / tDesc
                let deep = g0 - (c.inPlane ? e0 : dIn) * 0.8
                if u < 0.78 { target = anchor + (deep - anchor) * ease(u / 0.78) } else { target = deep + (g0 - deep) * ease((u - 0.78) / 0.22) }
                d = d0; open = openMax; wk = 0.6
                if pt >= tDesc + tSettle { phase = .close; pt = 0 }
            case .close:
                target = g0; wk = 0.3
                open = openMax + (thick - openMax) * ease(pt / tClose)
                if pt >= tClose {
                    // the jaws are on the board: the grip
                    open = thick
                    held = true
                    glLocal = plate.q.inverse.act(Jout - plate.x)
                    glLocal.z = 0
                    gripQ = plate.q
                    gripJ = Jout
                    plate.w = (plate.q.act(simd_normalize(simd_cross(c.eOut, SIMD3(0, 0, 1))))) * (regrip ? m.kick * 0.5 : m.kick)
                    for (i, l) in samples.enumerated() {
                        let p = plate.x + plate.q.act(l.p)
                        basePos[i] = p
                        basePen[i] = max(0, penetration(p).0)
                    }
                    baseGap = footGap(plate)
                    phase = .take; pt = 0
                }
            case .take:
                wk = 0.35
                // (tier 3: first slide the board 12 cm along the bed toward the glass on its foot, out from under what hangs
                // over it, then take it up)
                let frontZ = corners(x0, q0).map(\.z).max() ?? -10
                let room = max(0, (-3.5 - frontZ) / max(0.3, hn.z))
                let takeFwd: Float = plowTol > 2 ? max(2.4, min(slideMax, room)) : 2.4
                let slipping = slipPlanned && !slipDone && !regrip
                let tTakeEff = max(tTake, takeFwd / 9) * (slipping ? 1.4 : 1)
                // round 3: under an overhanging soft body (an anemone's crown over the board's top) the hand first draws
                // the board out toward the glass, holding the rise until it is clear (at most 2.5 s more)
                if pt > tBeat && softStrict && !avoid.isEmpty && step % 2 == 0 {
                    var push = SIMD3<Float>(repeating: 0)
                    for sm in samples where sm.p.y > -half * 0.2 {
                        let p = plate.x + plate.q.act(sm.p) + SIMD3(0, 4, 0)
                        for (bb, hgt, rad) in avoid where p.y < bb.y + hgt + 6 && p.y > bb.y - 3 {
                            let off = SIMD2<Float>(p.x - bb.x, p.z - bb.z)
                            let dd = simd_length(off)
                            let near = rad + 4 - dd
                            if near > 0 && dd > 1e-3 { push += simd_normalize(SIMD3(off.x, 0, off.y) / dd + SIMD3(0, 0, 0.8)) * near }
                        }
                    }
                    takeSoft = simd_length(push) > 0.3 && takeHold < 2.5
                    if takeSoft { takeClear += simd_normalize(push) * min(9 * dt * 2, simd_length(push) * dt * 2 * 6) }
                }
                if takeSoft { takeHold += dt * 0.65 }   // (still rising, at a third of its pace: a held foot would plough)
                if pt < tBeat { target = gripJ } else {
                    let u = ease((pt - tBeat - takeHold) / tTakeEff)
                    // (a visit that slips takes it higher before it goes: the board is off its foot by 5 cm)
                    let rise: Float = slipping ? 7.0 : 2.6
                    // the weight coming on: the hand dips a little and the long arms flex, then it lifts
                    let effort = sin(Float.pi * max(0, min(1, (pt - tBeat - takeHold) / tTakeEff)))
                    target = gripJ + hn * (takeFwd * u) + takeClear + SIMD3(0, rise * u - 1.6 * effort + 0.15 * simd_length(takeClear), 0)
                    d = simd_normalize(d0 - hn * (0.035 * effort))
                }
                if slipPlanned && !slipDone && !regrip && pt > tBeat && (footGap(plate) - baseGap > 4.0 || pt >= tBeat + takeHold + tTakeEff * 0.97) {
                    // the weight comes on and the board slides out of the jaws, back onto its foot
                    slipDone = true; held = false; free = true
                    slipFrom = (plate.x, plate.q); slipT = 0
                    phase = .slip; pt = 0; anchor = target
                    break
                }
                if pt >= tBeat + tTakeEff + takeHold { phase = .lift; pt = 0; liftY = target.y; anchor = target }
            case .slip:
                // the jaws snap shut on nothing, the hand flinches up; then they reopen and go down for a new grip
                wk = 0.5
                // (then back up over the edge, to the hover above it, before the new descent: a diagonal straight back
                // down cut through the board)
                let flinch = anchor + SIMD3(0, 1.6 * ease(pt / 0.25), 0)
                target = flinch + (hover + SIMD3(0, 1.5, 0) - flinch) * ease((pt - 0.35) / 1.0)
                if slipLanded < 0 { open = thick }
                else if pt < slipLanded + 0.12 { open = thick + (0.3 - thick) * ease((pt - slipLanded) / 0.12) }
                else if pt > 0.7 { open = 0.3 + (openMax - 0.3) * ease((pt - 0.7) / 0.35) } else { open = 0.3 }
                // (round 2: the jaws stand wide open a moment, seen, before they go down for the new grip)
                if pt >= 1.5 {
                    regrip = true; phase = .descend; pt = 0; anchor = target
                }
            case .lift:
                wk = 0.75
                let ramp = ease(pt / 0.6)
                let tl = t
                let uneven = 1 + 0.12 * sin(tl * 4.4 + m.phases[0]) + 0.06 * sin(tl * 11.9 + m.phases[1])
                // round 6 (reviewer: once the jaws leave the top of the frame the board rises for seconds "held by nothing"):
                // the weighty part happens with the jaws in view. Up at the hand's pace until the board's top edge is a
                // couple of centimetres out; a drain pause there (the water runs off, the board settles, the tongs sag);
                // then up steadily until the jaws pass the top of the frame, and from there a brisk pull, so the last of
                // the board has left the frame in about half a second
                let topOut = (corners(plate.x, plate.q).map(\.y).max() ?? 0) - tank.waterline
                var v = m.vLift * ramp * uneven * (softNear ? 0.3 : 1)
                if drainT < 0 && topOut > 2 { drainT = 0 }
                if drainT >= 0 && drainT < drainLen {
                    drainT += dt
                    v *= max(0, 1 - drainT / 0.15) * 0.1          // nearly still: the drain
                }
                if drainT >= drainLen {
                    if Jout.y > tank.height + 3 { briskT += dt }
                    v = briskT > 0 ? min(150, m.vLift + 120 * min(1, briskT / 0.15)) : m.vLift * 1.1
                }
                liftY += v * dt
                // keep the album and the tool in the open strip in front of the light, off the glass and the walls
                let cs = corners(plate.x, plate.q)
                let hiY = cs.map(\.y).max() ?? 0
                var zmin = Jout.z - 1.5, zmax = Jout.z + 1.5, xmin = Jout.x - 2, xmax = Jout.x + 2
                for p in cs { zmin = min(zmin, p.z - thick); zmax = max(zmax, p.z + thick); xmin = min(xmin, p.x); xmax = max(xmax, p.x) }
                let k = min(1, dt * 6)
                let latBefore = latOff
                // round 2: the hand draws the grip toward the room over the first two seconds of the lift, to above
                // where the board's middle rested (a person lifts a board up and toward themselves), planned, not
                // chased: chasing the board's centre ran away (the hand moved forward, the hanging foot trailed back,
                // the centre stayed back) and the board ended tilted top-forward, its foot 10 cm behind its rest
                let fwd = max(0, x0.z - anchor.z) * ease(pt / 5.0)
                // and round the corals: the board drawn away from any reef body it comes within 3 cm of
                if !avoid.isEmpty && step % 2 == 0 {
                    softNear = false
                    for sm in samples {
                        // (the board's samples and the points just above its top edge: where it is about to go)
                        let p = plate.x + plate.q.act(sm.p) + SIMD3(0, sm.p.y > 0 ? 5 : 0, 0)
                        guard p.y < tank.waterline else { continue }
                        for (b, hgt, rad) in avoid where p.y < b.y + hgt + 6 && p.y > b.y - 1 {
                            let off = SIMD2<Float>(p.x - b.x, p.z - b.z)
                            let dd = simd_length(off)
                            let near = rad + 5 - dd
                            if near > 0 && dd > 1e-3 {
                                // away from it and toward the glass
                                let away = simd_normalize(SIMD3(off.x, 0, off.y) / dd + SIMD3(0, 0, 0.6))
                                latOff += away * (near * min(1, dt * 8))
                                softNear = true; steered = true
                            }
                        }
                    }
                }
                // and out from under stone and wood: where the arms above the jaws or the board's upper half come within
                // 3 cm of the hardscape, the hand draws them away from it (sideways, mostly toward the room) before it
                // climbs on, as a person eases a board out from under a branch
                if step % 2 == 0 {
                    var push = SIMD3<Float>(repeating: 0)
                    func feel(_ p: SIMD3<Float>, _ r: Float) {
                        guard p.y < tank.height else { return }
                        let dd = hard(p)
                        guard dd < r + 3 else { return }
                        let e: Float = 0.6
                        var g = SIMD3<Float>(hard(p + SIMD3(e, 0, 0)) - dd, 0, hard(p + SIMD3(0, 0, e)) - dd)
                        g = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 0, 1)
                        push += (g + SIMD3(0, 0, 0.6)) * (r + 3 - dd)
                    }
                    let arm = frames0D
                    var sArm: Float = 2
                    while sArm < 80 { let p = Jout + arm * sArm + SIMD3(0, 4, 0); if p.y > tank.height { break }; feel(p, AquariumSleeveTongs.armWidth / 2 + 1); sArm += 3 }
                    for sm in samples where sm.p.y > 0 { feel(plate.x + plate.q.act(sm.p) + SIMD3(0, 4, 0), thick / 2) }
                    if simd_length(push) > 0 { push.y = 0; latOff += push * min(1, dt * 10); steered = true }
                }
                if hiY > fixture.yBottom - 45 {
                    let need = fixture.laneBack(3.5) - zmin
                    if need > 0 { latOff.z += need * k }
                }
                if zmax > -2.5 { latOff.z -= (zmax + 2.5) * k }
                if xmin < -tank.width / 2 + 2.5 { latOff.x += (-tank.width / 2 + 2.5 - xmin) * k }
                if xmax > tank.width / 2 - 2.5 { latOff.x -= (xmax - tank.width / 2 + 2.5) * k }
                // the wet board out of the water weighs on the hand: the tongs sag a little, then the hand corrects
                let of = outOfWater(plate)
                outFrac += (of - outFrac) * min(1, dt * 3)
                let sagT = 1.3 * outFrac * (1 - 0.6 * outFrac)
                sag += (sagT - sag) * min(1, dt * 4)
                // (corrections at a hand's pace: at most 9 cm/s sideways, so the hanging board is not dragged)
                let dl = latOff - latBefore
                let cap: Float = max(steered ? 16 : 9, v * 0.35) * dt
                steered = false
                if simd_length(dl) > cap { latOff = latBefore + dl * (cap / simd_length(dl)) }
                // the hand draws the tongs out a little along their own lean (15 percent; more dragged the hanging board so
                // fast that it tilted top-forward, its face turned down into the dark)
                let rise = liftY - anchor.y
                let lean = SIMD2<Float>(frames0D.x, frames0D.z) / max(0.5, frames0D.y) * 0.15
                target = SIMD3(anchor.x + lean.x * rise, liftY - sag, anchor.z + fwd + lean.y * rise) + latOff
                // done: the album and the jaws above the frame
                let low = cs.map(\.y).min() ?? 0
                if low > tank.height + 7 && Jout.y > tank.height + 10 { phase = .done }
            case .done:
                break
            }
            if phase == .done { break }
            // the follower
            let a = (target - J) * (wn * wn) - Jv * (2 * zeta * wn)
            Jv += a * dt
            J += Jv * dt
            JoutPrev = Jout
            Jout = J + m.wobble(t, wk)
            if phase == .close {
                // the pads centre themselves on the board as they close (the hand's sway across it is taken up by
                // the tongs' spring), and stay so
                corr = -n0 * (simd_dot(Jout - g0, n0) * ease(pt / tClose))
            }
            Jout += corr
            let vJ = (Jout - JoutPrev) / dt
            let aJ = (vJ - vPrev) / dt
            vPrev = vJ
            // --- the album
            if held {
                stepAlbum(&plate, gl: glLocal, from: JoutPrev, to: Jout, vJ: vJ, aJ: aJ, dt: dt,
                          twist: phase == .lift ? twistTarget(t, m, pt) : nil, basePen: basePen, basePos: basePos)
            } else if free {
                // the slip: it slides out of the jaws and falls back the few centimetres onto its foot, where it lay
                slipT += dt
                let aEff: Float = 981 * (1 - volume / mass)
                let dist = max(0.6, simd_length(slipFrom.x - x0) + half * 2 * qAngle(slipFrom.q.inverse * q0))
                let s = min(1, 0.5 * aEff * slipT * slipT / dist)
                plate.x = slipFrom.x + (x0 - slipFrom.x) * s
                plate.q = simd_slerp(slipFrom.q, q0, s)
                // (it lands on the gravel, not into it: the foot comes down onto the bed where it lay)
                if s < 1 {
                    var low: Float = 0
                    for (i, sm) in samples.enumerated() where sm.edge {
                        let p = plate.x + plate.q.act(sm.p)
                        let gap = p.y - thick / 2 - sand(p.x, p.z) + allowance(i, p, basePen, basePos)
                        low = min(low, gap)
                    }
                    plate.x.y -= low
                }
                if s >= 1 {
                    if slipLanded < 0 { slipLanded = pt }
                    // a small rock as it lands on its foot and settles back against its support
                    let since = slipT - (2 * dist / aEff).squareRoot()
                    let rock = 0.03 * sin(since * 13) * exp(-since * 5)
                    plate.q = simd_quatf(angle: rock, axis: simd_normalize(simd_cross(e0, n0))) * q0
                    plate.x = x0
                    if since > 0.7 { free = false; plate.q = q0; plate.x = x0 }
                }
                plate.w = .zero
            }
            // pads follow the board's edge (they swivel on their tips), the planned frame before the grip
            let padQ = held || free ? plate.q * simd_quatf(simd_float3x3(columns: (simd_normalize(simd_cross(c.eOut, SIMD3(0, 0, 1))), c.eOut, SIMD3(0, 0, 1)))) : gripFrame
            let f = Frame(j: Jout, d: d, open: open, padQ: padQ, ax: plate.x, aq: plate.q, phase: phase, held: held, free: free)
            // --- the checks (the tool at 60 Hz, the album every step it moves)
            if let why = toolFault(f) { return fail(why) }
            if !held && !free, let why = padsInAlbum(f) { return fail(why) }
            if held || free, let why = albumFault(f, basePen: basePen, basePos: basePos) { return fail(why) }
            recs.append(f)
        }
        frames = recs
        gl = glLocal
        livePen = basePen; livePos = basePos
        eOutL = c.eOut
        return true
    }

    /// The hand turns the tongs about the vertical a little as it lifts: the board's face eases toward the room and
    /// sways slowly (rad, the board's yaw it aims for).
    private func twistTarget(_ t: Float, _ m: Motion, _ pt: Float) -> Float {
        let n = q0.act(SIMD3(0, 0, 1))
        let yaw0 = atan2(n.x, n.z)
        let u = ease(pt / 3.0)
        return yaw0 * (1 - 0.55 * u) + 0.1 * sin(t * 0.8 + m.twistPhase) * u
    }

    // MARK: the album, a rigid plate hung from the jaws

    /// Mass samples over the plate (Simpson weights on a 5 x 5 grid: exact inertia for the square).
    private var samples: [(p: SIMD3<Float>, w: Float, edge: Bool)] = AquariumSleeveTongs.makeSamples(half: 23.5)
    /// The board's orientation when the jaws closed (the planner's): the long jaws hold it against turning in its own
    /// plane (round 3: gripped off centre it no longer swings round into a corner-down diamond, it sags a little,
    /// more in the air where it is heavier).
    private var gripQ = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
    static func makeSamples(half: Float) -> [(p: SIMD3<Float>, w: Float, edge: Bool)] {
        var out: [(p: SIMD3<Float>, w: Float, edge: Bool)] = []
        let c: [Float] = [-1, -0.5, 0, 0.5, 1], sw: [Float] = [1, 4, 2, 4, 1]
        for i in 0..<5 { for j in 0..<5 {
            out.append((SIMD3(c[i] * half, c[j] * half, 0), sw[i] * sw[j] / 144, i == 0 || i == 4 || j == 0 || j == 4))
        } }
        return out
    }

    private func corners(_ x: SIMD3<Float>, _ q: simd_quatf) -> [SIMD3<Float>] {
        [SIMD3<Float>(-half, -half, 0), SIMD3(half, -half, 0), SIMD3(half, half, 0), SIMD3(-half, half, 0)].map { x + q.act($0) }
    }

    /// How far below the bed, inside stone or wood, or through the glass the point `p` on the plate's mid-plane is
    /// (cm, positive inside), and the direction out.
    private func penetration(_ p: SIMD3<Float>) -> (Float, SIMD3<Float>) {
        let h = thick / 2
        var best: Float = -1e3, nrm = SIMD3<Float>(0, 1, 0)
        let s = sand(p.x, p.z) + h - p.y
        if s > best { best = s; nrm = SIMD3(0, 1, 0) }
        if p.y < tank.height {
            let dd = hard(p)
            if h - dd > best - 0.3 && dd < h + 0.4 {
                let pen = h - dd
                if pen > best {
                    let e: Float = 0.5
                    var g = SIMD3<Float>(hard(p + SIMD3(e, 0, 0)) - dd, hard(p + SIMD3(0, e, 0)) - dd, hard(p + SIMD3(0, 0, e)) - dd)
                    g = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 1, 0)
                    best = pen; nrm = g
                }
            }
            let gf = p.z + h + 0.2
            if gf > best { best = gf; nrm = SIMD3(0, 0, -1) }
            let gb = -tank.depth + h + 0.2 - p.z
            if gb > best { best = gb; nrm = SIMD3(0, 0, 1) }
            let gw = -tank.width / 2 + h + 0.2 - p.x
            if gw > best { best = gw; nrm = SIMD3(1, 0, 0) }
            let gr = p.x - (tank.width / 2 - h - 0.2)
            if gr > best { best = gr; nrm = SIMD3(-1, 0, 0) }
        }
        return (best, nrm)
    }

    /// The lowest sample's height over the bed (for "the weight comes on").
    private func footGap(_ pl: Plate) -> Float {
        var g: Float = 1e3
        for s in samples where s.edge { let p = pl.x + pl.q.act(s.p); g = min(g, p.y - sand(p.x, p.z)) }
        return g
    }

    private func outOfWater(_ pl: Plate) -> Float {
        var w: Float = 0
        for s in samples { if (pl.x + pl.q.act(s.p)).y > tank.waterline { w += s.w } }
        return w
    }

    /// 1 while the album is breaking the surface (some of it out, some in), else 0, eased.
    private func outFracCrossing(_ pl: Plate) -> Float {
        let o = outOfWater(pl)
        return o > 0.02 && o < 0.98 ? 1 : 0
    }

    /// One step of the plate about the grip (two substeps): the jaws move the grip from `from` to `to`; gravity less
    /// buoyancy, the inertia of the moving grip, the water's drag and added mass, the hand's twist, then contacts.
    private func stepAlbum(_ pl: inout Plate, gl: SIMD3<Float>, from: SIMD3<Float>, to: SIMD3<Float>, vJ: SIMD3<Float>, aJ: SIMD3<Float>,
                           dt: Float, twist: Float?, basePen: [Float], basePos: [SIMD3<Float>]) {
        let subs = 2
        let h = dt / Float(subs)
        let wl = tank.waterline
        let g: Float = 981
        let rhoW: Float = 1.0
        let sideLen = half * 2
        // added mass of the plate broadside (a disc of the same area, scaled down for the square's edges)
        let R = sideLen / Float.pi.squareRoot()
        let addedTotal: Float = 0.5 * (8.0 / 3.0) * rhoW * R * R * R
        let cn: Float = 1.6, ct: Float = 0.08
        let aClamp = simd_length(aJ) > 1500 ? aJ * (1500 / simd_length(aJ)) : aJ
        for k in 0..<subs {
            let G = from + (to - from) * (Float(k + 1) / Float(subs))
            let n = pl.q.act(SIMD3(0, 0, 1))
            var I = simd_float3x3()
            var tau = SIMD3<Float>(repeating: 0)
            var immAvg: Float = 0
            for s in samples {
                let r = pl.q.act(s.p - gl)
                let p = G + r
                let imm = max(0, min(1, (wl - p.y) / 1.0 + 0.5))
                immAvg += imm * s.w
                let mi = mass * s.w
                let ma = addedTotal * s.w * imm
                let r2 = simd_dot(r, r)
                I += simd_float3x3(diagonal: SIMD3(repeating: mi * r2)) - simd_float3x3(columns: (r * (mi * r.x), r * (mi * r.y), r * (mi * r.z)))
                let rn = simd_cross(r, n)
                I += simd_float3x3(columns: (rn * (ma * rn.x), rn * (ma * rn.y), rn * (ma * rn.z)))
                // forces
                var F = SIMD3<Float>(0, -mi * g + rhoW * volume * s.w * imm * g, 0)
                F -= aClamp * mi
                F -= n * (ma * simd_dot(aClamp, n))
                let v = vJ + simd_cross(pl.w, r)
                let vn = simd_dot(v, n)
                let area = sideLen * sideLen * s.w
                F -= n * (0.5 * rhoW * cn * area * vn * abs(vn) * imm)
                let vt = v - n * vn
                F -= vt * (0.5 * rhoW * ct * area * simd_length(vt) * imm)
                if s.edge {
                    // the edge ploughing sideways through the water (in-plane motion across it)
                    let pe = simd_length(vt)
                    F -= vt * (0.5 * rhoW * 1.2 * thick * sideLen * 0.2 * pe * imm)
                }
                tau += simd_cross(r, F)
            }
            // damping: the pads' friction (light: the swing in the air is a lightly damped pendulum) and, in the
            // water, a little more about the face's normal (the board turning in its own plane)
            let Inorm = max(1, (I.columns.0.x + I.columns.1.y + I.columns.2.z) / 3)
            // (round 3: heavier, the soaked board settles rather than swings: more friction in the long jaws)
            tau -= pl.w * (Inorm * (0.55 + 0.3 * immAvg))
            tau -= n * (simd_dot(pl.w, n) * Inorm * 0.5 * immAvg)
            // the long jaws against the board turning in its own plane: a stiff, well damped spring about the face's
            // normal back toward the angle it was gripped at
            do {
                var rq = pl.q * gripQ.inverse
                if rq.real < 0 { rq = simd_quatf(ix: -rq.imag.x, iy: -rq.imag.y, iz: -rq.imag.z, r: -rq.real) }
                let rv = rq.imag * 2
                let Inn = max(1, simd_dot(n, I * n))
                let kc: Float = 4.0e7
                let cc = 2 * 0.9 * (kc * Inn).squareRoot()
                tau -= n * (kc * simd_dot(rv, n) + cc * simd_dot(pl.w, n))
            }
            if let psi = twist {
                let nn = pl.q.act(SIMD3(0, 0, 1))
                if abs(nn.y) < 0.8 {
                    let yaw = atan2(nn.x, nn.z)
                    var dpsi = psi - yaw
                    while dpsi > .pi { dpsi -= 2 * .pi }
                    while dpsi < -.pi { dpsi += 2 * .pi }
                    let Y = SIMD3<Float>(0, 1, 0)
                    let Iyy = max(1, simd_dot(Y, I * Y))
                    tau += Y * (Iyy * (1.4 * 1.4 * dpsi - 2 * 0.8 * 1.4 * pl.w.y))
                }
            }
            let Iinv = I.inverse
            pl.w += (Iinv * tau) * h
            contacts(&pl, G: G, gl: gl, vJ: vJ, Iinv: Iinv, h: h, basePen: basePen, basePos: basePos)
            let wq = simd_quatf(ix: pl.w.x, iy: pl.w.y, iz: pl.w.z, r: 0)
            pl.q = simd_normalize(pl.q + (wq * pl.q) * (0.5 * h))
            pl.x = G - pl.q.act(gl)
            // position: rotate out of anything it still sinks into (about the grip)
            for _ in 0..<2 {
                var worst: Float = 0.03, wn = SIMD3<Float>(0, 1, 0), wr = SIMD3<Float>(0, -1, 0)
                for (i, s) in samples.enumerated() {
                    let r = pl.q.act(s.p - gl)
                    let p = G + r
                    let (pen0, nn) = penetration(p)
                    let pen = pen0 - allowance(i, p, basePen, basePos)
                    if pen > worst { worst = pen; wn = nn; wr = r }
                }
                guard worst > 0.03 else { break }
                let ax = simd_cross(wr, wn)
                let l = simd_length(ax)
                guard l > 2 else { break }
                pl.q = simd_normalize(simd_quatf(angle: (worst - 0.02) / l, axis: ax / l) * pl.q)
                pl.x = G - pl.q.act(gl)
            }
        }
    }

    /// What a sample may sink at its resting place (the resting pose itself sits a hair into the bed or its stone);
    /// gone once the sample has moved three centimetres.
    private func allowance(_ i: Int, _ p: SIMD3<Float>, _ basePen: [Float], _ basePos: [SIMD3<Float>]) -> Float {
        guard basePen[i] > 0 else { return 0 }
        let m = simd_length(p - basePos[i])
        return basePen[i] * max(0, 1 - m / 3)
    }

    /// Contacts as impulses on the plate's spin (the grip is held by the hand): no sample moves into the bed, stone,
    /// wood or glass; Coulomb friction where it touches (the foot drags out of the gravel).
    private func contacts(_ pl: inout Plate, G: SIMD3<Float>, gl: SIMD3<Float>, vJ: SIMD3<Float>, Iinv: simd_float3x3, h: Float,
                          basePen: [Float], basePos: [SIMD3<Float>]) {
        var list: [(r: SIMD3<Float>, n: SIMD3<Float>, pen: Float)] = []
        for (i, s) in samples.enumerated() {
            let r = pl.q.act(s.p - gl)
            let p = G + r
            let (pen0, nn) = penetration(p)
            let pen = pen0 - allowance(i, p, basePen, basePos)
            if pen > -0.05 { list.append((r, nn, pen)) }
        }
        guard !list.isEmpty else { return }
        let mu: Float = 0.45
        for _ in 0..<6 {
            for c in list {
                let v = vJ + simd_cross(pl.w, c.r)
                let vn = simd_dot(v, c.n)
                let bias = max(0, c.pen - 0.02) * 20
                guard vn < bias else { continue }
                let rn = simd_cross(c.r, c.n)
                let kk = simd_dot(c.n, simd_cross(Iinv * rn, c.r))
                guard kk > 1e-9 else { continue }
                let j = (bias - vn) / kk
                pl.w += (Iinv * rn) * j
                // friction
                let v2 = vJ + simd_cross(pl.w, c.r)
                var vt = v2 - c.n * simd_dot(v2, c.n)
                let vtl = simd_length(vt)
                if vtl > 1e-4 {
                    vt /= vtl
                    let rt = simd_cross(c.r, vt)
                    let kt = simd_dot(vt, simd_cross(Iinv * rt, c.r))
                    if kt > 1e-9 {
                        let jt = min(vtl / kt, mu * j)
                        pl.w -= (Iinv * rt) * jt
                    }
                }
            }
        }
        _ = h
    }

    // MARK: checks (shared by the plan and the live trace)

    /// The tool's points: the pads (centre and corners) and the arms (every 2.5 cm up to above the bar).
    private func toolPoints(_ f: Frame) -> [(SIMD3<Float>, Float, Bool)] {
        var out: [(SIMD3<Float>, Float, Bool)] = []
        let geo = AquariumTongsModel.layout(f, reach: reach)
        for pad in geo.pads {
            for v: Float in [-1, -0.5, 0, 0.5, 1] {
                for u: Float in [-1, 1] {
                    out.append((pad.c + pad.x * (u * AquariumSleeveTongs.padWidth * 0.45) + pad.y * (v * AquariumSleeveTongs.padLen * 0.46), 0.25, true))
                }
            }
        }
        for arm in geo.arms {
            var s: Float = 1.5
            while s < reach {
                let p = arm.e + arm.a * s
                if p.y > fixture.yTop + 14 && p.y > tank.height + 6 { break }
                out.append((p, AquariumSleeveTongs.armWidth / 2, false))
                s += 2.5
            }
        }
        return out
    }

    private func toolFault(_ f: Frame) -> String? {
        for (p, r, isPad) in toolPoints(f) {
            if fixture.intrusion(p, margin: r + 0.8) > 0 { return "the light bar" }
            guard p.y < tank.height else { continue }
            if p.z > -r - 0.2 || p.z < -tank.depth + r + 0.2 || abs(p.x) > tank.width / 2 - r - 0.2 { return "glass" }
            if p.y - sand(p.x, p.z) < r - 0.1 { return "gravel" }
            if hard(p) < r - 0.1 { return String(format: "stone or wood (%@ at %.0f %.0f %.0f, jaws %.0f %.0f %.0f)", isPad ? "pad" : "arm", p.x, p.y, p.z, f.j.x, f.j.y, f.j.z) }
            for (b, hgt, rad) in avoid where softStrict && p.y < b.y + hgt + r + 2 && p.y > b.y - 2 {
                if simd_length(SIMD2(p.x - b.x, p.z - b.z)) < rad + r + 1.5 { return "a coral or anemone" }
            }
            // the arms never through the album
            if !isPad {
                let l = f.aq.inverse.act(p - f.ax)
                if abs(l.x) < half + r * 0.5 && abs(l.y) < half + r * 0.5 && abs(l.z) < thick / 2 + r * 0.6 { return "an arm through the album" }
            }
        }
        return nil
    }

    /// Before the grip: the open pads never inside the board.
    private func padsInAlbum(_ f: Frame) -> String? {
        let geo = AquariumTongsModel.layout(f, reach: reach)
        for pad in geo.pads {
            for (u, v) in [(Float(0), Float(0)), (-1, -1), (1, -1), (-1, 1), (1, 1), (0, -0.5), (0, 0.5)] {
                let p = pad.c + pad.x * (u * AquariumSleeveTongs.padWidth * 0.45) + pad.y * (v * AquariumSleeveTongs.padLen * 0.46)
                let l = q0.inverse.act(p - x0)
                if abs(l.x) < half && abs(l.y) < half && abs(l.z) < thick / 2 + AquariumSleeveTongs.padThick / 2 - 0.12 { return "a jaw into the album" }
            }
        }
        return nil
    }

    private func albumFault(_ f: Frame, basePen: [Float], basePos: [SIMD3<Float>]) -> String? {
        for (i, s) in samples.enumerated() {
            let p = f.ax + f.aq.act(s.p)
            let pen = penetration(p).0 - allowance(i, p, basePen, basePos)
            // (the foot ploughs the loose gravel as it is dragged out of it: up to 8 mm is that, not a fault; stone,
            // wood and glass are held to 3.5 mm, the contacts' slop)
            let inBed = p.y - thick / 2 < sand(p.x, p.z) + 0.05
            if pen > (inBed ? (f.phase == .take ? plowTol : min(plowTol, 0.8)) : 0.35) { return String(format: "the album %.1f cm into %@", pen, inBed ? "the bed" : "stone, wood or glass") }
            if fixture.intrusion(p, margin: 0.5) > 0 { return "the album at the light bar" }
            // reef bodies: never deeper into one than it already stood at rest (it may have rested against a spine
            // radius or a crown)
            let rest = x0 + q0.act(s.p)
            if simd_length(p - rest) > 2 {
                for (b, hgt, rad) in avoid where softStrict && p.y < b.y + hgt && p.y > b.y - 1 {
                    let depth = rad - simd_length(SIMD2(p.x - b.x, p.z - b.z))
                    guard depth > 0 else { continue }
                    let restIn = rest.y < b.y + hgt && rest.y > b.y - 1
                    let restDepth = restIn ? rad - simd_length(SIMD2(rest.x - b.x, rest.z - b.z)) : -1
                    // (the take is a few centimetres of hand where the tentacles part round the board: 3 cm; the lift: 1 cm)
                    if depth > max(0, restDepth) + (f.phase == .lift ? 1.0 : 3.0) { return "the album through a coral or anemone" }
                }
            }
        }
        return nil
    }

    // MARK: the replay

    /// Advance to scene time `time` in fixed 1/120 s steps.
    func update(time: Float) {
        if pending { pickUp(at: time) }
        guard active else { if time > sceneTime { sceneTime = time }; return }
        let h: Float = 1.0 / 120
        if time < sceneTime { return }
        acc += time - sceneTime
        sceneTime = time
        var n = 0
        while acc >= h && n < 2400 && active {
            acc -= h; n += 1
            tick(h, now: sceneTime - acc)
        }
        if n == 2400 { acc = 0 }
    }

    private func tick(_ dt: Float, now: Float) {
        guard let s = album else { finish(now); return }
        clock += dt
        idx = min(frames.count - 1, idx + 1)
        let f = frames[idx]
        let fp = frames[max(0, idx - 1)]
        let b = s.body
        let prevX = b.x
        b.x = f.ax; b.q = f.aq
        // (round 7: the real velocity and spin, published to the animals in `movingObstacles` and to the plants)
        b.v = (f.ax - prevX) / dt
        var dq = f.aq * fp.aq.inverse
        if dq.real < 0 { dq = simd_quatf(ix: -dq.imag.x, iy: -dq.imag.y, iz: -dq.imag.z, r: -dq.real) }
        b.w = dq.imag * (2 / dt)
        checkLive(f, fp, b, dt: dt, now: now)
        effects(f, fp, s, dt: dt, now: now)
        // out of the top of the frame: done
        let lowY = corners(f.ax, f.aq).map(\.y).min() ?? 0
        if lowY > tank.waterline + 0.5 && albumHiddenTime < 0 { albumHiddenTime = now }
        // (round 6 trace: when the jaws leave the top of the frame and when the board's last corner does)
        let padLow = AquariumTongsModel.layout(f, reach: reach).pads.map { $0.c.y - AquariumSleeveTongs.padLen / 2 }.min() ?? f.j.y
        if jawsOutTime < 0 && f.held && padLow > tank.height + 3 { jawsOutTime = now; if trace { AquariumSleeveTongs.say(String(format: "  tongs: jaws out of the frame t=%.2f", now)) } }
        if lastOutTime < 0 && f.held && lowY > tank.height + 6 {
            lastOutTime = now
            if trace { AquariumSleeveTongs.say(String(format: "  tongs: board out of the frame t=%.2f (%.2f s after the jaws)", now, jawsOutTime >= 0 ? now - jawsOutTime : -1)) }
        }
        if idx >= frames.count - 1 {
            if lowY <= tank.height + 6 { cInView += 1; invariantFaults += 1; AquariumSleeveTongs.say(String(format: "Aquarium: INVARIANT the tongs ended with the album in view (t=%.2f)", now)) }
            finish(now)
        }
    }

    private func finish(_ now: Float) {
        albumOut = true
        active = false
        outTime = now
        let line = String(format: "Aquarium: tongs invariants: visit %d album %d (%@, grip %@ %.2f, side %@%@): moved-early %d, faster %d, grip-gap %d (max %.2f cm), tool-solid %d, album-solid %d, bar %d, in-view-at-end %d; visit %.2f s; planning %.1f ms off the frame, worst frame %.2f ms",
                          visits, album?.id ?? -1, style.rawValue, gripKind, gripFrac, side > 0 ? "right" : "left", slipPlanned ? ", slip" : "",
                          cMovedEarly, cFaster, cGripGap, maxGap, cToolSolid, cAlbumSolid, cBar, cInView, now - startTime, planMs, frameMs)
        if trace || log { AquariumSleeveTongs.say(line) }
        let faults = cMovedEarly + cFaster + cGripGap + cToolSolid + cAlbumSolid + cBar
        if faults > 0 { invariantFaults += faults; if !(trace || log) { AquariumSleeveTongs.say(line) } }
    }

    /// The trace (AQ_TONGS_TRACE=1): the invariants measured on what is actually published each step.
    private func checkLive(_ f: Frame, _ fp: Frame, _ b: AquariumSleeveBody, dt: Float, now: Float) {
        let grip = b.world(gl)
        let jv = simd_length(f.j - prevJ) / dt
        let gv = simd_length(grip - prevGrip) / dt
        if !f.held && !f.free && f.phase.rawValue < Phase.take.rawValue {
            if simd_length(b.x - x0) > 0.01 || qAngle(b.q.inverse * q0) > 0.002 { cMovedEarly += 1 }
        }
        if f.held {
            let gap = simd_length(grip - f.j)
            maxGap = max(maxGap, gap)
            if gap > 0.5 { cGripGap += 1 }
            if gv > jv + 1.0 { cFaster += 1 }
        }
        prevJ = f.j; prevGrip = grip
        guard trace else { return }
        if idx % 4 == 0 {
            if toolFault(f) != nil { cToolSolid += 1 }
            for p in corners(f.ax, f.aq) where fixture.intrusion(p, margin: 0) > 0 { cBar += 1; break }
            if (f.held || f.free) && livePen.count == samples.count, albumFault(f, basePen: livePen, basePos: livePos) != nil { cAlbumSolid += 1 }
        }
        traceClock -= dt
        if traceClock <= 0 {
            traceClock = 0.25
            AquariumSleeveTongs.say(String(format: "  tongs c=%5.2f %@ jaws (%5.1f %5.1f %5.1f) open %.1f album (%5.1f %5.1f %5.1f) up=(%5.2f %5.2f %5.2f) gap %.2f%@",
                         clock, "\(f.phase)", f.j.x, f.j.y, f.j.z, f.open, f.ax.x, f.ax.y, f.ax.z, b.up.x, b.up.y, b.up.z,
                         f.held ? simd_length(grip - f.j) : Float(-1), f.free ? " FREE" : ""))
        }
    }

    private func count(_ x: Float) -> Int {
        guard x > 0, x.isFinite else { return 0 }
        let n = floor(min(x, 60)); return Int(n) + (rng.unit() < x - n ? 1 : 0)
    }

    private func bubbleRadius() -> Float {
        let u = rng.unit()
        return u < 0.4 ? rng.range(0.02, 0.06) : (u < 0.78 ? rng.range(0.06, 0.16) : (u < 0.95 ? rng.range(0.16, 0.3) : rng.range(0.3, 0.5)))
    }

    /// Splashes, rings, bubbles, silt, drips: all from what the recorded step shows.
    private func effects(_ f: Frame, _ fp: Frame, _ s: AquariumSleeveDrop.Sleeve, dt: Float, now: Float) {
        let wl = tank.waterline
        let geo = AquariumTongsModel.layout(f, reach: reach)
        let vJ = (f.j - fp.j) / dt
        // the tips through the surface: a small splash, a few bubbles dragged down
        let tipY = geo.pads.map { $0.c.y - AquariumSleeveTongs.padLen * 0.5 }.min() ?? f.j.y
        if !tipsUnder && tipY < wl && vJ.y < 0 {
            tipsUnder = true
            splash(AquariumSplash(x: f.j.x, z: f.j.z, strength: 0.4, entering: true))
            disturb(SIMD3(f.j.x, wl - 2, f.j.z), 0.45)
            for _ in 0..<30 {
                drops.emit(p: SIMD3(f.j.x + rng.gauss() * 1.5, wl + 0.3, f.j.z + rng.gauss() * 1.0),
                           v: SIMD3(rng.gauss() * 14, rng.range(25, 70), rng.gauss() * 8), r: rng.range(0.18, 0.38))
            }
            for _ in 0..<36 {
                let pad = geo.pads[rng.unit() < 0.5 ? 0 : 1]
                bubble(pad.c + SIMD3(rng.gauss() * 0.4, -rng.range(0.5, 2.5), rng.gauss() * 0.4),
                       vJ * rng.range(0.2, 0.6) + SIMD3(rng.gauss(), rng.gauss(), rng.gauss()) * 3,
                       rng.unit() < 0.75 ? rng.range(0.02, 0.08) : rng.range(0.08, 0.2))
            }
        }
        if tipsUnder && tipsOutTime < 0 && tipY > wl + 0.3 { tipsOutTime = now }
        // where the arms cut the surface: small rings while they move
        rippleClock -= dt
        if rippleClock <= 0 {
            for arm in geo.arms where arm.e.y < wl && arm.a.y > 0.2 {
                let cut = arm.e + arm.a * ((wl - arm.e.y) / arm.a.y)
                let sp = simd_length(SIMD2(vJ.x, vJ.z))
                if sp > 2 || abs(vJ.y) > 5 {
                    rippleClock = 0.12
                    // (round 3: stronger rings, and the water the arm drags up beads and falls back where it cuts)
                    ripple(AquariumCaustics.Ripple(center: SIMD2(cut.x, cut.z), t0: now, amp: min(0.04, 0.012 + sp * 0.0012 + abs(vJ.y) * 0.0006),
                                                   k: 2.6, speed: 20, decay: 1.4, width: 1.3))
                    for _ in 0..<2 {
                        drops.emit(p: cut + SIMD3(rng.gauss() * 0.5, 0.4, rng.gauss() * 0.5),
                                   v: SIMD3(vJ.x * 0.5 + rng.gauss() * 4, max(4, vJ.y * 0.4) + rng.range(4, 16), vJ.z * 0.5 + rng.gauss() * 4), r: rng.range(0.16, 0.3))
                    }
                }
            }
        }
        // the wet arms and pads drip once out of the water
        if tipsOutTime >= 0 {
            let since = now - tipsOutTime
            toolDripCarry += 26 * exp(-since / 1.6) * dt
            while toolDripCarry >= 1 {
                toolDripCarry -= 1
                let pad = geo.pads[rng.unit() < 0.5 ? 0 : 1]
                let at = pad.c - pad.y * (AquariumSleeveTongs.padLen * 0.5) + SIMD3(rng.gauss() * 0.3, 0, rng.gauss() * 0.3)
                if at.y > wl + 0.3 { drops.emit(p: at, v: vJ * 0.8 + SIMD3(rng.gauss(), rng.range(-6, 0), rng.gauss()), r: rng.range(0.16, 0.3)) }
            }
        }
        // the album
        let b = s.body
        let cs = corners(f.ax, f.aq)
        var lo = 0
        for i in 1..<4 where cs[i].y < cs[lo].y { lo = i }
        let lp = cs[lo]
        let hiY = cs.map(\.y).max() ?? 0
        let gap = lp.y - sand(lp.x, lp.z)
        let onBed = gap < 1.0
        let sp = simd_length(b.v)
        // the foot dragging out of the gravel: puffs and a few grains
        siltClock -= dt
        if onBed && sp > 1.5 && siltClock <= 0 && lp.y < wl && (f.held || f.free) {
            siltClock = 0.08
            let out = simd_normalize(SIMD3(b.v.x, 0, b.v.z) + SIMD3(1e-3, 0, 0))
            siltPuff(SIMD3(lp.x, sand(lp.x, lp.z) + 0.5, lp.z), out * min(8, sp * 0.5) + SIMD3(0, rng.range(0.5, 2.5), 0), rng.range(1.0, 2.2), min(0.6, 0.15 + sp / 40))
            if rng.unit() < 0.45 { grains(SIMD3(lp.x, sand(lp.x, lp.z), lp.z), out, sp * 0.4, 1) }
        }
        if footOnBed && !onBed && f.held {
            // off the bed: the water rushes in under the edge; the air trapped under it escapes from where it lay
            if !leftBed {
                leftBed = true; leftBedTime = now
                let along = footLine.1 - footLine.0
                var nh = SIMD3<Float>(b.normal.x, 0, b.normal.z); nh = simd_length(nh) > 0.1 ? simd_normalize(nh) : SIMD3(0, 0, 1)
                for _ in 0..<70 {
                    let at = footLine.0 + along * rng.unit() + nh * rng.range(-3, 4) + SIMD3(0, rng.range(0.2, 1.5), 0)
                    bubble(at, SIMD3(rng.gauss() * 2.5, rng.range(3, 12), rng.gauss() * 2.5), bubbleRadius())
                }
                siltImpact(footLine.0, footLine.1, nh, 0.5)
                disturb(lp, 0.35)
            }
        }
        footOnBed = onBed
        if leftBed {
            let since = now - leftBedTime
            trickleCarry += 45 * exp(-since / 1.6) * dt
            while trickleCarry >= 1 {
                trickleCarry -= 1
                let along = footLine.1 - footLine.0
                let at = footLine.0 + along * rng.unit()
                bubble(SIMD3(at.x, sand(at.x, at.z) + 0.3, at.z), SIMD3(rng.gauss() * 1.5, rng.range(2, 8), rng.gauss() * 1.5),
                       rng.unit() < 0.6 ? rng.range(0.03, 0.09) : rng.range(0.09, 0.25))
            }
        }
        // the slip: it lands back on its foot
        if f.free && !fp.free { wasFree = true }
        if wasFree && f.free && simd_length(f.ax - x0) < 0.08 {
            // it lands back on its foot: a jolt of silt and grains along the edge it lands on
            wasFree = false
            var nh = SIMD3<Float>(b.normal.x, 0, b.normal.z); nh = simd_length(nh) > 0.1 ? simd_normalize(nh) : SIMD3(0, 0, 1)
            siltImpact(footLine.0, footLine.1, nh, 0.9)
            grains((footLine.0 + footLine.1) * 0.5, nh, 12, 9)
            disturb(x0, 0.6)
            leftBed = false; footOnBed = true
        }
        // the surface (round 3: the drops were 1 to 3 mm, under a pixel at the TV's 900p, and the drips came only from a
        // corner already out of the water, so nothing showed while it crossed). Drops of 2 to 5 mm now: a sheet off the
        // board along its waterline while it crosses, a crown as its top edge breaks out and a bigger one as its last
        // corner leaves, then a stream off the lowest corner that thins to drips; each drop that falls back rings
        if f.held && !crossedTop && hiY > wl && b.v.y > 0 {
            crossedTop = true
            let top = cs.max { $0.y < $1.y }!
            splash(AquariumSplash(x: top.x, z: top.z, strength: 0.75, entering: false))
            for _ in 0..<60 {
                let at = SIMD3<Float>(top.x + rng.gauss() * 4, wl + rng.range(0.2, 1.0), top.z + rng.gauss() * 1.5)
                drops.emit(p: at, v: SIMD3(rng.gauss() * 18, b.v.y + rng.range(15, 55), rng.gauss() * 10), r: rng.range(0.28, 0.6))
            }
        }
        if crossedTop && !crossedAll && lp.y > wl {
            crossedAll = true
            splash(AquariumSplash(x: lp.x, z: lp.z, strength: 1.0, entering: false))
            disturb(SIMD3(lp.x, wl - 2, lp.z), 0.6)
            plume(SIMD3(lp.x, wl - 1.0, lp.z), b.right, half * 0.8, SIMD3(0, -18, 0), 60)
            for k in 0..<80 {
                let a = Float(k) / 80 * 2 * .pi
                drops.emit(p: SIMD3(lp.x + cos(a) * 1.5, wl + 0.3, lp.z + sin(a) * 1.2),
                           v: SIMD3(cos(a) * rng.range(15, 45), rng.range(40, 105), sin(a) * rng.range(10, 30)), r: rng.range(0.3, 0.65))
            }
        }
        if f.held && hiY > wl {
            if lp.y < wl {
                // crossing: the board's waterline (where its edges cut the surface), water sheeting off both faces
                var cut: [SIMD3<Float>] = []
                for k in 0..<4 {
                    let a = cs[k], c = cs[(k + 1) % 4]
                    if (a.y - wl) * (c.y - wl) < 0 { cut.append(a + (c - a) * ((wl - a.y) / (c.y - a.y))) }
                }
                if cut.count >= 2 {
                    // water running down the face that is out: streaks over its whole wet height, falling back in
                    let wetH = max(1, hiY - wl)
                    dripCarry += 520 * dt
                    while dripCarry >= 1 {
                        dripCarry -= 1
                        let h = wetH * pow(rng.unit(), 1.6) * 0.85 + 0.3
                        let up = b.up
                        let along = simd_length(SIMD2(up.x, up.z)) < 2 ? up : SIMD3<Float>(0, 1, 0)
                        let at = cut[0] + (cut[1] - cut[0]) * rng.unit() + along * (h / max(0.3, along.y)) + b.normal * (rng.unit() < 0.5 ? 0.4 : -0.4)
                        guard at.y > wl + 0.2 else { continue }
                        drops.emit(p: at, v: b.v * 0.95 - along * rng.range(25, 70) + SIMD3(rng.gauss() * 2, 0, rng.gauss() * 2), r: rng.range(0.25, 0.5))
                    }
                }
            } else {
                // out: a stream off the lowest corner, thinning to drips
                let outFor = max(0, lp.y - wl)
                let rate: Float = 240 * exp(-outFor / 9) + 14
                dripCarry += rate * dt
                while dripCarry >= 1 {
                    dripCarry -= 1
                    let at = lp + SIMD3(rng.gauss() * 0.25, -0.2, rng.gauss() * 0.25)
                    drops.emit(p: at, v: b.v * rng.range(0.85, 1.0) + SIMD3(rng.gauss() * 1.5, rng.range(-6, 0), rng.gauss() * 1.5),
                               r: rate > 60 ? rng.range(0.3, 0.6) : rng.range(0.32, 0.55))
                }
            }
        }
        // the water feels the album moving
        if f.held && sp > 8 && lp.y < wl && Int(clock * 120) % 18 == 0 { disturb(b.x, 0.5) }
    }

    // MARK: published

    private var current: Frame? { active && idx < frames.count ? frames[idx] : nil }

    /// What the fish read (the net's contract): the jaws as a small hoop while they come in, the album as the hoop
    /// once it is held (like the pull). nil when nothing of the visit is under water.
    var state: AquariumNetState? {
        guard let f = current else { return nil }
        let fp = frames[max(0, idx - 1)]
        let v = (f.j - fp.j) * 120
        let pt = Float(idx) / 120
        if f.held || f.free {
            guard f.ax.y - half < tank.waterline else { return nil }
            let av = (f.ax - fp.ax) * 120
            return AquariumNetState(phase: f.phase == .lift ? .lifting : .scooping, phaseTime: pt, hoopCenter: f.ax, hoopOrientation: f.aq,
                                    hoopHalf: SIMD2(half, half), bagDepth: 2, velocity: av, catchPlan: .none, releaseTime: 0)
        }
        guard f.j.y - 3 < tank.waterline + 2 else { return nil }
        return AquariumNetState(phase: f.phase == .approach ? .entering : .reaching, phaseTime: pt, hoopCenter: f.j, hoopOrientation: f.padQ,
                                hoopHalf: SIMD2(1.5, 2.5), bagDepth: 1, velocity: v, catchPlan: .none, releaseTime: 0)
    }

    /// The jaws and the arms' wet length as moving obstacles (the album itself is published with the sleeves).
    var obstacles: [AquariumMovingObstacle] {
        guard let f = current else { return [] }
        let fp = frames[max(0, idx - 1)]
        let v = (f.j - fp.j) * 120
        let wl = tank.waterline
        guard f.j.y - 3 < wl else { return [] }
        var out = [AquariumMovingObstacle(center: f.j - f.padQ.act(SIMD3(0, 1.2, 0)), orientation: f.padQ,
                                          half: SIMD3(1.6, 2.2, f.open / 2 + 0.8), velocity: v, falling: true)]
        let d = f.d
        if d.y > 0.2 {
            let len = max(0, (wl - f.j.y) / d.y)
            if len > 1 {
                let c = f.j + d * (len / 2)
                let y = d, xx = simd_normalize(simd_cross(y, SIMD3(0, 0, 1)) + SIMD3(1e-4, 0, 0))
                let z = simd_cross(xx, y)
                out.append(AquariumMovingObstacle(center: c, orientation: simd_quatf(simd_float3x3(columns: (xx, y, z))),
                                                  half: SIMD3(1.0, len / 2, f.open / 2 + 0.8), velocity: v, falling: true))
            }
        }
        return out
    }

    /// The plants bend away from the jaws and the arms.
    /// Round 3 (a leaf came out of the lifted board's face): while the board is held, the leaves are parted ahead of it.
    /// The TV gives the plants four pusher slots, taken by the biggest and fastest pushers: one at the board's leading
    /// edge, a quarter of a second ahead along its motion, and one over the whole board, both bigger than the four quarter
    /// pushers the sleeve publishes, so they win the slots while it moves.
    var pushers: [AquariumPlantPusher] {
        guard let f = current else { return [] }
        let fp = frames[max(0, idx - 1)]
        let v = (f.j - fp.j) * 120
        if f.held || f.free {
            guard f.ax.y - half < tank.waterline else { return [] }
            let av = (f.ax - fp.ax) * 120
            let sp = simd_length(av)
            let dir = sp > 1 ? av / sp : SIMD3<Float>(0, 1, 0)
            // the board's point furthest along its motion
            let cs = corners(f.ax, f.aq)
            let lead = cs.max { simd_dot($0 - f.ax, dir) < simd_dot($1 - f.ax, dir) } ?? f.ax
            let mid = (lead + f.ax) * 0.5
            return [AquariumPlantPusher(position: mid + av * 0.25, radius: half * 1.0 + 4, velocity: av),
                    AquariumPlantPusher(position: f.ax + av * 0.15, radius: half * 1.15 + 3, velocity: av)]
        }
        guard f.j.y - 3 < tank.waterline else { return [] }
        return [AquariumPlantPusher(position: f.j, radius: 4.5, velocity: v),
                AquariumPlantPusher(position: f.j + f.d * 10, radius: 3, velocity: v)]
    }

    /// Clear for the new album: the old one has left the frame (and a beat after). Fallback 25 s.
    func clearForDrop(targetX: Float?) -> Bool {
        if pending { return false }
        if active && sceneTime - startTime > 25 {
            if !clearedInView { clearedInView = true; invariantFaults += 1; AquariumSleeveTongs.say("Aquarium: INVARIANT the tongs let the next album go with the old one in view") }
            return true
        }
        guard active || outTime >= 0 else { return true }
        return !active && sceneTime - outTime > 0.6
    }

    // MARK: visuals

    func updateVisuals(_ scene: AquariumScene) {
        guard let m = model else { return }
        m.followLight(scene)
        if let f = current { m.show(AquariumTongsModel.layout(f, reach: reach)) } else { m.park() }
    }
}
