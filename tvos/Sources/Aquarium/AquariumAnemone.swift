import Foundation
import SceneKit
import simd

/// The anemones (round 3 rebuild, judged against reef-tank photographs in `art-src/aquarium/reference/anemone/`).
///
/// Fully procedural, one geometry and one material each (one draw call). What the reference showed and the
/// build does:
/// - Dense crowding: 180 to 230 tentacles for a 20 cm crown (TV density fewer), roots over the whole disc, outer
///   ones arching over the rim so the disc edge and the gaps between tentacles are hidden, darker toward the roots.
/// - No two tentacles alike: length, thickness, lean, curve, how inflated; bubble tips have a round bulb (a true
///   sphere profile) under a small nipple tip of another colour, and some tentacles in every bubble tip are
///   stringy and bulbless; magnificent anemones have long blunt fingers, sebae tapering points.
/// - Smooth round tubes with analytic normals from the radius profile (8 or 10 sides, 12 to 17 rings), hemisphere
///   caps; a knobbly column wedged in the rock under a disc with radial lines and a lipped mouth.
/// - Tissue (`AQAnemoneShaders`): faint stripes along each tentacle and white flecks, translucency (backlit
///   transmission tinted by the tissue, a fresnel rim, glow at thin tips), a wet sheen from the clear coat.
/// - Motion in the vertex shader from the local flow (`aq_flowL`): the whole crown leans downstream and waves run
///   through it along the flow, each tentacle lagging from root to tip with a phase of its own and a curling tip;
///   a body close by (`aq_push`) bends them away.
/// - Closing: every tentacle has its own threshold, so they go in unevenly, shortening, deflating and folding over
///   the disc while the column swells into a knobbly ball; reopening runs from the highest thresholds down, a
///   few tentacles first, over 10 to 20 s (`AquariumReef.step`).
///
/// Vertex attributes (read by `AQReefShaders.geometry` kind 0 and `AQAnemoneShaders.surface`):
/// uv0 = (tentacle id + around, h) on tentacles (id from 1), (around, -r) on the disc, (around, -2 - f) on the
/// column; texcoord1 = (h, local radius cm); texcoord2 = root x, z; texcoord3 = (length cm, root y), length 0 on
/// the column and disc, where texcoord3.y is the height fraction on the column (1 at the disc).
extension AquariumReef {
    enum AnemoneForm { case bubble, finger, taper }

    struct AnemoneLook {
        var stalk: SIMD3<Float>, body: SIMD3<Float>, band: SIMD3<Float>, tip: SIMD3<Float>
        var disc: SIMD3<Float>, mouth: SIMD3<Float>, column: SIMD3<Float>
        var form: AnemoneForm
        /// tentacles for a 20 cm crown (scaled with the disc area)
        var count: Float
        var length: ClosedRange<Float>
        var radius: Float
        /// bubble tips: share of tentacles with a bulb (the rest stringy)
        var bulbs: Float = 1
        var glow: Float
        var trans: SIMD3<Float>
        /// Round 4c corals built on the same body: the disc's height on its column (x D; a toadstool's stalk), the
        /// disc's radius (x D), and a pulse period in seconds (xenia open and close; 0 none).
        var stalkH: Float = 0.05
        var discR: Float = 0.30
        var pulse: Float = 0
        /// Round 4e: how high the disc domes (x D; a toadstool's cap is a real dome).
        var dome: Float = 0.03

