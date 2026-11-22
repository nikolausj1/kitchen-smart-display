import Foundation
import SceneKit
import simd

// Round 4: back-of-tank traffic. More fish live in the tank than are in view: with the black film and the
// water's haze the back of the tank is dark, so a fish that swims to the back fades into the murk and is gone,
// and others come out of it the same way. The mix in front of the glass changes slowly over minutes.
//
// - `AquariumCommunity`: the roster as data (species, how many exist, how many may be in view, how long a
//   visit lasts). `AquariumCast.install(community:)` builds every member and the swipe presets can pass
//   their own. A species added later registers a builder in `AquariumCast.speciesBuilders`.
// - `FishVisit`: one fish's leaving and arriving (its steering, its murk). Each brain embeds one per fish.
// - `FishShade`: darkens a fish's own material copies with its murk (the haze of the medium still adds
//   in front of it, so a fully murked fish at the back is the colour of the back glass behind it: no alpha,
//   no ghost, no pop).
// - `AquariumPopulation`: the manager. Once a second it decides, from seeded random streams and the scene
//   state only (deterministic), whether someone leaves or arrives.

/// A named list of species with counts (the swipe presets feed these). A new species needs one builder
/// (`AquariumCast.speciesBuilders`) and one `Member` line: everything the traffic does with it comes from the
/// member's data (its role, its water, its tempo, its nerve), never from code per species.
public struct AquariumCommunity {
    /// How a species comes and goes (and the defaults it brings).
    public enum Role: String {
        case schooler      // comes and goes in groups, many in view (tetras, rummynose, harlequins, danios)
        case pair          // a pair, in or out together (angelfish, gouramis, rams)
        case loner         // one or two, each on its own (puffer, betta, discus)
        case bottom        // low water, leaves along the bottom at the back (loaches, corys)
        case resident      // never leaves (the pleco on the glass)
        case host          // tied to a place, never leaves (the clownfish in its anemone); any animal, fish or not
    }
    public struct Member {
        /// Species key: "tetra", "angelfish", "puffer", "gourami", "pleco", or a key in `AquariumCast.speciesBuilders`.
        public var species: String
        public var role: Role
        /// Individuals that exist (in view or out at the back), on the Mac and on the lean (Apple TV) preset.
        public var count: Int
        public var countLean: Int?
        /// How many may be in view at once (lean preset: scaled with the counts).
        public var inView: ClosedRange<Int>
        /// Seconds between changes of this member's wanted number in view (a visit's length).
        public var dwell: ClosedRange<Float>
        /// How many come or go at once.
        public var groupSize: ClosedRange<Int>
        /// Rough size on screen (tetra = 1), for the "never crowded" budget.
        public var weight: Float
        /// For members that come and go whole: the share of the time they are in view.
        public var presence: Float
        /// Its water (true cm above the floor of the tank): where its doors at the back are and where it heads in.
        public var band: ClosedRange<Float>
        /// 0 shy ... 1 bold: how soon it comes back out after the tank is disturbed (a sleeve, the net), and how near
        /// the front it heads when it arrives.
        public var boldness: Float
        /// 0 ... 1: how likely it is to be the one the net catches (0: never; the net picks among those in view).
        public var netCatchable: Float

        public init(species: String, role: Role, count: Int, countLean: Int? = nil, inView: ClosedRange<Int>? = nil,
                    dwell: ClosedRange<Float>? = nil, groupSize: ClosedRange<Int>? = nil, weight: Float = 1,
                    presence: Float? = nil, band: ClosedRange<Float>? = nil,
                    boldness: Float = 0.5, netCatchable: Float? = nil) {
            self.species = species; self.role = role; self.count = count; self.countLean = countLean
            switch role {
            case .schooler:
                self.inView = inView ?? max(1, count / 2)...count
                self.dwell = dwell ?? 50...140
                self.groupSize = groupSize ?? max(2, count / 12)...max(3, count / 5)
                self.band = band ?? 24...54
            case .pair:
                self.inView = inView ?? 0...count
                self.dwell = dwell ?? 60...200
                self.groupSize = groupSize ?? count...count
                self.band = band ?? 40...62
            case .loner:
                self.inView = inView ?? 0...count
                self.dwell = dwell ?? 70...220
                self.groupSize = groupSize ?? 1...1
                self.band = band ?? 18...50
            case .bottom:
                self.inView = inView ?? 0...count
                self.dwell = dwell ?? 60...180
                self.groupSize = groupSize ?? 1...max(1, count / 2)
                self.band = band ?? 4...14
            case .resident, .host:
                self.inView = inView ?? count...count
                self.dwell = dwell ?? 1e6...1e6
                self.groupSize = groupSize ?? 1...1
                self.band = band ?? 10...60
            }
            self.weight = weight
            self.presence = presence ?? (role == .pair ? 0.7 : 0.65)
            self.boldness = boldness
            self.netCatchable = netCatchable ?? (role == .schooler ? 1 : (role == .resident || role == .host || role == .bottom ? 0 : 0.5))
        }
        /// Comes and goes whole (all of it at once), not a few at a time.
        var whole: Bool { groupSize.lowerBound >= count || count == 1 }
        /// The member as built on a lean device (the Apple TV preset): its own count, the in-view range scaled.
        func lean(_ on: Bool) -> Member {
            // the member's own TV count, else `leanFraction` (80 percent) of its Mac count (the schools are batched, two
            // draws each, so the count costs little draw time); the governor thins further with `shed`
            guard on, role == .schooler else { return self }
            let c = countLean ?? max(1, Int((Float(count) * AquariumCommunity.leanFraction).rounded()))
            guard c != count else { return self }
            var m = self
            let k = Float(c) / Float(max(1, count))
            m.count = c
            m.inView = min(c, Int(Float(inView.lowerBound) * k))...min(c, max(1, Int(Float(inView.upperBound) * k)))
            if role == .schooler { m.groupSize = max(2, Int(Float(groupSize.lowerBound) * k))...max(3, Int(Float(groupSize.upperBound) * k)) }
            return m
        }
    }
    /// The share of each schooling member's count built on the lean (Apple TV) preset when it gives no `countLean`.
    public static var leanFraction: Float = 0.8
    public var name: String
    public var members: [Member]
    /// Screen budget (sum of weights in view) and the floor (never an empty tank).
    public var maxWeight: Float
    public var minWeight: Float
    public init(name: String, members: [Member], maxWeight: Float = 140, minWeight: Float = 45) {
        self.name = name; self.members = members; self.maxWeight = maxWeight; self.minWeight = minWeight
    }

