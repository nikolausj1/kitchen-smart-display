import Foundation

// Round 2 plant shaders (replace AQShaders.plantGeometry / plantSurface / plantFragment for the plant bed).
//
// Geometry: the shared-flow sway, now with a natural frequency per blade from its length (long ribbons swing
// slowly, short leaves flutter), a gust that travels with the current instead of every plant moving at
// once, and the pushers: up to `AquariumPlantPushers.slots` bodies (fish, sleeves) whose damped springs the
// CPU integrates; every flexible vertex near one is bent away from it and dragged along its motion.
//
// Surface: leaf detail without textures for the procedural species (ribbons, stem leaves, grass): parallel
// veins and a lighter midrib, colour mottling, a wet specular that varies over the leaf, pinholes and algae
// film on the leaves flagged as damaged (uv.x >= 2), and the alpha cut for the scanned leaves.
//
// Fragment: thin leaves transmit when lit from behind, thin edges more than the middle, the transmitted
// light warmer and more saturated than the reflected; then the water medium.
enum AQPlantShaders {
    /// Pusher slots per material. A TV preset can lower `AquariumScene.Quality.plantPushers`.
    static let maxSlots = 8

    static func geometry(tank: AquariumTankSpec, slots: Int) -> String {
        var pushArgs = ""
        var pushBody = ""
        for i in 0..<max(0, min(maxSlots, slots)) {
            pushArgs += "float4 aq_pu\(i);\nfloat4 aq_pv\(i);\n"
            pushBody += """
            if (aq_pu\(i).w > 0.0) {
                // round 4c (owner: "warping the visual"): a stem, a rosette or a tuft is measured as ONE object, at
                // the point of its own axis level with the body, so every vertex of it gets the same push and it
                // bends as a rod; only a long tape (axisM 0) is measured per vertex, since a ribbon does bend locally.
                // Each stem reacts to where the body was a moment ago (its own delay, 0.05 to 0.35 s, from the body's
                // velocity), so neighbours part one after another, and a stem next to a pushed one is knocked a
                // little later still (a weak second contact, wider and 0.25 s later).
                float R = aq_pu\(i).w;
                // the body's velocity, recovered from the drag spring (drag = 0.12 x velocity, eased and capped):
                // a third uniform per slot broke the 8-slot Mac material (too many shader arguments: magenta)
                float3 pv = aq_pv\(i).xyz * 8.0;
                float dly = (0.05 + 0.3 * fract(fb * 7.31)) * axisM;
                float3 B = aq_pu\(i).xyz - pv * dly;
                float3 Q = mix(Pw, float3(rootW.x, rootW.y + clamp(B.y - rootW.y, 0.0, Ltot), rootW.z), axisM);
                float3 d = Q - B;
                d.y *= 0.45;
                float dist = max(length(d), 0.001);
                // a stem is touched only when the body is about at it: two or three stems part, not the bush
                float fall = 1.0 - smoothstep(R * mix(0.45, 0.3, axisM), R * mix(2.0, 0.95, axisM), dist);
                float3 B2 = B - pv * 0.25;
                float3 d2 = float3(rootW.x, rootW.y + clamp(B2.y - rootW.y, 0.0, Ltot), rootW.z) - B2;
                d2.y = 0.0;
                float knock = 0.18 * axisM * (1.0 - smoothstep(R * 0.7, R * 1.3, length(d2)));
                fall = max(fall, knock);
                // part sideways and up/down more than in depth (what the viewer sees), a little downward bias;
                // a stem is pushed level, away from the body (never a zero vector: no undefined pixels)
                float3 dir = normalize(float3(d.x + 0.001, d.y * 0.8 * (1.0 - axisM), d.z * 0.55 + 0.0007) + float3(0.0, -0.08 * (1.0 - axisM), 0.0));
                // (the spring overshoots when it lets go: never more than a little past rest, never past held);
                // while the shared spring is between held and rest, each stem also rings at its own frequency
                float am = clamp(aq_pv\(i).w, -0.35, 1.05);
                float ring = axisM * clamp(am * (1.0 - am), 0.0, 0.25) * sin(aq_flowD.w * (7.0 + 6.0 * fb) + fb * 40.0) * 1.6;
                push += (dir * max(0.0, R * 1.3 - dist * 0.5) * (am + ring) + aq_pv\(i).xyz) * fall;
            }

            """
        }
        return AquariumFilterFlow.metalSource(tank: tank) + "\n" + """

        #pragma arguments
        """ + "\n" + AquariumFilterFlow.metalArguments + "\n" + """
        float aq_swayGain;
        float3 aq_offset;
        """ + "\n" + pushArgs + """

        #pragma body
        float2 sw = _geometry.texcoords[1];
        float2 rt = _geometry.texcoords[2];
        float2 am = _geometry.texcoords[3];
        float h = sw.x;
        float amp = am.x;
        if (amp > 0.0) {
            float3 P = _geometry.position.xyz;
            float3 root = float3(rt.x, am.y, rt.y);
            float3 Pw = P + aq_offset;
            float3 F = aq_flow(mix(root + aq_offset, Pw, 0.75), aq_flowA, aq_flowB, aq_flowC, aq_flowD);
            float fb = fract(sin(sw.y * 12.9898 + rt.x * 78.233) * 43758.5453);
            float stiff = 0.75 + 0.5 * fb;
            float sp = length(F);
            float L = max(length(P - root), 0.5);
            // natural frequency from the blade's whole length (estimated from this vertex's height along it)
            float Ltot = clamp(L / max(h, 0.08), 2.0, 120.0);
            float wn = clamp(sqrt(28.0 / Ltot), 0.55, 2.4);
            // a gust travels with the current: its phase advances along the flow, so neighbours lag
            float2 fd = F.xz / max(sp, 0.01);
            float t = aq_flowD.w - dot(root.xz, fd) * 0.035;
            float fl = 0.32 * sin(t * (1.1 + 0.7 * fb) * wn + sw.y * 6.2832 - h * 3.2 - rt.x * 0.15)
                     + 0.14 * sin(t * (2.6 + 1.1 * fb) * wn + sw.y * 3.1 - h * 6.0);
            float fz = 0.24 * sin(t * (0.83 + 0.5 * fb) * wn + sw.y * 4.7 - h * 2.4 + rt.y * 0.2);
            float gust = 0.8 + 0.35 * sin(t * 0.31 + root.x * 0.02) * sin(t * 0.13 + 1.7);
            float3 off = (F * 0.85 * stiff * gust + float3(fl, 0.0, fz) * (0.35 + 0.45 * sp)) * amp * h * h * aq_swayGain;
            off.y *= 0.35;
            if (amp > 2.0) {
                // Vallisneria tapes (round 4c): not a rigid swing. A wave runs up each tape and along the part that
                // trails under the surface (about 24 cm long, 8 cm/s, neighbours out of phase), and the tape rolls
                // slowly about its midrib (the edges move along the normal, opposite each other).
                float wk = smoothstep(0.12, 0.85, h);
                float wph = L * 0.26 - aq_flowD.w * 2.2 + sw.y * 6.2832;
                float2 side2 = float2(-fd.y, fd.x);
                // where the tape floats flat under the surface it undulates sideways only: no roll and no up and
                // down there (against the surface clamp those creased the floating part like folded paper)
                float floatK = smoothstep(\(String(format: "%.3f", tank.waterline - 5)), \(String(format: "%.3f", tank.waterline - 1.2)), P.y + aq_offset.y);
                off.xz += side2 * sin(wph) * 0.9 * wk;
                off.y += cos(wph) * 0.35 * wk * (1.0 - floatK);
                float uu = fract(_geometry.texcoords[0].x) - 0.5;
                off += _geometry.normal * (uu * 1.5 * sin(L * 0.12 - aq_flowD.w * 1.1 + sw.y * 9.0) * wk * (1.0 - floatK));
            }
            // bodies pushing through: bend away, drag along, spring back (springs integrated on the CPU)
            float3 push = float3(0.0);
            Pw = P + off + aq_offset;
            float3 rootW = root + aq_offset;
            float axisM = amp < 2.0 ? 1.0 : 0.0;
        """ + "\n" + pushBody + """
            // a stem pushed at mid height bends from near its base: everything above the root moves
            float flex = smoothstep(0.0, 0.3, h) * clamp(0.55 + amp * 0.35, 0.55, 1.25);
            // a stem bends as a cantilever from its root: the push is its tip's, the same for every leaf at a
            // height, scaled by the stem's own stiffness (neighbours move by different amounts)
            float stemK = 0.65 + 0.7 * fb;
            flex = mix(flex * (0.75 + 0.5 * fb), h * h * (3.0 - h) * 0.5 * stemK, axisM);
            // a leaf parts and swings back; it never folds flat or loops: the push is capped by how far up the
            // blade this vertex is (at most about a 30 degree lean of the part below it) and at 8 cm, whatever the
            // size of the fish (the 1.8x cast pushed ribbons into hoops and short stems flat)
            float pl = length(push);
            float capL = mix(min(8.0, 0.55 * L), min(8.0, 0.45 * Ltot), axisM);
            push *= min(1.0, capL / max(pl, 0.001));
            off += push * flex;
            // leaves flutter on a stem that is being pushed, each stem at its own rate
            float plc = min(pl, 3.0);
            off.xz += float2(sin(aq_flowD.w * 6.5 + fb * 31.0 + h * 5.0), cos(aq_flowD.w * 5.7 + fb * 19.0 + h * 4.0)) * plc * 0.07 * h * axisM;
            P += off;
            P.y -= dot(off.xz, off.xz) / (2.0 * L) * h;
            float3 lim = P + aq_offset;
            lim.y = min(lim.y, \(String(format: "%.3f", tank.waterline - 0.4)));
            lim.y = max(lim.y, root.y + aq_offset.y - 0.5);
            lim.x = clamp(lim.x, -71.6, 71.6);
            lim.z = clamp(lim.z, -54.6, -0.4);
            _geometry.position.xyz = lim - aq_offset;
        }
        """
    }

