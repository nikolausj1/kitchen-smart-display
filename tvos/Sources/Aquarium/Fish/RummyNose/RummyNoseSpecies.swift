import Foundation
import simd

// Round 4: the rummy-nose tetra (Hemigrammus bleheri), 4.5 cm. The tightest school in the hobby: a dozen fish turning as
// one, noses level, the red heads and the black-and-white tails flashing together. Generated mesh (one side plate,
// Meshy image-to-3D, decimated to 3.6 k triangles; the TV level 1.35 k), built by FishTemplate.make method C and swum by
// AquariumFishSchool like the cardinal tetra, with its own numbers: close spacing, strong alignment, steady quick
// cruising with short coasts, and it hardly ever darts off alone.
extension FishSpecies {
    public static var rummyNose: FishSpecies {
        var s = FishSpecies.communityBase(id: "rummynose", lengthCM: 4.5)
        s.tailAmp = 0.095; s.wavelength = 0.95; s.beatF0 = 3.4; s.beatF1 = 6.5
        s.thrustBL = 10; s.glideTau = 0.26
        s.coastLow = 0.72...0.86; s.coastHigh = 1.08...1.25     // steadier than the cardinal: little burst, little coast
        s.cruiseBL = 2.0
        s.depthBand = 10...30
        s.schoolRadiusBL = 5; s.separationBL = 0.85
        s.alignW = 2.0; s.cohesionW = 1.4; s.separationW = 1.9; s.wanderW = 0.05
        s.topologicalNeighbours = 6
        s.dartEvery = 18...45; s.dartSpeed = 2.0
        s.eyeLook = FishEyeLook(inner: SIMD3(0.92, 0.85, 0.7), outer: SIMD3(0.7, 0.2, 0.14), upper: SIMD3(0.85, 0.12, 0.1))
        s.meshFinOpacity = 0.5
        s.meshBodyTint = SIMD3(0.74, 0.8, 0.76)   // translucent greenish silver, not white
        return s
    }

    /// The shared start for the round 4 community species (method C only: the procedural fins are the tetra's and
    /// unused). Everything a species changes is set by its own file.
    static func communityBase(id: String, lengthCM: Float) -> FishSpecies {
        var s = FishSpecies.cardinalTetra
        s.id = id
        s.lengthCM = lengthCM
        s.lengthSpread = 0.1     // third pass: a spread of sizes (a few juveniles; the school clamps at 0.8)
        return s
    }
}
