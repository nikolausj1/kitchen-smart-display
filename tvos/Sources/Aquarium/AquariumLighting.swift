import Foundation
import SceneKit
import Metal
import simd

/// The overhead LED bar and what it does under water, physically based:
/// - `key`: a directional light from overhead standing in for the bar's direct light through the surface. It
///   carries the animated caustic texture as its gobo, so caustics fall on everything from above, and
///   it casts the soft shadows (a light bar is a long source: shadows are soft).
/// - `bar`: a rectangular area light the size of the diffuser just above the water, for the soft top
///   light and the long specular highlight on wet, glossy things.
/// - the image-based environment: a dim underwater surround (bright bar overhead, teal water around,
///   warm sand below), the ambient fill that keeps shadows from crushing to black.
final class AquariumLighting {
    let node = SCNNode()
    let key = SCNLight()
    /// The same key without the caustic gobo, for the sleeves only (category `AquariumScene.sleeveCategory`).
    /// A directional gobo is constant down a steep face, so on a near-vertical printed card it lays straight
    /// streaks into the specular that no surface modifier can take out again; the sleeve material adds a
    /// soft, decorrelated dapple of its own instead.
    let keyClean = SCNLight()
    let bar = SCNLight()
    let tank: AquariumTankSpec
    /// Height of the key spot above the tank floor (cm) and its cone; the gobo covers `causticExtent`.
    let keyHeight: Float = 900

    init(tank: AquariumTankSpec) { self.tank = tank }

    /// The square, in world (apparent) x and z, that the key light's gobo spans at the sand.
    func causticRect() -> (origin: SIMD2<Float>, extent: SIMD2<Float>) {
        let side: Float = 170
        let cz = -tank.depth * tank.apparentDepthScale / 2
        return (SIMD2(-side / 2, cz - side / 2), SIMD2(side, side))
    }

    func build(scene: SCNScene, caustics: AquariumCaustics?, background: AquariumBackground = .frosted) {
        node.name = "lighting"
        let cz = -tank.depth * tank.apparentDepthScale / 2

        // Directional (parallel, like light from far overhead): its gobo and shadow map are orthographic
        // and span 2 * orthographicScale. (A spot this far up is dimmed by inverse-square falloff.)
        key.type = .directional
        key.color = AQColor.aq(1.0, 0.975, 0.94)
        key.intensity = 1500
        key.orthographicScale = CGFloat(causticRect().extent.x / 2)
        key.castsShadow = true
        key.shadowMapSize = CGSize(width: 4096, height: 4096)
        key.shadowRadius = 10
        key.shadowSampleCount = 24
        key.shadowMode = .forward
        key.shadowBias = 4
        key.shadowColor = AQColor.aq(0, 0, 0, 0.72)
        key.zNear = CGFloat(keyHeight - 120)
        key.zFar = CGFloat(keyHeight + 20)
        key.categoryBitMask = ~(AquariumScene.sleeveCategory | AquariumScene.reflectedCategory)
        if let c = caustics {
            key.gobo?.contents = c.causticTexture
            key.gobo?.intensity = 1
            key.gobo?.wrapS = .repeat
            key.gobo?.wrapT = .repeat
        }
        let kn = SCNNode()
        kn.name = "lighting.key"
        kn.light = key
        kn.simdPosition = SIMD3(0, keyHeight, cz)
        kn.simdEulerAngles = SIMD3(-Float.pi / 2, 0, 0)
        node.addChildNode(kn)

        keyClean.type = .directional
        keyClean.color = key.color
        keyClean.intensity = key.intensity
        keyClean.orthographicScale = key.orthographicScale
        keyClean.castsShadow = true
        keyClean.shadowMapSize = CGSize(width: 2048, height: 2048)
        keyClean.shadowRadius = key.shadowRadius
        keyClean.shadowSampleCount = 16
        keyClean.shadowMode = .forward
        keyClean.shadowBias = key.shadowBias
        keyClean.shadowColor = key.shadowColor
        keyClean.zNear = key.zNear
        keyClean.zFar = key.zFar
        keyClean.categoryBitMask = AquariumScene.sleeveCategory
        let kc = SCNNode()
        kc.name = "lighting.keyClean"
        kc.light = keyClean
        kc.simdPosition = kn.simdPosition
        kc.simdEulerAngles = kn.simdEulerAngles
        node.addChildNode(kc)

        bar.type = .area
        bar.areaType = .rectangle
        bar.areaExtents = SIMD3(tank.width * 0.9, 7, 0)
        bar.color = AQColor.aq(1.0, 0.98, 0.95)
        bar.intensity = 900
        bar.castsShadow = false
        let bn = SCNNode()
        bn.name = "lighting.bar"
        bn.light = bar
        bn.simdPosition = SIMD3(0, tank.height + 1.5, cz)
        bn.simdEulerAngles = SIMD3(-Float.pi / 2, 0, 0)
        node.addChildNode(bn)

        // round 4: cached per process (SceneKit never frees a CGImage it was given, so one per scene leaked on
        // every tank change); the tank moods ask for tinted variants through the same cache
        scene.lightingEnvironment.contents = AquariumLighting.environment(background: background, tint: SIMD3(1, 1, 1))
        scene.lightingEnvironment.intensity = 2.4
        scene.background.contents = AQColor.aq(0.012, 0.012, 0.013)
    }

