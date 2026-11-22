import Foundation
import SceneKit
import simd

// Puffer templates: geometry and materials for each build method, shared by every individual
// (each gets a geometry copy with its own material copies, on which its uniforms are set).
//
// Elements (one draw each): body, fins (dorsal, anal, caudal), pecs, eyeR, eyeL, corneaR, corneaL.
// Every method has built eyes (an eyeball that turns in its socket under a clear cornea) and the
// procedural pectoral fans (their rippling is the puffer's signature, and the mesh's own pectorals are
// rigid slabs). A: ring body, skin painted in code, painted fins. B: ring body, photo skin projected
// from the side, top and front plates, the photo's own dorsal / anal / caudal fins. C: the Meshy mesh
// and its PBR maps, its own median fins; the built eyes sit over its painted ones.

/// How a puffer is built: the three bake-off methods (as the tetra's FishMethod) plus D, the Meshy
/// mesh carrying the photo skin re-projected onto its own UVs (the hybrid).
public enum PufferBuild: String, CaseIterable {
    case procedural = "A", photo = "B", mesh = "C", meshPhoto = "D"
}

public final class PufferTemplate {
    public let method: PufferBuild
    let geometry: SCNGeometry
    let constants: PufferShaderConstants
    /// Eye centre (s, h) and |z| in model units, for aiming the eyes.
    let eyeSH: SIMD2<Float>
    let eyeZ: Float

    init(method: PufferBuild, geometry: SCNGeometry, constants: PufferShaderConstants, eyeSH: SIMD2<Float>, eyeZ: Float) {
        self.method = method; self.geometry = geometry; self.constants = constants; self.eyeSH = eyeSH; self.eyeZ = eyeZ
    }

    func instance(lengthCM: Float) -> (SCNNode, SCNGeometry) {
        let g = geometry.copy() as! SCNGeometry
        g.materials = geometry.materials.map { $0.copy() as! SCNMaterial }
        let n = SCNNode(geometry: g)
        // round 3: a touch stubbier than the generated mesh (it read long, like a trout, at 1.8x); the length the
        // brain and the motor use is unchanged
        n.simdScale = method == .meshPhoto || method == .mesh ? SIMD3(lengthCM * 0.92, lengthCM * 1.05, lengthCM * 1.05) : SIMD3(repeating: lengthCM)
        n.name = "fish.puffer.\(method.rawValue)"
        return (n, g)
    }

    private static var cache: [String: PufferTemplate] = [:]

