import Foundation
import SceneKit
import CoreText
import simd

/// The kit a real planted tank has, as real objects: the canister filter's glass lily-pipe outflow at the
/// top of one end (its jet drives `AquariumFilterFlow` and churns the surface) and the glass intake below
/// it, a glass heater, an airstone with its airline and bubble column, and a stick-on LCD thermometer on
/// the outside of the front glass.
///
/// Bubbles are simulated on the CPU in fixed steps from t = 0 (deterministic; a backwards seek
/// re-simulates): they leave the airstone, rise at a speed set by their size, wobble in a spiral, grow a
/// little as the pressure drops, drift with the flow, sit at the surface as a flattened dome for a moment
/// and pop. `airPumpOn` (the play state) stops new bubbles; the column then rises away and dies out
/// naturally. Micro-bubbles from the outflow are carried by the jet and rise slowly.
public final class AquariumEquipment: AquariumComponent {
    public let node = SCNNode()
    /// Play state: the air pump runs while music plays. Switching it off lets the column die away.
    public var airPumpOn = true
    /// Air pump switch times for look development (scene time, on/off), applied in order; overrides
    /// `airPumpOn` once the time passes each entry.
    public var airPumpSchedule: [(time: Double, on: Bool)] = []

    let comp: AquariumComposition
    let tank: AquariumTankSpec
    let flow: AquariumFilterFlow
    private let sandHeight: (Float, Float) -> Float
    private let bubbleNode = SCNNode()
    private var bubbleMaterial: SCNMaterial?
    private var stoneTop = SIMD3<Float>(0, 0, 0)
    public private(set) var triangleCount = 0

    private struct Bubble {
        var p: SIMD3<Float>; var r0: Float; var phase: Float; var wobF: Float; var wobA: Float
        var y0: Float; var rest: Float = -1; var restLen: Float; var pop: Float = -1; var micro: Bool
    }
    private var bubbles: [Bubble] = []
    private var simTime: Double = -1
    private var rng: AquariumRandom
    private let seedRng: AquariumRandom
    private var emitAcc: Float = 0, microAcc: Float = 0
    private var pumpLevel: Float = 1

    init(composition: AquariumComposition, tank: AquariumTankSpec, flow: AquariumFilterFlow, random: AquariumRandom,
         sandHeight: @escaping (Float, Float) -> Float) {
        comp = composition
        self.tank = tank
        self.flow = flow
        self.sandHeight = sandHeight
        seedRng = random.fork("equipment")
        rng = seedRng
        node.name = "equipment"
    }

    // MARK: - Build

