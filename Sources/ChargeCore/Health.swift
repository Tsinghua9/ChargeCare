import Foundation

/// This snapshot never becomes part of the control journal or the charging policy.
package enum HealthSource: String, Sendable {
    case system = "系统信息 · 电源"
    case iops = "IOPowerSources"
    case registry = "IORegistry · CycleCount"
    case demo = "模拟样例"
}

package enum HealthIssue: String, Sendable {
    case loading = "正在读取系统信息"
    case noBattery = "无法识别内置电池"
    case missing = "此设备或系统未提供"
    case invalid = "字段格式或数值异常"
    case unknown = "系统返回了未知状态"
    case conflict = "来源不一致，请核对系统信息"
    case multiple = "多个电池来源，无法确认归属"
    case failed = "系统信息读取失败或超时"
}

package enum HealthMetric<Value: Equatable & Sendable>: Sendable, Equatable {
    case value(Value, HealthSource)
    case unavailable(HealthIssue)

    package var value: Value? {
        if case .value(let result, _) = self { return result }
        return nil
    }

    package var detail: String {
        switch self {
        case .value(_, let source): source.rawValue
        case .unavailable(let reason): reason.rawValue
        }
    }

    package func label(_ format: (Value) -> String) -> String {
        switch self {
        case .value(let v, _): format(v)
        case .unavailable(.loading): "读取中"
        case .unavailable: "不可用"
        }
    }
}

package enum HealthCondition: String, Sendable {
    case normal = "正常"
    case service = "建议维修"
    case replaceSoon = "尽快更换"
    case replaceNow = "现在更换"
    case check = "建议检查"
    case fair = "一般"
    case poor = "较差"
}

package struct BatteryHealth: Sendable, Equatable {
    package let condition: HealthMetric<HealthCondition>
    package let maximum: HealthMetric<Int>
    package let cycles: HealthMetric<Int>
    package let capturedAt: Date?

    package init(
        condition: HealthMetric<HealthCondition>, maximum: HealthMetric<Int>,
        cycles: HealthMetric<Int>, capturedAt: Date? = nil
    ) {
        self.condition = condition
        self.maximum = maximum
        self.cycles = cycles
        self.capturedAt = capturedAt
    }

    package static func unavailable(_ reason: HealthIssue) -> Self {
        Self(condition: .unavailable(reason), maximum: .unavailable(reason), cycles: .unavailable(reason))
    }

    package var conditionLabel: String { condition.label { $0.rawValue } }
    package var maximumLabel: String { maximum.label { "\($0)%" } }
    package var cycleLabel: String { cycles.label { "\($0) 次" } }
    package var complete: Bool { condition.value != nil && maximum.value != nil && cycles.value != nil }

    /// Age is checked on opening or using the panel. No timer or disk cache.
    package func needsRefresh(at now: Date) -> Bool {
        guard let capturedAt else { return true }
        let age = now.timeIntervalSince(capturedAt)
        return age < 0 || age >= (complete ? 1800 : 60)
    }
}

package struct CareTip: Equatable, Sendable {
    package let title: String
    package let text: String
    package let caution: Bool
    init(_ title: String, _ text: String, caution: Bool = false) {
        self.title = title
        self.text = text
        self.caution = caution
    }
}

extension Screen {
    package var powerDescription: String {
        guard let b = reading.battery else { return "电量不可用" }
        if !b.connectionVerified {
            if b.charging { return "充电中 · 接线未知" }
            if b.full && b.percent == 100 { return "已充满 · 接线未知" }
            return b.onAC ? "外部供电 · 接线未知" : "电池供电 · 接线未知"
        }
        if !b.connected { return "已拔电 · 电池供电" }
        if !b.onAC { return "已接电 · 电池供电" }
        if b.charging { return "已接电 · 充电中" }
        if b.full && b.percent == 100 { return "已接电 · 已充满" }
        return "已接电 · 未充电"
    }

    /// Explain only the current observations. No lifetime score or limit changes.
    package func careTip(for report: BatteryHealth) -> CareTip {
        guard let b = reading.battery else {
            if report.condition.value != nil || report.maximum.value != nil || report.cycles.value != nil {
                return CareTip("供电数据不可用", "仍可查看系统提供的健康信息。供电状态不完整，无法判断充电情况。")
            }
            return CareTip("电池数据不可用", "请在「系统信息 → 电源」中确认内置电池是否可见。")
        }
        if let condition = report.condition.value, condition != .normal {
            return CareTip("系统报告「\(condition.rawValue)」", "请在系统电池设置中核对。若续航影响使用，可联系 Apple 支持。", caution: true)
        }
        if report.condition == .unavailable(.conflict) || report.cycles == .unavailable(.conflict) {
            return CareTip("读数需要核对", "不同来源的读数不一致。可刷新后与「系统信息 → 电源」对照。", caution: true)
        }
        if heatWarning {
            return CareTip("电池温度偏高", "将 Mac 放在通风良好的平面上，适当减少高负载任务。", caution: true)
        }
        if b.heat == .serious || b.heat == .critical {
            return CareTip("整机热压力较高", "保持机身通风。电池温度请单独查看下方传感器读数。", caution: true)
        }
        if reading.enforcement == .conflict || state.trip?.conflict == true {
            return CareTip("充电策略有冲突", "请先核对系统上限及其他充电控制器，避免同时调整。", caution: true)
        }
        if let trip = state.trip {
            if trip.stage == .ending || warning != nil || trip.interrupted == true || !authorized {
                return CareTip("请核对本次任务", "原上限 \(trip.original)%。回到主页查看恢复进度，恢复设定后电量仍可高于上限。")
            }
            return CareTip("本次目标 100%", "已记录日常上限 \(trip.original)%。可随时取消，拔电后会尝试恢复设置。")
        }
        if let limit = reading.policy?.limit, case .limit(let active) = reading.enforcement, limit != active {
            return CareTip("设定与策略暂不一致", "等系统更新后再核对。若仍不同，请检查电池设置。", caution: true)
        }
        if b.connectionVerified, b.connected, b.onAC, !b.charging,
            case .limit(let limit) = reading.enforcement, (1..<100).contains(limit)
        {
            if b.percent == limit {
                return CareTip("电量已到 \(limit)% 上限", "接电未充电与当前上限相符。日常可沿用此设置，需要续航时再充满。")
            }
            if b.percent > limit {
                return CareTip("当前电量高于上限", "调低上限后电量不会立即下降。系统也可能偶尔充满以保持估计准确。")
            }
        }
        if !b.connectionVerified && !b.charging {
            return CareTip("接线状态未知", "系统未能确认电源线是否连接。请查看电池菜单，不能据此判断是否拔电。")
        }
        if b.connected && !b.charging && !b.full {
            return CareTip("已接电，暂未充电", "系统可能暂缓充电。请查看电池菜单和电源适配器，仅凭当前读数无法确定原因。")
        }
        if b.charging {
            return CareTip("正在充电", "保持通风。经常长时间接电，可以在系统设置中了解优化电池充电。")
        }
        return CareTip("日常养护", "按需补电即可。累计用掉相当于一整块电池的电量，才算一次循环。")
    }
}