    public static func make(_ ps: PufferSpec, method: PufferBuild, scene: AquariumScene) -> PufferTemplate? {
        let key = "puffer.\(method.rawValue).\(ObjectIdentifier(scene).hashValue)"
        if let t = cache[key] { return t }
        let sp = FishSpecies.puffer
        guard let info = AquariumFishAssets.info(sp.id) else {
            print("PufferTemplate: no assets (AquariumFishAssets.baseURL = \(AquariumFishAssets.baseURL?.path ?? "bundle"))")
            return nil
        }
        let ex = PufferAssetExtras.load()
        let o = FishOutline(info)
        let bf = o.bodyFrac
        let pw = sp.sectionPow
        // eye and pectoral hinge on the ring body's surface
        var ec = PufferSkin.eyeCentre(o, pw, ps)
        let hingeZ = surfaceZ(o, pw, s: ps.pecHinge.x, h: ps.pecHinge.y) - 0.004
        func mid(_ f: PufferFinSpec, top: Bool) -> SIMD3<Float> {
            let sm = (f.base0.x + f.base1.x) / 2
            let y = top ? o.top(sm) - 0.004 : -o.bottom(sm) + 0.004
            return SIMD3(y, f.base0.x, f.base1.x)
        }
        var c = PufferShaderConstants(bodyFrac: bf, pivot: sp.pivot, mouthS: sp.mouthS, gillS: sp.gillS,
                                      eye: SIMD4(ec.x, ec.y, ec.z, ps.eyeRadius),
                                      pecHinge: SIMD3(ps.pecHinge.x, ps.pecHinge.y, hingeZ),
                                      dorsal: mid(ps.dorsal, top: true), anal: mid(ps.anal, top: false),
                                      inflate: SIMD4(ps.inflateS, ps.inflateA, ps.inflateB, ps.inflateY))
        var b = FishMeshBuilder()
        var mats = [String: SCNMaterial]()
        let medium = scene.medium
        let finTex = PufferSkin.fin(rays: 14)
        let t0 = Date()

        switch method {
        case .procedural, .photo:
            c.bluntNose = 0.013
            FishGeometry.body(o, sp: sp, into: &b)
            if method == .procedural {
                let skin = PufferSkin.paintedBody(o, sp: sp, ps: ps)
                mats["body"] = skinMaterial(skin.albedo, skin.normal, c, medium: medium, normalIntensity: 0.5)
                for f in [ps.dorsal, ps.anal, ps.caudal] { paddle(f, o, uvPlate: nil, grow: 1, into: &b) }
                mats["fins"] = finMaterial(finTex, c, part: .fins, medium: medium)
            } else {
                guard let ex = ex, let alb = PufferSkin.photoBody(info, ex, o, sp: sp),
                      let side = AquariumFishAssets.image(sp.id, info.side.image) else { return nil }
                mats["body"] = skinMaterial(alb, PufferSkin.reliefNormal(o, sp: sp), c, medium: medium, normalIntensity: 0.45)
                // D: the photo's caudal (as B); painted dorsal and anal, whose roots sink into the mesh (the
                // photo's would bring a strip of its belly and back where the mesh sits inside the outline)
                var dd = ps.dorsal, aa = ps.anal
                dd.base0.y -= 0.01; dd.base1.y -= 0.01; aa.base0.y += 0.012; aa.base1.y += 0.012
                for f in [dd, aa] { paddle(f, o, uvPlate: nil, grow: 1, into: &b) }
                mats["fins"] = finMaterial(PufferSkin.fin(rays: 14, baseAlpha: 0.92, tipAlpha: 0.62, membrane: SIMD3(0.46, 0.47, 0.31)), c, part: .fins, medium: medium)
                _ = side
                // round 3: painted too (the plate's matte left a square of flank in it); its root starts a little
                // inside the peduncle and is denser there, so the mesh's torn tail end is covered by fin
                var cc = ps.caudal
                cc.base0.x -= 0.03; cc.base1.x -= 0.03
                paddle(cc, o, uvPlate: nil, grow: 1, into: &b, name: "caudal")
                mats["caudal"] = finMaterial(PufferSkin.fin(rays: 16, baseAlpha: 0.9, tipAlpha: 0.5, membrane: SIMD3(0.45, 0.46, 0.32)), c, part: .fins, medium: medium)
            }
        case .mesh, .meshPhoto:
            guard let mi = info.mesh, let md = AquariumFishAssets.mesh(sp.id) else { return nil }
            c.tailFlatten = 0.4
            if let me = ex?.meshEyeValue {
                // centre: in from the painted pupil along the surface normal
                let n = ex?.meshEyeNormal ?? SIMD3(0, 0, 1)
                let r = max(ps.eyeRadius, me.w * 1.02)
                // (motion 3 round 2, sweep 8 "no visible eye": the ball sat 0.92 of its radius inside the head, so only a
                // cap of 23 degrees stood out, smaller than the pupil: from the couch a black dot under the skin, at three
                // quarters nothing. Now 0.45 in: a 63 degree cap, pupil, the gold iris ring and its dark rim all proud of the
                // skin, the big mobile eye a Mbu shows)
                let cen = SIMD3<Float>(me.x, me.y, abs(me.z)) - SIMD3(-n.x, n.y, abs(n.z)) * r * 0.45
                ec = SIMD3(cen.x, cen.y, cen.z)
                c.eye = SIMD4(ec.x, ec.y, ec.z, r)
            }
            b.pos = md.positions; b.nrm = md.normals; b.uv = md.uvs
            // round 3: the mesh's pectoral stub, standing proud of the flank behind the gill, is pressed flat onto
            // the body (round 2 cut it out and covered the hole with a patch of photo skin under the surface: at
            // 1.8x the cut showed as a pale, torn, see-through patch with jagged triangle edges). The procedural
            // fans grow from this spot; the photo-on-mesh bake paints the flattened stub as flank.
            let flattenStub = ProcessInfo.processInfo.environment["AQ_PUFFER_STUB"] != "cut"
            if ProcessInfo.processInfo.environment["AQ_PUFFER_MESHDBG"] != nil, let g0 = md.groups.first {
                for vi in Set(g0) {
                    let q = b.pos[Int(vi)]; let s = 0.5 - q.x
                    if s > 0.58 && s < 0.72 && q.y < -0.75 * o.bottom(s) { print(String(format: "  low vertex s %.3f y %.3f z %.3f bottom %.3f", s, q.y, q.z, -o.bottom(s))) }
                }
                for s0 in stride(from: Float(0.5), to: 0.8, by: 0.04) {
                    var ys = [Float](), zs = [Float]()
                    for vi in Set(g0) { let q = b.pos[Int(vi)]; let s = 0.5 - q.x; if s >= s0 && s < s0 + 0.04 { ys.append(q.y); zs.append(abs(q.z)) } }
                    print(String(format: "puffer mesh s %.2f: y %.3f..%.3f outline bottom %.3f top %.3f bf %.3f", s0, ys.min() ?? 0, ys.max() ?? 0, -o.bottom(min(s0 + 0.02, bf)), o.top(min(s0 + 0.02, bf)), bf))
                }
            }
            var pecVerts = Set<UInt32>()
            if flattenStub, md.groups.count > 2 { pecVerts = Set(md.groups[2]) }
            if flattenStub {
                var zsCache = [Int: Float]()
                for vi in b.pos.indices {
                    let q = b.pos[vi]
                    let s = 0.5 - q.x
                    // the mesh's median-fin roots below the belly and above the back (behind the middle): pressed
                    // onto the outline (D draws its own fins; a root left standing showed as a torn white flap)
                    if method == .meshPhoto && s > 0.5 && s < bf - 0.03 {
                        let bot = -o.bottom(min(s, bf)), top = o.top(min(s, bf))
                        if q.y < bot - 0.002 { b.pos[vi].y = bot - 0.002 + (q.y - bot + 0.002) * 0.05 }
                        if q.y > top + 0.002 && s > 0.56 { b.pos[vi].y = top + 0.002 + (q.y - top - 0.002) * 0.05 }
                    }
                    let isPec = pecVerts.contains(UInt32(vi))
                    guard isPec || (s > ps.pecHinge.x - 0.08 && s < ps.pecHinge.x + 0.065 && abs(q.y - ps.pecHinge.y) < 0.07) else { continue }
                    let key = Int((s * 400).rounded()) * 1000 + Int(((q.y + 1) * 400).rounded())
                    let zs = zsCache[key] ?? surfaceZ(o, pw, s: s, h: max(-o.bottom(s), min(o.top(s), q.y)))
                    zsCache[key] = zs
                    let lim = zs + 0.002
                    if abs(q.z) > lim {
                        // a soft press: the farther proud, the more it is pulled in (no step at the stub's rim)
                        let over = abs(q.z) - lim
                        let nz = lim + over * 0.08
                        b.pos[vi].z = q.z > 0 ? nz : -nz
                        var n = b.nrm[vi]; n.z = q.z > 0 ? max(n.z, 0.6) : min(n.z, -0.6); b.nrm[vi] = simd_normalize(n)
                    }
                }
            }
            // the mesh's own pectorals are rigid slabs: the procedural fans replace them, and a patch of
            // photo skin on the ring body's flank covers the opening they leave at the fin root
            if var bodyIdx = md.groups.first {
                // round 3: the mesh's own pectorals, pressed flat onto the flank above, close the hole at the fin root
                if flattenStub, md.groups.count > 2 { bodyIdx += md.groups[2] }
                // drop the torn stub of the fin root that stands proud of the flank (the patch covers it)
                var keep = [UInt32](); keep.reserveCapacity(bodyIdx.count)
                let zCut = Float(ProcessInfo.processInfo.environment["AQ_PUFFER_ZCUT"] ?? "0.02") ?? 0.02
                var k = 0
                while k + 2 < bodyIdx.count {
                    let t3 = [bodyIdx[k], bodyIdx[k + 1], bodyIdx[k + 2]]
                    let cen = (b.pos[Int(t3[0])] + b.pos[Int(t3[1])] + b.pos[Int(t3[2])]) / 3
                    let s = 0.5 - cen.x
                    var drop = false
                    if !flattenStub && s > ps.pecHinge.x - 0.07 && s < ps.pecHinge.x + 0.055 && abs(cen.y - ps.pecHinge.y) < 0.06 {
                        let zs = surfaceZ(o, pw, s: s, h: max(-o.bottom(s), min(o.top(s), cen.y)))
                        drop = abs(cen.z) > zs + 0.004
                    }
                    // D draws the photo's fins: drop the mesh's fin roots standing above the back or below the belly
                    if !flattenStub && method == .meshPhoto && s > 0.58 && s < bf - 0.01 && ((abs(cen.z) < 0.012 && cen.y > o.top(s) + 0.008) || (abs(cen.z) < zCut && cen.y < -o.bottom(s) - 0.004)) { drop = true }
                    // round 3: a vertical sheet near the midline under the rear belly or on the rear back (the mesh's
                    // anal and dorsal fin roots: a torn pale flap at 1.8x) goes; the painted fins replace it
                    if flattenStub && method == .meshPhoto && s > 0.52 && s < bf {
                        let p0 = b.pos[Int(t3[0])], p1 = b.pos[Int(t3[1])], p2 = b.pos[Int(t3[2])]
                        let fn = simd_cross(p1 - p0, p2 - p0)
                        let nl = simd_length(fn)
                        let vertical = nl > 1e-9 && abs(fn.z) / nl > 0.75
                        let mid = abs(p0.z) < 0.022 && abs(p1.z) < 0.022 && abs(p2.z) < 0.022
                        let low = cen.y < -0.72 * o.bottom(s), high = cen.y > 0.72 * o.top(s)
                        if vertical && mid && (low || high) { drop = true }
                        // the anal fin root's crumpled sheet: low on the body, facing up (impossible on a convex
                        // underside) or standing out past the flank
                        if cen.y < -0.75 * o.bottom(s) && nl > 1e-9 {
                            let up = fn.y / nl
                            let zs = surfaceZ(o, pw, s: s, h: max(-o.bottom(s), cen.y))
                            if up > 0.2 || abs(cen.z) > zs + 0.006 { drop = true }
                        }
                    }
                    if ProcessInfo.processInfo.environment["AQ_PUFFER_MESHDBG"] != nil && s > 0.6 && s < 0.72 && cen.y < -0.85 * o.bottom(s) {
                        let p0 = b.pos[Int(t3[0])], p1 = b.pos[Int(t3[1])], p2 = b.pos[Int(t3[2])]
                        let fn = simd_normalize(simd_cross(p1 - p0, p2 - p0))
                        print(String(format: "  tri s %.3f cen y %.3f z %.3f n %.2f %.2f %.2f drop %d", s, cen.y, cen.z, fn.x, fn.y, fn.z, drop ? 1 : 0))
                    }
                    if !drop { keep += t3 }
                    k += 3
                }
                bodyIdx = keep
                b.parts.append((.body, "body", bodyIdx))
            }
            if !flattenStub, let ex = ex, let patch = PufferSkin.flankPatch(info, ex, o, sp: sp, hinge: ps.pecHinge) {
                for side: Float in [1, -1] {
                    let pp = patch.positions.map { SIMD3($0.x, $0.y, $0.z * side) }
                    let nn = patch.normals.map { SIMD3($0.x, $0.y, $0.z * side) }
                    let idx = side < 0 ? patch.indices : stride(from: 0, to: patch.indices.count, by: 3).flatMap { [patch.indices[$0], patch.indices[$0 + 2], patch.indices[$0 + 1]] }
                    b.add(.body, "patch", positions: pp, normals: nn, uvs: patch.uvs, indices: idx)
                }
                var cp = c
                cp.inflateBias = 0.03
                let pm = skinMaterial(patch.texture, nil, cp, medium: medium, normalIntensity: 0)
                pm.name = "patch"
                // round 3: at 1.8x the patch read as a pale, glossy rectangle on the flank (no relief map, so one
                // even highlight across it): rougher and a touch darker, so it sits in the skin round it
                pm.roughness.contents = NSNumber(value: 0.68)
                pm.multiply.contents = AQColor.aq(0.9, 0.9, 0.88)
                mats["patch"] = pm
            }
            if md.groups.count > 1 && method == .mesh { b.parts.append((.medianFin, "fins", md.groups[1])) }
            let alb = AquariumFishAssets.image(sp.id, mi.albedo), nrm = AquariumFishAssets.image(sp.id, mi.normal)
            let orm = AquariumFishAssets.image(sp.id, mi.orm)
            var bodyAlb: CGImage? = alb
            if method == .meshPhoto, let ex = ex, let a = alb {
                // round 3: bake onto the pressed shape (the flattened pectoral stub and the pressed fin roots take
                // flank and belly from the plates, not the photo's fins), the pectoral group included
                var md2 = md
                if flattenStub {
                    md2.positions = b.pos
                    if md.groups.count > 2 { md2.groups[0] += md.groups[2] }
                }
                bodyAlb = PufferSkin.photoOnMesh(info, ex, md2, meshAlbedo: a, eye: c.eye) ?? alb
            }
            let body = skinMaterial(bodyAlb, nrm, c, medium: medium, normalIntensity: 0.7)
            body.roughness.contents = orm; body.roughness.textureComponents = .green
            // round 3: skin, not glaze. The mesh's own roughness map is glossy along the back, and with the clear
            // coat it made a hard white hot spot like glazed ceramic at 1.8x: an even, satin skin with a broad,
            // soft sheen
            body.roughness.contents = NSNumber(value: 0.64)
            body.clearCoat.contents = NSNumber(value: 0.05)
            body.clearCoatRoughness.contents = NSNumber(value: 0.6)
            mats["body"] = body
            if method == .mesh {
                let fm = finMaterial(alb, c, part: .fins, medium: medium)
                fm.transparency = 0.5
                fm.multiply.contents = AQColor.aq(0.85, 0.85, 0.82)
                fm.isDoubleSided = true
                mats["fins"] = fm
            } else if let side = AquariumFishAssets.image(sp.id, info.side.image) {
                // D: painted, rayed dorsal and anal membranes with soft alpha edges (round 3: the photo's anal fin
                // brought a torn white strip of belly, saw-toothed, at 1.8x), roots sunk a little into the mesh;
                // the photo's own caudal (its pattern), from the plate's matte
                var dd = ps.dorsal, aa = ps.anal
                dd.base0.y -= 0.01; dd.base1.y -= 0.01; aa.base0.y += 0.012; aa.base1.y += 0.012
                for f in [dd, aa] { paddle(f, o, uvPlate: nil, grow: 1, into: &b) }
                mats["fins"] = finMaterial(PufferSkin.fin(rays: 14, baseAlpha: 0.92, tipAlpha: 0.62, membrane: SIMD3(0.46, 0.47, 0.31)), c, part: .fins, medium: medium)
                _ = side
                // round 3: painted too (the plate's matte left a square of flank in it); its root starts a little
                // inside the peduncle and is denser there, so the mesh's torn tail end is covered by fin
                var cc = ps.caudal
                cc.base0.x -= 0.03; cc.base1.x -= 0.03
                paddle(cc, o, uvPlate: nil, grow: 1, into: &b, name: "caudal")
                mats["caudal"] = finMaterial(PufferSkin.fin(rays: 16, baseAlpha: 0.9, tipAlpha: 0.5, membrane: SIMD3(0.45, 0.46, 0.32)), c, part: .fins, medium: medium)
            }
        }
        var pecZ = hingeZ
        if (method == .meshPhoto || method == .mesh) && ProcessInfo.processInfo.environment["AQ_PUFFER_STUB"] != "cut" {
            // round 3: on the mesh the fans grow from the mesh's own flank (it is fuller than the ring outline the
            // hinge was set on; the fans were inside the body, seen only through round 2's cut-out)
            var mz: Float = 0
            for q in b.pos where abs((0.5 - q.x) - ps.pecHinge.x) < 0.012 && abs(q.y - ps.pecHinge.y) < 0.015 { mz = max(mz, abs(q.z)) }
            if mz > 0 { pecZ = mz + 0.01; c.pecHinge.z = pecZ }
        }
        pectorals(ps, hingeZ: pecZ, into: &b)
        // (motion 3 round 2: the fins denser and a darker olive with their rays, so they read against the green skin and the
        // dark water; they were 0.4 to 0.17 alpha in pale grey, transparent smudges at couch distance)
        mats["pecs"] = finMaterial(PufferSkin.fin(rays: 11, baseAlpha: 0.88, tipAlpha: 0.6, membrane: SIMD3(0.4, 0.41, 0.28)), c, part: .pectoral, medium: medium)
        if ProcessInfo.processInfo.environment["AQ_PUFFER_SPINES"] != "off", let bodyIdx = b.parts.first(where: { $0.1 == "body" })?.2 {
            // owner, round 4: "it's actual little spikes that come out" (Puffer/PufferModel.spines)
            spines(from: bodyIdx, eye: c.eye, into: &b)
            mats["spines"] = spineMaterial(c, medium: medium)
        }
        eyes(SIMD3(c.eye.x, c.eye.y, c.eye.z), radius: c.eye.w, into: &b)
        let eyeTex = PufferSkin.eye()
        for n in ["eyeR", "eyeL"] { mats[n] = eyeMaterial(eyeTex, c, medium: medium, name: n) }
        for n in ["corneaR", "corneaL"] { mats[n] = corneaMaterial(c, name: n) }
        if let hide = ProcessInfo.processInfo.environment["AQ_FISH_HIDE"] {
            for k in hide.split(separator: ",") { for (n, m) in mats where n.hasPrefix(String(k)) { m.colorBufferWriteMask = []; m.writesToDepthBuffer = false } }
        }
        let g = b.geometry(materials: mats)
        g.name = "fish.puffer.\(method.rawValue)"
        print(String(format: "puffer %@: %d vertices, %d elements, built in %.2f s", method.rawValue, b.pos.count, b.parts.count, Date().timeIntervalSince(t0)))
        let t = PufferTemplate(method: method, geometry: g, constants: c, eyeSH: SIMD2(c.eye.x, c.eye.y), eyeZ: c.eye.z)
        cache[key] = t
        return t
    }

