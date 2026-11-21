import Foundation
import SceneKit
import simd

// The betta (Betta splendens), one male: the only fish with long flowing fins. The generated mesh is the body (generated
// with its fins trimmed to stubs); the dorsal, anal and caudal fins are procedural sheets that flow:
//  - each fin is a grid (u along its base, v out to the free edge) posed in the vertex shader from the base line, a rest
//    direction and length per column, and four uniforms: the body's own swim wave and bend at the fin's base (so the
//    roots move with the body), the fins' lateral flow and sweep (damped springs on the CPU driven by the turn rate and
//    the speed: the edges trail and overshoot), a travelling ripple whose amplitude grows toward the edge, and the flare
//    (fins spread wide and stiff) against droop (the fins hang and fold, at rest on a leaf);
//  - the colour is deep blue with iridescent rays and a red base, the membrane thinning and going translucent toward the
//    edge, with no alpha card edges: the sheet's own outline, soft only in its last few percent.
// Brain: patrols slowly through the upper water, now and then rests on a leaf or near the plant tops (fins drooping),
// and flares (fins and gill covers spread, body shimmying) at its reflection in a side glass or at a resting album cover.

extension FishSpecies {
    public static var betta: FishSpecies {
        var s = FishSpecies.communityBase(id: "betta", lengthCM: 6.5)
        s.lengthSpread = 0.02
        s.waveE0 = 0.05; s.tailAmp = 0.07; s.wavelength = 1.0; s.beatF0 = 1.6; s.beatF1 = 3.5
        s.thrustBL = 4; s.glideTau = 0.7                    // the fins are heavy drag: slow, gliding
        s.quadDrag = 0.01
        s.turnHover = 0.9; s.turnBeat = 3
        s.cruiseBL = 0.35
        s.depthBand = 40...66
        s.eyeLook = FishEyeLook(inner: SIMD3(0.55, 0.3, 0.3), outer: SIMD3(0.2, 0.08, 0.1), pupil: 0.18)
        s.meshFinOpacity = 0.9
        return s
    }
}

/// Components the cast hands its FishSociety (the round 4 species with their own brains).
public protocol FishSocietyMember: AnyObject { var society: FishSociety? { get set } }

public final class AquariumBetta: AquariumAnimals, FishSocietyMember {
    public let node = SCNNode()
    public var society: FishSociety?
    public let species: FishSpecies
    private weak var scene: AquariumScene?
    private let template: FishTemplate
    private var motor: FishMotor
    private let fishNode: SCNNode
    private let geometry: SCNGeometry
    private let masks: [FishUniformMask]
    private let finMaterial: SCNMaterial
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private var simTime: Double = 0
    private var stepIndex = 0
    private let start: SIMD3<Float>
    private enum Act { case patrol, rest, flare }
    private var act = Act.patrol
    private var actLeft: Float = 10
    private var goal = SIMD3<Float>.zero
    private var face: SIMD3<Float>?
    // the fins' springs
    private var lat: Float = 0, latV: Float = 0
    private var sweep: Float = 0, sweepV: Float = 0
    private var flare: Float = 0.4, droop: Float = 0.2
    private var ripple: Float = 0
    private var shimmy: Float = 0
    // tap the glass (AquariumHide.swift): bolt to cover, hold by the shared clock, then back to patrolling
    private var taps = FishTapWatch()
    private var hide: FishHide
    private var shade: FishShade?
    private var lastMurkT: Double = 0
    private let field: FishObstacleField
    public static let step: Double = 1.0 / 120.0

    public init?(scene: AquariumScene, scale: Float, start: SIMD3<Float> = SIMD3(20, 55, -20), label: String = "fish.betta") {
        let sp = FishSpecies.betta.scaled(by: scale)
        guard let tp = FishTemplate.make(sp, method: .mesh, scene: scene) else { return nil }
        species = sp; self.scene = scene; template = tp; self.start = start
        baseRandom = scene.random.fork(label); rng = baseRandom
        hide = FishHide(label: label)
        field = FishObstacleField(scene: scene)
        let (n, g) = tp.instance(lengthCM: sp.lengthCM)
        fishNode = n; geometry = g; masks = tp.uniformMasks
        motor = FishMotor(species: sp, length: sp.lengthCM, position: start, yaw: 0.3, rng: baseRandom.fork("motor"))
        let info = AquariumFishAssets.info(sp.id)
        let fins = Self.finGeometry(outline: info.map { FishOutline($0) }, bodyFrac: info?.bodyFrac ?? 0.8)
        finMaterial = Self.material(medium: scene.medium)
        fins.materials = [finMaterial]
        let fn = SCNNode(geometry: fins)
        fn.name = "fish.betta.fins"
        fishNode.addChildNode(fn)
        node.addChildNode(fishNode)
        node.name = label
        shade = FishShade(node: fishNode)
        reset()
    }

