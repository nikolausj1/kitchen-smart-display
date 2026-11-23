import Foundation
import simd

// Albumfish: how every animal reacts to the album coming and going. ONE helper that every brain reads, so a song change
// looks like something real was dropped into a real tank:
//
// - something breaks the surface (the album going in, the old one being lifted out, a tool coming in): the animals near
//   it startle within a fraction of a second (a C-start and a burst away from that side), the ones across the tank turn
//   or twitch, and how hard depends on the distance, on how violent the event was and on the species' temperament;
// - while a board (or a tool) moves, everybody keeps a berth from where it will be over the next ~0.6 s, so they clear
//   its path ahead of time instead of being shoved aside by it;
// - afterwards the fear fades on the species' own clock (5 to 20 s); curious kinds come over to look at the new board,
//   bottom animals freeze or tuck in instead of bolting, a lionfish or a moray hardly bothers.
//
// THE CONTRACT for whoever moves the album (the sleeve, the exit tool, the net), all already in `AquariumScene`:
// - `sleeveObstacles` (from `movingObstacles` without `animal` boxes): every board and tool in the water as a box with its
//   `velocity` (cm/s) and `falling` = true while it moves. A moving box with |velocity| > 3 cm/s is a threat: its swept
//   path (centre + velocity * t, t up to 0.6 s) is kept clear. A resting box (velocity ~0) that turns up in a new place
//   is "the new album": curious animals inspect it.
// - `disturb(_:)` (or `splashes`, which the sleeve turns into disturbances): any disturbance with no `glassTap` and
//   strength >= 0.5 is an album event (entry 1.0, landing ~0.75, lifted out ~0.7, net hoop ~0.6). Events within 1.2 s
//   and 45 cm of each other are one event (a tool that raises a disturbance every 0.15 s is one scare, not twenty).
//   Animals' own splashes (0.05 to 0.45) and glass knocks are not album events.
//
// Per frame: the first brain to ask refreshes the shared state (new events, the moving boards, the newest resting board).
// Per animal: a handful of box distances at 30 Hz while something moves, nothing at all when the tank is quiet.
//
// Env: AQ_ALBUM_FEAR=0 keeps everything measured but changes no behaviour (for before/after counts);
// AQ_ALBUM_FEAR_TRACE=1 prints, per song change, the peak flee speed (body lengths/s) and the time back to normal per kind,
// and the frames in which any animal was inside a moving board or pushed by contact with one.

/// How one kind of animal takes a fright.
struct FishTemperament {
    enum Style { case bolt, freeze, tuck }
    /// cm from a violence-1 event (the album going in) inside which it startles; out to twice that it only turns or twitches.
    var startleRadius: Float
    /// Peak flee speed, body lengths per second.
    var burstBL: Float
    /// cm kept between its body and a moving board's path (plus half a body length).
    var berth: Float
    /// Seconds for the fright to fade (to about 5 percent).
    var returnTime: Float
    /// 0...1: chance it comes over to look at the new board once calm.
    var curiosity: Float
    var style: Style = .bolt
    /// How much a flee from a surface event heads down (0 level).
    var dive: Float = 0.25
    /// Round 3: how firmly it drifts off the next album's planned way down and landing spot (1 the slow animals, gently
    /// everyone else).
    var planAvoid: Float = 0.35

    /// Per species (keys are the species / community ids).
    static func named(_ id: String) -> FishTemperament {
        var t = base(id)
        if ["lionfish", "moray", "puffer", "pleco", "corydoras", "crayfish", "shrimp", "snail", "mandarin", "discus", "angelfish", "gourami", "silverdollar", "clownloach", "kuhli", "betta"].contains(id) { t.planAvoid = 1 }
        return t
    }

    private static func base(_ id: String) -> FishTemperament {
        switch id {
        // small schooling fish: startle far, burst hard, shy ones come back last (the school's own fear clock does the rest)
        case "tetra", "cardinal", "cardinaltetra": return .init(startleRadius: 70, burstBL: 10, berth: 12, returnTime: 15, curiosity: 0)
        case "rummynose": return .init(startleRadius: 70, burstBL: 10, berth: 12, returnTime: 16, curiosity: 0)
        case "harlequin": return .init(startleRadius: 65, burstBL: 10, berth: 12, returnTime: 13, curiosity: 0)
        case "tigerbarb": return .init(startleRadius: 50, burstBL: 9, berth: 10, returnTime: 7, curiosity: 0.45)
        case "zebradanio": return .init(startleRadius: 62, burstBL: 11, berth: 12, returnTime: 8, curiosity: 0.2, dive: 0.4)
        case "hatchet": return .init(startleRadius: 70, burstBL: 11, berth: 12, returnTime: 12, curiosity: 0, dive: 0.1)
        case "chromis": return .init(startleRadius: 60, burstBL: 9, berth: 12, returnTime: 10, curiosity: 0.1)
        // mid-size and big fish
        case "ram": return .init(startleRadius: 42, burstBL: 7, berth: 10, returnTime: 8, curiosity: 0.35, dive: 0)
        case "silverdollar": return .init(startleRadius: 72, burstBL: 5.5, berth: 14, returnTime: 15, curiosity: 0)
        case "discus": return .init(startleRadius: 60, burstBL: 3.5, berth: 14, returnTime: 16, curiosity: 0.1)
        case "angelfish": return .init(startleRadius: 55, burstBL: 3.2, berth: 14, returnTime: 12, curiosity: 0.35)
        case "gourami": return .init(startleRadius: 50, burstBL: 3.2, berth: 12, returnTime: 10, curiosity: 0.4)
        case "betta": return .init(startleRadius: 38, burstBL: 3.5, berth: 12, returnTime: 5, curiosity: 0.85, dive: 0.15)
        case "archerfish": return .init(startleRadius: 55, burstBL: 5, berth: 12, returnTime: 8, curiosity: 0.5, dive: 0.3)
        case "puffer": return .init(startleRadius: 38, burstBL: 2.5, berth: 12, returnTime: 5, curiosity: 0.95, dive: 0.1)
        case "clownloach": return .init(startleRadius: 40, burstBL: 6, berth: 10, returnTime: 7, curiosity: 0.75, dive: 0)
        case "kuhli": return .init(startleRadius: 35, burstBL: 4, berth: 8, returnTime: 9, curiosity: 0.2, style: .tuck, dive: 0)
        // reef
        case "bluetang": return .init(startleRadius: 55, burstBL: 4.5, berth: 14, returnTime: 7, curiosity: 0.7, dive: 0.15)
        case "yellowtang": return .init(startleRadius: 55, burstBL: 4.5, berth: 14, returnTime: 7, curiosity: 0.6, dive: 0.15)
        case "royalgramma": return .init(startleRadius: 40, burstBL: 5, berth: 10, returnTime: 8, curiosity: 0.3, dive: 0)
        case "clownfish": return .init(startleRadius: 45, burstBL: 5, berth: 10, returnTime: 6, curiosity: 0.2, dive: 0)
        case "mandarin": return .init(startleRadius: 30, burstBL: 2.5, berth: 8, returnTime: 6, curiosity: 0.1, style: .freeze, dive: 0)
        case "lionfish": return .init(startleRadius: 18, burstBL: 1.5, berth: 10, returnTime: 3, curiosity: 0.1, dive: 0)
        case "moray": return .init(startleRadius: 15, burstBL: 1, berth: 8, returnTime: 3, curiosity: 0.05, style: .tuck, dive: 0)
        // bottom and glass animals: freeze, tuck in or scuttle off; never a bolt across the tank
        case "pleco": return .init(startleRadius: 40, burstBL: 2, berth: 8, returnTime: 10, curiosity: 0, style: .freeze, dive: 0)
        case "corydoras": return .init(startleRadius: 40, burstBL: 4, berth: 8, returnTime: 8, curiosity: 0.3, style: .freeze, dive: 0)
        case "crayfish": return .init(startleRadius: 30, burstBL: 2, berth: 8, returnTime: 7, curiosity: 0.6, style: .tuck, dive: 0)
        case "shrimp": return .init(startleRadius: 35, burstBL: 3, berth: 6, returnTime: 6, curiosity: 0.2, style: .freeze, dive: 0)
        case "snail": return .init(startleRadius: 25, burstBL: 0, berth: 4, returnTime: 12, curiosity: 0, style: .tuck, dive: 0)
        default: return .init(startleRadius: 50, burstBL: 6, berth: 12, returnTime: 10, curiosity: 0.2)
        }
    }
}

