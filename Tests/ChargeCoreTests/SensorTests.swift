import Foundation
import Testing

@testable import ChargeCore
@testable import NativePower

private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

@Test("电池包单位依赖已核实的配置，公开摄氏度可以独立读取")
func units() {
    func parse(_ pub: Any?, _ pack: Any?, _ trusted: Bool) -> Double? {
        Sensors.resolve(publicC: pub, pack: pack, stamp: base, trusted: trusted, now: base).degrees
    }
    #expect(parse(nil, 2039, true) == 20.39)
    #expect(parse(nil, 2039, false) == nil)
    #expect(parse(21, nil, false) == 21)
    #expect(parse(20, 2039, false) == 20.39)
    #expect(parse(60, 2039, true) == nil)
    #expect(parse(nil, nil, true) == nil)
    #expect(parse(2990, nil, false) == nil)
    #expect(parse(nil, 21, true) == nil)
    #expect(parse(nil, true, true) == nil)
    #expect(parse(false, nil, true) == nil)
    #expect(parse(nil, Double.nan, true) == nil)
    #expect(parse(nil, Double.infinity, true) == nil)
    #expect(parse(nil, "2039", true) == nil)
    #expect(parse(nil, -2010, true) == nil)
    #expect(parse(nil, 9000, true) == nil)
    #expect(parse(nil, 0, true) == nil)
}

@Test("丢失时间戳、过期或来自未来的私有读数标为不可用")
func expired() {
    for stamp in [nil, base.addingTimeInterval(-181), base.addingTimeInterval(10)] {
        let value = Sensors.resolve(publicC: nil, pack: 2430, stamp: stamp, trusted: true, now: base)
        #expect(value.degrees == nil && value.label == "不可用")
    }
}

@Test("提醒仅在不同时间的持续偏热读数后触发，缺失不构成降温")
func hysteresis() {
    var watch = HeatWatch()
    func inspect(_ c: Double?, _ second: Double, _ enabled: Bool = true) -> Bool {
        let t = base.addingTimeInterval(second)
        let value = c.map { BatteryTemperature.measured(celsius: $0, source: .demo, sample: t) }
        return watch.observe(value ?? .unavailable("missing"), enabled: enabled, now: t)
    }
    #expect(!inspect(35, 0))
    #expect(!inspect(42, 1))
    #expect(!inspect(42, 1))
    #expect(!inspect(43, 12))
    #expect(!inspect(nil, 20))
    #expect(!inspect(43, 40))
    #expect(inspect(42, 70))
    #expect(inspect(37, 120))
    #expect(!inspect(nil, 151))
    #expect(inspect(39, 160))
    #expect(!inspect(36.9, 170))
    #expect(!inspect(42, 200))
    #expect(!inspect(43, 490))
    #expect(inspect(45, 540))
    #expect(!inspect(44, 550, false))
    #expect(!inspect(44, 560))
}

@Test("更换固件、芯片、构建号和系统一律关闭专用后端")
func hostCapabilities() {
    func machine(
        chip: String = "Apple M3 Pro", firmware: String = "20457.61.4",
        major: Int = 27, minor: Int = 3, arm: Bool = true
    ) -> MacProfile {
        MacProfile(
            model: "Mac15,6", build: "26C91", arm: arm, chip: chip, firmware: firmware,
            os: .init(majorVersion: major, minorVersion: minor, patchVersion: 1))
    }
    #expect(machine().recognized)
    #expect(!machine(chip: "Apple M3 Max").recognized)
    #expect(!machine(firmware: "20457.61.5").recognized)
    #expect(!machine(firmware: "?").recognized)
    #expect(!machine(major: 26, minor: 4).recognized)
    #expect(machine(major: 26, minor: 4).nativeCandidate)
    #expect(!machine(major: 26, minor: 3).nativeCandidate)
    #expect(!machine(arm: false).nativeCandidate)
}

@Test("关闭面板的低频采样由接电、充电、显示和提醒选项决定")
func sampling() {
    func screen(_ plugged: Bool, _ charging: Bool) -> Screen {
        Screen(
            reading: Reading(
                battery: Battery(
                    percent: 70, connected: plugged, charging: charging,
                    full: false, heat: .normal), policy: nil), state: Journal())
    }
    #expect(screen(false, false).passiveSampleInterval == nil)
    #expect(screen(true, true).passiveSampleInterval == 60)
    var live = screen(true, false)
    #expect(live.passiveSampleInterval == 120)
    live.reading.temperature = .measured(celsius: 42.5, source: .demo, sample: base)
    #expect(live.passiveSampleInterval == 45)
    live.state.heatAlerts = false
    #expect(live.passiveSampleInterval == nil)
    live.state.showTemperature = true
    #expect(live.passiveSampleInterval == 120)
}
