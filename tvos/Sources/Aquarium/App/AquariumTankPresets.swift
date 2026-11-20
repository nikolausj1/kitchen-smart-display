import Foundation
import SceneKit
import simd

// Tanks the viewer can change between (round 4, the Siri Remote swipe): a preset is a whole tank, not a
// reshuffle. A layout (with its stone and backdrop), a fish community, a lighting mood and a seed.
//
//   var cfg = AquariumStageConfig(); cfg.apply(AquariumTankPreset.named("Stone Garden")!)
//   let stage = AquariumStage.assemble(device: d, config: cfg)      // stage.mood is the preset's mood
//
// The community is plain data (species identifiers with counts) behind `AquariumCommunityAdapter`, which today
// maps it onto what `AquariumCast.install` and `AquariumBottomCrew.install` accept. INTEGRATION: the `fishlife`
// worker's data-driven cast (an `AquariumCast.Community`-style list) and the `species` worker's new species
// replace the adapter's body; the preset data does not change (align the identifiers below with theirs).
//
// Moods (`AquariumMood`) are a handful of light parameters that blend: the key's colour, strength and tilt, the
// light bar, the underwater surround, the shafts, the caustics, the water's in-scatter (haze), the exposure. The
// album sleeves have their own key (`AquariumLighting.keyClean`, category `sleeveCategory`), kept near white and
// above a floor in every mood, so the cover reads in its own colours even at night. `AquariumMoodController` also
// owns the tank light's level (0 off ... 1 on), which the tank-change transition dims and flickers back up.

// MARK: - Community

/// One species in a community: its key and how many, plus the optional roster fields of the `fishlife` worker's
/// `AquariumCommunity` entry (how many are in view at once, how long one stays before swimming off, the group size),
/// nil for the species' defaults. INTEGRATION: map each member one to one onto an `AquariumCommunity` entry; build
/// with `AquariumCast.speciesBuilders[species]`.
public struct AquariumCommunityMember: Equatable, Codable {
    public var species: String
    public var count: Int
    public var inView: Int?
    public var dwell: Double?
    public var groupSize: Int?
    public init(_ species: String, _ count: Int, inView: Int? = nil, dwell: Double? = nil, groupSize: Int? = nil) {
        self.species = species; self.count = count; self.inView = inView; self.dwell = dwell; self.groupSize = groupSize
    }
}

/// Who lives in the tank. Identifiers in use today (the adapter knows these):
/// fish `cardinal_tetra`, `angelfish`, `puffer`, `bristlenose_pleco`, `pearl_gourami`;
/// bottom crew `crayfish`, `corydoras`, `shrimp`, `nerite_snail` (the progress snail: always added by the adapter).
/// Others (the species worker's new fish, e.g. `rummynose_tetra`, `harlequin_rasbora`, `otocinclus`) are carried
/// as data and ignored by today's adapter (see `AquariumCommunityAdapter.unsupported`).
public struct AquariumTankCommunity: Equatable, Codable {
    public var members: [AquariumCommunityMember]
    /// Integration: one of `AquariumCommunity.named` for the fish (the roster's fish members are then ignored; its
    /// bottom crew and other animals still count).
    public var named: String?
    public init(_ members: [AquariumCommunityMember], named: String? = nil) { self.members = members; self.named = named }
    public func count(_ species: String) -> Int { members.filter { $0.species == species }.reduce(0) { $0 + $1.count } }
    public func has(_ species: String) -> Bool { count(species) > 0 }

    /// The round 3 cast (what the app showed before presets).
    public static let classic = AquariumTankCommunity([
        .init("cardinal_tetra", 25), .init("angelfish", 2), .init("puffer", 1), .init("bristlenose_pleco", 1),
        .init("pearl_gourami", 2), .init("crayfish", 1), .init("corydoras", 5), .init("shrimp", 6), .init("nerite_snail", 1)])
}

/// Maps a community onto today's install calls. Replace the body when the data-driven cast lands.
public enum AquariumCommunityAdapter {
    public struct Plan: Equatable {
        public var tetraCount: Int
        public var pleco: Bool
        public var gourami: Bool
        /// Today's `AquariumCast.install` always builds the angelfish pair and the puffer; these record what the
        /// community wants so the integration can honour it (and the report can say what was not).
        public var angelfish: Bool
        public var puffer: Bool
        public var crew: AquariumBottomCrew.Members
        /// Any free-swimming fish at all (a jellyfish tank has none: the cast is not installed, the crew still is).
        public var anyFish: Bool = true
    }

    public static let known: Set<String> = ["cardinal_tetra", "angelfish", "puffer", "bristlenose_pleco", "pearl_gourami",
                                            "crayfish", "corydoras", "shrimp", "nerite_snail",
                                            "octopus", "moon_jelly", "sea_nettle", "nudibranch", "cuttlefish"]   // soft bodies: AquariumSoftBodies.builders
    /// Members that are not fish (built by the soft-body component, `AquariumSoftBodies.builders`).
    public static let nonFish: Set<String> = ["octopus", "jelly", "moon_jelly", "sea_nettle", "nudibranch", "cuttlefish"]

    public static func plan(_ c: AquariumTankCommunity) -> Plan {
        var crew: AquariumBottomCrew.Members = [.snail]   // the snail is the progress bar: every tank has it
        if c.has("crayfish") { crew.insert(.crayfish) }
        if c.has("corydoras") { crew.insert(.corydoras) }
        if c.has("shrimp") { crew.insert(.shrimp) }
        let crewKeys: Set<String> = ["crayfish", "corydoras", "shrimp", "nerite_snail"]
        // round 4c: only the freshwater fish today's install builds count (a reef's clownfish and tang, unknown here,
        // must not bring the angelfish pair and the puffer with them; integration maps the marine keys)
        let anyFish = c.members.contains { $0.count > 0 && known.contains($0.species) && !crewKeys.contains($0.species) && !nonFish.contains($0.species) }
            // QA (round 4): a named community or a built marine or new species counts too. Without this, Coral Reef
            // (clownfish, tang, chromis), Night Reef ("reefbig": lionfish, tang, mandarins) and Mangrove ("archers":
            // archerfish, hatchetfish, tetras) never installed the cast and showed no fish at all.
            || !c.fishCommunity(name: "plan", quiet: true).members.isEmpty
        return Plan(tetraCount: c.count("cardinal_tetra"), pleco: c.has("bristlenose_pleco"), gourami: c.has("pearl_gourami"),
                    angelfish: c.has("angelfish"), puffer: c.has("puffer"), crew: crew, anyFish: anyFish)
    }

    /// What today's adapter cannot honour (species it does not know, and big fish it cannot leave out).
    public static func unsupported(_ c: AquariumTankCommunity) -> [String] {
        // integration: the fish community honours every species that is built (fishCommunity); what is left is keys
        // nobody builds yet
        c.members.map(\.species).filter { k in
            !AquariumTankCommunity.notFish.contains(k) && !(AquariumTankCommunity.fishKeys[k].map { AquariumTankCommunity.baseFish.contains($0) || AquariumCast.speciesBuilders[$0] != nil } ?? false)
        }
    }
}

// MARK: - Mood

