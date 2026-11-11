import Foundation

// CPU cost of the cast, per section, for look development and the Apple TV budget (the whole cast should
// stay under about 3 ms per scene update on the device). Off unless `enabled` (the render tool turns it on
// with AQ_STATS=1 or --react-check); when off every call is one branch.

public enum FishProfiler {
    public enum Section: Int, CaseIterable { case tetraBrain, tetraMotor, tetraApply, angelBrain, angelMotor, angelApply, pufferBrain, pufferMotor, pufferApply, cast }
    public static var enabled = false
    static var ns = [UInt64](repeating: 0, count: Section.allCases.count)
    public private(set) static var updates = 0

    @inline(__always) static func now() -> UInt64 { enabled ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) : 0 }
    @inline(__always) static func add(_ s: Section, since t0: UInt64) {
        if enabled { ns[s.rawValue] &+= clock_gettime_nsec_np(CLOCK_UPTIME_RAW) &- t0 }
    }
    /// Count one scene update (call once per frame, after the fish updated).
    public static func frame() { if enabled { updates += 1 } }
    public static func reset() { ns = [UInt64](repeating: 0, count: Section.allCases.count); updates = 0 }

    /// Average ms per scene update, per section, and the total.
    public static func report() -> String {
        let n = Double(max(1, updates))
        var parts: [String] = []
        var total = 0.0
        for s in Section.allCases where ns[s.rawValue] > 0 {
            let ms = Double(ns[s.rawValue]) / 1e6 / n
            if s != .cast { total += ms }
            parts.append(String(format: "%@ %.3f", "\(s)", ms))
        }
        return String(format: "fish cost per update (avg of %d): total %.3f ms | ", updates, total) + parts.joined(separator: ", ")
    }
}
