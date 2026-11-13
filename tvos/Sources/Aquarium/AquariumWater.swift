import Foundation
import SceneKit
import Metal
import simd

/// The water itself: the surface seen from below, the light shafts and the suspended particles.
///
/// Surface: from this fixed camera every ray reaches the underside of the surface at more than 80 degrees
/// from its normal, far past the critical angle (48.6 degrees), so it is seen only as a total-internal-
/// reflection mirror of the tank, rippled by the shared wave field. (Snell's window, the bright disc of
/// the world above, is straight overhead and never in view; the shader keeps it for cameras that would
/// look up.) The mirror image comes from AquariumSurfaceMirror (one extra, band-cropped pass).
///
/// Shafts: additive vertical sheets at several depths; each pixel samples the blurred caustic texture
/// where its light came through the surface, so the shafts move with the caustics. Cheap (blended quads),
/// but fill-rate heavy at 4K: 10 full-height sheets. Halve them on the A15 if needed.
///
/// Particles: one geometry of camera-facing quads moved by a geometry shader modifier from time alone
/// (analytic drift, placeholder until the flow field exists), depth-faded by the medium.
final class AquariumWater {
    let node = SCNNode()
    let tank: AquariumTankSpec
    var particleCount = 1000
    var shaftSheets = 10
    var shaftGain: Float = 0.010
    private var surfaceMaterial: SCNMaterial?
    private var timedMaterials: [SCNMaterial] = []
    private var seed: UInt32
    /// The flow field the suspended particles drift on (set once the scape has one).
    var flow: AquariumFlowField?
    private var particleNode: SCNNode?
    private var particleMaterial: SCNMaterial?
    private var motes: [(p: SIMD3<Float>, seed: Float)] = []
    private var moteStart: [(p: SIMD3<Float>, seed: Float)] = []
    private var moteTime: Double = -1

    init(tank: AquariumTankSpec, random: AquariumRandom) {
        self.tank = tank
        var r = random.fork("water")
        seed = UInt32(truncatingIfNeeded: r.next())
    }

    func build(medium: AquariumMedium, caustics: AquariumCaustics?, mirror: AquariumSurfaceMirror?) {
        node.name = "water"
        buildSurface(medium: medium, caustics: caustics, mirror: mirror)
        if let c = caustics { buildShafts(medium: medium, caustics: c) }
        buildParticles(medium: medium, caustics: caustics)
    }

    func update(time: TimeInterval) {
        let t = NSNumber(value: Float(time))
        for m in timedMaterials { m.setValue(t, forKey: "aq_time") }
        updateMotes(time: time)
    }