    public func member(_ species: String) -> Member? { members.first { $0.species == species } }
    /// The community as built on a lean device (each member's `countLean`; the budget scaled with the school).
    public func lean(_ on: Bool) -> AquariumCommunity {
        guard on else { return self }
        var c = self
        c.members = members.map { $0.lean(true) }
        let k = c.members.reduce(Float(0)) { $0 + Float($1.inView.upperBound) * $1.weight } / max(1, members.reduce(Float(0)) { $0 + Float($1.inView.upperBound) * $1.weight })
        c.maxWeight = maxWeight * k; c.minWeight = minWeight * k
        return c
    }

    // Round 4 integration: real, different tanks built from the full species list (the swipe presets name them by
    // string: `AquariumCommunity.named`). Species keys: tetra, rummynose, harlequin, tigerbarb, zebradanio, ram,
    // clownloach, discus, hatchet, kuhli, angelfish, puffer, gourami, pleco (corydoras live in the bottom crew, always there).
    // Counts are Mac / Apple TV preset (`countLean`), tuned so the fish update stays at or under 2 ms on the TV.

    /// South American soft water (the default): cardinals and rummy-noses schooling at two heights, the discus and the
    /// angelfish gliding above, a pair of rams on the sand.
    public static let southAmerican = AquariumCommunity(name: "southamerican", members: [
        Member(species: "tetra", role: .schooler, count: 70, inView: 40...64, groupSize: 6...14, boldness: 0.6),
        Member(species: "rummynose", role: .schooler, count: 36, inView: 20...34, groupSize: 6...12, weight: 1.1, band: 12...30, boldness: 0.4),
        Member(species: "discus", role: .pair, count: 3, weight: 8, presence: 0.7, band: 28...52, boldness: 0.3, netCatchable: 0),
        Member(species: "angelfish", role: .pair, count: 2, weight: 6, presence: 0.6, band: 42...60, boldness: 0.4, netCatchable: 0),
        Member(species: "ram", role: .pair, count: 2, weight: 2, presence: 0.8, band: 7...18, boldness: 0.5, netCatchable: 0),
        Member(species: "hatchet", role: .schooler, count: 10, inView: 5...10, groupSize: 3...5, band: 70...76, boldness: 0.5),
        Member(species: "pleco", role: .resident, count: 1, weight: 0),
    ], maxWeight: 150, minWeight: 50)
    /// South-east Asian stream: a big copper harlequin shoal mid water, danios racing under the surface, clown loaches
    /// on the sand, the gouramis in the plants.
    public static let asian = AquariumCommunity(name: "asian", members: [
        Member(species: "harlequin", role: .schooler, count: 64, inView: 36...60, groupSize: 6...14, band: 22...46, boldness: 0.5),
        Member(species: "zebradanio", role: .schooler, count: 20, inView: 10...18, groupSize: 3...6, band: 56...72, boldness: 0.8),
        Member(species: "clownloach", role: .bottom, count: 3, inView: 1...3, groupSize: 1...3, weight: 3, band: 3...12, boldness: 0.6),
        Member(species: "kuhli", role: .bottom, count: 4, inView: 1...4, groupSize: 1...2, weight: 1, band: 2...7, boldness: 0.2),
        Member(species: "gourami", role: .pair, count: 2, weight: 4, presence: 0.7, band: 50...66, boldness: 0.3, netCatchable: 0.6),
        Member(species: "pleco", role: .resident, count: 1, weight: 0),
    ], maxWeight: 120, minWeight: 40)
    /// A lively barb tank: tiger barbs darting, danios at the top, harlequins, loaches; nothing long-finned (barbs nip).
    public static let barbs = AquariumCommunity(name: "barbs", members: [
        Member(species: "tigerbarb", role: .schooler, count: 16, inView: 8...14, groupSize: 3...6, weight: 1.3, band: 14...44, boldness: 0.9),
        Member(species: "zebradanio", role: .schooler, count: 20, inView: 10...18, groupSize: 3...6, band: 56...72, boldness: 0.8),
        Member(species: "harlequin", role: .schooler, count: 40, inView: 24...38, groupSize: 5...10, band: 22...46),
        Member(species: "clownloach", role: .bottom, count: 3, inView: 1...3, groupSize: 1...3, weight: 3, band: 3...12, boldness: 0.6),
        Member(species: "pleco", role: .resident, count: 1, weight: 0),
    ], maxWeight: 100, minWeight: 35)
    /// One huge cardinal school and little else (the school is the show).
    public static let bigSchool = AquariumCommunity(name: "bigschool", members: [
        Member(species: "tetra", role: .schooler, count: 140, inView: 100...136, groupSize: 10...24, boldness: 0.7),
        Member(species: "gourami", role: .pair, count: 2, weight: 4, presence: 0.3, band: 52...66, boldness: 0.3),
        Member(species: "pleco", role: .resident, count: 1, weight: 0),
    ], maxWeight: 160, minWeight: 70)
    /// The centrepiece: the puffer nearly always in view, with a few fast dither fish (danios, rummy-noses) that keep
    /// their distance; nothing slow enough to be eaten.
    public static let centrepiece = AquariumCommunity(name: "centrepiece", members: [
        Member(species: "puffer", role: .loner, count: 1, weight: 8, presence: 0.95, band: 14...36, boldness: 0.9, netCatchable: 0.9),
        Member(species: "zebradanio", role: .schooler, count: 16, inView: 10...16, groupSize: 3...5, band: 54...72, boldness: 0.8),
        Member(species: "rummynose", role: .schooler, count: 18, inView: 10...18, groupSize: 4...8, weight: 1.1, band: 24...46, boldness: 0.5),
        Member(species: "pleco", role: .resident, count: 1, weight: 0),
    ], maxWeight: 60, minWeight: 20)
    /// A quiet tank for the evening: a small harlequin shoal, the rams, the gouramis, long visits.
    public static let quiet = AquariumCommunity(name: "quiet", members: [
        Member(species: "harlequin", role: .schooler, count: 30, inView: 16...28, dwell: 120...300, groupSize: 4...8, band: 24...46, boldness: 0.4),
        Member(species: "ram", role: .pair, count: 2, dwell: 120...300, weight: 2, presence: 0.9, band: 7...18),
        Member(species: "gourami", role: .pair, count: 2, dwell: 120...300, weight: 4, presence: 0.8, band: 50...66),
        Member(species: "hatchet", role: .schooler, count: 8, inView: 4...8, dwell: 120...300, groupSize: 2...4, band: 70...76, boldness: 0.4),
        // a single betta when the species stream has built it (a loner; skipped until `FishSpecies.named("betta")` exists)
        Member(species: "betta", role: .loner, count: 1, weight: 2, presence: 0.8, band: 40...66, boldness: 0.6, netCatchable: 0),
        Member(species: "pleco", role: .resident, count: 1, weight: 0),
    ], maxWeight: 60, minWeight: 20)
    /// Round 4 first pass: the cardinal school and the round 3 big fish coming and going (kept for the presets).
    public static let planted = AquariumCommunity(name: "planted", members: [
        Member(species: "tetra", role: .schooler, count: 110, inView: 64...96, groupSize: 8...18, boldness: 0.6),
        Member(species: "angelfish", role: .pair, count: 2, weight: 6, presence: 0.75, band: 42...60, boldness: 0.4, netCatchable: 0.2),
        Member(species: "puffer", role: .loner, count: 1, weight: 8, presence: 0.7, band: 14...34, boldness: 0.8, netCatchable: 0.8),
        Member(species: "gourami", role: .pair, count: 2, weight: 4, presence: 0.6, band: 50...66, boldness: 0.3, netCatchable: 0.6),
        Member(species: "pleco", role: .resident, count: 1, weight: 0),
    ])
    /// Saltwater (the reef layouts): the hosting clownfish pair in its anemone and the blue tang sweeping past. Open for
    /// the reef's other animals by key (octopus, jelly, cuttlefish, nudibranch, seahorse, gardeneel, mantis, lionfish,
    /// mandarin): each needs a builder in `AquariumCast.speciesBuilders` and a line here; nothing else.
    public static let reef = AquariumCommunity(name: "reef", members: [
        Member(species: "clownfish", role: .host, count: 2, weight: 2),
        Member(species: "bluetang", role: .loner, count: 1, weight: 5, presence: 0.75, band: 18...62, boldness: 0.6, netCatchable: 0),
        Member(species: "mandarin", role: .loner, count: 1, weight: 1, presence: 0.8, band: 3...14, boldness: 0.4, netCatchable: 0),
    ], maxWeight: 40, minWeight: 2)
    /// Species pass 3: a bigger reef, the lionfish (it would eat clownfish, so none here), the tang, a mandarin pair.
    public static let reefBig = AquariumCommunity(name: "reefbig", members: [
        Member(species: "lionfish", role: .resident, count: 1, weight: 8),
        Member(species: "bluetang", role: .loner, count: 1, weight: 5, presence: 0.75, band: 18...62, boldness: 0.6, netCatchable: 0),
        Member(species: "mandarin", role: .pair, count: 2, weight: 1, presence: 0.8, band: 3...14, boldness: 0.4, netCatchable: 0),
    ], maxWeight: 40, minWeight: 2)
    /// Species pass 3: the archerfish shooting flies off the frame over the water, hatchetfish beside them, cardinals.
    public static let archers = AquariumCommunity(name: "archers", members: [
        Member(species: "archerfish", role: .resident, count: 3, weight: 3),
        Member(species: "hatchet", role: .schooler, count: 10, inView: 5...10, groupSize: 3...5, band: 66...72, boldness: 0.5),
        Member(species: "tetra", role: .schooler, count: 50, inView: 30...46, groupSize: 6...14, boldness: 0.6),
        Member(species: "pleco", role: .resident, count: 1, weight: 0),
    ], maxWeight: 80, minWeight: 20)
    // MARK: The three tanks of the swipe (Justin's review, 2026-11-20: Bright Water, Cardinal Stream, Night Reef)
    //
    // Each tank has its own community here, named in `AquariumTankPreset.catalog` (`named:`). To add a species to a
    // tank: (1) its builder in `AquariumCast.speciesBuilders` (a school: its id in `speciesIDs`; an animal with its own
    // brain: a line in `schoolBuilders()`; a critter: `AquariumCritters.register`), (2) a `Member` line in that tank's
    // community below. Soft-bodied animals and critters (octopus, cuttlefish, jellies, garden eels) are not fish: they go
    // in the preset's roster (`AquariumTankCommunity` members) instead. Counts are Mac / Apple TV (`countLean`).

