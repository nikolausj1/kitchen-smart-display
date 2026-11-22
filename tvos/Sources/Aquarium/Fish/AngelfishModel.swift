import Foundation
import SceneKit
import CoreGraphics
import simd

// The angelfish built three ways (FishTemplate.make hands sculling species to `makeScull`):
//
// A. the ring body from the hand-read disc outline, skin painted in code (silver, fine scales, the
//    four black bars and the tail-base bar, the golden brow), painted rayed fins in one atlas
//    (one draw call), built eyes with the red iris;
// B. the same ring body with the photo plates baked on; dorsal, anal and caudal fins cut from the side
//    photo, translucent where the photo's membrane is pale and dense where its rays and streaks are dark;
//    pectorals from the top photo;
// C. the Meshy mesh with its PBR maps: translucent, flexible fins, the splayed ventral filaments as
//    their own part pulled in toward the midline, and built eyes over the painted ones.
// All three: the silver sheen surface (FishScullShader.silverSurface), procedural ventral filaments
// (A, B) swung by the shader, the water medium, caustics and shadows from the key light, the mirrors.

extension FishTemplate {
    private static var scullCache: [String: FishTemplate] = [:]

    static func makeScull(_ sp: FishSpecies, method: FishMethod, scene: AquariumScene) -> FishTemplate? {
        // round 4: the .appleTV preset takes the species' cheaper mesh where it ships one (the discus)
        let tv = FishDetail.useTVLevel(sp.id, scene: scene) ? AquariumFishAssets.info(sp.id)?.mesh?.tv : nil   // (fishlook: FishDetail.fullOnTV)
        let key = "\(sp.id).\(method.rawValue).\(ObjectIdentifier(scene).hashValue)" + (tv != nil ? ".tv" : "")
        if let t = scullCache[key] { return t }
        guard let sc = sp.scull, let info = AquariumFishAssets.info(sp.id) else {
            print("FishTemplate: no assets for \(sp.id)")
            return nil
        }
        let o = FishOutline(info)
        let bf = o.bodyFrac
        var c = FishShaderConstants(bodyFrac: bf, e0: sp.waveE0, pivot: sp.pivot, gillS: sp.gillS, mouthS: sp.mouthS, eye: sp.eye,
                                    pecHinge: sp.pectoral.hinge, pecRest: 0, pecScale: 1, tailFlatten: 1,
                                    dorsalBase: 1, analBase: -1)
        c.scull = FishScullConstants(outline: o, spec: sc, mesh: method == .mesh || method == .meshPhoto)
        var b = FishMeshBuilder()
        var mats = [String: SCNMaterial]()
        let medium = scene.medium
        let env = ProcessInfo.processInfo.environment

        switch method {
        case .procedural, .photo:
            FishGeometry.body(o, sp: sp, into: &b)
            FishGeometry.eyes(sp.eye, into: &b, name: "eyes")
            if method == .procedural {
                let skin = AngelfishPainter.body()
                mats["body"] = silverSkin(skin.albedo, skin.normal, c, medium: medium, sheen: 0.4, mirror: 0.55, scene: scene)
                // dorsal, anal, caudal in one atlas (one draw call)
                for (i, f) in sp.fins.enumerated() {
                    var tmp = FishMeshBuilder()
                    FishGeometry.fin(f, o, uvMode: .grid, into: &tmp, name: "fins")
                    let n = Float(sp.fins.count)
                    let uv = tmp.uv.map { SIMD2((Float(i) + 0.03 + $0.x * 0.94) / n, $0.y) }
                    for part in tmp.parts {
                        b.add(.medianFin, "fins", positions: tmp.pos, normals: tmp.nrm, uvs: uv, indices: part.2)
                    }
                }
                mats["fins"] = finMat(AngelfishPainter.finAtlas(sp.fins), c, part: .medianFin, medium: medium, backlit: 0.42)
                FishGeometry.pectorals(sp.pectoral, uvMode: .grid, into: &b, name: "pecs")
                mats["pecs"] = finMat(AngelfishPainter.pectoral(), c, part: .pectoral, medium: medium, backlit: 0.3)
            } else {
                guard let side = AquariumFishAssets.image(sp.id, info.side.image), let top = AquariumFishAssets.image(sp.id, info.top.image) else { return nil }
                let alb = FishPhotoSkin.bakeBody(info, o, sp: sp, side: side, top: top, width: 1024, height: 1024)
                let bm = silverSkin(alb, FishSkinPainter.scaleNormal(width: 1024, height: 1024, nu: 64, nv: 90, headU: 0.3), c,
                                    medium: medium, sheen: 0.9, mirror: 0.8, scene: scene)
                bm.normal.intensity = 0.25
                mats["body"] = bm
                for f in sp.fins {
                    FishGeometry.fin(f, o, uvMode: .sidePlate(info.side, bf), grow: 1.1, into: &b, name: "fins")
                }
                mats["fins"] = finMat(AngelfishPainter.photoFinPlate(side), c, part: .medianFin, medium: medium, backlit: 0.42, clampUV: true)
                FishGeometry.pectorals(sp.pectoral, uvMode: .topPlate(info.top, bf, 1.25), grow: 1.2, into: &b, name: "pecs")
                mats["pecs"] = finMat(FishPhotoSkin.finPlate(top, alphaGain: 0.4), c, part: .pectoral, medium: medium, backlit: 0.3, clampUV: true)
            }
            AngelfishGeometry.ventrals(sc, into: &b, name: "vents")
            mats["vents"] = finMat(AngelfishPainter.filament(), c, part: .ventral, medium: medium, backlit: 0.35)
            mats["eyes"] = eyeMat(c, medium: medium)
        case .mesh, .meshPhoto:
            guard let mi = info.mesh, let md = AquariumFishAssets.mesh(sp.id, file: tv?.file) else { return nil }
            if let h = tv?.hinge ?? mi.hinge { c.pecHinge = SIMD3(0.5 - h[0], h[1], abs(h[2])) }
            c.pecRest = tv?.pecRestAngle ?? mi.pecRestAngle
            c.pecScale = sp.meshPecScale
            c.tailFlatten = sp.meshTailFlatten
            let names = ["body", "fins", "pecs", "vents"]
            let parts: [FishShaderPart] = [.body, .medianFin, .pectoral, .ventral]
            b.pos = md.positions; b.nrm = md.normals; b.uv = md.uvs
            for (gi, var idx) in md.groups.enumerated() where gi < 4 && !idx.isEmpty {
                if gi == 3 && sc.meshProceduralVentrals { continue }
                if env["AQ_SCULL_DROP"] == "g\(gi)" { continue }
                if gi < 3 && sc.meshProceduralVentrals {
                    // the generated pelvic stubs under the throat (spiky fans beside the threads) go too
                    var keep = [UInt32](); keep.reserveCapacity(idx.count)
                    var k = 0
                    while k + 2 < idx.count {
                        let t3 = [idx[k], idx[k + 1], idx[k + 2]]
                        let cen = (b.pos[Int(t3[0])] + b.pos[Int(t3[1])] + b.pos[Int(t3[2])]) / 3
                        let lowY = gi == 0 ? Float(ProcessInfo.processInfo.environment["AQ_LOWY"].flatMap { Float($0) } ?? -0.035) : Float(-0.01)
                        if !((0.5 - cen.x) < 0.3 && cen.y < lowY) { keep += t3 }
                        k += 3
                    }
                    idx = keep
                }
                if gi < 2, let st = sc.meshStubCut {
                    // round 4 (the gourami's pale stub at the feeler root): thin triangles hanging below the belly
                    // line between st.x and st.y of the length (the generated pelvic spine), where the belly line is the
                    // lowest flank vertex well off the midline in that stretch
                    var line: Float = 1
                    for v in Set(idx) {
                        let q = b.pos[Int(v)], sv = 0.5 - q.x
                        if sv > st.x && sv < st.y && abs(q.z) > 0.02 { line = min(line, q.y) }
                    }
                    var keep = [UInt32](); keep.reserveCapacity(idx.count)
                    var k = 0
                    while k + 2 < idx.count {
                        let t3 = [idx[k], idx[k + 1], idx[k + 2]]
                        let cen = (b.pos[Int(t3[0])] + b.pos[Int(t3[1])] + b.pos[Int(t3[2])]) / 3
                        let sv = 0.5 - cen.x
                        if !(sv > st.x && sv < st.y && cen.y < line - 0.008 && abs(cen.z) < 0.02) { keep += t3 }
                        k += 3
                    }
                    idx = keep
                }
                if env["AQ_SCULL_DBG"] != nil {
                    var mn: Float = 1, cnt = 0
                    for v in Set(idx) { let q = b.pos[Int(v)]; if 0.5 - q.x < 0.3 { mn = min(mn, q.y); if q.y < -0.05 { cnt += 1 } } }
                    print("scull \(sp.id) group \(gi): \(idx.count / 3) tris, front third min y \(mn), below -0.05: \(cnt)")
                }
                b.parts.append((parts[gi], names[gi], idx))
            }
            if sc.meshProceduralVentrals {
                var vs = sc
                vs.ventralRoot = sc.meshVentralRoot; vs.ventralTip = sc.meshVentralTip
                AngelfishGeometry.ventrals(vs, into: &b, name: "vents")
            }
            let alb = AquariumFishAssets.image(sp.id, tv?.albedo ?? mi.albedo)
            // (silverdollar round 2: a TV level may ship its own normal map, fish.json mesh.tv.normal)
            let nrm = tv == nil ? AquariumFishAssets.image(sp.id, mi.normal) : tv?.normal.flatMap { AquariumFishAssets.image(sp.id, $0) }
            let orm = tv == nil ? AquariumFishAssets.image(sp.id, mi.orm) : nil
            let finTex = tv == nil ? mi.finAlbedo : tv?.finAlbedo
            let body = silverSkin(alb, nrm, c, medium: medium, sheen: sc.silverSheen, mirror: sc.silverMirror, metal: sc.silverMetal,
                                  scales: sc.silverScales, scene: scene)
            body.roughness.contents = orm ?? NSNumber(value: 0.45); body.roughness.textureComponents = .green
            body.normal.intensity = CGFloat(sc.meshNormalIntensity)
            mats["body"] = body
            if !sc.meshFinSkin, let fa = finTex, let ft = AquariumFishAssets.image(sp.id, fa) {
                // round 3 (the angelfish): the translucent membranes with soft edges from the texture alpha (the
                // generated rims were saw-toothed at 1.8x)
                mats["fins"] = meshFin(ft, c, part: .medianFin, medium: medium, opacity: sc.meshFinOpacity, backlit: sc.meshFinBacklit)
                if sc.meshFinPigment > 0 { mats["fins"]?.setValue(NSNumber(value: sc.meshFinPigment), forKey: "fs_bright") }
            } else if let fa = finTex, let ft = AquariumFishAssets.image(sp.id, fa) {
                // round 3 (the gourami): the fins in the body's own silvery skin (no seam where the fin was split
                // from the flank), with soft edges from the texture alpha
                let fm = silverSkin(ft, nrm, c, medium: medium, sheen: sc.silverSheen, mirror: sc.silverMirror, part: .medianFin, metal: sc.silverMetal, scene: scene)
                fm.normal.intensity = CGFloat(sc.meshNormalIntensity)
                fm.roughness.contents = orm ?? NSNumber(value: 0.45); fm.roughness.textureComponents = .green
                fm.blendMode = .alpha
                fm.transparencyMode = .aOne
                fm.isDoubleSided = true
                fm.transparency = CGFloat(sc.meshFinOpacity)
                mats["fins"] = fm
            } else {
                mats["fins"] = meshFin(alb, c, part: .medianFin, medium: medium, opacity: sc.meshFinOpacity, backlit: 0.42)
            }
            mats["pecs"] = meshFin(alb, c, part: .pectoral, medium: medium, opacity: sc.meshPecOpacity, backlit: 0.2)
            if sc.meshFinPigment > 0 { mats["pecs"]?.setValue(NSNumber(value: sc.meshFinPigment), forKey: "fs_bright") }
            if sc.meshProceduralVentrals {
                let vm = finMat(AngelfishPainter.filament(), c, part: .ventral, medium: medium, backlit: 0.35)
                vm.multiply.contents = AQColor.aq(CGFloat(sc.ventralTint.x), CGFloat(sc.ventralTint.y), CGFloat(sc.ventralTint.z))
                mats["vents"] = vm
            } else {
                mats["vents"] = meshFin(alb, c, part: .ventral, medium: medium, opacity: 0.75, backlit: 0.35)
            }
            if env["AQ_ANGEL_MESH_EYES"] != "painted" && env["AQ_FISH_EYES"] != "painted" && (sc.meshBuiltEyes || mi.eye != nil) {
                // built eyes over the painted ones: a wet, glinting eye that turns (the bake's eyes read dead)
                // (round 4: placed on the eye measured on the mesh where fish.json has one, measure_mesh_eye.py; the
                // gourami's hand-placed one had sat off the head)
                var e = sc.meshEye
                e.z += 0.004
                if let me = tv?.eye ?? mi.eye, me.count >= 4 { e = FishTemplate.meshEyeCentre(me, scale: sp.eyeScale, bulge: sp.eyeBulge) }
                let v0 = b.pos.count
                FishGeometry.eyes(e, into: &b, name: "eyes")
                var ce = c; ce.eye = e
                if env["AQ_FISH_MERGE"] != "0", let old = mats["body"] {
                    // draw calls (the pairs): the eyes join the body's element (u + 2) and its material paints them
                    for k in v0..<b.uv.count { b.uv[k].x += 2 }
                    if let ei = b.parts.firstIndex(where: { $0.1 == "eyes" }), let bi = b.parts.firstIndex(where: { $0.1 == "body" }) {
                        b.parts[bi].2 += b.parts[ei].2
                        b.parts.remove(at: ei)
                    }
                    let angel = FishEyeLook(inner: SIMD3(0.62, 0.5, 0.3), outer: SIMD3(0.4, 0.09, 0.05), upper: SIMD3(0.5, 0.1, 0.05))
                    let base = sc.meshEyeLook ?? angel
                    let look = mi.eye != nil ? FishTemplate.meshEyeLook(base, bulge: sp.eyeBulge) : base
                    let bm = silverSkin(old.diffuse.contents, old.normal.contents, ce, medium: medium, sheen: sc.silverSheen, mirror: sc.silverMirror, eyes: look, metal: sc.silverMetal,
                                        scales: sc.silverScales, scene: scene)
                    bm.roughness.contents = old.roughness.contents; bm.roughness.textureComponents = old.roughness.textureComponents
                    bm.normal.intensity = old.normal.intensity
                    bm.diffuse.wrapS = .repeat; bm.normal.wrapS = .repeat; bm.roughness.wrapS = .repeat
                    mats["body"] = bm
                } else {
                    let em = eyeMat(ce, medium: medium)
                    if let look = sc.meshEyeLook {
                        em.diffuse.contents = FishEyePainter.eye(mi.eye != nil ? FishTemplate.meshEyeLook(look, bulge: sp.eyeBulge) : look)
                    }
                    mats["eyes"] = em
                }
            }
        }
        if let hide = env["AQ_FISH_HIDE"] {
            for k in hide.split(separator: ",") { for (n, m) in mats where n.hasPrefix(String(k)) { m.transparency = 0; m.writesToDepthBuffer = false } }
        }
        // fishlook: the generated fins' rims fade out over the last 0.02 of a length (FishFinEdge)
        var rim: [SIMD2<Float>]? = nil
        if method == .mesh || method == .meshPhoto {
            FishDetail.smoothBody(&b)
            rim = FishFinEdge.soften(&b, fins: ["fins", "pecs"])
            if rim != nil { for n in ["fins", "pecs"] { if let m = mats[n] { FishFinEdge.apply(to: m) } } }
        }
        let g = FishFinEdge.geometry(b, materials: mats, uv2: rim)
        g.name = "fish.\(sp.id).\(method.rawValue)"
        let t = FishTemplate(species: sp, method: method, geometry: g, constants: c)
        scullCache[key] = t
        return t
    }