    /// aq_alphaCut > 0: cut-out scanned leaf. aq_detail > 0: procedural leaf detail on the untextured species.
    /// Two variants: with discard (scanned leaves, damaged ribbons with pinholes) and without, because a
    /// discard anywhere in a material switches off early depth rejection for all of it (the dense ribbons and
    /// carpet cost several ms more with it).
    static let surface = surfaceSource(discard: true)
    static let surfaceNoDiscard = surfaceSource(discard: false)

    static func surfaceSource(discard: Bool) -> String {
        let cut = discard ? "if (aq_alphaCut > 0.0 && _surface.diffuse.a < aq_alphaCut) { discard_fragment(); }" : ""
        let hole = discard ? "if (r1 > 0.72 && hole < 0.12 + 0.1 * fract(r1 * 13.0)) { discard_fragment(); }" : ""
        return """
    #pragma arguments
    float aq_alphaCut;
    float aq_detail;

    #pragma body
    \(cut)
    if (aq_detail > 0.0) {
        float2 uv = _surface.diffuseTexcoord;
        float damaged = step(1.5, uv.x);
        float u = fract(uv.x);
        float v = uv.y;
        float hsh = fract(sin(dot(floor(float2(u * 3.0, v * 0.5)), float2(12.9898, 78.233))) * 43758.5453);
        float veins = 0.5 + 0.5 * cos(u * 6.2832 * 7.0);
        float mid = 1.0 - smoothstep(0.0, 0.07, abs(u - 0.5));
        float xv = 0.5 + 0.5 * cos(v * 6.2832 * 9.0 + u * 2.0);
        float shade = 0.90 + 0.07 * veins + 0.03 * xv;
        float m1 = sin(v * 3.1 + u * 1.7 + hsh * 6.0) * sin(v * 1.3 + 2.0);
        float3 c = _surface.diffuse.rgb * shade * (1.0 + 0.10 * m1);
        c = mix(c, c * float3(1.18, 1.16, 0.92) + 0.01, mid * 0.6 * aq_detail);
        if (aq_detail > 0.9) {
            // Vallisneria (round 4c): darker and algae-dusted low down, clean and bright toward the top, blotchy
            // along the length; the midrib and the parallel veins lighter and a little glossier
            float lowK = 1.0 - smoothstep(0.6, 6.0, v);
            float blot = 0.5 + 0.5 * sin(v * 2.3 + hsh * 6.0) * sin(v * 0.9 + u * 3.0 + 1.3);
            c = mix(c, c * float3(0.78, 0.74, 0.55), lowK * (0.35 + 0.35 * blot));
            c *= 0.92 + 0.16 * blot * (1.0 - lowK);
            c = mix(c, c * float3(1.1, 1.12, 0.96), (1.0 - smoothstep(0.0, 0.05, abs(u - 0.5))) * 0.5);
            // vein bump (round 4c): the midrib a raised ridge and seven faint parallel veins tilt the normal across
            // the tape, so they catch the light as the tape rolls. The across direction comes from the screen
            // derivatives of u; every normalize has a floor, and the bump fades out where the veins get finer
            // than a pixel (no crawling on the TV).
            float fw = fwidth(u);
            float vis = 1.0 - smoothstep(0.03, 0.09, fw);
            float du = u - 0.5;
            float slope = -sign(du) * (1.0 - smoothstep(0.02, 0.07, abs(du))) * 0.45 - sin(u * 6.2832 * 7.0) * 0.12;
            float3 T = dfdx(_surface.position) * dfdx(u) + dfdy(_surface.position) * dfdy(u);
            T = T / max(length(T), 1e-6);
            _surface.normal = normalize(_surface.normal + T * slope * vis + float3(0.0, 0.0, 1e-5));
        }
        if (aq_detail < 0.8) {
            // stem leaves (aq_detail 0.6): pinnate, not parallel. Side veins leave the midrib at an angle toward
            // the tip, sunk a little darker between lighter blade, the blade darker toward its margin
            float du = abs(u - 0.5) * 2.0;
            float lat = abs(fract(v * 4.5 - du * 1.1) - 0.5);
            float vein = (1.0 - smoothstep(0.0, 0.07, lat)) * smoothstep(0.08, 0.2, du) * (1.0 - smoothstep(0.75, 0.95, du));
            c = mix(c, c * float3(1.12, 1.15, 0.95), vein * 0.5);
            c *= 1.0 - 0.22 * smoothstep(0.55, 1.0, du);
            // a leaf with thickness (round 4d): a paler crease along the midrib that tilts the normal across the
            // blade (guarded normalize), so a leaf catches light on one half and not the other, never a flat card
            float3 Tx = dfdx(_surface.position) * dfdx(u) + dfdy(_surface.position) * dfdy(u);
            Tx = Tx / max(length(Tx), 1e-6);
            float crease = (1.0 - smoothstep(0.0, 0.5, du)) * sign(u - 0.5) * 0.35 * (1.0 - smoothstep(0.03, 0.09, fwidth(u)));
            _surface.normal = normalize(_surface.normal + Tx * crease + float3(0.0, 0.0, 1e-5));
            c = mix(c, c * float3(1.12, 1.14, 0.96), (1.0 - smoothstep(0.0, 0.08, du)) * 0.4);
        }
        if (damaged > 0.5) {
            float2 q = float2(u * 6.0, v * 2.2);
            float2 qi = floor(q);
            float r1 = fract(sin(dot(qi, float2(127.1, 311.7))) * 43758.5453);
            float2 qc = qi + float2(fract(r1 * 7.13), fract(r1 * 3.71));
            float hole = length(q - qc);
            \(hole)
            float blot = smoothstep(0.65, 0.2, length(fract(float2(u * 2.0, v * 0.45)) - 0.5) + 0.25 * sin(v * 2.0 + u * 9.0));
            c = mix(c, float3(0.20, 0.17, 0.07), blot * 0.55);
            c = mix(c, c * 0.45, step(hole, 0.16) * step(0.72, r1));
        }
        _surface.diffuse.rgb = c;
        _surface.roughness = clamp(_surface.roughness * (0.85 + 0.3 * veins) + damaged * 0.2, 0.18, 1.0);
    }
    """
    }