/// One animal's own memory of the album: carried by its brain (one stored value per animal).
struct FishAlbumFearState {
    /// 0...1 how frightened it is by the album (fades on the temperament's clock).
    var fear: Float = 0
    /// Which way it flees (unit, mostly level).
    var fleeDir = SIMD3<Float>(1, 0, 0)
    /// Seconds it stays frozen (freeze / tuck styles).
    var freeze: Float = 0
    /// How hard it is keeping out of a moving board's path (0...1), and which way.
    var berth: Float = 0
    var berthDir = SIMD3<Float>(1, 0, 0)
    /// Round 2, looming: how hard it is moving out from under a board held above the water (0...1), and which way.
    var loom: Float = 0
    var loomDir = SIMD3<Float>(1, 0, 0)
    fileprivate var berthKick: Double = -10
    /// Round 3: how far inside the next album's planned corridor or landing spot it is (0...1), and the way out.
    var avoid: Float = 0
    var avoidDir = SIMD3<Float>(1, 0, 0)
    /// A startle to play now (the brain's C-start): world yaw to flee along, strength. Consumed by the brain.
    var startle: (yaw: Float, strength: Float)?
    /// Where it goes to look at the new board (nil: not now).
    var inspect: SIMD3<Float>?
    fileprivate var seenEvent = -1
    fileprivate var lastT: Double = -1
    fileprivate var lastAssess: Double = -1
    fileprivate var plannedRest = -1
    fileprivate var inspectFrom: Double = 0
    fileprivate var inspectTo: Double = 0
    fileprivate var inspectSide: SIMD2<Float> = .zero
    fileprivate var darted: Double = -10
    fileprivate let salt: UInt32
    fileprivate var wasFleeing = false
    init(salt: Int) { self.salt = UInt32(truncatingIfNeeded: salt &* 2654435761 &+ 0x9e37) }
    init(label: String) { self.init(salt: FishPanic.id(label)) }
    fileprivate func hash(_ a: Int, _ b: UInt32 = 0) -> Float {
        var h = salt ^ UInt32(truncatingIfNeeded: a &* 0x27d4eb2d) ^ (b &* 0x165667b1)
        h ^= h >> 15; h = h &* 0x2c1b3c6d; h ^= h >> 12; h = h &* 0x297a2d39; h ^= h >> 15
        return Float(h & 0xffffff) / Float(0xffffff)
    }
    var calm: Bool { fear < 0.05 && berth < 0.02 && freeze <= 0 && loom < 0.02 && avoid < 0.02 }
}

final class FishAlbumFear {
    static let enabled = ProcessInfo.processInfo.environment["AQ_ALBUM_FEAR"] != "0"
    static let trace = ProcessInfo.processInfo.environment["AQ_ALBUM_FEAR_TRACE"] != nil

    struct Event { var id: Int; var time: Double; var position: SIMD3<Float>; var violence: Float; var hab: Float; var last: Double }

    private weak var scene: AquariumScene?
    private(set) var now: Double = -1
    private(set) var events: [Event] = []
    private var nextEvent = 0
    private var lastDisturb: Double = -1
    private var lastMajor: Double = -1000
    private(set) var boards: [AquariumMovingObstacle] = []
    /// Each moving board's acceleration (from the last frame): a board let go above the water speeds up for a few tenths
    /// of a second, and a straight-line guess of its path put it far short of where it really went.
    private(set) var boardAcc: [SIMD3<Float>] = []
    private var lastBoards: [AquariumMovingObstacle] = []
    /// Round 2: boards in view above the water (the new album held before it is let go): their lowest point is above
    /// the waterline. Fish under one move off to the side before it comes down.
    private(set) var looming: [(o: AquariumMovingObstacle, since: Double)] = []
    /// The newest board to come to rest (the new album) and when.
    private(set) var rest: AquariumMovingObstacle?
    private(set) var restTime: Double = -1000
    private(set) var restID = 0
    private var restCenters: [SIMD3<Float>] = []
    private var wasMoving = false
    private var lastFrameTime: Double = 0
    /// The last time something broke the surface (an album going in or coming out) and how hard: for a few seconds the
    /// fish near the top go down out of the way (they dive after a splash; the next board comes in from up there).
    private(set) var surfaceTime: Double = -100
    private(set) var surfaceK: Float = 0
    /// Round 3: the next album's plan, published by the sleeve from the moment it is planned (several seconds before it is
    /// held over the water): its release point and rest pose. Kept until that board has come to rest.
    struct Plan { var release: SIMD3<Float>; var rest: SIMD3<Float>; var q: simd_quatf; var half: SIMD3<Float> }
    private(set) var plan: Plan?
    private var planWasLive = false
    /// Round 5: how far p is from the next album's planned way down or landing pose (cm; 1e4 with no plan). For brains
    /// that pick their own goals (the lionfish's hover and rest spots): do not choose one there.
    func planClearance(_ p: SIMD3<Float>) -> Float {
        guard let pl = plan, let sc = scene else { return 1e4 }
        let a = SIMD3<Float>(pl.release.x, min(pl.release.y, sc.tank.waterline), pl.release.z), ab = pl.rest - a
        let u0 = max(0, min(1, simd_dot(p - a, ab) / max(1e-3, simd_length_squared(ab))))
        var d: Float = 1e4
        for du: Float in [-0.12, 0, 0.12] {
            let bx = AquariumMovingObstacle(center: a + ab * max(0, min(1, u0 + du)), orientation: pl.q, half: pl.half, velocity: .zero, falling: false)
            d = min(d, bx.distance(to: p))
        }
        return d
    }
    /// Round 6: is p in the wedge behind a resting board (between its back face and the rock it leans on, where its lean
    /// or the tongs' first tug would close on a body), for an animal of length L? Returns how deep (0...1) and the way out
    /// (along the board, to its nearer side edge).
    func wedge(_ p: SIMD3<Float>, L: Float) -> (w: Float, out: SIMD3<Float>) {
        guard let sc = scene else { return (0, .zero) }
        var best: Float = 0, out = SIMD3<Float>.zero
        for o in sc.sleeveObstacles where !o.falling && simd_length(o.velocity) < 1 {
            let q = o.orientation.inverse.act(p - o.center)
            let n = o.orientation.act(SIMD3<Float>(0, 0, 1))
            let backSign: Float = n.z < 0 ? 1 : -1                 // (the face turned to the back of the tank, toward the rock)
            let zb = q.z * backSign
            let depth: Float = 22 + 0.4 * L
            let hx = o.half.x + 0.4 * L, hy = o.half.y + 0.25 * L
            guard zb > -0.3 * L, zb < depth, abs(q.y) < hy else { continue }
            let side = hx - abs(q.x)                                // (how far in from the nearer side edge)
            guard side > -6 else { continue }
            let w = min(1, (side + 6) / 12)
            if w > best {
                best = w
                var ax = o.orientation.act(SIMD3<Float>(1, 0, 0)); ax.y = 0
                ax = simd_length(ax) > 1e-3 ? simd_normalize(ax) : SIMD3(1, 0, 0)
                out = ax * (q.x >= 0 ? 1 : -1)
                let tk = sc.tank
                if abs(p.x + out.x * 30) > tk.width / 2 - 0.5 * L { out = -out }
            }
        }
        return (best, out)
    }
    private var bigInCorridorAt: Double = -100
    /// Round 5, for the sleeve's release gate: no animal longer than about 8 cm has its body (with its fans) in or within
    /// 2 cm of the planned way down or the landing spot (as of the last 0.15 s).
    func corridorClear() -> Bool { now - bigInCorridorAt > 0.15 }
    func publishPlan(_ p: Plan?, time: Double) {
        if let p { plan = p; planWasLive = true; return }
        // launched (no longer pending): keep it until the board has landed
        if planWasLive, let pl = plan {
            let landed = (scene?.sleeveObstacles ?? []).contains { simd_length($0.center - pl.rest) < 12 && simd_length($0.velocity) < 2 }
            if landed { plan = nil; planWasLive = false }
        }
    }
    /// Something is going on (an event in the last 25 s, a board moving, a new board resting for under 25 s).
    private(set) var active = false

