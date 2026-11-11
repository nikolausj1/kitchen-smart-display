import Foundation
import SceneKit
import simd

/// The water as a participating medium: how much light it absorbs and scatters per centimetre, and the
/// colour of the haze it adds. Applied per material by a fragment shader modifier (AQShaders.aq_medium)
/// using the true path length through the water from the front glass to each point, so the back glass
/// 55 cm away loses contrast and turns green-blue while things against the front glass stay crisp.
///
/// Tuned for a clear, well-kept planted tank (a little tannin green), not murky. Cost: a few ALU ops per
/// fragment, no extra pass.
public final class AquariumMedium {
    /// Extinction per true cm (r, g, b). At 55 cm: about 70% red, 85% green, 82% blue survive.
    public var sigma = SIMD3<Float>(0.0068, 0.0030, 0.0036)
    /// In-scattered radiance (HDR, linear) at mid height; brighter and warmer near the surface.
    public var haze = SIMD3<Float>(0.050, 0.120, 0.112)
    public let zScale: Float
    public let waterline: Float

    /// Show-tank water: very clear, a touch of blue; the haze is the light bar's scatter, brighter in front
    /// of the backlit frosted film than in front of a black one.
    func configure(for background: AquariumBackground) {
        sigma = SIMD3<Float>(0.0042, 0.0019, 0.0022)
        haze = background == .frosted ? SIMD3<Float>(0.20, 0.30, 0.33) : SIMD3<Float>(0.07, 0.12, 0.14)
    }

    init(tank: AquariumTankSpec) {
        zScale = tank.apparentDepthScale
        waterline = tank.waterline
    }

    /// Install the medium on a material (opaque variant unless a custom fragment modifier is given).
    func apply(to m: SCNMaterial, fragment: String = AQShaders.mediumFragment, extra: [SCNShaderModifierEntryPoint: String] = [:]) {
        var mods = extra
        mods[.fragment] = fragment
        m.shaderModifiers = mods
        set(on: m)
    }

    func set(on m: SCNMaterial) {
        m.setValue(NSNumber(value: zScale), forKey: "aq_zScale")
        m.setValue(NSNumber(value: waterline), forKey: "aq_waterY")
        m.setValue(NSValue(scnVector3: SCNVector3(sigma)), forKey: "aq_sigma")
        m.setValue(NSValue(scnVector3: SCNVector3(haze)), forKey: "aq_haze")
    }
}
