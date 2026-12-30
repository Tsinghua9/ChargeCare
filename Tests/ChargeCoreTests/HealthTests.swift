import Foundation
import Testing

@testable import ChargeCore
@testable import NativePower

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func profile(_ values: [String: Any], count: Int = 1, extra: [[String: Any]] = []) throws -> Data {
    let battery: [String: Any] = ["_name": "spbattery_information", "sppower_battery_health_info": values]
    return try JSONSerialization.data(withJSONObject: [
        "SPPowerDataType": Array(repeating: battery, count: count) + extra
    ])
}

private let good = BatteryHealth(
    condition: .value(.normal, .system), maximum: .value(96, .system),
    cycles: .value(125, .system), capturedAt: now)

private func screen(
    percent: Int = 80, charged: Bool = false, ac: Bool = true, charging: Bool = false,
    heat: Battery.Heat = .normal, policy: Bool = true, enforcement: Enforcement = .limit(80)
) -> Screen {
    let battery = Battery(percent: percent, connected: ac, charging: charging, full: charged, heat: heat)
    let p = Policy(limit: 80, mode: 1, options: Policy.daily + [100], hasWriter: true)
    return Screen(
        reading: Reading(battery: battery, policy: policy ? p : nil, enforcement: enforcement),
        state: Journal())
}

@Test("苹果芯片系统信息。健康、最大容量与当前电量和上限相互独立")
func fullReport() throws {
    let data = try profile([
        "sppower_battery_health": "Good",
        "sppower_battery_health_maximum_capacity": "96%", "sppower_battery_cycle_count": 125,
    ])
    let health = HealthReader.parse(data, cycleCount: 125, now: now)
    #expect(health == good)
    #expect(health.maximumLabel == "96%" && health.cycleLabel == "125 次")
    let live = screen()
    #expect(live.careTip(for: health).title.contains("80%"))
    #expect(live.reading.temperature.degrees == nil)
}

@Test("较旧 Intel 模拟报告可缺失最大容量，绝不把原始容量比当系统最大容量")
func legacyMachine() throws {
    let data = try profile([
        "sppower_battery_health": "Replace Soon", "sppower_battery_cycle_count": "701",
        "sppower_battery_full_charge_capacity": 4100, "DesignCapacity": 4900, "Max Capacity": 100,
    ])
    let value = HealthReader.parse(data)
    #expect(value.condition.value == .replaceSoon)
    #expect(value.cycles.value == 701 && value.maximum == .unavailable(.missing))
    let intel = screen(policy: false, enforcement: .unknown)
    #expect(intel.careTip(for: value).caution)
    #expect(intel.reading.dailyBlock != nil && !intel.canControl)
}

@Test("另一机型缺少系统健康字段时按字段回退，不使用设计循环数")
func independentSources() throws {
    let data = try profile(["DesignCycleCount": 1000, "sppower_battery_health_maximum_capacity": "94 %"])
    let health = HealthReader.parse(data, iopsHealth: "Good", cycleCount: 0)
    #expect(health.condition == .value(.normal, .iops))
    #expect(health.cycles == .value(0, .registry))
    #expect(health.maximum == .value(94, .system))
    #expect(HealthReader.parse(data).cycles == .unavailable(.missing))
}

@Test("系统信息超时、无数据与 JSON 损坏分别处理")
func healthFailure() throws {
    let fallback = HealthReader.parse(nil, iopsCondition: "Check Battery", cycleCount: 57)
    #expect(fallback.maximum == .unavailable(.failed))
    #expect(fallback.condition.value == .check && fallback.cycles.value == 57)
    #expect(HealthReader.parse(Data("bad".utf8)).condition == .unavailable(.invalid))
    #expect(try HealthReader.parse(profile([:])).maximumLabel == "不可用")
    let noBattery = Screen(reading: Reading(battery: nil, policy: nil), state: Journal())
    #expect(noBattery.careTip(for: good).title == "供电数据不可用")
    #expect(noBattery.careTip(for: .unavailable(.noBattery)).title == "电池数据不可用")
}

@Test("忽略外接 UPS，多个内置来源无法确认归属")
func noUPS() throws {
    let other: [String: Any] = [
        "_name": "spups", "sppower_battery_health_info": ["sppower_battery_health": "Good"],
    ]
    let external = try profile([:], count: 0, extra: [other])
    #expect(HealthReader.parse(external).condition == .unavailable(.missing))
    let ambiguous = try profile(["sppower_battery_cycle_count": 10], count: 2)
    #expect(HealthReader.parse(ambiguous, cycleCount: 12).cycles == .unavailable(.multiple))
}