    private init(scene: AquariumScene) { self.scene = scene }

    // MARK: one per scene

    private static var registry: [ObjectIdentifier: FishAlbumFear] = [:]
    private static let lock = NSLock()
    static func of(_ scene: AquariumScene?) -> FishAlbumFear? {
        guard let scene else { return nil }
        lock.lock(); defer { lock.unlock() }
        let k = ObjectIdentifier(scene)
        if let f = registry[k], f.scene === scene { return f }
        registry = registry.filter { $0.value.scene != nil }
        let f = FishAlbumFear(scene: scene)
        registry[k] = f
        return f
    }

    /// Bring the shared state up to `time` (cheap after the first call in a frame).
    func refresh(_ time: Double) {
        guard time != now, let sc = scene else { return }
        if time < now { events.removeAll(); lastDisturb = -1; restCenters.removeAll(); rest = nil; restTime = -1000 }
        now = time
        Self.frameTick(time)
        // new album events from the scene's disturbances
        for d in sc.disturbances where d.time > lastDisturb && d.time <= time {
            lastDisturb = max(lastDisturb, d.time)
            guard d.glassTap == nil else { continue }
            // (round 4: the tongs going in (0.4 to 0.5) is a mild event when a tool or board is on the move near it: a
            // brisk turn away for the nearest fish, no panic)
            var dd = d
            if d.strength < 0.5 {
                guard d.strength >= 0.4, sc.sleeveObstacles.contains(where: { simd_length($0.velocity) > 3 && $0.distance(to: d.position) < 40 }) else { continue }
                dd.strength = d.strength * 0.6
            }
            let d = dd
            if d.position.y > sc.tank.waterline - 15 {
                surfaceK = (d.time - surfaceTime < 4 ? max(surfaceK, d.strength) : d.strength) * (d.time - lastMajor < 60 ? 0.8 : 1)
                surfaceTime = d.time
            }
            if let i = events.lastIndex(where: { d.time - $0.last < 1.2 && simd_length($0.position - d.position) < 45 }) {
                events[i].position = d.position; events[i].violence = max(events[i].violence, d.strength); events[i].last = d.time
                continue
            }
            // habituation: a tank that had a scare under a minute ago reacts less (a review clip's song every 20 s is not a
            // whole-tank panic each time; a song every three minutes gets the full fright)
            let gap = d.time - lastMajor
            let hab: Float = gap < 6 ? 0.85 : 1 - 0.45 * Float(exp(-gap / 45))
            if gap >= 6 { lastMajor = d.time }
            events.append(Event(id: nextEvent, time: d.time, position: d.position, violence: min(1, d.strength), hab: hab, last: d.time))
            nextEvent += 1
            Self.episodeEvent(time: d.time, quietBefore: gap)
        }
        events.removeAll { time - $0.time > 25 }
        // the boards on the move, and the newest board to come to rest
        boards.removeAll(keepingCapacity: true)
        var moving = false
        var loomNow: [(o: AquariumMovingObstacle, since: Double)] = []
        for o in sc.sleeveObstacles {
            let v = simd_length(o.velocity)
            var low: Float = 1e4
            for k in 0..<8 {
                let cn = SIMD3<Float>(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1) * o.half
                low = min(low, o.center.y + o.orientation.act(cn).y)
            }
            if low > sc.tank.waterline {
                let since = looming.first(where: { simd_length($0.o.center - o.center) < 30 })?.since ?? time
                loomNow.append((o, since))
                if o.falling && v > 3 { boards.append(o); moving = true }
                continue
            }
            if o.falling && v > 3 { boards.append(o); moving = true; continue }
            if v < 1, !restCenters.contains(where: { simd_length($0 - o.center) < 6 }) {
                restCenters.append(o.center)
                if restCenters.count > 8 { restCenters.removeFirst() }
                if time > 0.5 { rest = o; restTime = time; restID += 1 }
            }
        }
        // (forget rest spots that are no longer occupied, so a board landing there again counts as new)
        if !moving && wasMoving {
            let now = sc.sleeveObstacles.map { $0.center }
            restCenters.removeAll { c in !now.contains { simd_length($0 - c) < 6 } }
        }
        wasMoving = moving
        looming = loomNow
        let fdt = Float(max(1.0 / 120, min(0.1, time - lastFrameTime)))
        boardAcc = boards.map { b in
            guard let p = lastBoards.min(by: { simd_length($0.center - b.center) < simd_length($1.center - b.center) }),
                  simd_length(p.center - b.center) < 15 else { return SIMD3<Float>(0, -300, 0) }   // (just let go: falling)
            var a = (b.velocity - p.velocity) / fdt
            if simd_length(a) > 900 { a = a / simd_length(a) * 900 }
            return a
        }
        lastBoards = boards
        lastFrameTime = time
        active = plan != nil || !looming.isEmpty || !events.isEmpty || moving || time - restTime < 25 || time - surfaceTime < 5
    }

    /// How strongly the tank still reacts to the newest album event (1 after a long quiet, about 0.7 with a song every 20 s).
    static func habituation(_ scene: AquariumScene?) -> Float {
        guard let f = of(scene) else { return 1 }
        f.refresh(scene!.lastUpdateTime ?? 0)
        return f.events.last?.hab ?? 1
    }

    // MARK: one animal