    private func reset() {
        rng = baseRandom; simTime = 0; stepIndex = 0
        motor = FishMotor(species: species, length: species.lengthCM, position: start, yaw: 0.3, rng: baseRandom.fork("motor"))
        act = .patrol; actLeft = rng.range(8, 14); goal = start; face = nil
        lat = 0; latV = 0; sweep = 0; sweepV = 0; flare = 0.4; droop = 0.2; ripple = 0; shimmy = 0
        taps.reset(); hide.end(); hide.murk = 0; lastMurkT = 0
    }

    public func update(context: AquariumContext) {
        if context.time + 1e-6 < simTime { reset() }
        let h = Float(Self.step)
        taps.ingest(context.disturbances)
        while simTime + Self.step <= context.time + 1e-7 {
            if let d = taps.next(at: simTime, position: motor.pos) { knocked(d) }
            if hide.active && !hide.holding(scene: scene, at: simTime) { release() }
            if stepIndex % 4 == 0 && !hide.active { think(h * 4) }
            var it = FishIntent()
            let to = goal - motor.pos, d = simd_length(to)
            it.direction = d > 1e-3 ? to / d : motor.forward
            it.gait = .burstCoast
            switch act {
            case .patrol: it.speed = min(species.cruiseBL * motor.L, d * 0.5)
            case .rest: it.speed = min(0.1 * motor.L, d * 0.3); it.gait = .hover
            case .flare:
                it.speed = min(0.15 * motor.L, d * 0.4); it.gait = .hover
                if let f = face { it.direction = simd_normalize(f - motor.pos + SIMD3(0, 0.001, 0)) }
            }
            motor.gapeBias = act == .flare ? 0.5 : 0
            // fish fix 2: round the album (it only knew of it as somewhere to flare at); its long fins reach half a body
            it.direction = FishAlbumKeepOut.steer(scene, pos: motor.pos, dir: it.direction, reach: 0.5 * motor.L, look: 1.2 * motor.L)
            if hide.active { it = hide.intent(for: motor) }
            motor.step(h, intent: it, flow: .zero)
            if hide.active { hide.drive(&motor, h) }
            if hide.active {
                // the long fins are a body's width out: keep rock and stems off it on the dash
                var p = motor.pos, v = motor.vel
                field.resolve(position: &p, velocity: &v, radius: motor.L * 0.3)
                motor.pos = p; motor.vel = v
            }
            var bp = motor.pos, bv = motor.vel
            FishAlbumKeepOut.resolve(scene, pos: &bp, vel: &bv, forward: motor.forward, halfLength: 0.4 * motor.L, reach: 0.5 * motor.L)
            motor.pos = bp; motor.vel = bv
            FishAlbumKeepOut.track("betta", scene, pos: motor.pos, forward: motor.forward, halfLength: 0.4 * motor.L, reach: 0.5 * motor.L, t: simTime)
            stepFins(h)
            simTime += Self.step; stepIndex += 1
        }
        hide.stepMurk(position: motor.pos, scene: scene, dt: Float(simTime - lastMurkT)); lastMurkT = simTime
        shade?.set(hide.murk)
        fishNode.simdPosition = motor.pos
        fishNode.simdOrientation = simd_quatf(angle: motor.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: motor.pitch, axis: SIMD3(0, 0, 1))
            * simd_quatf(angle: motor.roll + shimmy, axis: SIMD3(1, 0, 0))
        var u = motor.uniforms
        if act == .flare { u.fins.z = max(u.fins.z, 1.6) }     // the gill covers flared out
        u.apply(to: geometry, masks: masks)
        let wv = u.wave, bd = u.bend
        finMaterial.setValue(NSValue(scnVector4: SCNVector4(wv)), forKey: "bt_wave")
        finMaterial.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(bd.x, species.pivot, species.waveE0, 0))), forKey: "bt_bend")
        finMaterial.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(lat, sweep, ripple, 0))), forKey: "bt_flow")
        finMaterial.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(flare, droop, 0, 0))), forKey: "bt_pose")
        society?.schools[species.id] = [FishBody(position: motor.pos, velocity: motor.vel, forward: motor.forward, radius: motor.L * 0.8, threat: 0)]
        scene?.pushPlants(at: motor.pos, radius: motor.L * 0.7, velocity: motor.vel)
    }

    private func stepFins(_ h: Float) {
        let ts = species.timeScale
        func spring(_ x: inout Float, _ v: inout Float, _ target: Float, hz: Float, zeta: Float) {
            let w = 2 * Float.pi * hz / ts
            v += (w * w * (target - x) - 2 * zeta * w * v) * h
            x += v * h
        }
        let speed = simd_dot(motor.vel, motor.forward) / max(1, motor.L)
        // the edges trail the turn (opposite the turn) and the speed sweeps them back; light damping: they overshoot
        // (silverdollar round 3: the trail capped at 0.35, was 0.6: in a nose-up turn the fins smeared out sideways as a sheet)
        spring(&lat, &latV, max(-0.35, min(0.35, -0.4 * motor.yawRate)), hz: 0.7, zeta: 0.3)
        spring(&sweep, &sweepV, max(0, min(1, speed * 0.9)), hz: 0.5, zeta: 0.35)
        let flareT: Float = act == .flare ? 1 : (act == .rest ? 0.15 : 0.45)
        let droopT: Float = act == .rest ? 0.9 : (act == .flare ? 0 : 0.3)
        flare += (flareT - flare) * min(1, h * (act == .flare ? 4 : 0.8))
        droop += (droopT - droop) * min(1, h * 0.6)
        ripple += h * 2 * .pi * (0.45 + 0.4 * flare + 0.3 * speed)
        shimmy = act == .flare ? 0.12 * sin(Float(simTime) * 9) * flare : shimmy * 0.95
    }

    /// A knock reached it: a C-start away and a dash into cover the couch cannot see, fins clamped (the rest pose).
    private func knocked(_ d: AquariumDisturbance) {
        guard let sc = scene else { return }
        if !hide.active || !hide.arrived(motor.pos, within: motor.L) {
            hide.start(scene: sc, from: motor.pos, band: 4...40, reach: 85, bodyLength: motor.L, at: simTime)
            motor.startle(awayYaw: hide.awayYaw(from: motor.pos), strength: 1)
        }
        act = .rest; face = nil; shimmy = 0
    }

    /// The shared clock says it may come out: patrol again from where it is.
    private func release() {
        hide.end()
        act = .patrol; actLeft = rng.range(0.5, 3); face = nil; goal = motor.pos
    }

    private func think(_ dt: Float) {
        actLeft -= dt
        let tank = scene?.tank
        let halfW = (tank?.width ?? 144) / 2
        if actLeft > 0 {
            if act == .flare, let f = face, simd_length(SIMD2(motor.pos.x - f.x, motor.pos.z - f.z)) > 3 * motor.L { goal = f + (motor.pos - f) * 0.4 }
            return
        }
        let r = rng.unit()
        if act == .patrol && r < 0.3 {
            // flare at its reflection in the nearer side glass, or at the album's cover if one rests in view
            if let sl = scene?.sleeveObstacles.first(where: { !$0.falling }), rng.unit() < 0.5 {
                face = sl.center
                goal = sl.center + SIMD3(0, 0, 8)
            } else {
                let side: Float = motor.pos.x > 0 ? 1 : -1
                face = SIMD3(side * halfW, motor.pos.y, motor.pos.z)
                goal = SIMD3(side * (halfW - 2.5 * motor.L), motor.pos.y, motor.pos.z)
            }
            act = .flare; actLeft = rng.range(5, 9)
        } else if act == .patrol && r < 0.45 {
            // a rest near the plant tops (on a leaf)
            act = .rest; actLeft = rng.range(10, 22); face = nil
            goal = SIMD3(rng.range(-halfW + 20, halfW - 20), rng.range(36, 46), rng.range(-34, -18))
        } else {
            act = .patrol; actLeft = rng.range(10, 20); face = nil
            goal = SIMD3(rng.range(-halfW + 15, halfW - 15), rng.range(species.depthBand.lowerBound, min(species.depthBand.upperBound, (tank?.waterline ?? 73) - 6)),
                         rng.range(-34, -10))
        }
    }

    public var positions: [SIMD3<Float>] { [motor.pos] }
    public var centroid: SIMD3<Float> { motor.pos }

    // MARK: the fins

    /// Each fin a grid: u along its base, v out to the edge. Per vertex: the base point (position), the rest direction
    /// (normal slot: a unit vector, safe for SceneKit), the fin's length at that column and the fin code in the colour.
    static func finGeometry(outline: FishOutline?, bodyFrac bf: Float) -> SCNGeometry {
        var p = [SCNVector3](), n = [SCNVector3](), uv = [CGPoint](), idx = [UInt32](), col = [SIMD4<Float>]()
        func top(_ s: Float) -> Float { outline.map { $0.top(s) } ?? 0.1 }
        func bot(_ s: Float) -> Float { outline.map { -$0.bottom(s) } ?? -0.1 }
        func fin(code: Float, nu: Int, nv: Int, base: (Float) -> SIMD3<Float>, dir: (Float) -> SIMD3<Float>, len: (Float) -> Float) {
            let b0 = UInt32(p.count)
            for i in 0...nu {
                let u = Float(i) / Float(nu)
                let B = base(u), D = simd_normalize(dir(u)), Ln = len(u)
                for j in 0...nv {
                    let v = Float(j) / Float(nv)
                    p.append(SCNVector3(B.x, B.y, B.z)); n.append(SCNVector3(D.x, D.y, D.z))
                    uv.append(CGPoint(x: CGFloat(u), y: CGFloat(v)))
                    col.append(SIMD4(Ln, code, 0, 1))
                }
            }
            for i in 0..<nu {
                for j in 0..<nv {
                    let a = b0 + UInt32(i * (nv + 1) + j), b = a + UInt32(nv + 1)
                    idx += [a, b, a + 1, a + 1, b, b + 1]
                }
            }
        }
        // dorsal: from mid back to near the tail, up and back, longest at the rear
        // (silverdollar round 3: every root sunk into the body, 0.025 of a length inside its outline, was 0.008: the fins
        // showed a gap from the body where the generated stubs did not reach the outline)
        fin(code: 0, nu: 18, nv: 10, base: { u in let s = 0.42 + 0.34 * u; return SIMD3(0.5 - s, top(s) - 0.025, 0) },
            dir: { u in SIMD3(-0.55 - 0.9 * u, 1, 0) }, len: { u in 0.12 + 0.3 * sin(min(1, u * 1.15) * .pi * 0.62) })
        // anal: a long low curtain from behind the belly to the tail, hanging down and back
        fin(code: 1, nu: 22, nv: 12, base: { u in let s = 0.3 + 0.48 * u; return SIMD3(0.5 - s, bot(s) + 0.025, 0) },
            dir: { u in SIMD3(-0.35 - 0.8 * u, -1, 0) }, len: { u in 0.18 + 0.32 * sin(min(1, u * 1.1) * .pi * 0.6) })
        // caudal: a huge fan from the tail base, from up-back through back to down-back
        // (the caudal root a little forward on the tail stalk and as tall as the stalk, was a point at its end)
        let tb = SIMD3<Float>(0.5 - bf + 0.045, 0, 0)
        fin(code: 2, nu: 26, nv: 14, base: { u in tb + SIMD3(0, (u - 0.5) * 0.1, 0) },
            dir: { u in let a = (u - 0.5) * 1.7 - 0.15; return SIMD3(-cos(a), sin(a), 0) }, len: { u in 0.4 + 0.14 * cos((u - 0.45) * 2.4) })
        let cd = col.withUnsafeBufferPointer { Data(buffer: $0) }
        let cs = SCNGeometrySource(data: cd, semantic: .color, vectorCount: col.count, usesFloatComponents: true, componentsPerVector: 4,
                                   bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        return SCNGeometry(sources: [SCNGeometrySource(vertices: p), SCNGeometrySource(normals: n), SCNGeometrySource(textureCoordinates: uv), cs],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    static func material(medium: AquariumMedium) -> SCNMaterial {
        let m = SCNMaterial()
        // (a lambert sheet: the physically based model's environment reflection washed the thin blue membrane out to lilac)
        m.lightingModel = .lambert
        m.isDoubleSided = true
        m.roughness.contents = NSNumber(value: 0.7)
        m.metalness.contents = NSNumber(value: 0)
        m.blendMode = .alpha
        m.transparencyMode = .aOne
        m.writesToDepthBuffer = false
        medium.apply(to: m, fragment: FishSwimShader.translucentFragment, extra: [.geometry: geometryShader, .surface: surfaceShader])
        for k in ["bt_wave", "bt_bend", "bt_flow", "bt_pose"] { m.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: k) }
        return m
    }

    static let geometryShader = """
    #pragma arguments
    float4 bt_wave;
    float4 bt_bend;
    float4 bt_flow;
    float4 bt_pose;
    #pragma body
    float3 B = _geometry.position.xyz;
    float3 D = normalize(_geometry.normal);
    float len = _geometry.color.x;
    float code = _geometry.color.y;
    float u = _geometry.texcoords[0].x;
    float v = _geometry.texcoords[0].y;
    float flare = bt_pose.x, droop = bt_pose.y;
    // the rest pose spread by the flare: a flared fin stands out, a drooping one folds back and down
    float spread = mix(0.55, 1.12, flare);
    float3 back = float3(-1.0, 0.0, 0.0);
    float3 d = normalize(mix(back, D, spread * (1.0 - 0.45 * droop)));
    d.y -= (0.12 + 0.45 * droop) * v * v;        // the long membrane hangs under its own weight, more toward the edge
    // the speed sweeps it back, more toward the edge
    d = normalize(mix(d, back, clamp(bt_flow.y * 0.55 * v, 0.0, 0.8)));
    float r = v * len * mix(0.85, 1.0, flare);
    float3 p = B + d * r;
    // flow: the edge trails the turn and ripples, a wave travelling out and along the fin; a flared fin is stiffer
    float soft = (1.0 - 0.55 * flare) * v * v;
    float rip = sin(bt_flow.z - v * 6.5 - u * 4.0) * 0.07 * len * (0.3 + 0.7 * v)
              + sin(bt_flow.z * 1.7 - v * 11.0 + u * 7.0) * 0.025 * len * v;
    p.z += bt_flow.x * soft * len * 0.9 + rip * (1.0 + droop);
    p.y += sin(bt_flow.z * 0.7 - v * 4.0 + u * 3.0) * 0.012 * len * v;
    // the body's own swim wave and bend at this point (so the roots move with the body)
    float s = 0.5 - p.x;
    float A = bt_wave.y, k = bt_wave.z, e0 = bt_bend.z;
    float w = A * (e0 + (1.0 - e0) * s * s) * sin(k * s - bt_wave.x - bt_wave.w * smoothstep(0.7, 1.0, s));
    float dd = s - bt_bend.y;
    p.z += w + 0.5 * bt_bend.x * dd * dd;
    _geometry.position.xyz = p;
    _geometry.normal = normalize(cross(d, float3(0.0, 0.0, 1.0)) + float3(0.0, 0.0, 1.0));
    """

    static let surfaceShader = """
    #pragma body
    // a thin membrane is lit from either side (its back was black when it swam away)
    if (dot(_surface.normal, _surface.view) < 0.0) { _surface.normal = -_surface.normal; }
    float u = _surface.diffuseTexcoord.x;
    float v = _surface.diffuseTexcoord.y;
    // rays fanning out; one colour family with the body: deep blue, a metallic sheen on the rays, a dark violet trace at
    // the root and a slightly darker edge. Silverdollar round 3: the rays were sin(u * 70)^6, hard lines a few pixels
    // apart at the TV's 1080p that hatched and moired, and the red base and translucent edge blended pink and grey over
    // the pale album and water; now soft wide rays and a nearly opaque membrane, thinning only at the very edge.
    float rays = 0.5 + 0.5 * sin(u * 24.0 + v * 1.5);
    rays *= rays;
    float3 blue = float3(0.03, 0.08, 0.40), sheen = float3(0.08, 0.22, 0.62), root = float3(0.10, 0.03, 0.22);
    float3 c = mix(root, blue, smoothstep(0.0, 0.18, v));
    c = mix(c, blue * 0.7, smoothstep(0.7, 0.95, v));
    c = mix(c, sheen, rays * 0.18 * (1.0 - v * 0.5));
    float a = mix(0.98, 0.86, smoothstep(0.6, 1.0, v));
    a *= 1.0 - smoothstep(0.95, 1.0, v);
    _surface.diffuse = float4(c * a, a);
    _surface.emission.rgb += sheen * rays * 0.03;
    """
}
