import Foundation
import os

// MixtapeReleaseYear - the year a song first came out, so its decade can choose the tape
// (MixtapeAge below; docs/designs/mixtape.md, "Tape age").
//
// Sonos gives a title, an artist and an album, never a date, so the year is looked up once per song from the
// iTunes Search API (no key, HTTPS; the request carries the artist and the title and nothing else) and kept in
// a small file in Caches. A song on a remaster, a best-of and a live album comes back several times, and the
// service dates most of them with the song's first release: the year the most matching results agree on is
// the song's year, which is what puts "Bohemian Rhapsody" in 1975 whichever pressing is playing.
//
// Nothing here is needed for the deck to work: with no network, no match or a radio stream, the song gets any
// of the tapes, as it did before there were years.
//
// Debug (UserDefaults, so a launch argument works):
//   debug.mixtapeYear  1972     every song is from this year (no lookups), to see one decade's tapes

@MainActor
final class MixtapeReleaseYear {
    static let shared = MixtapeReleaseYear()

    enum Known: Equatable {
        case year(Int)
        /// Looked up and not found (kept for a week, then tried again).
        case missing
        /// Never looked up, or the lookup failed to reach the service.
        case unknown
    }

    private struct Entry: Codable { var year: Int; var at: Double }   // year 0 = missing
    private var cache: [String: Entry] = [:]
    private var inFlight: [String: Task<Known, Never>] = [:]
    private let forced: Int?
    private static let missingTTL: TimeInterval = 7 * 24 * 3600
    private static let maxEntries = 4000
    private static let log = Logger(subsystem: "com.nikolaus.kitchendisplay.tv", category: "mixtape")

