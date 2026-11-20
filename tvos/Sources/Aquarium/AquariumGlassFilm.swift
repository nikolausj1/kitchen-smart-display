import Foundation
import SceneKit
import Metal
import simd

// Round 4 (extras): what is ON the glass, seen from the room. Most of what sells a real tank is the glass:
//
// - a film on the inside of the front glass and of the two end panes: the algae (`AquariumGlassAlgae`, below: a
//   slow green-brown film and spot algae that grow over hours, are grazed off by the cleaners and fade back on a
//   cleaning day), small air bubbles clinging under the waterline (more toward the top and the corners), an older
//   faint water line or two above the meniscus, and dried water spots above the waterline;
// - all of it in one constant-lit fragment shader per pane over a plane a hair inside the glass (no geometry
//   per bubble or spot), alpha blended, not in the mirror passes. Its only changing input is the algae texture, an
//   `MTLTexture` the algae state rewrites in place (never a rebuilt `CGImage`: SceneKit keeps every image it is
//   given alive).
//
// Cost (`.appleTV`): one full-frame and two narrow alpha-blended planes, a few dozen ALU ops a pixel (about 0.2 to
// 0.3 ms at 1080p on the M1 Pro, measured with other jobs on the GPU); the algae update is about 0.02 ms a frame
// (growth once a second, local wipes, an r8 texture upload at most four times a second).

/// Anything that grazes algae off the glass publishes where its mouth is: (x, y, z) in true tank cm, w the radius
/// it cleans (cm). Points further than 2 cm from a pane are ignored. The snail, the pleco and the shrimp adopt it
/// below; other components may too.
public protocol AquariumGlassGrazer: AnyObject {
    var glassGrazePoints: [SIMD4<Float>] { get }
}

/// The algae on the inside of the glass as tank state: three grids (front, left end, right end, 0.5 cm cells) of
/// density 0 ... 1 that grow toward a patchy target over hours (stronger in the corners, along the gravel line and
/// just under the surface, light in the middle of the front where a magnet cleaner would go), are wiped by grazers
/// (clean tracks that slowly grow back) and fade back to nearly clean on a "cleaning day" every few days.
///
/// Live (the app) the state persists locally across launches (`UserDefaults`, key `aquarium.glassAlgae.v1`; never
/// the hub) and keeps growing while the app is closed. Offline (the render tool) it starts from a seeded age and is
/// deterministic. The visible maximum is a setting: `UserDefaults` `aquarium.algaeMax` (0 ... 1, default 0.35, low).
public final class AquariumGlassAlgae {
    public enum Pane: Int, CaseIterable { case front = 0, left, right }