    func build(medium: AquariumMedium) -> SCNNode {
        let glass = AquariumEquipment.glassMaterial()
        var gm = AQMesh()
        // lily-pipe outflow: down from the rim at the back, a bend, then the flattened lily mouth along the jet
        let o = comp.outflow, d = simd_normalize(SIMD3(comp.outflowDir.x, 0, comp.outflowDir.z))
        let back = SIMD3<Float>(o.x - d.x * 7, 0, -tank.depth + 1.6)
        let pipePts = [SIMD3<Float>(back.x, tank.height + 4, back.z), SIMD3(back.x, o.y + 3.5, back.z),
                       SIMD3(back.x, o.y + 0.6, back.z + 0.4) + d * 1.2, o - d * 2.2]
        gm.append(AquariumEquipment.tube(AQCurve.sample(pipePts, step: 0.6), radius: { _ in 0.8 }, sides: 20))
        gm.append(AquariumEquipment.lilyMouth(at: o - d * 2.4, dir: d, length: 3.6))
        // intake: straight down from the rim to the strainer
        let ii = comp.intake
        gm.append(AquariumEquipment.tube([SIMD3(ii.x, tank.height + 4, ii.z), SIMD3(ii.x, ii.y - 7, ii.z)], radius: { _ in 0.8 }, sides: 20))
        // heater: a glass tube in the back corner, slightly tilted
        let h = comp.heater
        let hTop = SIMD3<Float>(h.x, tank.waterline + 3, h.z), hBot = SIMD3<Float>(h.x + 1.5, h.y - 16, h.z + 0.6)
        gm.append(AquariumEquipment.tube([hTop, hBot], radius: { _ in 1.25 }, sides: 22, capEnd: true))
        let gg = gm.geometry()
        gg.materials = [glass]
        let gn = SCNNode(geometry: gg)
        gn.name = "equipment.glass"
        gn.renderingOrder = 5
        gn.castsShadow = false
        node.addChildNode(gn)
        triangleCount += gm.triangleCount

        // opaque parts: strainer slots, suction cups, heater element and cap, airstone, airline
        var om = AQMesh()
        // strainer: a ring of thin dark vertical slats
        for k in 0..<10 {
            let a = Float(k) / 10 * 2 * Float.pi
            let c = SIMD3<Float>(ii.x + cos(a) * 0.95, 0, ii.z + sin(a) * 0.95)
            om.append(AquariumEquipment.box(centre: SIMD3(c.x, ii.y - 1, c.z), size: SIMD3(0.18, 12, 0.18), color: SIMD3(0.10, 0.14, 0.13)))
        }
        om.append(AquariumEquipment.box(centre: SIMD3(ii.x, ii.y - 7.3, ii.z), size: SIMD3(2.0, 0.6, 2.0), color: SIMD3(0.10, 0.12, 0.12)))
        // heater: the element (a dark coil core), the black cap at the top, the cable
        let axis = simd_normalize(hBot - hTop)
        om.append(AquariumEquipment.tube([hTop + axis * 6, hBot - axis * 3], radius: { _ in 0.55 }, sides: 10, color: SIMD3(0.30, 0.22, 0.14)))
        for k in 0..<36 {
            let f = Float(k) / 36
            let c = hTop + axis * (7 + f * (simd_distance(hTop, hBot) - 11))
            om.append(AquariumEquipment.box(centre: c, size: SIMD3(1.4, 0.12, 1.4), color: SIMD3(0.55, 0.38, 0.20)))
        }
        om.append(AquariumEquipment.tube([hTop + SIMD3(0, 6, 0), hTop + axis * 3.5], radius: { _ in 1.5 }, sides: 20, color: SIMD3(0.04, 0.04, 0.045), capEnd: true))
        // suction cups on the back glass (heater, intake, outflow)
        for c in [hTop + axis * 10, hTop + axis * 24, SIMD3(ii.x, ii.y + 10, ii.z), SIMD3(ii.x, ii.y + 30, ii.z), SIMD3(back.x, o.y + 6, back.z)] {
            om.append(AquariumEquipment.disc(centre: SIMD3(c.x, c.y, -tank.depth + 0.15), radius: 1.3, color: SIMD3(0.55, 0.62, 0.60)))
        }
        // airstone: a porous grey-blue cylinder half sunk in the sand; airline up the back glass
        let a = comp.airstone
        let sy = sandHeight(a.x, a.y)
        stoneTop = SIMD3(a.x, sy + 1.2, a.y)
        om.append(AquariumEquipment.tube([SIMD3(a.x, sy - 1.0, a.y), SIMD3(a.x, sy + 1.2, a.y)], radius: { _ in 1.6 }, sides: 24, color: SIMD3(0.20, 0.21, 0.22), capEnd: true, porous: true))
        let line = [SIMD3<Float>(a.x + 1.4, sy + 0.6, a.y), SIMD3(a.x + 2.4, sy + 0.8, a.y - 1.5),
                    SIMD3(a.x + 3.0, sy + 2, -tank.depth + 0.6), SIMD3(a.x + 3.0, tank.height + 4, -tank.depth + 0.6)]
        om.append(AquariumEquipment.tube(AQCurve.sample(line, step: 0.8), radius: { _ in 0.3 }, sides: 8, color: SIMD3(0.55, 0.62, 0.55)))
        om.recomputeNormals()
        let og = om.geometry()
        let opm = SCNMaterial()
        opm.lightingModel = .physicallyBased
        opm.diffuse.contents = AQColor.white
        opm.roughness.contents = NSNumber(value: 0.5)
        opm.metalness.contents = NSNumber(value: 0)
        medium.apply(to: opm)
        og.materials = [opm]
        let on = SCNNode(geometry: og)
        on.name = "equipment.parts"
        node.addChildNode(on)
        triangleCount += om.triangleCount

        // bubbles
        let bm = SCNMaterial()
        bm.lightingModel = .constant
        bm.diffuse.contents = AquariumWater.white1x1()
        bm.blendMode = .add
        bm.writesToDepthBuffer = false
        bm.isDoubleSided = true
        medium.apply(to: bm, fragment: AQShaders.bubbleFragment)
        bubbleMaterial = bm
        bubbleNode.name = "equipment.bubbles"
        bubbleNode.renderingOrder = 12
        bubbleNode.castsShadow = false
        node.addChildNode(bubbleNode)

        // the thermometer is outside the front glass: returned for the air root
        return AquariumEquipment.thermometer(at: comp.thermometer, glass: tank.glass)
    }

