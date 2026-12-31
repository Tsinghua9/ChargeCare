import ChargeCore
import SwiftUI

package enum Mode: Sendable { case standard, inspectOnly, demo }
package enum Action: Sendable {
    case event(Event)
    case simulate(Int, Bool)
    case heat(Bool)
    case settings, quit, sample, health, refreshPanel
}

// Select the property wrapper explicitly, including on CLT-only installations
// where the SDK also declares a same-named SwiftUI macro.
typealias PanelState<Value> = SwiftUI.State<Value>
package enum Details { case none, about, consent, abandon, analysis }

struct Palette {
    var dark: Bool
    var tint: Color {
        dark ? Color(red: 0.785, green: 0.91, blue: 0.68) : Color(red: 0.155, green: 0.295, blue: 0.14)
    }
    var surface: Color {
        dark ? Color(red: 0.115, green: 0.125, blue: 0.105) : Color(red: 0.981, green: 0.985, blue: 0.96)
    }
    var ink: Color { dark ? Color(white: 0.96) : Color(red: 0.11, green: 0.14, blue: 0.095) }
    var muted: Color { dark ? Color(white: 0.91) : Color(red: 0.154, green: 0.192, blue: 0.14) }
    var track: Color { ink.opacity(0.075) }
    var amber: Color {
        dark ? Color(red: 1, green: 0.85, blue: 0.61) : Color(red: 0.445, green: 0.19, blue: 0.01)
    }
    var rim: LinearGradient {
        LinearGradient(
            colors: [.white.opacity(dark ? 0.23 : 0.58), .white.opacity(0.05), ink.opacity(0.10)],
            startPoint: .top, endPoint: .bottom)
    }
}

// A light wash behind the labels. MenuPanel supplies the system blur and edges.
struct PanelBackdrop: View {
    let colors: Palette
    let opaque: Bool

    static func needsSolidSurface(reduceTransparency: Bool, increasedContrast: Bool, rendering: PanelRendering)
        -> Bool
    {
        reduceTransparency || increasedContrast || rendering == .solid
    }

