import AppKit
import ChargeCore
import Foundation
import NativePower
import PanelUI

@main
struct ChargeCareApp {
    @MainActor
    static func main() {
        let mode: Mode
        switch Array(CommandLine.arguments.dropFirst()) {
        case ["--inspect"]:
            inspect()
            return
        case ["--monitor"]: mode = .inspectOnly
        case ["--demo"]: mode = .demo
        case []: mode = .standard
        default:
            print("ChargeCare [--inspect | --monitor | --demo]")
            exit(64)
        }
        let app = NSApplication.shared
        let delegate = MenuApp(mode: mode)
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private static func inspect() {
        let live = NativePower()
        let report = live.read()
        let screen = Screen(reading: report, state: Journal())
        print("只读检查 · \(live.host.model) · \(ProcessInfo.processInfo.operatingSystemVersionString)")
        print(live.host.summary)
        let cli = FileManager.default.isExecutableFile(atPath: "/usr/bin/shortcuts")
        print("系统上限候选 \(live.host.nativeCandidate) · 快捷指令工具存在 \(cli) · 动作及权限未验证")
        print("电池温度 \(report.temperature.label) · \(report.temperature.detail)")
        print("活动手动策略 \(report.enforcement.label)")
        if let headline = screen.chargeHeadline { print("面板状态 · \(headline)") }
        print("供电与充电 · \(screen.powerDescription)")
        print(screen.powerDetail)
        if let b = report.battery {
            let connected = b.connectionVerified ? (b.connected ? "是" : "否") : "未知"
            print("电量 \(b.percent)%  接电 \(connected)  充电 \(b.charging)  充满 \(b.full)  系统热压力 \(b.heat.rawValue)")
        }
        if let p = report.policy {
            print("上限 \(p.limit)%  原始状态 \(p.mode)  可选值 \(p.options)  写方法签名匹配 \(p.hasWriter)")
        }
        let health = HealthReader.read()
        print("健康状态 \(health.conditionLabel) · \(health.condition.detail)")
        print("最大容量 \(health.maximumLabel) · \(health.maximum.detail)")
        print("循环次数 \(health.cycleLabel) · \(health.cycles.detail)")
        let tip = screen.careTip(for: health)
        print("养护参考 · \(tip.title) · \(tip.text)")
        if let block = report.block { print(block) }
        print("未执行写入，未验证写权限。")
    }
}