    final class Grid {
        let w: Int, h: Int
        /// Size of the pane area in cm (u across, v down from the top).
        let size: SIMD2<Float>
        var a: [Float]
        var target: [Float]
        var bytes: [UInt8]
        let texture: MTLTexture?
        var dirty = true
        init(w: Int, h: Int, size: SIMD2<Float>, device: MTLDevice?) {
            self.w = w; self.h = h; self.size = size
            a = [Float](repeating: 0, count: w * h)
            target = a
            bytes = [UInt8](repeating: 0, count: w * h)
            if let d = device {
                let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
                td.usage = [.shaderRead]
                #if os(macOS)
                td.storageMode = .managed
                #else
                td.storageMode = .shared
                #endif
                texture = d.makeTexture(descriptor: td)
            } else { texture = nil }
        }
        func upload() {
            guard dirty, let t = texture else { return }
            for i in 0..<a.count { bytes[i] = UInt8(max(0, min(255, a[i] * 255 + 0.5))) }
            bytes.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w) }
            dirty = false
        }
    }

    public let tank: AquariumTankSpec
    let grids: [Grid]
    /// Growth time constant (hours of time, scene or wall clock): about two thirds of the way back in this long.
    public var growthHours: Float = 30
    /// The visible ceiling, 0 ... 1 (the setting; default low).
    public var maxLevel: Float
    /// How fast a grazer's mouth clears the film it sits on (per second, at its centre).
    public var grazeRate: Float = 0.9
    /// Days between cleaning days (live: wall clock), and how long the fade takes (s).
    public var cleaningEveryDays: ClosedRange<Double> = 3...6
    public var cleaningSeconds: Double = 90
    /// Scene time a cleaning day began (fading), nil when none is running. `startCleaningDay(at:)`.
    public private(set) var cleaningStart: Double?
    /// Live: persist and catch up across launches. Set by the scene from `AquariumScene.live` on the first update.
    var live = false

    private var lastGrowth: Double = -1
    private var lastUpload: Double = -1
    private var lastSave: Double = -1
    private var loaded = false
    private var nextCleaning: Date?
    private var rng: AquariumRandom
    private let offlineCleanAt: Double?
    static let defaultsKey = "aquarium.glassAlgae.v1"
    static let maxKey = "aquarium.algaeMax"
    /// The Settings row's steps (local only).
    public static let levels: [Double] = [0, 0.35, 0.7, 1.0]
    public static let levelNames = ["Clean", "Light", "Lived-in", "Grubby"]
    public static func levelIndex(_ v: Double) -> Int { levels.indices.min { abs(levels[$0] - v) < abs(levels[$1] - v) } ?? 2 }
    public static func stepCeiling(_ dir: Int, wrap: Bool) {
        let d = UserDefaults.standard
        let cur = levelIndex(d.object(forKey: maxKey) as? Double ?? 0.7)
        var n = cur + dir
        n = wrap ? (n % levels.count + levels.count) % levels.count : min(levels.count - 1, max(0, n))
        d.set(levels[n], forKey: maxKey)
    }

    init(tank: AquariumTankSpec, device: MTLDevice?, random: AquariumRandom, sandHeight: (Float, Float) -> Float) {
        self.tank = tank
        rng = random.fork("glassAlgae")
        let env = ProcessInfo.processInfo.environment
        let stored = UserDefaults.standard.object(forKey: AquariumGlassAlgae.maxKey) as? Double
        maxLevel = Float(env["AQ_ALGAE_MAX"].flatMap(Double.init) ?? stored ?? 0.7)
        offlineCleanAt = env["AQ_ALGAE_CLEAN"].flatMap(Double.init)
        let cell: Float = 0.5
        let W = tank.width, D = tank.depth, H = tank.waterline + 1
        grids = [Grid(w: Int(W / cell), h: Int(H / cell), size: SIMD2(W, H), device: device),
                 Grid(w: Int(D / cell), h: Int(H / cell), size: SIMD2(D, H), device: device),
                 Grid(w: Int(D / cell), h: Int(H / cell), size: SIMD2(D, H), device: device)]
        var r = rng.fork("pattern")
        let seed = UInt32(truncatingIfNeeded: r.next())
        for (k, g) in grids.enumerated() {
            for j in 0..<g.h {
                let y = H - (Float(j) + 0.5) * cell             // cm up from the floor
                for i in 0..<g.w {
                    let u = (Float(i) + 0.5) * cell
                    // world position of the cell (for the gravel line)
                    let x: Float, z: Float
                    switch k {
                    case 0: x = -W / 2 + u; z = -0.5
                    case 1: x = -W / 2 + 0.5; z = -u            // left pane: u runs toward the back
                    default: x = W / 2 - 0.5; z = -D + u        // right pane: u runs toward the front
                    }
                    let bed = sandHeight(x, z)
                    // overnight (shell): where it really grows on a kept tank, and little elsewhere: a faint film in the
                    // bottom corners (where the flow is weakest), a narrow band along the silicone of the vertical seams,
                    // a soft band just over the gravel line and a thin line at the waterline; the open glass nearly clean
                    let edgeDist = k == 0 ? min(u, W - u) : min(u, D - u)
                    let seam = exp(-edgeDist / 1.6)
                    let gravel = exp(-max(0, y - bed) / 2.2)
                    let cornerBottom = exp(-edgeDist / 9) * exp(-max(0, y - bed) / 9)
                    let wl = y < tank.waterline ? exp(-(tank.waterline - y) / 0.9) : (y < tank.waterline + 0.5 ? 0.6 : 0)
                    let patch = aqSmoothstep(0.30, 0.80, AQNoise.fbm(u / 7 + Float(k) * 31, y / 7, octaves: 4, seed: seed))
                    let fine = 0.70 + 0.6 * AQNoise.fbm(u / 1.8 + Float(k) * 17, y / 1.8, octaves: 3, seed: seed &+ 7)
                    let where_ = max(cornerBottom * 0.95, seam * 0.75, gravel * 0.55, wl * 0.6)
                    var t = (0.35 + 0.65 * patch) * where_ * fine + 0.025 * patch
                    if k == 0 {
                        // the magnet cleaner's sweep: the middle of the front stays cleanest
                        let mid = exp(-pow(u - W / 2, 2) / pow(W * 0.3, 2)) * aqSmoothstep(bed + 4, bed + 14, y) * (1 - aqSmoothstep(tank.waterline - 9, tank.waterline - 2, y))
                        t *= 1 - 0.6 * mid
                    }
                    if y > tank.waterline + 0.6 { t = 0 }
                    if y < bed - 0.5 { t *= 0.5 }                 // behind the gravel against the glass
                    g.target[j * g.w + i] = min(1, t)
                }
            }
        }
        // offline: a seeded age (hours of growth) so stills show a lived-in tank; deterministic
        let age = Float(env["AQ_ALGAE_AGE"].flatMap(Double.init) ?? 24)
        grow(hours: age)
    }

    public func grid(_ p: Pane) -> MTLTexture? { grids[p.rawValue].texture }

    /// Grow every cell toward its target times the ceiling for `hours`.
    func grow(hours: Float) {
        guard hours > 0 else { return }
        let k = 1 - exp(-hours / growthHours)
        for g in grids {
            for i in 0..<g.a.count {
                let goal = g.target[i] * maxLevel
                if g.a[i] < goal { g.a[i] += (goal - g.a[i]) * k } else { g.a[i] += (goal - g.a[i]) * min(1, k * 2) }
            }
            g.dirty = true
        }
    }

    /// Clear the film round a point on a pane: true cm, `radius` cm, `amount` 0 ... 1 of the density removed at the
    /// centre (a soft disc). Points further than 2 cm from every pane are ignored.
    public func wipe(at p: SIMD3<Float>, radius: Float, amount: Float) {
        let W = tank.width, D = tank.depth, H = tank.waterline + 1
        var pane: Int, u: Float
        if p.z > -2, abs(p.x) < W / 2 { pane = 0; u = p.x + W / 2 }
        else if p.x < -W / 2 + 2 { pane = 1; u = -p.z }
        else if p.x > W / 2 - 2 { pane = 2; u = D + p.z }
        else { return }
        let g = grids[pane]
        let v = H - p.y
        let cell = g.size.x / Float(g.w)
        let ci = Int(u / cell), cj = Int(v / cell), rc = Int(ceil(radius / cell))
        guard rc > 0 else { return }
        for j in max(0, cj - rc)...min(g.h - 1, cj + rc) {
            for i in max(0, ci - rc)...min(g.w - 1, ci + rc) {
                let du = (Float(i) + 0.5) * cell - u, dv = (Float(j) + 0.5) * cell - v
                let d = sqrt(du * du + dv * dv) / radius
                guard d < 1 else { continue }
                let f = amount * (1 - d * d)
                g.a[j * g.w + i] *= 1 - min(1, f)
            }
        }
        g.dirty = true
    }

    /// Start a cleaning day at scene time `t`: the film fades to a trace of itself over `cleaningSeconds`.
    public func startCleaningDay(at t: Double) {
        cleaningStart = t
        if live { scheduleNextCleaning(from: Date()) }
    }

    /// Mean density over the front glass (0 ... 1), for logs and tests.
    public var frontMean: Float { grids[0].a.reduce(0, +) / Float(grids[0].a.count) }

    func update(time: Double, dt: Double, grazers: [AquariumGlassGrazer]) {
        if live && !loaded { loaded = true; load() }
        if time < lastGrowth { lastGrowth = time; lastUpload = -1 }   // a backwards seek: keep the state, restart the clocks
        if lastGrowth < 0 { lastGrowth = time }
        if time - lastGrowth >= 1 {
            grow(hours: Float(time - lastGrowth) / 3600)
            lastGrowth = time
        }
        if dt > 0 {
            for gz in grazers {
                for p in gz.glassGrazePoints { wipe(at: SIMD3(p.x, p.y, p.z), radius: p.w, amount: grazeRate * Float(dt)) }
            }
        }
        if cleaningStart == nil {
            if let at = offlineCleanAt, !live, time >= at, time - dt < at { startCleaningDay(at: at) }
            if live, let n = nextCleaning, Date() >= n { startCleaningDay(at: time) }
        }
        if let c = cleaningStart, dt > 0 {
            let f = (time - c) / cleaningSeconds
            if f >= 1 || f < 0 { cleaningStart = nil; if live { save(time: time) } }
            else {
                // ease each cell toward a trace of its target (some always stays in the corners)
                let k = Float(min(1, dt / max(1, cleaningSeconds * (1 - f)) * 3))
                for g in grids { for i in 0..<g.a.count { let floor = g.target[i] * maxLevel * 0.03; g.a[i] += (floor - g.a[i]) * k }; g.dirty = true }
            }
        }
        if time - lastUpload >= 0.25 || lastUpload < 0 {
            for g in grids { g.upload() }
            lastUpload = time
        }
        if live && (lastSave < 0 || time - lastSave > 120) { save(time: time) }
    }

    // MARK: Persistence (live only, local)

    private func scheduleNextCleaning(from d: Date) {
        let days = rng.range(Float(cleaningEveryDays.lowerBound), Float(cleaningEveryDays.upperBound))
        nextCleaning = d.addingTimeInterval(Double(days) * 86400)
    }

    func save(time: Double) {
        lastSave = time
        var dict: [String: Any] = ["t": Date().timeIntervalSince1970]
        for (k, g) in grids.enumerated() {
            dict["g\(k)"] = Data(g.a.map { UInt8(max(0, min(255, $0 * 255 + 0.5))) })
            dict["d\(k)"] = [g.w, g.h]
        }
        if let n = nextCleaning { dict["next"] = n.timeIntervalSince1970 }
        UserDefaults.standard.set(dict, forKey: AquariumGlassAlgae.defaultsKey)
    }

    func load() {
        guard let dict = UserDefaults.standard.dictionary(forKey: AquariumGlassAlgae.defaultsKey),
              let t = dict["t"] as? Double else {
            scheduleNextCleaning(from: Date())
            return
        }
        for (k, g) in grids.enumerated() {
            guard let data = dict["g\(k)"] as? Data, let dims = dict["d\(k)"] as? [Int], dims == [g.w, g.h], data.count == g.a.count else { continue }
            for (i, b) in data.enumerated() { g.a[i] = Float(b) / 255 }
            g.dirty = true
        }
        if let n = dict["next"] as? Double { nextCleaning = Date(timeIntervalSince1970: n) } else { scheduleNextCleaning(from: Date()) }
        // it kept growing while the app was closed (at most a week of it)
        // it grows mostly while the tank is lit and running: a quarter of the time away counts (at most a week away)
        let away = max(0, min(7 * 86400, Date().timeIntervalSince1970 - t))
        grow(hours: Float(away / 3600) * 0.25)
    }
}

