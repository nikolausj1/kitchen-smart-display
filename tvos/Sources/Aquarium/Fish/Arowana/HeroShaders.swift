import Foundation

// Shader modifiers of the hero fish (overnight, worker "heroes"). The uniforms named `fs_sheen` and `fs_backlit`
// are picked up by the mood controller (`AquariumMoodController`), which scales them with the tank light, as it does
// for the other fish.
enum HeroShaders {
    /// The arowana's armour: big guanine-backed scales are broad mirrors. Besides the physically based reflection of
    /// the surround (metalness from the map), each plate brightens where its reflection points up at the lit water,
    /// so the highlight jumps from scale to scale as the body bends (every scale is tilted a little differently in
    /// the normal map), plus a faint thin-film tint at grazing angles. Dark, matte pigment (the back) is left alone.
    static let armourSurface = """
    #pragma arguments
    float fs_sheen;

    #pragma body
    float3 N = normalize(_surface.normal);
    float3 V = normalize(_surface.view);
    float3 up = normalize((scn_frame.viewTransform * float4(0.0, 1.0, 0.0, 0.0)).xyz);
    float3 R = reflect(-V, N);
    float m = _surface.metalness;
    float sky = clamp(dot(R, up) * 0.5 + 0.5, 0.0, 1.0);
    float lobe = pow(sky, 6.0) * 0.9 + 1.1 * pow(sky, 40.0);   // narrow: a scale flashes, then goes dark
    float ndv = clamp(dot(N, V), 0.0, 1.0);
    float3 c = _surface.diffuse.rgb;
    _surface.emission.rgb += c * m * fs_sheen * (0.02 + lobe) * (0.8 + 0.2 * (1.0 - ndv));
    float3 film = 0.5 + 0.5 * cos(6.2831 * (float3(0.0, 0.33, 0.67) + ndv * 1.5 + 0.12));
    _surface.emission.rgb += film * m * pow(1.0 - ndv, 3.0) * 0.05 * fs_sheen;
    """

    /// Fins: thin membranes lit from above glow with the light that comes through them; the rays a little more.
    static let finSurface = """
    #pragma arguments
    float fs_backlit;

    #pragma body
    float3 N = normalize(_surface.normal);
    float3 V = normalize(_surface.view);
    float3 Lup = normalize((scn_frame.viewTransform * float4(0.0, 1.0, 0.0, 0.0)).xyz);
    float nl = dot(N, Lup), nv = dot(N, V);
    float through = clamp(-nl * sign(nv), 0.0, 1.0) * smoothstep(0.05, 0.4, abs(nv)) * 0.7;
    float3 d = _surface.diffuse.rgb;
    _surface.emission.rgb += d * (0.02 + 0.3 * through) * fs_backlit;
    """
}