    var body: some View {
        if opaque {
            colors.surface
        } else {
            // Bright wallpaper needs extra dimming in dark mode. Keep it behind the labels.
            let wash = colors.dark ? Color.black : colors.surface
            LinearGradient(
                stops: [
                    .init(color: wash.opacity(colors.dark ? 0.285 : 0.12), location: 0),
                    .init(color: wash.opacity(colors.dark ? 0.235 : 0.065), location: 0.47),
                    .init(color: wash.opacity(colors.dark ? 0.27 : 0.09), location: 1),
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

// The offline renderer supplies a synthetic window backdrop.
package enum PanelRendering { case live, solid }

package struct Panel: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @PanelState private var details: Details
    let health: BatteryHealth
    let rendering: PanelRendering
    let screen: Screen
    let mode: Mode
    let busy: Bool
    let act: (Action) -> Void

    package init(
        screen: Screen, mode: Mode, busy: Bool = false, health: BatteryHealth = .unavailable(.loading),
        page: Details = .none, rendering: PanelRendering = .live, act: @escaping (Action) -> Void
    ) {
        self._details = PanelState(wrappedValue: page)
        self.health = health
        self.rendering = rendering
        self.screen = screen
        self.mode = mode
        self.busy = busy
        self.act = act
    }

    private var c: Palette { Palette(dark: scheme == .dark) }
    private var trip: Trip? { screen.state.trip }
    private var reading: Reading { screen.reading }
    private var b: Battery? { reading.battery }
    private var enabled: Bool { screen.authorized && screen.canControl && mode != .inspectOnly }
    private var daily: Int? { screen.dailyLimit }
    private var target: Int? {
        if let changed = screen.externalLimit { return changed }
        if let trip { return trip.stage == .ending ? trip.original : 100 }
        return screen.pendingDaily ?? daily ?? reading.policy?.limit
    }
    private var tone: Color { screen.warning != nil || reading.block != nil ? c.amber : c.tint }

    private func percent(_ n: Int?) -> String { n.map { "\($0)%" } ?? "未知" }
    private var opaque: Bool {
        PanelBackdrop.needsSolidSurface(
            reduceTransparency: reduceTransparency, increasedContrast: contrast == .increased, rendering: rendering
        )
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if details == .analysis {
                AnalysisPage(screen: screen, health: health, colors: c, simulated: mode == .demo)
                    .padding(.top, 13)
            } else if details == .consent {
                consent
            } else if details == .about || details == .abandon {
                help
            } else {
                HStack(spacing: 20) {
                    gauge
                    VStack(alignment: .leading, spacing: 8) {
                        powerStatus
                        metric("电池温度", reading.temperature.label)
                            .foregroundStyle(screen.heatWarning ? c.amber : c.ink)
                            .help(reading.temperature.detail)
                        metric("当前目标", percent(target))
                        metric("生效上限", reading.enforcement.label)
                            .help("由系统电源策略报告。未检测到手动上限时不推断为 100%。")
                    }
                }.padding(.vertical, 12)
                analysisEntry
                limitPicker.padding(.vertical, 12)
                if let warning = screen.warning ?? reading.block {
                    notice(warning, warning: true).padding(.bottom, 11)
                }
                if screen.heatWarning {
                    notice("电池偏热 · 请保持通风，减少高负载。此提醒不会停充。", warning: true)
                        .padding(.bottom, 10)
                }
                if let trip, trip.interrupted == true && trip.stage != .ending {
                    HStack {
                        Text("间隔内可能漏过拔插，原值 \(trip.original)%")
                        Spacer()
                        Button {
                            act(.event(.acknowledgeGap))
                        } label: {
                            Text("继续本次").padding(.horizontal, 6).frame(height: 24)
                        }
                        .disabled(busy || screen.locked || reading.policy?.isOverride != true)
                    }.foregroundStyle(c.amber).font(.system(size: 12)).padding(.bottom, 10)
                }
                mainAction
                if mode == .demo { simulation.padding(.top, 10) }
            }
            footer.padding(.top, 11)
        }
        .buttonStyle(PanelButtonStyle())
        .font(.system(size: 13))
        .foregroundStyle(c.ink)
        .padding(.horizontal, 19).padding(.top, 15).padding(.bottom, 12)
        .frame(width: 362)
        .background { PanelBackdrop(colors: c, opaque: opaque) }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: "leaf.fill").foregroundStyle(c.tint).font(.system(size: 15))
                .accessibilityHidden(true)
            Text("ChargeCare").font(.system(size: 16, weight: .semibold, design: .rounded))
            Spacer()
            Button {
                details = details == .none ? .about : .none
            } label: {
                HStack(spacing: 5) {
                    Text(
                        details != .none
                            ? "返回"
                            : mode == .demo ? "模拟数据" : mode == .inspectOnly ? "隔离只读" : enabled ? "实验控制" : "只读")
                    Image(systemName: details == .none ? "chevron.right" : "chevron.left").font(
                        .system(size: 9, weight: .bold))
                }
                .font(.system(size: 11, weight: .medium)).padding(.horizontal, 9).frame(height: 23)
                .foregroundStyle(tone).background(tone.opacity(0.10), in: Capsule())
            }
            .buttonStyle(PanelButtonStyle(radius: 18))
            .help(details == .none ? "充电养护与控制说明" : "返回主面板")
            .accessibilityHint(details == .none ? "查看温度提醒、设备能力和控制说明" : "返回主面板")
        }
    }

    private var powerStatus: some View {
        let headline = screen.chargeHeadline
        let symbol =
            b.map { battery in
                guard battery.connectionVerified else { return "questionmark.circle" }
                return battery.onAC ? "powerplug.fill" : "battery.50percent"
            } ?? "questionmark.circle"
        return VStack(alignment: .leading, spacing: 3) {
            Label(headline ?? screen.powerDescription, systemImage: symbol)
                .font(.system(size: headline == nil ? 13 : 14, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.88)
            if headline != nil {
                Text(screen.powerDescription)
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(c.ink)
        .accessibilityElement(children: .combine)
        .help(mode == .demo ? "模拟供电" : screen.powerDetail)
    }

    private var gauge: some View {
        let p = Double(b?.percent ?? 0) / 100
        return ZStack {
            Circle().stroke(c.track, lineWidth: 8)
            if b != nil {
                Circle().trim(from: 0, to: p)
                    .stroke(
                        AngularGradient(
                            colors: [c.tint, Color(red: 0.54, green: 0.69, blue: 0.37), c.tint],
                            center: .center), style: StrokeStyle(lineWidth: 8, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
            }
            if let daily {
                Circle().fill(c.ink).frame(width: 6, height: 6)
                    .overlay(Circle().stroke(c.surface, lineWidth: 1.5))
                    .offset(y: -47).rotationEffect(.degrees(Double(daily) * 3.6))
            }
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(b.map { String($0.percent) } ?? "–").font(
                    .system(size: b?.percent == 100 ? 29 : 33, weight: .semibold, design: .rounded))
                Text("%").font(.system(size: 14, weight: .medium, design: .rounded)).foregroundStyle(c.muted)
            }
        }
        .frame(width: 94, height: 94).padding(5)
        .accessibilityElement(children: .ignore).accessibilityLabel("电池电量").accessibilityValue(percent(b?.percent))
    }

    private func metric(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(c.muted)
            Spacer()
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var analysisEntry: some View {
        Button {
            details = .analysis
            act(.health)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg").foregroundStyle(c.tint)
                Text("电池分析").fontWeight(.semibold)
                Spacer(minLength: 0)
                if health.complete {
                    Text("\(health.conditionLabel) · 容量 \(health.maximumLabel) · \(health.cycleLabel)循环")
                        .foregroundStyle(health.condition.value == .normal ? c.muted : c.amber)
                } else if health.condition == .unavailable(.loading) {
                    Text("读取中…").foregroundStyle(c.muted)
                } else {
                    Text(health.condition.value == nil ? "查看可用信息" : "\(health.conditionLabel) · 部分数据缺失")
                        .foregroundStyle(c.muted)
                }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(c.muted)
            }
            .lineLimit(1).minimumScaleFactor(0.88).font(.system(size: 12))
            .padding(.horizontal, 11).frame(height: 36)
            .modifier(AnalysisGlass(colors: c))
        }
        .buttonStyle(PanelButtonStyle(radius: 14))
        .keyboardShortcut("i")
        .help("查看健康、最大容量、循环次数和养护提示 ⌘I")
        .accessibilityLabel("电池状态分析")
        .accessibilityValue("健康\(health.conditionLabel)，最大容量\(health.maximumLabel)，循环\(health.cycleLabel)")
    }

    private var limitPicker: some View {
        VStack(spacing: 9) {
            HStack {
                Text("日常上限").fontWeight(.semibold)
                Spacer()
                Text("系统设定  " + percent(reading.policy?.limit)).font(.system(size: 12)).foregroundStyle(c.muted)
                    .help("由系统充电服务读回。执行中的策略可能稍晚才刷新。")
            }
            HStack(spacing: 2) {
                ForEach(Policy.daily, id: \.self) { level in
                    let choice = screen.dailyButton(level, mode: mode, busy: busy)
                    let selected = choice == .selected
                    Button {
                        switch choice {
                        case .consent: details = .consent
                        case .request: act(.event(.setLimit(level)))
                        default: break
                        }
                    } label: {
                        Text("\(level)%")
                            .font(.system(size: 13, weight: selected ? .bold : .medium, design: .rounded))
                            .foregroundStyle(selected ? c.surface : choice.enabled ? c.ink : c.muted)
                            .frame(maxWidth: .infinity).frame(height: 30)
                            .background(selected ? c.tint : Color.clear, in: Capsule())
                    }
                    .buttonStyle(PanelButtonStyle(radius: 16))
                    .accessibilityLabel("日常上限 \(level)%")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityHint(choice.hint(level))
                    .disabled(!choice.enabled)
                    .help(choice.hint(level))
                }
            }
            .padding(3).background(c.track, in: Capsule())
            .overlay {
                if !opaque { Capsule().strokeBorder(c.rim, lineWidth: 0.75).allowsHitTesting(false) }
            }
        }
    }

    private var message: String {
        if screen.externalLimit != nil { return "已暂停自动写入，核对后可保留新值" }
        if let trip {
            if !screen.authorized { return "控制未授权 · 请核对原上限 \(trip.original)%" }
            switch trip.stage {
            case .starting: return "本次目标 100% · 等待系统确认"
            case .active:
                if screen.warning != nil || reading.block != nil { return "等待核对，原上限 \(trip.original)%" }
                if b?.percent == 100 && reading.policy?.isOverride == true {
                    return "本次已满，拔电后尝试恢复 \(trip.original)%"
                }
                if b?.charging == true { return "本次 \(percent(b?.percent)) / 100% · 拔电尝试恢复 \(trip.original)%" }
                return "目标 100% · 等待系统充电"
            case .ending:
                if screen.warning == nil && trip.sawOverride && b?.connected == false
                    && reading.policy?.isDaily == true && reading.policy?.limit == trip.original
                {
                    return "设定已回到 \(trip.original)%，接电后再核对"
                }
                return "正在核对原上限 \(trip.original)%"
            }
        }
        if mode == .inspectOnly { return "只读运行，不会更改系统设置" }
        if !screen.canControl { return "点「电池分析」查看读数与来源，右上角查看兼容性" }
        if screen.pendingDaily != nil { return "核对完成后可单次充满" }
        if reading.policy?.isOverride == true { return "检测到外部 100% 设定，未接管。请核对电池设置" }
        if let block = screen.topUpBlock { return block }
        if let note = screen.note { return note }
        return enabled ? "仅本次接电，拔电时尝试恢复 \(percent(daily))" : "首次使用需启用实验控制"
    }

    @ViewBuilder private var mainAction: some View {
        if let changed = screen.externalLimit {
            primary(
                "保留系统 \(changed)% 并停止跟踪…", symbol: "checkmark.circle", disabled: busy || screen.locked,
                secondary: true
            ) { details = .abandon }
        } else if let trip, screen.authorized && screen.canControl {
            let waiting = trip.stage == .ending || trip.conflict == true
            let offline = b?.connected == false && reading.policy?.limit == trip.original && trip.sawOverride
            primary(
                waiting ? (offline ? "重新核对" : "重试恢复 \(trip.original)%") : "取消并恢复 \(trip.original)%",
                symbol: waiting ? "arrow.clockwise" : "arrow.uturn.backward",
                disabled: busy || screen.locked, secondary: true
            ) {
                act(.event(offline ? .refresh : .cancel))
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
        } else if !screen.canControl || mode == .inspectOnly {
            primary("打开电池设置", symbol: "gearshape", disabled: mode == .demo) { act(.settings) }
        } else {
            primary(
                enabled ? "这次充满" : "了解实验控制", symbol: enabled ? "paperplane.fill" : "lock.open",
                disabled: busy || screen.pendingDaily != nil || (enabled && screen.topUpBlock != nil)
            ) {
                if enabled { act(.event(.topUp)) } else { details = .consent }
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
        }
        if let receipt = screen.receipt, !busy,
            !(receipt == .setting && trip?.stage == .ending && b?.connected == false)
        {
            let line =
                receipt == .setting && trip?.stage == .active && reading.enforcement == .absent
                ? "临时设定已读回 · 未检测到手动上限" : receipt.rawValue
            Text(line).font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(screen.warning != nil ? c.amber : c.muted)
                .frame(maxWidth: .infinity).padding(.top, 6)
        }
        Text(busy ? "正在核对系统状态…" : message)
            .font(.system(size: 12)).foregroundStyle(c.muted).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity).padding(.top, 8)
    }

    private func primary(
        _ label: String, symbol: String, disabled: Bool, secondary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol).font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: 39)
                .foregroundStyle(secondary || disabled ? (disabled ? c.muted : c.tint) : c.surface)
                .background(
                    disabled ? c.track : secondary ? c.tint.opacity(0.12) : c.tint,
                    in: RoundedRectangle(cornerRadius: 11)
                )
                .overlay {
                    if !opaque {
                        RoundedRectangle(cornerRadius: 11).strokeBorder(c.rim, lineWidth: 0.75).allowsHitTesting(
                            false)
                    }
                }
        }
        .buttonStyle(PanelButtonStyle(radius: 11, filled: !secondary))
        .disabled(disabled)
        .accessibilityHint(disabled ? (screen.topUpBlock ?? "操作暂不可用") : "")
    }

    private func notice(_ text: String, warning: Bool) -> some View {
        Label(text, systemImage: warning ? "exclamationmark.triangle.fill" : "info.circle")
            .font(.system(size: 12)).foregroundStyle(warning ? c.amber : c.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var consent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("启用实验控制").font(.headline)
            Text("此版本通过 Apple 私有 PowerUI 修改充电设置。仅在一台 Mac 上实测过日常上限 80% 和 85% 互切，单次充满与拔电恢复仍待验证。")
            Text("选档会改变系统上限。“这次充满”会保存原值并请求 100%。只有检测到拔电或取消才尝试恢复。睡眠、退出和关机可能漏过拔插。请勿同时使用其他控制器。")
            if trip != nil { notice("已有恢复记录。启用后会继续核对，待恢复任务可能写回原值。", warning: true) }
            notice("恢复可能失败，甚至留下 100% 设定。此时请到系统设置的“电池 → 充电”手动恢复。", warning: true)
            primary("知悉风险，启用本机实验控制", symbol: "checkmark", disabled: !screen.canControl || busy) {
                act(.event(.allow))
                details = .none
            }
        }
        .fixedSize(horizontal: false, vertical: true).lineSpacing(3).padding(.vertical, 14)
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("兼容与使用").font(.headline)
                Spacer()
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                {
                    Text("v" + version).font(.caption).foregroundStyle(c.muted)
                }
            }
            Text(reading.capabilities ?? (mode == .demo ? "模拟电池 · 设置只在内存中生效" : "正在读取设备信息…"))
                .font(.caption).foregroundStyle(c.muted)
            Text(usage).font(.system(size: 12))
            Divider()
            Text("温度与养护").font(.headline)
            Text(reading.temperature.detail).font(.caption).foregroundStyle(c.muted)
            if mode != .inspectOnly {
                setting("菜单栏显示温度", screen.state.showTemperature == true, Event.menuTemperature)
                setting("电池偏热时提醒", screen.state.alertsEnabled, Event.alerts)
                if screen.canControl {
                    setting("偏热时暂缓发起「这次充满」", screen.state.deferEnabled, Event.deferHot)
                }
            }
            Text(temperatureHelp).font(.caption).foregroundStyle(c.muted)
            Text("温控和回充由 macOS 管理。系统有时会充满以维持电量估计。应用不主动停充或放电。")
                .font(.caption)
            if let trip {
                Text("原上限 \(trip.original)%。拔电或取消时尝试恢复。睡眠或退出可能漏过拔插。")
                if details == .abandon {
                    notice("将删除本次记录，可能保留 100% 设定。请先手动核对。", warning: true)
                }
            }
            Divider()
            VStack(spacing: 2) {
                if trip != nil {
                    if details == .abandon {
                        ActionRow("确认仅保留当前系统值", icon: "exclamationmark.triangle") {
                            act(.event(.keepCurrent))
                            details = .none
                        }.foregroundStyle(c.amber).disabled(busy || screen.locked)
                    } else {
                        ActionRow("停止跟踪并保留当前值…", icon: "pause.circle") { details = .abandon }
                            .foregroundStyle(c.amber)
                    }
                } else if mode == .standard && screen.state.enabled {
                    ActionRow("切回只读，保留系统上限", icon: "lock") {
                        act(.event(.lock))
                        details = .none
                    }.foregroundStyle(c.tint).disabled(busy || screen.locked)
                } else if mode == .standard && screen.canControl {
                    ActionRow("了解实验控制…", icon: "info.circle") { details = .consent }.foregroundStyle(c.tint)
                }
                if mode != .demo {
                    ActionRow("打开系统电池设置", icon: "gearshape", trailing: "↗") { act(.settings) }
                        .foregroundStyle(c.tint)
                }
                ActionRow("退出 ChargeCare", icon: "power", trailing: "⌘Q") { act(.quit) }.keyboardShortcut("q")
            }
        }
        .lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.vertical, 12)
    }