/// The planes that draw the film, one per pane, a hair inside the glass.
final class AquariumGlassFilm {
    let node = SCNNode()
    let algae: AquariumGlassAlgae
    private var materials: [SCNMaterial] = []
    private var lastLight: Float = -1

    init(tank: AquariumTankSpec, algae: AquariumGlassAlgae, seed: UInt64) {
        self.algae = algae
        node.name = "tank.glassFilm"
        let W = tank.width, D = tank.depth, H = tank.waterline + 1
        let top = tank.height
        // front: the whole pane, so the dried spots above the waterline are drawn too
        let s = Float(seed % 997)
        let front = SCNPlane(width: CGFloat(W), height: CGFloat(top))
        let fm = AquariumGlassFilm.material(texture: algae.grid(.front), size: SIMD2(W, top), algaeHeight: H, waterline: tank.waterline, seed: s)
        front.materials = [fm]
        let fn = SCNNode(geometry: front)
        fn.name = "tank.glassFilm.front"
        fn.simdPosition = SIMD3(0, top / 2, -0.04)
        fn.renderingOrder = 22
        node.addChildNode(fn)
        materials.append(fm)
        for sgn in [Float(-1), 1] {
            let p = SCNPlane(width: CGFloat(D), height: CGFloat(H))
            let m = AquariumGlassFilm.material(texture: algae.grid(sgn < 0 ? .left : .right), size: SIMD2(D, H), algaeHeight: H,
                                               waterline: tank.waterline, seed: s + (sgn < 0 ? 11 : 23))
            p.materials = [m]
            let n = SCNNode(geometry: p)
            n.name = sgn < 0 ? "tank.glassFilm.left" : "tank.glassFilm.right"
            n.simdEulerAngles = SIMD3(0, sgn < 0 ? Float.pi / 2 : -Float.pi / 2, 0)
            n.simdPosition = SIMD3(sgn * (W / 2 - 0.05), H / 2, -D / 2)
            n.renderingOrder = 22
            node.addChildNode(n)
            materials.append(m)
        }
        node.enumerateHierarchy { n, _ in n.castsShadow = false; n.categoryBitMask = 1 }
        // look development: wet glass from the start (AQ_GLASS_WET=0...1, at x = AQ_GLASS_WET_X)
        if let w = ProcessInfo.processInfo.environment["AQ_GLASS_WET"].flatMap(Float.init) {
            wet = w; wetX = Float(ProcessInfo.processInfo.environment["AQ_GLASS_WET_X"] ?? "") ?? 0; lastWetTime = 0
        }
    }

