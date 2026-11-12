import Foundation
import Metal

// The standard Aquarium, assembled in one place (what the app shows and what the render tool's `--cast`
// builds, so the review captures are the product):
//
//   AquariumFishAssets.baseURL = <bundle>/Aquarium/fish
//   AquariumAssets.searchPaths = [<bundle>/Aquarium]
//   let show = AquariumShow(device: view.device, seed: dayNumber, quality: .appleTV)
//   view.scene = show.scene.scene; view.pointOfView = show.scene.cameraNode
//   per frame (render thread):  show.scene.update(time: t)
//   new song:                    show.sleeves.drop(track, at: t)       (place(track) for the first, no drop)
//
// - layout: a seeded pick from the open-sand pool (`AquariumLayoutChoice.random(seed:)`), black background;
// - the sleeve size (`AquariumOptions.sleeveScale`, default 1.3) reaches the scape (landing spots and plant
//   clear zones are resolved for it) and the sleeve physics alike;
// - the cast at 1.5x (`AquariumCast.install`), the tetras, the angelfish pair and the puffer;
// - the sleeve drop component installed on the scene.
public final class AquariumShow {
    public let scene: AquariumScene
    public let cast: AquariumCast?
    public let sleeves: AquariumSleeveDrop

    /// The product options for a seed: the seeded open-sand layout, black background, the default sleeve size.
    public static func standardOptions(layoutSeed: UInt64) -> AquariumOptions {
        var o = AquariumOptions()
        o.layout = AquariumLayoutChoice.random(seed: layoutSeed)
        o.background = .black
        o.sleeveScale = AquariumSleevePhysics.defaultScale
        return o
    }

    /// - Parameters:
    ///   - seed: the scene's seed (plants, sand, fish streams); also picks the layout unless `options` is given.
    ///   - options: override the product options (look development: `--layout`, `--background`).
    ///   - castScale: fish size relative to life (1.5; nil or 0 builds no fish).
    ///   - sleevePhysics: look development overrides; its scale should match `options.sleeveScale`.
    public init(device: MTLDevice?, seed: UInt64, tank: AquariumTankSpec = AquariumTankSpec(), quality: AquariumScene.Quality = .mac,
                options: AquariumOptions? = nil, castScale: Float? = AquariumCast.defaultScale,
                sleeveSeed: UInt64? = nil, sleevePhysics: AquariumSleevePhysics? = nil, buildSleeveVisuals: Bool = true) {
        let opts = options ?? AquariumShow.standardOptions(layoutSeed: seed)
        scene = AquariumScene(device: device, seed: seed, tank: tank, quality: quality, options: opts)
        if let s = castScale, s > 0 {
            cast = AquariumCast.install(in: scene, scale: s)
        } else {
            cast = nil
        }
        var phys = sleevePhysics ?? AquariumSleevePhysics(scale: opts.sleeveScale)
        if sleevePhysics == nil { phys.scale = opts.sleeveScale }
        sleeves = AquariumSleeveDrop(scene: scene, seed: sleeveSeed ?? seed, physics: phys, buildVisuals: buildSleeveVisuals)
        scene.sleeve = sleeves
    }
}
