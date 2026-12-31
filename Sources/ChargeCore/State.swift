import Foundation

package struct Battery: Sendable, Equatable {
    package let percent: Int
    package let connected: Bool
    package let onAC: Bool
    package let charging: Bool
    package let full: Bool
    package let heat: Heat
    package let connectionVerified: Bool

    package enum Heat: String, Sendable {
        case normal = "正常"
        case fair = "略高"
        case serious = "较高"
        case critical = "严重"
        case unknown = "未知"

        package var permitsTopUp: Bool { self == .normal || self == .fair }
    }

    package init(
        percent: Int, connected: Bool, charging: Bool, full: Bool, heat: Heat, onAC: Bool? = nil,
        connectionVerified: Bool = true
    ) {
        self.percent = percent
        self.connected = connected
        self.onAC = onAC ?? connected
        self.charging = charging
        self.full = full
        self.heat = heat
        self.connectionVerified = connectionVerified
    }
}

package struct Policy: Sendable, Equatable {
    package static let daily = [80, 85, 90, 95]
    package let limit: Int
    package let mode: UInt64
    package let options: [Int]
    package let hasWriter: Bool

    package init(limit: Int, mode: UInt64, options: [Int], hasWriter: Bool) {
        self.limit = limit
        self.mode = mode
        self.options = options
        self.hasWriter = hasWriter
    }

    // Only use these exact pairs as evidence. Unknown enum values are not booleans.
    package var isDaily: Bool { mode == 1 && Self.daily.contains(limit) && options.contains(limit) }
    package var isOverride: Bool { mode == 3 && limit == 100 && options.contains(100) }
    package var usable: Bool { hasWriter && (isDaily || isOverride) }
}

package enum Enforcement: Sendable, Equatable {
    case limit(Int)
    case absent, unknown, conflict

    package var label: String {
        switch self {
        case .limit(let level): "\(level)%"
        case .absent: "未检测到"
        case .unknown: "未知"
        case .conflict: "策略冲突"
        }
    }
}

/// macOS's presentation of a manual limit, independent of the IOPS charging flag.
package enum LimitStatus: Sendable, Equatable {
    case charging, reached
}

package struct Reading: Sendable, Equatable {
    package let battery: Battery?
    package let policy: Policy?
    package let enforcement: Enforcement
    package let systemLimitStatus: LimitStatus?
    package let problem: String?
    package var temperature: BatteryTemperature
    package var capabilities: String?

    package init(
        battery: Battery?, policy: Policy?, enforcement: Enforcement = .unknown, problem: String? = nil,
        temperature: BatteryTemperature = .unavailable("无可验证的电池温度"), capabilities: String? = nil,
        systemLimitStatus: LimitStatus? = nil
    ) {
        self.battery = battery
        self.policy = policy
        self.enforcement = enforcement
        self.systemLimitStatus = systemLimitStatus
        self.problem = problem
        self.temperature = temperature
        self.capabilities = capabilities
    }

    package var block: String? {
        if let problem { return problem }
        guard battery != nil else { return "无法读取内置电池" }
        guard let policy, policy.usable else { return "当前系统状态不支持控制" }
        if enforcement == .conflict { return "充电策略冲突，请检查其他控制器" }
        return nil
    }

    package var dailyBlock: String? {
        if let block { return block }
        guard let b = battery, b.connectionVerified else { return "无法确认电源连接，请检查电缆" }
        guard let policy, policy.isDaily else { return "系统临时充满中，未接管外部设置" }
        guard enforcement == .limit(policy.limit) || (!b.connected && enforcement == .absent)
        else { return "系统设定与策略不一致，已暂停控制" }
        return nil
    }

    package func topUpBlock(deferIfHot: Bool) -> String? {
        if let reason = topUpBlock { return reason }
        if deferIfHot {
            guard let c = temperature.degrees else { return "已开启偏热暂缓，温度不可用。请稍后再试或关闭此选项" }
            if c >= HeatWatch.high { return "电池偏热，稍后再手动发起" }
        }
        return nil
    }

    package var topUpBlock: String? {
        if let block { return block }
        guard let battery, let policy, policy.isDaily, policy.options.contains(100) else {
            return "请先在系统中确认日常上限"
        }
        guard battery.connectionVerified else { return "无法确认电缆连接" }
        guard battery.connected else { return "接入电源后可单次充满" }
        guard battery.onAC else { return "已接电，正在使用电池供电" }
        guard battery.percent < 100, !battery.full else { return "电池已满" }
        guard battery.heat.permitsTopUp else { return "请等系统热压力恢复后再试" }
        guard enforcement == .limit(policy.limit) else { return "日常上限尚未生效或无法核对" }
        return nil
    }
}

