import Foundation
import SceneKit
import Metal
import simd

/// The treasure chest's own bubbles (overnight round): the air that escapes the chest when its lid lifts, and the odd
/// bubble that squeezes out of the lid seam between openings. Its own system with its own budget (the bubbler's stream
/// in `AquariumEquipment` keeps its budget to itself, and a burst into a full stream used to be dropped silently).
///
/// What a real bubble does, at the scale of a 2 to 9 mm air bubble in a home tank: it leaves almost at rest and
/// accelerates to a terminal speed set by its size (small ones slow and straight, 1 to 3 mm ones zigzag and spiral,
/// the biggest flatten into wobbling caps that rock as they rise); it grows a little as the pressure drops; the cloud
/// spreads into a cone and drifts with the filter's current; at the surface each one sits a moment as a flat dome,
/// pops and leaves a small ring (and, for the bigger ones, a ripple in the caustics).
///
/// Drawn as camera-facing quads (the camera never turns) written into one of three rotating Metal buffers, one draw
/// call. The shader treats each as a sphere of air in water: past the critical angle (48.6 degrees) the rim mirrors
/// the tank (bright above, dark gravel below), the centre shows the water behind bent outward, a bright crescent where
/// the light focuses at the bottom, a sharp highlight and a thin bright edge. The shading refracts a procedural
/// surround (the light bar above, the water's haze, the gravel), not the real frame behind: SceneKit gives a shader
/// modifier no access to the frame buffer (that would take a technique pass on the host view).
///
/// Quality: `rich` (the frame governor's top tier, `AquariumTreasureChest.applyPerformanceTier`) gives the full
/// counts, the refracted centre and the wobbling outline of the big bubbles; below it the counts halve and the
/// shading is the plain ring. Cost: CPU fixed steps over at most `budget` bubbles (a few microseconds each), one
/// transparent draw of at most `budget` small quads (overdraw only where a burst is thick, for a few seconds).
final class AquariumChestBubbles {
    enum Kind: UInt8 { case bubble = 0, ring = 1, fizz = 2 }
    struct B {
        var p: SIMD3<Float>
        var v: SIMD3<Float>
        var r0: Float
        var r: Float
        var phase: Float
        var wobF: Float
        var kind: Kind
        var state: UInt8 = 0      // 0 rising, 1 at the surface, 2 popping
        var age: Float = 0
        var timer: Float = 0
        var hold: Float = 0
        var drift = SIMD2<Float>(0, 0)
        var y0: Float
    }

    let node = SCNNode()
    /// Top tier: full counts and the refracting shader.
    var rich = true { didSet { material.setValue(NSNumber(value: rich ? 1 : 0), forKey: "aq_rich") } }
    /// Bubbles alive at once (bursts, fizz, the rings they leave).
    var budget: Int { rich ? 480 : 240 }
    var count: Int { bubbles.count }

    private var bubbles: [B] = []
    private var rng: AquariumRandom
    private let rng0: AquariumRandom
    private let tank: AquariumTankSpec
    private weak var caustics: AquariumCaustics?
    private let material: SCNMaterial
    private var lastRipple: Float = -10
    private var clock: Float = 0
    private static let cap = 520
    private static let stride = MemoryLayout<Float>.stride * 9   // position 3, uv 2, colour 4
    private struct Slot { let buffer: MTLBuffer; let geometry: SCNGeometry; let element: SCNGeometryElement }
    private var slots: [Slot] = []
    private var slotIndex = 0
    /// A one-bubble geometry with the same material, for the scene's warm-up (the pipeline compiles at load, not at
    /// the first leak).
    private(set) var warmupNode: SCNNode?
    static let rippleAmp: Float = 0.0019

