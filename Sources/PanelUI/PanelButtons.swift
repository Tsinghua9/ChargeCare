import ChargeCore
import SwiftUI

/// Keep control availability independent from the button's visual state.
enum DailyButtonAction: Equatable {
    case selected, readOnly, unsupported, busy, consent, request

    var enabled: Bool { self == .consent || self == .request }

    func hint(_ level: Int) -> String {
        switch self {
        case .selected: "当前日常上限 \(level)%"
        case .readOnly: "隔离只读模式，不能更改上限"
        case .unsupported: "当前设备或充电策略不允许更改此档位"
        case .busy: "请先完成当前任务"
        case .consent: "先了解实验控制。授权后需重新选档"
        case .request: "请求将日常上限设为 \(level)%"
        }
    }
}

extension Screen {
    var dailyLimit: Int? {
        if let changed = externalLimit { return changed }
        if let trip = state.trip { return trip.original }
        return reading.policy?.isDaily == true ? reading.policy?.limit : nil
    }

    func dailyButton(_ level: Int, mode: Mode, busy: Bool) -> DailyButtonAction {
        guard Policy.daily.contains(level) else { return .unsupported }
        if dailyLimit == level { return .selected }
        guard mode != .inspectOnly else { return .readOnly }
        guard !busy, state.trip == nil, pendingDaily == nil else { return .busy }
        guard canControl, reading.dailyBlock == nil, reading.policy?.options.contains(level) == true
        else { return .unsupported }
        return authorized ? .request : .consent
    }
}

enum ButtonFeedback: Equatable {
    case idle, hovered, pressed

    init(enabled: Bool, inside: Bool, pressed: Bool) {
        self = !enabled ? .idle : pressed ? .pressed : inside ? .hovered : .idle
    }
}

/// The pointer state belongs to the individual label, never the whole button group.
/// Draw in an overlay so entering a row cannot change the popover's size or hit area.
private struct Highlight: ViewModifier {
    let pressed: Bool
    let radius: CGFloat
    let filled: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @PanelState private var inside = false

    func body(content: Content) -> some View {
        let feedback = ButtonFeedback(enabled: enabled, inside: inside, pressed: pressed)
        content
            .contentShape(Rectangle())
            .overlay {
                ButtonOverlay(feedback: feedback, radius: radius, filled: filled)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .animation(reduceMotion || !enabled ? nil : .easeOut(duration: 0.10), value: feedback)
            .onHover { inside = $0 }
    }
}

struct ButtonOverlay: View {
    let feedback: ButtonFeedback
    let radius: CGFloat
    let filled: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let palette = Palette(dark: scheme == .dark)
        let color = filled ? palette.surface : palette.tint
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let strong = contrast == .increased
        let visible = feedback != .idle
        shape.fill(color.opacity(visible ? (feedback == .pressed ? 0.23 : 0.13) : 0))
            .overlay(
                shape.strokeBorder(
                    color.opacity(visible ? (strong ? 0.95 : 0.55) : 0),
                    lineWidth: strong ? 2 : 1))
    }
}

struct PanelButtonStyle: ButtonStyle {
    var radius: CGFloat = 7
    var filled: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Highlight(pressed: configuration.isPressed, radius: radius, filled: filled))
    }
}

/// Navigation, settings and quit have one continuous hit area, including the icon and shortcut.
struct ActionRow: View {
    let title: String
    let icon: String
    var trailing: String?
    var action: () -> Void

    init(_ title: String, icon: String, trailing: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.trailing = trailing
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).frame(width: 16)
                Text(title).fontWeight(.medium)
                Spacer(minLength: 4)
                if let trailing {
                    Text(trailing).font(.system(size: 12, weight: .medium))
                }
            }
            .padding(.horizontal, 9).frame(minHeight: 32)
        }
        .buttonStyle(PanelButtonStyle(radius: 9))
        .accessibilityLabel(title)
    }
}
