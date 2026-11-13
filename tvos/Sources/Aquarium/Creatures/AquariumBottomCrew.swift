import Foundation
import SceneKit
import simd

// The animals that live on the bottom and on the glass, in one call (what the app uses), modelled on
// AquariumCast.install:
//
//   let crew = AquariumBottomCrew.install(in: aq, scale: 1.8, seed: 0, cast: cast)
//
// adds the electric blue crayfish (articulated, walks, forages, threatens, tail-flips, hides in its den and
// sometimes hauls the retired sleeve away) and the snail on the front glass that is the song's progress bar
// (`crew.snail?.setPlayback(progress:playing:rate:)`). Animals that do not pass review stay behind flags
// (`AquariumBottomCrew.Members`).

public final class AquariumBottomCrew {
    public struct Members: OptionSet {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let crayfish = Members(rawValue: 1)
        public static let snail = Members(rawValue: 2)
        public static let corydoras = Members(rawValue: 4)
        public static let shrimp = Members(rawValue: 8)
        /// What the app installs.
        public static let standard: Members = [.crayfish, .snail, .corydoras, .shrimp]
    }
    /// The default members (look development can change it before the stage is assembled).
    /// Look development and the bench: `AQ_CREW=none|crayfish,snail,cory` overrides it.
    public static var defaultMembers: Members = {
        guard let v = ProcessInfo.processInfo.environment["AQ_CREW"] else { return .standard }
        var m: Members = []
        for k in v.split(separator: ",") {
            switch k { case "crayfish": m.insert(.crayfish); case "snail": m.insert(.snail); case "cory", "corydoras": m.insert(.corydoras); case "shrimp": m.insert(.shrimp); default: break }
        }
        return m
    }()

    public let crayfish: AquariumCrayfish?
    public let snail: AquariumSnail?
    public internal(set) var corydoras: AquariumCorydoras?
    public internal(set) var shrimp: AquariumShrimp?
    public let scale: Float
    let silt: CrayfishSilt

    init(crayfish: AquariumCrayfish?, snail: AquariumSnail?, silt: CrayfishSilt, scale: Float) {
        self.crayfish = crayfish; self.snail = snail; self.silt = silt; self.scale = scale
    }

    /// Build the crew and add it to the scene.
    /// - Parameters:
    ///   - scale: size relative to life (the crayfish 10 cm, the snail 2.8 cm shell), like the fish (1.8).
    ///   - seed: 0 keeps the scene's own random streams; any other value gives the crew its own.
    ///   - cast: the fish, so the crayfish sees them (FishSociety) and the puffer keeps an eye on it.
    @discardableResult
    public static func install(in scene: AquariumScene, scale: Float = AquariumCast.defaultScale, seed: UInt64 = 0,
                               cast: AquariumCast? = nil, members: Members? = nil,
                               wrap: ((AquariumAnimals) -> AquariumAnimals)? = nil) -> AquariumBottomCrew {
        let m = members ?? defaultMembers
        let rnd = seed == 0 ? scene.random : scene.random.fork("crew.\(seed)")
        let silt = CrayfishSilt(random: rnd.fork("crew.silt"), medium: scene.medium)
        scene.waterRoot.addChildNode(silt.node)
        var cray: AquariumCrayfish?
        if m.contains(.crayfish), let c = AquariumCrayfish(scene: scene, scale: scale, seed: seed &+ 11) {
            c.society = cast?.society
            c.siltNode = silt
            scene.addAnimals(wrap?(c) ?? c)
            // the puffer watches it as it watches everything that moves
            if let p = cast?.puffer { p.interestSources.append { [weak c] in c.map { [($0.position + SIMD3(0, 3, 0), 0.25)] } ?? [] } }
            cray = c
        }
        // cost measurement only: AQ_CRAY_COPIES=N adds N - 1 more crayfish (the bench divides the difference)
        if let n = Int(ProcessInfo.processInfo.environment["AQ_CRAY_COPIES"] ?? ""), n > 1, m.contains(.crayfish) {
            for i in 1..<n {
                if let c = AquariumCrayfish(scene: scene, scale: scale, seed: seed &+ 11 &+ UInt64(i) * 101,
                                            startAt: SIMD3(Float(i % 5) * 22 - 44, 0, -12 - Float(i / 5) * 14)) {
                    c.society = cast?.society; c.siltNode = silt
                    scene.addAnimals(wrap?(c) ?? c)
                }
            }
        }
        var snail: AquariumSnail?
        if m.contains(.snail) {
            let s = AquariumSnail(scene: scene, scale: scale, seed: seed &+ 23)
            s.society = cast?.society   // round 4: its tentacles flick back when a fish passes close
            scene.addAnimals(wrap?(s) ?? s)
            // on the end pane (round 4): no shadow worth drawing, kept out of the mirrors; one pass instead of five
            s.node.enumerateHierarchy { n, _ in n.categoryBitMask = 1; n.castsShadow = false }
            snail = s
        }
        let crew = AquariumBottomCrew(crayfish: cray, snail: snail, silt: silt, scale: scale)
        if m.contains(.corydoras) {
            let c = AquariumCorydoras(scene: scene, scale: scale, count: 5, seed: seed &+ 37)
            c.silt = silt
            scene.addAnimals(wrap?(c) ?? c)
            crew.corydoras = c
        }
        if m.contains(.shrimp), let s = AquariumShrimp(scene: scene, scale: scale, count: 5, seed: seed &+ 53) {
            scene.addAnimals(wrap?(s) ?? s)
            crew.shrimp = s
        }
        return crew
    }
}
