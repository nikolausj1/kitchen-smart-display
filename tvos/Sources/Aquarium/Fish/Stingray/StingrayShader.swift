import Foundation

// The motoro ray's disc (overnight, worker "heroes"). Everything that moves on the disc is done on the GPU from a
// handful of uniforms the component sets each frame; `AquariumStingray.discOffset` is the same function on the
// CPU (the ground check and the eyes use it), so what is drawn is what is kept off the gravel.
//
// - The swimming wave: a wave runs round each half of the margin from the snout to the tail (phase per side, so
//   one side can run faster, stop or reverse to turn), its amplitude growing toward the margin and fading at the
//   snout and at the tail's root.
// - The flick: the margin lifts all round at once (throwing sand over its edges when it settles).
// - The drape: a quadratic bend that lays the disc over the bed's own curve (the component fits it to the ground).
// - The dust: sand lying over the margin after a flick (top side only), fading when it lifts off.
enum StingrayShader {
    static let functions = """
    float hr_disp(float3 p, float R, float4 wave, float3 fl, float3 drape) {
        // wave = (phase left, phase right, amp left, amp right) in model cm; fl = (flick, flick phase, waves)
        float r = length(p.xz);
        float th = atan2(-p.z, p.x);
        float Rt = R * (1.0 + 0.035 * cos(2.0 * th) - 0.018 * cos(th) - 0.012 * cos(3.0 * th));
        float rn = r / Rt;
        float env = smoothstep(0.30, 1.0, rn); env *= env;
        float u = abs(th) / 3.14159265;
        float left = th >= 0.0 ? 1.0 : 0.0;
        float ph = mix(wave.y, wave.x, left);
        float a = mix(wave.w, wave.z, left);
        float ends = smoothstep(0.0, 0.14, u) * (1.0 - 0.85 * smoothstep(0.84, 1.0, u));
        float w = sin(u * fl.z * 6.2831853 - ph) * a * env * ends;
        float f = fl.x * env * env * (0.78 + 0.22 * sin(u * 11.0 + fl.y));
        float d = drape.x * p.x * p.x + drape.y * p.z * p.z + drape.z * p.x * p.z;
        return w + f + d;
    }
    """

    static let geometry = functions + """

    #pragma arguments
    float hr_R;
    float4 hr_wave;
    float3 hr_flick;
    float3 hr_drape;

    #pragma body
    float3 p = _geometry.position.xyz;
    float e = 0.3;
    float d0 = hr_disp(p, hr_R, hr_wave, hr_flick, hr_drape);
    float dx = hr_disp(p + float3(e, 0.0, 0.0), hr_R, hr_wave, hr_flick, hr_drape) - d0;
    float dz = hr_disp(p + float3(0.0, 0.0, e), hr_R, hr_wave, hr_flick, hr_drape) - d0;
    _geometry.position.y += d0;
    float3 n = _geometry.normal;
    _geometry.normal = normalize(n + float3(-dx / e, 0.0, -dz / e) * n.y);
    """

    /// Sand over the margin (top side of the atlas only: u < 0.5), speckled.
    static let surface = """
    #pragma arguments
    float hr_dust;

    #pragma body
    float2 uv = _surface.diffuseTexcoord;
    if (hr_dust > 0.001 && uv.x < 0.5) {
        float xr = (0.5 - uv.y) * 2.2;
        float zr = (uv.x - 0.25) * 4.4;
        float rn = length(float2(xr, zr));
        float2 g = floor(uv * 900.0);
        float hsh = fract(sin(dot(g, float2(12.9898, 78.233))) * 43758.5453);
        float hs2 = fract(sin(dot(floor(uv * 260.0), float2(39.346, 11.135))) * 24634.6345);
        float cover = hr_dust * smoothstep(0.62, 0.97, rn) * smoothstep(0.35, 0.9, hsh * 0.6 + hs2 * 0.6);
        float3 sand = float3(0.30, 0.27, 0.21) * (0.7 + 0.6 * hsh);
        _surface.diffuse.rgb = mix(_surface.diffuse.rgb, sand, clamp(cover, 0.0, 0.85));
        _surface.roughness = mix(_surface.roughness, 0.9, cover);
    }
    """
}
