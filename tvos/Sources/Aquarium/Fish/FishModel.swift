import Foundation
import SceneKit
import simd

// A fish template: the geometry and materials for one species built one way (A, B or C), shared
// by every individual. `instance()` gives a fish its own geometry copy (vertex data and materials
// stay shared) on which its swim uniforms are set each frame.

public final class FishTemplate {
    public let species: FishSpecies
    public let method: FishMethod
    let geometry: SCNGeometry
    let constants: FishShaderConstants

    /// Per material (same order as every instance's copies): the uniforms its shaders read.
    let uniformMasks: [FishUniformMask]

    init(species: FishSpecies, method: FishMethod, geometry: SCNGeometry, constants: FishShaderConstants) {
        self.species = species; self.method = method; self.geometry = geometry; self.constants = constants
        uniformMasks = FishUniformMask.masks(for: geometry)
    }

    /// Triangles in one fish (all parts).
    public var triangleCount: Int { geometry.elements.reduce(0) { $0 + ($1.primitiveType == .triangles ? $1.primitiveCount : 0) } }

    /// Fish fix: the body's own half height (fins included) in body lengths, from the mesh's bounds; what a fish
    /// keeps under the waterline (a discus is nearly as tall as it is long).
    public var halfHeightBL: Float {
        let (lo, hi) = geometry.boundingBox
        return min(0.9, max(0.12, max(abs(Float(lo.y)), abs(Float(hi.y)))))
    }

    /// The height of a fish's highest point over its centre (cm): half height level, the nose or tail when pitched.
    static func topAbove(L: Float, halfBL: Float, pitch: Float) -> Float {
        L * (halfBL * abs(cos(pitch)) + 0.5 * abs(sin(pitch)))
    }

    /// A new individual: a node (model space scaled to `lengthCM`) with its own geometry copy.
    func instance(lengthCM: Float) -> (SCNNode, SCNGeometry) {
        let g = geometry.copy() as! SCNGeometry
        g.materials = geometry.materials.map { $0.copy() as! SCNMaterial }
        FishSwimUniforms().apply(to: g)
        let n = SCNNode(geometry: g)
        n.simdScale = SIMD3(repeating: lengthCM)
        n.name = "fish.\(species.id).\(method.rawValue)"
        return (n, g)
    }

    // MARK: building

    private static var cache: [String: FishTemplate] = [:]