        static func named(_ n: String) -> AnemoneLook {
            switch n {
            case "bta_green":
                // olive tan with pink nipples (reference 01, 04)
                return AnemoneLook(stalk: SIMD3(0.055, 0.045, 0.015), body: SIMD3(0.15, 0.13, 0.045), band: SIMD3(0.26, 0.25, 0.15),
                                   tip: SIMD3(0.85, 0.32, 0.12), disc: SIMD3(0.14, 0.12, 0.05), mouth: SIMD3(0.40, 0.16, 0.20),
                                   column: SIMD3(0.26, 0.20, 0.10), form: .bubble, count: 190, length: 0.15...0.24, radius: 0.017,
                                   bulbs: 0.88, glow: 0.22, trans: SIMD3(0.28, 0.2, 0.08))
            case "magnifica":
                // long blunt fingers, yellow green with pale tips, the magenta column showing under the rim (07, 08)
                return AnemoneLook(stalk: SIMD3(0.20, 0.18, 0.07), body: SIMD3(0.42, 0.46, 0.14), band: SIMD3(0.60, 0.62, 0.28),
                                   tip: SIMD3(0.72, 0.80, 0.42), disc: SIMD3(0.24, 0.24, 0.08), mouth: SIMD3(0.50, 0.14, 0.22),
                                   column: SIMD3(0.22, 0.03, 0.12), form: .finger, count: 340, length: 0.17...0.26, radius: 0.0125,
                                   glow: 0.38, trans: SIMD3(0.50, 0.36, 0.14))
            case "sebae":
                // Heteractis crispa: cream translucent tapering tentacles with violet tips, orange column (10)
                return AnemoneLook(stalk: SIMD3(0.55, 0.36, 0.20), body: SIMD3(0.80, 0.64, 0.46), band: SIMD3(0.84, 0.74, 0.66),
                                   tip: SIMD3(0.50, 0.28, 0.66), disc: SIMD3(0.40, 0.30, 0.22), mouth: SIMD3(0.55, 0.20, 0.10),
                                   column: SIMD3(0.75, 0.30, 0.07), form: .taper, count: 160, length: 0.26...0.36, radius: 0.024,
                                   glow: 0.36, trans: SIMD3(0.70, 0.50, 0.20))
            case "bta_cream":
                // round 4c: a cream bubble tip with purple tips
                return AnemoneLook(stalk: SIMD3(0.40, 0.32, 0.22), body: SIMD3(0.82, 0.74, 0.60), band: SIMD3(0.88, 0.82, 0.72),
                                   tip: SIMD3(0.55, 0.22, 0.62), disc: SIMD3(0.36, 0.28, 0.20), mouth: SIMD3(0.42, 0.18, 0.30),
                                   column: SIMD3(0.40, 0.28, 0.18), form: .bubble, count: 190, length: 0.15...0.24, radius: 0.017,
                                   bulbs: 0.85, glow: 0.4, trans: SIMD3(0.65, 0.5, 0.25))
            case "bta_orange":
                // round 4e: an orange bubble tip with pale tips (a sunburst)
                return AnemoneLook(stalk: SIMD3(0.50, 0.18, 0.04), body: SIMD3(0.95, 0.42, 0.08), band: SIMD3(0.98, 0.62, 0.22),
                                   tip: SIMD3(1.0, 0.92, 0.70), disc: SIMD3(0.42, 0.14, 0.04), mouth: SIMD3(0.30, 0.08, 0.04),
                                   column: SIMD3(0.50, 0.20, 0.06), form: .bubble, count: 190, length: 0.15...0.24, radius: 0.017,
                                   bulbs: 0.9, glow: 0.6, trans: SIMD3(0.75, 0.4, 0.12))
            case "bta_purple":
                // round 4e: a green bubble tip with purple bulbs (a "rainbow" colour morph)
                return AnemoneLook(stalk: SIMD3(0.10, 0.22, 0.08), body: SIMD3(0.48, 0.20, 0.62), band: SIMD3(0.62, 0.40, 0.75),
                                   tip: SIMD3(0.40, 0.90, 0.45), disc: SIMD3(0.12, 0.25, 0.10), mouth: SIMD3(0.45, 0.15, 0.30),
                                   column: SIMD3(0.20, 0.30, 0.12), form: .bubble, count: 190, length: 0.15...0.24, radius: 0.017,
                                   bulbs: 0.88, glow: 0.65, trans: SIMD3(0.5, 0.35, 0.6))
            case "host_giant":
                // overnight (reef): the giant host anemone (Heteractis magnifica, the Finding Nemo anemone): hundreds of
                // long lavender fingers with swollen fluorescent green tips over a vivid magenta column
                return AnemoneLook(stalk: SIMD3(0.20, 0.04, 0.26), body: SIMD3(0.46, 0.14, 0.62), band: SIMD3(0.62, 0.30, 0.74),
                                   tip: SIMD3(0.60, 0.92, 0.45), disc: SIMD3(0.34, 0.14, 0.34), mouth: SIMD3(0.60, 0.20, 0.32),
                                   column: SIMD3(0.62, 0.04, 0.28), form: .finger, count: 104, length: 0.17...0.27, radius: 0.0102,
                                   glow: 0.32, trans: SIMD3(0.5, 0.3, 0.5), discR: 0.21, dome: 0.03)
            case "torch":
                // overnight (reef): torch coral (Euphyllia glabrescens): a cluster of long flowing tentacles, each with a
                // round fluorescent green tip, on a short brown skeleton
                return AnemoneLook(stalk: SIMD3(0.20, 0.16, 0.08), body: SIMD3(0.40, 0.34, 0.18), band: SIMD3(0.52, 0.48, 0.26),
                                   tip: SIMD3(0.55, 1.0, 0.45), disc: SIMD3(0.18, 0.14, 0.07), mouth: SIMD3(0.18, 0.14, 0.07),
                                   column: SIMD3(0.32, 0.26, 0.18), form: .finger, count: 150, length: 0.30...0.42, radius: 0.016,
                                   glow: 0.55, trans: SIMD3(0.45, 0.5, 0.2), stalkH: 0.04, discR: 0.26)
            case "toadstool":
                // round 4c: a toadstool leather coral (Sarcophyton): a smooth cream stalk flaring into a wide cap
                // carpeted with short tan polyps
                return AnemoneLook(stalk: SIMD3(0.55, 0.50, 0.36), body: SIMD3(0.62, 0.56, 0.36), band: SIMD3(0.72, 0.68, 0.48),
                                   tip: SIMD3(0.82, 0.80, 0.62), disc: SIMD3(0.70, 0.64, 0.46), mouth: SIMD3(0.70, 0.64, 0.46),
                                   column: SIMD3(0.80, 0.74, 0.56), form: .finger, count: 900, length: 0.035...0.06, radius: 0.0045,
                                   glow: 0.55, trans: SIMD3(0.5, 0.42, 0.2), stalkH: 0.36, discR: 0.46, dome: 0.14)
            case "xenia":
                // round 4c: pulsing xenia: pale lilac stalks with feathery polyps that open and close out of phase
                return AnemoneLook(stalk: SIMD3(0.62, 0.55, 0.62), body: SIMD3(0.80, 0.74, 0.84), band: SIMD3(0.90, 0.86, 0.92),
                                   tip: SIMD3(0.96, 0.94, 0.98), disc: SIMD3(0.70, 0.64, 0.74), mouth: SIMD3(0.70, 0.64, 0.74),
                                   column: SIMD3(0.74, 0.68, 0.78), form: .taper, count: 110, length: 0.22...0.34, radius: 0.016,
                                   glow: 0.6, trans: SIMD3(0.7, 0.6, 0.7), stalkH: 0.35, discR: 0.22, pulse: 1.7)
            case "gsp":
                // round 4c: green star polyps: a purple mat with a lawn of tiny fluorescent green polyps
                return AnemoneLook(stalk: SIMD3(0.20, 0.06, 0.18), body: SIMD3(0.30, 0.62, 0.20), band: SIMD3(0.45, 0.78, 0.30),
                                   tip: SIMD3(0.70, 0.95, 0.50), disc: SIMD3(0.26, 0.07, 0.22), mouth: SIMD3(0.26, 0.07, 0.22),
                                   column: SIMD3(0.24, 0.06, 0.20), form: .taper, count: 700, length: 0.05...0.08, radius: 0.004,
                                   glow: 0.85, trans: SIMD3(0.4, 0.6, 0.2), stalkH: 0.01, discR: 0.46)
            case "mushroom":
                // round 4c: a mushroom coral (Discosoma): a flat fluorescent disc, orange or red with a pale rim, few bumps
                // critters2 (2026-11-21): an outside reviewer read the old one (12 cm, a strongly folded thin rim, glow 0.8
                // so it was lit flat, white-hot bumps) as "a flat orange paper cut-out with white dots". A real Discosoma
                // is 4 to 8 cm, a fleshy dome with the rim rolled down, small bumps the colour of the disc, shaded like
                // flesh. Smaller (AquariumReef: D 5.5 to 7.5), domed, rim curled under, little glow, bumps in body colour.
                return AnemoneLook(stalk: SIMD3(0.30, 0.08, 0.05), body: SIMD3(0.62, 0.20, 0.08), band: SIMD3(0.70, 0.28, 0.12),
                                   tip: SIMD3(0.66, 0.22, 0.09), disc: SIMD3(0.66, 0.20, 0.08), mouth: SIMD3(0.36, 0.07, 0.05),
                                   column: SIMD3(0.40, 0.11, 0.06), form: .finger, count: 50, length: 0.012...0.022, radius: 0.015,
                                   glow: 0.1, trans: SIMD3(0.12, 0.06, 0.02), stalkH: 0.03, discR: 0.48, dome: 0.17)   // (low trans: the tissue glow lit it flat)
            default:
                // rose bubble tip: red rose, paler bulbs, a pale band under a whitish tip (02, 03, 05)
                return AnemoneLook(stalk: SIMD3(0.40, 0.12, 0.14), body: SIMD3(0.78, 0.38, 0.42), band: SIMD3(0.86, 0.58, 0.60),
                                   tip: SIMD3(0.97, 0.88, 0.88), disc: SIMD3(0.30, 0.07, 0.06), mouth: SIMD3(0.20, 0.05, 0.05),
                                   column: SIMD3(0.38, 0.11, 0.09), form: .bubble, count: 190, length: 0.15...0.24, radius: 0.017,
                                   bulbs: 0.88, glow: 0.45, trans: SIMD3(0.60, 0.42, 0.16))
            }
        }
    }