    /// Bright Water (Justin: "too sparse ... a couple more interesting fish"): the barb tank's schools made bigger, with
    /// a betta as the hero, the pearl gourami pair (from Stone Garden: "the larger fish with the orange bellies") and the
    /// banded archerfish trio from Mangrove ("white bellies and the black stripes on top") under the surface.
    public static let brightWater = AquariumCommunity(name: "brightwater", members: [
        // (brightfish: the harlequins 56/46 -> 48/40, the tiger barbs 20/16 -> 18/14 and the danios 22/18 -> 20/16, to make
        // room on screen for the angelfish pair and the rams below)
        Member(species: "harlequin", role: .schooler, count: 48, countLean: 40, inView: 30...46, groupSize: 6...12, band: 22...46),
        Member(species: "tigerbarb", role: .schooler, count: 18, countLean: 14, inView: 9...16, groupSize: 3...6, weight: 1.3, band: 14...44, boldness: 0.9),
        Member(species: "zebradanio", role: .schooler, count: 20, countLean: 16, inView: 11...18, groupSize: 3...6, band: 52...66, boldness: 0.8),
        // (aqm/betta) the betta remade as one generated mesh with its long fins (Betta/AquariumBetta.swift); its own brain
        // ranges over the plant tops and the upper water and goes up for air, so the band reaches the surface
        Member(species: "betta", role: .loner, count: 1, weight: 2, presence: 0.95, band: 50...68, boldness: 0.85, netCatchable: 0),
        Member(species: "gourami", role: .pair, count: 2, weight: 4, presence: 0.8, band: 46...64, boldness: 0.4, netCatchable: 0.4),
        Member(species: "archerfish", role: .resident, count: 3, weight: 3),
        // overnight (brightfish, Justin: "angelfish + german blue ram pair + silver dollars", replacing the arowana): the
        // angelfish pair in the open water over the arch, the rams low by the plants. (silverdollar package) the five
        // silver dollars (SilverDollar/), now a generated mesh (scripts/aquarium/README.md, "Silver dollar"); the
        // hand-painted reshaped discus they replace read as clay discs.
        Member(species: "angelfish", role: .pair, count: 2, weight: 6, presence: 0.85, band: 40...60, boldness: 0.45, netCatchable: 0),
        Member(species: "ram", role: .pair, count: 2, weight: 2, presence: 0.9, band: 7...18, boldness: 0.5, netCatchable: 0),
        Member(species: "silverdollar", role: .pair, count: 5, weight: 5, presence: 0.85, band: 24...48, boldness: 0.3, netCatchable: 0),
        Member(species: "clownloach", role: .bottom, count: 3, inView: 1...3, groupSize: 1...3, weight: 3, band: 3...12, boldness: 0.6),
        Member(species: "pleco", role: .resident, count: 1, weight: 0),
    ], maxWeight: 135, minWeight: 50)
    /// Cardinal Stream (Justin likes how many fish there are): the South American schools as they were, the discus cut to
    /// two ("we only need two for this size fish tank"), Jungle's clown loaches (the "yellow fish with the orange fins and
    /// the black stripes") as a pair on the sand, and the puffer as a curious loner.
    public static let cardinalStream = AquariumCommunity(name: "cardinalstream", members: [
        Member(species: "tetra", role: .schooler, count: 70, inView: 40...64, groupSize: 6...14, boldness: 0.6),
        Member(species: "rummynose", role: .schooler, count: 36, inView: 20...34, groupSize: 6...12, weight: 1.1, band: 12...30, boldness: 0.4),
        Member(species: "discus", role: .pair, count: 2, weight: 8, presence: 0.7, band: 28...52, boldness: 0.3, netCatchable: 0),
        Member(species: "angelfish", role: .pair, count: 2, weight: 6, presence: 0.6, band: 42...60, boldness: 0.4, netCatchable: 0),
        Member(species: "puffer", role: .loner, count: 1, weight: 8, presence: 0.85, band: 14...40, boldness: 0.9, netCatchable: 0.7),
        Member(species: "ram", role: .pair, count: 2, weight: 2, presence: 0.8, band: 7...18, boldness: 0.5, netCatchable: 0),
        Member(species: "clownloach", role: .bottom, count: 2, inView: 1...2, groupSize: 2...2, weight: 3, band: 3...12, boldness: 0.6),
        Member(species: "hatchet", role: .schooler, count: 10, inView: 5...10, groupSize: 3...5, band: 70...76, boldness: 0.5),
        Member(species: "pleco", role: .resident, count: 1, weight: 0),
    ], maxWeight: 165, minWeight: 50)
    /// Night Reef: the lionfish, the tang and the mandarin pair, with the clownfish pair hosting in the big anemone
    /// (Justin's call; in a real reef a lionfish would hunt them). No octopus, never seahorses. Later packages add the
    /// moray, the cuttlefish and a small reef shark here (fish) or in the preset's roster (soft bodies, critters).
    public static let nightReef = AquariumCommunity(name: "nightreef", members: [
        Member(species: "clownfish", role: .host, count: 2, weight: 2),
        Member(species: "lionfish", role: .resident, count: 1, weight: 8),
        Member(species: "bluetang", role: .loner, count: 1, weight: 5, presence: 0.75, band: 18...62, boldness: 0.6, netCatchable: 0),
        Member(species: "mandarin", role: .pair, count: 2, weight: 1, presence: 0.8, band: 3...14, boldness: 0.4, netCatchable: 0),
        // overnight (reeffish): "more fish ... cool and exotic": a yellow tang, a small school of blue-green chromis over the
        // reef and two royal grammas by the rock (all in view all the time: the tank is small and they are the show)
        Member(species: "yellowtang", role: .resident, count: 1, weight: 4),
        // (the chromis are out: under the actinic light the shared skin shader lights their blue-green as a neon stripe
        // and they read as flat cyan cut-outs; the species, its builder and its skin stay for a later pass)
        Member(species: "royalgramma", role: .resident, count: 2, weight: 1),
        // overnight (reefheroes): the moray in its den and the juvenile blacktip reef shark
        Member(species: "moray", role: .resident, count: 1, weight: 0, netCatchable: 0),
        // (the reef shark is off the roster since 2026-11-20: it swims through the falling album, folds into a U and
        // slides through the host anemone; put this member back when fixed)
        // Member(species: "reefshark", role: .resident, count: 1, weight: 0, netCatchable: 0),
    ], maxWeight: 60, minWeight: 2)