    /// Build (or reuse) the template for a species and method. Needs the scene for the water medium.
    public static func make(_ sp: FishSpecies, method: FishMethod, scene: AquariumScene) -> FishTemplate? {
        if sp.scull != nil { return makeScull(sp, method: method, scene: scene) }   // angelfish: AngelfishModel.swift
        // round 4: the .appleTV preset takes the species' cheaper mesh and atlas where it ships one
        let tv = FishDetail.useTVLevel(sp.id, scene: scene) ? AquariumFishAssets.info(sp.id)?.mesh?.tv : nil   // (fishlook: FishDetail.fullOnTV)
        let key = "\(sp.id).\(method.rawValue).\(ObjectIdentifier(scene).hashValue)" + (tv != nil ? ".tv" : "")
        if let t = cache[key] { return t }
        guard let info = AquariumFishAssets.info(sp.id) else {
            print("FishTemplate: no assets for \(sp.id) (AquariumFishAssets.baseURL = \(AquariumFishAssets.baseURL?.path ?? "bundle"))")
            return nil
        }
        let o = FishOutline(info)
        let bf = o.bodyFrac
        func midTop(_ k: FishFinSpec.Kind) -> Float {
            guard let f = sp.fins.first(where: { $0.kind == k }) else { return 1 }
            return o.top((f.base0.x + f.base1.x) / 2) - 0.006
        }
        func midBottom(_ k: FishFinSpec.Kind) -> Float {
            guard let f = sp.fins.first(where: { $0.kind == k }) else { return -1 }
            return -o.bottom((f.base0.x + f.base1.x) / 2) + 0.006
        }
        var c = FishShaderConstants(bodyFrac: bf, e0: sp.waveE0, pivot: sp.pivot, gillS: sp.gillS, mouthS: sp.mouthS, eye: sp.eye,
                                    pecHinge: sp.pectoral.hinge, pecRest: 0, pecScale: 1, tailFlatten: 1,
                                    dorsalBase: midTop(.dorsal), analBase: midBottom(.anal))
        var b = FishMeshBuilder()
        var mats = [String: SCNMaterial]()
        let medium = scene.medium

        switch method {
        case .procedural, .photo:
            FishGeometry.body(o, sp: sp, into: &b)
            FishGeometry.eyes(sp.eye, into: &b, name: "eyes")
            if method == .procedural {
                let skin = FishSkinPainter.tetraBody()
                mats["body"] = skinMaterial(skin.albedo, skin.normal, c, part: .body, medium: medium, scene: scene)
                for f in sp.fins {
                    let name = "fin.\(f.kind)"
                    FishGeometry.fin(f, o, uvMode: .grid, into: &b, name: name)
                    mats[name] = finMaterial(FishSkinPainter.fin(f), c, part: .medianFin, medium: medium)
                }
                var pf = FishFinSpec(kind: .pectoral, base0: .zero, base1: .zero, followBody: false, tip0: .zero, tipMid: .zero, tip1: .zero,
                                     rays: sp.pectoral.rays * 2)
                pf.baseAlpha = 0.07; pf.tipAlpha = 0.02
                FishGeometry.pectorals(sp.pectoral, uvMode: .grid, into: &b, name: "pecs")
                mats["pecs"] = finMaterial(FishSkinPainter.fin(pf), c, part: .pectoral, medium: medium)
            } else {
                guard let side = AquariumFishAssets.image(sp.id, info.side.image), let top = AquariumFishAssets.image(sp.id, info.top.image) else { return nil }
                let alb = FishPhotoSkin.bakeBody(info, o, sp: sp, side: side, top: top)
                let bm = skinMaterial(alb, FishSkinPainter.scaleNormal(nu: 46, nv: 34), c, part: .body, medium: medium, scene: scene)
                bm.normal.intensity = 0.2
                mats["body"] = bm
                let sidePlate = FishPhotoSkin.finPlate(side, alphaGain: 0.75)
                for f in sp.fins {
                    FishGeometry.fin(f, o, uvMode: .sidePlate(info.side, bf), grow: 1.18, into: &b, name: "fins")
                }
                mats["fins"] = finMaterial(sidePlate, c, part: .medianFin, medium: medium, clampUV: true)
                FishGeometry.pectorals(sp.pectoral, uvMode: .topPlate(info.top, bf, 1.3), grow: 1.25, into: &b, name: "pecs")
                mats["pecs"] = finMaterial(FishPhotoSkin.finPlate(top, alphaGain: 0.45), c, part: .pectoral, medium: medium, clampUV: true)
            }
            mats["eyes"] = eyeMaterial(c, medium: medium)
        case .mesh, .meshPhoto:
            guard let mi = info.mesh, let md = AquariumFishAssets.mesh(sp.id, file: tv?.file) else { return nil }
            if let h = tv?.hinge ?? mi.hinge { c.pecHinge = SIMD3(0.5 - h[0], h[1], abs(h[2])) }
            c.pecRest = tv?.pecRestAngle ?? mi.pecRestAngle
            c.pecScale = sp.meshPecScale
            c.tailFlatten = sp.meshTailFlatten
            let names = ["body", "fins", "pecs"]
            b.pos = md.positions; b.nrm = md.normals; b.uv = md.uvs
            // draw-call pass: the pectorals join the median fins' element (own vertices, u + 2), so a fish is two draws
            // (AQ_FISH_MERGE=0 keeps the old four elements)
            let merge = ProcessInfo.processInfo.environment["AQ_FISH_MERGE"] != "0" && method == .mesh
            for (gi, idx) in md.groups.enumerated() where gi < 3 && !idx.isEmpty {
                let part: FishShaderPart = gi == 0 ? .body : (gi == 1 ? .medianFin : .pectoral)
                if merge && gi == 2 {
                    var remap = [UInt32: UInt32](), ni = [UInt32]()
                    for v in idx {
                        if let r = remap[v] { ni.append(r); continue }
                        let r = UInt32(b.pos.count)
                        b.pos.append(b.pos[Int(v)]); b.nrm.append(b.nrm[Int(v)]); b.uv.append(b.uv[Int(v)] + SIMD2(2, 0))
                        remap[v] = r; ni.append(r)
                    }
                    if let fi = b.parts.firstIndex(where: { $0.1 == "fins" }) { b.parts[fi].2 += ni } else { b.parts.append((.medianFin, "fins", ni)) }
                    continue
                }
                b.parts.append((part, names[gi], idx))
            }
            // fishlook: pectorals still inside the body group (meshPecSplit) become their own translucent part
            if let ps = sp.meshPecSplit, md.groups.count < 3 || md.groups[2].count < 30, let bi = b.parts.firstIndex(where: { $0.1 == "body" }) {
                var keep = [UInt32](), pec = [UInt32]()
                let idx = b.parts[bi].2
                var k = 0
                while k + 2 < idx.count {
                    let t3 = [idx[k], idx[k + 1], idx[k + 2]]
                    let cen = (b.pos[Int(t3[0])] + b.pos[Int(t3[1])] + b.pos[Int(t3[2])]) / 3
                    if cen.x > ps.x && cen.x < ps.y && abs(cen.z) > ps.z { pec += t3 } else { keep += t3 }
                    k += 3
                }
                // (opacity 0: dropped, where procedural fins replace them: the lionfish's ray fans)
                if !pec.isEmpty { b.parts[bi].2 = keep; if sp.meshPecSplitOpacity > 0 { b.parts.append((.body, "pecs", pec)) } }
            }
            var alb = AquariumFishAssets.image(sp.id, tv?.albedo ?? mi.albedo)
            // (the TV level: no normal or ORM map unless it ships one; a flat roughness instead)
            let nrm = tv == nil ? AquariumFishAssets.image(sp.id, mi.normal) : tv?.normal.flatMap { AquariumFishAssets.image(sp.id, $0) }
            let orm = tv == nil ? AquariumFishAssets.image(sp.id, mi.orm) : nil
            let finAlb = alb
            if method == .meshPhoto, let a = alb, let side = AquariumFishAssets.image(sp.id, info.side.image),
               let top = AquariumFishAssets.image(sp.id, info.top.image) {
                // the photo re-projected onto the mesh, its own texture kept on the snout and round the eye
                alb = FishPhotoSkin.photoOnMesh(info, md, meshAlbedo: a, side: side, top: top,
                                                keepNose: 0.035, keepEye: sp.eye, seed: 7) ?? a
            }
            let body = skinMaterial(alb, nrm, c, part: .body, medium: medium, scene: scene)
            body.roughness.contents = orm; body.roughness.textureComponents = .green
            body.metalness.contents = NSNumber(value: 0.08)
            body.normal.intensity = 0.8
            if let t = sp.meshBodyTint { body.multiply.contents = AQColor.aq(CGFloat(t.x), CGFloat(t.y), CGFloat(t.z)) }
            if sp.meshSkinGlow > 0 { body.emission.contents = alb; body.emission.intensity = CGFloat(sp.meshSkinGlow) }   // reeffish
            if sp.meshSkinGlow > 0 { body.setValue(NSNumber(value: 0.3), forKey: "fs_glowShade") }   // fishlook: the glow shaded with the body
            if let sv = sp.meshSilver { body.setValue(NSNumber(value: sv), forKey: "fs_silver") }   // fishlook: a mirror-silver flank
            body.setValue(NSNumber(value: sp.meshNeon), forKey: "fs_neon")   // (fishlook follow-up)
            mats["body"] = body
            // round 4: the community species ship a fin texture whose alpha fades over the rim (no saw teeth)
            let pecK: Float? = merge && md.groups.count > 2 && !md.groups[2].isEmpty ? min(1, (sp.meshPecOpacity ?? 0.2) / max(0.05, sp.meshFinOpacity)) : nil
            if let fa = tv == nil ? mi.finAlbedo : tv?.finAlbedo, let ft = AquariumFishAssets.image(sp.id, fa) {
                mats["fins"] = meshFinMaterial(ft, c, part: .medianFin, medium: medium, opacity: sp.meshFinOpacity, pecs: pecK)
            } else {
                mats["fins"] = meshFinMaterial(finAlb, c, part: .medianFin, medium: medium, opacity: sp.meshFinOpacity, pecs: pecK)
            }
            if let m = mats["fins"], pecK != nil { m.diffuse.wrapS = .repeat }
            if sp.meshSkinGlow > 0, let m = mats["fins"] { m.setValue(NSNumber(value: 0.25 + 2 * sp.meshSkinGlow), forKey: "fs_backlit") }   // reeffish: the fins' share
            if !merge { mats["pecs"] = meshFinMaterial(finAlb, c, part: .pectoral, medium: medium, opacity: 0.2) }
            if sp.meshPecSplit != nil, b.parts.contains(where: { $0.1 == "pecs" && $0.0 == .body }) {
                // (fishlook) the split pectorals: the flank's own texels as a thin, see-through membrane moving with the body
                let pm = meshFinMaterial(finAlb, c, part: .body, medium: medium, opacity: sp.meshPecSplitOpacity)
                pm.multiply.contents = AQColor.aq(0.62, 0.62, 0.6)
                mats["pecs"] = pm
            }
            if orm == nil { body.roughness.contents = NSNumber(value: 0.42) }
            // round 4: a built eye over the painted one, so it can look about (Eyes/FishGaze.swift)
            if sp.meshBuiltEyes, let me = tv?.eye ?? mi.eye, me.count >= 4,
               ProcessInfo.processInfo.environment["AQ_FISH_EYES"] != "painted" {
                let e = FishTemplate.meshEyeCentre(me, scale: sp.eyeScale, bulge: sp.eyeBulge)
                if merge {
                    // draw-call pass: the eyes join the body's element (u + 2) and its material paints them
                    let v0 = b.pos.count
                    FishGeometry.eyes(e, into: &b, name: "eyes", maxTheta: min(.pi, acos(1 - sp.eyeBulge) + 0.55),
                                      seg: scene.baseQuality.fishLOD >= 1 ? 12 : 16, rings: scene.baseQuality.fishLOD >= 1 ? 4 : 6)
                    for k in v0..<b.uv.count { b.uv[k].x += 2 }
                    if let ei = b.parts.firstIndex(where: { $0.1 == "eyes" }), let bi = b.parts.firstIndex(where: { $0.1 == "body" }) {
                        b.parts[bi].2 += b.parts[ei].2
                        b.parts.remove(at: ei)
                    }
                    var ce = c; ce.eye = e
                    let bm = skinMaterial(alb, nrm, ce, part: .body, medium: medium, eyes: FishTemplate.meshEyeLook(sp.eyeLook, bulge: sp.eyeBulge), scene: scene)
                    bm.roughness.contents = orm ?? NSNumber(value: 0.42); bm.roughness.textureComponents = .green
                    bm.metalness.contents = NSNumber(value: 0.08)
                    bm.normal.intensity = 0.8
                    bm.diffuse.wrapS = .repeat; bm.normal.wrapS = .repeat
                    if let t = sp.meshBodyTint { bm.multiply.contents = AQColor.aq(CGFloat(t.x), CGFloat(t.y), CGFloat(t.z)) }
                    if sp.meshSkinGlow > 0 { bm.emission.contents = alb; bm.emission.intensity = CGFloat(sp.meshSkinGlow); bm.emission.wrapS = .repeat }   // reeffish
                    if sp.meshSkinGlow > 0 { bm.setValue(NSNumber(value: 0.3), forKey: "fs_glowShade") }   // fishlook
                    if let sv = sp.meshSilver { bm.setValue(NSNumber(value: sv), forKey: "fs_silver") }
                    bm.setValue(NSNumber(value: sp.meshNeon), forKey: "fs_neon")   // (fishlook follow-up)
                    mats["body"] = bm
                } else {
                // only the cap that can show (what stands out of the head plus the turn): 192 triangles an eye, 96 on the TV
                FishGeometry.eyes(e, into: &b, name: "eyes", maxTheta: min(.pi, acos(1 - sp.eyeBulge) + 0.55),
                                  seg: scene.baseQuality.fishLOD >= 1 ? 12 : 16, rings: scene.baseQuality.fishLOD >= 1 ? 4 : 6)
                var ce = c; ce.eye = e
                let em = eyeMaterial(ce, medium: medium)
                em.diffuse.contents = FishEyePainter.eye(FishTemplate.meshEyeLook(sp.eyeLook, bulge: sp.eyeBulge))
                mats["eyes"] = em
                }
            }
        }
        // look development: AQ_FISH_HIDE=pecs,fins,eyes,body hides parts (names are prefixes)
        if let hide = ProcessInfo.processInfo.environment["AQ_FISH_HIDE"] {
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
        cache[key] = t
        return t
    }

    /// Round 4: the built eye's centre and radius from the measured painted eye (s, h, |z| of the skin at the pupil, iris
    /// radius): a dome a little wider than the iris, sunk into the head so only `bulge` of its depth stands out.
    static func meshEyeCentre(_ me: [Float], scale: Float, bulge: Float) -> SIMD4<Float> {
        let r = me[3] * scale
        return SIMD4(me[0], me[1], me[2] - 0.62 * r * (1 - bulge), r)
    }

    /// The look rescaled to the cap of the dome that stands out of the head (UV radius acos(1 - bulge) / pi): the pupil
    /// and iris fill what shows, as they would on a dome sitting on the skin.
    static func meshEyeLook(_ look: FishEyeLook, bulge: Float) -> FishEyeLook {
        var l = look
        let k = (2 * acos(max(-1, min(1, 1 - bulge))) / .pi) / 0.5
        l.pupil *= k; l.iris *= k
        return l
    }

    /// Draw-call pass: the built eye drawn by the body's material (its vertices carry u + 2): the eye painted in the
    /// shader (pupil, iris ring, rim) from the species' look, the cornea glint, the plain geometric normal.
    static func mergedEyeSurface(_ l: FishEyeLook) -> String {
        func v3(_ v: SIMD3<Float>) -> String { String(format: "float3(%.4f, %.4f, %.4f)", v.x, v.y, v.z) }
        let pu = String(format: "%.4f", l.pupil), ir = String(format: "%.4f", l.iris), ir3 = String(format: "%.4f", l.iris + 0.3)
        let up = l.upper.map { "ec = mix(ec, \(v3($0)), smoothstep(0.1, 0.75, -e.y) * 0.85);" } ?? ""
        return """
        if (_surface.diffuseTexcoord.x > 1.5) {
            float2 e = (_surface.diffuseTexcoord - float2(2.5, 0.5)) * 2.0;
            float er = length(e), erp = length(float2(e.x * 0.9, e.y));
            float3 ec;
            if (erp < \(pu)) { ec = float3(0.0, 0.002, 0.008); }
            else if (er < \(ir)) {
                float t = (erp - \(pu)) / max(0.05, \(ir) - \(pu));
                ec = mix(\(v3(l.inner)), \(v3(l.outer)), smoothstep(0.0, 0.75, t));
                \(up)
                ec *= (0.9 + 0.1 * sin(atan2(e.y, e.x) * 23.0)) * 0.55;   // (a real iris is darker than its painting; brighter read as googly eyes on the TV)
                ec *= 1.0 - (1.0 - smoothstep(0.0, 0.1, t)) * 0.55 - smoothstep(0.78, 1.0, t) * 0.5;
            } else { ec = mix(float3(0.07, 0.07, 0.065), \(v3(l.rim)), smoothstep(\(ir), \(ir3), er)); }
            _surface.diffuse = float4(ec, 1.0);
            _surface.metalness = 0.0;
            _surface.roughness = 0.1;
            float3 EN = normalize(_surface.geometryNormal);
            _surface.normal = EN;
            float3 EV = normalize(_surface.view);
            float3 ELg = normalize((scn_frame.viewTransform * float4(0.2, 1.0, 0.45, 0.0)).xyz);
            float3 EH = normalize(ELg + EV);
            float eg = pow(max(0.0, dot(EN, EH)), 90.0) * 1.6 + pow(max(0.0, dot(EN, EH)), 18.0) * 0.1;
            _surface.emission.rgb = float3(eg);
        }
        """
    }

    /// Draw-call pass: the pectorals drawn by the median fins' material (u + 2): a constant opacity relative to the fins'.
    static func mergedPecSurface(_ k: Float) -> String {
        """
        if (_surface.diffuseTexcoord.x > 1.5) {
            float3 pc = _surface.diffuse.rgb / max(_surface.diffuse.a, 1e-3);
            _surface.diffuse = float4(pc * \(String(format: "%.4f", k)), \(String(format: "%.4f", k)));
        }
        """
    }

    static func skinMaterial(_ albedo: Any?, _ normal: Any?, _ c: FishShaderConstants, part: FishShaderPart, medium: AquariumMedium,
                             eyes: FishEyeLook? = nil, scene: AquariumScene? = nil) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = albedo
        m.diffuse.mipFilter = .linear
        m.diffuse.wrapT = .repeat
        m.normal.contents = normal
        m.normal.intensity = 0.45
        m.normal.wrapT = .repeat
        m.roughness.contents = NSNumber(value: 0.4)
        m.metalness.contents = NSNumber(value: 0.04)
        m.clearCoat.contents = NSNumber(value: 0.25)
        m.clearCoatRoughness.contents = NSNumber(value: 0.22)
        // fishlook: the tank's light on the skin (FishSkinLight) when the template passes its scene
        let cau = scene.map { FishSkinLight.causticsOn($0) } ?? false
        let skin = scene != nil ? FishSkinLight.inject(FishSwimShader.skinSurface, caustics: cau) : FishSwimShader.skinSurface
        medium.apply(to: m, extra: [.geometry: FishSwimShader.geometry(c, part: part, alt: eyes != nil ? .eye : nil, tangent: normal != nil),
                                    .surface: eyes.map { skin + "\n" + FishTemplate.mergedEyeSurface($0) } ?? skin])
        if let scene { FishSkinLight.bind(m, scene: scene, caustics: cau) }
        m.setValue(NSNumber(value: 1.1), forKey: "fs_iridGlow")   // (fishlook: from 0.55)
        m.setValue(NSNumber(value: 1), forKey: "fs_neon")   // (fishlook follow-up: the stripe test's scale; FishSpecies.meshNeon)
        m.setValue(NSNumber(value: 0.35), forKey: "fs_silver")
        return m
    }

