import Foundation
import SceneKit
import simd

// Nudibranchs (round 4, `softbody`, key `nudibranch`): small vivid sea slugs, 3 to 5 cm, crawling slowly over the
// rock with their rhinophores waving and the gill plume swaying. Three colour forms: blue with gold lines and an
// orange plume (Hypselodoris), white with orange spots (Felimida / Limacia style), purple with a yellow margin
// (Hypselodoris bullocki style). One procedural mesh and one draw call each; the motion of the soft parts is in the
// vertex shader, the glide on the CPU (fixed 60 Hz steps): the slug keeps to the hardscape's surface (the SDF), its
// heading wandering, turning back at edges it cannot follow.

public final class AquariumNudibranchs: AquariumAnimals {
    public enum Form: Int, CaseIterable { case blueGold, whiteOrange, purpleYellow }
    public let node = SCNNode()
    public private(set) var triangleCount = 0
    public var positions: [SIMD3<Float>] { slugs.map(\.p) }

    weak var scene: AquariumScene?
    let seed: UInt64
    let count: Int
    let h: Float = 1 / 60
    var simTime: Double = 0
    var started = false
    var rng: AquariumRandom
    var nodes: [SCNNode] = []
    var mats: [SCNMaterial] = []

    struct Slug {
        var p = SIMD3<Float>.zero
        var up = SIMD3<Float>(0, 1, 0)
        var fwd = SIMD3<Float>(1, 0, 0)
        var speed: Float = 0.4
        var crawl: Float = 0.4         // its own crawl speed (speed is 0 while frozen)
        var turn: Float = 0
        var turnT: Float = 0
        var size: Float = 1
        var phase: Float = 0
        /// Round 5: after a knock, the scene time the fright clock lets it crawl again (it just stops; a slug cannot hide).
        var frozenUntil: Double = -1
    }
    var slugs: [Slug] = []
    var lastKnock: Double = -1

    public init(scene: AquariumScene, count: Int = 3, seed: UInt64 = 97) {
        self.scene = scene
        self.seed = seed
        self.count = count
        rng = scene.random.fork("nudibranch.\(seed)")
        node.name = "nudibranchs"
        for i in 0..<count {
            let form = Form(rawValue: i % 3) ?? .blueGold
            let g = AquariumNudibranchs.geometry(form: form)
            triangleCount += g.1
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = AquariumPlantBed.whiteTexture ?? AQColor.white
            m.roughness.contents = NSNumber(value: 0.35)
            m.metalness.contents = NSNumber(value: 0)
            m.clearCoat.contents = NSNumber(value: 0.5)
            m.clearCoatRoughness.contents = NSNumber(value: 0.2)
            scene.medium.apply(to: m, extra: [.geometry: AQNudiShaders.geometry, .surface: AQNudiShaders.surface])
            m.setValue(NSNumber(value: Float(form.rawValue)), forKey: "aq_nform")
            m.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_nt")
            g.0.materials = [m]
            let n = SCNNode(geometry: g.0)
            n.name = "nudibranch.\(i)"
            node.addChildNode(n)
            nodes.append(n); mats.append(m)
        }
        if let f = nodes.first { scene.registerWarmup(f) }
        reset()
    }

    func sdf(_ p: SIMD3<Float>) -> Float {
        let hs = scene?.hardscape?.distance(to: p) ?? 99
        let sy = p.y - (scene?.sandHeight(x: p.x, z: p.z) ?? 0)
        return min(hs, sy)
    }
    func grad(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let e: Float = 0.3
        let g = SIMD3<Float>(sdf(p + SIMD3(e, 0, 0)) - sdf(p - SIMD3(e, 0, 0)), sdf(p + SIMD3(0, e, 0)) - sdf(p - SIMD3(0, e, 0)),
                             sdf(p + SIMD3(0, 0, e)) - sdf(p - SIMD3(0, 0, e)))
        let l = simd_length(g)
        return l > 1e-5 ? g / l : SIMD3(0, 1, 0)
    }