/// A lighting mood: a few parameters, all multipliers or colours relative to the round 3 look (midday = identity).
public struct AquariumMood: Equatable {
    public var name: String
    /// The overhead key (caustic gobo, shadows): linear colour and strength (x 1500).
    public var keyColor: SIMD3<Float>
    public var key: Float
    /// Tilt of the key from straight down, about z (radians; + comes from the left): long slanting shadows.
    public var keyTilt: Float
    /// Shadow softness (the key's shadow radius, cm at the bed).
    public var shadowRadius: Float
    /// The light bar's area light: colour and strength (x 900).
    public var barColor: SIMD3<Float>
    public var bar: Float
    /// The underwater surround (lighting environment intensity, x 2.4) and its tint (per channel; the tinted
    /// surround is a cached image, switched at the end of a blend, never per frame).
    public var ambient: Float
    public var ambientTint: SIMD3<Float> = SIMD3(1, 1, 1)
    /// The light shafts (x their gain) and the caustic contrast on the bed (the gobo's intensity, 1 full).
    public var shafts: Float
    public var caustics: Float
    /// The water's in-scatter: strength and tint (multiplies the medium's haze per channel).
    public var haze: Float
    public var hazeTint: SIMD3<Float>
    /// Exposure offset added to the camera's (stops).
    public var exposure: Float
    /// Camera saturation (1 = as rendered).
    public var saturation: Float
    /// The album key: how much of the mood's colour it takes (0 white, 1 the key's colour) and its minimum
    /// strength (x 1500), so the cover stays readable and correctly coloured in the dark moods.
    public var sleeveTint: Float
    public var sleeveFloor: Float
    /// How lively the fish are (1 day, about 0.3 resting low at night). Published on `AquariumScene.fishActivity`;
    /// the fish read it once their integration lands.
    public var fishActivity: Float
    /// Round 4c: fluorescence (the anemones' and corals' glow) relative to the light (1; actinic blue about 2.2).
    public var fluorescence: Float = 1

    public static let midday = AquariumMood(name: "Midday", keyColor: SIMD3(1.0, 0.975, 0.94), key: 1, keyTilt: 0, shadowRadius: 10,
                                            barColor: SIMD3(1.0, 0.98, 0.95), bar: 1, ambient: 1, shafts: 1, caustics: 1,
                                            haze: 1, hazeTint: SIMD3(1, 1, 1), exposure: 0, saturation: 1,
                                            sleeveTint: 0.35, sleeveFloor: 1, fishActivity: 1)
    /// Warm, low sun through a window: amber key from the left, long shafts, deeper shadows, a little less fill.
    public static let afternoon = AquariumMood(name: "Late Afternoon", keyColor: SIMD3(1.0, 0.84, 0.52), key: 1.05, keyTilt: 0.30, shadowRadius: 7,
                                               barColor: SIMD3(1.0, 0.86, 0.70), bar: 0.55, ambient: 0.78, ambientTint: SIMD3(1.08, 0.98, 0.85), shafts: 1.9, caustics: 1,
                                               haze: 0.95, hazeTint: SIMD3(1.25, 1.0, 0.72), exposure: 0.05, saturation: 1.04,
                                               sleeveTint: 0.25, sleeveFloor: 0.95, fishActivity: 0.95)
    /// Flat, cool daylight: no hard sun, faint caustics, soft shadows, more fill.
    public static let overcast = AquariumMood(name: "Overcast", keyColor: SIMD3(0.88, 0.94, 1.0), key: 0.55, keyTilt: -0.05, shadowRadius: 22,
                                              barColor: SIMD3(0.92, 0.97, 1.0), bar: 1.25, ambient: 1.35, ambientTint: SIMD3(0.95, 1.0, 1.06), shafts: 0.3, caustics: 0.35,
                                              haze: 1.05, hazeTint: SIMD3(0.92, 1.0, 1.08), exposure: 0.2, saturation: 0.9,
                                              sleeveTint: 0.2, sleeveFloor: 0.9, fishActivity: 0.85)
    /// The tank light winding down at the end of the day: rose-amber, dim, the room going dark around it.
    // second pass: rose and violet (the sky after sunset), clearly apart from the golden afternoon
    public static let dusk = AquariumMood(name: "Dusk", keyColor: SIMD3(0.95, 0.50, 0.62), key: 0.34, keyTilt: 0.12, shadowRadius: 12,
                                          barColor: SIMD3(0.85, 0.55, 0.80), bar: 0.32, ambient: 0.45, ambientTint: SIMD3(0.80, 0.70, 1.05), shafts: 0.8, caustics: 0.9,
                                          haze: 0.45, hazeTint: SIMD3(0.90, 0.65, 1.20), exposure: 0.1, saturation: 0.92,
                                          sleeveTint: 0.2, sleeveFloor: 0.75, fishActivity: 0.6)
    /// The blue moonlight LED: a cold glow from above, slow shimmering caustics, the fish resting low.
    public static let moonlight = AquariumMood(name: "Moonlight", keyColor: SIMD3(0.30, 0.50, 1.0), key: 0.20, keyTilt: 0, shadowRadius: 14,
                                               barColor: SIMD3(0.30, 0.48, 1.0), bar: 0.05, ambient: 0.22, ambientTint: SIMD3(0.30, 0.55, 1.25),
                                               shafts: 0.6, caustics: 1.35,
                                               haze: 0.25, hazeTint: SIMD3(0.35, 0.70, 1.4), exposure: 0.05, saturation: 0.72,
                                               // the album lit dimly by the room, not by the moon LED: true colours, no glow
                                               sleeveTint: 0, sleeveFloor: 0.2, fishActivity: 0.25)

    /// Round 4b: the blackwater creek's light, dim and amber through a canopy, dappled.
    public static let blackwater = AquariumMood(name: "Blackwater", keyColor: SIMD3(1.0, 0.80, 0.52), key: 0.62, keyTilt: 0.22, shadowRadius: 8,
                                                barColor: SIMD3(1.0, 0.82, 0.6), bar: 0.35, ambient: 0.5, ambientTint: SIMD3(1.0, 0.82, 0.55),
                                                shafts: 1.5, caustics: 1.25, haze: 0.9, hazeTint: SIMD3(1, 1, 1), exposure: 0.15, saturation: 1.05,
                                                sleeveTint: 0.15, sleeveFloor: 0.8, fishActivity: 0.8)
    /// Round 4b: the iwagumi's bright clean light: strong key, crisp caustics, clear open water.
    public static let bright = AquariumMood(name: "Bright", keyColor: SIMD3(1.0, 0.99, 0.97), key: 1.2, keyTilt: -0.04, shadowRadius: 9,
                                            barColor: SIMD3(1.0, 1.0, 1.0), bar: 1.15, ambient: 1.1, shafts: 0.8, caustics: 1.1,
                                            haze: 0.75, hazeTint: SIMD3(0.95, 1.0, 1.05), exposure: -0.05, saturation: 1.05,
                                            sleeveTint: 0.2, sleeveFloor: 1, fishActivity: 1)

    /// Round 4c: reef light, crisp blue-white LEDs (about 14000 K), strong shimmer.
    // round 4e: brighter (reef tanks are bright), crisp shadows, strong shimmer
    public static let reef = AquariumMood(name: "Reef", keyColor: SIMD3(0.90, 0.95, 1.0), key: 1.6, keyTilt: 0.04, shadowRadius: 3.5,
                                          barColor: SIMD3(0.85, 0.92, 1.0), bar: 1.2, ambient: 1.35, ambientTint: SIMD3(0.92, 0.98, 1.06),
                                          shafts: 1.5, caustics: 1.15, haze: 0.7, hazeTint: SIMD3(0.8, 1.0, 1.2), exposure: 0.3, saturation: 1.15,
                                          sleeveTint: 0.15, sleeveFloor: 1, fishActivity: 1, fluorescence: 1.2)
    /// Round 4c: the actinic dusk of a reef tank: only the blue channels on, the anemones and corals fluorescing.
    public static let actinic = AquariumMood(name: "Actinic", keyColor: SIMD3(0.30, 0.40, 1.0), key: 0.45, keyTilt: 0, shadowRadius: 9,
                                             barColor: SIMD3(0.35, 0.35, 1.0), bar: 0.35, ambient: 0.35, ambientTint: SIMD3(0.45, 0.55, 1.3),
                                             shafts: 0.9, caustics: 1.4, haze: 0.4, hazeTint: SIMD3(0.5, 0.65, 1.5), exposure: 0.2, saturation: 0.95,
                                             sleeveTint: 0, sleeveFloor: 0.3, fishActivity: 0.55, fluorescence: 3.4)
    /// Round 4c: a public aquarium's jellyfish tank: the open water lit deep blue from behind, black below.
    public static let jelly = AquariumMood(name: "Jelly", keyColor: SIMD3(0.55, 0.70, 1.0), key: 0.3, keyTilt: 0, shadowRadius: 18,
                                           barColor: SIMD3(0.5, 0.7, 1.0), bar: 0.25, ambient: 0.35, ambientTint: SIMD3(0.2, 0.45, 1.3),
                                           shafts: 0.5, caustics: 0.5, haze: 0.45, hazeTint: SIMD3(0.08, 0.35, 1.35), exposure: -0.1, saturation: 1.05,
                                           sleeveTint: 0, sleeveFloor: 0.45, fishActivity: 0.6, fluorescence: 1)