    /// The default (the most impressive that fits the TV budget).
    public static let standard = southAmerican
    /// Everyone always in view (the round 3 tank; look development).
    public static let everyone = AquariumCommunity(name: "everyone", members: [
        Member(species: "tetra", role: .resident, count: 30, weight: 1),
        Member(species: "angelfish", role: .resident, count: 2, weight: 6),
        Member(species: "puffer", role: .resident, count: 1, weight: 8),
        Member(species: "gourami", role: .resident, count: 2, weight: 4),
        Member(species: "pleco", role: .resident, count: 1, weight: 0),
    ])
    /// The ready-made communities by name (for the swipe presets).
    public static let named: [String: AquariumCommunity] = [
        "southamerican": southAmerican, "asian": asian, "barbs": barbs, "bigschool": bigSchool, "centrepiece": centrepiece,
        "quiet": quiet, "planted": planted, "everyone": everyone, "shoal": bigSchool, "reef": reef,
        "reefbig": reefBig, "archers": archers,
        "brightwater": brightWater, "cardinalstream": cardinalStream, "nightreef": nightReef,
    ]
}

// MARK: - The species stream's schools (round 4 integration)

extension AquariumCommunity {
    /// The round 4 species built as an AquariumFishSchool from `FishSpecies.named(key)` (the species stream).
    public static let speciesIDs = ["rummynose", "harlequin", "tigerbarb", "zebradanio", "discus", "ram", "clownloach", "hatchet", "kuhli", "bluetang", "mandarin", "silverdollar"]
    /// The clownfish pair of the last install (look development framing; the species stream's hosting pair).
    public static var clownfish: AquariumClownfishPair?
    /// Species pass 3: the lionfish and the archerfish of the last build (look development framing).
    public static var lionfish: AquariumLionfish?
    public static var archerfish: AquariumArcherfish?
    public static var betta: AquariumBetta?

    /// Where a species' school starts (true cm): the middle of its band, spread across the tank so schools do not
    /// begin on top of each other (the species stream's placement).
    static func start(for sp: FishSpecies, index: Int) -> SIMD3<Float> {
        let xs: [Float] = [-38, 30, -10, 45, -50, 12, 0, 25, -25, 40]
        let y = (sp.depthBand.lowerBound + sp.depthBand.upperBound) / 2
        return SIMD3(xs[index % xs.count], max(8, y), index % 2 == 0 ? -26 : -18)
    }

