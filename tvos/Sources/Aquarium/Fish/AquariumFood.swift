import Foundation
import SceneKit
import simd

// Round 4 (Justin 2026-11-12, 23:50): "we might need a feeding time where food gets sprinkled into the top like a fish
// tank in the fish the fish that like that come and get it, and then debris falls down to the bottom naturally in the
// bottom feeders, maybe go after that."
//
// A tank event. A pinch of flakes and a few pellets land on the surface near the front (tiny splash dimples); the
// flakes float and drift with the surface flow, soak and sink slowly on fluttering paths at their own rates (pellets
// sink sooner and faster); what nobody takes lies on the sand until a bottom fish finds it or it is gone a few minutes
// later. Fish eat by reaching a bit with the mouth and removing it (`eat`), may spit it out and take it again (`spit`).
// Deterministic: fixed 1/60 s steps from the scene's own random stream; the feeding times are a pure function of the
// seed and the scene state (never during the net's visit, never in the 20 s after a sleeve lands).
//
// Hooks for other components (the bottom crew, the reef): `AquariumFood.current` (the food of the scene being
// updated), `nearest(to:within:where:)`, `eat(_:)`. FishSociety.food points at it for the fish.

public final class AquariumFood: AquariumAnimals {
    public enum Kind: Int { case flake, pellet }
    public enum State: Int { case floating, sinking, bottom }
    public struct Bit {
        public let id: Int
        public var kind: Kind
        public var state: State
        public var pos: SIMD3<Float>
        public var vel: SIMD3<Float>
        var soak: Float            // seconds left floating
        var sink: Float            // sinking speed, cm/s
        var phase: Float           // flutter
        var flutter: Float         // flutter amplitude, cm/s
        var age: Float = 0
        var bottomAge: Float = 0
        var node: Int              // index in the node pool
    }

    public let node = SCNNode()
    public private(set) var bits: [Bit] = []
    /// When the current feeding started (scene time), nil when no food is in the water.
    public private(set) var feedStart: Double?
    /// The food of the scene being updated (one scene at a time in the app and the render tool).
    public static weak var current: AquariumFood?
    /// Look development: feeding times forced on (the render tool's `--feed t`, or AQ_FEED=t1,t2).
    public var forced: [Double] = []
    /// Minutes of music between feedings.
    public var interval: ClosedRange<Double> = (25 * 60)...(40 * 60)

    private weak var scene: AquariumScene?
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private var simTime: Double = 0
    private var nextID = 0
    private var nextFeed: Double = 0
    private var lastQuiet: Double = -100
    private var seenDisturb: Double = -1
    private var pool: [SCNNode] = []
    private var free: [Int] = []
    private static let step: Double = 1.0 / 60.0
    static let log = ProcessInfo.processInfo.environment["AQ_FEED_LOG"] != nil
    private static let poolSize = 48

    public init(scene: AquariumScene, label: String = "fish.food") {
        self.scene = scene
        baseRandom = scene.random.fork(label)
        rng = baseRandom
        node.name = label
        // the particles are built once (never at the event): flakes are thin, ragged-ish squares in three foods'
        // colours, pellets small brown balls; all in the water medium
        let colours: [(Double, Double, Double)] = [(0.72, 0.30, 0.12), (0.62, 0.48, 0.16), (0.30, 0.42, 0.14), (0.68, 0.20, 0.14)]
        for k in 0..<Self.poolSize {
            let g: SCNGeometry
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.roughness.contents = NSNumber(value: 0.7)
            if k % 8 == 7 {
                g = SCNSphere(radius: 0.28)
                (g as! SCNSphere).segmentCount = 8
                m.diffuse.contents = AQColor.aq(0.36, 0.22, 0.10)
            } else {
                let s = 0.45 + 0.35 * Double((k * 37) % 10) / 10
                g = SCNPlane(width: CGFloat(s), height: CGFloat(s * 0.8))
                let c = colours[k % colours.count]
                m.diffuse.contents = AQColor.aq(c.0, c.1, c.2)
                m.isDoubleSided = true
                m.transparency = 0.92
            }
            scene.applyWater(to: m)
            g.materials = [m]
            let n = SCNNode(geometry: g)
            n.isHidden = true
            n.name = "food.\(k)"
            node.addChildNode(n)
            pool.append(n)
        }
        reset()
        let env = ProcessInfo.processInfo.environment["AQ_FEED"] ?? ""
        forced = env.split(separator: ",").compactMap { Double($0) }
        Self.current = self
    }

