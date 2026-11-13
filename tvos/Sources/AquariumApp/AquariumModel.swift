import Foundation
import ImageIO
import os

// AquariumModel - turns the polled SonosState into tank events (docs/designs/aquarium.md, "Music integration"),
// the way MixtapeModel turns it into ejects and inserts. It never touches the scene: it sends commands to an
// AquariumDirector, which applies them on the SceneKit render thread at the start of the next frame.
//
//   new track (playing or paused) -> the art is prefetched, rapid skips settle, then ONE sleeve drops
//   playing                       -> air pump on
//   paused                        -> air pump off; the tank lives on
//   stopped                       -> air pump off, no new sleeves
//   first appearance mid-song     -> the current sleeve is placed already resting (no drop)
//   progress                      -> `.playback` on every poll: the snail on the front glass (see SNAIL HOOK below)

/// What the scene can be told to do. Applied on the render thread (AquariumDirector).
enum AquariumCommand {
    case place(AquariumSong, CGImage?)
    case drop(AquariumSong, CGImage?)
    case pump(Bool)
    /// The song's progress for the snail (nil: radio or unknown), whether it plays, progress per second while it
    /// plays, and a serial that changes with the song.
    case playback(Float?, Bool, Float, Int)
    /// A knock on the glass (round 4, AquariumTapListener / the Settings test row): the pane and how hard, 0...1.
    case tap(AquariumGlassSide, Float)
}

/// One sleeve's worth of track: what the hype sticker prints and where the art comes from.
struct AquariumSong: Equatable {
    var key: String
    var title: String
    var artist: String
    var artURL: URL?
    var isRadio: Bool
}

/// Receives the model's commands (the director, or a test double).
protocol AquariumCommandSink: AnyObject {
    func send(_ command: AquariumCommand)
}

@MainActor
final class AquariumModel: ObservableObject {
    static let log = Logger(subsystem: "com.nikolaus.kitchendisplay.tv", category: "aquarium")

    /// A burst of skips lands as one drop of the LAST track: the drop waits until the wanted track has held this long.
    static let settle = 0.8
    /// The drop waits at most this long for the cover to load (then drops a plain sleeve).
    static let artCap = 2.0

    @Published private(set) var playing = false
    @Published private(set) var paused = false
    /// The track in the tank (placed or dropped), nil before the first one.
    @Published private(set) var shown: AquariumSong?

    // Playback anchor, as NowPlayingView.smoothProgress: the last poll plus wall-clock time while playing.
    private(set) var durationMs = 0
    private(set) var anchorElapsedMs = 0
    private(set) var anchorDate = Date()

    weak var sink: AquariumCommandSink?

    private var seenFirst = false
    private var desired: AquariumSong?
    private var desiredSince = Date.distantPast
    private var dropTask: Task<Void, Never>?
    private var pumpOn: Bool?
    private var art: [URL: CGImage] = [:]
    private var artOrder: [URL] = []

    /// Song progress 0...1 at `now`, nil for radio or nothing playing.
    ///
    /// SNAIL HOOK: a later round puts a snail on the front glass as the progress bar. It reads this once a
    /// frame (or every few seconds; it moves slowly) and walks its path; the director's per-frame update is
    /// the place to forward it into the scene (see AquariumDirector.renderer(_:updateAtTime:)).
    func progress(at now: Date = Date()) -> Double? {
        guard durationMs > 0, shown != nil else { return nil }
        let extra = playing ? max(0, now.timeIntervalSince(anchorDate) * 1000) : 0
        return min(1, max(0, (Double(anchorElapsedMs) + extra) / Double(durationMs)))
    }

    // MARK: - Sonos input