package enum Change: Sendable, Equatable {
    case setLimit(Int)
    case fullOnce
}

package protocol PowerPort: AnyObject {
    var requiredConsent: String? { get }
    func read() -> Reading
    func apply(_ change: Change, expecting: Reading) throws
}

extension PowerPort {
    package var requiredConsent: String? { nil }
}

package struct Trip: Codable, Sendable, Equatable {
    package enum Stage: String, Codable, Sendable { case starting, active, ending }

    package let original: Int
    package let started: Date
    package var stage: Stage = .starting
    package var triedOnBattery = false
    package var triedOnAC = false
    package var sawOverride = false
    // Optional for migration. A 0.1 journal has no positive evidence of acceptance.
    package var accepted: Bool?
    package var interrupted: Bool?
    package var restoreAccepted: Bool?
    package var restoreRequested: Date?
    package var conflict: Bool?

    package init(original: Int, started: Date) {
        self.original = original
        self.started = started
    }
}

package struct Journal: Codable, Sendable, Equatable {
    package var version = 2
    package var enabled: Bool
    package var trip: Trip?
    package var consent: String?
    package var heatAlerts: Bool?
    package var deferHotTopUp: Bool?
    package var showTemperature: Bool?
    package var alertsEnabled: Bool { heatAlerts ?? true }
    package var deferEnabled: Bool { deferHotTopUp ?? false }

    package init(enabled: Bool = false, trip: Trip? = nil) {
        self.enabled = enabled
        self.trip = trip
    }

    func validate() throws {
        guard version == 1 || version == 2 else { throw ChargeError("记录版本不兼容") }
        if let trip {
            guard enabled, Policy.daily.contains(trip.original),
                trip.started.timeIntervalSince1970.isFinite,
                trip.stage == .ending || (!trip.triedOnAC && !trip.triedOnBattery),
                trip.stage != .active || trip.sawOverride
            else { throw ChargeError("记录不完整") }
        }
    }
}

package struct ChargeError: LocalizedError {
    package let errorDescription: String?
    package let notSent: Bool
    package init(_ message: String, notSent: Bool = false) {
        errorDescription = message
        self.notSent = notSent
    }
}

package protocol JournalStore: AnyObject {
    func load() throws -> Journal
    func save(_ journal: Journal) throws
}

package final class DiskJournal: JournalStore {
    private let url: URL

    package init(at url: URL) { self.url = url }

    package func load() throws -> Journal {
        do {
            var state = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: url))
            try state.validate()
            if state.version == 1 {
                // Never let old opt-in bits authorize this backend. Migrate only
                // in memory until a normal, intentional save.
                state.version = 2
                state.consent = nil
                state.enabled = state.trip != nil
                state.trip?.accepted = nil
            }
            return state
        } catch CocoaError.fileReadNoSuchFile {
            return Journal()
        }
    }

    package func save(_ journal: Journal) throws {
        try journal.validate()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(journal).write(to: url, options: .atomic)
    }
}

package enum Event: Equatable, Sendable {
    case launch, refresh, wake, disconnected, allow, lock, topUp, cancel, keepCurrent
    case setLimit(Int)
    case acknowledgeGap
    case alerts(Bool)
    case deferHot(Bool)
    case menuTemperature(Bool)
}

package enum Receipt: String, Sendable {
    case prepared = "已记录，发送结果未知"
    case sent = "请求已发出，系统未确认接受"
    case accepted = "系统已接受，等待读回"
    case setting = "已读回设定，策略待核对"
    case verified = "设定与生效策略一致"
    case rejected = "请求未发送"
}

package struct Screen: Sendable {
    package var reading: Reading
    package var state: Journal
    package var note: String?
    package var warning: String?
    package var pendingDaily: Int?
    package var locked = false
    package var authorized = false
    package var receipt: Receipt?
    package var heatWarning = false
    package var topUpBlock: String? { reading.topUpBlock(deferIfHot: state.deferEnabled) }

    package var externalLimit: Int? {
        guard let trip = state.trip, trip.conflict == true, let p = reading.policy,
            p.isDaily, p.limit != trip.original
        else { return nil }
        return p.limit
    }

    package init(reading: Reading, state: Journal, note: String? = nil, warning: String? = nil) {
        self.reading = reading
        self.state = state
        self.note = note
        self.warning = warning
    }

    // Closed panel, valid power notification source, no pending operation.
    package var passiveSampleInterval: TimeInterval? {
        guard let b = reading.battery else { return nil }
        if state.alertsEnabled && (b.connected || heatWarning) {
            if let c = reading.temperature.degrees, c >= HeatWatch.high { return 45 }
            return b.charging ? 60 : 120
        }
        return state.showTemperature == true ? 120 : nil
    }

    package var canControl: Bool { !locked && reading.block == nil }
}