    /// A showpiece anemone, about `D` cm across the open crown, its foot `sink` cm into the seat.
    /// `dense`: extra tentacles in a second geometry (the top quality tier: hidden from tier 2 up and kept out of the
    /// mirror passes). Tentacles are bent at build so the resting crown clears the rock, the glass and the surface.
    @discardableResult
    func addAnemone(seat p: SIMD3<Float>, up: SIMD3<Float>, diameter D: Float, sink: Float, species: String, medium: AquariumMedium,
                    dense: Int = 0) -> Creature {
        var m = AQMesh(); m.withSway = true
        var md = AQMesh(); md.withSway = true
        let st = AnemoneLook.named(species)
        let isHost = species == "host_giant"
        let orient = frame(up, spin: rng.range(0, 6.28))
        let nodePos = p - up * (min(st.stalkH * D, 0.05 * D) + sink)
        let invOrient = orient.inverse
        // world-space keep-out at a point: a push (local frame) away from rock, glass and the surface, or zero
        let wl = tank.waterline
        func keepOut(_ lp: SIMD3<Float>, _ margin: Float) -> SIMD3<Float> {
            let w = nodePos + orient.act(lp)
            var push = SIMD3<Float>.zero
            if w.z < -tank.depth + margin { push.z += (-tank.depth + margin - w.z) }
            if w.x > tank.width / 2 - margin { push.x -= (w.x - tank.width / 2 + margin) }
            if w.x < -tank.width / 2 + margin { push.x += (-tank.width / 2 + margin - w.x) }
            if w.y > wl - 4 { push.y -= (w.y - wl + 4) }
            if let sc = scape {
                let d = sc.exactDistance(to: w)
                if d < margin { push += sc.normal(at: w) * (margin - d) }
            }
            return simd_length_squared(push) > 0 ? invOrient.act(push) : .zero
        }
        // tentacles reach for the light: world up in the animal's frame (a disc on a steep face still opens upward)
        let lift = orient.inverse.act(SIMD3<Float>(0, 1, 0))
        let rich = density >= 0.9
        // anemones proper (not the stalked corals) show almost no column: a wide soft oral disc whose rim lies on
        // the rock, the foot a squat cone tucked under it into the crevice (anemones pass, owner: "cupcakes")
        let anemoneBody = st.stalkH <= 0.06 && !["gsp", "mushroom"].contains(species)
        let discY: Float = st.stalkH * D, Rd: Float = st.discR * D * (anemoneBody && st.form == .bubble ? 1.15 : 1)
        let seed = UInt32(truncatingIfNeeded: rng.next())
        // the disc margin undulates (strongly on the magnificent: its crown folds like a skirt); r: 0 centre, 1 rim
        let mushroom = species == "mushroom"
        let foldAmp: Float = (mushroom ? 0.03 : (st.form == .finger ? 0.11 : 0.025)) * D
        // (critters2: a mushroom's rim rolls down over its edge, so the disc reads as a fleshy cap, not a sheet)
        func fold(_ a: Float, _ r: Float) -> Float {
            foldAmp * sin(a * 3 + Float(seed % 11)) * r * r - (mushroom ? 0.11 * D * pow(r, 5) : 0)
        }

        // the column: a knobbly flared cylinder from well inside the rock up to the disc
        do {
            let segs = rich ? 22 : 16, rings = 6
            let footY = isHost ? -0.06 * D : (anemoneBody ? -0.09 * D : -0.2 * D)   // (the host's foot stays inside its shelf)
            var rows = [UInt32]()
            for j in 0...rings {
                let f = Float(j) / Float(rings)
                let y = footY + (discY + 0.2 - footY) * f
                // (critters2: a mushroom coral sits low on a short, broad foot: on the thin column it read as an umbrella)
                let r0c: Float = isHost ? 0.11 * D : (mushroom ? 0.34 * D : 0.15 * D)
                let rad = anemoneBody && !isHost ? Rd * (0.42 + 0.55 * pow(f, 0.7))
                    : r0c + (Rd * (mushroom ? 0.9 : 1) - r0c) * pow(f, mushroom ? 1.2 : 2.5)
                rows.append(UInt32(m.vertexCount))
                for i in 0...segs {
                    let a = Float(i) / Float(segs) * 2 * .pi
                    let n3 = AQNoise3.value(SIMD3(cos(a) * 2.2, f * 3.1, sin(a) * 2.2), seed: seed)
                    let wob = 1 + 0.12 * (n3 - 0.5) * 2 * (1 - 0.6 * f)
                    // (an anemone's foot is in the shade of its own crown: dark, it reads as shadow, never as a pot)
                    let c = (anemoneBody && !isHost ? st.stalk * 0.3 : st.column * (0.35 + 0.45 * f)) * (0.85 + 0.3 * n3)
                    m.add(SIMD3(cos(a) * rad * wob, y + min(0, fold(a, 1)) * pow(f, 3), sin(a) * rad * wob), simd_normalize(SIMD3(cos(a), 0.35 + 0.6 * f, sin(a))),
                          SIMD2(Float(i) / Float(segs) * 0.999, -2 - f), SIMD4(c, 1), h: 0, phase: 0, root: SIMD3(0, f, 0), amp: 0)
                }
            }
            for j in 0..<rings { for i in 0..<segs { let a = rows[j] + UInt32(i), b = rows[j + 1] + UInt32(i); m.quad(a, a + 1, b, b + 1) } }
        }
        // the oral disc: a low dome, radial lines (surface shader), darker to a raised, lipped mouth
        do {
            let nr = rich ? 7 : 5, ns = rich ? 36 : 24
            var rows = [UInt32]()
            for i in 0...nr {
                let r = 1 - Float(i) / Float(nr)            // 1 at the rim, 0 at the centre
                rows.append(UInt32(m.vertexCount))
                for j in 0...ns {
                    let a = Float(j) / Float(ns) * 2 * .pi
                    let rr = Rd * r * (1 + 0.04 * sin(a * 3 + Float(seed % 7)))
                    let lip = exp(-pow((r - 0.1) / 0.05, 2))
                    let y = discY + 0.2 + D * st.dome * (1 - r * r) + D * 0.012 * lip + fold(a, r)
                    var c = simd_mix(st.disc, st.mouth, SIMD3(repeating: aqSmoothstep(0.22, 0.06, r))) * (0.6 + 0.4 * aqSmoothstep(0.0, 0.5, r))
                    // (critters2: the mushroom's cap is paler on the crown and darker where the rim rolls under)
                    if mushroom { c = simd_mix(st.disc, st.mouth, SIMD3(repeating: aqSmoothstep(0.16, 0.04, r))) * (1.15 - 0.3 * r - 0.35 * aqSmoothstep(0.8, 1.0, r)) }
                    // (critters2: the mushroom's normal follows its dome and rolled rim, so the cap shades round)
                    let sl: Float = mushroom ? (2 * D * st.dome * r + 0.55 * D * pow(r, 4)) / max(0.1, Rd) : r * 0.4
                    m.add(SIMD3(cos(a) * rr, y, sin(a) * rr), simd_normalize(SIMD3(cos(a) * sl, 1, sin(a) * sl)),
                          SIMD2(Float(j) / Float(ns) * 0.999, -max(0.001, r)), SIMD4(c, 1), h: 0, phase: 0, root: SIMD3(0, 1, 0), amp: 0)
                }
            }
            for i in 0..<nr { for j in 0..<ns {
                m.quad(rows[i] + UInt32(j), rows[i] + UInt32(j + 1), rows[i + 1] + UInt32(j), rows[i + 1] + UInt32(j + 1))
            } }
        }

        // the tentacles
        let area = (D * D) / 400
        let nt = Int(st.count * area * max(0.55, min(1, density)))
        let nDense = Int(Float(dense) * max(0.55, min(1, density)))
        let sides = isHost ? (rich ? 9 : 7) : (rich ? 10 : 7)
        // translucent shells over opaque cores (Mac preset; TV draws the opaque tube only)
        let shells = rich && AquariumReef.anemoneShells && !isHost
        var sh = AQMesh(); sh.withSway = true
        let coreK: Float = 0.62
        for t in 0..<(nt + nDense) {
            var tm = AQMesh(); tm.withSway = true
            let id = Float(t + 1)
            // roots over the disc from just outside the mouth to the rim; more toward the rim (it has more room)
            let rn = (st.form == .bubble ? 0.1 : 0.22) + (st.form == .bubble ? 0.9 : 0.78) * sqrt(rng.unit())
            let a = Float(t) * 2.39996 + rng.gauss() * 0.12
            let out = SIMD3<Float>(cos(a), 0, sin(a))
            let root = SIMD3<Float>(cos(a) * Rd * rn * 0.97, discY + 0.2 + D * st.dome * (1 - rn * rn) + fold(a, rn * 0.97), sin(a) * Rd * rn * 0.97)
            var form = st.form
            var L = D * rng.range(st.length.lowerBound, st.length.upperBound) * (0.85 + 0.25 * rn)
            var r0 = D * st.radius * rng.range(0.78, 1.22)
            if form == .bubble && rng.unit() > st.bulbs { form = .finger; L *= rng.range(1.0, 1.25); r0 *= 0.85 }
            if anemoneBody && st.form == .bubble { L *= rng.range(1.15, 1.45) }   // long enough to spill over the rim
            // lean: inner stand, outer arch out over the rim and turn back up; every one off its radial a little
            let azi = a + rng.gauss() * 0.35
            let dirOut = SIMD3<Float>(cos(azi), 0, sin(azi))
            // bubble tips are a mop: tentacles radiate from the centre in every direction, many toward the viewer
            let mop = st.form == .bubble
            var th0 = mop ? min(1.3, max(0.0, 0.12 + 1.15 * pow(rn, 1.4) + rng.gauss() * 0.2)) : 0.08 + 0.75 * pow(rn, 1.5) + rng.gauss() * 0.12
            var droop = mop ? rng.range(0.05, 0.3) * rn : rng.range(0.3, 1.0) * (0.15 + 0.85 * rn) * (form == .bubble ? 0.6 : 1)
            if mop && anemoneBody {
                // a bubble tip's crown spills outward and down over the rock: the outer ring past horizontal
                th0 = min(1.75, max(0.0, 0.1 + 1.45 * pow(rn, 1.25) + rng.gauss() * 0.22))
                droop = rng.range(0.4, 1.25) * pow(rn, 1.5)
            }
            if isHost {
                // the giant's crown spills over its rock: outer fingers splay and arch down, inner ones curl up
                th0 = 0.15 + 1.05 * pow(rn, 1.2) + rng.gauss() * 0.15
                droop = rng.range(0.5, 1.4) * (0.2 + 0.8 * rn)
            }
            let recurve = rng.range(0.1, form == .taper ? 1.1 : (mop ? 0.25 : 0.6)) * rn
            let side = simd_normalize(simd_cross(dirOut, SIMD3(0, 1, 0)))
            let wav = rng.range(isHost ? 0.15 : 0.0, form == .bubble ? 0.25 : (isHost ? 0.7 : 0.55)), wp = rng.range(0, 6.28)
            let tint = SIMD3<Float>(rng.range(0.92, 1.08), rng.range(0.92, 1.08), rng.range(0.92, 1.08)) * rng.range(0.82, 1.12)
            // radius profile in cm along h (0 root, 1 tip) and the rings to sample it
            var hs: [Float] = []
            var rad: (Float) -> Float
            var capR: Float = 0
            switch form {
            case .bubble:
                let inflate = rng.range(0.8, 1.0) * rng.range(0.9, 1.12)
                let rTop = r0 * rng.range(0.85, 1.0)
                let Rb = max(rTop * 2.0, r0 * rng.range(2.1, 2.6) * inflate)
                let nip = r0 * rng.range(0.24, 0.32)
                let nipLen = r0 * rng.range(0.3, 0.6)
                L = max(L, Rb * 2.6 + nipLen)
                let wb = Rb / L, hb = 1 - wb * 0.92 - nipLen / L
                // the stalk widens into the bulb where the sphere's radius meets it (no neck under the bulb)
                let phi0 = asin(min(0.98, rTop / Rb))
                let stalkTop = hb - wb * cos(phi0)
                rad = { h in
                    if h <= stalkTop { return r0 * 0.85 + (rTop - r0 * 0.85) * aqSmoothstep(0.15, stalkTop, h) }
                    let x = (h - hb) / wb
                    var r: Float = abs(x) < 1 ? Rb * sqrt(1 - x * x) : 0
                    if h >= hb { r = max(r, nip) }
                    return max(r, nip * 0.9)
                }
                let ns = rich ? 3 : 2
                for i in 0..<ns { hs.append(stalkTop * Float(i) / Float(ns)) }
                let nb = rich ? 8 : 6
                for i in 0..<nb { hs.append(hb - wb * cos(phi0 + (2.72 - phi0) * Float(i) / Float(nb - 1))) }
                hs.append(min(0.985, hb + wb * 0.93 + (1 - hb - wb * 0.93) * 0.5))
                capR = nip
            case .finger:
                // (the host's and the torch's tips swell into a round bulb)
                let swell = isHost ? rng.range(0.7, 1.1) : (species == "torch" ? rng.range(0.8, 1.2) : rng.range(0.05, 0.25))
                rad = { h in r0 * (1.08 - 0.18 * h) * (1 + swell * exp(-pow((h - 0.88) / 0.08, 2))) }
                let n = isHost ? (rich ? 12 : 9) : (rich ? 9 : 6)
                for i in 0..<n { hs.append(0.97 * Float(i) / Float(n - 1)) }
                capR = r0 * 0.9 * (1 + swell * 0.5)
            case .taper:
                rad = { h in r0 * (0.36 + 0.72 * (1 - pow(h, 2.0))) }
                let n = rich ? 12 : 8
                for i in 0..<n { hs.append(0.985 * Float(i) / Float(n - 1)) }
                capR = r0 * 0.36
            }
            // colours along h: dark at the roots (crowded, shaded), stalk to body, a band, the tip
            func colour(_ h: Float) -> SIMD3<Float> {
                var c: SIMD3<Float>
                switch form {
                case .bubble:
                    let r = rad(h) / r0
                    c = simd_mix(st.stalk, st.body, SIMD3(repeating: aqSmoothstep(0.15, 0.6, h) * 0.6 + aqSmoothstep(1.0, 1.6, r) * 0.4))
                    c = simd_mix(c, st.band, SIMD3(repeating: aqSmoothstep(0.84, 0.95, h) * 0.6))
                    c = simd_mix(c, st.tip, SIMD3(repeating: aqSmoothstep(0.94, 0.995, h) * 0.75))
                case .finger:
                    c = simd_mix(st.stalk, st.body, SIMD3(repeating: aqSmoothstep(0.0, 0.55, h)))
                    c = simd_mix(c, st.form == .bubble ? st.band : st.tip, SIMD3(repeating: aqSmoothstep(st.form == .bubble ? 0.9 : 0.78, 1.0, h)))
                case .taper:
                    c = simd_mix(st.stalk, st.body, SIMD3(repeating: aqSmoothstep(0.0, 0.5, h)))
                    c = simd_mix(c, st.tip, SIMD3(repeating: aqSmoothstep(0.7, 1.0, h)))
                }
                let ao = 0.18 + 0.82 * aqSmoothstep(0.0, 0.4 + 0.3 * (1 - rn), h)
                return c * tint * ao
            }
            // every vertex goes to the opaque core (radius coreK, deeper colour) and, with shells on, to the
            // translucent outer shell (full radius, paler): the core shows softened through the shell
            var rows = [UInt32]()      // relative to the tentacle's first vertex
            let mBase = UInt32(0), shBase = UInt32(sh.vertexCount)
            var nv: UInt32 = 0
            func emit(_ c0: SIMD3<Float>, _ off: SIMD3<Float>, _ nrm: SIMD3<Float>, _ uv: SIMD2<Float>, _ col: SIMD3<Float>, _ h: Float, _ r: Float) {
                if shells {
                    let cc = simd_mix(col, st.body * tint, SIMD3(repeating: aqSmoothstep(0.88, 1, h))) * 0.8
                    tm.add(c0 + off * coreK, nrm, uv, SIMD4(cc, 1), h: max(0.001, h), phase: r * coreK, root: root, amp: L)
                    sh.add(c0 + off, nrm, uv, SIMD4(col, 1), h: max(0.001, h), phase: r, root: root, amp: L)
                } else {
                    tm.add(c0 + off, nrm, uv, SIMD4(col, 1), h: max(0.001, h), phase: r, root: root, amp: L)
                }
                nv += 1
            }
            var pos = root
            var dir = SIMD3<Float>(0, 1, 0)
            var sdT = simd_normalize(side + SIMD3(0.001, 0.002, 0))
            var prevH: Float = 0
            func ring(_ h: Float, _ r: Float, _ dr: Float, _ col: SIMD3<Float>) {
                sdT = simd_normalize(sdT - dir * simd_dot(sdT, dir))
                let bn = simd_cross(dir, sdT)
                rows.append(nv)
                // the normal leans back along the tube as the radius grows (dr: d radius / d length)
                let al = atan(dr)
                for k in 0...sides {
                    let ak = Float(k) / Float(sides) * 2 * .pi
                    let nn = sdT * cos(ak) + bn * sin(ak)
                    emit(pos, nn * r, simd_normalize(nn * cos(al) - dir * sin(al)), SIMD2(id + Float(k) / Float(sides) * 0.999, h), col, h, r)
                }
            }
            var bend = SIMD3<Float>.zero   // accumulated keep-out bend (rock, glass, surface)
            for h in hs {
                let th = th0 + droop * pow(h, 1.3) - recurve * pow(h, 3)
                dir = simd_normalize(dirOut * sin(th) + SIMD3(0, cos(th), 0) + side * sin(h * (form == .taper ? 5 : (isHost ? 5.5 : 3)) + wp) * wav + lift * ((mop ? 0.2 : 0.6) * h) + bend)
                let stepL = L * (h - prevH)
                if h > 0.05 && stepL > 0 {
                    let probe = pos + dir * stepL
                    let push = keepOut(probe, 1.0 + r0 * 1.5)
                    if push != .zero {
                        bend += push / max(stepL, 0.3) * 1.2
                        dir = simd_normalize(dir + push / max(stepL, 0.3) * 1.5)
                    }
                }
                pos += dir * stepL
                prevH = h
                let r = rad(h)
                let dr = (rad(min(1, h + 0.01)) - rad(max(0, h - 0.01))) / (0.02 * L)
                ring(h, r, max(-3, min(3, dr)), colour(h))
            }
            // hemisphere cap on the last ring
            capR = rad(hs.last ?? 1)
            let capC = pos
            let tipCol = colour(1)
            for ca in [Float(0.55), 1.05] {
                pos = capC + dir * capR * sin(ca)
                sdT = simd_normalize(sdT - dir * simd_dot(sdT, dir))
                let bn = simd_cross(dir, sdT)
                rows.append(nv)
                for k in 0...sides {
                    let ak = Float(k) / Float(sides) * 2 * .pi
                    let nn = sdT * cos(ak) + bn * sin(ak)
                    emit(capC, (nn * cos(ca) + dir * sin(ca)) * capR, simd_normalize(nn * cos(ca) + dir * sin(ca)),
                         SIMD2(id + Float(k) / Float(sides) * 0.999, 1), tipCol, 1, capR)
                }
            }
            let pole = nv
            emit(capC, dir * capR, dir, SIMD2(id + 0.5, 1), tipCol, 1, capR)
            func topo(_ mesh: inout AQMesh, _ base: UInt32) {
                for i in 0..<(rows.count - 1) { for k in 0..<sides {
                    let a0 = base + rows[i] + UInt32(k), b0 = base + rows[i + 1] + UInt32(k)
                    mesh.quad(a0, a0 + 1, b0, b0 + 1)
                } }
                let lr = base + rows[rows.count - 1]
                for k in 0..<sides { mesh.tri(lr + UInt32(k), lr + UInt32(k + 1), base + pole) }
            }
            topo(&tm, mBase)
            if shells { topo(&sh, shBase) }
            if t < nt { m.append(tm) } else { md.append(tm) }
        }

        let c = attach(m, kind: .anemone, at: p - up * (min(discY, 0.05 * D) + sink), up: up, size: D / 13, trans: st.trans, rough: 0.3,
                       feather: -2, glow: st.glow, medium: medium, orientation: orient,
                       fragment: AQAnemoneShaders.fragment, surface: AQAnemoneShaders.surface)
        c.node.name = "reef.anemone.\(species)"
        c.material.setValue(NSValue(scnVector4: SCNVector4(Rd, discY + 0.2 + D * 0.03, 0, 0)), forKey: "aq_mouth")
        c.material.setValue(NSNumber(value: shells ? 0 : -1), forKey: "aq_shell")
        // the white-hot nipple belongs to the bubble tips; the others' tips only glow a little
        c.material.setValue(NSNumber(value: st.form == .bubble ? 1.2 : (mushroom ? 0 : 0.15)), forKey: "aq_tipHot")
        c.mesh = true
        c.pulse = st.pulse
        if mushroom {
            // critters2: a mushroom breathes, slowly swelling and slackening over a few seconds (an SCNAction on the
            // node: no per-frame CPU, no new draw)
            let per = Double(rng.range(5.5, 8.5))
            let swell = SCNAction.customAction(duration: per) { n, e in
                let u = Float(sin(Double(e) / per * 2 * .pi))
                n.simdScale = SIMD3(1 + 0.05 * u, 1 + 0.12 * u, 1 + 0.05 * u)
            }
            c.node.runAction(.repeatForever(swell))
        }
        c.openK = rng.range(0.13, 0.19)
        if md.vertexCount > 0 {
            // the dense layer: the same material (one set of uniforms), its own draw call, main pass only
            let g = md.geometry()
            g.materials = [c.material]
            let dn = SCNNode(geometry: g)
            dn.name = "reef.anemone.dense"
            dn.boundingBox = c.node.boundingBox
            c.node.addChildNode(dn)
            denseNodes.append(dn)
            triangleCount += md.triangleCount
            drawCalls += 1
        }
        if isHost {
            // the surge: the whole crown rocks to and fro, a wave running across it (amplitude, rad/s, rad/cm, coherence)
            c.set(NSValue(scnVector4: SCNVector4(0.34, 2 * Float.pi / 6.5, 2 * Float.pi / 24, 0.7)), "aq_surge")
            c.maxClose = 0.42   // it pulls in when frightened but stays a crown the clownfish can dive into
        } else if D > 18 {
            c.set(NSValue(scnVector4: SCNVector4(0.16, 2 * Float.pi / 6.5, 2 * Float.pi / 30, 0.4)), "aq_surge")
        }
        c.material.clearCoat.contents = NSNumber(value: 0.05)
        c.material.clearCoatRoughness.contents = NSNumber(value: 0.35)
        if shells && sh.vertexCount > 0 {
            let g = sh.geometry()
            let mat = SCNMaterial()
            mat.lightingModel = .physicallyBased
            mat.diffuse.contents = AquariumPlantBed.whiteTexture ?? AQColor.white
            mat.roughness.contents = NSNumber(value: 1.0)
            mat.metalness.contents = NSNumber(value: 0)
            mat.clearCoat.contents = NSNumber(value: 0.06)
            mat.clearCoatRoughness.contents = NSNumber(value: 0.3)
            mat.blendMode = .alpha
            mat.writesToDepthBuffer = false
            mat.isDoubleSided = false
            medium.apply(to: mat, fragment: AQAnemoneShaders.shellFragment, extra: [.geometry: AQReefShaders.geometry, .surface: AQAnemoneShaders.surface])
            mat.setValue(NSNumber(value: 1), forKey: "aq_shell")
            for k in ["aq_trans", "aq_glow", "aq_feather", "aq_state", "aq_flowL", "aq_mouth", "aq_toward", "aq_push", "aq_kind", "aq_wband", "aq_wbandN", "aq_tipHot"] {
                if let v = c.material.value(forKey: k) { mat.setValue(v, forKey: k) }
            }
            g.materials = [mat]
            let n = SCNNode(geometry: g)
            n.name = "reef.anemone.shell"
            n.boundingBox = c.node.boundingBox
            n.renderingOrder = 10
            c.node.addChildNode(n)
            c.extraMaterials.append(mat)
            triangleCount += sh.triangleCount
            drawCalls += 1
        }
        obstacles.append(AquariumStemObstacle(base: p, height: D * 0.35, radius: D * 0.45, softness: isHost ? 0.6 : 0.2))
        return c
    }
}

