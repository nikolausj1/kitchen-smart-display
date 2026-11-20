import Foundation
import SceneKit
import simd

// AquariumFrameGovernor - keeps the live tank at its frame rate on a device whose speed is not known in advance
// (the Apple TV's A15 was assumed 3 to 4 times slower than the M1 Pro the budget was measured on).
//
// It watches the delivered frame interval over a rolling 4 s window. When the tank cannot hold its target it
// steps quality down ONE tier, then waits; it steps back up only after a long, steady stretch with clear headroom,
// and backs off (doubling) whenever a step up has to be undone, so it never oscillates.
//
//   down: the 4 s window under `downFPS` (27 at a 30 fps cap) and at least 4 s since the last change
//   up:   at least 120 s since the last change, no slow window for 60 s, the CPU's frame work (update + SceneKit's
//         encode) under 45 percent of the frame budget, and not inside the back-off after a failed step up
//         (10 minutes, doubling each time)
//
// The tiers, cheapest visual loss first (measured on the M1 Pro, `.appleTV` preset, 1080p, layout A; the update
// is the tight budget there, the GPU had room):
//   0  the preset
//   1  mirrors refresh every 3rd frame instead of every 2nd        update -1.0 ms mean (the side glass and the
//                                                                 surface reflections move a little steppier)
//      + no ambient occlusion, no depth of field (overnight render pass: tier 0 only)          GPU, both passes
//   2  + half the light-shaft sheets (the rest twice as bright), shadow maps and taps at half   GPU
//   3  + mirrors every 4th frame, shrimp and corydoras out of the mirror passes                update
//   4  + fewer fish: the population lets the schools' in-view numbers drift down to half     update + GPU
//      (`AquariumScene.populationBudget`; they swim off through the doors at the back, no pop)
//   5  + MSAA one step down (4x to 2x; 2x to none with FXAA)                                  GPU, about -1.4 ms Mac
//   6  + no MSAA, FXAA + dither                                                               GPU, about -0.8 ms Mac
//   7  + 900p drawable (from 1080p)                                                           GPU
//   8  + 720p drawable                                                                        GPU
//   Device-2 (2026-11-20): on the Apple TV 4K (4th gen) the drawable never shrinks; tier 7 freezes the mirror
//   passes and hides the shafts and motes, tier 8 drops the key's shadows (on the A15 both come with the drawables).
// Round 4: anti-aliasing goes before resolution (the owner's complaint was jagged edges; a softer picture from a
// smaller drawable is the last resort). Tiers 0 to 3 are applied by `AquariumScene.applyPerformanceTier` on the
// render thread between two updates; 4 to 7 are the view (the app's AquariumHost changes `antialiasingMode`, the
// post pass and `contentScaleFactor` on the main thread; SceneKit rebuilds its targets once, a single slow frame).
public final class AquariumFrameGovernor {
    public static let maxTier = 8
    public static let tierNames = ["preset", "mirrors 1/3, AO, DoF", "shafts, shadows", "mirrors 1/4, crew", "fewer fish", "MSAA down", "FXAA only", "frozen mirrors, no shafts (A15: 900p)", "no shadows (A15: 720p)"]
    /// Tiers up to this one are the scene's (`applyPerformanceTier`); above it the view's.
    /// Device-2: on the Apple TV 4K (4th generation) every tier is also a scene tier (7 and 8 cut scene work there
    /// instead of the drawable, which never drops below 1080p on that box).
    public static var lastSceneTier: Int { AQDevice.isNewerAppleTV ? maxTier : 4 }
    /// Drawable as a fraction of 3840 pixels across for a tier (nil: the preset's own).
    public static func renderScale(tier: Int) -> Float? {
        // device-3: the new box starts at 900p (its preset); 720p only at the last tier
        if AQDevice.isNewerAppleTV { return tier >= 8 ? 1.0 / 3 : nil }
        return tier >= 8 ? 1.0 / 3 : (tier >= 7 ? 1600.0 / 3840 : nil)
    }
    /// The view's anti-aliasing for a tier: MSAA samples and whether the FXAA pass runs (the dither pass is the
    /// preset's own and stays).
    public static func antialiasing(tier: Int, preset: Int, presetFXAA: Bool) -> (msaa: Int, fxaa: Bool) {
        if tier >= 6 || (tier == 5 && preset <= 2) { return (1, true) }
        if tier == 5 { return (2, presetFXAA) }
        return (preset, presetFXAA && preset <= 1)
    }
    /// The first tier the view has to act on (anti-aliasing or drawable).
    public static let firstViewTier = 5

