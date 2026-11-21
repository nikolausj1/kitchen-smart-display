import Foundation
import simd

// Round 4, third pass: individuals. Every fish of a school used to be a clone. Each fish now carries a small colour
// variation drawn from its own seed (hue, saturation, brightness, pattern contrast; males brighter than females where
// that is true), and its colours respond to its state: paler and washed out while frightened (after a landing, the net,
// a chase), back up as it settles, a little richer while it exerts itself. One float4 uniform (`fs_look`: hue shift in
// radians, saturation, brightness and contrast deltas; 0 is the fish as painted) read by the skin and fin surfaces; no
// extra textures. Size variation is the species' `lengthSpread` (wider for the community species, so a few juveniles).

enum FishLookShader {
    /// Adds the `fs_look` argument and the colour shift at the top of a surface modifier's body.
    static func inject(_ src: String) -> String {
        var s = src.replacingOccurrences(of: "#pragma arguments\n", with: "#pragma arguments\nfloat4 fs_look;\n")
        s = s.replacingOccurrences(of: "#pragma body\n", with: "#pragma body\n" + snippet)
        return s
    }

    static let snippet = """
    {
        float3 lk = _surface.diffuse.rgb;
        float lY = dot(lk, float3(0.299, 0.587, 0.114));
        float lI = dot(lk, float3(0.596, -0.274, -0.322));
        float lQ = dot(lk, float3(0.211, -0.523, 0.312));
        float lc = cos(fs_look.x), ls = sin(fs_look.x);
        float2 liq = float2(lI * lc - lQ * ls, lI * ls + lQ * lc) * max(0.0, 1.0 + fs_look.y);
        lY = max(0.0, lY * (1.0 + fs_look.z) + (lY - 0.3) * fs_look.w);
        lk = float3(lY + 0.956 * liq.x + 0.621 * liq.y, lY - 0.272 * liq.x - 0.647 * liq.y, lY - 1.106 * liq.x + 1.703 * liq.y);
        _surface.diffuse.rgb = clamp(lk, 0.0, 1.0);
    }

    """
}

/// One fish's own colouring (drawn once from its seed) and the state that moves it.
struct FishLook {
    var base = SIMD4<Float>(0, 0, 0, 0)
    var stress: Float = 0

    init(species: FishSpecies, rng: AquariumRandom) {
        var r = rng
        let hue = r.gauss() * 0.035
        var sat = r.gauss() * 0.08
        var val = r.gauss() * 0.06
        var con = r.gauss() * 0.08
        // sexual dimorphism: males brighter, females plainer (rams, barbs, gouramis, danios)
        if ["ram", "tigerbarb", "gourami", "zebradanio", "harlequin"].contains(species.id) {
            if r.unit() < 0.5 { sat += 0.18; con += 0.1 } else { sat -= 0.12; val += 0.03; con -= 0.06 }
        }
        // (silverdollar round 3: five of them read as clones: a wider spread of tone, and of saturation, which is what
        // moves the red of the anal fin)
        if species.id == "silverdollar" { val += r.gauss() * 0.07; sat += r.gauss() * 0.18 }
        // the odd washed-out or very dark individual
        if r.unit() < 0.08 { val += 0.12; sat -= 0.15 }
        if r.unit() < 0.06 { val -= 0.1; con += 0.12 }
        base = SIMD4(hue, max(-0.4, min(0.4, sat)), max(-0.25, min(0.25, val)), max(-0.3, min(0.3, con)))
    }

    /// Fright fades the colours fast (a couple of seconds) and they come back slowly (tens of seconds).
    mutating func step(_ h: Float, fright: Float) {
        let k = fright > stress ? min(1, h / 1.2) : min(1, h / 18)
        stress += (fright - stress) * k
    }

    /// The uniform: paler, greyer and flatter while frightened.
    func uniform(exert: Float) -> SIMD4<Float> {
        let s = min(1, stress)
        return base + SIMD4(0, -0.5 * s + 0.08 * exert, 0.16 * s, -0.35 * s + 0.06 * exert)
    }
}
