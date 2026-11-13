import SwiftUI
import Combine

// View selection for the TV shell.
enum TVView: Int, CaseIterable {
    case today, photos, music, settings
}

// AppRouter - current view + boot-picker decision. Mirrors the web AppShell
// boot logic, but a weekday school morning shows Today and WINS over Sonos
// (the kitchen lets Sonos override). The boot picker never auto-selects
// settings - that's reachable only by the user navigating to it.
@MainActor
final class AppRouter: ObservableObject {
    @Published var view: TVView = .photos
    // Where to return when leaving Settings via the Menu button.
    var previousView: TVView = .photos
    private var didBoot = false

    // Local day-stamp (e.g. "2026-6-15") of the morning we last surfaced Today.
    // Persisted so a cold relaunch later the same morning still respects a manual
    // dismissal - Today is auto-shown at most once per calendar day.
    private var lastAutoTodayDay: String {
        get { UserDefaults.standard.string(forKey: "router.lastAutoTodayDay") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "router.lastAutoTodayDay") }
    }

    func bootIfNeeded(settings: AppSettings, sonosPlaying: Bool) {
        guard !didBoot else { return }
        didBoot = true
        let now = Date()
        view = Self.pick(settings: settings, sonosPlaying: sonosPlaying, now: now)
        // pick() only returns .today inside the school-morning window, so this
        // latches the morning as delivered and keeps the runtime auto-show below
        // from pulling the user back if they navigate away afterwards.
        if view == .today { lastAutoTodayDay = Self.dayStamp(now) }
    }

    // Runtime morning auto-show, driven by the foreground/wake hook and a minute
    // timer in RootView. The boot picker only runs on a true cold launch, but
    // tvOS usually just resumes a suspended app - so without this the Today
    // morning switch never fires when the TV simply wakes (the bug we hit).
    // Fires at most once per calendar day (the latch), only inside the
    // school-morning window, and never interrupts Settings - so once Today has
    // been shown it leaves a later manual choice alone for the rest of the day.
    func autoShowTodayIfDue(settings: AppSettings, now: Date = Date()) {
        guard didBoot, view != .settings else { return }
        guard Self.inSchoolMorning(settings: settings, now: now) else { return }
        let stamp = Self.dayStamp(now)
        guard lastAutoTodayDay != stamp else { return }
        lastAutoTodayDay = stamp        // this morning is now delivered
        if view != .today { view = .today }
    }

    // True on a school weekday (mirrored no-school flag honored) when the local
    // clock sits in [autoShowAt, morningEndsAt).
    static func inSchoolMorning(settings: AppSettings, now: Date) -> Bool {
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: now) - 1   // 0=Sun
        guard !settings.noSchoolToday,
              settings.school.schoolDays.contains(weekday) else { return false }
        let nowMin = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let start = settings.school.autoShowAt.hour * 60 + settings.school.autoShowAt.minute
        let end = settings.school.morningEndsAt.hour * 60 + settings.school.morningEndsAt.minute
        return nowMin >= start && nowMin < end
    }

    static func dayStamp(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    static func pick(settings: AppSettings, sonosPlaying: Bool, now: Date) -> TVView {
        // A school morning shows Today and WINS over Sonos (the kitchen lets
        // Sonos override; the TV deliberately does not). Never auto-selects
        // Settings - that's reachable only by the user navigating there.
        if inSchoolMorning(settings: settings, now: now) { return .today }
        if sonosPlaying { return .music }
        return .photos
    }

    func cycle(_ delta: Int) {
        let all = TVView.allCases
        let old = view
        // Linear, non-wrapping: clamp at both ends (Today top, Settings bottom).
        let idx = min(all.count - 1, max(0, view.rawValue + delta))
        let next = all[idx]
        if next == .settings { previousView = old }   // remember where to return
        view = next
    }

    func exitSettings() {
        view = (previousView == .settings) ? .photos : previousView
    }
}

