import Foundation

package enum BatteryTemperature: Sendable, Equatable {
    package enum Source: String, Sendable {
        case iops = "IOPowerSources · 内置电池"
        case pack = "AppleSmartBatteryPack · 电池包参考值"
        case corroborated = "电池包 · 公开读数一致"
        case demo = "模拟电池包"
    }
    case measured(celsius: Double, source: Source, sample: Date)
    case unavailable(String)

    package var degrees: Double? {
        if case .measured(let celsius, _, _) = self { return celsius }
        return nil
    }
    package var label: String {
        degrees.map { String(format: "%.1f°C", $0) } ?? "不可用"
    }
    package var detail: String {
        switch self {
        case .measured(_, let source, _): return source.rawValue
        case .unavailable(let reason): return reason
        }
    }
}

/// A notification heuristic, not a hardware safety boundary. No setter or
/// system notification permission. Require distinct samples and real time.
package struct HeatWatch: Sendable {
    package static let high = 42.0
    package static let clear = 37.0
    private var since: Date?
    private var last: Date?
    private var latched = false

    package init() {}

    package mutating func observe(_ reading: BatteryTemperature, enabled: Bool, now: Date) -> Bool {
        guard enabled else {
            self = HeatWatch()
            return false
        }
        guard case .measured(let c, _, let stamp) = reading,
            c.isFinite, (-5...180).contains(now.timeIntervalSince(stamp))
        else {
            since = nil
            return false  // Missing data is neither a new alarm nor an all-clear.
        }
        if let last, stamp < last || stamp.timeIntervalSince(last) > 240 { since = nil }
        last = stamp
        if c < Self.clear { latched = false }
        guard c >= Self.high else {
            since = nil
            return latched
        }
        if let since {
            if stamp.timeIntervalSince(since) >= 30 { latched = true }
        } else {
            since = stamp
        }
        return latched
    }
}