    static func silverSkin(_ albedo: Any?, _ normal: Any?, _ c: FishShaderConstants, medium: AquariumMedium, sheen: Float, mirror: Float,
                           part: FishShaderPart = .body, eyes: FishEyeLook? = nil, metal: Float = 0.5,
                           scales: SIMD3<Float>? = nil, scene: AquariumScene? = nil) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = albedo
        m.diffuse.mipFilter = .linear
        m.diffuse.wrapT = .repeat
        m.normal.contents = normal
        m.normal.intensity = 0.4
        m.normal.wrapT = .repeat
        m.roughness.contents = NSNumber(value: 0.38)
        m.metalness.contents = NSNumber(value: 0.05)
        m.clearCoat.contents = NSNumber(value: 0.35)
        m.clearCoatRoughness.contents = NSNumber(value: 0.18)
        // (silverdollar round 2) `scales` (base, band, flash): the scale mirror (FishScullShader.silverScaleSurface) in
        // place of the sky lobe; the normal map carries a tilt per scale
        let cau = scene.map { FishSkinLight.causticsOn($0) } ?? false
        let surf0 = scales == nil ? FishScullShader.silverSurface : FishScullShader.silverScaleSurface
        let surf = scene != nil ? FishSkinLight.inject(surf0, caustics: cau) : surf0   // fishlook: the tank's light on the skin
        if scales != nil {
            m.normal.mipFilter = .linear   // (.none: the scale tilts aliased into grit at 1080p)
            // a soft, low coat: a sharp one lit single tilted texels as white glitter
            m.clearCoat.contents = NSNumber(value: 0.12)
            m.clearCoatRoughness.contents = NSNumber(value: 0.32)
        }
        medium.apply(to: m, extra: [.geometry: FishSwimShader.geometry(c, part: part, alt: eyes != nil ? .eye : nil, tangent: normal != nil),
                                    .surface: eyes.map { surf + "\n" + FishTemplate.mergedEyeSurface($0) } ?? surf])
        if let s = scales {
            m.setValue(NSNumber(value: s.x), forKey: "fs_base")
            m.setValue(NSNumber(value: s.y), forKey: "fs_band")
            m.setValue(NSNumber(value: s.z), forKey: "fs_flash")
        }
        m.setValue(NSNumber(value: sheen), forKey: "fs_sheen")
        m.setValue(NSNumber(value: mirror), forKey: "fs_mirror")
        m.setValue(NSNumber(value: metal), forKey: "fs_metal")
        if let scene {
            FishSkinLight.bind(m, scene: scene, caustics: cau)
            // the silver sheen's sky lobe is emission: shaded with the body, so the belly is not self-lit (Cardinal Stream's
            // angelfish read as printed cardboard, evenly bright back to belly)
            if sheen > 0 { m.setValue(NSNumber(value: 0.35), forKey: "fs_glowShade") }
        }
        return m
    }

    /// Translucent fin: like `finMaterial`, with the membrane surface (FishScullShader.membraneSurface).
    static func finMat(_ tex: Any?, _ c: FishShaderConstants, part: FishShaderPart, medium: AquariumMedium, backlit: Float, clampUV: Bool = false) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = tex
        m.diffuse.mipFilter = .linear
        if clampUV { m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp }
        m.roughness.contents = NSNumber(value: part == .pectoral ? 0.7 : 0.45)
        m.metalness.contents = NSNumber(value: 0)
        m.blendMode = .alpha
        m.transparencyMode = .aOne
        m.writesToDepthBuffer = false
        m.isDoubleSided = false
        medium.apply(to: m, fragment: FishSwimShader.translucentFragment,
                     extra: [.geometry: FishSwimShader.geometry(c, part: part, tangent: false), .surface: FishScullShader.membraneSurface])
        m.setValue(NSNumber(value: backlit), forKey: "fs_backlit")
        return m
    }

    static func meshFin(_ tex: Any?, _ c: FishShaderConstants, part: FishShaderPart, medium: AquariumMedium, opacity: Float, backlit: Float) -> SCNMaterial {
        let m = finMat(tex, c, part: part, medium: medium, backlit: backlit)
        m.transparency = CGFloat(opacity)
        m.isDoubleSided = true
        return m
    }

    static func eyeMat(_ c: FishShaderConstants, medium: AquariumMedium) -> SCNMaterial {
        let m = eyeMaterial(c, medium: medium)
        m.diffuse.contents = AngelfishPainter.eye()
        return m
    }
}