// RootView - the shell. Hosts the current view and captures Siri Remote input
// via SwiftUI's command modifiers on a single focusable root. Remote handling
// is mode-aware: in Settings the d-pad drives the settings list and Menu exits
// back to the prior view; in the other views it switches views / drives
// context actions / Sonos.
//
//   non-settings:  up/down switch view; left/right context (photo or track
//                  prev/next); play-pause -> Sonos
//   settings:      up/down move selection; left/right change value;
//                  Menu -> exit to previous view
struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var tvSettings: TVSettings
    @StateObject private var router = AppRouter()
    @StateObject private var sonos = SonosController()
    @StateObject private var photoRemote = PhotoRemoteSignal()
    @StateObject private var mixtapeRemote = MixtapeRemoteSignal()
    // Owned here (not by MusicVideosView) so a long press on the center button
    // can mark the current video wrong from the shell.
    @StateObject private var videoFeed = MusicVideoFeed()
    @StateObject private var settingsNav = SettingsNav()
    @StateObject private var dim = DimModel()
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase
    // Minute tick so the morning auto-show fires even when the TV is already
    // awake and resident before the school-morning window opens.
    private let morningTick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        matted
            .background(Color.black.ignoresSafeArea())
            // Software evening/night dimming above everything the app draws
            // (see Dimmer.swift). Never intercepts the remote.
            .overlay(DimOverlay(model: dim,
                                autoDim: tvSettings.autoDim,
                                manualBrightness: tvSettings.manualBrightness,
                                inSettings: router.view == .settings))
            .focusable(true)
            .focused($focused)
            .onMoveCommand { handleMove($0) }
            .onPlayPauseCommand { handlePlayPause() }
            // The Siri Remote center (select) button. SwiftUI's TapGesture
            // does not receive select presses on this custom focusable root
            // (verified on device), so a UIKit window-level recognizer with
            // allowedPressTypes=[.select] catches it instead. In Settings it
            // toggles the highlighted row, same as play/pause - that's the
            // button thumbs reach for.
            // A long press on the same button is its own recognizer: on Now
            // Playing with Music Videos up it marks the video wrong.
            .background(SelectPressCatcher(onSelect: { handleSelect() },
                                           onLongPress: { handleSelectLongPress() },
                                           swipesEnabled: aquariumShowing,
                                           onSwipe: { handleTankSwipe($0) }))
            // Menu exits Settings back to the prior view. Only attached while in
            // Settings, so elsewhere Menu keeps its default (exit app) behavior.
            .modifier(ExitToSettingsParent(active: router.view == .settings,
                                           action: { router.exitSettings() }))
            .onAppear {
                sonos.start()
                dim.start(location: model.settings.location)
                focused = true
            }
            .task(id: bootKey) {
                router.bootIfNeeded(settings: model.settings, sonosPlaying: sonos.state.playing)
                #if targetEnvironment(simulator)
                // Sim-only: force a view via `defaults write ... debug.view today|photos|music|settings`
                // so the screenshot loop can verify each view without rebuilding.
                if let dv = UserDefaults.standard.string(forKey: "debug.view") {
                    switch dv {
                    case "today": router.view = .today
                    case "photos": router.view = .photos
                    case "music": router.view = .music
                    case "settings": router.view = .settings
                    default: break
                    }
                }
                #endif
            }
            // Resuming a suspended app (the common "TV just woke" path) doesn't
            // re-run boot, so re-check the morning auto-show on every wake.
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    router.autoShowTodayIfDue(settings: model.settings)
                    revertVideosIfIdle()
                }
            }
            // And catch the already-awake case where the window opens with no wake.
            .onReceive(morningTick) { _ in
                router.autoShowTodayIfDue(settings: model.settings)
            }
            // The Music Videos one-hour auto-off, checked on the hub settings
            // poll's 30 s cadence. A task loop rather than another Timer
            // publisher: this struct is rebuilt every second (the clock), which
            // would keep restarting a publisher before it could fire.
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    revertVideosIfIdle()
                }
            }
            // A dashboard nudge ("Show Photos" on the hub's admin page), one-shot,
            // arriving through the 30 s hub settings poll. Same as a remote
            // press: the morning auto-show and everything else carry on.
            .onReceive(NotificationCenter.default.publisher(for: .hubShowView)) { note in
                switch note.userInfo?["view"] as? String {
                case "photos": router.view = .photos
                case "today":  router.view = .today
                case "music":  router.view = .music
                default: break
                }
            }
    }

    // Each view owns its own mat decision. Photos composes its z-order (photo ->
    // album art -> mat -> handwritten metadata) and reads `photosMatEnabled`.
    // Now Playing renders Off/Fit/Framed itself per `musicMatMode`. Today and
    // Settings are never matted (their content sits at the edges).
    @ViewBuilder
    private var matted: some View {
        switch router.view {
        case .photos:
            PhotosView(remote: photoRemote, sonos: sonos)
        case .today:
            TodayView(matted: tvSettings.todayMatEnabled)
        case .settings:
            SettingsView(nav: settingsNav, dim: dim)
        case .music:
            NowPlayingView(controller: sonos, mat: tvSettings.musicMatMode,
                           videoFeed: videoFeed, mixtapeRemote: mixtapeRemote)
        }
    }

    private var bootKey: String {
        "\(model.settings.school.schoolDays.count)-\(sonos.state.loaded)"
    }

    // MARK: - Remote handling

    private func handleMove(_ direction: MoveCommandDirection) {
        if router.view == .settings {
            switch direction {
            case .up:
                // Up from the top row leaves Settings and returns to Music;
                // otherwise move the row selection up.
                if settingsNav.selectedRow == 0 { router.cycle(-1) }
                else { settingsNav.move(-1) }
            case .down:  settingsNav.move(1)   // clamps; never leaves Settings
            case .left:  adjustSetting(-1)
            case .right: adjustSetting(1)
            default: break
            }
            return
        }
        switch direction {
        case .up:    router.cycle(-1)
        case .down:  router.cycle(1)
        case .left:  aquariumShowing ? deferredContext(-1) : contextLeft()
        case .right: aquariumShowing ? deferredContext(1) : contextRight()
        default: break
        }
    }

    // MARK: Aquarium tank swipes (round 4)
    //
    // While the Aquarium is on show, a SWIPE left or right on the remote's touch surface changes the tank;
    // a CLICK on the left or right of the clickpad (or the ring) still skips the track, as everywhere else.
    // The swipe comes from a UISwipeGestureRecognizer on the window (SelectPressCatcher), enabled only while
    // the Aquarium shows. tvOS can also turn a swipe into a move command, so a left/right move here waits a
    // moment and is dropped if a swipe was recognized around it: clicks skip about 0.3 s later than elsewhere,
    // swipes never skip the track.

    private var aquariumShowing: Bool {
        router.view == .music && tvSettings.musicMatMode == .framed && tvSettings.framedBackdrop == .aquarium
    }

    private func handleTankSwipe(_ step: Int) {
        guard aquariumShowing else { return }
        SwipeClock.shared.lastSwipe = Date()
        NotificationCenter.default.post(name: .aquariumTankStep, object: nil, userInfo: ["step": step])
    }

    private func deferredContext(_ dir: Int) {
        let pressed = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if let s = SwipeClock.shared.lastSwipe, abs(s.timeIntervalSince(pressed)) < 0.7 { return }
            if dir < 0 { contextLeft() } else { contextRight() }
        }
    }

    private func handlePlayPause() {
        if router.view == .settings {
            toggleCurrentSettingsRow()
            return
        }
        // Mixtape presses the deck's PLAY key (decoration only; decision 14).
        if router.view == .music { mixtapeRemote.sendPlayPause() }
        sonos.playPause()
    }

    // Center (select) button: toggle in Settings; on Now Playing it cycles
    // the Framed backdrop live (Drift, Smoke, Marble, Mixtape, Music Videos,
    // no Settings trip needed). On Photos it cycles Art Display or toggles the
    // music presence. Deliberately inert on Today (no accidental Sonos
    // transport from a resting thumb).
    private func handleSelect() {
        switch router.view {
        case .settings:
            toggleCurrentSettingsRow()
        case .music:
            // Only meaningful when the backdrop is visible (Framed mat).
            if tvSettings.musicMatMode == .framed {
                tvSettings.stepFramedBackdrop(1, wrap: true)
            }
        case .photos:
            // PhotosView decides: cycles Art Display when an artwork is up
            // with the mat on, otherwise toggles the music presence
            // (album-art corner + track lines) on/off.
            photoRemote.send(.select)
        default:
            break
        }
    }

    // Center button, held: on Now Playing with Music Videos up, deny the video
    // that is playing; the hub re-matches and the screen shows Resolving until
    // it lands. Returns true when it acted, so the release that follows the
    // hold is swallowed instead of also stepping the backdrop.
    private func handleSelectLongPress() -> Bool {
        guard router.view == .music,
              tvSettings.musicMatMode == .framed,
              tvSettings.framedBackdrop == .videos else { return false }
        return videoFeed.reportWrong()
    }

    // The one-hour auto-off for Music Videos (TVSettings.revertVideosIfIdle).
    private func revertVideosIfIdle() {
        tvSettings.revertVideosIfIdle(lastPlayingAt: sonos.lastPlayingAt,
                                      playingNow: sonos.state.playing)
    }

    // Shared by select and play/pause: toggle the highlighted row; no-op on
    // numeric rows.
    private func toggleCurrentSettingsRow() {
        switch settingsNav.current {
        case .albums:
            if let a = settingsNav.cursorAlbum {
                tvSettings.toggleAlbum(a.id, albums: settingsNav.albums)
            }
        case .todayMat:  tvSettings.todayMatEnabled.toggle()
        case .photosMat: tvSettings.photosMatEnabled.toggle()
        case .musicMat:  tvSettings.stepMusicMat(1, wrap: true)
        case .musicBackdrop: tvSettings.stepFramedBackdrop(1, wrap: true)
        case .artDisplay: tvSettings.stepArtDisplay(1, wrap: true)
        case .artFacts:  tvSettings.artFacts.toggle()
        case .autoDim:   tvSettings.autoDim.toggle()
        case .aquariumTank:     stepAquariumTank(1)
        case .aquariumAutoTank: stepAquariumAutoTank(1, wrap: true)
        case .aquariumDayCycle: UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "aquarium.followClock"), forKey: "aquarium.followClock")
        case .aquariumAlgae: AquariumGlassAlgae.stepCeiling(1, wrap: true)   // local only
        case .aquariumHUD:   // local only, never synced (not in TVSettings)
            UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "debug.aquariumHUD"), forKey: "debug.aquariumHUD")
        case .aquariumTapTest:
            // back to Music; the Aquarium knocks once two seconds after it is on show (AquariumHost.knockIfTestPending)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: AquariumHost.testTapKey)
            router.view = .music
        default: break
        }
    }

    private func adjustSetting(_ dir: Int) {
        switch settingsNav.current {
        case .photoDuration: tvSettings.stepDuration(dir)
        case .albums:
            // The albums row is a pill grid: left/right move the highlight,
            // play/pause toggles the highlighted album.
            settingsNav.moveAlbumCursor(dir)
        case .todayMat:      tvSettings.todayMatEnabled = (dir > 0)   // left=Off, right=On
        case .photosMat:     tvSettings.photosMatEnabled = (dir > 0)  // left=Off, right=On
        case .musicMat:      tvSettings.stepMusicMat(dir)             // Off/Fit/Framed
        case .musicBackdrop: tvSettings.stepFramedBackdrop(dir)       // Drift/Smoke/Marble/Mixtape/Music Videos/Aquarium
        case .artDisplay:    tvSettings.stepArtDisplay(dir)               // SB/Fill/Fill+Music
        case .artFacts:      tvSettings.artFacts = (dir > 0)          // left=Off, right=On
        case .autoDim:       tvSettings.autoDim = (dir > 0)           // left=Off, right=On
        case .brightness:
            // Manual level only matters with Auto Dim off; the row reads
            // "Auto" otherwise and stepping is a no-op.
            if !tvSettings.autoDim { tvSettings.stepBrightness(dir) }
        case .aquariumTank:     stepAquariumTank(dir)                        // local only
        case .aquariumAutoTank: stepAquariumAutoTank(dir, wrap: false)       // local only
        case .aquariumDayCycle: UserDefaults.standard.set(dir > 0, forKey: "aquarium.followClock")   // local only
        case .aquariumHUD:   UserDefaults.standard.set(dir > 0, forKey: "debug.aquariumHUD")   // local only
        case .aquariumAlgae: AquariumGlassAlgae.stepCeiling(dir, wrap: false)   // local only
        case .aquariumTapTest:   // local only: Soft, Firm, Hard
            let d = UserDefaults.standard
            d.set(min(2, max(0, (d.object(forKey: AquariumHost.testTapStrengthKey) as? Int ?? 1) + dir)), forKey: AquariumHost.testTapStrengthKey)
        }
    }

    // The Aquarium's tank rows: UserDefaults only (this TV), never TVSettings or the hub.
    private func stepAquariumTank(_ dir: Int) {
        let d = UserDefaults.standard
        let i = AquariumTankPreset.index(of: d.string(forKey: "aquarium.tank")) ?? (dir > 0 ? -1 : 0)
        d.set(AquariumTankPreset.all[AquariumTankPreset.step(i, by: dir)].name, forKey: "aquarium.tank")
    }
    private func stepAquariumAutoTank(_ dir: Int, wrap: Bool) {
        let d = UserDefaults.standard
        let v = d.integer(forKey: "aquarium.autoTank") + dir
        d.set(wrap ? (v + 3) % 3 : min(2, max(0, v)), forKey: "aquarium.autoTank")
    }

    private func contextLeft() {
        switch router.view {
        case .photos: photoRemote.send(.previous)
        case .music:  sonos.previous()
        default:      break
        }
    }
    private func contextRight() {
        switch router.view {
        case .photos: photoRemote.send(.next)
        case .music:  sonos.next()
        default:      break
        }
    }
}