    /// One builder per school species, for `AquariumCast.speciesBuilders`. A new school species only needs its id
    /// here (or its own builder registered by hand) and a roster line.
    static func schoolBuilders() -> [String: (AquariumScene, Float, String, Int) -> AquariumAnimals?] {
        var out: [String: (AquariumScene, Float, String, Int) -> AquariumAnimals?] = [:]
        for (k, id) in speciesIDs.enumerated() {
            out[id] = { scene, scale, label, count in
                guard var sp0 = FishSpecies.named(id) else { return nil }   // (a species not built yet, e.g. betta: skipped)
                // the water near the surface comes from the tank's waterline, not constants (it moved from 77 to 73 cm)
                let wl = scene.tank.waterline
                if sp0.depthBand.upperBound > wl - 0.5 {
                    let sh = sp0.depthBand.upperBound - (wl - 0.5)
                    sp0.depthBand = max(2, sp0.depthBand.lowerBound - sh)...(wl - 0.5)
                }
                let sp = sp0.scaled(by: scale)
                return AquariumFishSchool(scene: scene, species: sp, methods: [.mesh], count: count, center: start(for: sp, index: k), label: label)
            }
        }
        // the clownfish: a hosting pair with its own brain (Clownfish/AquariumClownfishPair.swift), tied to an anemone
        out["clownfish"] = { scene, scale, label, _ in
            guard let cp = AquariumClownfishPair(scene: scene, species: FishSpecies.clownfish.scaled(by: scale), label: label) else { return nil }
            clownfish = cp
            return cp
        }
        // species pass 3: the lionfish (own brain, procedural rays) and the archerfish (own brain, the shot at the air)
        out["lionfish"] = { scene, scale, label, _ in
            guard let lf = AquariumLionfish(scene: scene, scale: scale, label: label) else { return nil }
            lionfish = lf
            return lf
        }
        // the blue tang: a cruiser with its own brain (BlueTang/AquariumBlueTang.swift; as a school of one it hovered)
        out["bluetang"] = { scene, scale, label, _ in AquariumBlueTang(scene: scene, scale: scale, label: label) }
        // overnight (reefheroes): the moray in the rockwork and the juvenile blacktip reef shark (their own sizes, not scaled)
        out["moray"] = { scene, _, label, _ in AquariumMoray(scene: scene, label: label) }
        out["reefshark"] = { scene, _, label, _ in AquariumReefShark(scene: scene, label: label) }
        // overnight (reeffish): Night Reef's new fish. The yellow tang on the tang's brain; the chromis as a school.
        // (reefremake: the yellow tang and the royal grammas are generated models now, and the grammas have their own
        // brain, each keeping a home on the rock: RoyalGramma/AquariumRoyalGramma.swift)
        out["yellowtang"] = { scene, scale, label, _ in AquariumBlueTang(scene: scene, scale: scale, species: .yellowTang, label: label) }
        out["royalgramma"] = { scene, scale, label, count in AquariumRoyalGramma(scene: scene, scale: scale, count: max(1, count), label: label) }
        // (reefremake r2: the mandarins on the gramma's brain in its bottom mode: on top of the rock and the sand, short hops,
        // pecking, never cruising in open water; it replaces their school)
        out["mandarin"] = { scene, scale, label, count in AquariumRoyalGramma(scene: scene, scale: scale, count: max(1, count), label: label, species: .mandarin, bottom: true) }
        for (id, base) in [("chromis", FishSpecies.chromis)] {
            out[id] = { scene, scale, label, count in
                var sp0 = base
                let wl = scene.tank.waterline
                if sp0.depthBand.upperBound > wl - 6 { sp0.depthBand = sp0.depthBand.lowerBound...(wl - 6) }
                let sp = sp0.scaled(by: scale)
                let c = SIMD3<Float>(id == "chromis" ? 18 : -30, (sp.depthBand.lowerBound + sp.depthBand.upperBound) / 2, -22)
                return AquariumFishSchool(scene: scene, species: sp, methods: [.mesh], count: count, center: c, label: label)
            }
        }
        out["betta"] = { scene, scale, label, _ in
            guard let b = AquariumBetta(scene: scene, scale: scale, label: label) else { return nil }
            betta = b
            return b
        }
        out["archerfish"] = { scene, scale, label, count in
            guard let af = AquariumArcherfish(scene: scene, scale: scale, count: max(1, count), label: label) else { return nil }
            if let t = ProcessInfo.processInfo.environment["AQ_ARCHER_SHOT"].flatMap({ Float($0) }) { af.forcedShot = t }
            archerfish = af
            return af
        }
        return out
    }
}

/// Anything in the tank that lives among the fish and wants to see them (FishSociety): the cast hands its society to
/// every member built from `AquariumCast.speciesBuilders` that adopts this, fish or not.
public protocol FishSocial: AnyObject { var society: FishSociety? { get set } }
extension AquariumFishSchool: FishSocial {}
extension AquariumClownfishPair: FishSocial {}
extension AquariumLionfish: FishSocial {}
extension AquariumArcherfish: FishSocial {}

public enum FishVisitState: Int { case present, leaving, away, arriving }

/// What a fish component offers the population manager (one per component; `i` indexes its fish).
public protocol AquariumVisitorGroup: AnyObject {
    var visitorCount: Int { get }
    func visitState(_ i: Int) -> FishVisitState
    /// Swim to `door` at the back, fade into the murk there, then be away (hidden, not simulated).
    func beginLeaving(_ i: Int, door: SIMD3<Float>)
    /// Come out of the murk at `door` and swim in toward `toward`.
    func beginArriving(_ i: Int, door: SIMD3<Float>, toward: SIMD3<Float>)
    /// Away at once (the starting line-up).
    func setAway(_ i: Int)
    /// Overnight motion pass: where fish i is (nil: unknown) and how long the fish are (cm), so its door can be the
    /// cover nearest it and big enough to hide it whole.
    func visitorPosition(_ i: Int) -> SIMD3<Float>?
    var visitorLength: Float { get }
}

extension AquariumVisitorGroup {
    public func visitorPosition(_ i: Int) -> SIMD3<Float>? { nil }
    public var visitorLength: Float { 8 }
}

/// One fish's visit (embedded per fish by each brain).
public struct FishVisit {
    public var state: FishVisitState = .present
    /// 0 clear ... 1 gone into the dark at the back.
    public var murk: Float = 0
    var door = SIMD3<Float>.zero
    var toward = SIMD3<Float>.zero
    var clock: Float = 0
    public init() {}