    /// Update one animal's state at `pos` (body length L): new startles, the fade, the berth from moving boards, the
    /// inspection of the new board. Call every step; the box distances run at most 30 times a second.
    func assess(_ st: inout FishAlbumFearState, pos: SIMD3<Float>, L: Float, temper t: FishTemperament) {
        let dt = st.lastT < 0 ? 0 : Float(max(0, min(0.25, now - st.lastT)))
        st.lastT = now
        if st.fear > 0 { st.fear *= exp(-dt / max(0.5, t.returnTime / 3)); if st.fear < 0.003 { st.fear = 0 } }
        if st.freeze > 0 { st.freeze -= dt }
        guard let sc = scene else { return }
        // startles (in order; one judgement per event per animal once the scare has reached it)
        for e in events where e.id > st.seenEvent {
            var off = pos - e.position; off.y *= 0.7
            let r = simd_length(off)
            let jitter = 0.75 + 0.5 * st.hash(e.id, 1)
            let R = t.startleRadius * (0.55 + 0.45 * e.violence)
            let latency = 0.04 + 0.08 * Double(st.hash(e.id, 2)) + Double(r) / 400 + (r > R ? 0.15 : 0)
            if now - e.time < latency { break }
            st.seenEvent = e.id
            if now - e.time > latency + 1.5 { continue }   // (a late joiner, a seek: no startle from history)
            var k: Float = 0
            if r < R { k = e.violence * e.hab * jitter * pow(1 - r / R, 0.8) }
            else if r < 2 * R { k = 0.2 * e.hab * jitter * (1 - (r - R) / R) }
            guard k > 0.04 else { continue }
            let away = Self.awayDir(sc, from: e.position, at: pos, L: L, dive: t.dive)
            if k >= st.fear * 0.8 { st.fleeDir = away }
            st.fear = max(st.fear, min(1, k))
            if t.style != .bolt { st.freeze = max(st.freeze, 1.2 + 3.5 * k) }
            if k > 0.3 { st.startle = (atan2(-away.z, away.x), min(1, 0.4 + 0.6 * k)) }
            else if k > 0.1 { st.startle = (atan2(-away.z, away.x), 0) }   // a turn, not a C-start
        }
        // the berth (30 Hz)
        if now - st.lastAssess >= 1.0 / 31 {
            st.lastAssess = now
            var best: Float = 0, bdir = st.berthDir
            for (bi, b) in boards.enumerated() {
                let speed = simd_length(b.velocity)
                let acc = bi < boardAcc.count ? boardAcc[bi] : .zero
                var d: Float = 1e4, tc: Float = 0
                for ta: Float in [0, 0.15, 0.3, 0.45, 0.6, 0.8] {
                    // where it will be, speeding up as it does now (decelerating boards stop, never reverse), no further
                    // than 70 cm on
                    var off = b.velocity * ta + acc * (0.5 * ta * ta)
                    if simd_dot(off, b.velocity) < 0 { off = .zero }
                    if simd_length(off) > 70 { off = off / simd_length(off) * 70 }
                    var q = b; q.center = b.center + off; q.velocity = .zero
                    let dk = q.distance(to: pos)
                    if dk < d { d = dk; tc = ta }
                }
                d -= 0.3 * L
                let B = t.berth + 0.5 * L + min(25, 0.25 * speed)
                guard d < B else { continue }
                let w = 1 - max(0, d) / B
                if w > best {
                    best = w
                    bdir = Self.clearOf(sc, b, at: pos, tc: tc, L: L)
                }
                if d < 0 && b.distance(to: pos) < 0 { Self.noteContact(b.velocity) }
            }
            // round 6: a board the tongs hold or carry (published as moving but maybe with no velocity): a full-body berth
            // for a big animal, sized to its fans, whatever velocity it shows
            if L >= 8 {
                for o in sc.sleeveObstacles where o.falling && simd_length(o.velocity) <= 3 {
                    let d = o.distance(to: pos) - 0.6 * L
                    let B: Float = 10 + 0.4 * L
                    guard d < B else { continue }
                    let w = 1 - max(0, d) / B
                    if w > best { best = w; bdir = Self.clearOf(sc, o, at: pos, tc: 0, L: L) }
                }
            }
            st.berth = best; st.berthDir = bdir
            // looming: under a board held above the water (its footprint widened 12 cm each side of its plane, down to
            // 35 cm), move off to the side it is on at a brisk swim; the nearest the surface go first
            var lw: Float = 0, ldir = st.loomDir
            let depth = sc.tank.waterline - pos.y
            if depth < 35 {
                for (o, since) in looming {
                    let r = pos - o.center
                    var nh = o.orientation.act(SIMD3<Float>(0, 0, 1)); nh.y = 0
                    if simd_length(nh) < 0.2 { nh = SIMD3(0, 0, 1) }   // (a board held flat: its footprint is its face)
                    nh = simd_normalize(nh)
                    let ah = SIMD3<Float>(-nh.z, 0, nh.x)
                    var ea: Float = 0, en: Float = 0
                    for k in 0..<8 {
                        let cn = o.orientation.act(SIMD3<Float>(k & 1 == 0 ? -1 : 1, k & 2 == 0 ? -1 : 1, k & 4 == 0 ? -1 : 1) * o.half)
                        ea = max(ea, abs(simd_dot(cn, ah))); en = max(en, abs(simd_dot(cn, nh)))
                    }
                    ea += 6 + 0.3 * L; en += 12 + 0.3 * L
                    let da = simd_dot(r, ah), dn = simd_dot(r, nh)
                    guard abs(da) < ea, abs(dn) < en else { continue }
                    let delay = 0.05 + 0.15 * Double(depth / 35) + 0.06 * Double(st.hash(Int(since * 10), 9))
                    guard now - since > delay else { continue }
                    let w = min(1, (1 - abs(dn) / en) * 1.5 + 0.3) * (1 - 0.5 * depth / 35)
                    if w > lw {
                        lw = w
                        // across the thin way (along its normal) unless the board is held flat or the end is nearer
                        let outN = en - abs(dn), outA = ea - abs(da)
                        var d = outA < outN * 0.6 ? ah * (da >= 0 ? 1 : -1) : nh * (dn >= 0 ? 1 : -1)
                        // (the near side shut by the glass: off along the board instead, never under it to the far side)
                        let q = pos + d * (outN + 2)
                        if q.z > -1 - 0.2 * L || q.z < -sc.tank.depth + 1 + 0.2 * L { d = ah * (da >= 0 ? 1 : -1) }
                        d.y = 0   // (round 3: never down under it, the way the yellow tang went)
                        ldir = simd_normalize(d)
                        if abs(pos.x + ldir.x * 20) > sc.tank.width / 2 - 4 { ldir.x = -ldir.x }
                    }
                }
            }
            st.loom = lw; st.loomDir = ldir
            // round 3: the next album's planned corridor (release to rest, the board's half width plus a margin) and its
            // landing spot (the rest pose, inflated): drift out of them at the usual pace
            var aw: Float = 0, adir = st.avoidDir
            var inCorridor = false
            if let pl = plan {
                // the board's own shape (rest orientation) swept down the planned way: a thin slab, plus the landing pose
                let a = SIMD3<Float>(pl.release.x, min(pl.release.y, sc.tank.waterline), pl.release.z), ab = pl.rest - a
                let u0 = max(0, min(1, simd_dot(pos - a, ab) / max(1e-3, simd_length_squared(ab))))
                var dmin: Float = 1e4, cmin = pl.rest
                for du: Float in [-0.12, 0, 0.12] {
                    let c = a + ab * max(0, min(1, u0 + du))
                    let bx = AquariumMovingObstacle(center: c, orientation: pl.q, half: pl.half, velocity: .zero, falling: false)
                    let dk = bx.distance(to: pos)
                    if dk < dmin { dmin = dk; cmin = c }
                }
                let d = dmin - 0.3 * L
                inCorridor = d < 0
                // (round 5: a big animal anywhere near the slab holds the release, see `corridorClear`)
                // (10 cm to spare: the board comes down tilted and turning, not in its rest pose)
                if L >= 8 && dmin - 0.5 * L < 10 { bigInCorridorAt = now }
                let R: Float = 10 + (L >= 8 ? 0.9 : 0.5) * L   // (big bodies and fans start clearing earlier)
                if d < R {
                    aw = 1 - max(0, d) / R
                    // the thin way: off its face to the side it is on; past an edge when that is nearer
                    let r = pos - cmin
                    var n = pl.q.act(SIMD3<Float>(0, 0, 1)); n.y = 0
                    var ax = pl.q.act(SIMD3<Float>(1, 0, 0)); ax.y = 0
                    if simd_length(n) < 0.2 { n = SIMD3(0, 0, 1) }
                    if simd_length(ax) < 0.2 { ax = SIMD3(1, 0, 0) }
                    n = simd_normalize(n); ax = simd_normalize(ax)
                    let dn = simd_dot(r, n), da = simd_dot(r, ax)
                    // (r5: the first way that is open water: off the face, past the nearer edge, past the other edge; a big fish
                    // wedged against the rock under a leaning album went into the rock and was pushed back under the board)
                    let face = n * (dn >= 0 ? 1 : -1), edge = ax * (da >= 0 ? 1 : -1)
                    let cands = pl.half.x - abs(da) < 6 ? [edge, face, -edge] : [face, edge, -edge]
                    adir = cands[0]
                    for c in cands {
                        let q = pos + c * (10 + 0.4 * L)
                        // (room the animal's own body limits allow: a lionfish keeps its centre 0.4 L off the front glass and
                        // 0.6 L plus 4 cm off the floor)
                        let tankOK = q.z < -1 - 0.4 * L && q.z > -sc.tank.depth + 1 + 0.4 * L && abs(q.x) < sc.tank.width / 2 - 2 - 0.4 * L
                            && q.y > 2 + 0.6 * L && q.y < sc.tank.waterline - 2
                        let rockOK = (sc.hardscape?.distance(to: q) ?? 99) > 0.35 * L
                        let boardOK = FishAlbumKeepOut.distance(sc, q) > 0.4 * L   // (nor into the old album still standing)
                        if tankOK && rockOK && boardOK { adir = c; break }
                    }
                }
            }
            // round 6: a big animal keeps out of the wedge behind a resting board (it is solid to it)
            if L >= 8 {
                let wd = wedge(pos, L: L)
                if wd.w > aw { aw = wd.w; adir = wd.out }
            }
            st.avoid = aw; st.avoidDir = adir
            // (round 4 count: an animal still in the planned way down or on the landing spot while the board is held)
            if Self.trace, !looming.isEmpty, inCorridor { Self.noteInCorridor() }
            // the counts a viewer sees: the body inside a board
            // (the published box is the board plus 0.3 cm each side: an animal perched on the face is not inside it)
            if Self.trace { for o in sc.sleeveObstacles where o.distance(to: pos) < -0.35 {
                Self.noteBodyInside()
                if L >= 8 { Self.say(String(format: "albumfear: BODY INSIDE t=%.2f %@ L %.0f at (%.1f %.1f %.1f) board (%.1f %.1f %.1f) v (%.0f %.0f %.0f) berth %.2f avoid %.2f", now, Self.currentKind, L, pos.x, pos.y, pos.z, o.center.x, o.center.y, o.center.z, o.velocity.x, o.velocity.y, o.velocity.z, st.berth, st.avoid)) }
                break } }
            if t.style == .bolt { st.fear = max(st.fear, 0.45 * best) }
            else if best > 0.2 { st.freeze = 0 }   // a board coming down on it: it scuttles off after all
            // the new board: a curious animal comes over to look once calm
            st.inspect = nil
            if t.curiosity > 0, let r = rest, restID != st.plannedRest {
                st.plannedRest = restID
                if st.hash(restID, 3) < t.curiosity {
                    st.inspectFrom = restTime + 1.5 + Double(t.returnTime) * 0.35 + 6 * Double(st.hash(restID, 4))
                    st.inspectTo = st.inspectFrom + 4 + 5 * Double(st.hash(restID, 5))
                    st.inspectSide = SIMD2(st.hash(restID, 6) * 2 - 1, st.hash(restID, 7) * 2 - 1)
                } else { st.inspectTo = -1 }
                _ = r
            }
            // (round 4: the curious kinds watch a tool or a lifted board from a distance while it works)
            if t.curiosity > 0.3, st.fear < 0.25, best < 0.05, let tool = boards.first(where: { $0.velocity.y > -3 }) {
                var o = pos - tool.center; o.y = 0
                let dl = simd_length(o)
                if dl < 70 {
                    var q = tool.center + (dl > 1e-3 ? o / dl : SIMD3(pos.x >= tool.center.x ? 1 : -1, 0, 0)) * 42
                    q.y = pos.y
                    let tk = sc.tank
                    q.x = max(-tk.width / 2 + L, min(tk.width / 2 - L, q.x)); q.z = max(-tk.depth + 0.8 * L, min(-0.9 * L - 3, q.z))
                    st.inspect = q
                }
            } else if let r = rest, now >= st.inspectFrom, now < st.inspectTo, st.fear < 0.15, best < 0.05, simd_length(r.velocity) < 1 {
                var n = r.orientation.act(SIMD3<Float>(0, 0, 1))
                if simd_dot(pos - r.center, n) < 0 { n = -n }
                let lat = r.orientation.act(SIMD3<Float>(st.inspectSide.x * r.half.x * 0.55, st.inspectSide.y * r.half.y * 0.45, 0))
                var q = r.center + lat + n * (r.half.z + 4 + 0.8 * L)
                let tk = sc.tank
                q.x = max(-tk.width / 2 + L, min(tk.width / 2 - L, q.x))
                q.z = max(-tk.depth + 0.8 * L, min(-0.9 * L - 3, q.z))
                q.y = max(4 + 0.3 * L, min(tk.waterline - 0.6 * L, q.y))
                st.inspect = q
            }
        }
    }