    static func finMaterial(_ tex: Any?, _ c: FishShaderConstants, part: FishShaderPart, medium: AquariumMedium, clampUV: Bool = false,
                            pecs: Float? = nil) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = tex
        m.diffuse.mipFilter = .linear
        if clampUV { m.diffuse.wrapS = .clamp; m.diffuse.wrapT = .clamp }
        m.roughness.contents = NSNumber(value: part == .pectoral ? 0.75 : 0.5)
        m.metalness.contents = NSNumber(value: 0)
        m.blendMode = .alpha
        m.transparencyMode = .aOne
        m.writesToDepthBuffer = false
        m.isDoubleSided = false
        medium.apply(to: m, fragment: FishSwimShader.translucentFragment,
                     extra: [.geometry: FishSwimShader.geometry(c, part: part, alt: pecs != nil ? .pectoral : nil, tangent: false),
                             .surface: pecs.map { FishSwimShader.finSurface + "\n" + FishTemplate.mergedPecSurface($0) } ?? FishSwimShader.finSurface])
        m.setValue(NSNumber(value: 0.25), forKey: "fs_backlit")
        return m
    }

    static func meshFinMaterial(_ tex: Any?, _ c: FishShaderConstants, part: FishShaderPart, medium: AquariumMedium, opacity: Float,
                                pecs: Float? = nil) -> SCNMaterial {
        let m = finMaterial(tex, c, part: part, medium: medium, pecs: pecs)
        m.transparency = CGFloat(opacity)
        m.multiply.contents = AQColor.aq(0.8, 0.8, 0.8)
        m.isDoubleSided = true
        return m
    }

    static func eyeMaterial(_ c: FishShaderConstants, medium: AquariumMedium) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = FishSkinPainter.eye()
        m.roughness.contents = NSNumber(value: 0.12)
        m.metalness.contents = NSNumber(value: 0.0)
        m.clearCoat.contents = NSNumber(value: 1.0)
        m.clearCoatRoughness.contents = NSNumber(value: 0.03)
        medium.apply(to: m, extra: [.geometry: FishSwimShader.geometry(c, part: .eye, tangent: false), .surface: eyeGlint])
        return m
    }

    /// Round 4: the cornea's glint, the lights overhead seen in a wet dome: a tight highlight from above and a little in
    /// front, plus a faint rim. Worked out from the surface normal, which at a fixed point of a spinning sphere does not
    /// change, so the glint holds still while the pupil moves under it (what reads from the couch).
    static let eyeGlint = """
    #pragma body
    float3 N = normalize(_surface.normal);
    float3 V = normalize(_surface.view);
    float3 Lg = normalize((scn_frame.viewTransform * float4(0.2, 1.0, 0.45, 0.0)).xyz);
    float3 Hg = normalize(Lg + V);
    float g = pow(max(0.0, dot(N, Hg)), 90.0) * 1.6 + pow(max(0.0, dot(N, Hg)), 18.0) * 0.1;
    _surface.emission.rgb += float3(g);
    """
}