    /// Round 4f: a low sun from one side: deep amber key slanting in, long shafts, the room dark around it.
    public static let lowSun = AquariumMood(name: "Low Sun", keyColor: SIMD3(1.0, 0.62, 0.30), key: 0.95, keyTilt: 0.5, shadowRadius: 5,
                                            barColor: SIMD3(1.0, 0.70, 0.45), bar: 0.25, ambient: 0.5, ambientTint: SIMD3(1.1, 0.85, 0.6),
                                            shafts: 2.6, caustics: 1.2, haze: 0.9, hazeTint: SIMD3(1.4, 0.9, 0.5), exposure: 0.1, saturation: 1.1,
                                            sleeveTint: 0.2, sleeveFloor: 0.9, fishActivity: 0.8)
    /// Round 4f: under a dense canopy: dim green-gold light, deep shade, a few bright flecks.
    public static let canopy = AquariumMood(name: "Canopy", keyColor: SIMD3(0.95, 0.92, 0.65), key: 0.6, keyTilt: 0.18, shadowRadius: 4,
                                            barColor: SIMD3(0.85, 0.95, 0.70), bar: 0.35, ambient: 0.5, ambientTint: SIMD3(0.85, 1.05, 0.75),
                                            shafts: 1.6, caustics: 1.5, haze: 0.9, hazeTint: SIMD3(0.85, 1.15, 0.7), exposure: 0.1, saturation: 1.05,
                                            sleeveTint: 0.15, sleeveFloor: 0.9, fishActivity: 0.85)
    /// Round 4g: Moon Pool's own night: the moonlight coming in low from the top left corner (soft slanting shafts).
    public static var moonCorner: AquariumMood {
        var m = AquariumMood.moonlight
        m.name = "Moon Corner"; m.keyTilt = 0.42; m.shafts = 1.1; m.key = 0.24
        return m
    }
    public static let all: [AquariumMood] = [.lowSun, .canopy, .midday, .afternoon, .overcast, .dusk, .moonlight, .blackwater, .bright, .reef, .actinic, .jelly]
    public static func named(_ s: String) -> AquariumMood? {
        let k = s.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        return all.first { $0.name.lowercased().replacingOccurrences(of: " ", with: "") == k }
            ?? (k == "afternoon" ? .afternoon : (k == "night" || k == "moon" ? .moonlight : nil))
    }

    /// Linear blend, a to b.
    public static func mix(_ a: AquariumMood, _ b: AquariumMood, _ t: Float) -> AquariumMood {
        func m(_ x: Float, _ y: Float) -> Float { x + (y - x) * t }
        func v(_ x: SIMD3<Float>, _ y: SIMD3<Float>) -> SIMD3<Float> { x + (y - x) * t }
        return AquariumMood(name: t < 0.5 ? a.name : b.name, keyColor: v(a.keyColor, b.keyColor), key: m(a.key, b.key), keyTilt: m(a.keyTilt, b.keyTilt),
                            shadowRadius: m(a.shadowRadius, b.shadowRadius), barColor: v(a.barColor, b.barColor), bar: m(a.bar, b.bar),
                            ambient: m(a.ambient, b.ambient), ambientTint: t < 1 ? a.ambientTint : b.ambientTint, shafts: m(a.shafts, b.shafts), caustics: m(a.caustics, b.caustics),
                            haze: m(a.haze, b.haze), hazeTint: v(a.hazeTint, b.hazeTint), exposure: m(a.exposure, b.exposure),
                            saturation: m(a.saturation, b.saturation), sleeveTint: m(a.sleeveTint, b.sleeveTint),
                            sleeveFloor: m(a.sleeveFloor, b.sleeveFloor), fishActivity: m(a.fishActivity, b.fishActivity),
                            fluorescence: m(a.fluorescence, b.fluorescence))
    }
}

/// Applies a mood (and the tank light's level) to a built scene. Call `update(time:)` once a frame before
/// `AquariumScene.update` (render thread); it does nothing while nothing changes.
public final class AquariumMoodController {
    public private(set) var mood: AquariumMood
    private weak var scene: AquariumScene?
    private var from: AquariumMood
    private var target: AquariumMood
    private var blendStart: Double = -1
    private var blendSeconds: Double = 0
    /// The tank light, 0 (off) ... 1 (on). Set directly, or animate with `dim` / `lightUp`.
    public private(set) var level: Float = 1
    private var levelAnim: (start: Double, kind: LevelKind)?
    private enum LevelKind { case dim(Double, Float), lightUp(Double) }
    private var dirty = true
    private var hazeMaterials: [SCNMaterial] = []
    private var transMaterials: [(SCNMaterial, SIMD3<Float>)] = []
    private var glowMaterials: [(SCNMaterial, Float)] = []
    private var emissionMaterials: [(SCNMaterial, CGFloat)] = []
    private var fishTerms: [(SCNMaterial, String, Float)] = []
    private var baseHaze = SIMD3<Float>(0.06, 0.10, 0.12)
    private var baseExposure: CGFloat = 0.55
    private var baseSaturation: CGFloat = 1
    private var keyEuler = SIMD3<Float>(-Float.pi / 2, 0, 0)
    private var envTint = SIMD3<Float>(1, 1, 1)
    private var lastApplied: (mood: AquariumMood, level: Float)?
    /// The clock the animations run on (the caller's scene time).
    private var now: Double = 0

    /// Appended to the rock's surface modifier on a reef (`rockTint`): coralline algae patches.
    static let corallineSurface = """
    {   // aq_coralline (round 4g: crusts and plates, not dots): bare rock cream and tan; coralline in large irregular
        // patches with ragged borders that merge, most on lit upward faces and edges, coverage varying rock to rock;
        // fine speckle; pits and pores only as dark detail in the normal and the occlusion
        float3 cwp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
        float3 cwn = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
        float3 base = _surface.diffuse.rgb;
        float lum = dot(base, float3(0.3, 0.5, 0.2));
        // smooth low-frequency field: sums of sines along rotated axes (no grid, no repeat in view)
        float lo = sin(dot(cwp, float3(0.071, 0.043, 0.052)) + 1.7) + sin(dot(cwp, float3(-0.049, 0.067, 0.038)) + 0.4)
                 + 0.7 * sin(dot(cwp, float3(0.112, -0.083, 0.095)) + 2.9);
        float mid = sin(dot(cwp, float3(0.31, 0.27, -0.22)) + 0.3) * sin(dot(cwp, float3(-0.26, 0.33, 0.29)) + 1.1);
        float hi = sin(dot(cwp, float3(1.13, 0.91, -0.77))) * sin(dot(cwp, float3(-0.83, 1.21, 0.97)) + 0.5);
        float rockVar = sin(dot(cwp, float3(0.021, 0.0, 0.017)) * 3.0 + 0.8);       // coverage varies rock to rock
        float up = saturate(cwn.y * 0.8 + 0.35);                                     // lit tops and edges
        float field = lo * 0.45 + mid * 0.35 + hi * 0.12 + up * 0.55 + rockVar * 0.25;
        float crust = smoothstep(-0.12, 0.16, field);                                 // ragged borders from mid/hi
        float3 bare = mix(float3(0.95, 0.82, 0.60), float3(0.78, 0.70, 0.56), saturate(mid + 0.5)) * (0.78 + lum * 0.6);
        float hue = saturate(lo * 0.4 + 0.35 + hi * 0.1);
        float3 coral = mix(float3(0.88, 0.40, 0.60), float3(0.55, 0.26, 0.62), hue);   // pink to mauve
        coral = mix(coral, float3(0.45, 0.13, 0.22), smoothstep(0.55, 0.9, -lo * 0.5 + mid * 0.4));   // maroon plates
        float3 c = mix(bare, coral * (0.6 + lum * 0.6), crust);
        // fine speckle: tiny light and dark flecks in the crust and on bare rock
        float sp = sin(dot(cwp, float3(4.7, 3.9, -4.3))) * sin(dot(cwp, float3(-3.7, 5.1, 4.1)));
        c *= 1.0 + sp * 0.08;
        // undersides and crevices dark
        c *= mix(0.4, 1.0, saturate(cwn.y * 0.6 + 0.65));
        float cl = dot(c, float3(0.3, 0.5, 0.2));
        c = max(float3(0.0), cl + (c - cl) * 1.35) * float3(1.06, 1.0, 0.9);
        _surface.diffuse.rgb = c;
        // pits and pores: in the normal and the occlusion only
        float pit = sin(dot(cwp, float3(2.9, 2.3, -2.6)) + mid * 3.0) * sin(dot(cwp, float3(-2.4, 3.1, 2.7)) + lo * 2.0);
        _surface.ambientOcclusion *= 1.0 - smoothstep(0.55, 0.9, pit) * 0.3 * saturate(hi + 0.6);
        _surface.normal = normalize(_surface.normal + float3(hi, pit * 0.4, mid) * 0.12);
        _surface.roughness = saturate(_surface.roughness + crust * 0.08);
    }
    """