    /// The camera can see this point (no stone in the way): slugs start where they can be seen.
    func visible(_ p: SIMD3<Float>, hs: AquariumHardscape, tank: AquariumTankSpec) -> Bool {
        let cam = SIMD3<Float>(0, tank.height / 2, 350 / tank.apparentDepthScale)
        let dir = simd_normalize(cam - p)
        var t: Float = 1
        while t < 80 { let q = p + dir * t; if q.z > 0 { return true }; let d = hs.distance(to: q); if d < 0.2 { return false }; t += max(0.4, d * 0.9) }
        return true
    }

    func reset() {
        var r = rng
        slugs = []
        guard let sc = scene else { return }
        let t = sc.tank
        // start on rock in view: probe down from above for stone tops and faces near the front
        var spots = [SIMD3<Float>]()
        if let hs = sc.hardscape {
            for _ in 0..<400 {
                let x = r.range(-t.width / 2 + 12, t.width / 2 - 12), z = r.range(-t.depth * 0.7, -6)
                var y: Float = 40
                while y > 0 { let d = hs.distance(to: SIMD3(x, y, z)); if d < 0.2 { break }; y -= max(0.3, d * 0.8) }
                if y > sc.sandHeight(x: x, z: z) + 3, visible(SIMD3(x, y + 0.6, z), hs: hs, tank: t) { spots.append(SIMD3(x, y, z)) }
                if spots.count > 40 { break }
            }
        }
        for i in 0..<count {
            var s = Slug()
            s.p = spots.isEmpty ? SIMD3(r.range(-30, 30), 0, r.range(-20, -8)) : spots[(i * 7 + Int(r.range(0, 5))) % spots.count]
            if spots.isEmpty { s.p.y = sc.sandHeight(x: s.p.x, z: s.p.z) }
            s.up = grad(s.p + SIMD3(0, 0.5, 0))
            let a = r.range(0, 6.28)
            s.fwd = simd_normalize(SIMD3(cos(a), 0, sin(a)) - s.up * simd_dot(SIMD3(cos(a), 0, sin(a)), s.up) + SIMD3(1e-4, 0, 0))
            s.speed = r.range(0.3, 0.55); s.crawl = s.speed
            s.size = r.range(0.85, 1.15)
            s.phase = r.range(0, 10)
            slugs.append(s)
        }
        rng = r
        simTime = 0
        lastKnock = -1
        started = true
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-9 < simTime || !started { reset() }
        var steps = 0
        while simTime + Double(h) <= context.time + 1e-9 {
            simTime += Double(h)
            step(context)
            steps += 1
            if steps > 60 * 600 { break }
        }
        apply()
    }

    func step(_ ctx: AquariumContext) {
        let t = ctx.tank
        for d in ctx.disturbances where d.glassTap != nil && d.time > lastKnock && d.time <= simTime {
            lastKnock = d.time
            guard let sc = scene else { continue }
            for i in slugs.indices {
                let id = Int(truncatingIfNeeded: seed) &* 16 &+ i
                slugs[i].frozenUntil = sc.frightRelease(id: id, boldness: AquariumScene.boldness(id: id)) ?? (d.time + 7)
            }
        }
        for i in slugs.indices {
            var s = slugs[i]
            s.speed = simTime < s.frozenUntil ? 0 : s.crawl
            s.turnT -= h
            if s.turnT <= 0 { var r = rng; s.turn = r.range(-0.25, 0.25); s.turnT = r.range(3, 9); rng = r }
            // turn about the surface normal; look ahead: if the surface drops away or walls up sharply, turn harder
            var f = simd_quatf(angle: s.turn * h, axis: s.up).act(s.fwd)
            let ahead = s.p + f * 1.5 + s.up * 0.4
            let da = sdf(ahead)
            if da > 1.2 || ahead.z > -2 || abs(ahead.x) > t.width / 2 - 4 || ahead.z < -t.depth + 3 {
                f = simd_quatf(angle: 1.2 * h, axis: s.up).act(f)
            }
            var p = s.p + f * s.speed * h * (0.8 + 0.2 * sin(Float(simTime) * 1.3 + s.phase))
            // back onto the surface
            for _ in 0..<2 { let d = sdf(p); p -= grad(p) * (d - 0.05) }
            let n = grad(p + s.up * 0.3)
            s.up = simd_normalize(s.up + (n - s.up) * min(1, h * 3))
            s.fwd = simd_normalize(f - s.up * simd_dot(f, s.up) + SIMD3(1e-5, 0, 0))
            s.p = p
            slugs[i] = s
        }
    }

