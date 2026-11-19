import Foundation
import SceneKit
import simd

// Owner, round 4 ("Mandarin dragonet and lionfish for colour and fins"): one red lionfish. The generated mesh is the
// body (generated with its fins folded); everything that makes a lionfish is procedural and moves:
//  - the pectoral fans: 15 long separate rays a side, each a banded ribbon wide at the root (overlapping into a membrane)
//    and fine at the tip, fanned out sideways and back, each lagging the one before in a slow travelling flutter, the
//    tips curling; spread wide and swung forward when it herds;
//  - 13 tall banded dorsal spines along the back, swaying with a lag;
//  - the brain: hovering slowly nose down near the rocks, now and then herding the nearest small fish with its fans
//    spread and swung forward, then a lightning lunge (a few real tail beats, mouth open) that misses; a long rest after.
// No alpha cards: every ray is its own strip of geometry, shaded in its own shader (bands from the ray coordinate).

extension FishSpecies {
    public static var lionfish: FishSpecies {
        var s = FishSpecies.communityBase(id: "lionfish", lengthCM: 24)   // (a young adult: at 18 cm it was lost on the reef)
        s.lengthSpread = 0.02
        s.waveE0 = 0.04; s.tailAmp = 0.06; s.wavelength = 1.1; s.beatF0 = 1.2; s.beatF1 = 5
        s.thrustBL = 6; s.glideTau = 0.8
        s.turnHover = 0.5; s.turnBeat = 5; s.turnEscape = 20
        s.pitchMax = 0.45
        s.cruiseBL = 0.18
        s.depthBand = 10...45
        s.eyeLook = FishEyeLook(inner: SIMD3(0.9, 0.35, 0.2), outer: SIMD3(0.55, 0.12, 0.08), pupil: 0.15)
        s.meshFinOpacity = 0.6
        return s
    }
}

public final class AquariumLionfish: AquariumAnimals, FishSocietyMember {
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
    // brain
    private enum Act { case hover, herd, lunge, rest }
    private var act = Act.hover
    private var actLeft: Float = 10
    private var goal = SIMD3<Float>.zero
    private var prey: SIMD3<Float>?
    // fins
    private var fanPhase: Float = 0
    private var spread: Float = 0.7
    private var swing: Float = 0
    private var gape: Float = 0
    // tap the glass (AquariumHide.swift): bolt to cover, hold by the shared clock, then back to hovering
    private var taps = FishTapWatch()
    private var hide: FishHide
    private var shade: FishShade?
    private var lastMurkT: Double = 0
    public static let step: Double = 1.0 / 120.0

    public init?(scene: AquariumScene, scale: Float, start: SIMD3<Float> = SIMD3(-20, 42, -12), label: String = "fish.lionfish") {
        let sp = FishSpecies.lionfish.scaled(by: scale)
        guard let tp = FishTemplate.make(sp, method: .mesh, scene: scene) else { return nil }
        species = sp; self.scene = scene; template = tp; self.start = start
        baseRandom = scene.random.fork(label); rng = baseRandom
        hide = FishHide(label: label)
        let (n, g) = tp.instance(lengthCM: sp.lengthCM)
        fishNode = n; geometry = g; masks = tp.uniformMasks
        motor = FishMotor(species: sp, length: sp.lengthCM, position: start, yaw: 0.4, rng: baseRandom.fork("motor"))
        // the rays and spines, in the fish's model space (length 1), riding its pose
        let info = AquariumFishAssets.info(sp.id)
        let fins = Self.finGeometry(outline: info.map { FishOutline($0) })
        finMaterial = Self.material(medium: scene.medium)
        fins.materials = [finMaterial]
        let fn = SCNNode(geometry: fins)
        fn.name = "fish.lionfish.rays"
        fishNode.addChildNode(fn)
        node.addChildNode(fishNode)
        node.name = label
        shade = FishShade(node: fishNode)
        reset()
    }