    /// The tank's water (the preset's style), applied once at init.
    public let water: AquariumWaterStyle
    /// Round 4g: the water before the style (for a style that clears over time).
    private var clearSigma = SIMD3<Float>(repeating: 0), clearHaze = SIMD3<Float>(repeating: 0)
    private var clearStep = -1
    /// Round 4f: the live rock's materials (reef): darkened under actinic light so the glowing animals carry the tank.
    private var rockMaterials: [SCNMaterial] = []

    public init(scene: AquariumScene, mood: AquariumMood, water: AquariumWaterStyle = .clear) {
        self.scene = scene
        self.water = water
        self.mood = mood; self.from = mood; self.target = mood
        clearSigma = scene.medium.sigma; clearHaze = scene.medium.haze
        scene.medium.sigma *= water.extinction
        scene.medium.haze *= water.haze
        if let f = scene.flowField as? AquariumFilterFlow {
            f.outflowSpeed *= water.flow; f.turbulence *= water.flow; f.circulation *= water.flow
        }
        scene.caustics?.drift *= water.surface
        if let t = water.rockTint, let rocks = scene.scene.rootNode.childNode(withName: "hardscape.rocks", recursively: true) {
            rocks.enumerateHierarchy { n, _ in
                for mat in n.geometry?.materials ?? [] {
                    rockMaterials.append(mat)
                    mat.multiply.contents = AQColor.aq(CGFloat(t.x), CGFloat(t.y), CGFloat(t.z))
                    // round 4d: coralline in patches (pink, mauve, maroon) with pale bare spots, from world position
                    if var mods = mat.shaderModifiers, let surf = mods[.surface], !surf.contains("aq_coralline") {
                        mods[.surface] = surf + "\n" + AquariumMoodController.corallineSurface
                        mat.shaderModifiers = mods
                    }
                }
            }
        }
        if let t = water.substrate {
            // the bed's materials (AquariumSand's nodes; the gravel worker's bed keeps the "sand" names): tint and lift
            let lift = max(t.x, max(t.y, t.z))
            // ripple marks on sand (the marine bed: a light one), none on a black floor
            let ripAmp: Float = water.grainScale < 1 ? 0.07 : 0, ripBase: Float = 1
            let tint = t / max(lift, 1e-3)
            scene.scene.rootNode.enumerateHierarchy { n, _ in
                guard (n.name ?? "").hasPrefix("sand"), let mats = n.geometry?.materials else { return }
                for mat in mats {
                    if mat.value(forKey: "aq_ownSubstrate") != nil { continue }   // round 6: the reef sand keeps its own colour
                    if water.grainScale != 1, let v = mat.value(forKey: "gv_param") as? NSValue {
                        var g = v.scnVector4Value
                        // SCNVector4's components are CGFloat on macOS and Float on tvOS
                        g.w = type(of: g.w).init(Float(g.w) * water.grainScale); g.y = type(of: g.y).init(Float(g.y) * water.grainScale)
                        mat.setValue(NSValue(scnVector4: g), forKey: "gv_param")
                    }
                    if var mods = mat.shaderModifiers, let surf = mods[.surface], !surf.contains("aq_substrate") {
                        // round 4d: the gravel bed computes its albedo in its shader; recolour it there (desaturate and
                        // scale: white coral sand, a black floor)
                        mods[.surface] = surf + "\n" + String(format: "{ // aq_substrate\n float sl = dot(_surface.diffuse.rgb, float3(0.3, 0.5, 0.2));\n _surface.diffuse.rgb = float3(%.3f, %.3f, %.3f) * 0.72 * clamp(0.95 + (sl - 0.22) * 0.25, 0.9, 1.05) * float3(1.0, 0.985, 0.96);\n _surface.emission.rgb *= 0.25;\n // MARKED (round 4g, remote): the gravel's macro darkening (mulm, contact shade) cut to a faint variation in this tint\n _surface.ambientOcclusion = 1.0 - (1.0 - _surface.ambientOcclusion) * 0.15;\n float3 rw = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;\n float rip = sin(rw.x * 0.85 + sin(rw.z * 0.23) * 2.4 + rw.z * 0.15);\n _surface.diffuse.rgb *= %.3f + %.3f * rip;\n}", t.x, t.y, t.z, ripBase, ripAmp)
                        mat.shaderModifiers = mods
                    } else {
                        // a plain textured material (the front cross-section strip when the gravel textures are not
                        // in): the colour itself, the grain kept in the normal map
                        let c = AQColor.aq(CGFloat(min(1, t.x * 0.72)), CGFloat(min(1, t.y * 0.72)), CGFloat(min(1, t.z * 0.72)))
                        mat.diffuse.contents = c
                        if mat.emission.contents != nil { mat.emission.contents = c }
                    }
                    mat.emission.intensity *= CGFloat(lift)
                }
            }
        }
        if let pm = scene.water.node.childNode(withName: "water.particles", recursively: false)?.geometry?.firstMaterial {
            pm.setValue(NSNumber(value: water.particles), forKey: "aq_particleGain")
        }
        baseHaze = scene.medium.haze
        baseExposure = scene.cameraNode.camera?.exposureOffset ?? 0.55
        baseSaturation = scene.cameraNode.camera?.saturation ?? 1
        collectHazeMaterials()
        apply()
    }