    func apply() {
        for (i, s) in slugs.enumerated() where i < nodes.count {
            let side = simd_normalize(simd_cross(s.fwd, s.up))
            nodes[i].simdTransform = simd_float4x4(columns: (SIMD4(s.fwd * s.size, 0), SIMD4(s.up * s.size, 0), SIMD4(side * s.size, 0), SIMD4(s.p, 1)))
            mats[i].setValue(NSValue(scnVector4: SCNVector4(Float(simTime.truncatingRemainder(dividingBy: 1000)) + s.phase, s.speed, 0, 0)), forKey: "aq_nt")
        }
    }

    // MARK: - Geometry

    /// Local frame: forward +x, up +y; about 4 cm long. texcoord0 = (along 0..1, part * 10 + around): part 0 body,
    /// 1 rhinophores (along = height 0..1), 2 gill branches (along = height), 3 the foot's skirt.
    static func geometry(form: Form) -> (SCNGeometry, Int) {
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), uv = [SIMD2<Float>](), idx = [UInt32]()
        func add(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ u: SIMD2<Float>) -> UInt32 { pos.append(p); nrm.append(simd_normalize(n)); uv.append(u); return UInt32(pos.count - 1) }
        let L: Float = 4.2
        // body: a slug, flat sole, a raised notum, rounded head, tapering tail
        let nr = 22, ns = 16
        var rows = [UInt32]()
        for i in 0...nr {
            let f = Float(i) / Float(nr)
            let x = L * (0.5 - f)            // head at +x
            // a blunt rounded head, the broad notum, a tail tapering out behind the mantle
            let w: Float = 0.66 * sqrt(aqSmoothstep(0, 0.14, f)) * (1 - 0.75 * aqSmoothstep(0.72, 1, f)) + 0.04
            let hgt: Float = 0.40 * sqrt(aqSmoothstep(0, 0.18, f)) * (1 - 0.8 * aqSmoothstep(0.7, 1, f)) + 0.05
            rows.append(UInt32(pos.count))
            for k in 0...ns {
                let a = Float(k) / Float(ns) * 2 * .pi
                let c = cos(a), sn = sin(a)
                // the mantle margin overhangs the foot and ripples
                let marg = exp(-pow(sn / 0.35, 2)) * (sn > -0.2 ? 1 : 0)
                let ruff = 0.05 * sin(f * 38 + c * 2) * marg
                let y = (sn > 0 ? hgt * pow(sn, 0.8) : 0.06 * sn) + ruff
                let p = SIMD3<Float>(x, y + 0.06, c * (w + 0.08 * marg) * (sn > 0 ? 1 : 0.85))
                let n = SIMD3<Float>(0, sn > 0 ? sn / max(hgt, 0.05) : -1, c / max(w, 0.05))
                _ = add(p, n, SIMD2(f, Float(k) / Float(ns)))
            }
        }
        for i in 0..<nr { for k in 0..<UInt32(ns) { let a = rows[i] + k, b = a + 1, c = rows[i + 1] + k, d = c + 1; idx += [a, b, c, b, d, c] } }
        // rhinophores: two lamellate horns near the head, leaning back
        func horn(_ base: SIMD3<Float>, _ dir: SIMD3<Float>, len: Float, r0: Float, part: Float, around0: Float) {
            let n = 7, sides = 6
            var rr = [UInt32]()
            let d = simd_normalize(dir)
            var sd = simd_normalize(simd_cross(d, SIMD3(0, 0, 1)) + SIMD3(0, 0, 1e-4)); if simd_length(sd) < 0.1 { sd = SIMD3(1, 0, 0) }
            let up = simd_cross(sd, d)
            for j in 0...n {
                let f = Float(j) / Float(n)
                // lamellae: ridges along the club
                let r = r0 * (part == 1 ? (0.7 + 0.5 * sin(f * .pi * 0.9)) * (1 + 0.18 * sin(f * 40)) : (1 - 0.8 * f))
                rr.append(UInt32(pos.count))
                for k in 0...sides {
                    let a = Float(k) / Float(sides) * 2 * .pi
                    let nn = sd * cos(a) + up * sin(a)
                    _ = add(base + d * len * f + nn * r, nn, SIMD2(f, part * 10 + around0))
                }
            }
            for j in 0..<n { for k in 0..<UInt32(sides) { let a = rr[j] + k, b = a + 1, c = rr[j + 1] + k, dd = c + 1; idx += [a, b, c, b, dd, c] } }
            let tip = add(base + d * len * 1.04, d, SIMD2(1, part * 10 + around0))
            let lr = rr[n]
            for k in 0..<UInt32(sides) { idx += [lr + k, lr + k + 1, tip] }
        }
        for sg: Float in [-1, 1] {
            horn(SIMD3(L * 0.38, 0.38, sg * 0.24), SIMD3(-0.15, 1, sg * 0.35), len: 0.95, r0: 0.09, part: 1, around0: sg > 0 ? 0.6 : 0.3)
        }
        // gill plume: a ring of feathery branches round the anus near the tail
        let gc = SIMD3<Float>(-L * 0.28, 0.5, 0)
        let nb = 9
        for b in 0..<nb {
            let a = Float(b) / Float(nb) * 2 * .pi
            let out = SIMD3<Float>(cos(a) * 0.8, 0, sin(a))
            let base = gc + out * 0.2
            horn(base, out * 0.7 + SIMD3(0, 1, 0), len: 0.6, r0: 0.07, part: 2, around0: Float(b) / Float(nb) * 0.9)
            // side pinnae on each branch
            for q in 1...3 {
                let f = Float(q) / 4
                let bp = base + simd_normalize(out * 0.7 + SIMD3(0, 1, 0)) * 0.6 * f
                horn(bp, out * 0.9 + SIMD3(0, 0.3, 0), len: 0.16, r0: 0.03, part: 2, around0: Float(b) / Float(nb) * 0.9)
            }
        }
        let vs = SCNGeometrySource(vertices: pos.map { SCNVector3($0) })
        let ns2 = SCNGeometrySource(normals: nrm.map { SCNVector3($0) })
        let ts = SCNGeometrySource(textureCoordinates: uv.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
        let g = SCNGeometry(sources: [vs, ns2, ts], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        _ = form
        return (g, idx.count / 3)
    }
}

enum AQNudiShaders {
    /// aq_nt = (time, speed): the body ripples a little as it glides, the rhinophores sway and tilt, the gill plume
    /// breathes (spreads and closes) and sways.
    static let geometry = """
    #pragma arguments
    float4 aq_nt;

    #pragma body
    float2 nuUV = _geometry.texcoords[0];
    float nuPart = floor(nuUV.y / 10.0 + 0.001);
    float nuA = nuUV.y - nuPart * 10.0;
    float nuF = nuUV.x;
    float nuT = aq_nt.x;
    float3 nuP = _geometry.position.xyz;
    if (nuPart < 0.5) {
        // a slow wave of the foot and a gentle side-to-side of the head end
        nuP.z += 0.05 * sin(nuP.x * 2.0 - nuT * 2.2) * smoothstep(0.0, 0.5, 1.0 - nuF);
        nuP.y += 0.02 * sin(nuP.x * 3.0 - nuT * 2.6) * step(0.05, nuP.y);
    } else if (nuPart < 1.5) {
        float nuS = sin(nuT * 1.1 + nuA * 9.0) * 0.12 + sin(nuT * 0.43 + nuA * 3.0) * 0.08;
        nuP.x += nuS * nuF * 0.8;
        nuP.z += cos(nuT * 0.9 + nuA * 5.0) * 0.08 * nuF;
    } else {
        float nuB = 0.85 + 0.15 * sin(nuT * 0.7);
        float2 nuC = float2(nuP.x + 1.176, nuP.z);
        nuC *= mix(1.0, nuB, smoothstep(0.5, 1.2, nuP.y));
        nuP.x = nuC.x - 1.176; nuP.z = nuC.y;
        nuP.x += sin(nuT * 0.8 + nuA * 7.0) * 0.06 * smoothstep(0.5, 1.1, nuP.y);
    }
    _geometry.position.xyz = nuP;
    """