    private func reset() {
        rng = baseRandom; simTime = 0; stepIndex = 0
        motor = FishMotor(species: species, length: species.lengthCM, position: start, yaw: 0.4, rng: baseRandom.fork("motor"))
        act = .hover; actLeft = rng.range(8, 16); goal = start; prey = nil
        fanPhase = 0; spread = 0.7; swing = 0; gape = 0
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
            switch act {
            case .lunge:
                it.speed = 6 * motor.L; it.gait = .burstCoast; it.urgency = 1
            case .herd:
                it.speed = min(0.35 * motor.L, d * 0.5); it.gait = .hover
            default:
                it.speed = min(max(species.cruiseBL, 0.35) * motor.L, d * 0.4); it.gait = d > 2 * motor.L ? .burstCoast : .hover
                // drifting a little nose down (a posture: it had sunk down behind the rock and stayed there)
                it.direction = simd_normalize(it.direction + SIMD3(0, -0.1, 0))
            }
            motor.gapeBias = gape
            if hide.active { it = hide.intent(for: motor) }
            motor.step(h, intent: it, flow: .zero)
            if hide.active { hide.drive(&motor, h) }
            if let hs = scene?.hardscape {
                // out of the rock along its field's gradient (straight up had carried it over the towers to the surface)
                let r = motor.L * 0.3, dd = hs.distance(to: motor.pos)
                if dd < r {
                    let e: Float = 0.3, p = motor.pos
                    let g = SIMD3(hs.distance(to: p + SIMD3(e, 0, 0)) - hs.distance(to: p - SIMD3(e, 0, 0)),
                                  hs.distance(to: p + SIMD3(0, e, 0)) - hs.distance(to: p - SIMD3(0, e, 0)),
                                  hs.distance(to: p + SIMD3(0, 0, e)) - hs.distance(to: p - SIMD3(0, 0, e)))
                    let n = simd_length(g) > 1e-5 ? simd_normalize(g) : SIMD3<Float>(0, 1, 0)
                    motor.pos += n * (r - dd)
                    let vn = simd_dot(motor.vel, n); if vn < 0 { motor.vel -= n * vn }
                }
            }
            if let t = scene?.tank {
                // (while it hides it may squeeze in closer to the walls and the floor: the fans are folded)
                let half = motor.L * (hide.active ? 0.35 : 0.6)
                motor.pos.y = min(t.waterline - motor.L * 0.7, max(half + (hide.active ? 2 : 4), motor.pos.y))
                motor.pos.x = min(t.width / 2 - half, max(-t.width / 2 + half, motor.pos.x))
                motor.pos.z = min(-half * 0.6, max(-t.depth + half, motor.pos.z))
            }
            // fins: a slow flutter travelling across the fan; spread and swing ease toward the act's pose
            let spreadT: Float = act == .herd ? 1.0 : (act == .lunge || hide.active ? 0.3 : 0.88)   // (held open most of the time, folded while it bolts)
            let swingT: Float = act == .herd ? 0.35 : (act == .lunge ? -0.4 : 0)
            spread += (spreadT - spread) * min(1, h * (act == .lunge ? 8 : 1.2))
            swing += (swingT - swing) * min(1, h * (act == .lunge ? 8 : 1.0))
            fanPhase += h * 2 * .pi * (act == .herd ? 0.55 : 0.35)
            gape += ((act == .lunge ? 1 : 0) - gape) * min(1, h * 12)
            simTime += Self.step; stepIndex += 1
        }
        hide.stepMurk(position: motor.pos, scene: scene, dt: Float(simTime - lastMurkT)); lastMurkT = simTime
        shade?.set(hide.murk)
        fishNode.simdPosition = motor.pos
        fishNode.simdOrientation = simd_quatf(angle: motor.yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: motor.pitch, axis: SIMD3(0, 0, 1))
            * simd_quatf(angle: motor.roll, axis: SIMD3(1, 0, 0))
        motor.uniforms.apply(to: geometry, masks: masks)
        finMaterial.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(fanPhase, spread, swing, Float(simTime)))), forKey: "lf_fan")
        society?.schools[species.id] = [FishBody(position: motor.pos, velocity: motor.vel, forward: motor.forward,
                                                 radius: motor.L * 0.7, threat: act == .lunge ? 1 : 0.3)]
        scene?.pushPlants(at: motor.pos, radius: motor.L * 0.6, velocity: motor.vel)
    }

    /// A knock reached it: a C-start away and a dash into cover the couch cannot see, fans folded back.
    private func knocked(_ d: AquariumDisturbance) {
        guard let sc = scene else { return }
        if !hide.active || !hide.arrived(motor.pos, within: motor.L) {
            hide.start(scene: sc, from: motor.pos, band: 13...45, reach: 90, bodyLength: motor.L, inset: 0.35 * motor.L, minY: 0.35 * motor.L + 2, at: simTime)
            motor.startle(awayYaw: hide.awayYaw(from: motor.pos), strength: 1)
        }
        act = .rest; prey = nil
    }

    /// The shared clock says it may come out: hover and drift on from where it is.
    private func release() {
        hide.end()
        act = .hover; actLeft = rng.range(4, 9); goal = motor.pos; prey = nil
    }

    private func think(_ dt: Float) {
        actLeft -= dt
        let tank = scene?.tank
        let halfW = (tank?.width ?? 144) / 2 - 20
        switch act {
        case .hover, .rest:
            if actLeft <= 0 {
                // herd the nearest small fish if one is in reach, else drift to a new spot low by the rocks
                let small = (society?.tetras ?? []) + (society?.community ?? [])
                if act == .hover, let p = small.min(by: { simd_length($0.position - motor.pos) < simd_length($1.position - motor.pos) }),
                   simd_length(p.position - motor.pos) < 45 {
                    act = .herd; actLeft = rng.range(6, 10); prey = p.position
                } else {
                    act = .hover; actLeft = rng.range(10, 22)
                    // open water in front (not behind the rock towers of the reef, where it was lost), clear of the rock
                    for _ in 0..<10 {
                        goal = SIMD3(rng.range(-halfW, halfW), rng.range(24, 48), rng.range(-22, -9))
                        if (scene?.hardscape?.distance(to: goal) ?? 99) > motor.L * 0.9 { break }
                    }
                }
            }
        case .herd:
            if let p = (society?.tetras ?? []).min(by: { simd_length($0.position - motor.pos) < simd_length($1.position - motor.pos) }) {
                prey = p.position
            }
            if let p = prey {
                goal = p - motor.forward * motor.L * 0.9
                if simd_length(p - motor.pos) < motor.L * 1.3 || actLeft <= 0 {
                    // the lightning gulp: a short lunge past where the fish was (it misses)
                    act = .lunge; actLeft = 0.35 * species.timeScale
                    goal = p + simd_normalize(p - motor.pos + SIMD3(0.001, 0, 0)) * motor.L
                    scene?.disturb(AquariumDisturbance(position: p, strength: 0.5, time: simTime))
                }
            }
        case .lunge:
            if actLeft <= 0 { act = .rest; actLeft = rng.range(40, 80); goal = motor.pos }
        }
    }

    public var positions: [SIMD3<Float>] { [motor.pos] }
    public var centroid: SIMD3<Float> { motor.pos }

    // MARK: the rays

    /// Rays as ribbons in a canonical frame: each vertex carries uv = (t along the ray, ray code), the ray's own
    /// hinge in the position and its length and half width in the vertex colour (the shader builds the pose).
    /// Codes: pectoral right 0...14 -> 0.0...0.98, pectoral left 1.0...1.98, dorsal 2.0...2.98.
    static func finGeometry(outline: FishOutline?) -> SCNGeometry {
        var p = [SCNVector3](), n = [SCNVector3](), uv = [CGPoint](), idx = [UInt32](), col = [SIMD4<Float>]()
        func ray(hinge: SIMD3<Float>, len: Float, width: Float, code: Float) {
            let seg = 14
            let base = UInt32(p.count)
            for i in 0...seg {
                let t = Float(i) / Float(seg)
                let w = width * (1 - 0.82 * pow(t, 0.6))
                for side: Float in [-1, 1] {
                    p.append(SCNVector3(hinge.x, hinge.y, hinge.z))
                    n.append(SCNVector3(0, 0, 1))
                    col.append(SIMD4(len, side * w, 0, 1))
                    uv.append(CGPoint(x: CGFloat(t), y: CGFloat(code)))
                }
            }
            for i in 0..<seg {
                let a = base + UInt32(i * 2)
                idx += [a, a + 2, a + 1, a + 1, a + 2, a + 3]
            }
        }
        // pectorals: a hinge low behind the gill cover, each side
        for side in 0..<2 {
            let z: Float = side == 0 ? 0.06 : -0.06
            for k in 0..<15 {
                let f = Float(k) / 14
                ray(hinge: SIMD3(0.5 - 0.3 - 0.01 * f, -0.03 - 0.03 * f, z), len: 0.4 + 0.14 * sin(f * .pi) - 0.1 * f, width: 0.013,
                    code: Float(side) + f * 0.98)
            }
        }
        // dorsal spines along the back
        for k in 0..<13 {
            let f = Float(k) / 12
            let s = 0.2 + 0.4 * f
            let top = (outline.map { $0.top(s) } ?? 0.12) - 0.01
            let len: Float = 0.24 * (1 - 0.5 * f) + 0.05 + 0.03 * sin(Float(k) * 2.3)
            ray(hinge: SIMD3(0.5 - s, top, 0), len: len, width: 0.009, code: 2 + f * 0.98)
        }
        let cd = col.withUnsafeBufferPointer { Data(buffer: $0) }
        let cs = SCNGeometrySource(data: cd, semantic: .color, vectorCount: col.count, usesFloatComponents: true, componentsPerVector: 4,
                                   bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        return SCNGeometry(sources: [SCNGeometrySource(vertices: p), SCNGeometrySource(normals: n), SCNGeometrySource(textureCoordinates: uv), cs],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    static func material(medium: AquariumMedium) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.isDoubleSided = true
        m.roughness.contents = NSNumber(value: 0.45)
        m.blendMode = .alpha
        m.writesToDepthBuffer = true
        medium.apply(to: m, extra: [.geometry: geometryShader, .surface: surfaceShader])
        m.setValue(NSValue(scnVector4: SCNVector4(0, 0.7, 0, 0)), forKey: "lf_fan")
        return m
    }

    static let geometryShader = """
    #pragma arguments
    float4 lf_fan;
    #pragma body
    float3 H = _geometry.position.xyz;
    float len = _geometry.color.x;
    float wofs = _geometry.color.y;
    float t = _geometry.texcoords[0].x;
    float code = _geometry.texcoords[0].y;
    float part = floor(code);
    float f = (code - part) / 0.98;
    float3 dir, wdir;
    float flutter = sin(lf_fan.x - f * 2.4 - t * 2.2);
    if (part < 1.5) {
        float side = part < 0.5 ? 1.0 : -1.0;
        // the fan: from pointing down and back (f 0) to up and back (f 1), spread with lf_fan.y, swung forward with .z
        float a = mix(-0.95, 0.8, f) * (0.5 + 0.5 * lf_fan.y);
        float yawOut = (0.75 + 0.45 * lf_fan.y) + lf_fan.z;     // away from the body, like wings
        float droop = -0.45 * t * t + 0.14 * flutter * t;          // the rays arc and their tips curl and flutter
        float3 back = float3(-1.0, 0.0, 0.0);
        float3 out = float3(0.0, 0.0, side);
        float3 up = float3(0.0, 1.0, 0.0);
        float3 d0 = normalize(back * cos(yawOut) + out * sin(yawOut));
        dir = normalize(d0 * cos(a) + up * sin(a) + up * droop + out * (0.15 * flutter * t));
        wdir = normalize(cross(dir, out));
    } else {
        // dorsal spines: up and back, raked more toward the rear, swaying with a lag
        float rake = 0.5 + 0.55 * f - 0.2 * lf_fan.y + 0.35 * t * t;    // raked back, curving back toward the tip
        dir = normalize(float3(-sin(rake), cos(rake), 0.07 * sin(lf_fan.x * 0.7 - f * 3.0) * t));
        wdir = float3(1.0, 0.0, 0.0);
    }
    // along the ray, a gentle arc (it bends with its length)
    float3 pos = H + dir * (t * len) + wdir * wofs;
    _geometry.position.xyz = pos;
    _geometry.normal = normalize(cross(dir, wdir));
    """

    static let surfaceShader = """
    #pragma body
    float t = _surface.diffuseTexcoord.x;
    float code = _surface.diffuseTexcoord.y;
    float part = floor(code);
    // maroon and cream bands along the ray; the pectoral membrane near the root, translucent, spotted
    float f = fract(code);
    // irregular bands, each ray its own phase and spacing; the pale bands narrower than the dark
    float bt = t * (part < 1.5 ? 6.5 : 5.0) * (0.85 + 0.3 * fract(f * 7.31)) + f * 3.7 + 0.25 * sin(t * 9.0 + f * 11.0);
    float bands = smoothstep(0.45, 0.75, abs(fract(bt) - 0.5) * 2.0);
    float3 maroon = mix(float3(0.55, 0.08, 0.05), float3(0.4, 0.07, 0.05), fract(f * 3.1)), cream = float3(0.95, 0.9, 0.84);
    float3 c = mix(maroon, cream, bands);
    // the ray is a spine with a thin membrane down one side near the root: translucent at the root, solid spine at the tip
    float alpha = mix(0.6, 0.95, smoothstep(0.0, 0.35, t));
    _surface.diffuse = float4(c * alpha, alpha);
    _surface.ambientOcclusion = 1.0;
    _surface.emission.rgb += c * 0.12;   // (the bands still read under the actinic mood)
    """
}
