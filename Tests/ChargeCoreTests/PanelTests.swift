import Foundation
import SwiftUI
import Testing

@testable import ChargeCore
@testable import NativePower
@testable import PanelUI

private func snapshot(options: [Int] = Policy.daily + [100], active: Enforcement = .limit(80)) -> Screen {
    let p = Policy(limit: 80, mode: 1, options: options, hasWriter: true)
    let b = Battery(percent: 80, connected: true, charging: false, full: false, heat: .normal)
    var screen = Screen(
        reading: Reading(battery: b, policy: p, enforcement: active), state: Journal(enabled: true))
    screen.authorized = true
    return screen
}

@Test("即使携带已授权的模拟状态，隔离只读也不能点击任何日常档位")
func isolatedPresets() {
    let s = snapshot()
    #expect(Policy.daily == [80, 85, 90, 95])
    #expect(Policy.daily.filter { s.dailyButton($0, mode: .inspectOnly, busy: false).enabled }.isEmpty)
    #expect(s.dailyButton(80, mode: .inspectOnly, busy: false) == .selected)
    #expect(s.dailyButton(85, mode: .inspectOnly, busy: false) == .readOnly)
}

@Test("白名单之外、设备未返回的档位及 100% 不进入日常请求")
func onlyAdvertisedPresets() {
    let s = snapshot(options: [80, 81, 82, 85, 95, 100])
    let available = (0...100).filter { s.dailyButton($0, mode: .demo, busy: false).enabled }
    #expect(available == [85, 95])
    #expect(s.dailyButton(90, mode: .demo, busy: false) == .unsupported)
    #expect(s.dailyButton(100, mode: .demo, busy: false) == .unsupported)
}

@Test("日常档位需要模型支持及授权。任务、冲突和核对期间不可点")
func availabilityGuards() {
    var s = snapshot()
    s.authorized = false
    #expect(s.dailyButton(90, mode: .standard, busy: false) == .consent)
    s.authorized = true
    #expect(s.dailyButton(90, mode: .standard, busy: false) == .request)
    #expect(s.dailyButton(90, mode: .standard, busy: true) == .busy)
    s.pendingDaily = 95
    #expect(s.dailyButton(90, mode: .standard, busy: false) == .busy)
    s.pendingDaily = nil
    s.state.trip = Trip(original: 95, started: Date())
    #expect(s.dailyLimit == 95 && s.dailyButton(95, mode: .demo, busy: false) == .selected)
    #expect(s.dailyButton(85, mode: .demo, busy: false) == .busy)
    for active in [Enforcement.limit(85), .unknown, .absent, .conflict] {
        #expect(!snapshot(active: active).dailyButton(90, mode: .standard, busy: false).enabled)
    }
    let unsupported = Screen(reading: Reading(battery: nil, policy: nil), state: Journal())
    #expect(!unsupported.dailyButton(80, mode: .standard, busy: false).enabled)
    #expect(unsupported.dailyLimit == nil)
}

@Test("演示面板在 80% 电量切换日常上限，单次充满和拔电时清除日常进度")
func demoDailyStatus() {
    let port = Demo()
    let app = Controller(port: port, store: port)
    let reached = app.handle(.launch)
    #expect(reached.chargeHeadline == "已充至 80% 上限")
    #expect(reached.powerDescription == "已接电 · 外部供电 · 未充电")
    let raised = app.handle(.setLimit(85))
    #expect(raised.chargeHeadline == "正在充电至 85% 上限")
    #expect(raised.powerDescription == "已接电 · 外部供电 · 充电中")
    let restored = app.handle(.setLimit(80))
    #expect(restored.chargeHeadline == reached.chargeHeadline)
    #expect(restored.powerDescription == reached.powerDescription)
    let once = app.handle(.topUp)
    #expect(once.state.trip != nil && once.reading.systemLimitStatus == nil)
    port.simulate(percent: 80, plugged: false)
    let unplugged = app.handle(.disconnected)
    #expect(unplugged.reading.systemLimitStatus == nil && unplugged.chargeHeadline == nil)
    #expect(unplugged.powerDescription == "未接电 · 电池供电 · 未充电")
}

