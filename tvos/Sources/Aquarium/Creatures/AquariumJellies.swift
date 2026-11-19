import Foundation
import SceneKit
import simd

// Jellyfish (round 4, `softbody`): moon jellies (Aurelia) and, as a second kind, the Pacific sea nettle (Chrysaora
// fuscescens), for the open-water jellyfish tank. Built to be cheap and to read as tissue, not as balloons:
//
// - One geometry per kind, shared by every jelly of that kind (each node has a geometry copy that shares the vertex
//   buffers, with its own material copy for its pulse uniforms): two draw calls per jelly (the shell, arms and
//   gonads as triangles, the fine tentacles as lines).
// - The pulse is all in the vertex shader (`AQJellyShaders.geometry`): every vertex knows where it hangs on the bell
//   (s: 0 apex ... 1 rim), the bell contracts by scaling each ring about the axis, fast in, slow out, with a wave
//   running from apex to rim and the margin flaring as it relaxes; tentacles and oral arms follow the rim with a lag
//   that grows along their length, and trail behind the jelly's motion (its velocity in the bell's frame).
// - Shading is additive (order independent: overlapping bells never pop), a thin shell: almost nothing face on, a
//   bright rim where the bell is seen edge on, the radial canals, the ring canal and the four gonads seen through
//   it; lit from above more than below; `tint` and `glow` are for the mood system (coloured light).
// - Motion on the CPU, fixed 60 Hz steps (deterministic): each contraction gives a glide along the bell's axis,
//   drag, a slight negative buoyancy between pulses, a slow circular current round the tank (a kreisel), the axis
//   wandering (gentle tumbling), soft bumps off the glass, the floor and each other, steering away from the net
//   and the album.

public final class AquariumJellies: AquariumAnimals {
    public enum Kind: String { case moon = "moon_jelly", nettle = "sea_nettle" }

    public let node = SCNNode()
    public let kind: Kind
    /// Colour of the light in the tissue (the mood system sets it; default a cool white) and how strongly it glows.
    public var tint = SIMD3<Float>(0.86, 0.92, 1.0) { didSet { tintDirty = true } }
    public var glow: Float = 1 { didSet { tintDirty = true } }
    public private(set) var triangleCount = 0
    public var positions: [SIMD3<Float>] { js.map(\.p) }
    public var centroid: SIMD3<Float> { js.isEmpty ? SIMD3(0, 40, -25) : js.reduce(SIMD3<Float>.zero) { $0 + $1.p } / Float(js.count) }

    weak var scene: AquariumScene?
    let seed: UInt64
    let count: Int
    let h: Float = 1 / 60
    var simTime: Double = 0
    var started = false
    var tintDirty = true
    var nodes: [SCNNode] = []
    var mats: [SCNMaterial] = []
    var rng: AquariumRandom
    /// Bell radius of the built geometry (cm); each jelly scales it.
    let baseR: Float

    struct Jelly {
        var p = SIMD3<Float>.zero
        var v = SIMD3<Float>.zero
        var axis = SIMD3<Float>(0, 1, 0)       // bell axis (apex direction, the way it swims)
        var spin: Float = 0                    // turn about the axis
        var spinRate: Float = 0
        var phase: Float = 0                   // pulse phase 0..1
        var rate: Float = 0.7                  // pulses per second
        var size: Float = 1                    // scale of the base geometry
        var wander = SIMD3<Float>(0, 1, 0)     // target axis (slow wander)
        var wanderT: Float = 0
        var amp: Float = 1
        var tumble = SIMD3<Float>.zero         // angular velocity from a bump
        var home = SIMD3<Float>.zero           // its own part of the tank (they spread out instead of herding)
        var knockAt: Double = -1               // round 5: when the knock's wave reaches it (-1: none pending)
        var knockPulse: Float = 0              // 1 right after, easing out: a harder contraction
    }
    var lastKnock: Double = -1
    var js: [Jelly] = []