    init(random: AquariumRandom, medium: AquariumMedium, tank: AquariumTankSpec, caustics: AquariumCaustics?, device: MTLDevice?) {
        rng0 = random; rng = random
        self.tank = tank
        self.caustics = caustics
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = AquariumWater.white1x1()
        m.blendMode = .alpha          // premultiplied: the reflected light adds, the rim hides what is behind
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        medium.apply(to: m, fragment: AquariumChestBubbles.fragment)
        m.setValue(NSNumber(value: 1), forKey: "aq_rich")
        material = m
        node.name = "chest.bubbles"
        node.renderingOrder = 12
        node.castsShadow = false
        if let d = device ?? MTLCreateSystemDefaultDevice() { makeSlots(device: d) }
        // warm-up: one quad of each kind
        var w = AQMesh()
        for (k, x) in [(Float(0), Float(-1)), (1, 0), (2, 1)] {
            let b = UInt32(w.vertexCount)
            for (cx, cy) in [(Float(0), Float(0)), (1, 0), (0, 1), (1, 1)] {
                w.add(SIMD3(x + cx * 0.5, cy * 0.5, 0), SIMD3(0, 0, 1), SIMD2(cx, 1 - cy), SIMD4(0.5, k, 0.3, 1))
            }
            w.quad(b, b + 1, b + 2, b + 3)
        }
        let wg = w.geometry(); wg.materials = [m]
        let wn = SCNNode(geometry: wg); wn.name = "chest.bubbles.warmup"; wn.renderingOrder = 12; wn.castsShadow = false
        warmupNode = wn
    }

