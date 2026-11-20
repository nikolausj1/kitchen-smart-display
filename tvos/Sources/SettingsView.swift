import SwiftUI

// Apple TV settings rows. Single source of truth shared by SettingsView (render)
// and RootView's remote handler (navigation + value changes).
enum SettingsRow: Int, CaseIterable {
    case photoDuration
    case albums
    case todayMat
    case photosMat
    case musicMat
    case musicBackdrop
    case artDisplay
    case artFacts
    case autoDim
    case brightness
    /// Round 4: the Aquarium's tank (left/right step through the presets) and the automatic change (Off, every
    /// 5 songs, every hour). Local to this TV: UserDefaults `aquarium.tank` / `aquarium.autoTank`, NOT TVSettings.
    case aquariumTank
    case aquariumAutoTank
    /// Round 4b: the tank light follows the real clock (`aquarium.followClock`, local only).
    case aquariumDayCycle
    /// The Aquarium's frame-time HUD. Local to this TV only: stored straight in UserDefaults under
    /// `debug.aquariumHUD`, NOT in TVSettings, so the hub sync never sees it.
    case aquariumHUD
    /// Round 4 (extras): how dirty the Aquarium's glass may get (the algae ceiling; it grows toward it over days and
    /// a cleaning day resets it). Local only: UserDefaults `aquarium.algaeMax` (Clean 0, Light 0.35, Lived-in 0.7,
    /// Grubby 1). Applies from the next tank build.
    case aquariumAlgae
    /// Overnight build: how the old album leaves when the next song starts (Alternate, Pull, Net). Local only:
    /// UserDefaults `aquarium.sleeveExit` (`AquariumSleeveExit`).
    case aquariumExit
    /// Round 4: "Tap the Glass", try the knock without the vibration sensor: the center button leaves Settings and
    /// knocks once when the tank is back; left/right pick how hard (`aquarium.testTapStrength`, local only).
    case aquariumTapTest
}

// Selection state for the settings list, owned by the shell so its remote
// handler can move the selection. Mirrors the PhotoRemoteSignal pattern.
//
// The albums row is a 2D exception: it renders the manifest albums as a
// wrapped grid of pills, so left/right moves `albumCursor` across the pills
// (instead of changing a value) and play/pause toggles the highlighted album.
// `albums` is fed from AppModel (by SettingsView on appear/refresh) so render
// and remote handling always agree on pill order.
final class SettingsNav: ObservableObject {
    @Published var selectedRow: Int = 0
    @Published var albumCursor: Int = 0
    @Published var albums: [PhotoAlbum] = []

    func move(_ delta: Int) {
        let n = SettingsRow.allCases.count
        selectedRow = min(n - 1, max(0, selectedRow + delta))
    }

    var current: SettingsRow { SettingsRow(rawValue: selectedRow) ?? .photoDuration }

    func moveAlbumCursor(_ delta: Int) {
        guard !albums.isEmpty else { return }
        albumCursor = min(albums.count - 1, max(0, albumCursor + delta))
    }

    var cursorAlbum: PhotoAlbum? {
        guard !albums.isEmpty else { return nil }
        return albums[min(albumCursor, albums.count - 1)]
    }
}

// SettingsView - TV-local settings, driven by the Siri Remote via the shell
// (NOT the native focus engine), to stay consistent with the app's custom
// remote model. The shell moves `nav.selectedRow` (up/down) and changes the
// highlighted value (left/right); this view just renders TVSettings + the
// current selection. Dark aesthetic matching the other views.
struct SettingsView: View {
    /// Local only (see SettingsRow.aquariumHUD).
    @AppStorage("debug.aquariumHUD") private var aquariumHUD = false
    @AppStorage("aquarium.algaeMax") private var aquariumAlgae = 0.7
    @AppStorage("aquarium.tank") private var aquariumTank = ""
    @AppStorage("aquarium.autoTank") private var aquariumAutoTank = 0
    @AppStorage("aquarium.followClock") private var aquariumFollowClock = false
    @AppStorage("aquarium.testTapStrength") private var aquariumTapStrength = 1
    @AppStorage("aquarium.sleeveExit") private var aquariumExit = "alternate"
    @EnvironmentObject var tvSettings: TVSettings
    @EnvironmentObject var model: AppModel
    @ObservedObject var nav: SettingsNav
    // For the live auto-brightness readout on the Brightness row. Observed so the
    // percentage tracks the dim curve (dim.now ticks ~every 30s).
    @ObservedObject var dim: DimModel