    public var isAway: Bool { state == .away }
    /// Visible but on its way in or out: other fish should not react to it much.
    public var isVisiting: Bool { state == .leaving || state == .arriving }

    /// Advance the murk and give the steering (direction, speed in body lengths per second) while leaving or
    /// arriving; nil while present or away. `backZ` is the back glass (true cm, negative).
    public mutating func steer(position p: SIMD3<Float>, dt: Float, backZ: Float, cruiseBL: Float, hidden: Bool = true) -> (dir: SIMD3<Float>, speedBL: Float)? {
        switch state {
        case .present, .away: return nil
        case .leaving:
            // Overnight motion pass: the door is a spot behind real cover (AquariumScene.exitSpot: rock, wood or a plant
            // clump hides the whole body from the couch). The fish swims in behind it, slowing, and only once it has
            // been there a moment is it away. Nothing fades and nothing shrinks: it is simply out of sight.
            clock += dt
            let to = door - p
            let d = simd_length(to)
            // (close to the spot and, when the caller can tell, really out of sight there)
            if d < max(5, bodyL) && hidden { atDoor += dt } else { atDoor = max(0, atDoor - dt) }
            if atDoor > 0.5 { state = .away; murk = 1 }
            // it never got there (a school pushed it about, the way was shut): it gives up and stays, in view
            if clock > 50 && state == .leaving { state = .present; clock = 0 }
            let slow = min(1, d / max(6, 2.5 * bodyL)) * 0.85 + 0.15
            return (simd_normalize(to + SIMD3(0, 1e-4, 0)), cruiseBL * slow)
        case .arriving:
            clock += dt
            let to = toward - p
            murk = 0
            if simd_length(to) < 12 || clock > 9 { state = .present }
            // out from behind the cover at an easy pace, picking up speed
            return (simd_normalize(to + SIMD3(0, 1e-4, 0)), cruiseBL * min(0.95, 0.45 + 0.25 * clock))
        }
    }
    /// The visiting fish's length (cm): how close to the door counts as behind its cover.
    public var bodyL: Float = 5
    var atDoor: Float = 0

    public mutating func leave(door: SIMD3<Float>) {
        guard state == .present || state == .arriving else { return }
        state = .leaving; self.door = door; clock = 0; atDoor = 0
    }
    public mutating func arrive(door: SIMD3<Float>, toward: SIMD3<Float>) {
        state = .arriving; self.door = door; self.toward = toward; clock = 0; murk = Self.arrivalMurk
    }
    /// How dark an arriving fish starts. Overnight motion pass: 0. Every arrival starts behind cover the couch cannot
    /// see through, so it needs no fading at all.
    public static var arrivalMurk: Float = 0
    public mutating func goAway() { state = .away; murk = 1 }
}

/// Darkens one fish's own material copies by its murk (multiply, a uniform: no shader change).
public final class FishShade {
    private var mats: [(SCNMaterial, SIMD3<Float>)] = []
    private weak var node: SCNNode?
    private var baseScale: SIMD3<Float>?
    private var last: Float = 0
    public init(node: SCNNode) {
        self.node = node
        node.enumerateHierarchy { n, _ in
            for m in n.geometry?.materials ?? [] {
                var base = SIMD3<Float>(1, 1, 1)
                if let c = m.multiply.contents as? AQColor {
                    var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
                    #if os(macOS)
                    (c.usingColorSpace(.deviceRGB) ?? c).getRed(&r, green: &g, blue: &b, alpha: &a)
                    #else
                    c.getRed(&r, green: &g, blue: &b, alpha: &a)
                    #endif
                    base = SIMD3(Float(r), Float(g), Float(b))
                }
                mats.append((m, base))
            }
        }
    }
    /// The look of the murk (round 4, first pass: dimming all the way to black left a black silhouette in front
    /// of the lit plants and the film, darker than anything else at the back). The fish dims to about a third
    /// (with the medium's haze in front of it, about the tone of the back of the tank), and only the last part
    /// of the way, when it is already that dim, does it thin out.
    /// Overnight motion pass (Justin: "fish are just kind of disappearing in the back by getting smaller"): the shade
    /// only darkens a little now (a fish in the shade of cover); it never shrinks the fish or thins it out. Leaving and
    /// arriving happen behind real cover instead (FishVisit, AquariumScene.exitSpot).
    public static var darkest: Float = 0.6
    public func set(_ murk: Float) {
        guard abs(murk - last) > 0.004 || (murk == 0 && last != 0) || (murk == 1 && last != 1) else { return }
        last = murk
        func ss(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
        let k = 1 - (1 - Self.darkest) * ss(0, 1, murk)
        for (m, b) in mats { m.multiply.contents = AQColor.aq(Double(b.x * k), Double(b.y * k), Double(b.z * k)) }
        if let n = node, n.opacity != 1 { n.opacity = 1 }
    }
}

/// The population manager (an AquariumAnimals component with no geometry, added after the fish).
public final class AquariumPopulation: AquariumAnimals {
    public let node = SCNNode()
    public let community: AquariumCommunity
    private struct Group {
        let member: AquariumCommunity.Member
        let fish: AquariumVisitorGroup
        var want: Int
        var wantLeft: Float
    }
    private var groups: [Group] = []
    private var lastDoor = SIMD3<Float>.zero
    private weak var scene: AquariumScene?
    private let baseRandom: AquariumRandom
    private var rng: AquariumRandom
    private var tick: Double = -1
    private var nextEvent: Float = 0
    private var quietUntil: Double = 0
    private var started = false
    private var seenDisturb: Double = -1
    private var lastDisturb: Double = -100
    /// Look development: a log line per event (AQ_POP_LOG=1 prints them).
    public private(set) var log: [String] = []
    /// The frame governor's lever (0 none ... 1 the most): the wanted number in view of every schooling member is cut by
    /// up to 60 percent and the big visitors leave first at 0.7 and above; fish go out through the back doors at a
    /// quicker cadence, never popped. Set back to 0 and they come back the same way. Deterministic per value.
    public var shed: Float = 0 { didSet { shed = max(0, min(1, shed)) } }
    /// No arrivals for this long after a sleeve lands (or anything disturbs the tank).
    public var quietAfterLanding: Double = 14
    /// Look development: AQ_POP_FAST=k divides every dwell and the gap between events by k (to film the traffic).
    private let fast: Float = Float(ProcessInfo.processInfo.environment["AQ_POP_FAST"] ?? "") ?? 1