    func ingest(_ s: SonosState) {
        guard s.loaded else { return }   // loading or unreachable: the tank just lives
        let now = Date()
        let elapsed = s.track?.elapsedMs ?? 0
        if elapsed != anchorElapsedMs || s.playing != playing || (s.track?.durationMs ?? 0) != durationMs {
            anchorElapsedMs = elapsed
            anchorDate = now
        }
        durationMs = s.track?.durationMs ?? 0
        if playing != s.playing { playing = s.playing }
        if paused != s.paused { paused = s.paused }
        setPump(s.playing)
        sendPlayback(s)

        let active = s.playing || s.paused
        let want: AquariumSong? = active ? Self.song(s) : nil

        if !seenFirst {
            // First appearance: whatever is playing is already resting in the tank. No drop.
            seenFirst = true
            desired = want
            if let w = want { placeResting(w) }
            return
        }
        guard let w = want else {
            // Stopped (or nothing): no new sleeves. A drop still settling is called off.
            desired = nil
            dropTask?.cancel()
            return
        }
        if w.key != desired?.key {
            desired = w
            desiredSince = now
            if w.key != shown?.key { scheduleDrop() } else { dropTask?.cancel() }
        } else if var d = desired, d.artURL != w.artURL {
            // the art can arrive a poll late; the drop (if still settling) picks it up
            d.artURL = w.artURL
            desired = d
        }
    }

    static func song(_ s: SonosState) -> AquariumSong? {
        let t = s.track
        let isRadio = (t?.durationMs ?? 0) == 0 && !s.stationName.isEmpty
        let title = t?.title ?? ""
        guard !title.isEmpty || !s.stationName.isEmpty else { return nil }
        // Radio: the sticker carries the station and the programme title on a plain sleeve.
        let shownTitle = title.isEmpty ? s.stationName : title
        let artist = isRadio ? s.stationName : (t?.artist ?? "")
        return AquariumSong(key: shownTitle + "|" + artist, title: shownTitle, artist: artist,
                            artURL: isRadio ? nil : t?.albumArtURL, isRadio: isRadio)
    }

    // MARK: - A new tank (round 4)

    /// What a new tank needs to stand the current song in it at rest: the sleeve's track (with its cover from
    /// the cache), the snail's progress, and the pump. Nil fields: nothing on show yet.
    func arrival() -> AquariumStage.Arrival {
        let track = shown.map { s in
            AquariumSleeveDrop.Track(cover: s.artURL.flatMap { art[$0] }, title: s.title, artist: s.artist)
        }
        let rate: Float = playing && durationMs > 0 ? Float(1000.0 / Double(durationMs)) : 0
        return AquariumStage.Arrival(track: track, progress: progress().map { Float($0) }, playing: playing, rate: rate,
                                     song: songSerial, airPump: pumpOn ?? false)
    }

    /// The song on show, by key (to notice a song that changed while a new tank was being built).
    var shownKey: String? { shown?.key }

    /// Re-send the song on show as a drop (a new tank was built for the song before it).
    func resendShown() {
        guard let s = shown else { return }
        sink?.send(.drop(s, s.artURL.flatMap { art[$0] }))
    }

    // MARK: - Commands

    private var songSerial = 0
    private var serialKey: String?

    /// SNAIL HOOK, wired (round 3): every poll tells the snail where the song is; it extrapolates in between.
    private func sendPlayback(_ s: SonosState) {
        let key = Self.song(s)?.key
        if key != serialKey { serialKey = key; songSerial += 1 }
        let p = progress().map { Float($0) }
        let rate: Float = playing && durationMs > 0 ? Float(1000.0 / Double(durationMs)) : 0
        sink?.send(.playback(p, playing, rate, songSerial))
    }

    private func setPump(_ on: Bool) {
        guard pumpOn != on else { return }
        pumpOn = on
        sink?.send(.pump(on))
        Self.log.info("aquarium pump: \(on ? "on" : "off", privacy: .public)")
    }

    private func placeResting(_ song: AquariumSong) {
        dropTask?.cancel()
        dropTask = Task { [weak self] in
            guard let self else { return }
            let img = await self.loadArt(song.artURL)
            guard !Task.isCancelled else { return }
            self.shown = song
            self.sink?.send(.place(song, img))
            Self.log.info("aquarium place: \(song.key, privacy: .public) art \(img != nil ? "yes" : "no", privacy: .public)")
        }
    }

    private func scheduleDrop() {
        dropTask?.cancel()
        dropTask = Task { [weak self] in
            guard let self else { return }
            // Prefetch while the skip settles.
            if let u = self.desired?.artURL { _ = await self.loadArt(u) }
            while self.desired != nil, Date().timeIntervalSince(self.desiredSince) < Self.settle {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if Task.isCancelled { return }
            }
            guard !Task.isCancelled, let song = self.desired, song.key != self.shown?.key else { return }
            let img = await self.loadArt(song.artURL)
            guard !Task.isCancelled, self.desired?.key == song.key else { return }
            self.shown = song
            self.sink?.send(.drop(song, img))
            Self.log.info("aquarium drop: \(song.key, privacy: .public) art \(img != nil ? "yes" : "no", privacy: .public)")
        }
    }