    static func surfaceZ(_ o: FishOutline, _ pw: SIMD3<Float>, s: Float, h: Float) -> Float {
        var best: Float = 0, bd: Float = 1
        for i in 0...400 {
            let a = PufferSkin.section(o, pw, s, Float(i) / 400 * .pi)
            if abs(a.x - h) < bd { bd = abs(a.x - h); best = a.y }
        }
        return best
    }

    // MARK: geometry

    /// A paddle fin as two single-sided sheets (each lit from its own side). UV: the grid (t, r) for a
    /// painted fin, or the side plate for the photo's own fin (its matte gives the shape; `grow` makes
    /// the sheet a little larger than the fin so the matte, not the grid, is the edge).
    static func paddle(_ f: PufferFinSpec, _ o: FishOutline, uvPlate: FishPlate?, grow: Float, nt: Int = 16, nr: Int = 9,
                       into b: inout FishMeshBuilder, name: String = "fins") {
        func base(_ t: Float) -> SIMD2<Float> {
            var p = simd_mix(f.base0, f.base1, SIMD2(repeating: t))
            if f.followBody { p.y = f.kind == .dorsal ? o.top(p.x) + p.y : -o.bottom(p.x) + p.y }
            return p
        }
        func tip(_ t: Float) -> SIMD2<Float> {
            let l0 = 2 * (t - 0.5) * (t - 1), l1 = -4 * t * (t - 1), l2 = 2 * t * (t - 0.5)
            return f.tip0 * l0 + f.tipMid * l1 + f.tip1 * l2
        }
        var p = [SIMD3<Float>](), uv = [SIMD2<Float>]()
        for i in 0...nt {
            let t = Float(i) / Float(nt)
            let b0 = base(t), t1 = b0 + (tip(t) - b0) * grow
            for j in 0...nr {
                let r = Float(j) / Float(nr)
                let q = simd_mix(b0, t1, SIMD2(repeating: r))
                p.append(SIMD3(0.5 - q.x, q.y, 0))
                if let pl = uvPlate { uv.append(pl.uv(s: q.x, h: q.y, bodyFrac: o.bodyFrac)) } else { uv.append(SIMD2(t, r / grow)) }
            }
        }
        var front = [UInt32](), back = [UInt32]()
        let R = nr + 1
        for i in 0..<nt {
            for j in 0..<nr {
                let a = UInt32(i * R + j), bb = a + UInt32(R), c = bb + 1, d = a + 1
                front += [a, bb, d, d, bb, c]
                back += [a, d, bb, d, c, bb]
            }
        }
        let nf = AQGeometry.normals(p, front)
        b.add(.medianFin, name, positions: p, normals: nf, uvs: uv, indices: front)
        b.add(.medianFin, name, positions: p, normals: nf.map { -$0 }, uvs: uv, indices: back)
    }

