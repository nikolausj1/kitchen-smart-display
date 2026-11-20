import Foundation
import simd

// Tap the glass, round 5: hide (docs/designs/aquarium-tap-the-glass.md, Justin 2026-11-18). A knock must be obvious
// from the couch: every animal bolts into real cover (behind plants, rock, wood, into the cave) at once, everyone
// stays hidden 6 to 8 s, then two or three bold ones peek out and the rest follow over the next 20 to 30 s.
//
// Two shared pieces every animal reads, so the whole tank keeps one rhythm:
//
//   - the FRIGHT CLOCK (`AquariumScene.fright`, `frightRelease(id:boldness:)`): the last knock, and for each animal
//     the scene time it may leave cover. A pure function of the knock and the animal's id and boldness, so a seek
//     or a replay gives the same answer. A new knock restarts every clock (knocking again keeps them in).
//   - the HIDE MAP (`hideSpot(...)`): points in the water that the couch camera cannot see, hidden behind the
//     hardscape (rock, wood, the cave) or behind plants (stem columns and the plants' cover clumps). Built once per
//     scene, a little each frame from the start (`stepHideMap`), so the first knock does not stall a frame.
//
// How an animal uses them (the contract):
//
//   1. On a disturbance with `glassTap` set, ask `hideSpot(...)` for a spot (pass your own id as `claim`, so a school
//      spreads over several spots instead of piling into one), and bolt there at escape speed. Animals that already
//      know their own cover (the crayfish's den, the clownfish's anemone, the octopus's cave) may keep it.
//   2. While `isFrightened(id:boldness:at:)` is true, stay there: fear held at its top, no feeding, no wandering.
//   3. After that, come back with your normal wary return (fear set to about 0.5 and decaying on your own clock).
//
// Boldness is 0 (the shyest) to 1 (the boldest). Pass your own if you have one, else `AquariumScene.boldness(id:)`.

/// The current fright: the last knock on the glass.
public struct AquariumFright {
    /// Scene time of the knock.
    public var time: TimeInterval
    public var tap: AquariumGlassTap
    /// How many knocks so far (varies the per-knock random numbers).
    public var count: Int
}

/// A point in the water the couch cannot see.
public struct AquariumHideSpot {
    public var position: SIMD3<Float>
    /// Height above the sand there (cm).
    public var aboveSand: Float
    /// 0...1: how much of the spot's neighbourhood is hidden too (1: deep in cover, a body fits).
    public var depth: Float
}

/// The hide map and its incremental build. Owned by `AquariumTapGlassState`.
struct AquariumHideMap {
    var spots: [AquariumHideSpot] = []
    var built = false
    /// Next grid column to test (x index * zCount + z index) while building.
    var cursor = 0
    /// Occlusion results per grid cell while building (nil: not tested yet).
    var hidden: [Bool] = []
    /// Stems sorted by x, for the occlusion test.
    var stems: [AquariumStemObstacle] = []
    var clumps: [(position: SIMD3<Float>, radius: Float)] = []
    /// Spots handed out since the last knock, for spreading (spot index -> claims).
    var claims: [Int: Int] = [:]
}

extension AquariumScene {
    // grid of candidate points (true cm)
    static let hideStep: Float = 3
    static let hideLayers: [Float] = [1.5, 4, 8, 13, 19, 26, 34, 43, 52, 61]   // cm above the sand

    /// The last knock, or nil before the first.
    public var fright: AquariumFright? { tapGlassState.fright }

    /// A stable 0...1 boldness for an animal that has none of its own.
    public static func boldness(id: Int) -> Float { hash01(UInt64(truncatingIfNeeded: id) &* 0x9E37_79B9_7F4A_7C15 &+ 17) }

    /// The scene time this animal may leave cover after the last knock (nil: no knock yet). Everyone holds 6 to 8 s
    /// (the same hold for the whole tank, varied per knock); the boldest (boldness > 0.9) come out then, the rest
    /// spread over the next 20 to 30 s by boldness, the shyest last.
    public func frightRelease(id: Int, boldness: Float) -> TimeInterval? {
        guard let f = tapGlassState.fright else { return nil }
        let k = UInt64(truncatingIfNeeded: f.count) &* 0xD1B5_4A32_D192_ED03
        let hold = 6 + 2 * Double(Self.hash01(k &+ 1))
        let spread = 20 + 10 * Double(Self.hash01(k &+ 2))
        let b = max(0, min(1, boldness))
        if b > 0.9 { return f.time + hold + 0.8 * Double(Self.hash01(k ^ UInt64(truncatingIfNeeded: id) &+ 3)) }
        // the rest: shy last, a little jitter so equal boldness does not move in lockstep
        let jitter = 0.12 * Double(Self.hash01(k ^ (UInt64(truncatingIfNeeded: id) &* 0x2545_F491_4F6C_DD1D)) - 0.5)
        let u = max(0.05, min(1, Double(1 - b / 0.9) + jitter))
        return f.time + hold + spread * u
    }