    /// Motes drift on the flow field (fixed steps from t = 0, deterministic), with a slow individual
    /// wander and settling; they wrap through the water volume.
    private func updateMotes(time: TimeInterval) {
        guard let node = particleNode, !moteStart.isEmpty else { return }
        if time < moteTime || moteTime < 0 { motes = moteStart; moteTime = 0 }
        let dt = 1.0 / 15
        let lo = SIMD3<Float>(-tank.width / 2, 0.5, -tank.depth), ext = SIMD3<Float>(tank.width, tank.waterline - 1, tank.depth)
        while moteTime + dt <= time + 1e-9 {
            moteTime += dt
            let tt = Float(moteTime)
            for i in motes.indices {
                var p = motes[i].p
                let h = motes[i].seed
                var v = flow?.flow(at: p, time: moteTime) ?? SIMD3(0.3, 0, 0.1)
                v *= 0.8
                v += SIMD3(sin(tt * (0.11 + 0.1 * h) + h * 40), sin(tt * (0.09 + 0.07 * h) + h * 23) - 0.15 * h, sin(tt * (0.07 + 0.1 * h) + h * 31)) * 0.25
                p += v * Float(dt)
                p = lo + (p - lo) - ext * floor((p - lo) / ext)
                motes[i].p = p
            }
        }
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), idx = [UInt32]()
        pos.reserveCapacity(motes.count * 4)
        for (i, m) in motes.enumerated() {
            for (cx, cy) in [(Float(0), Float(0)), (1, 0), (0, 1), (1, 1)] {
                pos.append(m.p)
                uv.append(SIMD2(Float(i) * 4 + cx * 0.999, cy))
            }
            let b = UInt32(i * 4)
            idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2]
        }
        let nrm = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: pos.count)
        let geo = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv)],
                              elements: [AQGeometry.element(idx)])
        geo.materials = particleMaterial.map { [$0] } ?? []
        node.geometry = geo
    }

    private func buildSurface(medium: AquariumMedium, caustics: AquariumCaustics?, mirror: AquariumSurfaceMirror?) {
        let plane = SCNPlane(width: CGFloat(tank.width), height: CGFloat(tank.depth))
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.isDoubleSided = false
        if let c = caustics, let mr = mirror {
            m.shaderModifiers = [.fragment: AQShaders.surfaceFragment]
            m.setValue(mr.materialProperty, forKey: "aq_mirror")   // round 4: shared, follows the mirror's finished texture
            m.setValue(SCNMaterialProperty(contents: c.surfaceTexture), forKey: "aq_surf")
            m.setValue(NSNumber(value: medium.zScale), forKey: "aq_zScale")
            m.setValue(NSNumber(value: 35.0), forKey: "aq_distort")
            m.setValue(NSNumber(value: 0.03), forKey: "aq_glint")
            surfaceMaterial = m
        } else {
            m.diffuse.contents = AQColor.aq(0.10, 0.20, 0.19)
            medium.apply(to: m)
        }
        plane.materials = [m]
        let n = SCNNode(geometry: plane)
        n.name = "water.surfaceUnderside"
        // plane normal (+z) turned to face down into the water
        n.simdEulerAngles = SIMD3(Float.pi / 2, 0, 0)
        n.simdPosition = SIMD3(0, tank.waterline, -tank.depth / 2)
        node.addChildNode(n)
    }

    /// The frame governor's tier 2: every other shaft sheet hidden, the rest twice as bright (the same light).
    func thinShafts(_ thin: Bool) {
        let sheets = node.childNodes.filter { ($0.name ?? "").hasPrefix("water.shaft") }
        for (i, n) in sheets.enumerated() {
            n.isHidden = thin && i % 2 == 1
            n.geometry?.firstMaterial?.setValue(NSNumber(value: shaftGain * (thin ? 2 : 1)), forKey: "aq_shaftGain")
        }
    }

    /// Per frame: the mirror camera's matrix for the surface lookup.
    func updateSurface(mirror: AquariumSurfaceMirror) {
        surfaceMaterial?.setValue(NSValue(scnMatrix4: SCNMatrix4(mirror.viewProjection)), forKey: "aq_mirrorVP")
    }

    private func buildShafts(medium: AquariumMedium, caustics: AquariumCaustics) {
        let prop = SCNMaterialProperty(contents: caustics.causticTexture)
        let rect = SCNVector4(SIMD4<Float>(caustics.causticOrigin.x, caustics.causticOrigin.y, caustics.causticExtent.x, caustics.causticExtent.y))
        for i in 0..<shaftSheets {
            let z = -tank.depth * (Float(i) + 0.5) / Float(shaftSheets)
            let plane = SCNPlane(width: CGFloat(tank.width), height: CGFloat(tank.waterline))
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.blendMode = .add
            m.writesToDepthBuffer = false
            m.readsFromDepthBuffer = true
            m.isDoubleSided = true
            medium.apply(to: m, fragment: AQShaders.shaftFragment)
            m.setValue(prop, forKey: "aq_caustic")
            m.setValue(NSValue(scnVector4: rect), forKey: "aq_causticRect")
            m.setValue(NSNumber(value: shaftGain), forKey: "aq_shaftGain")
            plane.materials = [m]
            let n = SCNNode(geometry: plane)
            n.name = "water.shaft\(i)"
            n.simdPosition = SIMD3(0, tank.waterline / 2, z)
            n.renderingOrder = 10
            n.castsShadow = false
            node.addChildNode(n)
        }
    }

    private func buildParticles(medium: AquariumMedium, caustics: AquariumCaustics?) {
        var r = AquariumRandom(seed: UInt64(seed))
        var pos = [SIMD3<Float>](), uv = [SIMD2<Float>](), idx = [UInt32]()
        for i in 0..<particleCount {
            let p = SIMD3<Float>(r.range(-tank.width / 2, tank.width / 2), r.range(1, tank.waterline - 1), r.range(-tank.depth, 0))
            for (cx, cy) in [(Float(0), Float(0)), (1, 0), (0, 1), (1, 1)] {
                pos.append(p)
                uv.append(SIMD2(Float(i) * 4 + cx * 0.999, cy))
            }
            let b = UInt32(i * 4)
            idx += [b, b + 1, b + 2, b + 1, b + 3, b + 2]
        }
        let nrm = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: pos.count)
        let geo = SCNGeometry(sources: [AQGeometry.source(pos, .vertex), AQGeometry.source(nrm, .normal), AQGeometry.source(uv)],
                              elements: [AQGeometry.element(idx)])
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = AquariumWater.white1x1()
        m.diffuse.wrapS = .repeat
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        medium.apply(to: m, fragment: AQShaders.particleFragment, extra: [.geometry: AQShaders.particleGeometry])
        m.setValue(NSValue(scnVector3: SCNVector3(SIMD3<Float>(-0.35, 0.0, 0.1))), forKey: "aq_flow")
        m.setValue(NSNumber(value: 1.0), forKey: "aq_particleGain")
        if let c = caustics {
            m.setValue(SCNMaterialProperty(contents: c.causticTexture), forKey: "aq_caustic")
            m.setValue(NSValue(scnVector4: SCNVector4(SIMD4<Float>(c.causticOrigin.x, c.causticOrigin.y, c.causticExtent.x, c.causticExtent.y))), forKey: "aq_causticRect")
        }
        m.setValue(NSNumber(value: 0), forKey: "aq_time")
        geo.materials = [m]
        timedMaterials.append(m)
        particleMaterial = m
        moteStart = (0..<particleCount).map { i in (pos[i * 4], AQNoise.hash(Int32(i), 1, seed)) }
        let n = SCNNode(geometry: geo)
        particleNode = n
        n.name = "water.particles"
        n.renderingOrder = 11
        n.castsShadow = false
        // geometry moves in the shader: keep SceneKit from culling it by its static bounds
        n.boundingBox = (min: SCNVector3(SIMD3<Float>(-80, -5, -60)), max: SCNVector3(SIMD3<Float>(80, 90, 5)))
        node.addChildNode(n)
    }

    static func white1x1() -> CGImage? { AQBitmap.image(width: 1, height: 1, rgba: [255, 255, 255, 255]) }
}