enum AQAnemoneShaders {
    /// The translucent outer shell of each tentacle (Mac preset): the same tissue light as the core's fragment,
    /// alpha low face on (the deeper core and tentacles behind show through, softened) and higher toward the
    /// silhouette (frosted edge). Drawn after the opaque pass without writing depth.
    static var shellFragment: String {
        fragment.replacingOccurrences(of: "#pragma body", with: "#pragma transparent\n#pragma body")
            + "\n" + """
        _output.color.a = clamp(0.3 + 0.6 * pow(1.0 - ndvT, 1.4), 0.0, 0.9);
        """
    }

    /// Tissue: stripes along each tentacle, white flecks, radial lines and the mouth on the disc, verrucae on the
    /// column; fluorescent glow toward the tips. Locals prefixed `an` (the surface and fragment bodies share one
    /// function).
    static let surface = """
    float an_h21(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
    float an_vn(float2 p) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        return mix(mix(an_h21(i), an_h21(i + float2(1.0, 0.0)), f.x), mix(an_h21(i + float2(0.0, 1.0)), an_h21(i + float2(1.0, 1.0)), f.x), f.y);
    }

    #pragma arguments
    float aq_glow;
    float aq_shell;
    float aq_tipHot;

    #pragma body
    float2 anUV = _surface.diffuseTexcoord;
    float anId = floor(anUV.x);
    float anA = fract(anUV.x);
    float3 anC = _surface.diffuse.rgb;
    float anGlow = 0.0;
    if (anUV.y >= 0.0) {
        float anH = anUV.y;
        float anR = fract(anId * 0.618034);
        // faint stripes along the tentacle, stronger up the tentacle
        float anSt = 0.5 + 0.5 * cos(anA * 6.2832 * (4.0 + floor(anR * 3.0)) + anR * 20.0);
        anC *= 0.9 + 0.16 * anSt * smoothstep(0.05, 0.5, anH);
        // tissue is never even: soft mottling along and round the tentacle, milky patches on the swollen tips
        float anM = an_vn(float2(anA * 4.0 + anId * 1.7, anH * 5.0 + anId * 0.37));
        anC *= 0.86 + 0.28 * anM;
        float anMk = smoothstep(0.6, 0.85, an_vn(float2(anA * 7.0 + anId * 3.1, anH * 14.0))) * smoothstep(0.5, 0.8, anH);
        // (critters2: aq_tipHot 0 marks the mushroom coral: its bumps stay the disc's colour, no milky or white flecks)
        float anPale = step(0.001, aq_tipHot);
        anC = mix(anC, float3(0.85, 0.85, 0.8) * max(anC.r, max(anC.g, anC.b)) * 1.3 + 0.03, anMk * 0.3 * anPale);
        // white flecks (nematocyst clusters), a few per tentacle
        float2 anG = float2(anA * 18.0, anH * 60.0);
        float2 anCell = floor(anG);
        float anHs = fract(sin(dot(anCell + float2(anId * 1.37, anId * 0.71), float2(12.9898, 78.233))) * 43758.5453);
        float2 anOff = fract(anG) - 0.5 - (float2(fract(anHs * 7.1), fract(anHs * 13.7)) - 0.5) * 0.4;
        float anFl = step(0.965, anHs) * smoothstep(0.32, 0.18, length(anOff * float2(1.0, 0.8))) * smoothstep(0.25, 0.6, anH);
        float anMx = max(anC.r, max(anC.g, anC.b));
        anC = mix(anC, float3(0.95, 0.93, 0.88) * min(1.0, anMx * 1.5 + 0.12), anFl * 0.3 * anPale);
        anGlow = smoothstep(0.55, 1.0, anH);
        // frosted glass, not rubber (reef photographs): the tissue scatters light, so a bulb is evenly bright with no
        // terminator. The lighting normal is bent toward the viewer (wrap lighting); face on the core is paler and
        // brighter, toward the silhouette the colour saturates, and a thin crisp pale outline sits on the edge.
        // Fluorescence (emission in the tissue colour, independent of the light) makes it glow against the rock.
        float3 anN = normalize(_surface.normal), anV = normalize(_surface.view);
        float anNV = abs(dot(anN, anV));
        float anEdge = pow(1.0 - anNV, 1.6);
        float anLum = dot(anC, float3(0.299, 0.587, 0.114));
        float3 anCore = mix(anC, float3(anLum) * 1.2 + anC * 0.35, 0.1) * 1.08;
        float3 anSatE = max(float3(0.0), anLum + (anC - anLum) * 1.7) * 0.9;
        anC = mix(anCore, anSatE, smoothstep(0.1, 0.85, anEdge));
        // fine pale speckle on the swollen part
        float2 anSG = float2(anA * 34.0, anH * 110.0);
        float anSh = fract(sin(dot(floor(anSG) + anId * 0.13, float2(41.3, 289.1))) * 15731.743);
        float anSp = step(0.82, anSh) * smoothstep(0.42, 0.15, length(fract(anSG) - 0.5)) * smoothstep(0.45, 0.75, anH);
        anC = mix(anC, float3(0.92, 0.9, 0.86) * (anLum * 1.4 + 0.08), anSp * 0.4);
        _surface.clearCoatNormal = anN;
        _surface.normal = normalize(anN + anV * 1.6);
        // no plastic highlight on the bent normal; the one soft wet sheen comes from the clear coat on the true normal
        _surface.roughness = 1.0;
        _surface.specular = float4(0.0);
        float anOut = smoothstep(0.78, 0.96, 1.0 - anNV);
        float anTip = smoothstep(0.965, 0.995, anH);
        anGlow = 0.35 + 0.65 * smoothstep(0.3, 0.9, anH) + anOut * 1.6 + anTip * 2.0 * aq_tipHot;
    } else if (anUV.y > -1.5) {
        // disc: radial lines out from the mouth
        float anRd = -anUV.y;
        float anLn = 0.5 + 0.5 * cos(anA * 6.2832 * 40.0);
        // (critters2: the mushroom coral, aq_tipHot 0: faint lines under a fleshy mottle; 40 crisp lines read as a paper fan)
        float anMu = 1.0 - step(0.001, aq_tipHot);
        anC *= 0.8 + mix(0.35, 0.08, anMu) * smoothstep(0.55, 1.0, anLn) * smoothstep(0.12, 0.3, anRd) + 0.2 * anMu;
        anC *= mix(1.0, 0.7 + 0.5 * an_vn(float2(anA * 16.0, anRd * 7.0)) * (0.8 + 0.4 * an_vn(float2(anA * 41.0, anRd * 15.0))), anMu);
    } else {
        // column: pale verrucae speckle
        float anF = -anUV.y - 2.0;
        float2 anG = float2(anA * 40.0, anF * 12.0);
        float anHs = fract(sin(dot(floor(anG), float2(12.9898, 78.233))) * 43758.5453);
        float anV = step(0.6, anHs) * smoothstep(0.42, 0.2, length(fract(anG) - 0.5));
        anC = mix(anC, anC * 2.2 + 0.04, anV * 0.45);
        // vertical folds of the column wall
        float anW = an_vn(float2(anA * 36.0, anF * 2.0));
        anC *= 0.45 + 0.5 * anW;
        _surface.roughness = 0.45;
    }
    _surface.diffuse.rgb = anC;
    _surface.emission.rgb += anC * anGlow * aq_glow;
    // the white-hot tip on the outer surface only (the shell, or the tube itself without shells), and the core
    // under a shell a little deeper in colour
    if (anUV.y >= 0.0 && aq_shell != 0.0) { _surface.emission.rgb += float3(1.0, 0.97, 0.92) * smoothstep(0.975, 0.998, anUV.y) * aq_glow * aq_tipHot; }
    if (anUV.y >= 0.0 && aq_shell == 0.0) { _surface.emission.rgb *= 0.6; }
    """