    /// - Parameters: count: jellies (8 to 14 at the TV preset). kind: moon jellies or sea nettles.
    public init(scene: AquariumScene, count: Int = 12, kind: Kind = .moon, seed: UInt64 = 71) {
        self.scene = scene
        self.kind = kind
        self.seed = seed
        self.count = count
        rng = scene.random.fork("jelly.\(kind.rawValue).\(seed)")
        baseR = kind == .moon ? 5 : 6
        node.name = "jellies.\(kind.rawValue)"
        let g = kind == .moon ? AquariumJellies.moonGeometry(R: baseR) : AquariumJellies.nettleGeometry(R: baseR)
        triangleCount = g.tris
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = AquariumPlantBed.whiteTexture ?? AQColor.white
        mat.isDoubleSided = true
        mat.blendMode = .add
        mat.writesToDepthBuffer = false
        mat.readsFromDepthBuffer = true
        scene.medium.apply(to: mat, fragment: AQJellyShaders.fragment, extra: [.geometry: AQJellyShaders.geometry])
        mat.setValue(NSValue(scnVector4: SCNVector4(0.86, 0.92, 1.0, 1)), forKey: "aq_jtint")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 1, 0, 0)), forKey: "aq_jp")
        mat.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "aq_jv")
        mat.setValue(NSNumber(value: kind == .moon ? 0 : 1), forKey: "aq_jkind")
        for i in 0..<count {
            guard let gc = g.geometry.copy() as? SCNGeometry else { continue }
            let m = mat.copy() as! SCNMaterial
            gc.materials = [m]
            let n = SCNNode(geometry: gc)
            n.name = "jelly.\(i)"
            n.castsShadow = false
            n.renderingOrder = 40
            // the shell's bounds grow when the tentacles trail: be generous
            let r = baseR * (kind == .moon ? 1.6 : 2.2)
            n.boundingBox = (SCNVector3(-r, -(kind == .moon ? 6 : 40), -r), SCNVector3(r, baseR, r))
            node.addChildNode(n)
            nodes.append(n); mats.append(m)
        }
        scene.registerWarmup(nodes.first ?? node)
        reset()
    }

    /// The jellies light themselves (constant, additive): keep them out of the key light's category, or SceneKit
    /// darkens them with its shadow term (dark ghosts of the oral arms). They stay in the mirrors' category.
    /// Called after `addAnimals` (which marks every node reflected and lit).
    public func excludeFromLights() {
        node.enumerateHierarchy { n, _ in n.categoryBitMask = AquariumScene.reflectedCategory; n.castsShadow = false }
    }

    func reset() {
        var r = rng
        js = []
        guard let sc = scene else { return }
        let t = sc.tank
        // spread through the whole width and height: a jittered grid with as many columns as fit, cells shuffled
        let cols = max(2, Int((Float(count) * 1.8).squareRoot().rounded()))
        let rows = max(1, (count + cols - 1) / cols)
        // every part of the grid gets one (evenly strided cells), in a shuffled order so sizes land anywhere
        var cells = (0..<count).map { ($0 % cols) + cols * ((($0 / cols) + ($0 % cols)) % rows) }   // every column, rows staggered
        for k in stride(from: cells.count - 1, to: 0, by: -1) { cells.swapAt(k, Int(r.range(0, Float(k + 1) - 0.001))) }
        for i in 0..<count {
            var j = Jelly()
            let cell = cells[i]
            let fx = (Float(cell % cols) + r.range(0.15, 0.85)) / Float(cols), fy = (Float(cell / cols) + r.range(0.2, 0.8)) / Float(rows)
            // sizes from small to big (moon jellies 5 to 18 cm bells); the big ones swim near the front glass (large on
            // screen), the small ones deep at the back
            let sz: Float = kind == .moon ? (i == 0 ? 1.75 : (i == 1 ? 1.55 : (i == count - 1 ? 0.5 : r.range(0.55, 1.35)))) : r.range(0.85, 1.25)
            j.size = sz
            let R = baseR * sz
            let depthK = kind == .moon ? max(0, min(1, (sz - 0.5) / 1.25)) : r.unit()      // 0 small ... 1 big
            let z = -t.depth + R + 3 + (t.depth - 2 * R - 6) * (0.15 + 0.8 * depthK) + r.range(-4, 4)
            j.p = SIMD3(-t.width / 2 + 8 + R + fx * (t.width - 16 - 2 * R), 16 + R + fy * (t.waterline - 26 - 2 * R), min(-R - 2, max(-t.depth + R + 2, z)))
            j.axis = simd_normalize(SIMD3(r.gauss() * 0.7, 1, r.gauss() * 0.7))
            j.wander = j.axis
            j.phase = r.unit()
            j.rate = (kind == .moon ? r.range(0.55, 0.8) : r.range(0.45, 0.65)) / j.size.squareRoot()
            j.spin = r.range(0, 6.28); j.spinRate = r.range(-0.08, 0.08)
            j.amp = r.range(0.85, 1.1)
            j.wanderT = r.range(0, 8)
            j.home = j.p
            js.append(j)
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
        publish()
        if AquariumJellies.log, steps > 0, Int(simTime * 60) % 300 < steps {
            print(String(format: "jellies t=%.1f ", simTime) + js.map { String(format: "(%.0f %.0f %.0f)", $0.p.x, $0.p.y, $0.p.z) }.joined(separator: " "))
        }
    }
    static let log = ProcessInfo.processInfo.environment["AQ_JELLY_LOG"] != nil

    /// The current: a slow loop in the x-y plane round the tank's middle (a kreisel), plus the tank's own flow.
    func current(_ p: SIMD3<Float>, _ ctx: AquariumContext) -> SIMD3<Float> {
        let c = SIMD2<Float>(0, ctx.tank.waterline * 0.5)
        let d = SIMD2<Float>(p.x, p.y) - c
        let tang = simd_normalize(SIMD2(-d.y, d.x * 0.55) + SIMD2(1e-4, 0))
        let k: Float = 0.8 * min(1, simd_length(d) / 20)
        return SIMD3(tang.x * k, tang.y * k, 0) + ctx.flow.flow(at: p, time: simTime) * 0.15
    }

    func step(_ ctx: AquariumContext) {
        let t = ctx.tank
        let sleeves = scene?.sleeveObstacles ?? []
        let net = scene?.net
        // round 5: jellies cannot hide; a knock gives each one a hard contraction when the wave reaches it, and a slight sink
        for d in ctx.disturbances where d.glassTap != nil && d.time > lastKnock && d.time <= simTime {
            lastKnock = d.time
            guard let g = d.glassTap else { continue }
            for i in js.indices { js[i].knockAt = d.time + Double(simd_distance(js[i].p, g.knock) / max(50, g.sweepSpeed)) }
        }
        for i in js.indices {
            var j = js[i]
            if j.knockAt >= 0 && simTime >= j.knockAt {
                j.knockAt = -1; j.knockPulse = 1
                j.phase = 0                                  // a new contraction starts now
                j.v += j.axis * 9 / j.size.squareRoot()      // and the burst it gives
                j.v.y -= 5                                   // then it sinks a little, as a startled jelly does
            }
            j.knockPulse = max(0, j.knockPulse - h * 0.8)
            let R = baseR * j.size
            // pulse: the rate eases toward what the jelly needs (faster when low or pushed)
            var needUp: Float = 0
            // nettles keep their 30 cm of tentacles off the floor
            let floorY: Float = 16 + R + (kind == .nettle ? 30 * j.size : 0)
            if j.p.y < floorY + 8 { needUp = (floorY + 8 - j.p.y) / 8 }
            let rateNow = j.rate * (1 + 0.6 * min(1, needUp))
            let prevPhase = j.phase
            j.phase += rateNow * h
            if j.phase >= 1 { j.phase -= 1 }
            // thrust in the contraction (the first fifth of the cycle), along the axis
            let q = j.phase
            let contracting = q < 0.22
            if contracting {
                let k = sin(q / 0.22 * .pi)
                j.v += j.axis * (kind == .moon ? 22 : 18) * k * h * j.amp * (1 + 1.2 * j.knockPulse) / j.size.squareRoot()
            }
            _ = prevPhase
            // drag (a jelly coasts only briefly), slight negative buoyancy, the current
            // the current, plus a weak pull back toward its own part of the tank (spread across the whole width)
            var cur = current(j.p, ctx)
            let toHome = j.home - j.p
            cur += SIMD3(toHome.x, toHome.y * 1.4, toHome.z) * 0.14
            j.v += (cur - j.v) * min(1, h * 1.5)
            j.v.y -= 0.9 * h
            // the axis: a slow wander about up (they swim up, tilt, and drift down; never sit), righting itself
            j.wanderT -= h
            if j.wanderT <= 0 {
                var r = rng
                j.wanderT = r.range(5, 12)
                let tilt = r.unit() < 0.25 ? r.range(0.9, 1.4) : r.range(0.1, 0.7)   // now and then far over: seen edge on or from below
                let az = r.range(0, 6.28)
                j.wander = simd_normalize(SIMD3(cos(az) * sin(tilt), cos(tilt), sin(az) * sin(tilt)))
                rng = r
            }
            var want = j.wander
            // walls: steer the bell away from glass and floor before it gets there
            let margin: Float = R * 2.2 + 4
            if j.p.x < -t.width / 2 + margin { want.x += 1.2 }
            if j.p.x > t.width / 2 - margin { want.x -= 1.2 }
            if j.p.z < -t.depth + margin { want.z += 1.2 }
            if j.p.z > -margin { want.z -= 1.2 }
            if j.p.y < floorY + 10 { want.y += 2.5 }
            if j.p.y > t.waterline - margin { want.y -= 1.4 }
            // away from the net and the album
            if let n = net {
                let d = j.p - n.hoopCenter
                let dl = simd_length(d)
                if dl < 35 { want += simd_normalize(d) * (35 - dl) / 10; j.v += simd_normalize(d) * (35 - dl) * 0.15 * h }
            }
            for o in sleeves {
                let dd = o.distance(to: j.p)
                // the album is only a solid thing to bump off (they may drift in front of it)
                if dd < R + 1.5 {
                    let g = simd_normalize(j.p - o.center)
                    want += g * 0.5
                    j.v += g * (R + 1.5 - dd) * 1.5 * h
                }
            }
            want = simd_normalize(want)
            // turn slowly toward it (about 0.25 rad/s), plus any tumble from a bump
            let ax = simd_cross(j.axis, want)
            let sn = simd_length(ax)
            if sn > 1e-4 {
                let ang = min(asin(min(1, sn)), 0.25 * h * (contracting ? 1.6 : 1))
                j.axis = simd_quatf(angle: ang, axis: ax / sn).act(j.axis)
            }
            let tl = simd_length(j.tumble)
            if tl > 1e-4 {
                j.axis = simd_normalize(simd_quatf(angle: tl * h, axis: j.tumble / tl).act(j.axis))
                j.tumble *= exp(-h * 0.8)
            }
            j.spin += j.spinRate * h
            // soft bumps: glass and floor (bounce a little, tumble a little)
            func bump(_ n: SIMD3<Float>, _ pen: Float) {
                guard pen > 0 else { return }
                j.p += n * pen * 0.5
                let vn = simd_dot(j.v, n)
                if vn < 0 { j.v -= n * vn * 1.3 }
                j.tumble += simd_cross(n, j.axis) * 0.15
            }
            bump(SIMD3(1, 0, 0), (-t.width / 2 + R + 1) - j.p.x)
            bump(SIMD3(-1, 0, 0), j.p.x - (t.width / 2 - R - 1))
            bump(SIMD3(0, 0, 1), (-t.depth + R + 1) - j.p.z)
            bump(SIMD3(0, 0, -1), j.p.z - (-R - 1))
            bump(SIMD3(0, 1, 0), (12 + R * 0.6 + (kind == .nettle ? 26 * j.size : 0)) - j.p.y)
            bump(SIMD3(0, -1, 0), j.p.y - (t.waterline - R - 2))
            // solid world: the bell stays clear of stone and wood (push out along the SDF's gradient)
            if let hs = scene?.hardscape {
                let d = hs.distance(to: j.p)
                if d < R * 1.1 + 1 {
                    let e: Float = 0.5
                    var g = SIMD3<Float>(hs.distance(to: j.p + SIMD3(e, 0, 0)) - hs.distance(to: j.p - SIMD3(e, 0, 0)),
                                         hs.distance(to: j.p + SIMD3(0, e, 0)) - hs.distance(to: j.p - SIMD3(0, e, 0)),
                                         hs.distance(to: j.p + SIMD3(0, 0, e)) - hs.distance(to: j.p - SIMD3(0, 0, e)))
                    g = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3(0, 1, 0)
                    j.p += g * (R * 1.1 + 1 - d) * 0.5
                    let vn = simd_dot(j.v, g); if vn < 0 { j.v -= g * vn * 1.2 }
                    j.tumble += simd_cross(g, j.axis) * 0.1
                }
            }
            j.p += j.v * h
            j.p.x = max(-t.width / 2 + R, min(t.width / 2 - R, j.p.x))
            j.p.z = max(-t.depth + R, min(-R, j.p.z))
            j.p.y = min(t.waterline - R * 0.5, j.p.y)
            js[i] = j
        }
        // each other: soft spheres
        for a in 0..<js.count {
            for b in (a + 1)..<js.count {
                let d = js[b].p - js[a].p
                let rr = baseR * (js[a].size + js[b].size) * 1.3
                let dl = simd_length(d)
                if dl < rr, dl > 1e-3 {
                    let n = d / dl, pen = rr - dl
                    // solid: never inside each other (positions first, then a soft push in the velocities)
                    let hard = max(0, baseR * (js[a].size + js[b].size) * 1.05 - dl)
                    js[a].p -= n * hard * 0.5; js[b].p += n * hard * 0.5
                    js[a].v -= n * pen * 1.2 * h * 10; js[b].v += n * pen * 1.2 * h * 10
                    js[a].tumble += simd_cross(-n, js[a].axis) * 0.02 * pen
                    js[b].tumble += simd_cross(n, js[b].axis) * 0.02 * pen
                }
            }
        }
    }

    func orientation(_ j: Jelly) -> simd_quatf {
        let up = SIMD3<Float>(0, 1, 0)
        let c = simd_dot(up, j.axis)
        let tilt: simd_quatf
        if c > 0.9999 { tilt = simd_quatf(angle: 0, axis: up) }
        else if c < -0.9999 { tilt = simd_quatf(angle: .pi, axis: SIMD3(1, 0, 0)) }
        else { tilt = simd_quatf(from: up, to: j.axis) }
        return tilt * simd_quatf(angle: j.spin, axis: up)
    }

    func apply() {
        for (i, j) in js.enumerated() where i < nodes.count {
            let q = orientation(j)
            nodes[i].simdPosition = j.p
            nodes[i].simdOrientation = q
            nodes[i].simdScale = SIMD3(repeating: j.size)
            // the velocity in the bell's frame (unscaled geometry units) for the trailing tentacles
            let vl = q.inverse.act(j.v) / j.size
            let m = mats[i]
            m.setValue(NSValue(scnVector4: SCNVector4(j.phase, j.amp * (1 + 0.3 * j.knockPulse), kind == .moon ? 0.045 : 0.012, baseR * 0.09)), forKey: "aq_jp")
            m.setValue(NSValue(scnVector4: SCNVector4(vl.x, vl.y, vl.z, Float(simTime.truncatingRemainder(dividingBy: 1000)))), forKey: "aq_jv")
            // the backlight's colour drifts slowly across the tank (cool blue-white to violet to cyan), so each bell's
            // rim catches a slightly different, changing colour
            let ph = Float(simTime) * 0.05 + j.p.x * 0.02 + j.p.y * 0.015
            let drift = SIMD3<Float>(0.86 + 0.10 * sin(ph), 0.88 + 0.08 * sin(ph + 2.1), 1.0)
            let tc = tint * drift
            m.setValue(NSValue(scnVector4: SCNVector4(tc.x, tc.y, tc.z, glow)), forKey: "aq_jtint")
        }
        tintDirty = false
    }

    /// Soft obstacles for the fish (a box round each bell), and the bells push the plants.
    func publish() {
        guard let sc = scene else { return }
        for j in js {
            let R = baseR * j.size
            sc.animalObstacles.append(AquariumMovingObstacle(center: j.p - j.axis * R * 0.2, orientation: orientation(j),
                                                             half: SIMD3(R, R * 0.7, R), velocity: j.v, falling: false, animal: true))
        }
    }

    // MARK: - Geometry

    /// Vertex layout: texcoord0 = (s, kind + phi / 2pi * 0.9) where s is where the vertex hangs on the bell (0 apex,
    /// 1 rim) and kind 0 outer bell, 1 inner bell, 2 gonad, 3 rim tentacle, 4 oral arm, 5 long tentacle;
    /// texcoord1 = (length along a tentacle or arm, cm; 0 on the bell). Colour = the part's tint.
    struct JMesh {
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), uv = [SIMD2<Float>](), uv2 = [SIMD2<Float>](), col = [SIMD4<Float>]()
        var tri = [UInt32](), lines = [UInt32]()
        mutating func add(_ p: SIMD3<Float>, _ n: SIMD3<Float>, s: Float, kind: Int, phi: Float, l: Float, c: SIMD3<Float>) -> UInt32 {
            var f = phi / (2 * .pi); f -= floor(f)
            pos.append(p); nrm.append(simd_normalize(n)); uv.append(SIMD2(s, Float(kind) + f * 0.9)); uv2.append(SIMD2(l, 0)); col.append(SIMD4(c, 1))
            return UInt32(pos.count - 1)
        }
        func geometry() -> (geometry: SCNGeometry, tris: Int) {
            let vs = SCNGeometrySource(vertices: pos.map { SCNVector3($0) })
            let ns = SCNGeometrySource(normals: nrm.map { SCNVector3($0) })
            let t0 = SCNGeometrySource(textureCoordinates: uv.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
            let t1 = SCNGeometrySource(textureCoordinates: uv2.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
            let cd = col.withUnsafeBufferPointer { Data(buffer: $0) }
            let cs = SCNGeometrySource(data: cd, semantic: .color, vectorCount: col.count, usesFloatComponents: true,
                                       componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
            var els = [SCNGeometryElement(indices: tri, primitiveType: .triangles)]
            if !lines.isEmpty { els.append(SCNGeometryElement(indices: lines, primitiveType: .line)) }
            return (SCNGeometry(sources: [vs, ns, t0, t1, cs], elements: els), tri.count / 3)
        }
    }

    /// Bell profile: radius and height at s (0 apex ... 1 rim) for a dome of radius R and height H.
    static func bell(_ s: Float, R: Float, H: Float, flare: Float) -> SIMD2<Float> {
        let th0: Float = 1.32
        let th = s * th0
        var rho = R * sin(th) / sin(th0)
        let y = H * (cos(th) - cos(th0)) / (1 - cos(th0))
        rho += flare * R * aqSmoothstep(0.82, 1, s)
        return SIMD2(rho, y)
    }

    static func shell(_ m: inout JMesh, R: Float, H: Float, thick: Float, flare: Float, rings: Int, segs: Int,
                      outer: SIMD3<Float>, inner: SIMD3<Float>, scallops: Int) {
        for side in 0..<2 {
            var rows = [UInt32]()
            for i in 0...rings {
                let s = pow(Float(i) / Float(rings), 0.85)
                rows.append(UInt32(m.pos.count))
                for k in 0...segs {
                    let phi = Float(k) / Float(segs) * 2 * .pi
                    // the margin is scalloped into lappets (eight rhopalia notches)
                    let lap = 1 - 0.035 * aqSmoothstep(0.9, 1, s) * pow(abs(cos(phi * Float(scallops) / 2)), 8)
                    func at(_ ss: Float, _ pp: Float) -> SIMD3<Float> {
                        let b = bell(ss, R: R, H: H, flare: flare)
                        var rho = b.x * lap, y = b.y
                        if side == 1 { rho *= 0.965; y -= thick * pow(1 - ss, 1.4) + 0.02 * R }
                        return SIMD3(cos(pp) * rho, y, sin(pp) * rho)
                    }
                    let p = at(s, phi)
                    let ds = at(min(1, s + 0.01), phi) - at(max(0, s - 0.01), phi)
                    let dp = at(max(0.02, s), phi + 0.01) - at(max(0.02, s), phi - 0.01)
                    var n = simd_normalize(simd_cross(dp, ds) + SIMD3(0, 1e-5, 0))
                    if s < 0.02 { n = SIMD3(0, 1, 0) }
                    if simd_dot(n, SIMD3(p.x, p.y + H, p.z)) < 0 { n = -n }
                    if side == 1 { n = -n }
                    _ = m.add(p, n, s: s, kind: side, phi: phi, l: 0, c: side == 0 ? outer : inner)
                }
            }
            let rs = UInt32(segs + 1)
            for i in 0..<rings { for k in 0..<UInt32(segs) {
                let a = rows[i] + k, b = a + 1, c = rows[i + 1] + k, d = c + 1
                m.tri += [a, c, b, b, c, d]
            } }
            _ = rs
        }
    }

    static func sOf(rho: Float, R: Float) -> Float { min(1, asin(min(1, rho / R * sin(1.32))) / 1.32) }

    /// A round tube along a path; every vertex hangs at s and is `kind`.
    static func tube(_ m: inout JMesh, _ path: [SIMD3<Float>], r: (Float) -> Float, sides: Int, s: (Int) -> Float, kind: Int, phi: Float,
                     lengths: [Float], c: SIMD3<Float>, closed: Bool = false) {
        var rows = [UInt32]()
        var ref = SIMD3<Float>(0, 1, 0)
        for i in 0..<path.count {
            let tn = simd_normalize(path[min(path.count - 1, i + 1)] - path[max(0, i - 1)] + SIMD3(1e-6, 0, 0))
            var sd = simd_cross(tn, ref)
            if simd_length(sd) < 1e-3 { ref = SIMD3(1, 0, 0); sd = simd_cross(tn, ref) }
            sd = simd_normalize(sd)
            let up = simd_cross(sd, tn)
            ref = up
            rows.append(UInt32(m.pos.count))
            let rr = r(Float(i) / Float(max(1, path.count - 1)))
            for k in 0...sides {
                let a = Float(k) / Float(sides) * 2 * .pi
                let n = sd * cos(a) + up * sin(a)
                _ = m.add(path[i] + n * rr, n, s: s(i), kind: kind, phi: phi, l: lengths[i], c: c)
            }
        }
        for i in 0..<(path.count - 1) { for k in 0..<UInt32(sides) {
            let a = rows[i] + k, b = a + 1, cc = rows[i + 1] + k, d = cc + 1
            m.tri += [a, cc, b, b, cc, d]
        } }
        _ = closed
    }

    static func lengths(_ path: [SIMD3<Float>]) -> [Float] {
        var out: [Float] = [0]
        for i in 1..<path.count { out.append(out[i - 1] + simd_length(path[i] - path[i - 1])) }
        return out
    }

    /// Moon jelly, bell radius R (cm): a flat milky dome with a scalloped margin, four horseshoe gonads, a fringe of
    /// fine short tentacles, four frilly oral arms.
    static func moonGeometry(R: Float) -> (geometry: SCNGeometry, tris: Int) {
        var m = JMesh()
        var rnd = AquariumRandom(seed: 0xA0E1)
        let H = 0.36 * R
        let milk = SIMD3<Float>(0.80, 0.86, 0.95)
        shell(&m, R: R, H: H, thick: 0.22 * R, flare: 0.05, rings: AquariumSoftBodies.full ? 20 : 13, segs: AquariumSoftBodies.full ? 48 : 32, outer: milk, inner: milk * 0.8, scallops: 8)
        // four horseshoe gonads on the underside, openings toward the centre, lavender
        let gon = SIMD3<Float>(0.80, 0.62, 0.95)
        for g in 0..<4 {
            let phiC = Float.pi / 4 + Float(g) * .pi / 2
            let rc = 0.36 * R, rg = 0.15 * R
            let cen = SIMD2<Float>(cos(phiC), sin(phiC)) * rc
            var path = [SIMD3<Float>]()
            let n = 22
            for i in 0...n {
                // the arc opens toward the centre: from -150 to +150 degrees about the outward direction
                let a = phiC + (-2.55 + 5.1 * Float(i) / Float(n))
                let xz = cen + SIMD2(cos(a), sin(a)) * rg * (1 + 0.08 * sin(Float(i) * 1.7))
                let rho = simd_length(xz)
                let s = sOf(rho: rho, R: R)
                let b = bell(s, R: R, H: H, flare: 0.05)
                let y = b.y - 0.22 * R * pow(1 - s, 1.4) - 0.02 * R - 0.05 * R
                path.append(SIMD3(xz.x * 0.965, y, xz.y * 0.965))
            }
            let L = lengths(path)
            tube(&m, path, r: { 0.045 * R * (0.7 + 0.3 * sin($0 * .pi)) }, sides: AquariumSoftBodies.full ? 10 : 6, s: { sOf(rho: simd_length(SIMD2(path[$0].x, path[$0].z)), R: R) },
                 kind: 2, phi: phiC, lengths: L.map { _ in 0 }, c: gon)
        }
        // four oral arms from the centre, between the gonads: each a thick central rib with two frilled vanes
        // (a V in section, so it has body from every side), the free edges finely ruffled and curling
        let armC = SIMD3<Float>(0.82, 0.80, 0.95)
        for a in 0..<4 {
            let phi = Float(a) * .pi / 2 + rnd.range(-0.15, 0.15)
            let out = SIMD3<Float>(cos(phi), 0, sin(phi)), tg = SIMD3<Float>(-sin(phi), 0, cos(phi))
            let L = R * rnd.range(0.8, 1.05)
            let y0 = H - 0.22 * R - 0.05 * R
            let n = AquariumSoftBodies.full ? 40 : 24
            let across = 6
            for vane in 0..<2 {
                // the two vanes fold outward from the rib, at +-55 degrees from the tangent
                let vs: Float = vane == 0 ? 1 : -1
                var rows = [UInt32]()
                for i in 0...n {
                    let f = Float(i) / Float(n)
                    let l = L * f
                    let c = SIMD3<Float>(0, y0, 0) + out * (0.08 * R + 0.32 * R * f) + SIMD3(0, -l, 0) + tg * sin(f * 3 + Float(a)) * 0.08 * R
                    let w = 0.12 * R * (1 - 0.4 * f)
                    let vd = simd_normalize(tg * vs * 0.6 + out * 0.8)
                    rows.append(UInt32(m.pos.count))
                    for k in 0...across {
                        let u = Float(k) / Float(across)           // 0 at the rib ... 1 at the free edge
                        // frills: a fine ruffle growing toward the edge, the edge curling back
                        let ruff = pow(u, 1.6) * 0.07 * R * sin(l / R * 30 + Float(a) * 1.3 + vs)
                        let curlB = pow(u, 3) * 0.05 * R
                        let p = c + vd * (u * w) + simd_cross(vd, SIMD3(0, 1, 0)) * ruff - out * curlB * vs + SIMD3(0, ruff * 0.3, 0)
                        let nn = simd_cross(vd, SIMD3<Float>(0, 1, 0)) + vd * (ruff * 3 / R)
                        _ = m.add(p, nn, s: 0.1, kind: 4, phi: phi, l: l, c: armC * (u > 0.8 ? 1.15 : 1))
                    }
                }
                for i in 0..<n { for k in 0..<UInt32(across) {
                    let p0 = rows[i] + k, p1 = p0 + 1, p2 = rows[i + 1] + k, p3 = p2 + 1
                    m.tri += [p0, p2, p1, p1, p2, p3]
                } }
            }
        }
        // the fringe: fine short tentacles all round the margin (lines)
        let nt = AquariumSoftBodies.full ? 160 : 80
        let tc = SIMD3<Float>(0.85, 0.88, 0.96)
        for t in 0..<nt {
            let phi = Float(t) / Float(nt) * 2 * .pi + rnd.range(-0.01, 0.01)
            let b = bell(1, R: R, H: H, flare: 0.05)
            let root = SIMD3<Float>(cos(phi) * b.x * 0.985, b.y - 0.01 * R, sin(phi) * b.x * 0.985)
            let out = SIMD3<Float>(cos(phi), 0, sin(phi))
            let L = R * rnd.range(0.12, 0.34)
            let curl = rnd.range(-1.0, 1.0)
            var prev: UInt32 = 0
            for i in 0...5 {
                let f = Float(i) / 5
                let p = root + out * (0.12 * L * f + curl * 0.15 * L * f * f) + SIMD3(0, -L * f, 0)
                let v = m.add(p, out, s: 1, kind: 3, phi: phi, l: L * f, c: tc)
                if i > 0 { m.lines += [prev, v] }
                prev = v
            }
        }
        return m.geometry()
    }

    /// Pacific sea nettle, bell radius R: a deeper amber bell with dark radial stripes, long ruffled oral arms and
    /// 24 long maroon tentacles trailing about 30 cm.
    static func nettleGeometry(R: Float) -> (geometry: SCNGeometry, tris: Int) {
        var m = JMesh()
        var rnd = AquariumRandom(seed: 0xC4A5)
        let H = 0.55 * R
        let amber = SIMD3<Float>(0.95, 0.62, 0.30)
        shell(&m, R: R, H: H, thick: 0.18 * R, flare: 0.04, rings: AquariumSoftBodies.full ? 20 : 13, segs: AquariumSoftBodies.full ? 48 : 32, outer: amber, inner: amber * 0.75, scallops: 16)
        // four long spiralling oral arms: ruffled ribbons, cream
        let armC = SIMD3<Float>(0.98, 0.86, 0.70)
        for a in 0..<4 {
            let phi = Float(a) * .pi / 2 + 0.4
            let L = R * rnd.range(4.5, 6.0)
            let y0 = H - 0.18 * R - 0.05 * R
            let n = 72
            var rows = [UInt32]()
            for i in 0...n {
                let f = Float(i) / Float(n)
                let l = L * f
                let tw = phi + f * 2.4
                let out = SIMD3<Float>(cos(tw), 0, sin(tw)), tg = SIMD3<Float>(-sin(tw), 0, cos(tw))
                let c = SIMD3<Float>(0, y0, 0) + out * (0.12 * R + 0.25 * R * sin(f * .pi)) + SIMD3(0, -l, 0)
                let w = 0.22 * R * (1 - 0.6 * f)
                rows.append(UInt32(m.pos.count))
                for k in 0...4 {
                    let u = Float(k) / 4 * 2 - 1
                    let ruff = pow(abs(u), 1.6) * 0.10 * R * sin(l * 1.3 + u * 2)
                    let p = c + tg * u * w + out * ruff
                    _ = m.add(p, out + tg * (ruff * 3 / R), s: 0.1, kind: 4, phi: phi, l: l, c: armC)
                }
            }
            for i in 0..<n { for k in 0..<UInt32(4) {
                let p0 = rows[i] + k, p1 = p0 + 1, p2 = rows[i + 1] + k, p3 = p2 + 1
                m.tri += [p0, p2, p1, p1, p2, p3]
            } }
        }
        // 24 long tentacles from the margin (lines, 28 points, about 30 cm)
        let tc = SIMD3<Float>(0.75, 0.32, 0.22)
        for t in 0..<24 {
            let phi = (Float(t) + 0.5) / 24 * 2 * .pi
            let b = bell(1, R: R, H: H, flare: 0.04)
            let root = SIMD3<Float>(cos(phi) * b.x * 0.97, b.y - 0.02 * R, sin(phi) * b.x * 0.97)
            let out = SIMD3<Float>(cos(phi), 0, sin(phi))
            let L = rnd.range(24, 34)
            var prev: UInt32 = 0
            for i in 0...28 {
                let f = Float(i) / 28
                let p = root - out * (R * 0.3 * aqSmoothstep(0, 0.3, f)) + SIMD3(0, -L * f, 0)
                let v = m.add(p, out, s: 1, kind: 5, phi: phi, l: L * f, c: tc)
                if i > 0 { m.lines += [prev, v] }
                prev = v
            }
        }
        return m.geometry()
    }
}

enum AQJellyShaders {
    /// The pulse (see the file header). aq_jp = (phase, amplitude, lag in phase per cm along a tentacle, rim lift cm);
    /// aq_jv = (velocity in the bell's frame, cm/s; time).
    static let geometry = """
    #pragma arguments
    float4 aq_jp;
    float4 aq_jv;
    float aq_jkind;

    #pragma body
    float2 jUV = _geometry.texcoords[0];
    float jS = clamp(jUV.x, 0.0, 1.0);
    float jKind = floor(jUV.y);
    float jPhi = fract(jUV.y) / 0.9 * 6.2832;
    float jL = _geometry.texcoords[1].x;
    float jTrail = jKind > 2.5 ? 1.0 : 0.0;
    float jQ = fract(aq_jp.x - 0.13 * jS - jL * aq_jp.z * jTrail);
    // fast in (about a fifth of the cycle), slow out
    float jC = jQ < 0.22 ? smoothstep(0.0, 0.22, jQ) : exp(-(jQ - 0.22) * 4.0);
    float jW = jTrail > 0.5 ? 1.0 : pow(jS, 1.3);
    // the margin flares outward as the bell relaxes
    float jFl = smoothstep(0.7, 1.0, jS) * smoothstep(0.2, 0.42, jQ) * (1.0 - smoothstep(0.55, 0.95, jQ));
    float jK = 1.0 - aq_jp.y * 0.26 * jC * jW + aq_jp.y * 0.07 * jFl * (jKind < 2.5 || jKind > 2.5 ? 1.0 : 0.0);
    float3 jP = _geometry.position.xyz;
    jP.xz *= jK;
    jP.y += aq_jp.y * jC * jW * aq_jp.w;
    // tentacles and arms trail behind the motion, more toward their ends, and wave slowly
    if (jTrail > 0.5 || jKind == 4.0) {
        float jF = jL;
        float jT = aq_jv.w;
        jP -= aq_jv.xyz * (jF * jF) * 0.0032;
        float jWave = sin(jF * 0.55 - jT * 1.3 + jPhi * 3.0) * 0.06 * jF;
        jP.x += jWave * cos(jPhi + 1.57);
        jP.z += jWave * sin(jPhi + 1.57);
        // the arms swing in with the pulse, lagging
        jP.xz *= 1.0 - 0.10 * jC * min(1.0, jF * 0.2);
    }
    _geometry.position.xyz = jP;
    float3 jN = _geometry.normal;
    jN.xz /= max(0.5, jK);
    _geometry.normal = normalize(jN);
    """

    /// Additive thin-shell tissue. Kind from texcoord0.y (see `AquariumJellies.JMesh`).
    static let fragment = AQShaders.mediumFunctions + "\n" + """

    #pragma arguments
    """ + "\n" + AQShaders.mediumArguments + "\n" + """
    float4 aq_jtint;
    float aq_jkind;

    #pragma body
    """ + "\n" + AQShaders.worldPos + "\n" + """
    float2 jUV = _surface.diffuseTexcoord;
    float jS = jUV.x;
    float jKind = floor(jUV.y + 0.001);
    float jPhi = fract(jUV.y) / 0.9 * 6.2832;
    float3 jN = normalize(_surface.normal);
    float3 jV = normalize(_surface.view);
    float jNV = abs(dot(jN, jV));
    float jRim = pow(max(0.0, 1.0 - jNV), 2.4);
    float3 jWN = normalize((scn_frame.inverseViewTransform * float4(jN, 0.0)).xyz);
    float jUp = 0.55 + 0.45 * abs(jWN.y);
    float3 jBase = _surface.diffuse.rgb;
    float3 jCol;
    if (jKind < 1.5) {
        // the shell: almost clear face on, bright edge on; radial canals and the ring canal; the lens thicker at the apex
        float jCan = pow(abs(cos(jPhi * (aq_jkind > 0.5 ? 8.0 : 8.0))), 60.0) * smoothstep(0.12, 0.4, jS);
        float jCan2 = pow(abs(cos(jPhi * 16.0 + 1.5708)), 90.0) * smoothstep(0.35, 0.8, jS) * 0.6;
        float jRing = smoothstep(0.90, 0.95, jS) * (1.0 - smoothstep(0.97, 1.0, jS));
        float jFace = 0.025 + 0.03 * (1.0 - jS);
        jCol = jBase * (jFace + 0.55 * jRim + (jCan + jCan2) * 0.06 + jRing * 0.12) * jUp;
        if (aq_jkind > 0.5) {
            // sea nettle: dark radial stripes on the amber bell (sixteen), denser colour toward the margin
            float jSt = smoothstep(0.55, 0.9, abs(cos(jPhi * 8.0)));
            jCol *= mix(1.0, 0.35, jSt * smoothstep(0.2, 0.7, jS));
            jCol *= 1.0 + 0.8 * smoothstep(0.6, 1.0, jS);
        }
        if (jKind > 0.5) { jCol *= 0.7; }
    } else if (jKind < 2.5) {
        // gonads: denser tissue, glow evenly
        jCol = jBase * (0.16 + 0.28 * jRim) * jUp;
    } else if (jKind < 3.5 || jKind > 4.5) {
        // tentacles (lines): faint, a little brighter on the long nettle ones
        jCol = jBase * (jKind > 4.5 ? 0.22 : 0.10);
    } else {
        // oral arms: frilly, milky edges
        jCol = jBase * (0.05 + 0.32 * jRim) * jUp;
    }
    jCol *= aq_jtint.rgb * aq_jtint.w;
    jCol = aq_medium(jCol, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 1.0);
    _output.color = float4(jCol, 1.0);
    """
}