enum AngelfishGeometry {
    /// Two ventral filaments from the pelvic base: a short fin membrane narrowing fast into a long ray,
    /// curving down and back, a little apart (one each side). UV: u along (0 root ... 1 tip), v across.
    static func ventrals(_ sc: FishScullSpec, into b: inout FishMeshBuilder, name: String) {
        let R = sc.ventralRoot, T = sc.ventralTip
        let C = R + sc.ventralBend                 // control point: drops first, then trails back
        let nt = 40
        for side: Float in [1, -1] {
            var p = [SIMD3<Float>](), uv = [SIMD2<Float>]()
            // the two filaments are not quite twins
            let tip = T + (side > 0 ? SIMD2<Float>(0, 0) : SIMD2<Float>(0.05, -0.01))
            for i in 0...nt {
                let t = Float(i) / Float(nt)
                let a = (1 - t) * (1 - t), bb = 2 * (1 - t) * t, cc = t * t
                let q = R * a + C * bb + tip * cc
                let dq = 2 * (1 - t) * (C - R) + 2 * t * (tip - C)
                let tg = simd_normalize(dq)
                let nrm = SIMD2<Float>(-tg.y, tg.x)
                let w = sc.ventralWidth * (0.12 + sc.ventralRootFlare * pow(1 - min(1, t / 0.32), 1.6)) * (1 - 0.5 * t)
                let z = side * (sc.ventralZ0 + 0.022 * t)
                for j in 0...2 {
                    let v = Float(j) / 2
                    let qq = q + nrm * (v - 0.5) * w
                    p.append(SIMD3(0.5 - qq.x, qq.y, z))
                    uv.append(SIMD2(t, v))
                }
            }
            var front = [UInt32](), back = [UInt32]()
            for i in 0..<nt {
                for j in 0..<2 {
                    let a = UInt32(i * 3 + j), bb = a + 3, c = bb + 1, d = a + 1
                    front += [a, bb, d, d, bb, c]
                    back += [a, d, bb, d, c, bb]
                }
            }
            let n = AQGeometry.normals(p, front)
            b.add(.ventral, name, positions: p, normals: n, uvs: uv, indices: front)
            b.add(.ventral, name, positions: p, normals: n.map { -$0 }, uvs: uv, indices: back)
        }
    }
}