    /// The pectoral fans, built folded back along the flank in a vertical plane: a short vertical base
    /// at the hinge, rays fanning back from it, longest in the middle. UV (t from the lower ray, r out).
    static func pectorals(_ ps: PufferSpec, hingeZ: Float, into b: inout FishMeshBuilder) {
        let NA = 18, nr = 8
        for side: Float in [1, -1] {
            var p = [SIMD3<Float>](), uv = [SIMD2<Float>]()
            let H = SIMD3<Float>(0.5 - ps.pecHinge.x, ps.pecHinge.y, side * hingeZ)
            for i in 0...NA {
                let t = Float(i) / Float(NA)
                let a = (t - 0.5) * ps.pecSpread
                let len = ps.pecLength * (0.62 + 0.38 * cos((t * 2 - 1) * Float.pi / 2)) * (1 + 0.1 * (t - 0.5))
                let B = H + SIMD3(0, (t - 0.5) * ps.pecBase, 0)
                for j in 0...nr {
                    let r = Float(j) / Float(nr)
                    // the membrane bows outward a little between the base and the edge
                    let bow = sin(r * .pi) * 0.006
                    p.append(B + SIMD3(-cos(a) * len * r, sin(a) * len * r, side * bow))
                    uv.append(SIMD2(t, r))
                }
            }
            var front = [UInt32](), back = [UInt32]()
            let R = nr + 1
            for i in 0..<NA {
                for j in 0..<nr {
                    let a = UInt32(i * R + j), bb = a + UInt32(R), c = bb + 1, d = a + 1
                    front += [a, bb, d, d, bb, c]
                    back += [a, d, bb, d, c, bb]
                }
            }
            let n = AQGeometry.normals(p, front)
            b.add(.pectoral, "pecs", positions: p, normals: n, uvs: uv, indices: front)
            b.add(.pectoral, "pecs", positions: p, normals: n.map { -$0 }, uvs: uv, indices: back)
        }
    }