    public init(scene: AquariumScene, community: AquariumCommunity, label: String = "fish.population") {
        self.scene = scene
        self.community = community
        baseRandom = scene.random.fork(label)
        rng = baseRandom
        node.name = label
    }

    /// Register a component under a member of the community (AquariumCast does this).
    public func add(_ fish: AquariumVisitorGroup, as member: AquariumCommunity.Member) {
        groups.append(Group(member: member, fish: fish, want: 0, wantLeft: 0))
    }

    public func inView(_ g: Int) -> Int {
        let f = groups[g].fish
        return (0..<f.visitorCount).filter { let s = f.visitState($0); return s == .present || s == .arriving }.count
    }
    /// How many of each species are in view now (look development).
    public var summary: String {
        groups.indices.map { "\(groups[$0].member.species) \(inView($0))/\(groups[$0].fish.visitorCount)" }.joined(separator: ", ")
    }

    /// A new wanted number in view for group g: a whole member is in or out (by its presence); a school picks
    /// any number in its range, nearer the middle.
    private func rollWant(_ g: Int, start: Bool) -> Int {
        let m = groups[g].member
        let hi = min(m.inView.upperBound, groups[g].fish.visitorCount)
        let lo = min(m.inView.lowerBound, hi)
        // overnight motion pass (Justin: "there's no reason to make those large fish go away if nothing is gonna come in
        // to replace them"): a big fish (weight 4 and up: angelfish, discus, puffer, gouramis) stays in the tank; only the
        // governor's shed may still send it behind cover
        if m.whole && m.weight >= 4 { _ = rng.unit(); return hi }
        if m.whole { return rng.unit() < (start ? max(m.presence, 0.8) : m.presence) ? hi : lo }
        let mid = Float(lo + hi) * 0.5, half = Float(hi - lo) * 0.5
        return max(lo, min(hi, Int((mid + half * (rng.unit() * 2 - 1)).rounded())))
    }

    private func reset() {
        rng = baseRandom
        tick = -1; nextEvent = rng.range(14, 26); quietUntil = 0; seenDisturb = -1; lastDisturb = -100; log.removeAll()
        for g in groups.indices {
            let m = groups[g].member
            // the starting line-up: residents and most species in view, the rest out at the back
            groups[g].want = rollWant(g, start: true)
            groups[g].wantLeft = rng.range(m.dwell.lowerBound, m.dwell.upperBound) * (0.4 + 0.6 * rng.unit())
            let f = groups[g].fish
            for i in groups[g].want..<max(groups[g].want, f.visitorCount) { f.setAway(i) }
        }
        // never empty, never crowded at the start either
        balanceStart()
    }

    private func balanceStart() {
        var w = weightInView()
        for g in groups.indices.reversed() where w > community.maxWeight {
            let f = groups[g].fish
            while groups[g].want > groups[g].member.inView.lowerBound && w > community.maxWeight {
                let k = groups[g].member.whole ? groups[g].want - groups[g].member.inView.lowerBound : 1
                for _ in 0..<k { groups[g].want -= 1; f.setAway(groups[g].want); w -= groups[g].member.weight }
            }
        }
    }

    /// The wanted number in view under the governor's shed.
    private func wantNow(_ g: Int) -> Int {
        let m = groups[g].member
        guard shed > 0 else { return groups[g].want }
        // (overnight motion pass: the big fish are not shed either; a few draw calls, and the tank looks emptied without them)
        if m.whole { return groups[g].want }
        return max(min(m.inView.lowerBound, 2), Int(Float(groups[g].want) * (1 - 0.6 * shed)))
    }
    private func overShed() -> Bool { groups.indices.contains { inView($0) > wantNow($0) } }

    private func weightInView() -> Float { groups.indices.reduce(0) { $0 + Float(inView($1)) * groups[$1].member.weight } }

    public func update(context: AquariumContext) {
        guard let scene, !groups.isEmpty else { return }
        if !started || context.time + 1e-6 < tick { started = true; reset() }
        if let e = ProcessInfo.processInfo.environment["AQ_SHED"], let v = Float(e), shed != v { shed = v }   // look development
        // a sleeve landing, a splash: no arrivals for a while (the newest disturbance at or before now)
        for d in context.disturbances where d.time <= context.time && d.time > seenDisturb {
            seenDisturb = d.time; quietUntil = max(quietUntil, d.time + quietAfterLanding); lastDisturb = d.time
        }
        if scene.net != nil { lastDisturb = context.time }
        if scene.movingObstacles.contains(where: { $0.falling }) { quietUntil = max(quietUntil, context.time + quietAfterLanding) }
        if scene.net != nil { quietUntil = max(quietUntil, context.time + quietAfterLanding) }
        while tick + 1 <= context.time + 1e-6 {
            tick += 1
            step(1, now: tick, netIn: scene.net != nil)
        }
    }