    public let targetFPS: Double
    public var downFPS: Double
    public var window: Double = 4
    public var downHold: Double = 4
    public var upHold: Double = 120
    public var upSteady: Double = 60
    public var upCPUShare: Double = 0.45
    /// Ignore the first seconds after the tank comes on screen (pipelines, the first sleeve).
    public var warmUp: Double = 8
    /// A tier pinned for testing (`debug.aquariumTier`): the governor reports but never changes it.
    public let pinned: Int?

    public private(set) var tier: Int
    public private(set) var fps: Double = 0
    public private(set) var frameP95: Double = 0
    public private(set) var cpuMs: Double = 0

    private var samples: [(t: Double, dt: Double, cpu: Double)] = []
    private var head = 0
    private var start: Double?
    private var lastChange = -1e9
    private var lastSlow = -1e9
    private var lastUp = -1e9
    private var upBlockedUntil = -1e9
    private var upBackoff: Double = 600

    /// `startTier` (round 4 integration): the last stable tier from an earlier launch (the app keeps it in
    /// UserDefaults), so the TV does not step down again at every launch. The first probe back up waits the full
    /// `upHold` from the start, as after any change.
    public init(targetFPS: Double = 30, pinned: Int? = nil, startTier: Int = 0) {
        // device package: stdout line-buffered, so the director's 10 s `aquarium perf:` line reaches
        // `devicectl device process launch --console` (block-buffered it arrived only at exit, i.e. never)
        _ = Self.lineBufferOnce
        self.targetFPS = targetFPS
        downFPS = targetFPS * 0.9
        self.pinned = pinned.map { min(Self.maxTier, max(0, $0)) }
        // device-2: on the Apple TV 4K (4th generation) the governor never goes below the 1080p drawable (tier 6,
        // FXAA only); 720p is not an acceptable steady state there. `-debug.aqFloor n` overrides it.
        let fl = UserDefaults.standard.object(forKey: "debug.aqFloor") != nil ? UserDefaults.standard.integer(forKey: "debug.aqFloor") : nil
        floorTier = min(Self.maxTier, max(0, fl ?? Self.maxTier))
        tier = self.pinned ?? min(floorTier, max(0, startTier))
        startedLow = self.pinned == nil && tier > 0
    }
    private var startedLow = false
    /// The lowest tier the governor may step down to (device-2).
    public let floorTier: Int
    private static let lineBufferOnce: Void = { setvbuf(stdout, nil, _IOLBF, 0) }()

    /// Saved tiers are only meaningful for the preset and frame rate they were measured with. Bump this when either
    /// changes: the app drops a saved tier from an older schema at launch (device package, 2026-11-20: 2 = the 60 fps
    /// preset; the living room TV had held tier 8, 720p, from the 30 fps era).
    public static let savedTierSchema = 2

    /// One delivered frame: `time` the render loop's clock (s), `interval` since the previous frame (s), `cpuMs`
    /// the CPU's work for it (update + encode). Returns the new tier when it changed.
    public func frame(time: Double, interval: Double, cpuMs cpu: Double) -> Int? {
        if start == nil { start = time; if startedLow { lastChange = time } }
        // a pause (backgrounded, a stall longer than half a second) starts the window again
        if interval > 0.5 || interval <= 0 { samples.removeAll(keepingCapacity: true); head = 0; return nil }
        samples.append((time, interval, cpu))
        while head < samples.count && samples[head].t < time - window { head += 1 }
        if head > 256 { samples.removeFirst(head); head = 0 }
        let w = samples[head...]
        guard let first = w.first, time - first.t >= window * 0.95, w.count > 4 else { return nil }
        let span = w.reduce(0) { $0 + $1.dt }
        fps = Double(w.count) / max(span, 1e-6)
        let sorted = w.map { $0.dt }.sorted()
        frameP95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))] * 1000
        cpuMs = w.reduce(0) { $0 + $1.cpu } / Double(w.count)
        if fps < targetFPS - 0.7 { lastSlow = time }
        guard pinned == nil, time - (start ?? time) >= warmUp else { return nil }
        if fps < downFPS && tier < floorTier && time - lastChange >= downHold {
            // undoing a step up: back off before trying again (10 min, then 20, 40 ...)
            if time - lastUp < 60 { upBlockedUntil = time + upBackoff; upBackoff *= 2 }
            // far over budget (under 22 fps, frames over about 45 ms): two tiers at once
            tier = min(floorTier, tier + (fps < 22 ? 2 : 1)); lastChange = time
            samples.removeAll(keepingCapacity: true); head = 0   // judge the new tier on its own frames
            return tier
        }
        if tier > 0 && time - lastChange >= upHold && time - lastSlow >= upSteady && time >= upBlockedUntil
            && cpuMs < upCPUShare * 1000 / targetFPS {
            tier -= 1; lastChange = time; lastUp = time
            samples.removeAll(keepingCapacity: true); head = 0
            return tier
        }
        return nil
    }

    /// The log line: fps, frame p95, CPU work, tier.
    public func summary(updateMs: Double) -> String {
        let s = String(format: "fps %.1f, frame p95 %.1f ms, update %.1f ms, cpu %.1f ms, tier %d (%@)%@", fps, frameP95, updateMs, cpuMs,
               tier, Self.tierNames[tier], pinned != nil ? ", pinned" : "")
        Self.appendPerfFile(s)
        return s
    }

    /// Device package: the perf line also goes to `Library/Caches/aquarium-perf.log` (epoch seconds first), which
    /// `aqdevice.sh` copies back with devicectl. Restarted past 256 KB.
    static func appendPerfFile(_ s: String) {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("aquarium-perf.log")
        let data = Data(String(format: "%.0f aquarium perf: %@\n", Date().timeIntervalSince1970, s).utf8)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
        if let size, size < 256 * 1024, let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}

