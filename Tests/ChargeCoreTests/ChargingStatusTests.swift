import Foundation
import IOKit.ps
import Testing

@testable import ChargeCore
@testable import NativePower

private let loadingHealth = BatteryHealth.unavailable(.loading)

private func batteryRow(charging: Bool) -> [String: Any] {
    var row: [String: Any] = [
        kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSIsPresentKey: true,
        kIOPSCurrentCapacityKey: 80, kIOPSMaxCapacityKey: 100,
        kIOPSPowerSourceStateKey: kIOPSACPowerValue, kIOPSIsChargingKey: charging,
    ]
    row[charging ? kIOPSIsFinishingChargeKey : kIOPSIsChargedKey] = false
    return row
}

private func daily(
    _ limit: Int, status: LimitStatus?, charging: Bool = false, percent: Int = 80,
    attached: Bool? = true, onAC: Bool = true, enforcement: Enforcement? = nil,
    mode: UInt64 = 1
) throws -> Screen {
    var row = batteryRow(charging: charging)
    row[kIOPSCurrentCapacityKey] = percent
    row[kIOPSPowerSourceStateKey] = onAC ? kIOPSACPowerValue : kIOPSBatteryPowerValue
    let b = try #require(NativePower.parseBattery(row, attached: attached, heat: .normal))
    let p = Policy(limit: limit, mode: mode, options: Policy.daily + [100], hasWriter: true)
    return Screen(
        reading: Reading(
            battery: b, policy: p, enforcement: enforcement ?? .limit(limit), systemLimitStatus: status),
        state: Journal())
}

@Test("实机快照。IOPS 开始充电后可能没有 Is Charged，仍能读取电池和接线")
func chargingSnapshot() throws {
    var row = batteryRow(charging: true)
    let b = try #require(NativePower.parseBattery(row, attached: true, heat: .normal))
    #expect(b.charging && !b.full && b.percent == 80)
    #expect(b.connected && b.onAC && b.connectionVerified)
    row[kIOPSIsFinishingChargeKey] = true
    #expect(NativePower.parseBattery(row, attached: true, heat: .normal)?.full == false)
    row[kIOPSIsChargedKey] = "unknown"
    #expect(NativePower.parseBattery(row, attached: true, heat: .normal) == nil)
    for key in [kIOPSIsChargedKey, kIOPSIsChargingKey, kIOPSPowerSourceStateKey, kIOPSCurrentCapacityKey] {
        var incomplete = batteryRow(charging: false)
        incomplete[key] = nil
        #expect(NativePower.parseBattery(incomplete, attached: true, heat: .normal) == nil)
    }
}

@Test("80% 接电改 85% 再恢复。PowerUI 先变化，IOPS 标志随后更新，分析页分别解释")
func delayedChargingFlags() throws {
    let charging = NativePower.limitStatus(13)
    let reached = NativePower.limitStatus(14)
    #expect(charging == .charging && reached == .reached)
    let before = try daily(80, status: reached)
    #expect(before.chargeHeadline == "已充至 80% 上限")
    #expect(before.powerDescription == "已接电 · 外部供电 · 未充电")
    let raised = try daily(85, status: charging)
    #expect(raised.reading.battery == before.reading.battery)
    #expect(raised.chargeHeadline == "正在充电至 85% 上限")
    #expect(raised.powerDescription == "已接电 · 外部供电 · 尚未报告充电")
    #expect(raised.powerDetail.contains("PowerUI") && raised.powerDetail.contains("未报告充电"))
    #expect(raised.careTip(for: loadingHealth).title.contains("85%"))
    #expect(raised.careTip(for: loadingHealth).text.contains("尚未报告充电"))
    let flowing = try daily(85, status: charging, charging: true)
    #expect(flowing.chargeHeadline == raised.chargeHeadline)
    #expect(flowing.powerDescription == "已接电 · 外部供电 · 充电中")
    #expect(flowing.powerDetail.contains("充电中"))
    #expect(flowing.careTip(for: loadingHealth).title == "正在充电")
    let restored = try daily(80, status: reached, charging: true)
    #expect(restored.chargeHeadline == before.chargeHeadline)
    #expect(restored.powerDescription == "已接电 · 外部供电 · 仍报告充电中")
    #expect(restored.reading.battery == flowing.reading.battery)
    #expect(restored.careTip(for: loadingHealth).text.contains("仍显示充电中"))
    #expect(before.careTip(for: loadingHealth).title.contains("80%"))
}