    private func makeSlots(device: MTLDevice) {
        let cap = AquariumChestBubbles.cap
        var idx = [UInt32](); idx.reserveCapacity(cap * 6)
        for i in 0..<cap { let b = UInt32(i * 4); idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2] }
        let idxData = idx.withUnsafeBufferPointer { Data(buffer: $0) }
        let s = AquariumChestBubbles.stride
        for _ in 0..<3 {
            guard let buf = device.makeBuffer(length: cap * 4 * s, options: .storageModeShared) else { return }
            memset(buf.contents(), 0, buf.length)
            let pos = SCNGeometrySource(buffer: buf, vertexFormat: .float3, semantic: .vertex, vertexCount: cap * 4, dataOffset: 0, dataStride: s)
            let uv = SCNGeometrySource(buffer: buf, vertexFormat: .float2, semantic: .texcoord, vertexCount: cap * 4, dataOffset: 12, dataStride: s)
            let col = SCNGeometrySource(buffer: buf, vertexFormat: .float4, semantic: .color, vertexCount: cap * 4, dataOffset: 20, dataStride: s)
            let el = SCNGeometryElement(data: idxData, primitiveType: .triangles, primitiveCount: cap * 2, bytesPerIndex: 4)
            el.primitiveRange = NSRange(location: 0, length: 0)
            let g = SCNGeometry(sources: [pos, uv, col], elements: [el])
            g.materials = [material]
            slots.append(Slot(buffer: buf, geometry: g, element: el))
        }
    }

    func reset() { bubbles.removeAll(keepingCapacity: true); rng = rng0; lastRipple = -10; clock = 0; node.geometry = nil }

    /// Release `count` bubbles at `p` (true cm) over a disc `spread` cm across, radii in `sizes` (cm, skewed small),
    /// starting nearly at rest with an upward push up to `kick` cm/s and an outward slip.
    func emit(at p: SIMD3<Float>, count: Int, sizes: ClosedRange<Float>, spread: SIMD2<Float>, kick: Float, skew: Float = 1.8) {
        for _ in 0..<count where bubbles.count < budget {
            let u = pow(rng.unit(), skew)
            let r0 = sizes.lowerBound + (sizes.upperBound - sizes.lowerBound) * u
            let off = SIMD2(rng.gauss() * spread.x * 0.5, rng.gauss() * spread.y * 0.5)
            let q = p + SIMD3(off.x, rng.range(0, 0.5), off.y)
            var b = B(p: q, v: SIMD3(off.x * 0.6, rng.range(0.2, 1) * kick, off.y * 0.6), r0: r0, r: r0, phase: rng.range(0, 6.283),
                      wobF: rng.range(3.2, 6.5), kind: r0 < 0.035 ? .fizz : .bubble, y0: q.y)
            // the cloud spreads into a cone: each its own sideways slip, outward from the vent
            b.drift = simd_normalize(off + SIMD2(rng.gauss(), rng.gauss()) * 0.3 + 1e-4) * rng.range(0.4, 2.4) * (b.kind == .fizz ? 1.4 : 1)
            bubbles.append(b)
        }
    }

    /// Terminal rise speed in still water (cm/s) for radius r (cm).
    @inline(__always) static func terminal(_ r: Float) -> Float {
        r < 0.04 ? 1.2 + 4200 * r * r : min(25, 7.9 + 160 * (r - 0.04))
    }

    func step(dt: Float, time: Double, flow: (SIMD3<Float>) -> SIMD3<Float>) {
        clock += dt
        let top = tank.waterline
        var rings: [(SIMD3<Float>, Float)] = []
        var i = 0
        while i < bubbles.count {
            var b = bubbles[i]
            b.age += dt
            var remove = false
            switch b.state {
            case 2:
                b.timer += dt
                if b.timer > (b.kind == .ring ? 0.6 : 0.06) { remove = true }
            case 1:
                b.timer += dt
                let f = flow(SIMD3(b.p.x, top - 0.5, b.p.z))
                b.p.x += f.x * dt * 0.6; b.p.z += f.z * dt * 0.6
                if b.timer > b.hold {
                    b.state = 2; b.timer = 0
                    if b.kind == .bubble && b.r > 0.05 { rings.append((SIMD3(b.p.x, top - 0.08, b.p.z), b.r)) }
                }
            default:
                // a few percent bigger by the surface (the pressure drop over 40 cm of water, exaggerated a little)
                b.r = b.r0 * (1 + 0.10 * max(0, (b.p.y - b.y0) / top))
                let f = flow(b.p)
                let vt = AquariumChestBubbles.terminal(b.r)
                // velocity relaxes toward the water's plus the bubble's slip: small ones follow the water closely,
                // the big ones take a moment to get going
                let tau = 0.05 + 1.1 * b.r
                let spreadFade = max(0.25, 1 - b.age * 0.35)
                var goal = SIMD3<Float>(f.x + b.drift.x * spreadFade, f.y + vt, f.z + b.drift.y * spreadFade)
                if b.kind == .bubble && b.r > 0.06 {
                    let w = b.phase + b.age * b.wobF * 6.283
                    if b.r < 0.24 {
                        // zigzag in a slowly turning plane, a spiral for the larger ones
                        let amp = vt * (b.r > 0.14 ? 0.17 : 0.24)
                        let plane = b.phase * 3 + b.age * 0.8
                        goal.x += cos(plane) * sin(w) * amp + (b.r > 0.1 ? cos(w) * amp * 0.45 * sin(plane) : 0)
                        goal.z += sin(plane) * sin(w) * amp
                    } else {
                        // caps rock and wander
                        goal.x += sin(w * 0.55) * vt * 0.10
                        goal.z += cos(w * 0.42) * vt * 0.08
                    }
                }
                b.v += (goal - b.v) * min(1, dt / tau)
                b.p += b.v * dt
                b.p.x = max(-tank.width / 2 + 0.4, min(tank.width / 2 - 0.4, b.p.x))
                b.p.z = max(-tank.depth + 0.4, min(-0.4, b.p.z))
                if b.p.y >= top - b.r * 0.6 {
                    b.p.y = top - b.r * 0.6; b.state = 1; b.timer = 0
                    b.hold = b.kind == .fizz ? rng.range(0.02, 0.08) : rng.range(0.05, 0.3) + b.r * 2.0
                }
                if b.age > 40 { remove = true }
            }
            if remove { bubbles.swapAt(i, bubbles.count - 1); bubbles.removeLast(); continue }
            bubbles[i] = b
            i += 1
        }
        for (p, r) in rings where bubbles.count < budget {
            var rb = B(p: p, v: .zero, r0: r, r: r, phase: rng.range(0, 6.283), wobF: 0, kind: .ring, y0: p.y)
            rb.state = 2
            bubbles.append(rb)
            // the bigger pops ruffle the surface: a faint ripple in the caustics (rate-limited, the kernel has 8 slots)
            if r > 0.11, clock - lastRipple > 0.22, let c = caustics {
                lastRipple = clock
                let now = Float(time)
                c.ripples.removeAll { $0.amp == AquariumChestBubbles.rippleAmp && now - $0.t0 > 1.6 }
                if c.ripples.filter({ $0.amp == AquariumChestBubbles.rippleAmp }).count < 3 {
                    c.ripples.append(AquariumCaustics.Ripple(center: SIMD2(p.x, p.z), t0: now, amp: AquariumChestBubbles.rippleAmp,
                                                             k: 3.6, speed: 15, decay: 2.2, width: 0.7))
                }
            }
        }
    }

    /// Write the quads. uv: corner (0...1). colour: (fade, kind + 0.5 x cap amount, wobble phase / 2 pi, 1).
    func writeGeometry(time: Double) {
        guard !slots.isEmpty else { return }
        slotIndex = (slotIndex + 1) % slots.count
        let slot = slots[slotIndex]
        let cap = AquariumChestBubbles.cap
        let n = min(bubbles.count, cap)
        let f = slot.buffer.contents().bindMemory(to: Float.self, capacity: cap * 4 * 9)
        var o = 0
        let t = Float(time)
        for k in 0..<n {
            let b = bubbles[k]
            var rx = max(b.r * 1.15, 0.1), ry = rx
            var fade: Float = 1, kind: Float = 0, capAmt: Float = 0
            switch b.state {
            case 2:
                if b.kind == .ring {
                    let q = b.timer / 0.6
                    rx = 0.2 + (1.0 + b.r * 4) * q; ry = rx * 0.17; fade = (1 - q) * (1 - q) * 0.7; kind = 1
                } else {
                    let q = b.timer / 0.06
                    rx *= 1 + 0.5 * q; ry = rx * 0.45; fade = (1 - q) * 0.8
                }
            case 1:
                // a flat dome on the surface
                rx *= 1.25; ry = rx * 0.5; fade = 0.9; capAmt = 0.6
            default:
                if b.kind == .fizz {
                    kind = 2; rx = 0.07; ry = rx; fade = 0.45 * min(1, b.age * 4)
                } else if b.r > 0.07 {
                    // flatter as they grow (an oblate spheroid, then a cap), the shape oscillating
                    let wob = sin(b.phase + t * b.wobF * 2.2) * min(0.09, (b.r - 0.07) * 0.5)
                    let a = max(0.56, 1 - (b.r - 0.07) * 1.35) + wob
                    ry = rx * a; rx *= 1 + (1 - a) * 0.22
                    capAmt = min(1, max(0, (b.r - 0.16) / 0.2))
                    // a little room in the quad for the outline's wobble
                    rx *= 1 + 0.12 * capAmt; ry *= 1 + 0.12 * capAmt
                }
                fade *= min(1, b.age * 6)
            }
            let p = b.p
            let ph = b.phase / 6.283
            for (cx, cy) in [(Float(0), Float(0)), (1, 0), (0, 1), (1, 1)] {
                f[o] = p.x + (cx * 2 - 1) * rx; f[o + 1] = p.y + (cy * 2 - 1) * ry; f[o + 2] = p.z
                f[o + 3] = cx; f[o + 4] = 1 - cy
                f[o + 5] = fade; f[o + 6] = kind + 0.5 * capAmt * 0.98; f[o + 7] = ph; f[o + 8] = 1
                o += 9
            }
        }
        slot.element.primitiveRange = NSRange(location: 0, length: n * 2)
        node.geometry = n > 0 ? slot.geometry : nil
    }

    // MARK: Shader

    static let fragment: String = [AQShaders.mediumFunctions, envFunction, "#pragma arguments", AQShaders.mediumArguments, "float aq_rich;",
                                   "#pragma transparent", "#pragma body", AQShaders.worldPos, body].joined(separator: "\n")

    /// What a bubble sees around it: the light bar through the surface above, the water's own haze level with it,
    /// the gravel below. Used for the mirrored rim and the bent view through the centre.
    static let envFunction = """
    float3 aqc_env(float3 r, float3 haze, float t) {
        float3 mid = haze * 1.7 + float3(0.02, 0.03, 0.03);
        if (r.y > 0.0) {
            float up = smoothstep(0.05, 0.8, r.y);
            float3 sky = float3(1.55, 1.70, 1.66) * (0.85 + 0.15 * sin(r.x * 11.0 + t * 1.7) * sin(r.z * 7.0 - t * 1.1));
            return mix(mid, sky, up * up);
        }
        return mix(mid, float3(0.10, 0.085, 0.06), smoothstep(0.0, -0.55, r.y));
    }
    """

    static let body = """
    float2 c = _surface.diffuseTexcoord * 2.0 - 1.0;
    float bFade = _surface.diffuse.r;
    float bGk = _surface.diffuse.g;
    float bKind = floor(bGk + 0.01);
    float bCap = saturate((bGk - bKind) * 2.0);
    float bPh = _surface.diffuse.b * 6.2832;
    float bT = scn_frame.time;
    float3 col = float3(0.0);
    float alpha = 0.0;
    if (bKind < 0.5) {
        // the outline: round, the big ones wobbling (modes 2 and 3) with a flatter underside
        float ang = atan2(c.y, c.x);
        float wob = aq_rich > 0.5 ? bCap * (0.055 * sin(2.0 * ang + bPh + bT * 10.0) + 0.035 * sin(3.0 * ang - bPh * 1.7 + bT * 14.0)) : 0.0;
        float2 q = c;
        if (q.y < 0.0) { q.y *= 1.0 + 0.5 * bCap; }
        float R = (1.0 - 0.1 * bCap) * (1.0 + wob);
        float d = length(q) / R;
        float aa = max(fwidth(d) * 1.2, 0.02);
        float inside = 1.0 - smoothstep(1.0 - aa, 1.0, d);
        float dd = min(d, 0.999);
        float2 dir2 = q / max(length(q), 1e-4);
        float3 n = float3(dir2 * dd, sqrt(1.0 - dd * dd));
        // past the critical angle (sin > 1/1.33) the air-water boundary is a mirror: the rim shows the tank around
        float tir = smoothstep(0.66, 0.80, dd);
        float3 r = reflect(float3(0.0, 0.0, -1.0), n);
        float3 envR = aqc_env(r, aq_haze, bT);
        // through the centre: rays bend away from the axis, the water behind seen minified and a little brighter on top
        float3 envT = aqc_env(normalize(float3(n.xy * 1.7, -1.0)), aq_haze, bT);
        float centre = aq_rich > 0.5 ? 0.55 : 0.0;
        col = envR * tir * 0.95 + envT * (1.0 - tir) * centre * 0.42;
        alpha = tir * 0.82 + (1.0 - tir) * (aq_rich > 0.5 ? 0.30 : 0.06);
        // the light focused through the bubble: a bright crescent low inside the rim
        float cres = smoothstep(0.42, 0.84, dd) * (1.0 - smoothstep(0.9, 1.0, dd)) * smoothstep(0.05, 0.85, -dir2.y);
        col += float3(0.88, 0.96, 1.0) * cres * 1.25;
        // the light bar's sharp reflection, top left, and a thin bright edge all round
        float2 h = c - float2(-0.30, 0.42) * R;
        col += float3(1.0) * exp(-dot(h, h) / (0.010 + 0.01 * bCap)) * 3.6;
        col += float3(0.82, 0.93, 1.0) * exp(-((d - 0.955) / 0.03) * ((d - 0.955) / 0.03)) * 0.9;
        col *= inside; alpha *= inside;
    } else if (bKind < 1.5) {
        // the ring a pop leaves, seen nearly edge-on from below
        float d = length(c);
        col = float3(0.8, 0.92, 1.0) * exp(-((d - 0.85) / 0.07) * ((d - 0.85) / 0.07)) * 1.3;
        alpha = 0.0;
    } else {
        // fizz: specks too small to resolve, a soft bright point with a hint of a dark edge
        float d = length(c);
        col = float3(0.85, 0.95, 1.0) * (1.0 - smoothstep(0.2, 0.9, d)) * 1.15;
        alpha = 0.25 * (1.0 - smoothstep(0.6, 1.0, d));
    }
    col *= bFade; alpha *= bFade;
    col = aq_medium(col, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 1.0);
    _output.color = float4(col, alpha);
    """
}