    /// True while this animal should stay in cover.
    public func isFrightened(id: Int, boldness: Float, at time: TimeInterval) -> Bool {
        guard let r = frightRelease(id: id, boldness: boldness), let f = tapGlassState.fright else { return false }
        return time >= f.time && time < r
    }

    /// A hidden spot for an animal at `from`, fleeing the knock. `aboveSand`: the heights it may hide at (a fish in
    /// mid-water, a crawler 0...3). `reach`: how far it may swim (cm). `claim`: the caller's id; repeated claims on
    /// one spot push later claimants to other spots. Returns nil if nothing in reach is hidden (the caller then
    /// flees to the far back corner, low, its old behaviour).
    public func hideSpot(from p: SIMD3<Float>, aboveSand: ClosedRange<Float>, reach: Float = 90, claim: Int? = nil) -> AquariumHideSpot? {
        buildHideMap(budget: .max)
        let map = tapGlassState.hideMap
        guard !map.spots.isEmpty else { return nil }
        let knock = tapGlassState.fright?.tap.knock
        var best = -1
        var bestScore = Float.greatestFiniteMagnitude
        for (i, s) in map.spots.enumerated() where aboveSand.contains(s.aboveSand) {
            let d = simd_length(s.position - p)
            if d > reach { continue }
            var score = d                                   // close is good: it gets there fast
            score -= 14 * s.depth                           // deep cover is better
            if let k = knock {                              // not toward the knock: prefer the far side
                let toSpot = s.position - p, toKnock = k - p
                let lk = simd_length(toKnock)
                if lk > 1e-3, d > 1e-3 { score += 18 * max(0, simd_dot(toSpot / d, toKnock / lk)) }
                score -= 0.12 * simd_length(s.position - k)
            }
            score += 9 * Float(map.claims[i] ?? 0)         // spread a school over several spots
            if score < bestScore { bestScore = score; best = i }
        }
        guard best >= 0 else { return nil }
        if claim != nil { tapGlassState.hideMap.claims[best, default: 0] += 1 }
        return map.spots[best]
    }

    /// Overnight motion pass (Justin: "when we make fish disappear, let's do it behind a rock or in weeds"): a point
    /// where a fish of `length` is hidden from the couch WHOLE (centre, nose, tail, back and belly), in the water band
    /// `band` (true cm above the tank floor), nearest `near` when given (a fish leaving swims there; a fish arriving
    /// starts there). A visitor only leaves or arrives at such a point, so going away and coming back are never seen:
    /// no fade, no shrink. nil when the tank has no such cover in that water (then nobody leaves).
    public func exitSpot(near p: SIMD3<Float>?, band: ClosedRange<Float>, length L: Float, random: inout AquariumRandom,
                         reach: Float = 110) -> SIMD3<Float>? {
        buildHideMap(budget: .max)
        let spots = tapGlassState.hideMap.spots
        guard !spots.isEmpty else { return nil }
        var cands: [(Int, Float)] = []
        for (i, s) in spots.enumerated() {
            let q = s.position
            guard q.y >= band.lowerBound - 4, q.y <= band.upperBound + 4, s.depth >= (L > 12 ? 0.7 : 0.5) else { continue }
            guard abs(q.x) <= tank.width / 2 - 0.5 * L, q.z >= -tank.depth + 0.35 * L, q.z <= -0.4 * L else { continue }
            if let hs = hardscape, hs.distance(to: q) < 0.22 * L { continue }      // room for the body beside the rock
            var score = -14 * s.depth + random.range(0, 10)
            if let p {
                let d = simd_length(q - p)
                if d > reach { continue }
                score += d * 0.5
            }
            score += (q.z + tank.depth) * 0.25                                      // the back half rather than the front
            cands.append((i, score))
        }
        cands.sort { $0.1 < $1.1 }
        for (i, _) in cands.prefix(60) {
            let q = spots[i].position
            // the whole body: nose and tail along x and along z (it may face either way when it gets there), back and belly
            let pts: [SIMD3<Float>] = [SIMD3(0.45 * L, 0, 0), SIMD3(-0.45 * L, 0, 0), SIMD3(0, 0, 0.4 * L), SIMD3(0, 0, -0.4 * L),
                                       SIMD3(0, 0.2 * L, 0), SIMD3(0, -0.15 * L, 0)]
            if pts.allSatisfy({ hiddenFromCouch(q + $0) }) { return q }
        }
        return nil
    }