    var body: some View {
        GeometryReader { geo in
            let W = geo.size.width
            let H = geo.size.height
            // Scrollable: the row list has outgrown one screen (album pill
            // grid + 7 rows). The remote moves nav.selectedRow; scrollTo
            // keeps the highlighted row in view.
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: H * 0.018) {
                        Text("Apple TV Settings")
                            .font(.system(size: W * 0.030, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.bottom, H * 0.008)

                        row(.photoDuration, label: "Photo duration", W: W,
                            value: tvSettings.photoDurationLabel)

                        albumsBlock(W: W)

                        row(.todayMat, label: "Today Mat", W: W,
                            value: tvSettings.todayMatEnabled ? "On" : "Off")

                        row(.photosMat, label: "Photos Mat", W: W,
                            value: tvSettings.photosMatEnabled ? "On" : "Off")

                        row(.musicMat, label: "Music Mat", W: W,
                            value: tvSettings.musicMatLabel)

                        row(.musicBackdrop, label: "Music Backdrop", W: W,
                            value: tvSettings.framedBackdropLabel)

                        row(.artDisplay, label: "Art Display", W: W,
                            value: tvSettings.artDisplayLabel)

                        row(.artFacts, label: "Art Facts", W: W,
                            value: tvSettings.artFacts ? "On" : "Off")

                        row(.autoDim, label: "Auto Dim", W: W,
                            value: tvSettings.autoDim ? "On" : "Off")

                        row(.brightness, label: "Brightness", W: W,
                            value: brightnessValue)

                        row(.aquariumTank, label: "Aquarium Tank", W: W,
                            value: AquariumTankPreset.index(of: aquariumTank).map { AquariumTankPreset.all[$0].name } ?? "Changes Daily")

                        row(.aquariumAutoTank, label: "Change Tank", W: W,
                            value: ["Off", "Every 5 Songs", "Every Hour"][min(2, max(0, aquariumAutoTank))])

                        row(.aquariumDayCycle, label: "Tank Light", W: W,
                            value: aquariumFollowClock ? "Follows the Clock" : "Tank's Own")

                        row(.aquariumHUD, label: "Aquarium Stats", W: W,
                            value: aquariumHUD ? "On" : "Off")

                        row(.aquariumAlgae, label: "Glass Algae", W: W,
                            value: AquariumGlassAlgae.levelNames[AquariumGlassAlgae.levelIndex(aquariumAlgae)])

                        row(.aquariumExit, label: "Album Exit", W: W,
                            value: AquariumSleeveExit.names[AquariumSleeveExit.index(aquariumExit)])

                        row(.aquariumTapTest, label: "Tap the Glass", W: W,
                            value: AquariumHost.testTapStrengths[min(2, max(0, aquariumTapStrength))].name)

                        Text(hint)
                            .font(.system(size: W * 0.016, weight: .regular))
                            .foregroundStyle(.white.opacity(0.45))
                            .padding(.top, H * 0.02)
                    }
                    .padding(.horizontal, W * 0.06)
                    .padding(.vertical, H * 0.05)
                }
                .onChange(of: nav.selectedRow) { _, rowIndex in
                    withAnimation { proxy.scrollTo(rowIndex, anchor: .center) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.black)
        }
        .ignoresSafeArea()
        // Keep the nav's album list (and therefore pill order) in sync with
        // the manifest index the remote handler navigates over.
        .onAppear { nav.albums = model.photoAlbums }
        .onChange(of: model.photoAlbums) { _, albums in nav.albums = albums }
    }

    // Brightness row value: a fixed percentage when Auto Dim is off, or
    // "Auto (NN%)" showing the live auto-curve level when it is on. The
    // percentage is the raw curve value (what the panel is actually dimmed to),
    // not the Settings-readability floor the overlay applies while this view is up.
    private var brightnessValue: String {
        guard tvSettings.autoDim else { return tvSettings.brightnessLabel }
        let b = dim.brightness(at: dim.now, autoDim: true,
                               manual: tvSettings.manualBrightness)
        return "Auto (\(Int((b * 100).rounded()))%)"
    }