    /// Translucent tissue: backlit transmission tinted by the tissue (as the plants), a fresnel rim that glows,
    /// thin parts glowing more; then the water.
    static let fragment = AQShaders.mediumFunctions + "\n" + """

    #pragma arguments
    """ + "\n" + AQShaders.mediumArguments + "\n" + """
    float3 aq_trans;

    #pragma body
    """ + "\n" + AQShaders.worldPos + "\n" + """
    // the true normal (the surface modifier bends _surface.normal toward the viewer for the wrap lighting and
    // keeps the real one in the clear coat normal)
    float3 vv = normalize(-_surface.position);
    float3 vn = _surface.clearCoatNormal;
    if (dot(vn, vn) < 0.01) { vn = _surface.normal; }
    vn = normalize(vn);
    if (dot(vn, vv) < 0.0) { vn = -vn; }
    float3 wn = normalize((scn_frame.inverseViewTransform * float4(vn, 0.0)).xyz);
    float3 alb = _surface.diffuse.rgb;
    float ndvT = abs(dot(vn, vv));
    float rim = pow(1.0 - ndvT, 2.2);
    // light from the far side (the bar above and behind) comes through the tissue
    float tr = aq_trans.x * (0.4 + 0.6 * max(0.0, -wn.y)) + aq_trans.y * max(0.0, wn.z) * 0.6 + aq_trans.z;
    tr *= 1.0 + 1.2 * rim;
    float depthK = 0.55 + 0.45 * smoothstep(5.0, aq_waterY, aq_wp.y);
    float3 sat = alb * normalize(alb + 0.001);
    float3 transCol = mix(sat, sat * float3(1.2, 1.1, 0.7), 0.3);
    float up = 0.6 + 0.4 * max(0.0, wn.y);
    _output.color.rgb += transCol * 1.7 * tr * depthK * up;
    // light scattered inside the tissue: a soft glow everywhere, stronger at the silhouette, and richer colour
    _output.color.rgb += transCol * (0.2 + 0.8 * rim) * 0.35 * depthK;
    _output.color.rgb = aq_medium(_output.color.rgb, aq_wp, aq_cam, aq_zScale, aq_waterY, aq_sigma, aq_haze, 0.0);
    """
}