    private func reset() {
        rng = baseRandom
        simTime = 0; nextID = 0; feedStart = nil; lastQuiet = -100; seenDisturb = -1
        nextFeed = rng.range(Float(interval.lowerBound), Float(interval.upperBound)).double
        bits.removeAll()
        free = Array((0..<Self.poolSize).reversed())
        for n in pool { n.isHidden = true }
    }

    /// Is anything left to eat (and since when)?
    public var active: Bool { !bits.isEmpty }

    /// The nearest bit to p within r cm that passes `filter`, or nil.
    public func nearest(to p: SIMD3<Float>, within r: Float, where filter: (Bit) -> Bool = { _ in true }) -> Bit? {
        var best: Bit?, bd = r * r
        for b in bits where filter(b) {
            let d = simd_length_squared(b.pos - p)
            if d < bd { bd = d; best = b }
        }
        return best
    }

    /// Eat bit `id` (it is gone); false if somebody was quicker.
    @discardableResult
    public func eat(_ id: Int) -> Bool {
        guard let k = bits.firstIndex(where: { $0.id == id }) else { return false }
        let b = bits.remove(at: k)
        pool[b.node].isHidden = true
        free.append(b.node)
        return true
    }

    /// Spit a bit back out (it was too big, or not to its taste): a new sinking bit at the mouth.
    public func spit(kind: Kind, at p: SIMD3<Float>, velocity v: SIMD3<Float>) {
        guard let n = free.popLast() else { return }
        bits.append(Bit(id: nextID, kind: kind, state: .sinking, pos: p, vel: v, soak: 0, sink: kind == .pellet ? 4 : 1.4,
                        phase: rng.range(0, 6.28), flutter: kind == .pellet ? 0.2 : 1.2, node: n))
        nextID += 1
    }

    /// Sprinkle a pinch now (look development; the app's own schedule calls it too).
    public func sprinkle() {
        guard let scene else { return }
        let t = scene.tank
        let x0 = rng.range(-28, 28), z0 = rng.range(-14, -6)
        let flakes = 30 + Int(rng.unit() * 10), pellets = 8 + Int(rng.unit() * 4)
        for k in 0..<(flakes + pellets) {
            guard let n = free.popLast() else { break }
            let pellet = k >= flakes
            // a pinch lands as a loose clump, flakes spread more than pellets
            let r = pellet ? 3 : 7
            let p = SIMD3<Float>(x0 + rng.gauss() * Float(r) * 0.6, t.waterline - 0.08, min(-1.5, z0 + rng.gauss() * Float(r) * 0.4))
            bits.append(Bit(id: nextID, kind: pellet ? .pellet : .flake, state: .floating, pos: p, vel: .zero,
                            soak: pellet ? rng.range(0.6, 2.5) : rng.range(3, 18), sink: pellet ? rng.range(3.5, 5.5) : rng.range(0.7, 2.2),
                            phase: rng.range(0, 6.28), flutter: pellet ? 0.15 : rng.range(0.6, 1.8), node: n))
            nextID += 1
        }
        for _ in 0..<3 {
            scene.splashes.append(AquariumSplash(x: x0 + rng.gauss() * 4, z: z0 + rng.gauss() * 2, strength: 0.04, entering: true))
        }
        feedStart = simTime
        if ProcessInfo.processInfo.environment["AQ_FEED_LOG"] != nil { print(String(format: "food: sprinkled %d flakes, %d pellets at t=%.1f, x %.0f z %.0f", flakes, pellets, simTime, x0, z0)) }
    }

