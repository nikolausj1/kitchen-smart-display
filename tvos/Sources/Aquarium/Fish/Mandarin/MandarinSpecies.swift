import Foundation
import simd

// Owner, round 4 ("Mandarin dragonet and lionfish for colour and fins"): the mandarin dragonet (Synchiropus
// splendidus), 6 cm, one or two. The most ornate pattern in the sea (generated at high quality, a 2048 atlas). It
// hovers just over the rock and the sand on fluttering pectorals, hops a short way, stops, pecks (the school's peck
// errand, often), hops on: short, jerky moves with a fast pectoral flutter. AquariumFishSchool. Reef presets only.
extension FishSpecies {
    public static var mandarin: FishSpecies {
        var s = FishSpecies.communityBase(id: "mandarin", lengthCM: 6)
        s.lengthSpread = 0.05
        s.waveE0 = 0.06; s.tailAmp = 0.07; s.beatF0 = 2.5; s.beatF1 = 5
        s.thrustBL = 9; s.glideTau = 0.15                  // a hop, then it stops dead
        s.coastLow = 0.2...0.4; s.coastHigh = 1.3...1.8
        s.turnHover = 1.6
        s.pecHz = 9                                         // the hummingbird flutter
        s.cruiseBL = 0.5
        s.depthBand = 3...14
        s.schoolRadiusBL = 12; s.separationBL = 3; s.cohesionW = 0.15; s.alignW = 0.1; s.wanderW = 1.0
        s.dartEvery = 4...10; s.dartSpeed = 1.6
        s.eyeLook = FishEyeLook(inner: SIMD3(0.95, 0.55, 0.3), outer: SIMD3(0.55, 0.25, 0.4), pupil: 0.15)
        s.meshFinOpacity = 0.85
        s.meshPecOpacity = 0.6   // (reefremake r2: the fluttering pectorals must show: at 0.2 they vanished)
        s.cruiseBL = 0.9; s.dartSpeed = 1.5   // (r2: its hops on the gramma brain's bottom mode, quick and short)
        s.meshSkinGlow = 0.32   // (overnight, reeffish: its orange maze stays orange under the actinic blue; fishlook: 0.15 to 0.32,
                                // the night's fish light dims what it reflects, the glow is shaded with the body)
        return s
    }
}
