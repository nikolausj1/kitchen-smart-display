import Foundation
import SceneKit
import Metal

/// A cheap post-process anti-aliasing pass (FXAA, a compact version of Lottes' 3.11 quality preset) as an
/// `SCNTechnique`, for the Apple TV preset, which renders without MSAA. The host view sets it:
/// `view.technique = AquariumFXAA.technique(device: view.device)` when `Quality.fxaa` is on. Compiled at runtime
/// (no .metal file, like the other shaders here).
public enum AquariumFXAA {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct FXIn { float4 position [[attribute(0)]]; };
    struct FXOut { float4 position [[position]]; float2 uv; };

    vertex FXOut aq_fxaa_vertex(FXIn in [[stage_in]]) {
        FXOut o;
        o.position = float4(in.position.xy, 0.0, 1.0);
        o.uv = float2((in.position.x + 1.0) * 0.5, 1.0 - (in.position.y + 1.0) * 0.5);
        return o;
    }

    static float aq_luma(float3 c) { return dot(c, float3(0.299, 0.587, 0.114)); }

    fragment half4 aq_fxaa_fragment(FXOut in [[stage_in]], texture2d<float, access::sample> colorSampler [[texture(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 px = 1.0 / float2(colorSampler.get_width(), colorSampler.get_height());
        float2 uv = in.uv;
        float3 rgbM = colorSampler.sample(s, uv).rgb;
        float lM = aq_luma(rgbM);
        float lN = aq_luma(colorSampler.sample(s, uv + float2(0, -px.y)).rgb);
        float lS = aq_luma(colorSampler.sample(s, uv + float2(0, px.y)).rgb);
        float lE = aq_luma(colorSampler.sample(s, uv + float2(px.x, 0)).rgb);
        float lW = aq_luma(colorSampler.sample(s, uv + float2(-px.x, 0)).rgb);
        float lMin = min(lM, min(min(lN, lS), min(lE, lW)));
        float lMax = max(lM, max(max(lN, lS), max(lE, lW)));
        float range = lMax - lMin;
        // flat areas and dark noise: leave alone
        if (range < max(0.0312, lMax * 0.125)) { return half4(half3(rgbM), 1.0); }
        float lNW = aq_luma(colorSampler.sample(s, uv + float2(-px.x, -px.y)).rgb);
        float lNE = aq_luma(colorSampler.sample(s, uv + float2(px.x, -px.y)).rgb);
        float lSW = aq_luma(colorSampler.sample(s, uv + float2(-px.x, px.y)).rgb);
        float lSE = aq_luma(colorSampler.sample(s, uv + float2(px.x, px.y)).rgb);
        // edge direction
        float edgeH = abs(lNW + lNE - 2.0 * lN) + 2.0 * abs(lW + lE - 2.0 * lM) + abs(lSW + lSE - 2.0 * lS);
        float edgeV = abs(lNW + lSW - 2.0 * lW) + 2.0 * abs(lN + lS - 2.0 * lM) + abs(lNE + lSE - 2.0 * lE);
        bool horiz = edgeH >= edgeV;
        float l1 = horiz ? lN : lW, l2 = horiz ? lS : lE;
        float g1 = abs(l1 - lM), g2 = abs(l2 - lM);
        float step = horiz ? px.y : px.x;
        float lLocal;
        if (g1 >= g2) { step = -step; lLocal = 0.5 * (l1 + lM); } else { lLocal = 0.5 * (l2 + lM); }
        float gScaled = 0.25 * max(g1, g2);
        float2 e = uv; if (horiz) e.y += step * 0.5; else e.x += step * 0.5;
        float2 off = horiz ? float2(px.x, 0) : float2(0, px.y);
        float2 u1 = e - off, u2 = e + off;
        float d1 = aq_luma(colorSampler.sample(s, u1).rgb) - lLocal, d2 = aq_luma(colorSampler.sample(s, u2).rgb) - lLocal;
        bool r1 = abs(d1) >= gScaled, r2 = abs(d2) >= gScaled;
        const float steps[8] = {1.0, 1.0, 1.0, 1.5, 2.0, 2.0, 4.0, 8.0};
        for (int i = 0; i < 8 && !(r1 && r2); i++) {
            if (!r1) { u1 -= off * steps[i]; d1 = aq_luma(colorSampler.sample(s, u1).rgb) - lLocal; r1 = abs(d1) >= gScaled; }
            if (!r2) { u2 += off * steps[i]; d2 = aq_luma(colorSampler.sample(s, u2).rgb) - lLocal; r2 = abs(d2) >= gScaled; }
        }
        float dist1 = horiz ? (uv.x - u1.x) : (uv.y - u1.y);
        float dist2 = horiz ? (u2.x - uv.x) : (u2.y - uv.y);
        bool near1 = dist1 < dist2;
        float dmin = min(dist1, dist2), len = dist1 + dist2;
        float pixOff = -dmin / len + 0.5;
        bool smaller = lM < lLocal;
        bool correct = ((near1 ? d1 : d2) < 0.0) != smaller;
        float fo = correct ? pixOff : 0.0;
        // sub-pixel blend
        float avg = (2.0 * (lN + lS + lE + lW) + lNW + lNE + lSW + lSE) / 12.0;
        float sub = saturate(abs(avg - lM) / range);
        float sub2 = (-2.0 * sub + 3.0) * sub * sub;
        fo = max(fo, sub2 * sub2 * 0.75);
        float2 fuv = uv; if (horiz) fuv.y += fo * step; else fuv.x += fo * step;
        return half4(half3(colorSampler.sample(s, fuv).rgb), 1.0);
    }
    """

    /// The technique, or nil if the Metal source does not compile.
    public static func technique(device: MTLDevice?) -> SCNTechnique? {
        guard let d = device ?? MTLCreateSystemDefaultDevice(), let lib = try? d.makeLibrary(source: source, options: nil) else {
            print("Aquarium: FXAA shaders did not compile"); return nil
        }
        let desc: [String: Any] = [
            "passes": ["aq_fxaa": [
                "draw": "DRAW_QUAD",
                "metalVertexShader": "aq_fxaa_vertex",
                "metalFragmentShader": "aq_fxaa_fragment",
                "inputs": ["colorSampler": "COLOR"],
                "outputs": ["color": "COLOR"],
            ] as [String: Any]],
            "sequence": ["aq_fxaa"],
        ]
        guard let t = SCNTechnique(dictionary: desc) else { return nil }
        t.library = lib
        return t
    }
}