    /// Every material whose shader adds the water's in-scatter (found once; new materials built later, the
    /// sleeves, get the mood's haze from `AquariumMedium.haze`, which `apply` keeps current).
    public func collectHazeMaterials() {
        guard let scene else { return }
        var seen = Set<ObjectIdentifier>()
        var list: [SCNMaterial] = []
        scene.scene.rootNode.enumerateHierarchy { n, _ in
            for m in n.geometry?.materials ?? [] where !seen.contains(ObjectIdentifier(m)) {
                seen.insert(ObjectIdentifier(m))
                if m.shaderModifiers?.values.contains(where: { $0.contains("aq_haze") }) == true { list.append(m) }
            }
        }
        hazeMaterials = list
        // light-independent terms that must follow the tank light: the plants' and the reef's backlit glow
        // (aq_trans), the reef's fluorescence (aq_glow), emission (the sand's lift)
        var tr: [(SCNMaterial, SIMD3<Float>)] = [], gl: [(SCNMaterial, Float)] = [], em: [(SCNMaterial, CGFloat)] = []
        fishTerms.removeAll()
        seen.removeAll()
        scene.scene.rootNode.enumerateHierarchy { n, _ in
            for m in n.geometry?.materials ?? [] where !seen.contains(ObjectIdentifier(m)) {
                seen.insert(ObjectIdentifier(m))
                let src = m.shaderModifiers?.values.joined() ?? ""
                if src.contains("aq_trans"), let v = m.value(forKey: "aq_trans") as? NSValue { let c = v.scnVector3Value; tr.append((m, SIMD3(Float(c.x), Float(c.y), Float(c.z)))) }
                if src.contains("aq_glow"), let v = m.value(forKey: "aq_glow") as? NSNumber { gl.append((m, v.floatValue)) }
                // the fish's sheen, iridescence and backlit glow (emission terms set once at build)
                for k in ["fs_backlit", "fs_sheen", "fs_iridGlow"] where src.contains(k) {
                    if let v = m.value(forKey: k) as? NSNumber { fishTerms.append((m, k, v.floatValue)) }
                }
                if m.emission.contents != nil, m.emission.intensity > 0, !(m.emission.contents is AQColor) { em.append((m, m.emission.intensity)) }
            }
        }
        transMaterials = tr; glowMaterials = gl; emissionMaterials = em
        dirty = true
    }

    /// Blend to `mood` over `seconds` (0: at once), starting at the next update.
    public func set(_ mood: AquariumMood, seconds: Double = 0) {
        from = self.mood; target = mood
        blendSeconds = seconds; blendStart = seconds > 0 ? -1 : -2
        if seconds <= 0 { self.mood = mood; dirty = true }
    }

    /// Set the light level at once (e.g. 0 for a stage that is about to be lit up).
    public func setLevel(_ l: Float) { level = l; levelAnim = nil; dirty = true }
    /// Dim the tank light to `to` over `seconds` (a smooth ease, as a dimmer controller does).
    public func dim(to: Float = 0, seconds: Double = 0.9) { levelAnim = (-1, .dim(seconds, to)); fromLevel = level }
    /// Bring the tank light up: the tube strikes with a couple of flickers, then settles (about 1.3 s).
    public func lightUp() { levelAnim = (-1, .lightUp(1.3)); fromLevel = level }
    private var fromLevel: Float = 1
    /// True while a dim or light-up is running.
    public var animating: Bool { levelAnim != nil }

    /// The level curve of the tube striking, at `u` seconds: a dim pre-glow, two flickers, on, a last dip.
    public static func strike(_ u: Double) -> Float {
        let keys: [(Double, Float)] = [(0, 0), (0.10, 0.04), (0.16, 0.55), (0.22, 0.08), (0.34, 0.12), (0.40, 0.85), (0.47, 0.35),
                                       (0.55, 0.95), (0.80, 0.9), (1.30, 1)]
        guard u < keys.last!.0 else { return 1 }
        for i in 1..<keys.count where u < keys[i].0 {
            let (t0, v0) = keys[i - 1], (t1, v1) = keys[i]
            let f = Float((u - t0) / (t1 - t0))
            return v0 + (v1 - v0) * f
        }
        return 1
    }

    public func update(time: Double) {
        now = time
        // round 4g: a style that clears (the day after a water change): the milkiness fades over `clearsOver` seconds,
        // in 24 steps (each step pushes the water values to the materials once)
        if let span = water.clearsOver, let sc = scene {
            let step = Int(min(1, time / span) * 24)
            if step != clearStep {
                clearStep = step
                let f = Float(step) / 24 * 0.85
                sc.medium.sigma = clearSigma * simd_mix(water.extinction, SIMD3(repeating: 1), SIMD3(repeating: f))
                baseHaze = clearHaze * simd_mix(water.haze, SIMD3(repeating: 1), SIMD3(repeating: f))
                lastApplied = nil; lastMaterialKey = nil; dirty = true
            }
        }
        if blendStart == -1 { blendStart = time }
        if blendSeconds > 0 && blendStart >= 0 {
            let t = Float(min(1, max(0, (time - blendStart) / blendSeconds)))
            let e = t * t * (3 - 2 * t)
            mood = AquariumMood.mix(from, target, e)
            dirty = true
            if t >= 1 { blendSeconds = 0; mood = target }
        }
        if var a = levelAnim {
            if a.start < 0 { a.start = time; levelAnim = a }
            let u = time - a.start
            switch a.kind {
            case .dim(let s, let to):
                let t = Float(min(1, u / max(0.01, s)))
                let e = t * t * (3 - 2 * t)
                level = fromLevel + (to - fromLevel) * e
                if t >= 1 { levelAnim = nil }
            case .lightUp(let s):
                level = fromLevel + (1 - fromLevel) * Self.strike(u)
                if u >= s { level = 1; levelAnim = nil }
            }
            dirty = true
        }
        if dirty { apply() }
    }

    /// Push the current mood and level into the scene's lights, camera and materials.
    public func apply() {
        dirty = false
        guard let scene else { return }
        let m = mood, L = level
        if let last = lastApplied, last.mood == m, last.level == L { return }
        let lit = scene.lighting
        // The tank light off is not black: the room's light still comes in through the front glass (the
        // surround keeps a little), and the eye adapts (exposure falls only part of the way).
        lit.key.color = AQColor.aq(CGFloat(m.keyColor.x), CGFloat(m.keyColor.y), CGFloat(m.keyColor.z))
        lit.key.intensity = CGFloat(1500 * m.key * L)
        lit.key.shadowRadius = CGFloat(m.shadowRadius)
        lit.key.gobo?.intensity = CGFloat(m.caustics)
        let sc = simd_mix(SIMD3<Float>(1.0, 0.975, 0.94), m.keyColor, SIMD3(repeating: m.sleeveTint))
        lit.keyClean.color = AQColor.aq(CGFloat(sc.x), CGFloat(sc.y), CGFloat(sc.z))
        lit.keyClean.intensity = CGFloat(1500 * max(m.key, m.sleeveFloor) * L)
        lit.keyClean.shadowRadius = CGFloat(m.shadowRadius)
        let e = SIMD3<Float>(-Float.pi / 2, 0, m.keyTilt)
        if e != keyEuler {
            keyEuler = e
            for name in ["lighting.key", "lighting.keyClean"] {
                scene.scene.rootNode.childNode(withName: name, recursively: true)?.simdEulerAngles = e
            }
        }
        lit.bar.color = AQColor.aq(CGFloat(m.barColor.x), CGFloat(m.barColor.y), CGFloat(m.barColor.z))
        lit.bar.intensity = CGFloat(900 * m.bar * L)
        scene.scene.lightingEnvironment.intensity = CGFloat(2.4 * m.ambient * (0.08 + 0.92 * L))
        if m.ambientTint != envTint {
            envTint = m.ambientTint
            scene.scene.lightingEnvironment.contents = AquariumLighting.environment(background: scene.options.background, tint: m.ambientTint)
        }
        // shafts: the gain thinShafts set (doubled on the governor's thin tier) times the mood and level
        let sheets = scene.water.node.childNodes.filter { ($0.name ?? "").hasPrefix("water.shaft") }
        let thin = sheets.enumerated().contains { $0.offset % 2 == 1 && $0.element.isHidden }
        let g = scene.water.shaftGain * (thin ? 2 : 1) * m.shafts * L
        for n in sheets { n.geometry?.firstMaterial?.setValue(NSNumber(value: g), forKey: "aq_shaftGain") }
        // the water's in-scatter is lit by the tank light
        let h = baseHaze * m.hazeTint * (m.haze * (0.06 + 0.94 * L))
        scene.medium.haze = h
        // the per-material terms are a few hundred setValue calls: during a dim or a strike they follow the light in
        // steps (the light, exposure and shafts above move every frame and carry the motion), at rest exactly
        let f = L * (0.4 * m.key + 0.6 * m.ambient)
        let settled = levelAnim == nil && blendSeconds == 0
        let matKey = SIMD4<Float>(f, L, m.haze, m.hazeTint.x + m.hazeTint.y * 3 + m.hazeTint.z * 7)
        if settled || lastMaterialKey == nil || simd_reduce_max(simd_abs(matKey - lastMaterialKey!)) > 0.07 {
            lastMaterialKey = matKey
            applyMaterials(m, L: L, f: f, haze: h)
        }
        if let cam = scene.cameraNode.camera {
            cam.exposureOffset = baseExposure + CGFloat(m.exposure) - CGFloat(1 - L) * 2.2
            cam.saturation = baseSaturation * CGFloat(m.saturation)
        }
        scene.fishActivity = m.fishActivity
        if let t = water.rockTint, !rockMaterials.isEmpty {
            let k = CGFloat(m.fluorescence > 2 ? 0.38 : 1)
            for mat in rockMaterials { mat.multiply.contents = AQColor.aq(CGFloat(t.x) * k, CGFloat(t.y) * k, CGFloat(t.z) * k) }
        }
        lastApplied = (m, L)
    }

