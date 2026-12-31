import ChargeCore
import SwiftUI

// The window already supplies the glass. A thin tinted inset keeps this row
// distinct without stacking glass filters or changing the foreground opacity.
struct AnalysisGlass: ViewModifier {
    let colors: Palette

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content.background(colors.tint.opacity(0.085), in: shape)
            .overlay(shape.strokeBorder(colors.rim, lineWidth: 0.85).allowsHitTesting(false))
    }
}

struct AnalysisPage: View {
    let screen: Screen
    let health: BatteryHealth
    let colors: Palette
    let simulated: Bool

    private var reading: Reading { screen.reading }
    private var measured: String {
        if simulated { return "模拟数据" }
        if let t = health.capturedAt { return "健康数据 " + t.formatted(date: .omitted, time: .shortened) }
        return ""
    }

    var body: some View {
        let tip = screen.careTip(for: health)
        let accent = tip.caution ? colors.amber : colors.tint
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("电池状态分析").font(.system(size: 16, weight: .semibold))
                Spacer()
                Text(measured).font(.caption).foregroundStyle(colors.muted)
            }
            VStack(alignment: .leading, spacing: 5) {
                Label(tip.title, systemImage: tip.caution ? "exclamationmark.circle.fill" : "leaf.fill")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(accent)
                Text(tip.text).font(.system(size: 12)).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(accent.opacity(0.095), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .combine)
            field(
                "健康状态", value: health.conditionLabel, hint: health.condition.detail,
                highlight: health.condition.value != nil && health.condition.value != .normal)
            field(
                "最大容量", value: health.maximumLabel,
                hint: health.maximum.value == nil ? health.maximum.detail : "\(health.maximum.detail) · 相对新电池")
            field(
                "循环次数", value: health.cycleLabel,
                hint: health.cycles.value == nil ? health.cycles.detail : "\(health.cycles.detail) · 累计用电折算")
            Divider()
            field(
                "电池温度", value: reading.temperature.label, hint: reading.temperature.detail,
                highlight: screen.heatWarning)
            if let headline = screen.chargeHeadline {
                field("充电进度", value: headline)
            }
            field(
                "供电与充电", value: screen.powerDescription,
                hint: simulated
                    ? reading.battery.map { "模拟供电 · 当前电量 \($0.percent)%" } ?? "模拟供电不可用"
                    : screen.powerDetail)
            field(
                "设定 / 生效上限",
                value: (reading.policy.map { "\($0.limit)%" } ?? "未知")
                    + " / " + reading.enforcement.label,
                hint: simulated
                    ? "模拟设定 · 模拟策略" : reading.policy == nil ? "设定未取得 · 生效值来自系统手动策略" : "PowerUI 设定 · 系统手动策略")
            Text("养护提示仅供参考。最大容量与充电上限含义不同，整机热压力另列。")
                .font(.caption).foregroundStyle(colors.muted)
                .lineSpacing(1).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field(_ name: String, value: String, hint: String? = nil, highlight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).fontWeight(.medium)
                Spacer(minLength: 5)
                Text(value).fontWeight(.semibold).monospacedDigit()
                    .foregroundStyle(highlight ? colors.amber : colors.ink)
            }
            if let hint {
                Text(hint).font(.caption).foregroundStyle(colors.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }
}