    public func update(context: AquariumContext) {
        let t = context.time
        if t < simTime || simTime < 0 { bubbles = []; simTime = 0; rng = seedRng; emitAcc = 0; microAcc = 0; pumpLevel = 1 }
        let dt = 1.0 / 60
        while simTime + dt <= t + 1e-9 {
            simTime += dt
            step(Float(dt), time: simTime)
        }
        rebuildBubbleGeometry()
    }

    private func pumpOn(at time: Double) -> Bool {
        var on = airPumpOn
        for e in airPumpSchedule where time >= e.time { on = e.on }
        return on
    }

    private func step(_ dt: Float, time: Double) {
        // the pump spins down over about half a second
        let target: Float = pumpOn(at: time) ? 1 : 0
        pumpLevel += (target - pumpLevel) * min(1, dt * 3)
        // airstone: about 22 bubbles a second, in little bursts
        let burst = 0.75 + 0.5 * sin(Float(time) * 7.3) * sin(Float(time) * 2.9)
        emitAcc += dt * 22 * pumpLevel * burst
        while emitAcc >= 1 {
            emitAcc -= 1
            let rr = 0.05 + pow(rng.unit(), 3) * 0.19
            let ang = rng.range(0, 6.28), off = rng.range(0, 0.9)
            let p = stoneTop + SIMD3(cos(ang) * off, 0, sin(ang) * off)
            bubbles.append(Bubble(p: p, r0: rr, phase: rng.range(0, 6.28), wobF: rng.range(8, 15), wobA: 0.08 + rr * 1.6, y0: p.y,
                                  restLen: rng.range(0.05, 0.3) + rr * 2.5, micro: false))
        }
        // micro-bubbles entrained by the outflow
        microAcc += dt * 26 * flow.strength
        while microAcc >= 1 {
            microAcc -= 1
            let d = simd_normalize(comp.outflowDir)
            let p = comp.outflow + d * 0.5 + SIMD3(rng.gauss() * 0.6, rng.gauss() * 0.4, rng.gauss() * 0.6)
            bubbles.append(Bubble(p: p, r0: 0.018 + pow(rng.unit(), 2) * 0.04, phase: rng.range(0, 6.28), wobF: rng.range(3, 6), wobA: 0.05, y0: p.y,
                                  restLen: rng.range(0.02, 0.1), micro: true))
        }
        let top = tank.waterline
        var i = 0
        while i < bubbles.count {
            var b = bubbles[i]
            if b.pop >= 0 {
                b.pop += dt
                if b.pop > 0.07 { bubbles.swapAt(i, bubbles.count - 1); bubbles.removeLast(); continue }
            } else if b.rest >= 0 {
                b.rest += dt
                let f = flow.flow(at: SIMD3(b.p.x, top - 0.5, b.p.z), time: time)
                b.p.x += f.x * dt * 0.6; b.p.z += f.z * dt * 0.6
                if b.rest > b.restLen { b.pop = 0 }
            } else {
                let grow = 1 + 0.18 * max(0, (b.p.y - b.y0) / top)
                let r = b.r0 * grow
                let f = flow.flow(at: b.p, time: time)
                let rise: Float = b.micro ? (1.2 + r * 60) : min(26, 9 + r * 75)
                var v = SIMD3<Float>(f.x * (b.micro ? 1 : 0.7), rise + f.y * 0.5, f.z * (b.micro ? 1 : 0.7))
                // spiral wobble (larger bubbles wobble more)
                let w = b.phase + Float(time) * b.wobF
                v.x += cos(w) * b.wobA * b.wobF * 0.35
                v.z += sin(w) * b.wobA * b.wobF * 0.35
                b.p += v * dt
                b.p.x = max(-tank.width / 2 + 0.3, min(tank.width / 2 - 0.3, b.p.x))
                b.p.z = max(-tank.depth + 0.3, min(-0.3, b.p.z))
                if b.p.y >= top - r * 0.6 { b.p.y = top - r * 0.6; b.rest = 0 }
                if b.micro && b.p.y < 1 { b.pop = 0 }
            }
            bubbles[i] = b
            i += 1
        }
    }