    // MARK: directions

    /// The way out of a moving board's path, the THIN way (round 2). The board is 47 cm wide and half a centimetre thick
    /// and mostly comes down edge-first, so what it sweeps over the next half second is a thin slab: the shortest way out
    /// is a few centimetres along its face normal, to the side the fish is already on. Only a board moving face-first
    /// (its velocity mostly along the normal) is left past its nearer edge. Never against the board's motion (up into the
    /// path of a falling board), never into the glass.
    static func clearOf(_ sc: AquariumScene, _ b: AquariumMovingObstacle, at p: SIMD3<Float>, tc: Float, L: Float) -> SIMD3<Float> {
        let speed = max(1e-3, simd_length(b.velocity))
        let vh = b.velocity / speed
        let c = b.center + b.velocity * tc
        let r = p - c
        let nx = b.orientation.act(SIMD3<Float>(0, 0, 1))
        let ax = b.orientation.act(SIMD3<Float>(1, 0, 0)), ay = b.orientation.act(SIMD3<Float>(0, 1, 0))
        let tk = sc.tank
        // (room for the few centimetres it needs: a fish between a board and the front glass still has the gap)
        func open(_ d: SIMD3<Float>, _ reach: Float) -> Bool {
            let q = p + d * reach
            return abs(q.x) < tk.width / 2 - 1 - 0.3 * L && q.z < -1 - 0.2 * L && q.z > -tk.depth + 1 + 0.2 * L && q.y > 2 && q.y < tk.waterline - 1
        }
        func clean(_ d0: SIMD3<Float>) -> SIMD3<Float>? {
            var d = d0
            // across the board's motion only: nothing against it (into its path) and nothing along it (racing it down
            // its path, the way a fish under a leaning, sinking board went)
            d -= vh * simd_dot(d, vh)
            if d.y > 0.25 { d.y = 0.25 }             // nor up toward the splash
            guard simd_length(d) > 0.3 else { return nil }
            return simd_normalize(d)
        }
        var cands: [SIMD3<Float>] = []
        let dn = simd_dot(r, nx)
        let side: Float = dn >= 0 ? 1 : -1
        let faceFirst = abs(simd_dot(vh, nx)) > 0.6
        // edges: the in-plane axes across the motion, nearer edge first
        var edges: [(SIMD3<Float>, Float)] = []
        for (a, h) in [(ax, b.half.x), (ay, b.half.y)] {
            let da = simd_dot(r, a)
            let sg: Float = da >= 0 ? 1 : -1
            edges.append((a * sg, h - abs(da)))
            edges.append((-a * sg, h + abs(da)))
        }
        edges.sort { $0.1 < $1.1 }
        // (never through the board to its far side: that is straight across its path)
        // (round 4: a fish already clear of the face but still in front of it, as the couch sees it, slides off past the
        // nearer edge: a fish hanging in front of a rising or sinking board reads as sitting on it)
        let clearOfFace = abs(dn) > 4 + 0.4 * L + b.half.z
        let towardCouch = (nx * side).z > 0.3
        let ql = b.orientation.inverse.act(r)
        let overFace = abs(ql.x) < b.half.x + 0.3 * L && abs(ql.y) < b.half.y + 0.3 * L
        if faceFirst || (clearOfFace && towardCouch && overFace) {
            cands += edges.map { $0.0 }
            cands.append(nx * side)
        } else {
            cands.append(nx * side)
            cands += edges.map { $0.0 }
        }
        for d in cands { if let e = clean(d), open(e, 3 + 0.3 * L) { return e } }
        for d in cands { if let e = clean(d) { return e } }
        return SIMD3(p.x >= c.x ? 1 : -1, 0, 0)
    }