/// Method A textures for the angelfish, and the photo fin plate for method B.
enum AngelfishPainter {
    @inline(__always) static func ss(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t)
    }
    @inline(__always) static func mix3(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }

    /// Body: u = s / bodyFrac (0 nose ... 1 tail base), v around from the dorsal midline (0) by the right flank (0.25).
    static func body(width W: Int = 1024, height H: Int = 1024, seed: UInt32 = 21) -> FishSkinTextures {
        var col = [UInt8](repeating: 255, count: W * H * 4)
        var hgt = [Float](repeating: 0, count: W * H)
        let silver = SIMD3<Float>(0.6, 0.6, 0.585), silverLo = SIMD3<Float>(0.68, 0.68, 0.67)
        let back = SIMD3<Float>(0.52, 0.50, 0.44), brow = SIMD3<Float>(0.62, 0.50, 0.30)
        let bar = SIMD3<Float>(0.035, 0.032, 0.03)
        let nu: Float = 96, nv: Float = 140
        for py in 0..<H {
            let v = (Float(py) + 0.5) / Float(H)
            let c = cos(2 * Float.pi * v)           // 1 at the back, -1 at the belly
            for px in 0..<W {
                let u = (Float(px) + 0.5) / Float(W)
                let n1 = AQNoise.fbm(u * 18, v * 12 + 3, octaves: 3, seed: seed, period: 0) - 0.5
                // base: silver flank, whiter belly, grey-olive back, golden brow on the head
                var rgb = mix3(silverLo, silver, ss(-0.8, 0.2, c))
                rgb = mix3(rgb, back, ss(0.55, 0.95, c) * 0.85)
                rgb = mix3(rgb, brow, ss(0.25, 0.8, c) * (1 - ss(0.22, 0.38, u)) * 0.8)
                // gill cover: a soft darker rim and an iridescent silver plate in front of it
                let gillU = 0.26 + 0.03 * c * c
                let rim = (1 - ss(0.0, 0.012, abs(u - gillU))) * ss(-0.85, -0.2, c + 0.2) * (1 - ss(0.5, 0.8, c))
                rgb *= 1 - 0.28 * rim
                // the bars: through the eye (curved), mid-body, rear body, a faint one, the tail base
                func band(_ center: Float, _ hw: Float, _ fadeEnds: Float) -> Float {
                    let d = abs(u - center + n1 * 0.012)
                    let core = 1 - ss(hw * 0.7, hw * 1.15, d)
                    return core * (1 - fadeEnds * ss(0.55, 0.98, abs(c)))
                }
                var k: Float = 0
                k = max(k, band(0.128 + 0.05 * c * c + 0.012 * c, 0.03, 0.2))
                k = max(k, band(0.44 + 0.012 * c, 0.036, 0.35))
                k = max(k, band(0.685 - 0.012 * c, 0.04 + 0.008 * max(0, -c), 0.2))
                k = max(k, band(0.85, 0.016, 0.7) * 0.75)
                k = max(k, band(0.975, 0.024, 0.0))
                k = min(1, k * (0.92 + 0.16 * (AQNoise.fbm(u * 60, v * 40, octaves: 2, seed: seed &+ 2) - 0.2)))
                rgb = mix3(rgb, bar, k)
                // scales (none on the head): fine shingles, bright cores and darker rims, each its own little mirror
                let sk = ss(0.26, 0.31, u)
                let s = FishSkinPainter.scale(u: u, v: v, nu: nu, nv: nv)
                let jit = AQNoise.hash(s.id, 17, seed) - 0.5
                let rimS = ss(0.7, 0.98, s.d)
                let dome = 1 - s.d * s.d
                let relief: Float = (dome - 0.6) * 0.05 - rimS * 0.07 + jit * 0.1
                let shade: Float = 1 + sk * (1 - k) * relief
                rgb *= shade
                let skinN: Float = (AQNoise.fbm(u * 140, v * 90, octaves: 2, seed: seed &+ 9) - 0.5) * 0.12
                let scaleH: Float = dome * 0.8 - rimS * 0.5
                hgt[py * W + px] = sk * scaleH + (1 - sk) * skinN
                rgb *= 0.975 + AQNoise.hash(Int32(px), Int32(py), seed &+ 1) * 0.05
                let o = (py * W + px) * 4
                col[o] = AQBitmap.byte(rgb.x); col[o + 1] = AQBitmap.byte(rgb.y); col[o + 2] = AQBitmap.byte(rgb.z)
            }
        }
        return FishSkinTextures(albedo: AQBitmap.image(width: W, height: H, rgba: col),
                                normal: FishSkinPainter.normalMap(hgt, W, H, strength: 1.5, wrapV: true))
    }

    /// Dorsal, anal and caudal side by side (u in thirds), each u = t along the base (0 front), v = r to the free edge.
    static func finAtlas(_ fins: [FishFinSpec], tile S: Int = 256) -> CGImage? {
        let n = fins.count
        let W = S * n, H = S * 2
        var px = [UInt8](repeating: 0, count: W * H * 4)
        for (fi, f) in fins.enumerated() {
            let rays = Float(max(1, f.rays))
            for y in 0..<H {
                let r = (Float(y) + 0.5) / Float(H)
                for x in 0..<S {
                    let t = ((Float(x) + 0.5) / Float(S) - 0.03) / 0.94
                    let ph = (t * rays).truncatingRemainder(dividingBy: 1)
                    let ray = 1 - ss(0.05, 0.16, abs(ph - 0.5) * (1 + r))
                    let nz = AQNoise.fbm(t * 30 + Float(fi) * 7, r * 12, octaves: 3, seed: 41) - 0.5
                    let edge = 1 - ss(0.94, 1.0, r + nz * 0.05 + 0.04 * pow(abs(ph - 0.5) * 2, 2))
                    var c = SIMD3<Float>(0.80, 0.80, 0.78)
                    var a = (f.baseAlpha + (f.tipAlpha - f.baseAlpha) * pow(r, 0.8)) * (0.85 + nz * 0.4)
                    var dark: Float = 0
                    switch f.kind {
                    case .dorsal:
                        dark = max(dark, (1 - ss(0.04, 0.14, t)) * 0.9)                         // dark leading rays
                        dark = max(dark, (1 - ss(0.1, 0.2, abs(t - 0.62))) * (0.95 - 0.3 * r))   // the rear bar's streak to the apex
                        dark *= 0.75 + 0.5 * ss(0.3, 0.6, ray)
                    case .anal:
                        dark = max(dark, (1 - ss(0.05, 0.16, t)) * 0.85)
                        dark = max(dark, (1 - ss(0.14, 0.26, abs(t - 0.55))) * 0.95)
                        dark = max(dark, ss(0.55, 0.9, r) * (1 - ss(0.0, 0.45, t)) * 0.6)
                        dark *= 0.8 + 0.4 * ss(0.3, 0.6, ray)
                    case .caudal:
                        dark = (1 - ss(0.02, 0.08, r)) * 0.6
                    default: break
                    }
                    c = mix3(c, SIMD3(0.05, 0.05, 0.05), dark)
                    a = a + (0.9 - a) * dark * 0.85
                    // rays: pale and denser than the membrane, segmented
                    let rayC = SIMD3<Float>(0.9, 0.9, 0.88) * (1 - 0.8 * dark)
                    c = mix3(c, rayC, ray * 0.7)
                    a = a + (min(0.85, a + 0.3) - a) * ray
                    if ray > 0.3 && Int(r * 70) % 4 == 0 { c *= 0.9 }
                    // the fin base is scaled body, not membrane: opaque silver that hides the body's taper
                    let baseK = 1 - ss(0.04, 0.22, r)
                    if f.kind != .caudal {
                        c = mix3(c, SIMD3<Float>(0.6, 0.6, 0.585) * (1 - 0.85 * dark), baseK)
                        a = a + (0.97 - a) * baseK
                    }
                    a *= edge
                    let aa = max(0, min(1, a))
                    let o = (y * W + fi * S + x) * 4
                    px[o] = AQBitmap.byte(c.x * aa); px[o + 1] = AQBitmap.byte(c.y * aa); px[o + 2] = AQBitmap.byte(c.z * aa)
                    px[o + 3] = AQBitmap.byte(aa)
                }
            }
        }
        return AQBitmap.image(width: W, height: H, rgba: px)
    }

    /// Clear pectoral fan with fine rays.
    static func pectoral(size S: Int = 128) -> CGImage? {
        var px = [UInt8](repeating: 0, count: S * S * 4)
        for y in 0..<S {
            let r = (Float(y) + 0.5) / Float(S)
            for x in 0..<S {
                let t = (Float(x) + 0.5) / Float(S)
                let ph = (t * 22).truncatingRemainder(dividingBy: 1)
                let ray = 1 - ss(0.08, 0.2, abs(ph - 0.5))
                var a: Float = 0.07 + 0.1 * ray * (1 - r)
                a *= 1 - ss(0.9, 1.0, r)
                let c = SIMD3<Float>(0.9, 0.88, 0.8)
                let o = (y * S + x) * 4
                px[o] = AQBitmap.byte(c.x * a); px[o + 1] = AQBitmap.byte(c.y * a); px[o + 2] = AQBitmap.byte(c.z * a); px[o + 3] = AQBitmap.byte(a)
            }
        }
        return AQBitmap.image(width: S, height: S, rgba: px)
    }

    /// Ventral filament: a pale ray with a darker edge, the short membrane at the root.
    static func filament(width W: Int = 32, height H: Int = 256) -> CGImage? {
        var px = [UInt8](repeating: 0, count: W * H * 4)
        for y in 0..<H {
            for x in 0..<W {
                let t = (Float(x) + 0.5) / Float(W)      // u = along (texture x)
                let v = (Float(y) + 0.5) / Float(H)      // v = across
                _ = t
                let d = abs(v - 0.5) * 2
                let core = 1 - ss(0.25, 0.9, d)
                var a = 0.85 * core
                a *= 1 - 0.25 * t
                let c = mix3(SIMD3<Float>(0.55, 0.55, 0.52), SIMD3<Float>(0.93, 0.93, 0.9), 1 - ss(0.15, 0.6, d))
                let o = (y * W + x) * 4
                px[o] = AQBitmap.byte(c.x * a); px[o + 1] = AQBitmap.byte(c.y * a); px[o + 2] = AQBitmap.byte(c.z * a); px[o + 3] = AQBitmap.byte(a)
            }
        }
        return AQBitmap.image(width: W, height: H, rgba: px)
    }

    /// The angelfish eye: black pupil, a gold inner ring, the red-brown iris (redder above), a dark rim.
    static func eye(size S: Int = 128, seed: UInt32 = 9) -> CGImage? {
        var px = [UInt8](repeating: 255, count: S * S * 4)
        for y in 0..<S {
            for x in 0..<S {
                let dx = (Float(x) + 0.5) / Float(S) * 2 - 1, dy = (Float(y) + 0.5) / Float(S) * 2 - 1
                let r = sqrt(dx * dx + dy * dy), az = atan2(dy, dx)
                var c: SIMD3<Float>
                if r < 0.24 {
                    c = SIMD3(0.01, 0.01, 0.012)
                } else if r < 0.52 {
                    let t = (r - 0.24) / 0.28
                    let gold = SIMD3<Float>(0.62, 0.5, 0.3), red = SIMD3<Float>(0.40, 0.09, 0.05)
                    var iris = mix3(gold, red, ss(0.05, 0.4, t))
                    iris = mix3(iris, SIMD3(0.5, 0.48, 0.42), ss(0.1, 0.8, dy) * 0.55)   // silvery below, red above
                    let streak = pow(abs(sin(az * 11 + AQNoise.hash(Int32((az * 30).rounded()), 3, seed) * 2)), 8) * 0.3
                    c = iris * (0.85 + 0.25 * AQNoise.value(az * 5 + 3, t * 3, seed: seed)) * (1 - streak)
                    c *= 1 - (1 - ss(0, 0.12, t)) * 0.5 - ss(0.82, 1, t) * 0.55
                } else {
                    let t = ss(0.52, 0.8, r)
                    c = mix3(SIMD3(0.12, 0.11, 0.1), SIMD3(0.55, 0.53, 0.48), t)
                }
                let o = (y * S + x) * 4
                px[o] = AQBitmap.byte(c.x); px[o + 1] = AQBitmap.byte(c.y); px[o + 2] = AQBitmap.byte(c.z)
            }
        }
        return AQBitmap.image(width: S, height: S, rgba: px)
    }

    /// Method B fins from the side photo: the cut-out is opaque, so translucency comes from the image:
    /// pale membrane lets the light through, dark rays and streaks are dense. Premultiplied for CGImage.
    static func photoFinPlate(_ img: CGImage) -> CGImage? {
        let p = AquariumFishAssets.pixels(img)
        var out = [UInt8](repeating: 0, count: p.px.count)
        for i in stride(from: 0, to: p.px.count, by: 4) {
            let r = Float(p.px[i]) / 255, g = Float(p.px[i + 1]) / 255, b = Float(p.px[i + 2]) / 255
            let lum = 0.3 * r + 0.59 * g + 0.11 * b
            let a0 = Float(p.px[i + 3]) / 255
            let a = a0 * max(0.46, min(0.97, 0.5 + 0.9 * pow(max(0, 0.8 - lum), 1.0)))
            out[i] = AQBitmap.byte(r * a); out[i + 1] = AQBitmap.byte(g * a); out[i + 2] = AQBitmap.byte(b * a)
            out[i + 3] = AQBitmap.byte(a)
        }
        return AQBitmap.image(width: p.w, height: p.h, rgba: out)
    }
}