    /// Eyeballs (full spheres, the pole looking out; UV a disc, the pole at the centre) and corneas (a
    /// clear cap a little proud of the ball).
    static func eyes(_ e: SIMD3<Float>, radius R: Float, into b: inout FishMeshBuilder) {
        for side: Float in [1, -1] {
            let C = SIMD3<Float>(0.5 - e.x, e.y, side * e.z)
            for (name, scale, maxTh, rings) in [(side > 0 ? "eyeR" : "eyeL", Float(1), Float.pi, 18),
                                                (side > 0 ? "corneaR" : "corneaL", Float(1.035), Float(1.0), 10)] {
                let seg = 28
                var p = [SIMD3<Float>](), n = [SIMD3<Float>](), uv = [SIMD2<Float>](), idx = [UInt32]()
                for j in 0...rings {
                    let th = Float(j) / Float(rings) * maxTh
                    for i in 0...seg {
                        let ph = Float(i) / Float(seg) * 2 * .pi
                        let d = SIMD3<Float>(sin(th) * cos(ph), sin(th) * sin(ph), cos(th) * side)
                        // the cornea bulges a little more at its centre
                        let r = R * scale * (name.hasPrefix("cornea") ? (1 + 0.05 * cos(th)) : 1)
                        p.append(C + d * r)
                        n.append(d)
                        let rr = th / Float.pi
                        uv.append(SIMD2(0.5 + 0.5 * rr * cos(ph), 0.5 + 0.5 * rr * sin(ph) * side))
                    }
                }
                for j in 0..<rings {
                    for i in 0..<seg {
                        let a = UInt32(j * (seg + 1) + i), bb = a + UInt32(seg + 1), c = bb + 1, d = a + 1
                        idx += side > 0 ? [a, bb, d, d, bb, c] : [a, d, bb, d, c, bb]
                    }
                }
                b.add(.eye, name, positions: p, normals: n, uvs: uv, indices: idx)
            }
        }
    }