    /// Is p hidden from the couch camera by the hardscape or the plants? (The hide map's own test; animals that keep
    /// their own cover can use it to check.)
    public func hiddenFromCouch(_ p: SIMD3<Float>) -> Bool {
        if tapGlassState.hideMap.stems.isEmpty && tapGlassState.hideMap.clumps.isEmpty { prepareHideOccluders() }
        return occludedFromCouch(p)
    }

    /// Diagnostics (the render tool's `--hide-map`): how many spots, by height above the sand, and how long the build took.
    public func hideMapSummary() -> String {
        let t0 = DispatchTime.now().uptimeNanoseconds
        buildHideMap(budget: .max)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        let spots = tapGlassState.hideMap.spots
        let bands = Self.hideLayers.map { h in spots.filter { $0.aboveSand == h }.count }
        let deep = spots.filter { $0.depth >= 0.75 }.count
        let left = spots.filter { $0.position.x < 0 }.count
        return String(format: "hide map: %d spots (%d deep, %d left / %d right) in %.0f ms; by height ", spots.count, deep, left, spots.count - left, ms)
            + zip(Self.hideLayers, bands).map { String(format: "%.0f:%d", $0, $1) }.joined(separator: " ")
    }

    // MARK: building

    /// Per update: build a little of the hide map (spread over the first second or two of the scene).
    func stepHideMap() {
        if !tapGlassState.hideMap.built { buildHideMap(budget: 160) }
    }

    func prepareHideOccluders() {
        // not the reef's animals: feather dusters and anemones pull in at the knock, and an urchin's obstacle is its
        // spine reach, which a fish is not hidden behind (a tang "behind" one sat in plain view)
        let reef = Set((plantBed?.reef?.obstacles ?? []).map { SIMD3<Float>($0.base.x, $0.base.y, $0.base.z) })
        tapGlassState.hideMap.stems = stemObstacles.filter { $0.height > 6 && !reef.contains($0.base) }.sorted { $0.base.x < $1.base.x }
        tapGlassState.hideMap.clumps = plants?.coverPoints ?? []
    }

    private var hideGrid: (nx: Int, nz: Int, x0: Float, z0: Float) {
        let s = Self.hideStep
        let nx = Int((tank.width - 6) / s) + 1, nz = Int((tank.depth - 8) / s) + 1
        return (nx, nz, -tank.width / 2 + 3, -tank.depth + 3)
    }

    /// Test up to `budget` grid columns; when every column is done, collect the spots.
    func buildHideMap(budget: Int) {
        if tapGlassState.hideMap.built { return }
        let g = hideGrid
        let layers = Self.hideLayers
        let total = g.nx * g.nz
        if tapGlassState.hideMap.cursor == 0 {
            prepareHideOccluders()
            tapGlassState.hideMap.hidden = Array(repeating: false, count: total * layers.count)
        }
        var n = 0
        while tapGlassState.hideMap.cursor < total && n < budget {
            let c = tapGlassState.hideMap.cursor
            let x = g.x0 + Float(c / g.nz) * Self.hideStep, z = g.z0 + Float(c % g.nz) * Self.hideStep
            let sand = sandHeight(x: x, z: z)
            for (li, h) in layers.enumerated() {
                let p = SIMD3<Float>(x, sand + h, z)
                var ok = p.y < tank.waterline - 4
                if ok, let hs = hardscape { ok = hs.distance(to: p) > 1.2 }     // not inside a rock
                if ok { ok = occludedFromCouch(p) }
                tapGlassState.hideMap.hidden[c * layers.count + li] = ok
            }
            tapGlassState.hideMap.cursor += 1
            n += 1
        }
        guard tapGlassState.hideMap.cursor >= total else { return }
        // collect: a hidden cell is a spot; its depth is the share of its 8 neighbours (same layer) hidden too
        let hid = tapGlassState.hideMap.hidden
        func at(_ ix: Int, _ iz: Int, _ li: Int) -> Bool {
            ix >= 0 && iz >= 0 && ix < g.nx && iz < g.nz && hid[(ix * g.nz + iz) * layers.count + li]
        }
        var spots: [AquariumHideSpot] = []
        for ix in 0..<g.nx { for iz in 0..<g.nz { for li in layers.indices where at(ix, iz, li) {
            var k = 0
            for dx in -1...1 { for dz in -1...1 where !(dx == 0 && dz == 0) && at(ix + dx, iz + dz, li) { k += 1 } }
            if k < 3 { continue }           // a lone sliver behind a stem: no room for a body
            let x = g.x0 + Float(ix) * Self.hideStep, z = g.z0 + Float(iz) * Self.hideStep
            let h = layers[li]
            spots.append(AquariumHideSpot(position: SIMD3(x, sandHeight(x: x, z: z) + h, z), aboveSand: h, depth: Float(k) / 8))
        } } }
        tapGlassState.hideMap.spots = spots
        tapGlassState.hideMap.hidden = []
        tapGlassState.hideMap.built = true
    }