@Test("健康与循环数冲突时停止推断")
func conflictingHealth() throws {
    let data = try profile(["sppower_battery_health": "Good", "sppower_battery_cycle_count": 155])
    let result = HealthReader.parse(data, iopsCondition: "Check Battery", cycleCount: 130)
    #expect(result.condition == .unavailable(.conflict))
    #expect(result.cycles == .unavailable(.conflict))
    #expect(screen().careTip(for: result).caution)
}

@Test("不认识的描述和异常计数不能显示正常")
func invalidHealthNumbers() throws {
    for item: Any in [true, -1, 1.25, 65535, "20 times", "1e2", NSNull()] {
        let data = try profile(["sppower_battery_cycle_count": item, "sppower_battery_health": "NewEnum"])
        let result = HealthReader.parse(data, iopsHealth: "Good")
        #expect(result.condition == .unavailable(.unknown))
        #expect(result.cycles == .unavailable(.invalid))
    }
}

@Test("百分比必须带单位且范围有效")
func malformedHealthPercent() throws {
    for item: Any in [true, -1, 92, "0%", "100.1%", "84", "96mAh", "101%", "-2%", "1e2%"] {
        let data = try profile(["sppower_battery_health_maximum_capacity": item])
        #expect(HealthReader.parse(data).maximum == .unavailable(.invalid))
    }
    let data = try profile(["sppower_battery_health_maximum_capacity": " 100％ "])
    #expect(HealthReader.parse(data).maximum.value == 100)
}

@Test("最大容量偏低或循环次数较多本身不触发维修判定")
func noPrognosis() {
    let sample = BatteryHealth(
        condition: .unavailable(.missing), maximum: .value(73, .system),
        cycles: .value(1200, .system))
    #expect(sample.conditionLabel == "不可用")
    #expect(screen().careTip(for: sample) == screen().careTip(for: good))
}

@Test("系统建议维修在养护说明中优先，无系统状态时不杜撰健康结论")
func healthNotDiagnosis() throws {
    for text in ["Service Recommended", "Service Battery", "建议维修"] {
        let value = HealthReader.parse(try profile(["sppower_battery_health": text]))
        #expect(value.condition.value == .service)
        #expect(screen().careTip(for: value).title.contains("建议维修"))
    }
}

@Test("区分供电、温度提醒、整机热压力和正在生效的策略")
func adviceEvidence() {
    let nominal = screen()
    #expect(nominal.careTip(for: good).title.contains("80%"))
    #expect(screen(percent: 89).careTip(for: good).title.contains("高于上限"))
    #expect(screen(percent: 60, charging: true).careTip(for: good).title == "正在充电")
    #expect(screen(ac: false).careTip(for: good).title == "日常养护")
    #expect(screen(enforcement: .unknown).careTip(for: good).title == "已接电，暂未充电")
    #expect(screen(enforcement: .limit(95)).careTip(for: good).caution)
    #expect(screen(heat: .serious).careTip(for: good).title.contains("整机热压力"))
    var heated = screen()
    heated.heatWarning = true
    #expect(heated.careTip(for: good).title.contains("电池温度"))
}

@Test("健康报告只在过期或时间回拨时需要重新读取")
func reportCache() {
    #expect(!good.needsRefresh(at: now.addingTimeInterval(1799)))
    #expect(good.needsRefresh(at: now.addingTimeInterval(1800)))
    #expect(good.needsRefresh(at: now.addingTimeInterval(-1)))
    let partial = HealthReader.parse(nil, now: now)
    #expect(!partial.needsRefresh(at: now.addingTimeInterval(59)))
    #expect(partial.needsRefresh(at: now.addingTimeInterval(60)))
}

@Test("能力列表保留未经过滤的值，允许读取与允许设置分别判断")
func levelBits() {
    let source = [55, 80, 81, 82, 83, 85, 90, 95, 100]
    var low: UInt64 = 0
    var high: UInt64 = 0
    for n in source {
        if n < 64 { low |= 1 << n } else { high |= 1 << (n - 64) }
    }
    #expect(NativePower.reportedLevels(low: low, high: high) == source)
    #expect(Policy.daily.filter(source.contains) == [80, 85, 90, 95])
}

@Test("接线不明时保留可读充电信息，不宣称拔电或到达上限")
func unknownConnection() {
    for charging in [false, true] {
        let battery = Battery(
            percent: 80, connected: true, charging: charging, full: false,
            heat: .normal, onAC: true, connectionVerified: false)
        let s = Screen(reading: Reading(battery: battery, policy: nil, enforcement: .limit(80)), state: Journal())
        #expect(s.powerDescription.contains("接线未知"))
        #expect(s.powerDescription.contains("充电中") == charging)
        #expect(s.careTip(for: good).title == (charging ? "正在充电" : "接线状态未知"))
    }
}