    // MARK: - Art (small cache; decoded and downsampled off the main thread)

    private func loadArt(_ url: URL?) async -> CGImage? {
        guard let url else { return nil }
        if let c = art[url] { return c }
        let img: CGImage? = await withTaskGroup(of: CGImage?.self) { group in
            group.addTask { await Self.fetch(url) }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(Self.artCap * 1e9)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let img else {
            Self.log.info("aquarium art missing or late: \(url.absoluteString, privacy: .public)")
            return nil
        }
        art[url] = img
        artOrder.append(url)
        while artOrder.count > 6 { art[artOrder.removeFirst()] = nil }
        return img
    }

    /// The cover, decoded and downsampled to 1024 px (the sleeve prints at that size or less).
    nonisolated static func fetch(_ url: URL) async -> CGImage? {
        let data: Data?
        if url.isFileURL { data = try? Data(contentsOf: url) }
        else { data = try? await URLSession.shared.data(from: url).0 }
        guard let data, !Task.isCancelled else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceThumbnailMaxPixelSize: 1024,
                                         kCGImageSourceCreateThumbnailWithTransform: true]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }.value
    }
}

// MARK: - Demo (no Sonos needed)

/// A fake track sequence from the bundled demo covers (Resources/Aquarium/demo, the four fictional test
/// covers), so the tank can be seen in the simulator or on the TV without music:
///
///   launch argument  -debug.aquariumDemo YES     (or: defaults write <bundle> debug.aquariumDemo -bool YES)
///   optional         -debug.aquariumDemoInterval 40   (seconds per track, default 45)
///
/// Each track plays for `interval` seconds, then the next one drops. The second track pauses for 8 s in the
/// middle (the air pump stops and restarts). The demo starts part way into its first track, so the first
/// sleeve is already resting when the tank fades in.
@MainActor
final class AquariumDemoSequence: ObservableObject {
    @Published private(set) var state = SonosState.empty
    private var timer: Timer?
    private let epoch: Date
    let interval: Double

    static var enabled: Bool { UserDefaults.standard.bool(forKey: "debug.aquariumDemo") }

    private struct Fake { let title, artist, cover: String }
    private let tracks: [Fake] = [
        Fake(title: "Night Drive", artist: "Coastline", cover: "cover_night_city"),
        Fake(title: "Golden Hour", artist: "Wandering Lights", cover: "cover_warm_abstract"),
        Fake(title: "Paper Moons", artist: "The Lanterns", cover: "cover_pale_sky"),
        Fake(title: "Slow Tide", artist: "Harbor Lights", cover: "cover_busy_pattern"),
    ]

    init() {
        let v = UserDefaults.standard.double(forKey: "debug.aquariumDemoInterval")
        interval = v >= 10 ? v : 45
        epoch = Date().addingTimeInterval(-6)
    }

    func start() {
        guard timer == nil else { return }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func tick() {
        let t = Date().timeIntervalSince(epoch)
        let i = Int(t / interval)
        let within = t - Double(i) * interval
        let f = tracks[i % tracks.count]
        let pausedSpan = (i % tracks.count == 1) && within >= interval / 2 && within < interval / 2 + 8
        let elapsed = (i % tracks.count == 1 && within >= interval / 2 + 8) ? within - 8 : min(within, interval / 2)
        let url = Bundle.main.url(forResource: f.cover, withExtension: "jpg", subdirectory: "Aquarium/demo")
        let next = SonosState(playing: !pausedSpan, paused: pausedSpan,
                              track: NowPlayingTrack(title: f.title, artist: f.artist, album: "", albumArtURL: url,
                                                     durationMs: Int(interval * 1000),
                                                     elapsedMs: Int(((i % tracks.count == 1) ? elapsed : within) * 1000)),
                              stationName: "", volume: 30, loaded: true)
        if next != state { state = next }
    }
}
