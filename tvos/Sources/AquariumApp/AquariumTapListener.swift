import Foundation
import os

// Tap the glass (docs/designs/aquarium-tap-the-glass.md): a knock on the TV's frame trips a Zigbee vibration sensor,
// Home Assistant POSTs it to the hub (/api/aquarium/tap), and this listener, which holds the hub's long-poll
// (/api/aquarium/tap/next) open while the Aquarium is on screen, hands it to the tank within one LAN round trip.
//
// The normal house-state poll is every 30 s (AppModel), far too slow for a startle; the long-poll is one idle request
// every 25 s while the Aquarium shows and nothing at all otherwise.
//
// Safe against a hub that does not have the route yet (the live hub until it is deployed): a 404 or 405 waits 5
// minutes before asking again; any other failure backs off from 2 s to 60 s. Never more than one request in flight,
// never a tight loop. Taps older than 1.5 s on arrival (by the hub's own clock: `ageMs`) are dropped, so a knock
// that happened while the Aquarium was not showing never scares the fish later.
@MainActor
final class AquariumTapListener {
    struct Tap: Decodable { var seq: Int; var side: String; var strength: Double; var ageMs: Double }
    private struct Answer: Decodable { var seq: Int; var tap: Tap? }

    /// Taps older than this when they reach the TV are ignored (ms, the hub's clock).
    static let maxAgeMs = 1500.0
    private static let log = Logger(subsystem: "KitchenDisplayTV", category: "aquarium-tap")

    var onTap: ((AquariumGlassSide, Float) -> Void)?
    private var task: Task<Void, Never>?
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 40      // the hub holds the request up to 25 s
        c.timeoutIntervalForResource = 45
        c.waitsForConnectivity = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: c)
    }()

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in await self?.run() }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func run() async {
        var since: Int?
        var backoff = 2.0
        var missingLogged = false
        while !Task.isCancelled {
            var comps = URLComponents(url: AppConfig.photosBase.appendingPathComponent("api/aquarium/tap/next"), resolvingAgainstBaseURL: false)
            comps?.queryItems = [URLQueryItem(name: "timeout", value: "25")] + (since.map { [URLQueryItem(name: "since", value: String($0))] } ?? [])
            guard let url = comps?.url else { return }
            let t0 = Date()
            var wait = 0.0
            do {
                let (data, resp) = try await session.data(from: url)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 404 || code == 405 {
                    // the hub predates tap the glass: ask again in a few minutes (it may be deployed meanwhile)
                    if !missingLogged { missingLogged = true; Self.log.info("aquarium tap: the hub has no /api/aquarium/tap/next yet (\(code)); retrying every 5 min") }
                    wait = 300
                } else if code != 200 {
                    wait = backoff; backoff = min(60, backoff * 2)
                } else {
                    let a = try JSONDecoder().decode(Answer.self, from: data)
                    backoff = 2; missingLogged = false
                    var delivered = false
                    if let tap = a.tap, since != nil, tap.seq != since, tap.ageMs <= Self.maxAgeMs {
                        let side = AquariumGlassSide(rawValue: tap.side) ?? .unknown
                        onTap?(side, Float(max(0, min(1, tap.strength))))
                        delivered = true
                        Self.log.info("aquarium tap: \(tap.side, privacy: .public) \(tap.strength, privacy: .public), \(Int(tap.ageMs)) ms old at the hub")
                    }
                    since = a.seq
                    // an answer that comes straight back without a tap (a resync) must not turn into a tight loop
                    if !delivered && Date().timeIntervalSince(t0) < 0.25 { wait = 1 }
                }
            } catch {
                if Task.isCancelled { return }
                wait = backoff; backoff = min(60, backoff * 2)
            }
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        }
    }
}
