import SwiftUI
import SceneKit
import Metal
import os

// AquariumView - the Aquarium Now Playing style (docs/designs/aquarium.md). Replaces the mat when
// musicMatMode == .framed and framedBackdrop == .aquarium.
//
//   AquariumView (SwiftUI)        black, then the tank fades in once its first frame is on screen
//    +- AquariumHost              owns the SCNView; builds the scene ONCE, off the main thread
//    +- AquariumDirector          the SCNView delegate: on the render thread, applies the model's commands
//    |                            and drives AquariumScene.update(time:) from a monotonic scene clock
//    +- AquariumModel             SonosState -> commands (drop, place, pump), like MixtapeModel
//    +- AquariumHUD               fps, ms per frame, update ms (off by default; see below)
//
// Debug switches (UserDefaults, so a launch argument "-key value" works as well as `defaults write`):
//   debug.aquariumHUD      YES      the frame-time HUD
//   debug.aquariumDemo     YES      fake tracks from the bundled demo covers (AquariumDemoSequence)
//   debug.aquariumQuality  mac      the Mac preset instead of .appleTV (experiments only)
//   debug.aquariumScale    0.5 ...  drawable as a fraction of 3840 x 2160 (default: the preset's renderScale)
//   debug.aquariumFPS      60       frame-rate cap (default: the preset's framesPerSecond)
//   debug.aquariumAA       1|2|4    MSAA samples (default: the preset's antialiasing)
//   debug.aquariumFXAA     NO       never the FXAA pass (the governor's tiers 4 and 5 otherwise use it)
//   debug.aquariumDither   NO       no dither post pass (banding check)
//   debug.aquariumTier     0...7    pin the frame governor's tier (AquariumFrameGovernor); unset: it adapts
//   debug.aquariumSlowMs   ms       sleep this long in every update (to watch the governor step down)
//   debug.aquariumTapEvery s        a synthetic knock on the glass every s seconds (>= 5; side cycles left, front,
//                                   right; strength debug.aquariumTapStrength, default 0.8)
//
// Tap the glass (round 4, docs/designs/aquarium-tap-the-glass.md): while the tank is on show, AquariumTapListener
// holds the hub's long-poll /api/aquarium/tap/next open; a knock (a vibration sensor on the TV through Home
// Assistant) arrives within one LAN round trip and the director calls AquariumScene.tapGlass on the render thread.
// Settings' "Tap the Glass" row leaves Settings and knocks once two seconds after the tank is back on screen.
//
// Tanks (round 4, AquariumTankPresets.swift): a left or right swipe on the Siri Remote's touch surface (RootView,
// only while the Aquarium is on show) posts `.aquariumTankStep`; the host builds the next tank off the main and
// render threads while the current one keeps running, then the director dims the tank light, swaps the stage
// while dark, and strikes the new tank's light. Local to this TV (UserDefaults, never the hub):
//   aquarium.tank          the chosen tank's name (unset: a different preset each day)
//   aquarium.autoTank      0 off (default), 1 a new tank every 5 songs, 2 every hour
//   debug.aquariumTankCycle  s   a synthetic swipe every s seconds (the simulator cannot send swipes without its
//                                remote window); with debug.aquariumTankBurst YES each one is three swipes 0.25 s apart
//
// The frame governor (AquariumFrameGovernor) runs in the director: it measures the delivered frame interval and
// steps quality down a tier when the tank cannot hold 30 fps (back up only after a long steady stretch). Every
// 10 s it logs one line (Logger and print, so `devicectl device process launch --console` shows it): fps, frame
// p95, update ms, tier.

struct AquariumView: View {
    let state: SonosState
    @StateObject private var host = AquariumHost()
    @StateObject private var model = AquariumModel()
    @StateObject private var demo = AquariumDemoSequence()
    /// The Settings screen's "Aquarium Stats" row (local only) or `-debug.aquariumHUD YES`.
    @AppStorage("debug.aquariumHUD") private var showHUD = false
    private let demoOn = AquariumDemoSequence.enabled

    private var input: SonosState { demoOn ? demo.state : state }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black
            AquariumSceneView(host: host)
                .id(host.viewGeneration)   // a tank change puts the new tank on a fresh SCNView
                // 0.001, not 0, while hidden: the view must keep drawing for the anti-aliasing warm-up (an opacity of 0
                // may let the compositor skip it); one thousandth of the tank on black is invisible
                .opacity(host.ready ? 1 : 0.001)
                .animation(.easeInOut(duration: 1.6), value: host.ready)
            if showHUD { AquariumHUD(host: host) }
            AquariumTankCard(host: host)
        }
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: .aquariumTankStep)) { note in
            host.step((note.userInfo?["step"] as? Int) ?? 1)
        }
        .onChange(of: model.shown?.key) { _, _ in host.songChanged() }
        .onChange(of: host.ready) { _, ready in if ready { host.knockIfTestPending() } }
        .task {
            // debug.aquariumTapEvery s: a synthetic knock every s seconds (no sensor, no remote needed)
            let every = UserDefaults.standard.double(forKey: "debug.aquariumTapEvery")
            guard every >= 5 else { return }
            let k = UserDefaults.standard.object(forKey: "debug.aquariumTapStrength") as? Double ?? 0.8
            var i = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(every * 1e9))
                host.knock([AquariumGlassSide.left, .front, .right][i % 3], strength: Float(k))
                i += 1
            }
        }
        .task {
            let every = UserDefaults.standard.double(forKey: "debug.aquariumTankCycle")
            guard every >= 5 else { return }
            let burst = UserDefaults.standard.bool(forKey: "debug.aquariumTankBurst")
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(every * 1e9))
                for i in 0..<(burst ? 3 : 1) {
                    if i > 0 { try? await Task.sleep(nanoseconds: 250_000_000) }
                    host.step(1)
                }
            }
        }
        .onAppear {
            host.model = model
            model.sink = host.director
            if demoOn { demo.start() }
            host.start()
            model.ingest(input)
        }
        .onDisappear {
            demo.stop()
            host.stop()
        }
        .onChange(of: input) { _, s in model.ingest(s) }
    }
}