// Conditionally attaches .onExitCommand. When inactive, the view is returned
// unchanged so the Menu button keeps its system default (exit app).
// Catches the Siri Remote center (select) button via a UIKit gesture
// recognizer on the window. Press events route through the focus system, and
// a window-level recognizer is an ancestor of whatever is focused, so it
// fires no matter how SwiftUI has arranged focus. (SwiftUI's TapGesture on
// the focusable root never fires for select on device; see RemoteLayer.swift
// for the history of remote-input approaches here.)
/// When the last tank swipe was recognized (main thread only).
final class SwipeClock {
    static let shared = SwipeClock()
    var lastSwipe: Date?
}

private struct SelectPressCatcher: UIViewRepresentable {
    let onSelect: () -> Void
    /// Returns true when the hold did something; the release is then ignored.
    let onLongPress: () -> Bool
    /// Round 4: left/right swipes on the touch surface (the Aquarium's tank change), only while enabled.
    var swipesEnabled = false
    var onSwipe: ((Int) -> Void)? = nil

    func makeUIView(context: Context) -> CatcherView {
        let v = CatcherView()
        v.onSelect = onSelect
        v.onLongPress = onLongPress
        v.onSwipe = onSwipe
        v.swipesEnabled = swipesEnabled
        return v
    }
    func updateUIView(_ v: CatcherView, context: Context) {
        v.onSelect = onSelect
        v.onLongPress = onLongPress
        v.onSwipe = onSwipe
        v.swipesEnabled = swipesEnabled
    }