@Test("缺少系统界面状态时，低于上限不推断充电，也不覆盖实际充电标志")
func statusFallback() throws {
    for code in [0, 1, 12, 15, UInt64.max] {
        #expect(NativePower.limitStatus(code) == nil)
    }
    let idle = try daily(85, status: nil)
    #expect(idle.chargeHeadline == nil)
    #expect(idle.powerDescription == "已接电 · 外部供电 · 未充电")
    #expect(idle.careTip(for: loadingHealth).title == "已接电，暂未充电")
    #expect(!idle.powerDetail.contains("PowerUI"))
    let active = try daily(85, status: nil, charging: true)
    #expect(active.powerDescription == "已接电 · 外部供电 · 充电中")
    let reached = try daily(80, status: nil)
    #expect(reached.chargeHeadline == "已达 80% 上限")
    #expect(reached.powerDescription == idle.powerDescription)
    let stillCharging = try daily(80, status: nil, charging: true)
    #expect(stillCharging.chargeHeadline == nil && stillCharging.powerDescription == active.powerDescription)
    #expect(try daily(80, status: .reached, percent: 81).careTip(for: loadingHealth).title == "当前电量高于上限")
}

@Test("不把未确认、矛盾或临时设定当作系统正在充电至日常上限")
func unconfirmedLimit() throws {
    for enforcement in [Enforcement.limit(80), .conflict, .absent, .unknown] {
        let s = try daily(85, status: .charging, enforcement: enforcement)
        #expect(s.chargeHeadline == nil && !s.powerDetail.contains("PowerUI"))
        #expect(s.reading.dailyBlock != nil && s.topUpBlock != nil)
    }
    var pending = try daily(85, status: .charging)
    pending.pendingDaily = 90
    var trip = try daily(85, status: .charging)
    trip.state.trip = Trip(original: 85, started: Date())
    for s in try [
        pending, trip, daily(85, status: .charging, mode: 9), daily(100, status: .charging, mode: 3),
        daily(85, status: .charging, attached: nil), daily(85, status: .charging, onAC: false),
        daily(85, status: .charging, attached: false, onAC: false), daily(85, status: .reached),
        daily(85, status: .charging, percent: 87),
    ] {
        #expect(s.chargeHeadline == nil)
        #expect(!s.powerDetail.contains("PowerUI"))
    }
}

@Test("相同上限与电量下分别显示接线、供电与充电，不把接线当成外部供电")
func powerSourceEvidence() throws {
    let plugged = try daily(80, status: .reached, onAC: false)
    let unplugged = try daily(80, status: .reached, attached: false, onAC: false)
    #expect(plugged.powerDescription == "已接电 · 电池供电 · 未充电")
    #expect(unplugged.powerDescription == "未接电 · 电池供电 · 未充电")
    #expect(plugged.chargeHeadline == nil && unplugged.chargeHeadline == nil)
    #expect(plugged.topUpBlock != nil && unplugged.topUpBlock != nil)
    for attached in [false, nil] as [Bool?] {
        let unknown = try daily(80, status: .reached, attached: attached)
        #expect(unknown.powerDescription == "接线未知 · 外部供电 · 未充电")
        #expect(unknown.chargeHeadline == nil && unknown.topUpBlock != nil)
    }
    let battery = try daily(80, status: .reached, attached: nil, onAC: false)
    #expect(battery.powerDescription == "接线未知 · 电池供电 · 未充电")
}

@Test("供电数据缺失或互相矛盾时保留可读来源，不推断电池正在充电")
func uncertainPower() throws {
    let missing = Screen(reading: Reading(battery: nil, policy: nil, enforcement: .limit(80)), state: Journal())
    #expect(missing.chargeHeadline == nil && missing.powerDescription == "供电与充电状态未知")
    let conflict = try daily(85, status: .charging, charging: true, onAC: false)
    #expect(conflict.chargeHeadline == nil)
    #expect(conflict.powerDescription == "已接电 · 电池供电 · 充电待确认")
    #expect(conflict.powerDetail.contains("充电中"))
    #expect(conflict.careTip(for: loadingHealth).caution)
}

@Test("已充满和当前是否在充电分开展示")
func fullAndIdle() {
    let b = Battery(percent: 100, connected: true, charging: false, full: true, heat: .normal)
    let s = Screen(reading: Reading(battery: b, policy: nil), state: Journal())
    #expect(s.chargeHeadline == "已充满")
    #expect(s.powerDescription == "已接电 · 外部供电 · 未充电")
}

@Test("系统界面状态不改变控制权限、充满判定和后台温度采样")
func displayOnly() throws {
    for charging in [false, true] {
        let raw = try daily(85, status: nil, charging: charging)
        let ui = try daily(85, status: .charging, charging: charging)
        #expect(ui.reading.battery == raw.reading.battery)
        #expect(ui.reading.dailyBlock == raw.reading.dailyBlock)
        #expect(ui.topUpBlock == raw.topUpBlock)
        #expect(ui.passiveSampleInterval == raw.passiveSampleInterval)
    }
}