// MARK: - SCNView

private struct AquariumSceneView: UIViewRepresentable {
    let host: AquariumHost
    func makeUIView(context: Context) -> SCNView { host.view }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}

/// Owns the SCNView and the one-time scene build.
@MainActor
final class AquariumHost: ObservableObject {
    @Published private(set) var ready = false
    let director = AquariumDirector()
    /// Replaced (with `viewGeneration`) at every tank change: a fresh SCNView per tank, so nothing the old view's
    /// renderer kept for the old tank outlives it (the simulator showed the footprint creeping with one view).
    private(set) var view: SCNView
    @Published private(set) var viewGeneration = 0
    let quality: AquariumScene.Quality
    private(set) var stage: AquariumStage?
    private var building = false
    private var stopped = false
    /// Build report for the HUD and the log.
    private(set) var buildReport = ""
    /// The preset's drawable fraction (the governor's tiers 6 and 7 go below it).
    private var baseRenderScale: Float = 0.5
    /// The two post passes (FXAA + dither, dither alone), built once.
    private var postPasses: (fxaa: SCNTechnique?, dither: SCNTechnique?) = (nil, nil)

    // Tanks (round 4)
    weak var model: AquariumModel?
    /// The tank on show, and the one the remote last asked for (they differ while a change is under way).
    private(set) var tankIndex = 0
    private var wantedIndex = 0
    /// A new tank is being built or the light is changing over: one change at a time; swipes in the meantime
    /// move `wantedIndex` and the latest wins when this one is done.
    private var swapping = false
    /// Tap the glass (round 4): the hub's long-poll, held only between start() and stop().
    private let tapListener = AquariumTapListener()
    /// The name card (the tank's name, fading out two seconds after its light is up).
    @Published private(set) var card: AquariumTankPreset?
    @Published private(set) var cardVisible = false
    private var cardSeq = 0
    private var songsSinceChange = 0
    private var lastChange = Date()
    private var hourly: Timer?
    /// Wall time of the last tank build (for the log and the HUD).
    private(set) var lastSwapReport = ""

    /// Every stage this host let go (built and discarded, or retired by a swap), weakly: the log says how many are
    /// still alive after each change (they must all go).
    private var retired: [WeakStage] = []
    private final class WeakStage { weak var stage: AquariumStage?; init(_ s: AquariumStage) { stage = s } }
    private func retire(_ s: AquariumStage?) {
        guard let s else { return }
        retired.append(WeakStage(s))
    }
    private func logRetired() {
        retired.removeAll { $0.stage == nil }
        let line = String(format: "aquarium tank change: %d let-go stages still alive, footprint %.0f MB", retired.count, AquariumMemory.footprintMB())
        AquariumModel.log.info("\(line, privacy: .public)")
        print(line)
    }

    static let tankKey = "aquarium.tank"
    static let autoKey = "aquarium.autoTank"
    /// The saved tank, or a different preset each day until one is chosen.
    static func savedTankIndex() -> Int {
        AquariumTankPreset.index(of: UserDefaults.standard.string(forKey: tankKey))
            ?? Int(AquariumStageConfig.daySeed() % UInt64(AquariumTankPreset.all.count))
    }

    init() {
        let d = UserDefaults.standard
        var q: AquariumScene.Quality = d.string(forKey: "debug.aquariumQuality") == "mac" ? .mac : .appleTV
        if d.double(forKey: "debug.aquariumScale") > 0 { q.renderScale = Float(d.double(forKey: "debug.aquariumScale")) }
        if d.integer(forKey: "debug.aquariumFPS") > 0 { q.framesPerSecond = d.integer(forKey: "debug.aquariumFPS") }
        if d.integer(forKey: "debug.aquariumAA") > 0 { q.antialiasing = d.integer(forKey: "debug.aquariumAA") }
        quality = q
        baseRenderScale = q.renderScale
        let pin = d.object(forKey: "debug.aquariumTier") != nil ? d.integer(forKey: "debug.aquariumTier") : nil
        // device package: forget a held tier from an older preset (schema), or on request (`-debug.aquariumResetTier YES`)
        if d.integer(forKey: "aquarium.governorSchema") != AquariumFrameGovernor.savedTierSchema || d.bool(forKey: "debug.aquariumResetTier") {
            d.removeObject(forKey: AquariumDirector.savedTierKey)
            d.set(AquariumFrameGovernor.savedTierSchema, forKey: "aquarium.governorSchema")
        }
        // the last stable tier from an earlier launch (local to this TV; `aquarium.governorTier`)
        director.governor = AquariumFrameGovernor(targetFPS: Double(q.framesPerSecond), pinned: pin,
                                                  startTier: d.object(forKey: AquariumDirector.savedTierKey) != nil
                                                      ? d.integer(forKey: AquariumDirector.savedTierKey) : Self.firstLaunchTier())
        director.slowMs = d.double(forKey: "debug.aquariumSlowMs")
        let v = Self.makeView(q)
        // Anti-aliasing and the post pass are set per governor tier (setViewTier): round 4's TV preset is MSAA 4x
        // with a dither pass; the governor steps to 2x, then FXAA, before it shrinks the drawable.
        // `-debug.aquariumFXAA NO` keeps FXAA off, `-debug.aquariumDither NO` drops the dither pass.
        postPasses = (AquariumFXAA.technique(device: v.device, fxaa: true), AquariumFXAA.technique(device: v.device, fxaa: false))
        // The drawable: a fraction of the panel's 3840 pixels across; the TV upscales the rest.
        view = v
        director.view = v
        // the tank fades in once the anti-aliasing warm-up has drawn (warmAntialiasing), not on the first frame
        director.onFirstFrame = nil
        director.onRenderScale = { [weak self] tier in
            Task { @MainActor in self?.setViewTier(tier) }
        }
        setViewTier(director.governor.tier)
    }