    private var temperatureHelp: String {
        let tip = "两次有效采样相隔至少 30 秒且均达到 42°C 时提醒，低于 37°C 后解除。"
        if mode == .inspectOnly { return tip + "隔离只读模式无法改动偏好。" }
        if !screen.canControl { return tip + "温度不可用时无法提醒。" }
        return tip + "开启暂缓后，偏热或读数缺失时无法发起新请求。"
    }

    private var usage: String {
        if mode == .demo { return "点「这次充满」，再模拟拔电和重连。所有操作仅用于演示。" }
        if mode == .inspectOnly { return "隔离只读 · 不加载实验授权或恢复任务。点「电池分析」查看来源，按 ⌘R 刷新。四个档位仅供查看。" }
        if !screen.canControl { return "仅显示可读取的数据。电池分析会标明缺失项，充电控制不可用。" }
        return "日常可选 80%、85%、90%、95%。「这次充满」会记住原上限，拔电或取消时尝试恢复。实机恢复待验证。"
    }

    private func setting(_ title: String, _ value: Bool, _ event: @escaping (Bool) -> Event) -> some View {
        Toggle(isOn: Binding(get: { value }, set: { act(.event(event($0))) })) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.switch).controlSize(.small).tint(c.tint)
            .disabled(busy || screen.locked)
    }

    private var simulation: some View {
        HStack {
            Text("模拟").foregroundStyle(c.muted)
            Spacer()
            let hot = (reading.temperature.degrees ?? 0) >= HeatWatch.high
            Button(hot ? "降温" : "持续偏热") { act(.heat(!hot)) }
            if b?.connected == true {
                Button("充至 100%") { act(.simulate(100, true)) }.disabled(trip?.stage != .active)
                Button("拔电") { act(.simulate(b?.percent ?? 80, false)) }
            } else {
                Button("再次接电") { act(.simulate(57, true)) }
            }
        }
        .font(.system(size: 12)).foregroundStyle(c.tint)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Label("系统热压力 " + (b?.heat.rawValue ?? "未知"), systemImage: "thermometer.medium")
                .font(.system(size: 11.5)).foregroundStyle(b?.heat.permitsTopUp == false ? c.amber : c.muted)
                .help("整机热压力，不能用于推断电池温度。热压力较高时暂不发起单次充满。")
            Spacer()
            if mode != .demo {
                Button {
                    act(.settings)
                } label: {
                    Image(systemName: "gearshape").frame(width: 24, height: 24)
                }.help("打开系统电池设置").accessibilityLabel("打开系统电池设置")
            }
            Button {
                act(.refreshPanel)
            } label: {
                Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
            }
            .help("刷新 ⌘R").accessibilityLabel("刷新").keyboardShortcut("r")
            Button {
                details = details == .none ? .about : .none
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 24, height: 24)
            }.help("设置与退出 ⌘,").accessibilityLabel("设置与退出").keyboardShortcut(",")
        }
        .foregroundStyle(c.muted)
    }
}