    /// Away from `src`, mostly level, curved off the glass and out of the corners (a flee must not pile fish into a corner
    /// or onto the front glass).
    static func awayDir(_ sc: AquariumScene, from src: SIMD3<Float>, at p: SIMD3<Float>, L: Float, dive: Float) -> SIMD3<Float> {
        var a = p - src; a.y = 0
        if simd_length(a) < 1e-3 { a = SIMD3(p.x >= 0 ? 1 : -1, 0, -0.3) }
        a = simd_normalize(a)
        // a surface event sends the fish down a little (never into the sand)
        if src.y > sc.tank.waterline - 12 && p.y > 22 { a.y = -dive } else if src.y < 15 && p.y < 20 { a.y = 0.25 }
        return wallSafe(sc, simd_normalize(a), at: p, L: L)
    }

    /// A flee direction bent off the walls: never into the front glass, into the end glass near it or deeper into a corner.
    static func wallSafe(_ sc: AquariumScene, _ dir: SIMD3<Float>, at p: SIMD3<Float>, L: Float) -> SIMD3<Float> {
        let tk = sc.tank
        var a = dir
        let look = p + a * (25 + 1.5 * L)
        let hw = tk.width / 2 - 8 - 0.6 * L
        if look.x > hw && a.x > 0 { a.x *= -0.25; a.z += p.z > -tk.depth / 2 ? -0.6 : 0.6 }
        if look.x < -hw && a.x < 0 { a.x *= -0.25; a.z += p.z > -tk.depth / 2 ? -0.6 : 0.6 }
        if look.z > -8 - 0.6 * L && a.z > 0 { a.z = -0.35 }
        if look.z < -tk.depth + 6 + 0.5 * L && a.z < 0 { a.z = 0.15 }
        if p.y + a.y * 20 < 5 + 0.3 * L && a.y < 0 { a.y = 0 }
        if p.y + a.y * 20 > tk.waterline - 4 && a.y > 0 { a.y = 0 }
        // out of a corner: a pull toward the middle of the tank floor plan
        let edge = max(0, (abs(p.x) - (tk.width / 2 - 30)) / 30)
        if edge > 0 { a += simd_normalize(SIMD3(-p.x, 0, -tk.depth / 2 - p.z) + SIMD3(0, 0, 1e-4)) * edge * 0.6 }
        return simd_length(a) > 1e-4 ? simd_normalize(a) : SIMD3(p.x > 0 ? -1 : 1, 0, 0)
    }

    // MARK: the one-line hook for the brains on FishMotor

    /// Shape a FishMotor brain's intent for the album: the startle (a C-start, or a turn), the flee and its fade, the berth
    /// from a moving board, the freeze of a bottom fish, the curious visit. Call just before `motor.step`, after the brain's
    /// own intent (and not while a glass-knock hide owns the fish). `kind` names the species in the trace.
    static func apply(_ scene: AquariumScene?, _ it: inout FishIntent, _ m: inout FishMotor, _ st: inout FishAlbumFearState,
                      _ t: FishTemperament, kind: String) {
        pushLimit = max(0.12, max(t.burstBL, 1.2) * m.L / 120)   // (the keep-out may move it no faster than its own burst)
        guard let f = of(scene) else { return }
        f.refresh(scene!.lastUpdateTime ?? 0)
        // (round 6: a big animal always looks, so the wedge behind a resting board stays solid to it between song changes)
        guard f.active || !st.calm || (m.L >= 8 && !(scene?.sleeveObstacles.isEmpty ?? true)) else { return }
        currentKind = kind
        f.assess(&st, pos: m.pos, L: m.L, temper: t)
        let L = m.L
        pushLimit = max(0.12, max(t.burstBL, 1.2) * L / 120)   // (the keep-out may move it no faster than its own burst)
        if trace { currentPos = m.pos; currentDir = st.berthDir; currentVel = m.vel; currentLoom = st.loom; currentBerth = st.berth; currentFear = st.fear; currentFreeze = st.freeze; currentSpeed = simd_length(m.vel) }
        if trace { record(kind, speedBL: simd_length(m.vel) / L, cruiseBL: m.sp.cruiseBL, fleeing: st.fear > 0.15 || st.berth > 0.1, now: f.now) }
        guard enabled else { st.startle = nil; return }
        let scull = it.gait == .scull
        if let s = st.startle {
            st.startle = nil
            if s.strength > 0 && !scull && t.style == .bolt { m.startle(awayYaw: s.yaw, strength: s.strength) }
            else if s.strength > 0 && scull { m.scull.dartRequest = max(m.scull.dartRequest, 0.5 + 0.5 * s.strength); st.darted = f.now }
        }
        let flee = st.fear, bw = st.berth
        // a board coming at it: a C-start the thin way out, once per approach, then the burst below
        if bw > 0.35 && f.now - st.berthKick > 1.2 && t.style == .bolt {
            st.berthKick = f.now
            if !scull { m.startle(awayYaw: atan2(-st.berthDir.z, st.berthDir.x), strength: min(1, 0.5 + bw * 0.5)) }
            else { m.scull.dartRequest = max(m.scull.dartRequest, 0.9); st.darted = f.now }
        }
        if t.style != .bolt && st.freeze > 0 && bw < 0.2 {
            // freeze: stop where it is, fins still, until the fright passes (a board coming at it overrides)
            it.speed = min(it.speed, 0.04 * L)
            if !scull { it.gait = .hover }
            it.urgency = 0
            return
        }
        let mix = min(0.92, flee * 1.1 + bw * 1.3)
        if mix > 0.02 {
            // (a board on the move wins: across its path, never down along with it; a fish diving in front of a sinking
            // board reads from the couch as riding on it)
            var fd = st.fleeDir
            if bw > 0.05 { fd.y = min(fd.y, 0) * (1 - bw) }
            var away = fd * (flee * (1 - 0.7 * bw)) + st.berthDir * (bw * 2)
            // (round 6: a big animal never flees into the planned way down or the landing spot, nor into the wedge behind
            // a resting board: the lionfish bolted from the splash straight onto the landing spot and the board came down
            // on it)
            if L >= 8 && st.avoid > 0.02 {
                let into = simd_dot(away, -st.avoidDir)
                if into > 0 { away += st.avoidDir * into }
                away += st.avoidDir * (st.avoid * 2)
            }
            away = simd_length(away) > 1e-4 ? simd_normalize(away) : st.fleeDir
            let d0 = simd_length(it.direction) > 1e-5 ? simd_normalize(it.direction) : m.forward
            let d = d0 * (1 - mix) + away * mix
            it.direction = simd_length(d) > 1e-4 ? simd_normalize(d) : away
            let burst = max(0, (flee - 0.55) / 0.45)
            let target = max(m.sp.cruiseBL * (1 + 1.6 * flee), t.burstBL * burst, max(t.burstBL, 2.5) * bw) * L
            it.speed = max(it.speed, target)
            it.urgency = max(it.urgency, min(1, max(flee, bw)))
            if !scull, it.gait != .burstCoast, target > 1.6 * m.sp.cruiseBL * L { it.gait = t.burstBL >= 5 ? .burstCoast : .steady }
            if scull, (bw > 0.3 || flee > 0.5), f.now - st.darted > 0.9 { m.scull.dartRequest = max(m.scull.dartRequest, 0.7); st.darted = f.now }
            // (a sculling disc rows too slowly to clear a board coming at it: with one close it swims off on its tail, as
            // a startled angelfish or discus really does, then goes back to rowing)
            if scull && bw > 0.4 { it.gait = .burstCoast; it.speed = max(it.speed, t.burstBL * L * bw) }
            it.direction = FishAlbumKeepOut.steer(scene, pos: m.pos, dir: it.direction, reach: 0.3 * L, look: 1.2 * L)
            // (never up into the path of a board coming down, nor down along it)
            if bw > 0.05 { it.direction.y = max(-0.1, min(0.12, it.direction.y)); it.direction = simd_normalize(it.direction + SIMD3(0, 1e-4, 0)) }
        }
        if st.loom > 0.02 && bw < 0.05 {
            // looming: out from under the held board at a brisk swim (not a C-start); then the splash does the rest
            let w = min(0.85, st.loom)
            let d0 = simd_length(it.direction) > 1e-5 ? simd_normalize(it.direction) : m.forward
            let d = d0 * (1 - w) + st.loomDir * w
            it.direction = simd_normalize(d)
            it.speed = max(it.speed, max(16, min(max(2.5 * m.sp.cruiseBL, 0.45 * t.burstBL), 6) * L) * min(1, 0.6 + st.loom))
            it.urgency = max(it.urgency, 0.4 * st.loom)
            if !scull, it.gait == .hover { it.gait = .steady }
        }
        // round 3: off the next album's way down and landing spot at its normal pace, long before it comes (no startle)
        if st.avoid > 0.02 && bw < 0.05 && flee < 0.3 && st.loom < 0.02 {
            let w = min(L >= 8 ? 0.9 : 0.7, st.avoid * t.planAvoid * (L >= 8 ? 1.3 : 1))
            let d0 = simd_length(it.direction) > 1e-5 ? simd_normalize(it.direction) : m.forward
            var dw = d0
            let into = simd_dot(dw, -st.avoidDir)
            if into > 0 { dw += st.avoidDir * into }          // no further in
            dw = dw * (1 - w) + st.avoidDir * w
            it.direction = simd_normalize(dw + SIMD3(0, 1e-4, 0))
            // (a big animal clears at a purposeful swim, so the release is never held long)
            it.speed = max(it.speed, (L >= 8 ? max(m.sp.cruiseBL, 0.5 * t.burstBL) : m.sp.cruiseBL) * L * min(1, 0.4 + st.avoid))
            if !scull, it.gait == .hover && it.speed > 0.5 * m.sp.cruiseBL * L { it.gait = .steady }
        }
        // after a splash the fish in the top of the water go down out of the way for a few seconds (the next board comes
        // in from up there; a falling board is too fast to dodge in the first 30 cm under the surface)
        let sAge = Float(f.now - f.surfaceTime)
        if sAge < 4.5, t.dive > 0.05, let sc = scene {
            let zone = sc.tank.waterline - 32
            if m.pos.y > zone {
                let w = f.surfaceK * (1 - sAge / 4.5) * min(1, (m.pos.y - zone) / 18) * min(1, t.dive * 3) * max(0, 1 - 3 * bw)
                if w > 0.02 {
                    var d = (simd_length(it.direction) > 1e-5 ? simd_normalize(it.direction) : m.forward) + SIMD3<Float>(0, -1.4 * w, 0)
                    d = simd_normalize(d)
                    it.direction = d
                    if !scull { it.pitchLimit = max(it.pitchLimit ?? 0, 0.5) }
                    it.speed = max(it.speed, m.sp.cruiseBL * L * (1 + 1.5 * w))
                    it.urgency = max(it.urgency, min(1, w))
                }
            }
        }
        if mix <= 0.02, let q = st.inspect {
            // the curious visit: over to the new board at a cruise, hanging a body length off it to look
            let to = q - m.pos
            let dl = simd_length(to)
            if dl > 0.3 * L {
                let w: Float = dl > 2 * L ? 0.7 : 0.4
                let d0 = simd_length(it.direction) > 1e-5 ? simd_normalize(it.direction) : m.forward
                let d = d0 * (1 - w) + (to / dl) * w
                it.direction = FishAlbumKeepOut.steer(scene, pos: m.pos, dir: simd_normalize(d), reach: 0.3 * L, look: 1.2 * L)
                it.speed = min(max(it.speed, m.sp.cruiseBL * L), max(0.3 * L, dl * 0.8))
            }
        }
    }