    private var lastMaterialKey: SIMD4<Float>?

    private func applyMaterials(_ m: AquariumMood, L: Float, f: Float, haze h: SIMD3<Float>) {
        let hv = NSValue(scnVector3: SCNVector3(h))
        for mat in hazeMaterials { mat.setValue(hv, forKey: "aq_haze") }
        // the glow through thin leaves is the key and the surround shining through them; fluorescence needs
        // the light to excite it but holds up better under the blue moonlight than white light falls
        for (mat, b) in transMaterials { mat.setValue(NSValue(scnVector3: SCNVector3(b * f)), forKey: "aq_trans") }
        for (mat, b) in glowMaterials { mat.setValue(NSNumber(value: b * L * m.fluorescence * min(1, 0.35 + 0.65 * f + (m.keyColor.z - m.keyColor.x) * 0.5)), forKey: "aq_glow") }
        for (mat, b) in emissionMaterials { mat.emission.intensity = b * CGFloat(0.06 + 0.94 * f) }
        // the fish's sheen and backlit glow fall faster than the light (round 4b: angelfish read self-lit at night)
        for (mat, k, b) in fishTerms { mat.setValue(NSNumber(value: b * f * min(1, f * 1.4)), forKey: k) }
        // the water itself (the preset's style): extinction, constant per tank
        let sv = NSValue(scnVector3: SCNVector3(scene?.medium.sigma ?? .zero))
        for mat in hazeMaterials { mat.setValue(sv, forKey: "aq_sigma") }
    }
}

// MARK: - Water

/// The water a tank is filled with (round 4b): how it absorbs (per channel, x the show-tank water), its in-scatter
/// (per channel), the suspended particles, the filter's flow and how fast the surface moves.
public struct AquariumWaterStyle: Equatable {
    public var name: String
    public var extinction: SIMD3<Float>
    public var haze: SIMD3<Float>
    public var particles: Float
    public var flow: Float
    public var surface: Float
    /// Round 4c: the bed's colour, multiplied into the sand or gravel and brightened (white coral sand, a black
    /// floor); nil leaves it as built.
    public var substrate: SIMD3<Float>? = nil
    /// Round 4c: a tint over the rock (coralline algae on live rock: pink and mauve); nil leaves it.
    public var rockTint: SIMD3<Float>? = nil
    /// Round 4g: the haze clears over this many seconds of running (nil: never).
    public var clearsOver: Double? = nil
    /// Round 4g: the bed's grain scale (marine sand finer than the gravel: about a third).
    public var grainScale: Float = 1

    public static let clear = AquariumWaterStyle(name: "Clear", extinction: SIMD3(1, 1, 1), haze: SIMD3(1, 1, 1), particles: 1, flow: 1, surface: 1)
    /// A planted tank a week after the water change: a faint green cast.
    public static let green = AquariumWaterStyle(name: "Slightly Green", extinction: SIMD3(1.8, 1.0, 2.0), haze: SIMD3(0.85, 1.25, 0.8), particles: 1.3, flow: 1, surface: 1)
    /// Tannins from wood and leaves: blue and green absorbed, the water amber, the far side brown.
    public static let tea = AquariumWaterStyle(name: "Tea-Stained", extinction: SIMD3(1.4, 3.4, 7.5), haze: SIMD3(1.6, 0.95, 0.38), particles: 1.6, flow: 0.8, surface: 0.8,
                                               substrate: SIMD3(0.55, 0.42, 0.30))   // a dark, silty creek bed under the leaves
    /// Just after a water change: faintly milky with fine particles.
    public static let milky = AquariumWaterStyle(name: "Faintly Milky", extinction: SIMD3(2.6, 2.6, 2.5), haze: SIMD3(3.4, 3.5, 3.6), particles: 3.5, flow: 1.1, surface: 1.1, clearsOver: 600)
    /// A river tank: crystal clear, the pump turned up, the surface broken.
    /// Round 4c: reef water, very clear and blue (red light gone first).
    public static let marine = AquariumWaterStyle(name: "Marine", extinction: SIMD3(1.5, 0.7, 0.5), haze: SIMD3(0.6, 0.95, 1.35), particles: 0.8, flow: 1.4, surface: 1.5,
                                                  substrate: SIMD3(1.25, 1.24, 1.18),   // white coral sand
                                                  rockTint: SIMD3(1.0, 0.92, 0.97),      // coralline on the live rock (patches in the shader)
                                                  grainScale: 0.3)                       // fine coral sand
    /// Round 4c: the jellyfish tank: deep blue haze, few particles, a slow circular current.
    public static let openWater = AquariumWaterStyle(name: "Open Water", extinction: SIMD3(3.0, 1.3, 0.6), haze: SIMD3(0.3, 0.9, 1.7), particles: 0.6, flow: 0.6, surface: 0.6,
                                                     substrate: SIMD3(0.012, 0.012, 0.016))   // a black floor
    public static let river = AquariumWaterStyle(name: "River", extinction: SIMD3(0.8, 0.8, 0.8), haze: SIMD3(0.8, 0.9, 1.0), particles: 1.8, flow: 2.4, surface: 2.6)
}

// MARK: - Presets

public struct AquariumTankPreset: Equatable {
    public var name: String
    /// One line for the name card and logs.
    public var blurb: String
    public var layout: AquariumLayoutChoice
    public var stone: AquariumStone?
    public var background: AquariumBackground
    public var community: AquariumTankCommunity
    public var mood: AquariumMood
    public var water: AquariumWaterStyle
    public var seed: UInt64
    /// Round 4 (extras): the treasure chest ornament (`AquariumTreasureChest`), on in a few tanks.
    public var treasureChest = false
    /// Floating plant rafts as a share of the default (round 4d, plants); see `AquariumOptions.floatingPlants`.
    public var floatingPlants: Float {
        switch name {
        case "Jungle": return 2
        case "Blackwater Creek": return 1.7
        case "River Rock", "Jellyfish", "Stone Garden": return 0   // (an iwagumi keeps a clear surface)
        default: return 1
        }
    }
    /// Integration (lead, owner's taste): the anemones, urchins and feather dusters live in the classic planted tanks;
    /// the tanks that are a specific natural place (blackwater creek, iwagumi, river, jungle) have none.
    public var livingDecor: Bool { !["Blackwater Creek", "Stone Garden", "River Rock", "Jungle", "Mangrove"].contains(name) }

    public init(name: String, blurb: String, layout: AquariumLayoutChoice, stone: AquariumStone? = nil, background: AquariumBackground = .black,
                community: AquariumTankCommunity, mood: AquariumMood, water: AquariumWaterStyle = .clear, seed: UInt64,
                treasureChest: Bool = false) {
        self.name = name; self.blurb = blurb; self.layout = layout; self.stone = stone; self.background = background
        self.community = community; self.mood = mood; self.water = water; self.seed = seed; self.treasureChest = treasureChest
    }