    final class CatcherView: UIView {
        var onSelect: (() -> Void)?
        var onLongPress: (() -> Bool)?
        private var tap: UITapGestureRecognizer?
        private var hold: UILongPressGestureRecognizer?
        // Set when a hold was acted on, so the release's tap is skipped. The tap
        // recognizer fires on release however long the button was down, so
        // without this a long press would also step the backdrop.
        private var swallowNextTap = false
        var onSwipe: ((Int) -> Void)?
        private var swipes: [UISwipeGestureRecognizer] = []
        private var lastSelect = Date.distantPast
        var swipesEnabled = false { didSet { swipes.forEach { $0.isEnabled = swipesEnabled } } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, tap == nil else { return }
            let tap = UITapGestureRecognizer(target: self, action: #selector(fire))
            tap.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
            window.addGestureRecognizer(tap)
            self.tap = tap
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
            hold.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
            hold.minimumPressDuration = 0.8
            window.addGestureRecognizer(hold)
            self.hold = hold
            // Swipes are touches on the touch surface (both remote generations; the second's clickpad centre is
            // touch sensitive), never presses: a click on the pad's edge or the ring is an arrow press and does
            // not trigger these. The system recognizer's distance and speed thresholds ignore a resting thumb.
            for dir in [UISwipeGestureRecognizer.Direction.left, .right] {
                let sw = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
                sw.direction = dir
                sw.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
                sw.isEnabled = swipesEnabled
                window.addGestureRecognizer(sw)
                swipes.append(sw)
            }
        }

        @objc private func fire() {
            if swallowNextTap { swallowNextTap = false; return }
            // a click at the end of a swipe (thumb pressing as it lands) is not a backdrop change
            if swipesEnabled, let s = SwipeClock.shared.lastSwipe, Date().timeIntervalSince(s) < 0.4 { return }
            lastSelect = Date()
            onSelect?()
        }

        @objc private func swiped(_ g: UISwipeGestureRecognizer) {
            guard swipesEnabled, g.state == .ended else { return }
            // a centre click that slid a little is a click, not a swipe
            if Date().timeIntervalSince(lastSelect) < 0.4 { return }
            onSwipe?(g.direction == .left ? -1 : 1)
        }

        @objc private func held(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began:
                swallowNextTap = onLongPress?() ?? false
            case .ended, .cancelled, .failed:
                // The release's tap may land just after this; clear the flag
                // once it has had its chance, so a stray flag never eats a
                // later, real press.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    self?.swallowNextTap = false
                }
            default:
                break
            }
        }
    }
}

private struct ExitToSettingsParent: ViewModifier {
    let active: Bool
    let action: () -> Void
    func body(content: Content) -> some View {
        if active { content.onExitCommand(perform: action) }
        else { content }
    }
}

// Lightweight channel so the shell's remote can drive the photo slideshow.
// Each press bumps `seq` so repeated same-direction presses are distinct events
// (PhotosView observes `seq`, not the action enum — observing the enum would
// drop a second identical press because SwiftUI's onChange only fires on change).
final class PhotoRemoteSignal: ObservableObject {
    enum Action: Equatable { case next, previous, select }
    @Published private(set) var seq: Int = 0
    private(set) var action: Action = .next
    func send(_ a: Action) { action = a; seq += 1 }
}
