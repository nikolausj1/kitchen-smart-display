import Foundation

/// How the old album leaves the tank when the next song starts (overnight build, Justin 2026-11-20: "Let's do two
/// things so I can see them both"). Two exits:
///
/// - `pull`: no net, no hand. An invisible grip tugs the album, then draws it straight up and out fast; it leaves a
///   rising column of bubbles, silt drawn up off the bed, rings and drops at the surface (`AquariumSleevePull`).
/// - `net`: a big rectangular aquarium net scaled to the album scoops it into its bag and lifts it out
///   (`AquariumNet`).
///
/// The setting is local to this TV: UserDefaults `aquarium.sleeveExit` = `pull` (default since 2026-11-20), `alternate` or `net`.
/// (The default was `alternate` for one night. An outside review then showed the net never really netted the album:
/// its "hook and scoop" let the album rise by itself to a waiting hoop. That carry is gone, the remaining net visits
/// are refused in all three tanks, and one of them has never been seen on screen, so the default is the pull until a
/// net visit is proven frame by frame.)
/// The net hands the album to the pull whenever its checked plan fails, so `alternate` shows the pull on tanks where
/// the net finds no clean way.
/// Launch arguments land in the argument domain and beat the stored value, so `-aquarium.sleeveExit net` forces it
/// for a test run; the environment `AQ_SLEEVE_EXIT=pull|net|alternate` does the same for the render tool.
/// `alternate` takes turns per song: the first exit after launch is the pull, the next the net, and so on.
enum AquariumSleeveExit: String, CaseIterable {
    case alternate, pull, net

    static let key = "aquarium.sleeveExit"
    static let names = ["Alternate", "Pull", "Net"]

    /// The setting as stored (or forced by a launch argument or the environment).
    static var setting: AquariumSleeveExit {
        if let e = ProcessInfo.processInfo.environment["AQ_SLEEVE_EXIT"].flatMap(AquariumSleeveExit.init(rawValue:)) { return e }
        return UserDefaults.standard.string(forKey: key).flatMap(AquariumSleeveExit.init(rawValue:)) ?? .pull
    }

    /// Exits started since launch (the alternation counts across tank changes).
    private static var started = 0

    /// The exit for the next old album: `pull` or `net` (never `alternate`). Counts one exit.
    static func next() -> AquariumSleeveExit {
        defer { started += 1 }
        switch setting {
        case .pull: return .pull
        case .net: return .net
        case .alternate: return started % 2 == 0 ? .pull : .net
        }
    }

    /// The Settings row: step through Alternate, Pull, Net.
    static func step(_ dir: Int, wrap: Bool) {
        let all = AquariumSleeveExit.allCases
        let i = all.firstIndex(of: UserDefaults.standard.string(forKey: key).flatMap(AquariumSleeveExit.init(rawValue:)) ?? .pull) ?? 0
        let j = wrap ? (i + dir + all.count) % all.count : min(all.count - 1, max(0, i + dir))
        UserDefaults.standard.set(all[j].rawValue, forKey: key)
    }

    static func index(_ raw: String) -> Int { AquariumSleeveExit.allCases.firstIndex { $0.rawValue == raw } ?? 0 }
}