    /// The view's part of a governor tier: MSAA, the post pass, the drawable. Main thread; SceneKit picks the
    /// changes up on its next frame (new targets once: one slow frame per change, and changes are rare).
    private func setViewTier(_ tier: Int, force: Bool = false) {
        let d = UserDefaults.standard
        let fxaaAllowed = d.object(forKey: "debug.aquariumFXAA") as? Bool ?? true
        let ditherOn = quality.dither && (d.object(forKey: "debug.aquariumDither") as? Bool ?? true)
        let aa = AquariumFrameGovernor.antialiasing(tier: tier, preset: quality.antialiasing, presetFXAA: quality.fxaa)
        let mode: SCNAntialiasingMode = aa.msaa >= 4 ? .multisampling4X : (aa.msaa >= 2 ? .multisampling2X : .none)
        if view.antialiasingMode != mode { view.antialiasingMode = mode }
        let tech = aa.fxaa && fxaaAllowed ? postPasses.fxaa : (ditherOn ? postPasses.dither : nil)
        if view.technique !== tech { view.technique = tech }
        msaaNow = aa.msaa
        setRenderScale(tier: tier, force: force)
    }
    /// MSAA samples in use (the HUD).
    private(set) var msaaNow = 1

    private static func makeView(_ q: AquariumScene.Quality) -> SCNView {
        let v = SCNView(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
        v.backgroundColor = .black
        v.isPlaying = false
        v.rendersContinuously = true
        v.isJitteringEnabled = false
        v.preferredFramesPerSecond = q.framesPerSecond
        // MSAA and the post pass: setViewTier (per governor tier), also for the fresh view of a tank change
        return v
    }

    /// With no saved tier (first launch): today's Apple TV 4K (A15, `AppleTV14,1`, and anything older) starts at
    /// "MSAA down" (fewer fish, MSAA 2x) and probes up after the governor's hold; a newer box starts at the top.
    static func firstLaunchTier() -> Int {
        var u = utsname(); uname(&u)
        let id = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        guard id.hasPrefix("AppleTV"), let major = Int(id.dropFirst(7).split(separator: ",").first ?? "") else { return 0 }
        // device-2 (measured 2026-11-20): the Apple TV 4K (4th gen) holds a locked 30 at 1080p only from tier 6 (Night
        // Reef) to 8 (Bright Water), so it starts at 6 and probes up from there
        // device-4 headroom (900p preset): tier 5 (MSAA 2x) holds a locked 30 in all three tanks; tiers 2 and 4 dipped
        // to 28.7 to 29.2 in Bright Water
        return major <= 14 ? 5 : 5
    }

    /// The drawable for a governor tier (the preset's below tier 6). Main thread; SceneKit picks the new drawable
    /// size up on its next frame.
    private func setRenderScale(tier: Int, force: Bool = false) {
        let scale = AquariumFrameGovernor.renderScale(tier: tier).map { min($0, baseRenderScale) } ?? baseRenderScale
        let screen = UIScreen.main
        let pointsWide = max(1, screen.bounds.width)
        let f = min(screen.nativeScale, CGFloat(3840 * scale) / pointsWide)
        guard force || abs(view.contentScaleFactor - f) > 0.001 else { return }
        view.contentScaleFactor = f
        let px = CGSize(width: view.bounds.width * f, height: view.bounds.height * f)
        if px.width > 0 { director.drawableSize = px }
    }

    func start() {
        stopped = false
        // tap the glass: hold the hub's long-poll while the tank is on show (AquariumTapListener)
        tapListener.onTap = { [weak self] side, strength in self?.knock(side, strength: strength) }
        tapListener.start()
        if let s = stage { attach(s); return }
        guard !building else { return }
        building = true
        let device = view.device ?? MTLCreateSystemDefaultDevice()
        var cfg = baseConfig()
        tankIndex = Self.savedTankIndex()
        wantedIndex = tankIndex
        cfg.apply(AquariumTankPreset.all[tankIndex])
        startHourly()
        clockMood = nil
        followClock(seconds: 0)
        let log = AquariumModel.log
        Task.detached(priority: .userInitiated) { [weak self] in
            let m0 = AquariumMemory.footprintMB()
            let stage = AquariumStage.assemble(device: device, config: cfg)
            // The first update compiles the mirror and caustic pipelines (about a second on the Mac): do it
            // here, before the scene is on a view, so the render thread never stalls on it.
            let w0 = Date()
            // (integration: on a thread with a big stack: the first update of a full community overflowed the
            // concurrency pool's small stack in the Debug simulator build, a crash at launch)
            let warmDone = DispatchSemaphore(value: 0)
            let warmThread = Thread { stage.scene.update(time: 1.0 / 30); warmDone.signal() }
            warmThread.stackSize = 16 << 20
            warmThread.start()
            warmDone.wait()
            let warm = Date().timeIntervalSince(w0)
            let m1 = AquariumMemory.footprintMB()
            let report = String(format: "built %.1f s + warm %.1f s, seed %llu, mem %.0f -> %.0f MB (avail %.0f MB)",
                                stage.buildSeconds, warm, cfg.seed, m0, m1, AquariumMemory.availableMB())
            log.info("aquarium \(report, privacy: .public)")
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.building = false
                self.stage = stage
                self.buildReport = report
                self.director.buildReport = report
                // Compile the scene's materials before the first frame, then show it.
                self.view.prepare([stage.scene.scene]) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, !self.stopped else { return }
                        self.attach(stage)
                    }
                }
            }
        }
    }

    private func attach(_ stage: AquariumStage) {
        director.attach(stage, clock: 1.0 / 30)
        view.scene = stage.scene.scene
        view.pointOfView = stage.scene.cameraNode
        view.delegate = director
        view.isPlaying = true
        let px = (view.layer as? CAMetalLayer)?.drawableSize ?? .zero
        director.drawableSize = px
        warmAntialiasing()
        AquariumModel.log.info("aquarium on screen: drawable \(Int(px.width))x\(Int(px.height)), \(self.quality.framesPerSecond) fps cap, MSAA \(self.msaaNow)x")
    }

    /// Round 4: SceneKit compiles every pipeline again for a sample count it has not drawn with (1 to 1.5 s on the
    /// Mac, longer on the A15), which made the governor's anti-aliasing steps a long freeze. While the tank is
    /// still hidden (opacity 0), draw a couple of frames with each configuration the governor can pick (no MSAA
    /// with FXAA, 2x, then the preset), so a later step finds its pipelines compiled. Then fade in.
    private func warmAntialiasing() {
        let target = director.governor.tier
        let stages = quality.antialiasing > 1 && director.governor.pinned == nil ? [6, 5, target] : [target]
        Task { @MainActor [weak self] in
            for tier in stages {
                guard let self, !self.stopped else { return }
                self.setViewTier(tier)
                let f0 = self.director.stats().frames
                let t0 = Date()
                while self.director.stats().frames < f0 + 3 && Date().timeIntervalSince(t0) < 2.5 {
                    try? await Task.sleep(nanoseconds: 30_000_000)
                }
            }
            guard let self, !self.stopped else { return }
            self.ready = true
        }
    }

    private func baseConfig() -> AquariumStageConfig {
        var cfg = AquariumStageConfig()
        cfg.quality = quality
        cfg.seed = AquariumStageConfig.daySeed()
        cfg.live = true
        return cfg
    }

    // MARK: Changing tanks

    /// The remote's swipe: the next (+1) or previous (-1) tank. Saved at once; the change follows.
    func step(_ d: Int) {
        guard !stopped else { return }
        wantedIndex = AquariumTankPreset.step(wantedIndex, by: d)
        let p = AquariumTankPreset.all[wantedIndex]
        UserDefaults.standard.set(p.name, forKey: Self.tankKey)
        showCard(p)
        songsSinceChange = 0
        lastChange = Date()
        pumpSwap()
    }

    /// A new song (the automatic change, if it is on).
    func songChanged() {
        songsSinceChange += 1
        if UserDefaults.standard.integer(forKey: Self.autoKey) == 1, songsSinceChange >= 5 { step(1) }
    }

    private func startHourly() {
        hourly?.invalidate()
        hourly = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.followClock(seconds: 600)
                guard UserDefaults.standard.integer(forKey: Self.autoKey) == 2,
                      Date().timeIntervalSince(self.lastChange) >= 3600 else { return }
                self.step(1)
            }
        }
    }

    static let clockKey = "aquarium.followClock"
    private var clockMood: String?
    /// The optional day cycle (`aquarium.followClock`, off by default): the tank's light follows the real clock,
    /// the preset's own mood by day, late afternoon from 16:00, dusk from 19:00, moonlight from 21:00 to 6:00,
    /// each change blended over ten minutes. Off: the preset's mood.
    func followClock(seconds: Double) {
        let preset = AquariumTankPreset.all[tankIndex]
        var m = preset.mood
        if UserDefaults.standard.bool(forKey: Self.clockKey) {
            let h = Calendar.current.component(.hour, from: Date())
            if h >= 21 || h < 6 { m = .moonlight } else if h >= 19 { m = .dusk } else if h >= 16 { m = .afternoon }
        }
        guard m.name != clockMood else { return }
        let first = clockMood == nil
        clockMood = m.name
        if first && m == preset.mood { return }
        director.setMood(m, seconds: first ? 0 : seconds)
    }

    private func showCard(_ p: AquariumTankPreset) {
        card = p
        cardVisible = true
        cardSeq += 1
        let seq = cardSeq
        Task { @MainActor [weak self] in
            // up while the new tank is built and lit, then two seconds more
            var waited = 0.0
            while let self, self.swapping || self.wantedIndex != self.tankIndex, waited < 60 {
                try? await Task.sleep(nanoseconds: 200_000_000); waited += 0.2
            }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, self.cardSeq == seq else { return }
            self.cardVisible = false
        }
    }

    /// Start the next change if one is wanted and none is running. The new stage is assembled on a background
    /// task (the current tank keeps running), compiled for the view, then handed to the director, which dims the
    /// light, and calls back when it is dark to swap the scenes here.
    private func pumpSwap() {
        guard stage != nil, !swapping, !stopped, wantedIndex != tankIndex else { return }
        swapping = true
        let idx = wantedIndex
        let preset = AquariumTankPreset.all[idx]
        let arrival = model?.arrival()
        let arrivalKey = model?.shownKey
        let cfg = baseConfig()
        let device = view.device ?? MTLCreateSystemDefaultDevice()
        let log = AquariumModel.log
        // Two tanks alive at once roughly doubles the footprint for a few seconds (1.8 GB peak on the Mac against
        // 1.0 to 1.2 GB with one). When the OS says memory is short, change over the slow way instead: dim, let
        // the old tank go, build the new one in the dark (the name card stays up), light it.
        let avail = AquariumMemory.availableMB()
        if avail > 0 && avail < 900 {
            log.info("aquarium tank change: \(Int(avail)) MB available, building in the dark")
            director.beginSwap(onDark: { [weak self] in
                Task { @MainActor in self?.swapInTheDark(preset: preset, index: idx, arrival: arrival, songKey: arrivalKey, cfg: cfg, device: device) }
            }, onLit: { [weak self] in
                Task { @MainActor in guard let self else { return }; self.swapping = false; self.pumpSwap() }
            })
            return
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            let m0 = AquariumMemory.footprintMB()
            let t0 = Date()
            let st = AquariumStage.assembleForSwap(device: device, config: cfg, preset: preset, arrival: arrival)
            AquariumHost.compile(st, device: device)
            let secs = Date().timeIntervalSince(t0)
            let report = String(format: "tank '%@' built in %.1f s, mem %.0f -> %.0f MB", preset.name, secs, m0, AquariumMemory.footprintMB())
            log.info("aquarium \(report, privacy: .public)")
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.lastSwapReport = report
                // a newer swipe while it was building: let this one go, build the wanted one
                guard !self.stopped, self.wantedIndex == idx else { self.retire(st); self.swapping = false; self.pumpSwap(); return }
                self.director.beginSwap(onDark: { [weak self] in
                    Task { @MainActor in self?.finishSwap(st, index: idx, songKey: arrivalKey) }
                }, onLit: { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        self.swapping = false
                        self.logRetired()
                        self.pumpSwap()
                    }
                })
            }
        }
    }

    /// Compile a new tank's materials before it goes on the view, on a throwaway renderer (background thread).
    /// NOT `SCNView.prepare`: the view's renderer keeps what it prepared for every scene it was ever given, about
    /// 45 MB a tank change (`aquarium-render --swap-bench 16` with AQ_SWAP_PREPARE=1 grows 1364 -> 1740 -> 1996 MB per
    /// cycle of eight; a throwaway renderer, AQ_SWAP_PREPARE=2, stays flat at 1430 to 1520 MB). The compiled
    /// pipelines are shared through the device, so the view's first frame of the new tank finds them; the light is
    /// off at that moment anyway.
    nonisolated static func compile(_ st: AquariumStage, device: MTLDevice?) {
        autoreleasepool {
            let r = SCNRenderer(device: device, options: nil)
            _ = r.prepare(st.scene.scene, shouldAbortBlock: nil)
        }
    }

    /// The low-memory change: the tank is dark; let it go, then build and show the new one.
    private func swapInTheDark(preset: AquariumTankPreset, index: Int, arrival: AquariumStage.Arrival?, songKey: String?,
                               cfg: AquariumStageConfig, device: MTLDevice?) {
        director.dropStage()
        view.scene = nil
        stage = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            let st = AquariumStage.assembleForSwap(device: device, config: cfg, preset: preset, arrival: arrival)
            AquariumHost.compile(st, device: device)
            await MainActor.run { [weak self] in self?.finishSwap(st, index: index, songKey: songKey) }
        }
    }

    /// The light is off: the new stage goes on the view and the director; the old one is let go (released on a
    /// background queue a moment later, after SceneKit's render thread has moved off it).
    private func finishSwap(_ st: AquariumStage, index: Int, songKey: String?) {
        guard !stopped else { swapping = false; return }
        director.attachSwapped(st)
        // the new tank on a fresh view; the old view stops and lets go of its scene
        let oldView = view
        oldView.isPlaying = false
        oldView.delegate = nil
        oldView.scene = nil
        let v = Self.makeView(quality)
        v.frame = oldView.frame
        view = v
        director.view = v
        let tier = director.stats().tier
        setViewTier(tier, force: true)   // MSAA, the post pass and the drawable on the fresh view
        v.scene = st.scene.scene
        v.pointOfView = st.scene.cameraNode
        v.delegate = director
        v.isPlaying = true
        viewGeneration += 1
        let old = stage
        retire(old)
        stage = st
        tankIndex = index
        clockMood = nil
        followClock(seconds: 0)
        if model?.shownKey != songKey { model?.resendShown() }   // the song changed while it was being built
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) { withExtendedLifetime(old) {} }
    }

    // MARK: Tap the glass (round 4)

    /// A knock on the glass, from the hub (the vibration sensor) or the Settings test row. Only while the tank is on
    /// show: a knock that comes in while it builds or changes is dropped, never queued to land late.
    func knock(_ side: AquariumGlassSide, strength: Float) {
        guard ready, !stopped, !swapping else { return }
        director.send(.tap(side, strength))
    }

    /// Settings' "Tap the Glass" row stores when it was pressed; knock once, two seconds after the tank is on show.
    static let testTapKey = "aquarium.testTap"
    static let testTapStrengthKey = "aquarium.testTapStrength"
    static let testTapStrengths: [(name: String, value: Float)] = [("Soft", 0.3), ("Firm", 0.65), ("Hard", 1.0)]
    func knockIfTestPending() {
        let d = UserDefaults.standard
        let at = d.double(forKey: Self.testTapKey)
        guard at > 0, Date().timeIntervalSince1970 - at < 120 else { return }
        d.removeObject(forKey: Self.testTapKey)
        let k = Self.testTapStrengths[min(2, max(0, d.object(forKey: Self.testTapStrengthKey) as? Int ?? 1))].value
        let side = [AquariumGlassSide.left, .front, .right][Int(at) % 3]
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.knock(side, strength: k)
        }
    }

    func stop() {
        hourly?.invalidate(); hourly = nil
        tapListener.stop()
        stopped = true
        view.isPlaying = false
        view.delegate = nil
        view.scene = nil
        director.detach()
        ready = false
    }
}