    public func update(context: AquariumContext) {
        guard let scene else { return }
        Self.current = self
        if context.time + 1e-6 < simTime { reset() }
        for d in context.disturbances where d.time > seenDisturb && d.time <= context.time { seenDisturb = d.time; lastQuiet = d.time }
        if scene.net != nil { lastQuiet = context.time }
        let h = Float(Self.step)
        while simTime + Self.step <= context.time + 1e-7 {
            simTime += Self.step
            // the schedule: forced times (look development) at once; the regular one waits for a quiet tank (no net,
            // 20 s after the last disturbance, i.e. after a sleeve has landed)
            if let f = forced.first, simTime >= f { forced.removeFirst(); sprinkle() }
            if simTime >= nextFeed && simTime - lastQuiet > 20 && scene.net == nil && bits.isEmpty {
                sprinkle()
                nextFeed = simTime + Double(rng.range(Float(interval.lowerBound), Float(interval.upperBound)))
            }
            stepBits(h, context: context)
        }
        if bits.isEmpty { feedStart = nil }
        if Self.log, !bits.isEmpty, Int(context.time * 30) % 60 == 0 {
            let f = bits.filter { $0.state == .floating }.count, sk = bits.filter { $0.state == .sinking }.count
            print(String(format: "food: t=%.0f floating %d sinking %d on the sand %d", context.time, f, sk, bits.count - f - sk))
        }
        // pose the particles (flakes tumble as they flutter down; on the surface they lie flat)
        for b in bits {
            let n = pool[b.node]
            n.isHidden = false
            n.simdPosition = b.pos
            switch b.state {
            case .floating: n.simdOrientation = simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: b.phase, axis: SIMD3(0, 0, 1))
            case .sinking: n.simdOrientation = simd_quatf(angle: b.phase * 0.7, axis: simd_normalize(SIMD3(sin(b.phase), 0.4, cos(b.phase * 0.6))))
            case .bottom: n.simdOrientation = simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0))
            }
        }
        // the eyes go to the food (FishLookField's extra points)
        FishLookField.extraPoints = bits.prefix(8).map { FishLookPoint(position: $0.pos, velocity: $0.vel, salience: $0.state == .bottom ? 0.35 : 0.75) }
    }

    private func stepBits(_ h: Float, context: AquariumContext) {
        guard let scene, !bits.isEmpty else { return }
        let t = scene.tank
        var k = 0
        while k < bits.count {
            var b = bits[k]
            b.age += h
            switch b.state {
            case .floating:
                // carried by the surface current, a little wander of its own; soaks, then goes under
                let fl = context.flow.flow(at: SIMD3(b.pos.x, t.waterline - 1, b.pos.z), time: simTime)
                b.vel = SIMD3(fl.x * 1.1 + sin(b.phase + b.age * 0.7) * 0.3, 0, fl.z * 1.1 + cos(b.phase + b.age * 0.5) * 0.2)
                b.pos += b.vel * h
                b.pos.y = t.waterline - 0.08
                b.soak -= h
                if b.soak <= 0 { b.state = .sinking }
            case .sinking:
                // flutter: a flake side-slips as it tips, slows when it lies flat
                b.phase += h * (b.kind == .flake ? 2.4 : 0.8)
                let fl = context.flow.flow(at: b.pos, time: simTime) * 0.5
                let slow = b.kind == .flake ? (0.55 + 0.45 * abs(sin(b.phase))) : 1
                b.vel = SIMD3(fl.x + cos(b.phase) * b.flutter, -b.sink * slow, fl.z + sin(b.phase * 1.3) * b.flutter * 0.5)
                b.pos += b.vel * h
                b.pos.x = max(-t.width / 2 + 0.5, min(t.width / 2 - 0.5, b.pos.x))
                b.pos.z = max(-t.depth + 0.5, min(-0.5, b.pos.z))
                let ground = context.sandHeight(b.pos.x, b.pos.z) + 0.12
                if let hs = scene.hardscape, hs.distance(to: b.pos) < 0.2 {
                    // on a stone or the wood: it comes to rest there (a bottom fish or the shrimp may find it)
                    b.state = .bottom; b.vel = .zero
                }
                if b.pos.y <= ground { b.pos.y = ground; b.state = .bottom; b.vel = .zero }
            case .bottom:
                b.bottomAge += h
                if b.bottomAge > 200 {
                    // gone into the sand (or eaten by something too small to see)
                    pool[b.node].isHidden = true
                    free.append(b.node)
                    bits.remove(at: k)
                    continue
                }
            }
            bits[k] = b
            k += 1
        }
    }
}

private extension Float { var double: Double { Double(self) } }