    /// Splash droplets on the glass above the waterline (round 4): a splash or the net leaving throws water at the
    /// glass under the light bar; the drops sit there and dry over a minute or two. Scene time based, deterministic.
    private var wet: Float = 0, wetX: Float = 0, lastWetTime: Double = -1, wetSeed: Float = 0
    func splash(x: Float, strength: Float, time: Double, base: Float = 0.35) {
        decay(to: time)
        wet = min(1, wet + base + 0.65 * strength)
        wetX = x; wetSeed = Float(Int(time * 7) % 97)
    }
    func decay(to time: Double) {
        if lastWetTime >= 0, time > lastWetTime { wet *= exp(-Float(time - lastWetTime) / 70) }
        if time < lastWetTime { wet = 0 }
        lastWetTime = time
    }
    private var lastWetSent: Float = -1
    func pushWet() {
        guard abs(wet - lastWetSent) > 0.01 || (wet == 0 && lastWetSent != 0) else { return }
        lastWetSent = wet
        if let m = materials.first { m.setValue(NSValue(scnVector4: SCNVector4(wet, wetX + 72, wetSeed, 0)), forKey: "aq_filmWet") }
    }

    /// The light on the glass follows the tank light (the mood's key relative to the build's).
    func setLight(_ k: Float) {
        guard abs(k - lastLight) > 0.005 else { return }
        lastLight = k
        for m in materials { m.setValue(NSNumber(value: k), forKey: "aq_filmLight") }
    }