// MARK: - Render thread

/// The SCNView's delegate. Everything here runs on SceneKit's render thread; the main thread only queues
/// commands (`send`) and reads `stats()`, both under the lock.
final class AquariumDirector: NSObject, SCNSceneRendererDelegate, AquariumCommandSink {
    /// The governor's tier, saved at every change and read at the next launch (round 4 integration).
    static let savedTierKey = "aquarium.governorTier"
    private var tierChangedAt = 0.0
    private lazy var savedTier = UserDefaults.standard.integer(forKey: Self.savedTierKey)
    struct Stats {
        var fps = 0.0, frameMs = 0.0, updateMs = 0.0, renderMs = 0.0, worstUpdateMs = 0.0
        var clock = 0.0
        var drawable = CGSize.zero
        var report = ""
        var tier = 0, windowFPS = 0.0, frameP95 = 0.0, pinned = false
        /// Frames drawn since attach (the host's anti-aliasing warm-up counts them).
        var frames = 0
    }
    weak var view: SCNView?
    var onFirstFrame: (() -> Void)?
    /// Called (render thread) when the governor's tier moves across the view's tiers (4 to 7: MSAA, drawable).
    var onRenderScale: ((Int) -> Void)?
    /// Set once on the main thread before the first frame.
    var governor = AquariumFrameGovernor()
    var slowMs = 0.0
    private var lastFrameTime: TimeInterval?
    private var nextPerfLog = 10.0
    var buildReport: String { get { lock.withLock { _stats.report } } set { lock.withLock { _stats.report = newValue } } }