    /// Anything for this animal to do this frame (false in a quiet tank: then the hook costs one lookup).
    static func needs(_ scene: AquariumScene?, _ st: FishAlbumFearState) -> Bool {
        guard let f = of(scene) else { return false }
        f.refresh(scene!.lastUpdateTime ?? 0)
        return f.active || !st.calm
    }

    /// For brains that steer to a point (the puffer): the point and speed cap bent for the album. Returns true when the
    /// album owns the move this instant.
    @discardableResult
    static func applyTarget(_ scene: AquariumScene?, target: inout SIMD3<Float>?, speed: inout Float, burst: inout Bool,
                            pos: SIMD3<Float>, vel: SIMD3<Float>, L: Float, cruise: Float, _ st: inout FishAlbumFearState,
                            _ t: FishTemperament, kind: String) -> Bool {
        guard let f = of(scene) else { return false }
        f.refresh(scene!.lastUpdateTime ?? 0)
        guard f.active || !st.calm else { return false }
        currentKind = kind
        pushLimit = max(0.12, max(t.burstBL, 1.2) * L / 120)
        f.assess(&st, pos: pos, L: L, temper: t)
        if trace { record(kind, speedBL: simd_length(vel) / L, cruiseBL: cruise / L, fleeing: st.fear > 0.15 || st.berth > 0.1, now: f.now) }
        guard enabled else { st.startle = nil; return false }
        if let s = st.startle { st.startle = nil; if s.strength > 0.3 { burst = true } }
        let flee = st.fear, bw = st.berth
        if flee > 0.12 || bw > 0.05 {
            var away = st.fleeDir * flee + st.berthDir * (bw * 2)
            away = simd_length(away) > 1e-4 ? simd_normalize(away) : st.fleeDir
            target = pos + away * (1.5 * L + 20 * max(flee, bw))
            speed = max(speed, max(cruise * (1 + flee), t.burstBL * L * max(bw, max(0, (flee - 0.55) / 0.45))))
            return true
        }
        if st.avoid > 0.05 && st.loom < 0.02 {
            target = pos + st.avoidDir * (12 + 20 * st.avoid); speed = max(speed, cruise)
            return true
        }
        if let q = st.inspect { target = q; speed = min(max(speed, cruise), max(2, simd_length(q - pos))); return true }
        return false
    }

    /// For brains with their own body (the bottom and glass animals): bring the state up to date and say what to do.
    /// Read `st.freeze` (> 0: hold still / tucked in), `st.berth` and `st.berthDir` (scuttle that way), `st.fear` and
    /// `st.fleeDir`, `st.inspect`.
    static func read(_ scene: AquariumScene?, _ st: inout FishAlbumFearState, pos: SIMD3<Float>, L: Float, speed: Float,
                     _ t: FishTemperament, kind: String) {
        guard let f = of(scene) else { return }
        f.refresh(scene!.lastUpdateTime ?? 0)
        guard f.active || !st.calm else { return }
        currentKind = kind
        pushLimit = max(0.12, max(t.burstBL, 1.2) * L / 120)
        f.assess(&st, pos: pos, L: L, temper: t)
        if trace { record(kind, speedBL: speed / max(0.5, L), cruiseBL: 0.5, fleeing: st.fear > 0.15 || st.berth > 0.1, now: f.now) }
        if !enabled { st.startle = nil; st.freeze = 0; st.inspect = nil; st.berth = 0; st.fear = 0 }
    }

    // MARK: trace (AQ_ALBUM_FEAR_TRACE=1)

    private struct KindStat { var peak: Float = 0; var lastFlee: Double = -1; var calmPeak: Float = 0 }
    private static var stats: [String: KindStat] = [:]
    private static var episodeStart: Double = -1
    private static var episodeN = 0
    private static var contactNow = false
    private static var contactFrames = 0
    private static var contactTotal = 0
    private static var lastFrame: Double = -1
    private static let tlock = NSLock()

