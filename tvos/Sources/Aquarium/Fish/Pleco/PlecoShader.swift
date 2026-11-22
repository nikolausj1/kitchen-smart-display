import Foundation
import SceneKit
import simd

// The pleco's geometry modifier (model space: nose +X, length 1, up +Y, right side +Z; s = 0.5 - x from the
// nose to the tail tip). One material, so every term works from the vertex position:
//
//   pl_a  wave phase, wave amplitude, CLING 0...1, rasp 0...1 (the oral disc's grip-and-scrape cycle)
//   pl_b  breath -1...1, fin scull -1...1, spine bend, time
//   pl_c  constants: belly plane y, disc centre x, disc centre z, disc radius
//   pl_d  constants: gill x, body half width, -, -
//
// Per vertex: (1) the body wave, rear two thirds, travelling tail-ward, and the spine bend; (2) the pectoral
// and pelvic fins scull while it swims; (3) the oral disc: the lips spread and close with the rasp, the inner
// disc (the tooth combs) lifts off the glass as it scrapes; (4) the gill openings and the throat pump with the
// breath; (5) CLING: every vertex below the belly plane is laid onto it (the fins and the lips lie flat on the
// glass and nothing pokes through it), the laid vertices' normals face the glass.

enum PlecoShader {
    /// Fishlook: the skin in the tank's light (FishSkinLight: the back lit and dappled by the caustics, the shade
    /// underneath), a damp sheen on the armour plates that follows the light, and the contact: where the body curves away
    /// toward the wood or glass it clings to (its silhouette), it darkens, so it sits on the surface rather than on top of it
    /// like a decal.
    static func surface(_ scene: AquariumScene) -> String {
        FishSkinLight.inject("""
        #pragma arguments
        float pl_contact;

        #pragma body
        float plNv = abs(dot(normalize(_surface.normal), normalize(_surface.view)));
        _surface.ambientOcclusion *= mix(1.0 - pl_contact, 1.0, smoothstep(0.05, 0.55, plNv));
        _surface.diffuse.rgb *= mix(1.0 - 0.5 * pl_contact, 1.0, smoothstep(0.05, 0.45, plNv));
        _surface.roughness = mix(_surface.roughness, 0.38, smoothstep(0.25, 0.7, plNv));
        """, caustics: FishSkinLight.causticsOn(scene))
    }
    static func bindSurface(_ m: SCNMaterial, scene: AquariumScene) {
        m.setValue(NSNumber(value: 0.7), forKey: "pl_contact")
        FishSkinLight.bind(m, scene: scene, caustics: FishSkinLight.causticsOn(scene), topShade: 0.35)
    }

    static let geometry: String = """
    #pragma arguments
    float4 pl_a;
    float4 pl_b;
    float4 pl_c;
    float4 pl_d;

    #pragma body
    float3 p = _geometry.position.xyz;
    float3 n = _geometry.normal;
    float s = 0.5 - p.x;
    float belly = pl_c.x;
    // (1) the travelling wave and the bend (sideways: model z)
    float rear = smoothstep(0.18, 1.0, s);
    float wave = pl_a.y * rear * rear * sin(7.0 * s - pl_a.x);
    float slope = pl_a.y * rear * rear * 7.0 * cos(7.0 * s - pl_a.x);
    p.z += wave + pl_b.z * s * s;
    n.x -= n.z * (slope + 2.0 * pl_b.z * s) * 0.7;
    // (2) fins: outside the body's half width behind the head, sculling up and down while swimming
    float fin = smoothstep(pl_d.y * 1.05, pl_d.y * 1.6, abs(p.z)) * step(0.05, s) * step(s, 0.75);
    // (motion 3: the fins also fan while it clings, a quarter as far: up off the surface, never through it)
    p.y += pl_b.y * 0.05 * (abs(p.z) - pl_d.y) * fin * (1.0 - 0.75 * pl_a.z);
    // (motion 3: clinging, the fans sweep fore and aft in the plane of the surface, so the fanning shows face-on on the glass and
    // from above on wood; the further from the body, the further they swing)
    p.x += pl_b.y * 0.35 * (abs(p.z) - pl_d.y) * fin * pl_a.z;
    // (3) the oral disc
    float2 dc = float2(pl_c.y, pl_c.z);
    float2 dxz = float2(p.x, p.z) - dc;
    float dd = length(dxz);
    float under = 1.0 - smoothstep(belly + 0.03, belly + 0.08, p.y);
    float wd = (1.0 - smoothstep(pl_c.w * 0.6, pl_c.w * 1.7, dd)) * under;
    float2 nxz = dc + dxz * (1.0 + 0.10 * (pl_a.w - 0.4) * wd);
    p.x = nxz.x; p.z = nxz.y;
    float inner = (1.0 - smoothstep(pl_c.w * 0.25, pl_c.w * 0.75, dd)) * under;
    // (4) breathing: the gill openings flare, the throat lifts and falls
    float gx = exp(-pow((p.x - pl_d.x) / 0.035, 2.0));
    float gside = smoothstep(pl_d.y * 0.55, pl_d.y * 1.0, abs(p.z)) * (1.0 - smoothstep(pl_d.y * 1.0, pl_d.y * 1.4, abs(p.z)));
    // (motion 3: the gill covers flare on the flanks, not only underneath, so the breathing shows from above and the side)
    p.z += sign(p.z) * 0.016 * (0.5 + 0.5 * pl_b.x) * gx * gside * mix(0.6, 1.0, under);
    float throat = exp(-pow((p.x - (pl_d.x + 0.05)) / 0.05, 2.0)) * (1.0 - smoothstep(0.0, pl_d.y * 0.7, abs(p.z)));
    // (5) cling: everything below the belly plane is laid onto it
    float below = smoothstep(0.0, 0.01, belly - p.y) * pl_a.z;
    p.y = mix(p.y, max(p.y, belly), pl_a.z);
    n = normalize(mix(n, float3(0.0, -1.0, 0.0), below));
    // after the clamp, so it shows against the glass: the comb scrapes (lifts a hair) and the throat pumps
    p.y += inner * 0.012 * pl_a.w * pl_a.z + throat * 0.006 * (0.5 + 0.5 * pl_b.x) * under;
    _geometry.position.xyz = p;
    _geometry.normal = normalize(n);
    """

    static func setConstants(on m: SCNMaterial, marks: AquariumPleco.Landmarks) {
        let dz = marks.disc.count > 1 ? marks.disc[1] : 0
        m.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(marks.belly, marks.disc.first ?? 0.42, dz, marks.discR))), forKey: "pl_c")
        m.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(marks.gillX, marks.halfWidth, 0, 0))), forKey: "pl_d")
    }

    static func set(on m: SCNMaterial, wavePhase: Float, waveAmp: Float, cling: Float, rasp: Float, breath: Float, scull: Float, bend: Float, time: Float) {
        m.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(wavePhase.truncatingRemainder(dividingBy: 2 * .pi * 64), waveAmp, cling, rasp))), forKey: "pl_a")
        m.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(breath, scull, bend, time))), forKey: "pl_b")
    }
}