    /// The tanks the swipe offers (right goes forward, wrapping): the catalog without the tanks whose animals are not
    /// in this build yet (round 4 integration: an empty reef or jellyfish tank must not reach the TV).
    public static let all: [AquariumTankPreset] = catalog.filter { $0.community.hasBuiltAnimals }
    /// Animal keys built outside the fish community (soft-bodied animals and the like) that exist in this build; the
    /// component that builds them adds its key (e.g. "jelly", "octopus") so tanks of only those animals are offered.
    public static var otherAnimals: Set<String> = Set(AquariumSoftBodies.builders.keys).union(["jelly"])

    /// Every tank, in swipe order.
    public static let catalog: [AquariumTankPreset] = [
        AquariumTankPreset(name: "Cardinal Stream", blurb: "Spiderwood and a dragon-stone cave, the full community, bright midday",
                           layout: .a, community: AquariumTankCommunity(AquariumTankCommunity.classic.members, named: "southamerican"), mood: .midday, seed: 401),
        AquariumTankPreset(name: "Blackwater Creek", blurb: "Roots and fallen branches in tea-stained water, dappled amber light",
                           layout: .f, stone: .dragon,
                           community: AquariumTankCommunity([.init("cardinal_tetra", 30, groupSize: 30), .init("discus", 3), .init("corydoras", 6),
                                                             .init("bristlenose_pleco", 1), .init("nerite_snail", 1)]),
                           mood: .blackwater, water: .tea, seed: 409, treasureChest: true),
        AquariumTankPreset(name: "Coral Reef", blurb: "Live rock arches and caves, anemones everywhere, a big host anemone for the clownfish",
                           layout: .i, stone: .dragon,
                           community: AquariumTankCommunity([.init("clownfish", 2), .init("bluetang", 1), .init("chromis", 8, groupSize: 8),
                                                             .init("octopus", 1), .init("nudibranch", 3), .init("shrimp", 4), .init("nerite_snail", 1),
                                                             .init("seahorse", 3), .init("gardeneel", 8), .init("mantis", 1)], named: "reef"),
                           mood: .reef, water: .marine, seed: 412),
        AquariumTankPreset(name: "Stone Garden", blurb: "An iwagumi: pale stones on an open carpet, bright clean light, one big school",
                           layout: .k, stone: .seiryu,
                           community: AquariumTankCommunity([.init("cardinal_tetra", 45, groupSize: 45), .init("rummynose_tetra", 20), .init("otocinclus", 4),
                                                             .init("shrimp", 8), .init("nerite_snail", 1)], named: "bigschool"),
                           mood: .bright, seed: 402),
        AquariumTankPreset(name: "Jungle", blurb: "Under a dense canopy: tall plants on every side, shade and flecks of sun",
                           layout: .h,
                           community: AquariumTankCommunity([.init("angelfish", 2), .init("pearl_gourami", 2), .init("cardinal_tetra", 20),
                                                             .init("crayfish", 1), .init("shrimp", 8), .init("nerite_snail", 1)], named: "asian"),
                           mood: .canopy, water: .green, seed: 410),
        AquariumTankPreset(name: "Night Reef", blurb: "A darker reef of caves under actinic blue: lionfish, tangs and mandarins",
                           layout: .i, stone: .dragon,
                           community: AquariumTankCommunity([.init("octopus", 1), .init("nerite_snail", 1)], named: "reefbig"),
                           mood: .actinic, water: .marine, seed: 414),
        AquariumTankPreset(name: "Mangrove", blurb: "Arching roots in brackish water, archerfish watching the air above",
                           layout: .d, stone: .dragon,
                           community: AquariumTankCommunity([.init("nerite_snail", 1)], named: "archers"),
                           mood: .afternoon, water: .green, seed: 415),
        AquariumTankPreset(name: "Jellyfish", blurb: "Open blue water over a dark floor, jellyfish drifting in a slow circle",
                           layout: .j, stone: .seiryu,
                           community: AquariumTankCommunity([.init("jelly", 14), .init("nerite_snail", 1)]),
                           mood: .jelly, water: .openWater, seed: 413),
        AquariumTankPreset(name: "River Rock", blurb: "Water-worn cobbles in a strong current, bright ripples, almost no plants",
                           layout: .g, stone: .seiryu,
                           community: AquariumTankCommunity([.init("zebra_danio", 22, groupSize: 6), .init("clown_loach", 4),   // QA: the preset keys (fishKeys), not the fish keys: River Rock had no fish
                                                      .init("bristlenose_pleco", 1), .init("corydoras", 6), .init("nerite_snail", 1)], named: nil),
                           mood: .midday, water: .river, seed: 411),
        AquariumTankPreset(name: "Twilight Ledge", blurb: "The ledge and its cave in a low amber sun, long shafts from one side",
                           layout: .e, stone: .dragon,
                           community: AquariumTankCommunity([.init("puffer", 1), .init("cardinal_tetra", 14), .init("bristlenose_pleco", 1),
                                                             .init("crayfish", 1), .init("corydoras", 5), .init("nerite_snail", 1)], named: "centrepiece"),
                           mood: .lowSun, seed: 404, treasureChest: true),
        AquariumTankPreset(name: "Moon Pool", blurb: "Three dark stones in blue moonlight, the fish resting low",
                           layout: .c, stone: .dragon,
                           community: AquariumTankCommunity([.init("cardinal_tetra", 30), .init("angelfish", 2), .init("shrimp", 8),
                                                             .init("nerite_snail", 1)], named: "quiet"),
                           mood: .moonCorner, seed: 405),
        AquariumTankPreset(name: "Bright Water", blurb: "The wood arch against a lit backdrop, the day after a water change",
                           layout: .d, stone: .seiryu, background: .frosted,
                           community: AquariumTankCommunity([.init("cardinal_tetra", 28), .init("harlequin_rasbora", 16), .init("pearl_gourami", 2),
                                                             .init("bristlenose_pleco", 1), .init("corydoras", 6), .init("nerite_snail", 1)], named: "barbs"),
                           mood: .midday, water: .milky, seed: 406, treasureChest: true),
    ]

    public static func named(_ s: String) -> AquariumTankPreset? {
        let k = s.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        if let i = Int(s), all.indices.contains(i) { return all[i] }
        return all.first { $0.name.lowercased().replacingOccurrences(of: " ", with: "") == k }
    }

    /// Index of a preset by name (nil: unknown, e.g. a name saved by an older build).
    public static func index(of name: String?) -> Int? { name.flatMap { n in all.firstIndex { $0.name == n } } }

    /// The preset `step` places from `index`, wrapping.
    public static func step(_ index: Int, by step: Int) -> Int {
        let n = all.count
        return ((index + step) % n + n) % n
    }
}

extension AquariumStageConfig {
    /// Configure the stage for a preset: its layout, stone, backdrop, seed, community and mood.
    public mutating func apply(_ p: AquariumTankPreset) {
        var o = AquariumOptions()
        o.layout = p.layout
        o.stone = p.stone
        o.background = p.background
        o.sleeveScale = sleeveScale
        // floating plants (round 4d, plants): dense on the jungle and blackwater surfaces, none in a river
        // (the flow would carry them off) or anything marine (the plant bed builds none on a reef anyway)
        o.floatingPlants = p.floatingPlants
        options = o
        seed = p.seed
        tankCommunity = p.community
        mood = p.mood
        water = p.water
        canopy = p.name == "Mangrove"
        moonDisc = p.name == "Moon Pool"
        treasureChest = p.treasureChest
        if !p.livingDecor { quality.reefDensity = 0 }
    }
}

// MARK: - Arriving in a new tank

extension AquariumSnail {
    /// Put the snail where `progress` says along this song's track at once (a new tank: it does not crawl over
    /// from the corner), the grazed track behind it.
    public func settle(progress p: Float?, playing pl: Bool, rate r: Float, song serial: Int) {
        setPlayback(progress: p, playing: pl, rate: r, song: serial, at: simTime)
        guard let p else { return }
        // integration: the snail climbs the side pane now (aq4/gravel), bottom to top over the song
        dir = 1
        travelStart = yMin
        y = yMin + (yMax - yMin) * min(1, max(0, p))
        speed = 0
    }
}