    private let lock = NSLock()
    private var stage: AquariumStage?
    private var pending: [AquariumCommand] = []
    private var clock = 0.0
    private var lastTime: TimeInterval?
    private var updateEnd: UInt64 = 0
    private var firstFrameSent = false
    private var _stats = Stats()
    private var windowStart: UInt64 = 0, windowFrames = 0, windowWorst = 0.0
    private var lastHitchLog = -10.0
    /// Set on the main thread after layout (UIKit is not read from the render thread).
    var drawableSize: CGSize { get { lock.withLock { _stats.drawable } } set { lock.withLock { _stats.drawable = newValue } } }

    func attach(_ s: AquariumStage, clock c: Double) {
        lock.withLock { stage = s; if clock < c { clock = c }; lastTime = nil; firstFrameSent = false }
        lastFrameTime = nil
        if governor.tier > 0 { pendingTier = governor.tier }
    }
    private var pendingTier: Int?
    func detach() { lock.withLock { stage = nil; swapRequest = nil; lightUpPending = false }; dimming = nil; lighting = nil }
    /// The low-memory tank change: no stage for a while (the render loop idles), the change-over state kept.
    func dropStage() { lock.withLock { stage = nil } }

    // MARK: Tank change (round 4)
    private var swapRequest: (onDark: () -> Void, onLit: () -> Void)?   // under the lock
    private var lightUpPending = false                                    // under the lock
    private var dimming: (onDark: () -> Void, onLit: () -> Void, signalled: Bool)?   // render thread
    private var lighting: (() -> Void)?                                   // render thread
    private var pendingOnLit: (() -> Void)?                               // under the lock