    /// Camera-facing quads (the camera never turns, so quads in the x-y plane face it).
    /// texcoord0: corner (0...1). texcoord1: (state: 0 rising, 1 resting dome, 2 popping, pop fraction).
    private func rebuildBubbleGeometry() {
        guard let mat = bubbleMaterial else { return }
        if bubbles.isEmpty { bubbleNode.geometry = nil; return }
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), st = [SIMD4<Float>](), idx = [UInt32]()
        pos.reserveCapacity(bubbles.count * 4)
        for b in bubbles {
            let grow = 1 + 0.18 * max(0, (b.p.y - b.y0) / tank.waterline)
            var rx = b.r0 * grow * 1.3, ry = rx
            var state: Float = 0, k: Float = 0
            if b.pop >= 0 { state = 2; k = b.pop / 0.07; rx *= 1 + 0.6 * k; ry = rx * 0.5 }
            else if b.rest >= 0 { state = 1; rx *= 1.25; ry = rx * 0.55 }
            else {
                // rising bubbles over about 2 mm flatten and flutter
                let flat = b.r0 > 0.1 ? 0.8 + 0.08 * sin(b.phase + Float(simTime) * b.wobF * 2) : 1
                ry *= flat
            }
            let base = UInt32(pos.count)
            for (cx, cy) in [(Float(0), Float(0)), (1, 0), (0, 1), (1, 1)] {
                pos.append(b.p + SIMD3((cx * 2 - 1) * rx, (cy * 2 - 1) * ry, 0))
                uv.append(SIMD2(cx, 1 - cy))
                let fade: Float = state == 2 ? (1 - k) * 0.8 : (state == 1 ? 0.85 : 1)
                st.append(SIMD4(fade, fade, fade, 1))
            }
            idx += [base, base + 1, base + 2, base + 1, base + 3, base + 2]
        }
        let nrm = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: pos.count)
        let g = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv), AQGeometry.colors(st)],
                            elements: [AQGeometry.element(idx)])
        g.materials = [mat]
        bubbleNode.geometry = g
    }

    /// Bubbles alive now (for tests and the report).
    public var bubbleCount: Int { bubbles.count }

    // MARK: - Geometry helpers

    static func tube(_ pts: [SIMD3<Float>], radius: (Float) -> Float, sides: Int, color: SIMD3<Float> = SIMD3(1, 1, 1),
                     capEnd: Bool = false, porous: Bool = false) -> AQMesh {
        var m = AQMesh()
        let fr = AQCurve.frames(pts)
        var rings = [UInt32]()
        for (i, c) in pts.enumerated() {
            let t = Float(i) / Float(max(1, pts.count - 1))
            rings.append(UInt32(m.vertexCount))
            for k in 0...sides {
                let a = Float(k) / Float(sides) * 2 * Float.pi
                let n = fr[i].n * cos(a) + fr[i].b * sin(a)
                var col = color
                if porous { col *= 0.8 + 0.35 * AQNoise3.value(c * 3 + n * 5, seed: 5) }
                m.add(c + n * radius(t), n, SIMD2(Float(k) / Float(sides), t), SIMD4(col, 1))
            }
        }
        for i in 0..<(pts.count - 1) {
            for k in 0..<sides { let a = rings[i] + UInt32(k), b = rings[i + 1] + UInt32(k); m.quad(a, a + 1, b, b + 1) }
        }
        if capEnd, let last = pts.last {
            let c = m.add(last + fr[pts.count - 1].t * radius(1) * 0.6, fr[pts.count - 1].t, SIMD2(0.5, 1), SIMD4(color, 1))
            let rl = rings[pts.count - 1]
            for k in 0..<sides { m.tri(rl + UInt32(k), rl + UInt32(k + 1), c) }
        }
        return m
    }

    /// The flattened, flared mouth of a lily pipe.
    static func lilyMouth(at p: SIMD3<Float>, dir: SIMD3<Float>, length: Float) -> AQMesh {
        var m = AQMesh()
        let side = simd_normalize(simd_cross(SIMD3(0, 1, 0), dir))
        let up = SIMD3<Float>(0, 1, 0)
        let sides = 24, rows = 8
        for j in 0...rows {
            let s = Float(j) / Float(rows)
            let w = 0.8 + 2.1 * pow(s, 1.6), hh = 0.8 + 0.5 * pow(s, 2)
            for k in 0...sides {
                let a = Float(k) / Float(sides) * 2 * Float.pi
                let n = side * cos(a) + up * sin(a)
                m.add(p + dir * (s * length) + side * (cos(a) * w) + up * (sin(a) * hh), n, SIMD2(Float(k) / Float(sides), s))
            }
        }
        for j in 0..<rows { for k in 0..<sides {
            let a = UInt32(j * (sides + 1) + k), b = a + UInt32(sides + 1)
            m.quad(a, a + 1, b, b + 1)
        } }
        return m
    }

    static func box(centre c: SIMD3<Float>, size s: SIMD3<Float>, color: SIMD3<Float>) -> AQMesh {
        var m = AQMesh()
        let h = s / 2
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)), (SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, -1)),
            (SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 0)), (SIMD3(0, -1, 0), SIMD3(0, 0, -1), SIMD3(1, 0, 0)),
            (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)), (SIMD3(0, 0, -1), SIMD3(-1, 0, 0), SIMD3(0, 1, 0))]
        for (n, u, v) in faces {
            let b = UInt32(m.vertexCount)
            for (a, bb) in [(Float(-1), Float(-1)), (1, -1), (-1, 1), (1, 1)] {
                m.add(c + (n + u * a + v * bb) * h, n, SIMD2((a + 1) / 2, (bb + 1) / 2), SIMD4(color, 1))
            }
            m.quad(b, b + 1, b + 2, b + 3)
        }
        return m
    }

    static func disc(centre c: SIMD3<Float>, radius: Float, color: SIMD3<Float>) -> AQMesh {
        var m = AQMesh()
        let ctr = m.add(c + SIMD3(0, 0, 0.35), SIMD3(0, 0, 1), SIMD2(0.5, 0.5), SIMD4(color, 1))
        for k in 0...20 {
            let a = Float(k) / 20 * 2 * Float.pi
            m.add(c + SIMD3(cos(a) * radius, sin(a) * radius, 0), simd_normalize(SIMD3(cos(a), sin(a), 1.5)), SIMD2(0.5, 0.5), SIMD4(color * 0.85, 1))
        }
        for k in 0..<20 { m.tri(ctr, ctr + UInt32(k + 1), ctr + UInt32(k + 2)) }
        return m
    }

    /// Thin glass in water: nearly invisible face-on, bright and greenish at the grazing edges.
    static func glassMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AQColor.black
        m.blendMode = .alpha
        m.transparency = 0.999
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        m.shaderModifiers = [.fragment: AQShaders.glassFragment]
        return m
    }

    // MARK: - Thermometer

    /// A stick-on LCD strip on the outside of the front glass: 68 to 86 F, the current reading lit green.
    static func thermometer(at p: SIMD2<Float>, glass: Float) -> SCNNode {
        let W = 64, H = 448
        var px = [UInt8](repeating: 0, count: W * H * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: cs,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            // strip
            ctx.setFillColor(CGColor(srgbRed: 0.06, green: 0.06, blue: 0.055, alpha: 0.96))
            ctx.fill(CGRect(x: 2, y: 2, width: W - 4, height: H - 4))
            ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.85, blue: 0.8, alpha: 0.9))
            ctx.fill(CGRect(x: 4, y: H - 36, width: W - 8, height: 30))
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 15, nil)
            let small = CTFontCreateWithName("Helvetica-Bold" as CFString, 12, nil)
            func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ f: CTFont, _ c: CGColor) {
                let attr = [kCTFontAttributeName: f, kCTForegroundColorAttributeName: c] as CFDictionary
                let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, attr)!)
                ctx.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(line, ctx)
            }
            text("F", 25, CGFloat(H - 28), small, CGColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1))
            let temps = stride(from: 86, through: 68, by: -2).map { $0 }
            for (i, tf) in temps.enumerated() {
                let y = CGFloat(H - 70 - i * 38)
                let lit = tf == 78
                let c = lit ? CGColor(srgbRed: 0.25, green: 0.95, blue: 0.45, alpha: 1)
                    : (tf == 80 || tf == 76 ? CGColor(srgbRed: 0.45, green: 0.32, blue: 0.12, alpha: 1) : CGColor(srgbRed: 0.22, green: 0.18, blue: 0.10, alpha: 1))
                text("\(tf)", 14, y, font, c)
            }
        }
        let img = AQBitmap.image(width: W, height: H, rgba: px)
        let plane = SCNPlane(width: 1.9, height: 13.3)
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = img
        m.blendMode = .alpha
        m.writesToDepthBuffer = false
        plane.materials = [m]
        let n = SCNNode(geometry: plane)
        n.name = "equipment.thermometer"
        n.simdPosition = SIMD3(p.x, p.y, glass + 0.02)
        n.renderingOrder = 30
        return n
    }
}