    // MARK: materials

    /// Owner, round 4: a few hundred short spines over the body (not the snout, the eyes or the tail), each a thin
    /// three-sided spike whose base sits just under the skin at a body vertex. The tip carries uv.y 4 and the base uv.y
    /// 3 (the body shader stands them up only when inflated; deflated they are collapsed and hidden under the skin),
    /// uv.x the spine's own length (a little variation, longer on the belly and flanks).
    static func spines(from idx: [UInt32], eye: SIMD4<Float>, into b: inout FishMeshBuilder) {
        let verts = Array(Set(idx)).sorted()
        var rng = AquariumRandom(seed: 4242)
        var pos = [SIMD3<Float>](), nrm = [SIMD3<Float>](), uv = [SIMD2<Float>](), tri = [UInt32]()
        let eyeR = SIMD3<Float>(0.5 - eye.x, eye.y, eye.z), eyeL = SIMD3<Float>(0.5 - eye.x, eye.y, -eye.z)
        var placed = [SIMD3<Float>]()
        for v in verts {
            let q = b.pos[Int(v)], n = simd_normalize(b.nrm[Int(v)])
            let s0 = 0.5 - q.x
            guard s0 > 0.1 && s0 < 0.8, rng.unit() < 0.6 else { continue }
            guard simd_length(q - eyeR) > eye.w * 2.2, simd_length(q - eyeL) > eye.w * 2.2 else { continue }
            if placed.contains(where: { simd_length($0 - q) < 0.017 }) { continue }
            placed.append(q)
            let belly: Float = n.y < 0 ? 1 : 0.75
            let len = (0.026 + 0.016 * rng.unit()) * belly
            let t1 = simd_normalize(simd_cross(n, abs(n.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
            let t2 = simd_cross(n, t1)
            let c = q - n * 0.004
            let r: Float = 0.0016
            let base = UInt32(pos.count)
            for k in 0..<3 {
                let a = Float(k) / 3 * 2 * .pi
                pos.append(c + (t1 * cos(a) + t2 * sin(a)) * r); nrm.append(simd_normalize(t1 * cos(a) + t2 * sin(a) + n * 0.3))
                uv.append(SIMD2(len, 3))
            }
            pos.append(c); nrm.append(n); uv.append(SIMD2(len, 4))
            tri += [base, base + 1, base + 3, base + 1, base + 2, base + 3, base + 2, base, base + 3]
        }
        b.add(.body, "spines", positions: pos, normals: nrm, uvs: uv, indices: tri)
    }

    static func spineMaterial(_ c: PufferShaderConstants, medium: AquariumMedium) -> SCNMaterial {
        let m = SCNMaterial()
        m.name = "spines"
        m.lightingModel = .physicallyBased
        m.diffuse.contents = AQColor.aq(0.78, 0.74, 0.58)
        m.roughness.contents = NSNumber(value: 0.35)
        m.isDoubleSided = true
        medium.apply(to: m, extra: [.geometry: PufferShader.geometry(c, part: .body, tangent: false), .surface: """
        #pragma body
        float st = clamp(_surface.diffuseTexcoord.y - 3.0, 0.0, 1.0);
        // darker root (the skin's olive) to a pale, translucent tip with a soft highlight
        _surface.diffuse.rgb = mix(float3(0.42, 0.38, 0.2), float3(0.9, 0.87, 0.74), smoothstep(0.1, 0.9, st));
        _surface.emission.rgb += float3(0.1, 0.1, 0.085) * pow(st, 4.0);
        """])
        m.setValue(NSNumber(value: 0), forKey: "pf_inflate")
        return m
    }

    static func skinMaterial(_ albedo: Any?, _ normal: Any?, _ c: PufferShaderConstants, medium: AquariumMedium, normalIntensity: CGFloat) -> SCNMaterial {
        let m = SCNMaterial()
        m.name = "body"
        m.lightingModel = .physicallyBased
        m.diffuse.contents = albedo
        m.diffuse.mipFilter = .linear
        m.diffuse.wrapT = .repeat
        m.normal.contents = normal
        m.normal.intensity = normalIntensity
        m.normal.wrapT = .repeat
        m.roughness.contents = NSNumber(value: 0.5)
        m.metalness.contents = NSNumber(value: 0.0)
        m.clearCoat.contents = NSNumber(value: 0.16)
        m.clearCoatRoughness.contents = NSNumber(value: 0.38)
        medium.apply(to: m, extra: [.geometry: PufferShader.geometry(c, part: .body, tangent: normal != nil),
                                    .surface: PufferShader.skinSurface(c)])
        m.setValue(NSNumber(value: 0), forKey: "pf_inflate")
        m.setValue(NSNumber(value: 0), forKey: "pf_spines")
        m.setValue(NSNumber(value: 0.32), forKey: "pf_velvet")
        return m
    }

    static func finMaterial(_ tex: Any?, _ c: PufferShaderConstants, part: PufferPart, medium: AquariumMedium, clampUV: Bool = false) -> SCNMaterial {
        let m = SCNMaterial()
        m.name = part == .pectoral ? "pecs" : "fins"   // (the uniforms do not depend on it)
        m.lightingModel = .physicallyBased
        m.diffuse.contents = tex
        m.diffuse.mipFilter = .linear
        if clampUV { m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp }
        m.roughness.contents = NSNumber(value: 0.6)
        m.metalness.contents = NSNumber(value: 0)
        m.blendMode = .alpha
        m.transparencyMode = .aOne
        m.writesToDepthBuffer = false
        m.isDoubleSided = false
        medium.apply(to: m, fragment: FishSwimShader.translucentFragment,
                     extra: [.geometry: PufferShader.geometry(c, part: part, tangent: false), .surface: FishSwimShader.finSurface])
        m.setValue(NSNumber(value: 0.3), forKey: "fs_backlit")
        return m
    }

    static func eyeMaterial(_ tex: Any?, _ c: PufferShaderConstants, medium: AquariumMedium, name: String) -> SCNMaterial {
        let m = SCNMaterial()
        m.name = name
        m.lightingModel = .physicallyBased
        m.diffuse.contents = tex
        m.diffuse.mipFilter = .linear
        // glossy over the iris, matte skin beyond it (the lid side of the ball)
        m.roughness.contents = PufferSkin.eyeRoughness()
        m.metalness.contents = NSNumber(value: 0.0)
        medium.apply(to: m, extra: [.geometry: PufferShader.geometry(c, part: .eye, tangent: false)])
        return m
    }

    static func corneaMaterial(_ c: PufferShaderConstants, name: String) -> SCNMaterial {
        let m = SCNMaterial()
        m.name = name
        // unlit and additive: only what the surface modifier writes (the glint and a faint rim)
        m.lightingModel = .constant
        m.diffuse.contents = AQColor.black
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.shaderModifiers = [.geometry: PufferShader.geometry(c, part: .eye, tangent: false), .surface: PufferShader.corneaSurface]
        m.setValue(NSNumber(value: 1.0), forKey: "pf_glint")
        return m
    }
}

/// Uniforms for one puffer, set on its own material copies; each eye's materials get that eye's turn.
struct PufferUniforms {
    var wave = SIMD4<Float>(0, 0, 5.7, 0.9)
    var bend = SIMD4<Float>(0, 0, 0, 0.2)
    var fins = SIMD4<Float>(1.2, 1.2, 0, 0)
    var fin = SIMD4<Float>(0.15, 0, 0, 0)
    var pec = SIMD4<Float>(0, 0, 0.2, 0.2)
    var eyeR = SIMD2<Float>(0.1, 0), eyeL = SIMD2<Float>(0.1, 0)
    var inflate: Float = 0
    var spines: Float = 0

    func apply(to g: SCNGeometry) {
        let w = NSValue(scnVector4: SCNVector4(wave)), b = NSValue(scnVector4: SCNVector4(bend))
        let f = NSValue(scnVector4: SCNVector4(fins)), fi = NSValue(scnVector4: SCNVector4(fin)), pe = NSValue(scnVector4: SCNVector4(pec))
        let lifeR = NSValue(scnVector4: SCNVector4(SIMD4(eyeR.x, eyeR.y, inflate, 0)))
        let lifeL = NSValue(scnVector4: SCNVector4(SIMD4(eyeL.x, eyeL.y, inflate, 0)))
        let life0 = NSValue(scnVector4: SCNVector4(SIMD4(0, 0, inflate, 0)))
        for m in g.materials {
            m.setValue(w, forKey: "fs_wave")
            m.setValue(b, forKey: "fs_bend")
            m.setValue(f, forKey: "fs_fins")
            m.setValue(fi, forKey: "pf_fin")
            m.setValue(pe, forKey: "pf_pec")
            let n = m.name ?? ""
            m.setValue(n.hasSuffix("R") && (n.hasPrefix("eye") || n.hasPrefix("cornea")) ? lifeR
                       : (n.hasSuffix("L") && (n.hasPrefix("eye") || n.hasPrefix("cornea")) ? lifeL : life0), forKey: "fs_life")
            if n == "body" || n == "patch" {
                m.setValue(NSNumber(value: inflate), forKey: "pf_inflate")
                m.setValue(NSNumber(value: spines), forKey: "pf_spines")
            }
        }
    }
}