    private var hint: String {
        switch nav.current {
        case .albums:
            return "Left/right to highlight an album, press the center button to toggle. Press Menu to exit."
        case .aquariumTapTest:
            return "Press the center button to knock on the Aquarium's glass. Left/right: how hard. Press Menu to exit."
        case .brightness where tvSettings.autoDim:
            return "Turn Auto Dim off to set a fixed brightness. Press Menu to exit."
        default:
            return "Use left/right to change. Press Menu to exit."
        }
    }

    // The albums row: header (label + summary) with the album pills wrapped
    // in a grid beneath - compact regardless of how many albums exist.
    @ViewBuilder
    private func albumsBlock(W: CGFloat) -> some View {
        let selected = nav.current == .albums
        VStack(alignment: .leading, spacing: W * 0.012) {
            HStack {
                Text("Photo albums")
                    .font(.system(size: W * 0.026, weight: selected ? .bold : .regular))
                Spacer()
                Text(albumsSummary)
                    .font(.system(size: W * 0.020, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: W * 0.165), spacing: W * 0.010)],
                      alignment: .leading, spacing: W * 0.010) {
                ForEach(Array(nav.albums.enumerated()), id: \.element.id) { i, a in
                    pill(a, highlighted: selected && i == nav.albumCursor, W: W)
                }
            }
        }
        .foregroundStyle(selected ? .white : .white.opacity(0.6))
        .padding(.vertical, W * 0.014)
        .padding(.horizontal, W * 0.024)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? Color.white.opacity(0.10) : .clear)
        )
        .id(SettingsRow.albums.rawValue)   // scroll target for ScrollViewReader
    }

    private func pill(_ a: PhotoAlbum, highlighted: Bool, W: CGFloat) -> some View {
        let on = tvSettings.isAlbumOn(a.id)
        return HStack(spacing: W * 0.006) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                .font(.system(size: W * 0.016, weight: .semibold))
            Text(a.name)
                .font(.system(size: W * 0.018, weight: .semibold))
                .lineLimit(1)
            Text("\(a.count)")
                .font(.system(size: W * 0.015, weight: .regular))
                .opacity(0.6)
        }
        .padding(.vertical, W * 0.008)
        .padding(.horizontal, W * 0.014)
        .foregroundStyle(on ? .white : .white.opacity(0.45))
        .background(
            Capsule().fill(on ? Color.white.opacity(0.16) : Color.white.opacity(0.05))
        )
        .overlay(
            Capsule().strokeBorder(highlighted ? Color.white : .clear, lineWidth: 3)
        )
    }

    private var albumsSummary: String {
        guard tvSettings.selectedAlbumIds != nil else { return "All albums" }
        let on = nav.albums.filter { tvSettings.isAlbumOn($0.id) }.count
        return "\(on) of \(nav.albums.count)"
    }

    @ViewBuilder
    private func row(_ r: SettingsRow, label: String, W: CGFloat, value: String) -> some View {
        let selected = nav.current == r
        HStack {
            Text(label)
                .font(.system(size: W * 0.026, weight: selected ? .bold : .regular))
            Spacer()
            HStack(spacing: W * 0.012) {
                if selected { chevron("chevron.left", W: W) }
                Text(value)
                    .font(.system(size: W * 0.026, weight: .semibold))
                    .monospacedDigit()
                    .frame(minWidth: W * 0.08)
                if selected { chevron("chevron.right", W: W) }
            }
        }
        .foregroundStyle(selected ? .white : .white.opacity(0.6))
        .padding(.vertical, W * 0.014)
        .padding(.horizontal, W * 0.024)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? Color.white.opacity(0.10) : .clear)
        )
        .id(r.rawValue)   // scroll target for ScrollViewReader
    }

    private func chevron(_ name: String, W: CGFloat) -> some View {
        Image(systemName: name)
            .font(.system(size: W * 0.022, weight: .semibold))
            .foregroundStyle(.white.opacity(0.8))
    }
}