    static func material(texture: MTLTexture?, size: SIMD2<Float>, algaeHeight: Float, waterline: Float, seed: Float) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = AquariumWater.white1x1()
        m.blendMode = .alpha
        m.writesToDepthBuffer = false
        m.isDoubleSided = false
        m.shaderModifiers = [.fragment: filmFragment]
        if let t = texture { m.setValue(SCNMaterialProperty(contents: t), forKey: "aq_algae") }
        m.setValue(NSValue(scnVector4: SCNVector4(size.x, size.y, algaeHeight, waterline)), forKey: "aq_filmA")
        m.setValue(NSValue(scnVector4: SCNVector4(seed, 0, 0, 0)), forKey: "aq_filmB")
        m.setValue(NSNumber(value: 1.0), forKey: "aq_filmLight")
        m.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_filmWet")
        return m
    }

    /// uv: x across the pane, y down. aq_filmA: (width cm, height cm of the plane, height of the algae texture's
    /// area from the floor, waterline). Premultiplied alpha out.
    static let filmFragment = """
    #pragma arguments
    texture2d<float> aq_algae;
    float4 aq_filmA;
    float4 aq_filmB;
    float aq_filmLight;
    float4 aq_filmWet;

    #pragma transparent
    #pragma body
    float2 fuv = _surface.diffuseTexcoord;
    float fx = fuv.x * aq_filmA.x;
    float fy = (1.0 - fuv.y) * aq_filmA.y;             // cm up from the floor
    float fWL = aq_filmA.w;
    float fSeed = aq_filmB.x;
    float3 fCol = float3(0.0);
    float fA = 0.0;
    // --- algae: the density field, broken up by fine noise, green to diatom brown by a slow noise
    if (fy < aq_filmA.z) {
        constexpr sampler fs(filter::linear, address::clamp_to_edge);
        float dens = aq_algae.sample(fs, float2(fuv.x, 1.0 - fy / aq_filmA.z)).r;
        float2 q = float2(fx, fy);
        float n1 = fract(sin(dot(floor(q * 3.1), float2(12.9898, 78.233)) + fSeed) * 43758.5453);
        float n2 = sin(q.x * 0.37 + sin(q.y * 0.29) * 2.0 + fSeed) * 0.5 + 0.5;
        float film = dens * (0.60 + 0.40 * n1) * 0.55;
        float3 green = float3(0.085, 0.15, 0.045), brown = float3(0.12, 0.11, 0.055);
        float3 ac = mix(green, brown, n2 * 0.5);
        // spot algae: hard round dots, more where the film is dense
        float2 cellP = floor(q / 0.7);
        float2 h = fract(sin(float2(dot(cellP, float2(127.1, 311.7)), dot(cellP, float2(269.5, 183.3))) + fSeed) * 43758.5453);
        float2 c = (cellP + 0.2 + 0.6 * h) * 0.7;
        float r = 0.05 + 0.07 * h.y;
        float dot1 = (h.x < dens * dens * 0.45) ? (1.0 - smoothstep(r * 0.7, r, length(q - c))) : 0.0;
        fCol = ac * film + float3(0.035, 0.085, 0.025) * dot1 * 0.9;
        fA = clamp(film + dot1 * 0.6, 0.0, 0.6);
    }
    // --- bubbles clinging to the glass under the waterline (more near the top and the ends)
    if (fy < fWL - 0.25) {
        float2 q = float2(fx, fy);
        float2 cellP = floor(q / 0.9);
        float2 h = fract(sin(float2(dot(cellP, float2(41.3, 289.1)), dot(cellP, float2(163.7, 97.9))) + fSeed * 1.7) * 43758.5453);
        float edge = min(fx, aq_filmA.x - fx);
        float p = 0.003 + 0.07 * exp(-(fWL - fy) / 2.5) + 0.035 * exp(-edge / 3.0) + 0.01 * exp(-fy / 5.0);
        float h3 = fract(h.x * 13.7 + h.y * 7.1);
        if (h3 < p) {
            float r = 0.04 + 0.16 * h.y * h.y + (h.x > 0.93 ? 0.10 : 0.0);
            float2 c = (cellP + 0.25 + 0.5 * h) * 0.9;
            float2 d2 = (q - c) / r;
            float d = length(d2);
            if (d < 1.0) {
                float ring = smoothstep(0.55, 0.92, d) * (1.0 - smoothstep(0.92, 1.0, d));
                float hl = exp(-dot(d2 - float2(-0.35, 0.40), d2 - float2(-0.35, 0.40)) / 0.035);
                float3 bc = float3(0.20, 0.25, 0.26) * ring + float3(0.5, 0.55, 0.58) * hl;
                float ba = clamp(ring * 0.65 + hl * 0.9 + 0.05, 0.0, 1.0);
                fCol = fCol * (1.0 - ba) + bc * ba;
                fA = fA + ba * (1.0 - fA);
            }
        }
    }
    // --- above the waterline: older water lines and dried spots (front pane only reaches here)
    if (fy > fWL + 0.45) {
        float above = fy - fWL;
        float wv = sin(fx * 0.61 + fSeed) * 0.12 + sin(fx * 1.7) * 0.05;
        float br = fract(sin(floor(fx * 0.9) * 17.3 + fSeed) * 43758.5453);
        float line1 = exp(-((above - 1.25 - wv) / 0.10) * ((above - 1.25 - wv) / 0.10)) * (0.35 + 0.65 * br) * 0.10;
        float line2 = exp(-((above - 2.6 + wv) / 0.14) * ((above - 2.6 + wv) / 0.14)) * br * 0.05;
        float2 q = float2(fx, fy);
        float2 cellP = floor(q / 0.6);
        float2 h = fract(sin(float2(dot(cellP, float2(73.1, 211.7)), dot(cellP, float2(19.5, 333.3))) + fSeed * 2.3) * 43758.5453);
        float spot = 0.0;
        if (h.x < 0.10 * exp(-above / 2.2)) {
            float r = 0.06 + 0.16 * h.y;
            float2 c = (cellP + 0.2 + 0.6 * h) * 0.6;
            float d = length(q - c) / r;
            spot = (1.0 - smoothstep(0.85, 1.0, d)) * (0.3 + 0.7 * smoothstep(0.45, 0.92, d)) * 0.10;
        }
        float m = clamp(line1 + line2 + spot, 0.0, 0.5);
        fCol = fCol * (1.0 - m) + float3(0.30, 0.30, 0.28) * m;
        fA = fA + m * (1.0 - fA);
    }
    // --- splash droplets under the light bar (after a net visit, a leap, a big splash), drying out
    if (fy > fWL + 0.3 && aq_filmWet.x > 0.01) {
        float2 q = float2(fx, fy);
        float2 cellP = floor(q / 0.45);
        float2 h = fract(sin(float2(dot(cellP, float2(91.7, 37.3)), dot(cellP, float2(53.1, 211.9))) + aq_filmWet.z) * 43758.5453);
        float near = exp(-abs(fx - aq_filmWet.y) / 30.0);
        if (h.x < aq_filmWet.x * near * 0.32) {
            float r = (0.05 + 0.13 * h.y) * (0.6 + 0.4 * aq_filmWet.x);
            float2 c = (cellP + 0.2 + 0.6 * h) * 0.45;
            float2 d2 = (q - c) / r;
            d2.y *= 0.85;                                   // a little heavier at the bottom
            float d = length(d2);
            if (d < 1.0) {
                float rim = smoothstep(0.6, 0.95, d) * (1.0 - smoothstep(0.95, 1.0, d));
                float hl = exp(-dot(d2 - float2(-0.3, 0.45), d2 - float2(-0.3, 0.45)) / 0.03);
                float3 dc = float3(0.015, 0.018, 0.018) * (1.0 - d) + float3(0.14, 0.15, 0.15) * rim + float3(0.8) * hl;
                float da = clamp(0.30 + rim * 0.25 + hl * 0.6, 0.0, 0.8);
                fCol = fCol * (1.0 - da) + dc * da;
                fA = fA + da * (1.0 - fA);
            }
        }
    }
    // --- a few drops run down toward the waterline, a wet trail behind them
    if (fy > fWL + 0.3 && aq_filmWet.x > 0.05) {
        float colW = 1.6;
        float ci = floor(fx / colW);
        float2 h = fract(sin(float2(ci * 17.13 + aq_filmWet.z, ci * 41.7 + 3.1)) * 43758.5453);
        float near = exp(-abs(fx - aq_filmWet.y) / 30.0);
        if (h.x < aq_filmWet.x * near * 0.35) {
            float top = aq_filmA.y - 0.6 - h.y * 2.0;                     // where it started, under the top edge
            float run = top - fWL - 0.4;
            float k = fract(scn_frame.time * (0.04 + 0.05 * h.y) + h.x * 7.0);
            float yd = top - run * k * k;                                 // slow start, then it runs
            float xd = (ci + 0.5) * colW + sin(yd * 1.7 + h.y * 6.0) * 0.15;
            float2 d2 = float2(fx - xd, (fy - yd) * 0.75) / 0.14;
            float d = length(d2);
            float trail = (fy > yd && fy < top) ? (1.0 - smoothstep(0.03, 0.07, abs(fx - xd - sin(fy * 1.7 + h.y * 6.0) * 0.15 + sin(yd * 1.7 + h.y * 6.0) * 0.15 - (sin(fy * 1.7 + h.y * 6.0) - sin(yd * 1.7 + h.y * 6.0)) * 0.15))) * 0.10 : 0.0;
            float drop = 1.0 - smoothstep(0.8, 1.0, d);
            float hl = exp(-dot(d2 - float2(-0.3, 0.4), d2 - float2(-0.3, 0.4)) / 0.04);
            float da = clamp(drop * 0.45 + trail + hl * 0.6, 0.0, 0.8);
            float3 dc = float3(0.03) * drop + float3(0.25, 0.27, 0.27) * trail + float3(0.85) * hl;
            fCol = fCol * (1.0 - da) + dc * da;
            fA = fA + da * (1.0 - fA);
        }
    }
    // --- the room, faintly, in the front pane (a soft window-shaped sheen high on the left; very subtle)
    if (aq_filmA.x > 100.0) {
        float2 rq = float2(fuv.x, fy / aq_filmA.y);
        float win = smoothstep(0.02, 0.10, rq.x) * (1.0 - smoothstep(0.24, 0.34, rq.x)) * smoothstep(0.42, 0.60, rq.y) * (1.0 - smoothstep(0.86, 0.95, rq.y));
        float sheen = win * 0.010 + 0.0025 * (1.0 - rq.y);
        fCol += float3(0.85, 0.9, 1.0) * sheen;
        fA = fA + sheen * (1.0 - fA);
    }
    fCol *= aq_filmLight;
    _output.color = float4(fCol, fA);
    """
}

// MARK: - The cleaners

extension AquariumSnail: AquariumGlassGrazer {
    /// The snail rasps the end pane where its foot is (about 2 cm across at 1.8x).
    public var glassGrazePoints: [SIMD4<Float>] { [SIMD4(position, 1.4)] }
}

extension AquariumShrimp: AquariumGlassGrazer {
    /// Shrimp pick at the film when they are on or next to the glass.
    public var glassGrazePoints: [SIMD4<Float>] { positions.map { SIMD4($0, 0.7) } }
}

extension AquariumPleco: AquariumGlassGrazer {
    /// The pleco's oral disc on the front glass while it rasps (it sits there for minutes: a clean patch).
    public var glassGrazePoints: [SIMD4<Float>] { glassRaspPoint.map { [SIMD4($0, 1.3 * lengthCM / 12)] } ?? [] }
}