extension AQShaders {
    static let glassFragment = """
    #pragma body
    float3 gN = normalize(_surface.normal);
    float3 gV = normalize(-_surface.position);
    float gf = pow(1.0 - abs(dot(gN, gV)), 2.5);
    float3 gc = float3(0.55, 0.74, 0.70) * (0.04 + 0.9 * gf);
    // a highlight from the light bar along the top of curved glass
    float3 gw = normalize((scn_frame.inverseViewTransform * float4(gN, 0.0)).xyz);
    gc += float3(1.0, 0.98, 0.94) * pow(max(0.0, gw.y), 12.0) * 0.45;
    _output.color = float4(gc, clamp(0.02 + 0.55 * gf, 0.0, 0.7));
    """

    /// A bubble seen in water: a dark-edged ring that is silvery where the light reflects totally, a bright
    /// highlight and a smaller one opposite, a nearly clear centre. Additive.
    static let bubbleFragment = mediumFunctions + "\n" + """

    #pragma arguments
    """ + "\n" + mediumArguments + "\n" + """

    #pragma transparent
    #pragma body
    """ + "\n" + worldPos + "\n" + """
    float2 c = _surface.diffuseTexcoord * 2.0 - 1.0;
    float d = length(c);
    float ring = smoothstep(0.62, 0.92, d) * (1.0 - smoothstep(0.92, 1.0, d));
    float hl = exp(-dot(c - float2(-0.35, 0.42), c - float2(-0.35, 0.42)) / 0.03);
    float hl2 = exp(-dot(c - float2(0.3, -0.4), c - float2(0.3, -0.4)) / 0.05) * 0.35;
    float3 col = float3(0.85, 0.95, 1.0) * (ring * 1.8 + 0.08 * (1.0 - d)) + float3(1.0) * (hl * 2.4 + hl2 * 1.5);
    col *= (1.0 - smoothstep(0.98, 1.0, d)) * _surface.diffuse.r;
    col = aq_medium(col, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 1.0);
    _output.color = float4(col, 0.0);
    """
}