    /// March from p toward the couch camera; hidden if the hardscape, a plant stem column or a plant cover clump is in
    /// the way. (Like the crayfish's and the treasure chest's tests, with the plants added.)
    private func occludedFromCouch(_ p: SIMD3<Float>) -> Bool {
        let cam = SIMD3<Float>(0, tank.height / 2, 350 / tank.apparentDepthScale)
        let dir = simd_normalize(cam - p)
        let stems = tapGlassState.hideMap.stems
        let clumps = tapGlassState.hideMap.clumps
        // the ray shifts little in x across the tank: only stems within 12 cm of p.x can block it
        var lo = 0, hi = stems.count
        while lo < hi { let m = (lo + hi) / 2; if stems[m].base.x < p.x - 12 { lo = m + 1 } else { hi = m } }
        var t: Float = 0.5
        while t < 80 {
            let q = p + dir * t
            if q.z > -0.5 { return false }
            var step: Float = 1.5
            if let hs = hardscape {
                let d = hs.distance(to: q)
                if d < 0.3 { return true }
                step = max(0.5, min(1.5, d * 0.9))
            }
            var i = lo
            while i < stems.count && stems[i].base.x < p.x + 12 {
                let st = stems[i]
                if q.y > st.base.y && q.y < st.base.y + st.height {
                    let dx = q.x - st.base.x, dz = q.z - st.base.z
                    if dx * dx + dz * dz < st.radius * st.radius * 0.7 { return true }
                }
                i += 1
            }
            for c in clumps {
                let r = c.radius * 0.8
                if simd_length_squared(q - c.position) < r * r { return true }
            }
            t += step
        }
        return false
    }

    /// Record a knock: restart every animal's fright clock and the spreading.
    func startFright(time: TimeInterval, tap: AquariumGlassTap) {
        let n = (tapGlassState.fright?.count ?? 0) + 1
        tapGlassState.fright = AquariumFright(time: time, tap: tap, count: n)
        tapGlassState.hideMap.claims.removeAll()
    }

    static func hash01(_ x: UInt64) -> Float {
        var z = x &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Float(z >> 40) / Float(1 << 24)
    }
}

/// Overnight motion pass, look development: `AQ_MOTION_LOG=/abs/path` appends one line per event from the animals of the
/// motion package (the harness loses the app's stdout). Each line: scene time, who, what, the true-cm position and its
/// screen position (FishSociety.screen), so a clip's frames can be cropped round the animal.
enum AQMotionLog {
    static let file: UnsafeMutablePointer<FILE>? = ProcessInfo.processInfo.environment["AQ_MOTION_LOG"].flatMap { fopen($0, "a") }
    static var on: Bool { file != nil }
    static func write(_ t: Double, _ who: String, _ what: String, _ p: SIMD3<Float>) {
        guard let f = file else { return }
        let s = FishSociety.screen(p)
        fputs(String(format: "t=%7.2f %@ %@ pos (%.1f %.1f %.1f) screen (%.1f %.1f)\n", t, who, what, p.x, p.y, p.z, s.x, s.y), f)
        fflush(f)
    }
}