    private static var fileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("mixtape-years.json")
    }

    private init() {
        let f = UserDefaults.standard.integer(forKey: "debug.mixtapeYear")
        forced = f > 0 ? f : nil
        if let url = Self.fileURL, let data = try? Data(contentsOf: url),
           let c = try? JSONDecoder().decode([String: Entry].self, from: data) {
            cache = c
        }
    }

    func known(_ key: String) -> Known {
        if let forced { return .year(forced) }
        guard let e = cache[key] else { return .unknown }
        if e.year > 0 { return .year(e.year) }
        return Date().timeIntervalSince1970 - e.at < Self.missingTTL ? .missing : .unknown
    }

    /// True while a lookup for `key` is on the wire.
    func pending(_ key: String) -> Bool { inFlight[key] != nil }

    /// Starts the lookup for a song unless its year is already known or on the wire, and returns at once:
    /// `pending` is true from this call until the answer is in the cache.
    @discardableResult
    func start(key: String, artist: String, title: String) -> Task<Known, Never> {
        let k = known(key)
        if k != .unknown { return Task { k } }
        if let t = inFlight[key] { return t }
        let task = Task<Known, Never> { [weak self] in
            let result = await Self.lookup(artist: artist, title: title)
            self?.finish(key, result)
            return result
        }
        inFlight[key] = task
        return task
    }

    private func finish(_ key: String, _ result: Known) {
        inFlight[key] = nil
        switch result {
        case .year(let y):
            cache[key] = Entry(year: y, at: Date().timeIntervalSince1970); save()
        case .missing:
            cache[key] = Entry(year: 0, at: Date().timeIntervalSince1970); save()
        case .unknown:
            break   // could not reach the service: ask again the next time the song plays
        }
        Self.log.info("mixtape year: \(key, privacy: .public) -> \(String(describing: result), privacy: .public)")
    }

    private func save() {
        if cache.count > Self.maxEntries {
            // drop the oldest quarter
            let cut = cache.values.map(\.at).sorted()[cache.count / 4]
            cache = cache.filter { $0.value.at > cut }
        }
        guard let url = Self.fileURL, let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Lookup

    private struct SearchResponse: Decodable {
        struct Item: Decodable {
            var artistName: String?
            var trackName: String?
            var releaseDate: String?
        }
        var results: [Item]
    }

    private nonisolated static func lookup(artist: String, title: String) async -> Known {
        let a = primaryArtist(artist), t = stripVersion(title)
        let na = fold(a), nt = fold(t)
        guard na.count >= 2, !nt.isEmpty else { return .missing }
        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [
            .init(name: "term", value: "\(a) \(t)"),
            .init(name: "entity", value: "song"),
            .init(name: "limit", value: "50"),
            .init(name: "country", value: "US"),
        ]
        guard let url = comps.url else { return .missing }
        var req = URLRequest(url: url)
        req.timeoutInterval = 6
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let body = try? JSONDecoder().decode(SearchResponse.self, from: data) else { return .unknown }
        let thisYear = Calendar.current.component(.year, from: Date())
        // The year most of the matching results agree on (the same artist exactly counts double); a tie goes
        // to the earlier year. Not simply the earliest: one mis-dated entry would win (a "Miles Davis Sextet"
        // So What dated 1939 against fourteen from 1959).
        var votes: [Int: Int] = [:]
        for r in body.results {
            guard let ra = r.artistName.map(fold), let rt = r.trackName.map({ fold(stripVersion($0)) }),
                  rt == nt, ra.count >= 2, ra.contains(na) || na.contains(ra),
                  let y = r.releaseDate.flatMap({ Int($0.prefix(4)) }), y >= 1900, y <= thisYear else { continue }
            votes[y, default: 0] += ra == na ? 2 : 1
        }
        guard let best = votes.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) }) else { return .missing }
        return .year(best.key)
    }

    /// "Queen & David Bowie" -> "Queen": the first billed artist is the one every pressing agrees on.
    nonisolated static func primaryArtist(_ s: String) -> String {
        var out = s
        for sep in [" feat. ", " feat ", " ft. ", " featuring ", " with ", ", ", " & ", " x ", " / ", ";"] {
            if let r = out.range(of: sep, options: .caseInsensitive) { out = String(out[..<r.lowerBound]) }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// The song under its edition: "(2011 Remaster)", "[Live]", " - Single Version" and the like removed.
    nonisolated static func stripVersion(_ s: String) -> String {
        var out = s
        for (open, close) in [("(", ")"), ("[", "]")] {
            while let o = out.range(of: open), let c = out.range(of: close, range: o.upperBound..<out.endIndex) {
                out.removeSubrange(o.lowerBound..<c.upperBound)
            }
        }
        if let r = out.range(of: " - "), r.lowerBound > out.startIndex {
            let tail = out[r.upperBound...].lowercased()
            let words = ["remaster", "version", "mono", "stereo", "edit", "mix", "live", "single", "bonus",
                         "deluxe", "anniversary", "from ", "feat", "acoustic", "demo", "explicit", "radio"]
            if words.contains(where: tail.contains) { out = String(out[..<r.lowerBound]) }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// Lowercase, no accents, letters and digits only ("a-ha" == "A‐Ha", "Hey Ya!" == "hey ya").
    nonisolated static func fold(_ s: String) -> String {
        String(s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}

// MixtapeAge - which of the existing tapes a song's decade gets (decided with Justin, 2026-11-19). The wear is
// in the tapes' own pictures, so nothing is drawn differently: the year only narrows the choice.
//   1979 and before   battered   the four tapes tagged "heavy"
//   1980 to 1999      used       the four tagged "medium" (not the test tapes)
//   2000 and after    clean      the four tagged "light", plus the two test tapes: tagged "medium", but their
//                                pictures are clean (grouped by how the tapes look, not only by the tag)
// The manifest's `wear` tag itself is untouched: it still tells the label printer how worn the ink is.
enum MixtapeAge {
    enum Group: String { case clean, used, battered }

    static func group(year: Int) -> Group {
        year <= 1979 ? .battered : (year <= 1999 ? .used : .clean)
    }

    static func group(of tape: MixtapeTape) -> Group {
        if tape.brand == "Test" { return .clean }
        switch tape.wear.lowercased() {
        case "heavy": return .battered
        case "medium": return .used
        default: return .clean
        }
    }
}