    private func step(_ dt: Float, now: Double, netIn: Bool) {
        // the governor's "fewer fish" tier (integration): populationBudget 0.5 is a full shed (fish leave by the back doors)
        if ProcessInfo.processInfo.environment["AQ_SHED"] == nil { shed = 2 * (1 - (scene?.populationBudget ?? 1)) }
        for g in groups.indices {
            groups[g].wantLeft -= dt * fast
            if groups[g].wantLeft <= 0 {
                let m = groups[g].member
                groups[g].want = rollWant(g, start: false)
                groups[g].wantLeft = rng.range(m.dwell.lowerBound, m.dwell.upperBound)
            }
        }
        nextEvent -= dt * (shed > 0 && overShed() ? 3 : 1)
        guard nextEvent <= 0, !netIn else { return }
        nextEvent = rng.range(6, 16) / fast
        let quiet = now < quietUntil
        let w = weightInView()
        // the member furthest from what it wants moves first (ties broken by the stream)
        var best = -1, bestScore: Float = 0
        for g in groups.indices {
            let d = Float(wantNow(g) - inView(g))
            if d == 0 { continue }
            let dw = groups[g].member.weight * (groups[g].member.whole ? abs(d) : 1)
            // the bold come back out soon after a disturbance, the shy much later
            let shyQuiet = now < lastDisturb + Double(6 + 20 * (1 - groups[g].member.boldness))
            if d > 0 && (quiet || shyQuiet || w + dw > community.maxWeight) { continue }
            if d < 0 && w - dw < community.minWeight * (1 - 0.6 * shed) { continue }
            let s = abs(d) * groups[g].member.weight.squareRoot() * (0.6 + 0.8 * rng.unit())
            if s > bestScore { bestScore = s; best = g }
        }
        guard best >= 0 else { return }
        let g = best, m = groups[g].member, f = groups[g].fish
        let n = m.whole ? abs(wantNow(g) - inView(g))
                        : min(abs(wantNow(g) - inView(g)), m.groupSize.lowerBound + Int(rng.unit() * Float(m.groupSize.count)))
        // overnight motion pass: every door is real cover (rock, wood, a plant clump) that hides the whole fish from the
        // couch; a tank with none in this member's water has no traffic for it (nobody fades out in open water)
        let band = Self.inWater(m.band, scene?.tank.waterline ?? 73)
        if wantNow(g) > inView(g) {
            guard let door = scene?.exitSpot(near: nil, band: band, length: f.visitorLength, random: &rng) else { return }
            lastDoor = door
            let away = (0..<f.visitorCount).filter { f.visitState($0) == .away }
            let toward = pickToward(from: door, member: m)
            for (k, i) in away.prefix(n).enumerated() {
                // (small, and backward into the cover rather than out toward the glass: the start must stay hidden)
                let jitter = SIMD3<Float>(Float(k % 3) - 1, Float((k / 3) % 3) * 1.2 - 1.2, -min(4, Float(k) * 0.8))
                f.beginArriving(i, door: door + jitter, toward: toward + jitter * 1.5)
            }
            log.append(String(format: "t=%.0f %@ +%d (in view %d, want %d)", now, m.species, min(n, away.count), inView(g), groups[g].want))
        } else {
            var here = (0..<f.visitorCount).filter { f.visitState($0) == .present }
            let ps = here.compactMap { f.visitorPosition($0) }
            let near: SIMD3<Float>? = ps.isEmpty ? nil : ps.reduce(SIMD3<Float>.zero, +) / Float(ps.count)
            guard let door = scene?.exitSpot(near: near, band: band, length: f.visitorLength, random: &rng) else { return }
            lastDoor = door
            // the ones nearest that cover go (a school's edge peels off into the plants)
            if !ps.isEmpty {
                here.sort { simd_length((f.visitorPosition($0) ?? door) - door) < simd_length((f.visitorPosition($1) ?? door) - door) }
                for i in here.prefix(n) { f.beginLeaving(i, door: door) }
            } else {
                for i in here.suffix(n) { f.beginLeaving(i, door: door) }
            }
            log.append(String(format: "t=%.0f %@ -%d (in view %d, want %d)", now, m.species, min(n, here.count), inView(g), groups[g].want))
        }
        if ProcessInfo.processInfo.environment["AQ_POP_LOG"] != nil, let l = log.last { print("population: " + l) }
        if AQMotionLog.on, let l = log.last { AQMotionLog.write(now, "population", l, lastDoor) }
    }

    /// A point at the back glass the member's fish leave by or come from: in its water, away from the
    /// hardscape (a door inside a stone is no door), toward the sides more than the middle (the album
    /// stands in the middle).
    private func pickDoor(for m: AquariumCommunity.Member) -> SIMD3<Float> {
        guard let scene else { return SIMD3(0, 40, -50) }
        let t = scene.tank
        let band = Self.inWater(m.band, scene.tank.waterline)
        var best = SIMD3<Float>(0, (band.lowerBound + band.upperBound) / 2, -t.depth + 5), bestS: Float = -1e9
        // round 4, second pass: the door must have the black film behind it, not a lit plant (a fish fading in front
        // of a plant reads as a ghost). Score each candidate by the plants standing behind or around it at the back
        // (stems, grass blades and clumps whose tops reach its height) and by room from the hardscape.
        let stems = scene.stemObstacles.filter { $0.base.z < -t.depth * 0.4 }
        for _ in 0..<24 {
            let x = rng.range(-t.width / 2 + 10, t.width / 2 - 10)
            var p = SIMD3<Float>(x, rng.range(band.lowerBound, band.upperBound), -t.depth + rng.range(4, 7))
            p.y = max(p.y, scene.sandHeight(x: p.x, z: p.z) + 5)     // (the sand rises at the back: never a door under it)
            var s: Float = 0
            if let h = scene.hardscape { s += min(12, h.distance(to: p)) }
            for st in stems where st.base.y + st.height > p.y - 4 {
                let dx = abs(st.base.x - p.x) - st.radius
                if dx < 14 { s -= (14 - dx) * (st.softness >= 0.85 ? 0.5 : 0.8) }
            }
            if s > bestS { bestS = s; best = p }
        }
        return best
    }

    /// Behind a plant clump at the back, in the member's water (nil when the layout has none there).
    private func coverDoor(for m: AquariumCommunity.Member) -> SIMD3<Float>? {
        guard let scene, let cps = scene.plants?.coverPoints else { return nil }
        let t = scene.tank
        let band = Self.inWater(m.band, t.waterline)
        let c = cps.filter { $0.position.z < -t.depth * 0.55 && $0.radius >= 4 && $0.position.y + $0.radius > band.lowerBound && $0.position.y - $0.radius < band.upperBound }
        guard !c.isEmpty else { return nil }
        let p = c[Int(rng.unit() * Float(c.count)) % c.count]
        let z = max(-t.depth + 3, p.position.z - p.radius * 0.6)
        let y = max(max(band.lowerBound, min(band.upperBound, p.position.y)), scene.sandHeight(x: p.position.x, z: z) + 5)
        return SIMD3(p.position.x, y, z)
    }

    /// A member's band moved down under the waterline when it reaches above it (the bands are written for a 77 cm
    /// waterline; the tank's own waterline decides).
    static func inWater(_ b: ClosedRange<Float>, _ wl: Float) -> ClosedRange<Float> {
        let top = wl - 1.5
        guard b.upperBound > top else { return b }
        let sh = b.upperBound - top
        return max(2, b.lowerBound - sh)...top
    }

    private func pickToward(from door: SIMD3<Float>, member m: AquariumCommunity.Member) -> SIMD3<Float> {
        guard let scene else { return SIMD3(0, 40, -25) }
        let t = scene.tank
        let x = door.x * rng.range(0.2, 0.7) + rng.range(-12, 12)
        let front = 0.6 - 0.3 * m.boldness     // the bold come further forward
        let band = Self.inWater(m.band, t.waterline)
        return SIMD3(max(-t.width / 2 + 15, min(t.width / 2 - 15, x)), max(band.lowerBound, min(band.upperBound, door.y + rng.range(-5, 5))),
                     -t.depth * rng.range(front - 0.1, front + 0.1))
    }
}