    private static var envCache: [String: CGImage] = [:]
    private static let envLock = NSLock()
    /// The surround for a backdrop, tinted per channel (the moods), built once per process and reused.
    static func environment(background: AquariumBackground, tint: SIMD3<Float>) -> CGImage? {
        let key = String(format: "%@ %.3f %.3f %.3f", background.rawValue, tint.x, tint.y, tint.z)
        envLock.lock(); defer { envLock.unlock() }
        if let c = envCache[key] { return c }
        let img = environmentImage(background: background, tint: tint)
        if let img { envCache[key] = img }
        return img
    }

    /// Equirectangular surround seen from inside the water.
    static func environmentImage(background: AquariumBackground = .frosted, tint: SIMD3<Float> = SIMD3(1, 1, 1)) -> CGImage? {
        // overnight render pass: 1024 x 512 (the bar's reflection in wet rock and fish was a smudge at 512) and a
        // crisper diffuser strip with a soft halo, so glossy surfaces show a definite long highlight
        let W = 1024, H = 512
        var px = [UInt8](repeating: 255, count: W * H * 4)
        for y in 0..<H {
            let v = 1 - (Float(y) + 0.5) / Float(H) * 2     // +1 up .. -1 down
            for x in 0..<W {
                let u = (Float(x) + 0.5) / Float(W) * 2 * Float.pi
                let top = SIMD3<Float>(0.55, 0.68, 0.68), mid = SIMD3<Float>(0.10, 0.17, 0.18), low = SIMD3<Float>(0.50, 0.45, 0.36)
                var c = v > 0 ? simd_mix(mid, top, SIMD3(repeating: pow(v, 1.6))) : simd_mix(mid, low, SIMD3(repeating: pow(-v, 0.8)))
                // the bar overhead, long along x
                let dir = SIMD3<Float>(sqrt(max(0, 1 - v * v)) * cos(u), v, sqrt(max(0, 1 - v * v)) * sin(u))
                let up = aqSmoothstep(0.75, 0.95, v + abs(dir.x) * 0.25)
                let bar = exp(-pow(dir.z / 0.11, 2)) * up
                let halo = exp(-pow(dir.z / 0.32, 2)) * up
                c += SIMD3<Float>(1.0, 0.98, 0.94) * (bar * 0.85 + halo * 0.18)
                // the room, dimly, through the front glass (+z): lifts the faces turned to the viewer
                let front = max(0, dir.z) * (1 - abs(v))
                c += SIMD3<Float>(0.30, 0.28, 0.25) * front * front
                // the backlit frosted film behind (-z) lights the backs of leaves and fish
                if background == .frosted { let back = max(0, -dir.z) * (1 - abs(v) * 0.6); c += SIMD3<Float>(0.30, 0.42, 0.50) * back * back }
                c *= tint
                let o = (y * W + x) * 4
                px[o] = AQBitmap.byte(min(1, c.x)); px[o + 1] = AQBitmap.byte(min(1, c.y)); px[o + 2] = AQBitmap.byte(min(1, c.z))
            }
        }
        return AQBitmap.image(width: W, height: H, rgba: px)
    }
}