@Test("四个原上限在模拟充满、拔电和重连后保持一致")
func presetRoundTrip() {
    for level in Policy.daily {
        let port = Demo()
        let app = Controller(port: port, store: port)
        var start = app.handle(.launch)
        if level != 80 {
            #expect(start.dailyButton(level, mode: .demo, busy: false) == .request)
            start = app.handle(.setLimit(level))
        }
        #expect(start.dailyLimit == level)
        #expect(app.handle(.topUp).state.trip?.original == level)
        port.simulate(percent: 100, plugged: true)
        let full = app.handle(.refresh)
        #expect(full.state.trip?.stage == .active && full.dailyLimit == level)
        port.simulate(percent: 100, plugged: false)
        let unplugged = app.handle(.disconnected)
        #expect(unplugged.reading.policy?.limit == level && unplugged.reading.battery?.percent == 100)
        port.simulate(percent: 61, plugged: true)
        let plugged = app.handle(.refresh)
        #expect(plugged.state.trip == nil && plugged.reading.enforcement == .limit(level))
    }
}

@Test("悬停、按下和移出分别反馈，禁用状态不高亮")
func pointerFeedback() {
    #expect(ButtonFeedback(enabled: true, inside: true, pressed: false) == .hovered)
    #expect(ButtonFeedback(enabled: true, inside: true, pressed: true) == .pressed)
    #expect(ButtonFeedback(enabled: true, inside: false, pressed: false) == .idle)
    for pressed in [true, false] {
        #expect(ButtonFeedback(enabled: false, inside: true, pressed: pressed) == .idle)
    }
}

@MainActor
@Test("浅色与深色下，高亮层与按下状态有不同像素且不改变行尺寸")
func renderedFeedback() throws {
    for scheme in [ColorScheme.light, .dark] {
        for filled in [false, true] {
            func pixels(_ phase: ButtonFeedback) throws -> Data {
                let sample = ButtonOverlay(feedback: phase, radius: 9, filled: filled)
                    .frame(width: 300, height: 32)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: sample)
                renderer.scale = 1
                let image = try #require(renderer.cgImage)
                #expect(image.width == 300 && image.height == 32)
                return try #require(image.dataProvider?.data) as Data
            }
            let normal = try pixels(.idle)
            let hover = try pixels(.hovered)
            let pressed = try pixels(.pressed)
            #expect(normal != hover)
            #expect(hover != pressed)
        }
    }
}

@Test("设备说明区分架构、系统、机型、构建与固件，未匹配组合只监测")
func compatibilityHelp() {
    func mac(
        _ model: String = "Mac15,6", _ build: String = "26C91", _ arm: Bool = true,
        _ major: Int = 27, _ minor: Int = 3, _ patch: Int = 1
    ) -> MacProfile {
        MacProfile(
            model: model, build: build, arm: arm,
            chip: arm ? "Apple M3 Pro" : "Intel", firmware: "20457.61.4",
            os: .init(majorVersion: major, minorVersion: minor, patchVersion: patch))
    }
    #expect(mac().summary.contains("写入与恢复待验证"))
    #expect(mac().summary.contains("macOS 27.3.1 (26C91)"))
    for host in [
        mac("Mac15,7"), mac("Mac15,6", "26C92"), mac("Mac15,6", "26C91", true, 27, 3, 2),
        mac("Mac14,2", "other", true, 26, 4, 0),
    ] {
        #expect(!host.recognized && host.nativeCandidate)
        #expect(host.summary.contains("未适配控制"))
    }
    for host in [
        mac("MacBookPro16,1", "other", false, 14, 0, 0),
        mac("Mac14,2", "other", true, 26, 3, 0), mac("Mac15,6", "26C91", false),
    ] {
        #expect(!host.nativeCandidate && !host.recognized)
        #expect(host.summary.contains("基础监测"))
    }
}