extension AquariumScene {
    /// Apply a governor tier (0...3 in the scene; 4 to 7 are the view's anti-aliasing and drawable and change
    /// nothing here beyond tier 3). Call on the render thread, between updates. Reversible: tier 0 restores the preset.
    public func applyPerformanceTier(_ tier: Int) {
        let base = baseQuality
        let mirrorEvery = tier >= 3 ? max(base.mirrorRefreshInterval, 4) : (tier >= 1 ? max(base.mirrorRefreshInterval, 3) : base.mirrorRefreshInterval)
        for (i, m) in sideMirrors.enumerated() { m.refreshInterval = mirrorEvery; m.refreshPhase = AquariumScene.sidePhase(index: i, interval: mirrorEvery) }
        surfaceMirror?.refreshInterval = mirrorEvery
        water.thinShafts(tier >= 2)
        sand.applyPerformanceTier(tier)   // round 6: the gravel's stone layer (mirrors from tier 1, shadows from tier 2)
        treasureChest?.applyPerformanceTier(tier)   // overnight: the chest's bubble counts and refraction, top tier only
        plantBed?.reef?.applyTier(tier)   // overnight (reef): the dense tentacle and spine layers from tier 2 up
        let s = CGFloat(base.shadowMapSize) / (tier >= 2 ? 2 : 1)
        if lighting.key.shadowMapSize.width != s {
            lighting.key.shadowMapSize = CGSize(width: s, height: s)
            lighting.keyClean.shadowMapSize = CGSize(width: s / 2, height: s / 2)
            lighting.key.shadowSampleCount = max(4, base.shadowSamples / (tier >= 2 ? 2 : 1))
            lighting.keyClean.shadowSampleCount = max(4, lighting.key.shadowSampleCount * 2 / 3)
        }
        // device-2 (measured on the Apple TV 4K, 4th gen): tier 7 freezes the mirror passes (the last reflection stays),
        // hides the light shafts and the motes; tier 8 drops the key light's shadows. On the new box these replace the
        // smaller drawables; on the A15 they come with them.
        if tier >= 7 {
            for m in sideMirrors { m.refreshInterval = 1_000_000 }
            surfaceMirror?.refreshInterval = 1_000_000
        }
        for n in water.node.childNodes where (n.name ?? "").hasPrefix("water.shaft") && tier >= 7 { n.isHidden = true }
        water.node.childNode(withName: "water.particles", recursively: false)?.isHidden = tier >= 7
        let shadowsOn = tier < 8 && base.shadowMapSize > 0
        if lighting.key.castsShadow != shadowsOn { lighting.key.castsShadow = shadowsOn; lighting.keyClean.castsShadow = shadowsOn }
        // overnight render pass: ambient occlusion and depth of field are the top tier's only
        if let cam = cameraNode.camera {
            let ao = CGFloat(base.ambientOcclusion && tier < 1 ? base.aoIntensity : 0)
            if cam.screenSpaceAmbientOcclusionIntensity != ao { cam.screenSpaceAmbientOcclusionIntensity = ao }
            let dof = base.depthOfField && tier < 1
            if cam.wantsDepthOfField != dof { cam.wantsDepthOfField = dof }
        }
        // the small crew out of the mirror passes (they are a few pixels in a side reflection)
        populationBudget = tier >= 4 ? 0.5 : 1
        let crewOut = tier >= 3
        if crewOut != !crewMirrorMasks.isEmpty {
            if crewOut {
                for top in waterRoot.childNodes where top.name == "shrimp" || top.name == "corydoras" {
                    top.enumerateHierarchy { n, _ in
                        crewMirrorMasks.append((n, n.categoryBitMask))
                        n.categoryBitMask &= ~AquariumScene.reflectedCategory
                    }
                }
            } else {
                for (n, m) in crewMirrorMasks { n.categoryBitMask = m }
                crewMirrorMasks.removeAll()
            }
        }
    }
}