extension AquariumStage {
    /// What the new tank needs to know about the song on show, so it arrives as if it had always been there.
    public struct Arrival {
        public var track: AquariumSleeveDrop.Track?
        public var progress: Float?
        public var playing: Bool
        public var rate: Float
        public var song: Int
        public var airPump: Bool
        public init(track: AquariumSleeveDrop.Track?, progress: Float?, playing: Bool, rate: Float, song: Int, airPump: Bool) {
            self.track = track; self.progress = progress; self.playing = playing; self.rate = rate; self.song = song; self.airPump = airPump
        }
    }

    /// Build a whole tank for a swap, OFF the render thread, while the current one keeps running: the stage,
    /// the current song's sleeve already at rest on its spot (not dropped again), the snail at the song's
    /// progress, the first update done (pipelines compiled), and the tank light OFF, ready for `mood.lightUp()`.
    public static func assembleForSwap(device: MTLDevice?, tank: AquariumTankSpec = AquariumTankSpec(), config base: AquariumStageConfig,
                                       preset: AquariumTankPreset, arrival: Arrival?, warmSeconds: Double = 4) -> AquariumStage {
        var cfg = base
        cfg.apply(preset)
        let stage = assemble(device: device, tank: tank, config: cfg)
        if let a = arrival {
            if let tr = a.track {
                // synchronously on this (background) thread: planned and put at rest now, art and all
                let wasAsync = stage.sleeve.asynchronous
                stage.sleeve.asynchronous = false
                stage.sleeve.place(tr)
                stage.sleeve.asynchronous = wasAsync
                if cfg.live { stage.scene.prepare(stage.sleeve.node) }
            }
            stage.bottomCrew?.snail?.settle(progress: a.progress, playing: a.playing, rate: a.rate, song: a.song)
            stage.airPumpOn = a.airPump
        }
        if stage.mood == nil { stage.mood = AquariumMoodController(scene: stage.scene, mood: .midday) }
        stage.mood?.setLevel(0)
        stage.mood?.update(time: 0)
        stage.scene.update(time: 1.0 / 30)
        // a few seconds of life before it is shown (the fish leave their start positions), at 10 Hz: the
        // simulations step in fixed substeps inside; `swapClock` is where the director carries on from
        var t = 1.0 / 30
        while t < warmSeconds { t += 0.1; autoreleasepool { stage.scene.update(time: t) } }
        stage.swapClock = t
        return stage
    }
}


// MARK: - The preset roster as the fish community (round 4 integration)

extension AquariumTankCommunity {
    /// The presets' species identifiers to the fish community's keys (`AquariumCommunity.Member.species`).
    static let fishKeys: [String: String] = [
        "cardinal_tetra": "tetra", "rummynose_tetra": "rummynose", "harlequin_rasbora": "harlequin", "pearl_gourami": "gourami",
        "bristlenose_pleco": "pleco", "angelfish": "angelfish", "puffer": "puffer", "discus": "discus", "ram": "ram",
        "zebra_danio": "zebradanio", "tiger_barb": "tigerbarb", "clown_loach": "clownloach", "hatchetfish": "hatchet",
        "kuhli_loach": "kuhli", "betta": "betta",
        // the fish community's own keys pass through
        "tetra": "tetra", "rummynose": "rummynose", "harlequin": "harlequin", "gourami": "gourami", "pleco": "pleco",
        "zebradanio": "zebradanio", "tigerbarb": "tigerbarb", "clownloach": "clownloach", "hatchet": "hatchet", "kuhli": "kuhli",
        // marine (the reef preset only)
        "clownfish": "clownfish", "bluetang": "bluetang", "chromis": "chromis",
    ]
    /// Members built by other components (bottom crew, soft-bodied animals), not by the fish community.
    static let notFish: Set<String> = ["crayfish", "corydoras", "shrimp", "nerite_snail", "octopus", "jelly", "otocinclus",
                                       "seahorse", "gardeneel", "mantis", "axolotl"]   // critters: AquariumCritters builds them
    static let baseFish: Set<String> = ["tetra", "angelfish", "puffer", "gourami", "pleco"]

    /// The roster as an `AquariumCommunity`: each fish member takes its role, water, tempo and nerve from the same species
    /// in the ready-made communities (or the role's defaults), with the preset's count; on the lean (Apple TV) preset the
    /// count shrinks as that species does there. A key nobody builds yet is skipped with a log line, so every preset
    /// builds whatever is merged.
    /// Any animal of the roster (besides the bottom crew) is built in this build.
    public var hasBuiltAnimals: Bool {
        !fishCommunity(name: "check", quiet: true).members.isEmpty
            || members.contains { $0.count > 0 && AquariumTankPreset.otherAnimals.contains($0.species) }
    }

    public func fishCommunity(name: String, quiet: Bool = false) -> AquariumCommunity {
        if let n = named {
            if let c = AquariumCommunity.named[n] {
                // only the species this build has (a key nobody builds is skipped with a log line)
                var c2 = c
                c2.members = c.members.filter { m in
                    let ok = Self.baseFish.contains(m.species) || AquariumCast.speciesBuilders[m.species] != nil
                    if !ok && !quiet { print("Aquarium preset: species '\(m.species)' of community '\(n)' is not built in this build yet, skipped") }
                    return ok
                }
                return c2
            }
            if !quiet { print("Aquarium preset: unknown community '\(n)', using the roster") }
        }
        var templates: [String: AquariumCommunity.Member] = [:]
        for c in [AquariumCommunity.southAmerican, .asian, .barbs, .centrepiece, .quiet, .planted, .bigSchool] {
            for m in c.members where templates[m.species] == nil { templates[m.species] = m }
        }
        var out: [AquariumCommunity.Member] = []
        for m in members where m.count > 0 && !Self.notFish.contains(m.species) {
            guard let key = Self.fishKeys[m.species] else { if !quiet { print("Aquarium preset: unknown species '\(m.species)', skipped") }; continue }
            guard Self.baseFish.contains(key) || AquariumCast.speciesBuilders[key] != nil else {
                if !quiet { print("Aquarium preset: species '\(key)' is not built in this build yet, skipped") }; continue
            }
            var t = templates[key] ?? AquariumCommunity.Member(species: key, role: Self.defaultRole(key), count: m.count)
            let k = Float(m.count) / Float(max(1, t.count))
            let lean = t.countLean.map { max(1, Int((Float($0) * k).rounded())) }
            t = AquariumCommunity.Member(species: key, role: t.role, count: m.count, countLean: lean,
                                         inView: m.inView.map { max(0, min(m.count, $0 / 2))...min(m.count, $0) } ?? (t.role == .schooler ? max(1, m.count / 2)...m.count : nil),
                                         dwell: m.dwell.map { Float($0 * 0.6)...Float($0 * 1.4) } ?? t.dwell,
                                         groupSize: m.groupSize.map { min(m.count, max(1, $0 / 3))...min(m.count, $0) } ?? nil,
                                         weight: t.weight, presence: t.presence, band: t.band, boldness: t.boldness, netCatchable: t.netCatchable)
            out.append(t)
        }
        let w = out.reduce(Float(0)) { $0 + Float($1.inView.upperBound) * $1.weight }
        return AquariumCommunity(name: name, members: out, maxWeight: max(30, w * 0.9), minWeight: max(8, w * 0.3))
    }

    static func defaultRole(_ key: String) -> AquariumCommunity.Role {
        switch key {
        case "angelfish", "gourami", "ram", "clownfish": return .pair
        case "puffer", "discus", "betta", "bluetang": return .loner
        case "clownloach", "kuhli": return .bottom
        case "pleco": return .resident
        default: return .schooler
        }
    }
}
