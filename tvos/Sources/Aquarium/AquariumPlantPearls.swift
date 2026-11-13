import Foundation
import SceneKit
import simd

/// Pearling: under strong light a planted tank's leaves make oxygen faster than the water takes it up and
/// tiny bubbles (0.3 to 1 mm) grow on the leaves, let go and rise. Here a fixed set of pearls, each tied to
/// a leaf site (stem tops, upper ribbons), runs its own cycle entirely in the vertex shader: it swells on the
/// leaf for a few seconds, lets go, rises at a small bubble's terminal speed with a little wobble, drifts with
/// the shared filter flow, and is gone at the surface. One draw call, no CPU work per frame beyond the flow
/// uniforms. Drawn with the equipment's bubble fragment (ring, highlights, water medium), additive.
final class AquariumPlantPearls {
    let node = SCNNode()
    private(set) var material: SCNMaterial?
    private(set) var triangleCount = 0

    init?(sites: [SIMD3<Float>], count: Int, tank: AquariumTankSpec, flow: AquariumFilterFlow, medium: AquariumMedium, random: inout AquariumRandom) {
        guard !sites.isEmpty, count > 0 else { return nil }
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), uv = [SIMD2<Float>](), col = [SIMD4<Float>]()
        var p1 = [SIMD2<Float>](), p2 = [SIMD2<Float>](), idx = [UInt32]()
        for _ in 0..<count {
            let site = sites[Int(random.unit() * Float(sites.count)) % sites.count]
            let phase = random.unit()
            let period = random.range(7, 22)          // a site lets a pearl go every 7 to 22 s
            let radius = random.range(0.03, 0.07)     // 0.6 to 1.4 mm across
            let speed = random.range(4, 7) * (radius / 0.05)   // small bubbles rise slowly (cm/s)
            let fade = random.range(0.25, 0.5)   // dim: out of focus, an additive pearl blooms into a green "firefly"
            let b = UInt32(pos.count)
            for (cx, cy) in [(Float(0), Float(0)), (1, 0), (0, 1), (1, 1)] {
                pos.append(site)
                nrm.append(SIMD3(0, 0, 1))
                uv.append(SIMD2(cx, 1 - cy))
                col.append(SIMD4(fade, fade, fade, 1))
                p1.append(SIMD2(phase, period))
                p2.append(SIMD2(radius, speed))
            }
            idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2]
        }
        let g = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv),
                                      AQGeometry.colors(col), AQGeometry.source(p1), AQGeometry.source(p2)],
                            elements: [AQGeometry.element(idx)])
        triangleCount = count * 2
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = AquariumWater.white1x1()
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        medium.apply(to: m, fragment: AQShaders.bubbleFragment, extra: [.geometry: Self.geometry(tank: tank)])
        flow.setUniforms(on: m, time: 0)
        g.materials = [m]
        material = m
        node.geometry = g
        node.name = "plants.pearls"
        node.castsShadow = false
        node.renderingOrder = 12
        // every quad sits at its site at rest; the shader moves them anywhere up to the surface
        node.boundingBox = (min: SCNVector3(SIMD3<Float>(-75, -2, -58)), max: SCNVector3(SIMD3<Float>(75, 82, 2)))
    }

    static func geometry(tank: AquariumTankSpec) -> String {
        AquariumFilterFlow.metalSource(tank: tank) + "\n" + """

        #pragma arguments
        """ + "\n" + AquariumFilterFlow.metalArguments + "\n" + """

        #pragma body
        float2 corner = _geometry.texcoords[0] * 2.0 - 1.0;
        float2 pp = _geometry.texcoords[1];      // phase, period (s)
        float2 pr = _geometry.texcoords[2];      // radius (cm), rise speed (cm/s)
        float t = aq_flowD.w;
        float age = fract(t / pp.y + pp.x) * pp.y;
        float hold = 0.35 * pp.y;                // swelling on the leaf for about a third of the cycle
        float rise = max(0.0, age - hold);
        float rad = pr.x * (0.25 + 0.75 * smoothstep(0.0, hold, age));
        float3 P = _geometry.position.xyz;
        P.y += rise * pr.y;
        float3 F = aq_flow(P, aq_flowA, aq_flowB, aq_flowC, aq_flowD);
        P.xz += F.xz * min(rise, 6.0) * 0.7;
        P.x += sin(rise * 9.0 + pp.x * 40.0) * 0.06 * step(0.001, rise);
        P.z += cos(rise * 7.0 + pp.x * 23.0) * 0.04 * step(0.001, rise);
        // gone at the surface, and quietly faded in the last few cm under it
        float top = \(String(format: "%.3f", tank.waterline - 0.3));
        rad *= 1.0 - smoothstep(top - 3.0, top, P.y);
        rad = min(rad, 0.08);
        _geometry.position.xyz = P + float3(corner.x, corner.y, 0.0) * rad * 1.3;
        """
    }
}