    /// A body inside a moving board's box, or pushed out of one by contact (FishAlbumKeepOut, FishObstacleField).
    /// Round 3: the most the keep-out may move the animal now hooked in one 1/120 s step (cm): its own burst speed.
    static var pushLimit: Float = 1e3
    private static var bodyNow = false, bodyFrames = 0, shoveNow = false, shoveFrames = 0
    private static var bodyKinds: [String: Int] = [:], shoveKinds: [String: Int] = [:]
    private static var bodyKindNow: Set<String> = [], shoveKindNow: Set<String> = []
    private static var corrNow = false, corrFrames = 0, corrKinds: [String: Int] = [:], corrKindNow: Set<String> = []
    static func noteInCorridor() { guard trace else { return }; corrNow = true; corrKindNow.insert(currentKind) }
    static func noteBodyInside() { guard trace else { return }; bodyNow = true; bodyKindNow.insert(currentKind) }
    /// A keep-out push faster than the animal's own burst (a slide, not a swim).
    static func noteShove() { guard trace else { return }; shoveNow = true; shoveKindNow.insert(currentKind) }
    static func noteContact(_ v: SIMD3<Float>, at p: SIMD3<Float>? = nil, board c: SIMD3<Float>? = nil) {
        guard trace else { return }
        contactNow = true
        let key = currentKind
        if (contactSaid[key] ?? 0) < 4 {
            contactSaid[key, default: 0] += 1
            say(String(format: "albumfear: touch t=%.2f %@ v (%.0f %.0f %.0f) at (%.1f %.1f %.1f) board (%.1f %.1f %.1f) | last hook: loom %.2f berth %.2f fear %.2f freeze %.1f speed %.1f dir (%.2f %.2f %.2f) vel (%.0f %.0f %.0f)", lastFrame, key, v.x, v.y, v.z,
                       p?.x ?? currentPos.x, p?.y ?? currentPos.y, p?.z ?? currentPos.z, c?.x ?? 0, c?.y ?? 0, c?.z ?? 0, currentLoom, currentBerth, currentFear, currentFreeze, currentSpeed, currentDir.x, currentDir.y, currentDir.z, currentVel.x, currentVel.y, currentVel.z))
        }
        if v.y > 3 { contactRising = true; contactKindsUp.insert(currentKind) } else { contactKinds.insert(currentKind) }
    }
    private static var contactRising = false
    private static var risingFrames = 0
    private static var contactKindsUp: Set<String> = []
    private static var contactUpByKind: [String: Int] = [:]
    /// The kind the last hook ran for (the brain's hard limits run right after it), to name who was touched.
    fileprivate static var currentKind = "?"
    fileprivate static var currentPos = SIMD3<Float>.zero
    fileprivate static var currentDir = SIMD3<Float>.zero, currentVel = SIMD3<Float>.zero
    fileprivate static var currentLoom: Float = 0, currentBerth: Float = 0, currentFear: Float = 0, currentFreeze: Float = 0, currentSpeed: Float = 0
    private static var contactSaid: [String: Int] = [:]
    private static var contactKinds: Set<String> = []
    private static var contactByKind: [String: Int] = [:]

    /// One trace line on stderr (unbuffered: the harness keeps the app's output in a file and stdout's buffer is lost when
    /// the app is terminated).
    static func say(_ s: String) { fputs(s + "\n", stderr) }
    private static var announced = false

    fileprivate static func frameTick(_ t: Double) {
        guard trace else { return }
        tlock.lock(); defer { tlock.unlock() }
        if !announced { announced = true; say("albumfear: trace on, behaviour \(enabled ? "on" : "off (AQ_ALBUM_FEAR=0)")") }
        if t != lastFrame {
            if contactNow {
                contactFrames += 1; contactTotal += 1
                for k in contactKinds { contactByKind[k, default: 0] += 1 }
                for k in contactKindsUp { contactUpByKind[k, default: 0] += 1 }
                if contactRising { risingFrames += 1 }
            }
            contactNow = false; contactKinds.removeAll(); contactKindsUp.removeAll(); contactRising = false
            if bodyNow { bodyFrames += 1; for k in bodyKindNow { bodyKinds[k, default: 0] += 1 } }
            if shoveNow { shoveFrames += 1; for k in shoveKindNow { shoveKinds[k, default: 0] += 1 } }
            bodyNow = false; shoveNow = false; bodyKindNow.removeAll(); shoveKindNow.removeAll()
            if corrNow { corrFrames += 1; for k in corrKindNow { corrKinds[k, default: 0] += 1 } }
            corrNow = false; corrKindNow.removeAll()
            lastFrame = t
            if episodeStart >= 0 && t - episodeStart > 21 { flush(t) }
        }
    }

    fileprivate static func episodeEvent(time: Double, quietBefore: Double) {
        guard trace else { return }
        tlock.lock(); defer { tlock.unlock() }
        if episodeStart >= 0 && time - episodeStart > 8 && quietBefore >= 8 { flush(time) }
        if episodeStart < 0 { episodeStart = time; episodeN += 1; stats.removeAll(); contactFrames = 0 }
    }

    private static func flush(_ t: Double) {
        var s = String(format: "albumfear episode %d t0=%.2f (%.1f s) enabled %d contact frames %d (%d with a board going up, the exit; total %d) body-inside frames %d shove frames %d in-corridor-at-hold frames %d:", episodeN, episodeStart, t - episodeStart, enabled ? 1 : 0, contactFrames, risingFrames, contactTotal, bodyFrames, shoveFrames, corrFrames)
        for (k, v) in stats.sorted(by: { $0.key < $1.key }) {
            s += String(format: " [%@ peak %.1f BL/s back %.1f s%@%@]", k, v.peak, v.lastFlee < 0 ? 0 : v.lastFlee - episodeStart,
                        contactByKind[k].map { String(format: " touched down %d", $0) } ?? "", contactUpByKind[k].map { String(format: " touched up %d", $0) } ?? "")
        }
        if let q = contactByKind["?"] { s += " [unnamed touched \(q)]" }
        if !bodyKinds.isEmpty { s += " body-inside by kind \(bodyKinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" })" }
        if !shoveKinds.isEmpty { s += " shoves by kind \(shoveKinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" })" }
        if !corrKinds.isEmpty { s += " in-corridor by kind \(corrKinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" })" }
        bodyKinds.removeAll(); shoveKinds.removeAll(); bodyFrames = 0; shoveFrames = 0; corrKinds.removeAll(); corrFrames = 0
        contactByKind.removeAll(); contactUpByKind.removeAll(); contactSaid.removeAll()
        say(s)
        episodeStart = -1; stats.removeAll(); contactFrames = 0; risingFrames = 0
    }

    /// Peak: the fastest it swam while frightened by the album. Back: the last time it was still frightened AND swimming
    /// faster than twice its cruise (a fish that is still wary but cruising home is back to normal motion).
    fileprivate static func record(_ kind: String, speedBL: Float, cruiseBL: Float, fleeing: Bool, now: Double) {
        tlock.lock(); defer { tlock.unlock() }
        guard episodeStart >= 0 else { return }
        var s = stats[kind] ?? KindStat()
        if fleeing { s.peak = max(s.peak, speedBL); if speedBL > 2 * max(0.3, cruiseBL) { s.lastFlee = now } }
        stats[kind] = s
    }
}

/// The album memory of a brain's animals by index, with the species' temperament: the whole hook for a FishMotor brain is
/// one stored `FishAlbumFearBank("species")` and one `bank.apply(scene, &intent, &motor, i)` before `motor.step`.
struct FishAlbumFearBank {
    private(set) var states: [FishAlbumFearState] = []
    let temper: FishTemperament
    let kind: String
    init(_ kind: String) { self.kind = kind; temper = .named(kind) }
    mutating func apply(_ scene: AquariumScene?, _ it: inout FishIntent, _ m: inout FishMotor, _ i: Int) {
        while states.count <= i { states.append(FishAlbumFearState(label: "albumfear." + kind + "\(states.count)")) }
        FishAlbumFear.apply(scene, &it, &m, &states[i], temper, kind: kind)
    }
    func fear(_ i: Int) -> Float { i < states.count ? states[i].fear : 0 }
}