    private var pendingMood: (AquariumMood, Double)?   // under the lock
    /// Blend the current tank's mood (the day cycle); applied on the render thread.
    func setMood(_ m: AquariumMood, seconds: Double) { lock.withLock { pendingMood = (m, seconds) } }

    /// Dim the current tank's light; `onDark` (render thread) once it is off, `onLit` once the new tank is lit.
    func beginSwap(onDark: @escaping () -> Void, onLit: @escaping () -> Void) {
        lock.withLock { swapRequest = (onDark, onLit) }
    }

    /// The new stage (main thread, in `onDark`): its own clock from the start, its light struck at its first frame.
    func attachSwapped(_ s: AquariumStage) {
        lock.withLock {
            stage = s; clock = s.swapClock; lastTime = nil; lightUpPending = true
        }
        if governor.tier > 0 { pendingTier = governor.tier }
    }

    /// Per frame, before the scene update: the change-over's light, then the mood.
    private func tankLight(_ stage: AquariumStage) {
        let (req, up, onLit): ((onDark: () -> Void, onLit: () -> Void)?, Bool, (() -> Void)?) = lock.withLock {
            let r = swapRequest; swapRequest = nil
            let u = lightUpPending; lightUpPending = false
            let l = u ? pendingOnLit : nil
            if u { pendingOnLit = nil }
            return (r, u, l)
        }
        if let (m, secs) = lock.withLock({ () -> (AquariumMood, Double)? in let p = pendingMood; pendingMood = nil; return p }) {
            stage.mood?.set(m, seconds: secs)
        }
        if let r = req {
            dimming = (r.onDark, r.onLit, false)
            stage.mood?.dim(to: 0, seconds: 0.9)
        }
        if up {
            dimming = nil
            nextPerfLog = clock + 10
            stage.mood?.setLevel(0)
            stage.mood?.lightUp()
            lighting = onLit ?? {}
        }
        stage.mood?.update(time: clock)
        if let d = dimming, !d.signalled, !(stage.mood?.animating ?? false) {
            dimming = (d.onDark, d.onLit, true)
            lock.withLock { pendingOnLit = d.onLit }
            d.onDark()
        }
        if let l = lighting, !(stage.mood?.animating ?? false) {
            lighting = nil
            l()
        }
    }
    func send(_ command: AquariumCommand) { lock.withLock { pending.append(command) } }
    func stats() -> Stats { lock.withLock { _stats } }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let (s, cmds): (AquariumStage?, [AquariumCommand]) = lock.withLock {
            let c = pending; pending.removeAll(); return (stage, c)
        }
        guard let stage = s else { return }
        // Monotonic scene clock: the render loop's time, each step capped at 0.1 s, so a stall (or a long
        // background) never makes the fixed-step simulations race to catch up.
        let dt = lastTime.map { min(0.1, max(0, time - $0)) } ?? 0
        lastTime = time
        clock += dt
        for c in coalesce(cmds, firstFrame: dt == 0) { apply(c, stage) }
        // the caustics and the mirror passes go on SceneKit's own queue, ahead of this frame, without waiting
        if stage.scene.liveCommandQueue == nil {
            stage.scene.liveCommandQueue = renderer.commandQueue
            stage.scene.prepareForView = { [weak renderer] node in _ = renderer?.prepare(node, shouldAbortBlock: nil) }
        }
        if let pt = pendingTier { stage.scene.applyPerformanceTier(min(pt, AquariumFrameGovernor.lastSceneTier)); pendingTier = nil }
        let t0 = DispatchTime.now().uptimeNanoseconds
        tankLight(stage)
        stage.scene.update(time: clock)
        if slowMs > 0 { usleep(useconds_t(slowMs * 1000)) }
        let t1 = DispatchTime.now().uptimeNanoseconds
        updateEnd = t1
        let upd = Double(t1 - t0) / 1e6
        // a hitch is three times the running mean and over 60 ms; logged at most every 5 s (the simulator is
        // slow everywhere and would flood the log)
        if upd > 60, upd > 3 * stats().updateMs, clock - lastHitchLog > 5 {
            lastHitchLog = clock
            AquariumModel.log.info("aquarium hitch: update \(Int(upd)) ms at t=\(String(format: "%.1f", self.clock), privacy: .public)") }
        // the frame governor: the delivered interval (the render loop's own clock, uncapped)
        if let lf = lastFrameTime {
            let old = governor.tier
            if let nt = governor.frame(time: time, interval: time - lf, cpuMs: upd + stats().renderMs) {
                stage.scene.applyPerformanceTier(min(nt, AquariumFrameGovernor.lastSceneTier))
                if old >= AquariumFrameGovernor.firstViewTier || nt >= AquariumFrameGovernor.firstViewTier { onRenderScale?(nt) }
                tierChangedAt = clock
                let line = "aquarium governor: tier \(old) -> \(nt) (\(AquariumFrameGovernor.tierNames[nt])) at \(String(format: "%.1f", governor.fps)) fps, t=\(String(format: "%.0f", clock)) s"
                AquariumModel.log.info("\(line, privacy: .public)")
                print(line)
            }
        }
        lastFrameTime = time
        if clock >= nextPerfLog {
            nextPerfLog = clock + 10
            // the tier is saved for the next launch only once it has held for a minute (one slow song change must
            // not follow the TV into every later launch)
            if governor.pinned == nil, clock - tierChangedAt >= 60, governor.tier != savedTier {
                savedTier = governor.tier
                UserDefaults.standard.set(governor.tier, forKey: Self.savedTierKey)
            }
            let line = "aquarium perf: " + governor.summary(updateMs: stats().updateMs)
            AquariumModel.log.info("\(line, privacy: .public)")
            print(line)
        }
        lock.withLock {
            _stats.tier = governor.tier; _stats.windowFPS = governor.fps; _stats.frameP95 = governor.frameP95
            _stats.pinned = governor.pinned != nil
            _stats.updateMs = _stats.updateMs * 0.9 + upd * 0.1
            _stats.clock = clock
            if windowStart == 0 { windowStart = t0 }
            windowFrames += 1
            windowWorst = max(windowWorst, upd)
            let span = Double(t1 - windowStart) / 1e9
            if span >= 1 {
                _stats.fps = Double(windowFrames) / span
                _stats.frameMs = span * 1000 / Double(windowFrames)
                _stats.worstUpdateMs = windowWorst
                windowStart = t1; windowFrames = 0; windowWorst = 0
            }
        }
    }

    func renderer(_ renderer: SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        // CPU time SceneKit spent between our update and the end of encoding the frame.
        let r = Double(DispatchTime.now().uptimeNanoseconds &- updateEnd) / 1e6
        let first: Bool = lock.withLock {
            _stats.renderMs = _stats.renderMs * 0.9 + r * 0.1
            _stats.frames += 1
            let f = !firstFrameSent && stage != nil
            if f { firstFrameSent = true }
            return f
        }
        if first { onFirstFrame?() }
    }

    /// One frame's worth of commands, reduced: the last pump state and only the LAST sleeve. Commands that
    /// queued up while the scene was still building (the first frame after attach) never drop: the latest
    /// track is placed already resting, as on a first appearance.
    private func coalesce(_ cmds: [AquariumCommand], firstFrame: Bool) -> [AquariumCommand] {
        var pump: AquariumCommand?, sleeve: AquariumCommand?, playback: AquariumCommand?, tap: AquariumCommand?
        for c in cmds {
            switch c {
            case .pump: pump = c
            case .place, .drop: sleeve = c
            case .playback: playback = c
            case .tap: tap = c   // two knocks in one frame are one knock (the scene's habituation would damp the second)
            }
        }
        if firstFrame, case .drop(let song, let img)? = sleeve { sleeve = .place(song, img) }
        if firstFrame { tap = nil }   // queued while the scene was building: too late to be the knock it was
        return [pump, sleeve, playback, tap].compactMap { $0 }
    }

    private func apply(_ c: AquariumCommand, _ stage: AquariumStage) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let what: String
        switch c {
        case .pump(let on):
            stage.airPumpOn = on
            return
        case .playback(let p, let playing, let rate, let serial):
            stage.bottomCrew?.snail?.setPlayback(progress: p, playing: playing, rate: rate, song: serial, at: clock)
            return
        case .tap(let side, let strength):
            let felt = stage.scene.tapGlass(side: side, strength: strength, at: clock)
            AquariumModel.log.info("aquarium tap: \(side.rawValue, privacy: .public) \(strength, privacy: .public) (felt \(felt, privacy: .public)) at t=\(String(format: "%.1f", self.clock), privacy: .public)")
            return
        case .place(let song, let img):
            stage.sleeve.place(AquariumSleeveDrop.Track(cover: img, title: song.title, artist: song.artist))
            what = "place"
        case .drop(let song, let img):
            stage.sleeve.drop(AquariumSleeveDrop.Track(cover: img, title: song.title, artist: song.artist), at: clock + 1.0 / 30)
            what = "drop"
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
        AquariumModel.log.info("aquarium \(what, privacy: .public) applied on the render thread in \(Int(ms)) ms at t=\(String(format: "%.1f", self.clock), privacy: .public)")
    }
}

