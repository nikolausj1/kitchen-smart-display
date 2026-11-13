import Foundation
import SceneKit
import simd

// Second pass of round 4: real eyes on the pleco. It sits on the front glass, the closest fish to the viewer, and its
// painted eyes showed. Two small domes laid over the painted ones (found from above on the mesh: s 0.205, |z| 0.062,
// the skin at y 0.031), each looking up and out like a bristlenose's, each swivelling on its own in small quick jumps
// (the pleco's view of the world is mostly up the glass, so no tracking: it watches whatever is over it). The glint
// is the shared cornea modifier, so it stays put while the pupil moves. Children of the body node: they ride its pose;
// the body's own swim wave does not reach this far forward.

final class PlecoEyes {
    private struct Eye {
        let node: SCNNode
        let material: SCNMaterial
        var yaw: Float = 0, pitch: Float = 0
        var tYaw: Float = 0, tPitch: Float = 0
        var wait: Float
    }
    private var eyes: [Eye] = []
    private var rng: AquariumRandom
    private let rng0: AquariumRandom

    /// Model-space landmarks (length 1): the skin at the pupil, the eye radius, the dome's bulge.
    static let skin = SIMD3<Float>(0.5 - 0.205, 0.031, 0.062)
    static let radius: Float = 0.013
    static let bulge: Float = 0.5

    init(parent: SCNNode, medium: AquariumMedium, rng: AquariumRandom) {
        self.rng = rng; rng0 = rng
        let look = FishTemplate.meshEyeLook(FishEyeLook(inner: SIMD3(0.85, 0.78, 0.55), outer: SIMD3(0.4, 0.36, 0.26),
                                                        pupil: 0.2, rim: SIMD3(0.18, 0.17, 0.15)), bulge: Self.bulge)
        let tex = FishEyePainter.eye(look)
        let geo = Self.cap(maxTheta: acos(1 - Self.bulge) + 0.5)
        for side: Float in [1, -1] {
            let m = SCNMaterial()
            m.lightingModel = .physicallyBased
            m.diffuse.contents = tex
            m.roughness.contents = NSNumber(value: 0.12)
            m.clearCoat.contents = NSNumber(value: 1.0)
            m.clearCoatRoughness.contents = NSNumber(value: 0.03)
            medium.apply(to: m, extra: [.geometry: Self.turn, .surface: FishTemplate.eyeGlint])
            m.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "pe_turn")
            let g = geo.copy() as! SCNGeometry
            g.materials = [m]
            let n = SCNNode(geometry: g)
            // the pole looks up and out
            let pole = simd_normalize(SIMD3<Float>(0.15, 1, 0.5 * side))
            n.simdOrientation = simd_quatf(from: SIMD3(0, 0, 1), to: pole)
            let sk = SIMD3(Self.skin.x, Self.skin.y, Self.skin.z * side)
            n.simdPosition = sk - pole * (0.62 * Self.radius * (1 - Self.bulge))
            n.simdScale = SIMD3(repeating: Self.radius)
            n.name = "fish.pleco.eye"
            parent.addChildNode(n)
            eyes.append(Eye(node: n, material: m, wait: self.rng.range(0.2, 1.5)))
        }
    }

    func reset() {
        rng = rng0
        for i in eyes.indices { eyes[i].yaw = 0; eyes[i].pitch = 0; eyes[i].tYaw = 0; eyes[i].tPitch = 0; eyes[i].wait = rng.range(0.2, 1.5) }
    }

    /// Step the eyes (visual only). `alert` 0...1 makes the jumps quicker.
    func update(dt: Float, alert: Float) {
        guard dt > 0 else { return }
        for i in eyes.indices {
            eyes[i].wait -= dt
            if eyes[i].wait <= 0 {
                eyes[i].tYaw = rng.range(-0.35, 0.35); eyes[i].tPitch = rng.range(-0.3, 0.3)
                eyes[i].wait = rng.range(0.6, 2.4) * (1 - 0.5 * alert)
            }
            let k = min(1, dt * 26)
            eyes[i].yaw += (eyes[i].tYaw - eyes[i].yaw) * k
            eyes[i].pitch += (eyes[i].tPitch - eyes[i].pitch) * k
            eyes[i].material.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(eyes[i].yaw, eyes[i].pitch, 0, 0))), forKey: "pe_turn")
        }
    }

    /// The dome turned about its centre (local: pole +Z, flattened to 0.62 in z).
    static let turn = """
    #pragma arguments
    float4 pe_turn;
    #pragma body
    float3 q = _geometry.position.xyz;
    float3 n = _geometry.normal;
    float cp = cos(pe_turn.y), sp = sin(pe_turn.y);
    q = float3(q.x, q.y * cp + q.z * sp, -q.y * sp + q.z * cp);
    n = float3(n.x, n.y * cp + n.z * sp, -n.y * sp + n.z * cp);
    float cy = cos(pe_turn.x), sy = sin(pe_turn.x);
    q = float3(q.x * cy + q.z * sy, q.y, -q.x * sy + q.z * cy);
    n = float3(n.x * cy + n.z * sy, n.y, -n.x * sy + n.z * cy);
    _geometry.position.xyz = q;
    _geometry.normal = n;
    """

    /// A unit dome cap, pole +Z, flattened to 0.62 in z; UV a disc with the pole at the centre (FishGeometry.eyes's mapping).
    static func cap(maxTheta: Float, seg: Int = 16, rings: Int = 6) -> SCNGeometry {
        var p = [SCNVector3](), n = [SCNVector3](), uv = [CGPoint](), idx = [UInt32]()
        for j in 0...rings {
            let th = Float(j) / Float(rings) * maxTheta
            for i in 0...seg {
                let ph = Float(i) / Float(seg) * 2 * .pi
                let d = SIMD3<Float>(sin(th) * cos(ph), sin(th) * sin(ph), cos(th))
                p.append(SCNVector3(d.x, d.y, d.z * 0.62))
                let nn = simd_normalize(SIMD3(d.x, d.y, d.z / 0.62))
                n.append(SCNVector3(nn.x, nn.y, nn.z))
                let rr = th / Float.pi
                uv.append(CGPoint(x: CGFloat(0.5 + 0.5 * rr * cos(ph)), y: CGFloat(0.5 + 0.5 * rr * sin(ph))))
            }
        }
        for j in 0..<rings {
            for i in 0..<seg {
                let a = UInt32(j * (seg + 1) + i), b = a + UInt32(seg + 1), c = b + 1, d = a + 1
                idx += [a, b, d, d, b, c]
            }
        }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: p), SCNGeometrySource(normals: n), SCNGeometrySource(textureCoordinates: uv)],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }
}