    /// Thin-leaf lighting (round 4c): Lambert, but the key light's caustic hot spots are compressed before they
    /// light a thin leaf (aq_causticCap, in the light's intensity units; the key is about 1.5 times a caustic gain
    /// of mean 1), so stem leaves in a hot spot stay green instead of washing to cream. A division by a value of
    /// at least 1, so it can never make an infinite or undefined pixel.
    static let lighting = """
    #pragma arguments
    float aq_causticCap;

    #pragma body
    float3 aqI = _light.intensity.rgb;
    float aqM = max(aqI.r, max(aqI.g, aqI.b));
    aqI = aqI / (1.0 + max(0.0, aqM - aq_causticCap) * 0.9);
    _lightingContribution.diffuse += aqI * max(0.0, dot(_surface.normal, _light.direction));
    """

    static let fragment = AQShaders.mediumFunctions + "\n" + """

    #pragma arguments
    """ + "\n" + AQShaders.mediumArguments + "\n" + """
    float3 aq_trans;
    float3 aq_grade;

    #pragma body
    """ + "\n" + AQShaders.worldPos + "\n" + """
    float3 vn = _surface.normal;
    float3 vv = normalize(-_surface.position);
    float backSide = 0.0;
    if (dot(vn, vv) < 0.0) { vn = -vn; backSide = 1.0; }
    float3 wn = normalize((scn_frame.inverseViewTransform * float4(vn, 0.0)).xyz);
    float3 alb = _surface.diffuse.rgb;
    float tr = aq_trans.x * max(0.0, -wn.y) + aq_trans.y * max(0.0, wn.z) + aq_trans.z;
    // grazing views look through more leaf: a little more glow at the silhouette
    tr *= 1.0 + 0.6 * pow(1.0 - abs(dot(vn, vv)), 2.0);
    // light comes from above: the higher a thin leaf, the more light pours through it (round 4b: the upper
    // ribbons glow, the brightest and most saturated green in the tank)
    float depthK = 0.35 + 0.95 * smoothstep(5.0, aq_waterY, aq_wp.y);
    float3 sat = alb * normalize(alb + 0.001);
    float3 transCol = mix(mix(alb * 1.5, sat, 0.6), sat * float3(1.15, 1.1, 0.65), 0.15);   // less lime (round 4c)
    _output.color.rgb *= 1.0 - 0.22 * backSide;   // the underside of a leaf is darker
    // seen edge-on a leaf shows its thickness, which is darker than its face (round 4d)
    _output.color.rgb *= 1.0 - 0.3 * pow(1.0 - abs(dot(vn, vv)), 4.0);
    _output.color.rgb += transCol * 1.9 * tr * depthK;
    // round 4 grade: real plants under a tank light read less saturated and more olive than the albedo
    // suggests; the side turned from the light is darker and bluer (lit only by the water around it), and
    // low in the tank, under the canopy, everything is darker
    float3 oc = _output.color.rgb;
    float olum = dot(oc, float3(0.30, 0.59, 0.11));
    oc = mix(float3(olum), oc, aq_grade.x);
    float away = smoothstep(0.15, -0.65, wn.y);
    oc = mix(oc, oc * float3(0.70, 0.84, 1.0) * 0.82, away * aq_grade.y);
    oc *= mix(1.0, 0.68 + 0.32 * smoothstep(1.0, aq_waterY * 0.72, aq_wp.y), aq_grade.z);
    _output.color.rgb = oc;
    _output.color.rgb = aq_medium(_output.color.rgb, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 0.0);
    """
}