// MARK: - Tank name card

/// The tank's name and one line about it, top left, in the Now Playing view's type; fades two seconds after
/// the new tank's light is up.
private struct AquariumTankCard: View {
    @ObservedObject var host: AquariumHost
    var body: some View {
        GeometryReader { geo in
            let W = geo.size.width
            if let p = host.card {
                VStack(alignment: .leading, spacing: W * 0.004) {
                    Text(p.name)
                        .font(.system(size: W * 0.0242, weight: .bold))
                    Text(p.blurb)
                        .font(.system(size: W * 0.0147, weight: .regular))
                        .opacity(0.8)
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.7), radius: W * 0.004)
                .padding(.leading, W * 0.05)
                .padding(.top, W * 0.045)
                .opacity(host.cardVisible ? 1 : 0)
                .animation(.easeInOut(duration: host.cardVisible ? 0.35 : 0.9), value: host.cardVisible)
            }
        }
        .allowsHitTesting(false)
    }
}

extension Notification.Name {
    /// The remote's tank swipe: userInfo["step"] = +1 (next) or -1 (previous). Posted by RootView.
    static let aquariumTankStep = Notification.Name("aquariumTankStep")
}

// MARK: - HUD

/// Frame-time HUD for the first run on the real TV: frames per second, ms per frame, the scene update, the
/// rest of SceneKit's CPU work for the frame, the worst update in the last second, the drawable size.
private struct AquariumHUD: View {
    @ObservedObject var host: AquariumHost
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let s = host.director.stats()
            VStack(alignment: .leading, spacing: 4) {
                Text(String(format: "%.1f fps   %.1f ms/frame   p95 %.1f ms (4 s)", s.fps, s.frameMs, s.frameP95))
                Text(String(format: "tier %d %@%@   gpu: not exposed by SceneKit", s.tier, AquariumFrameGovernor.tierNames[s.tier], s.pinned ? " (pinned)" : ""))
                Text(String(format: "update %.1f ms (worst %.0f)   render cpu %.1f ms", s.updateMs, s.worstUpdateMs, s.renderMs))
                Text(String(format: "drawable %.0fx%.0f   MSAA %dx   cap %d fps   t=%.0f s",
                            s.drawable.width, s.drawable.height, host.msaaNow, host.quality.framesPerSecond, s.clock))
                Text(s.report.isEmpty ? "building..." : s.report)
                if !host.lastSwapReport.isEmpty { Text(host.lastSwapReport) }
                Text(String(format: "mem %.0f MB, avail %.0f MB", AquariumMemory.footprintMB(), AquariumMemory.availableMB()))
            }
            .font(.system(size: 22, weight: .medium, design: .monospaced))
            .foregroundStyle(.white)
            .padding(14)
            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            .padding(40)
        }
    }
}

// MARK: - Memory

enum AquariumMemory {
    /// This process's physical footprint (what the OS counts against the app), MB.
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
    /// Memory the app may still allocate before the OS ends it, MB (0 in the simulator).
    static func availableMB() -> Double { Double(os_proc_available_memory()) / 1_048_576 }
}

// Built on a background task, then handed to the main actor and the render thread; never used from two
// threads at once (see AquariumHost.start and AquariumDirector).
extension AquariumStage: @unchecked Sendable {}
