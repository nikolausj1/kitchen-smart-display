import AVFoundation
import SwiftUI
import UIKit

// MixtapeUnspoolVideo - the knock gag's tape and pencil, pre-rendered in
// Blender (Resources/MixtapeUnspool.mov: HEVC with premultiplied alpha,
// 1920 x 1080, 30 fps, 10.5 s; frame 0 is the knock instant). It covers the
// whole deck frame and is drawn above everything, the door included (the
// render already lays the open door over the tape behind it). The door
// itself, the hub turn and the transport freeze still come from
// UnspoolTimeline; this only replaces UnspoolRibbonCanvas and
// UnspoolPencilCanvas (debug.mixtapeLiveRibbon YES brings those back).
//
// Sync: the player is loaded and prerolled at time 0, paused and hidden,
// while the deck is on show. A knock shows the layer and starts the player
// with setRate(_:time:atHostTime:), pinning video time 0 to the gag's own
// start (MixtapeUnspool.start) on the host clock, so the video and the door
// share one origin and cannot drift apart. After the gag (or a song change
// mid-gag) the layer hides at once and the player goes back to time 0,
// paused and prerolled, for the next knock.
//
// Silent: the file has no audio track, the player is muted, and the session
// category is ambient (as MusicVideoPlayer sets it), so it never interrupts
// anything.
@MainActor
final class MixtapeUnspoolVideo {
    static let url = Bundle.main.url(forResource: "MixtapeUnspool", withExtension: "mov")

    /// The view the deck shows (above its TimelineView); its layer is the player's.
    let view = PlayerView()
    private let player = AVPlayer()
    private var item: AVPlayerItem?
    private var statusObs: NSKeyValueObservation?
    private var ready = false
    private var prerolled = false
    /// The knock's host time while a gag runs (nil: idle, hidden).
    private var hostStart: CMTime?
    private var holdAt: Double?
    private var knockDate: Date?

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    init?() {
        guard let url = Self.url else { return nil }
        try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default)
        player.isMuted = true
        player.volume = 0
        player.automaticallyWaitsToMinimizeStalling = false   // required by setRate(_:time:atHostTime:)
        player.actionAtItemEnd = .pause
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        let l = view.playerLayer
        l.player = player
        l.videoGravity = .resize                 // the file's 16:9 frame is the deck's frame rect
        l.pixelBufferAttributes = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        l.backgroundColor = UIColor.clear.cgColor
        l.isOpaque = false
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        view.isHidden = true
        let it = AVPlayerItem(asset: AVURLAsset(url: url))
        it.preferredForwardBufferDuration = 2
        item = it
        statusObs = it.observe(\.status, options: [.initial, .new]) { [weak self] it, _ in
            let s = it.status
            Task { @MainActor in self?.statusChanged(s) }
        }
        player.replaceCurrentItem(with: it)
    }

    private func statusChanged(_ s: AVPlayerItem.Status) {
        switch s {
        case .readyToPlay:
            guard !ready else { return }
            ready = true
            if hostStart != nil || holdAt != nil { apply() } else { rewind() }
        case .failed:
            MixtapeManifest.log.error("mixtape unspool video failed: \(self.item?.error?.localizedDescription ?? "?", privacy: .public)")
        default: break
        }
    }

    /// The gag starts: show and play with video time 0 at `start` (the
    /// knock), or, for a debug still, show the frame at `holdAt`.
    func start(at start: Date, holdAt: Double? = nil) {
        // The knock's instant on the host clock: now, less the time since it.
        let host = CMClockGetTime(CMClockGetHostTimeClock())
        hostStart = CMTimeSubtract(host, CMTime(seconds: Date().timeIntervalSince(start), preferredTimescale: 1_000_000_000))
        self.holdAt = holdAt
        knockDate = start
        CATransaction.begin(); CATransaction.setDisableActions(true)
        view.isHidden = false
        CATransaction.commit()
        if ready { apply() }
        else { MixtapeManifest.log.info("mixtape unspool video: knock before the video was ready; it joins in step") }
    }

    private func apply() {
        guard let hostStart else { return }
        if let h = holdAt {
            player.pause()
            player.seek(to: CMTime(seconds: h, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            return
        }
        player.setRate(1, time: .zero, atHostTime: hostStart)
        if let k = knockDate {
            MixtapeManifest.log.info("mixtape unspool video: started \(Int(Date().timeIntervalSince(k) * 1000)) ms after the knock (video time pinned to it), prerolled \(self.prerolled, privacy: .public)")
        }
        // Drift check for the log: the player's time against the gag's.
        for at in [1.0, 8.0] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(at * 1e9))
                guard let self, let k = self.knockDate, self.hostStart != nil else { return }
                let v = self.player.currentTime().seconds, g = Date().timeIntervalSince(k)
                MixtapeManifest.log.info("mixtape unspool video: at gag t = \(String(format: "%.3f", g), privacy: .public) s video t = \(String(format: "%.3f", v), privacy: .public) s (\(Int((v - g) * 1000)) ms)")
            }
        }
    }

    /// The gag is over (or cut short): hide at once, back to 0, ready again.
    func stop() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        view.isHidden = true
        CATransaction.commit()
        hostStart = nil
        holdAt = nil
        knockDate = nil
        player.pause()
        if ready { rewind() }
    }

    private func rewind() {
        prerolled = false
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
            Task { @MainActor in
                guard let self, done, self.hostStart == nil, self.player.rate == 0 else { return }
                self.player.preroll(atRate: 1) { ok in
                    Task { @MainActor [weak self] in if ok && self?.hostStart == nil { self?.prerolled = true } }
                }
            }
        }
    }
}

/// The video's view, placed over the deck frame (outside the TimelineView:
/// it is shown and hidden by MixtapeUnspoolVideo itself, not per frame).
struct MixtapeUnspoolVideoLayer: UIViewRepresentable {
    let video: MixtapeUnspoolVideo
    func makeUIView(context: Context) -> MixtapeUnspoolVideo.PlayerView { video.view }
    func updateUIView(_ v: MixtapeUnspoolVideo.PlayerView, context: Context) {}
}