    static let surface = """
    float nu_h21(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }

    #pragma arguments
    float aq_nform;

    #pragma body
    float2 nuUV = _surface.diffuseTexcoord;
    float nuPart = floor(nuUV.y / 10.0 + 0.001);
    float nuA = nuUV.y - nuPart * 10.0;
    float nuF = nuUV.x;
    float3 nuC;
    // the notum's centre line is around 0.25 (top), the margin near 0 and 0.5, the sole below
    float nuTop = 1.0 - abs(nuA - 0.25) * 4.0;          // 1 on the midline ... 0 at the margin
    float nuSole = step(0.5, nuA);
    if (aq_nform < 0.5) {
        // blue with gold lines: a gold midline and margin, white border, orange plume and horns
        nuC = float3(0.04, 0.12, 0.62);
        float nuLine = smoothstep(0.09, 0.03, abs(nuTop - 1.0)) + smoothstep(0.1, 0.03, abs(nuTop - 0.45));
        nuC = mix(nuC, float3(0.95, 0.72, 0.08), clamp(nuLine, 0.0, 1.0));
        nuC = mix(nuC, float3(0.9, 0.9, 0.95), smoothstep(0.1, 0.02, nuTop) * (1.0 - nuSole));
        if (nuPart > 0.5) { nuC = float3(0.95, 0.42, 0.06); }
    } else if (aq_nform < 1.5) {
        // white with orange spots, orange tips on the horns and plume
        nuC = float3(0.88, 0.88, 0.84);
        float2 nuG = float2(nuA * 22.0, nuF * 18.0);
        float nuH = nu_h21(floor(nuG));
        float nuSpot = step(0.55, nuH) * smoothstep(0.38, 0.22, length(fract(nuG) - 0.5)) * (1.0 - nuSole);
        nuC = mix(nuC, float3(0.95, 0.38, 0.04), nuSpot);
        if (nuPart > 0.5) { nuC = mix(float3(0.9, 0.9, 0.86), float3(0.98, 0.45, 0.05), smoothstep(0.55, 0.9, nuF)); }
    } else {
        // purple with a yellow margin, the horns and plume orange-yellow
        nuC = float3(0.30, 0.05, 0.42);
        nuC = mix(nuC, float3(0.95, 0.80, 0.10), smoothstep(0.2, 0.08, nuTop) * (1.0 - nuSole));
        if (nuPart > 0.5) { nuC = float3(0.95, 0.60, 0.10); }
    }
    if (nuSole > 0.5 && nuPart < 0.5) { nuC *= 0.6; }
    _surface.diffuse.rgb = nuC;
    // vivid: they glow a little in the reef light
    _surface.emission.rgb += nuC * 0.12;
    """
}
