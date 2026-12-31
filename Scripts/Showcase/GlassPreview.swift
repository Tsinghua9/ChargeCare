import ChargeCore
import PanelUI
import SwiftUI

/// A deterministic, entirely synthetic desktop for the offline appearance comparison.
/// ImageRenderer has no WindowServer backdrop. Only this showcase approximates its blur.
/// Live windows use the native backdrop in MenuPanel.
struct GlassPreview: View {
    let reached: Screen
    let charging: Screen
    private let width: CGFloat = 878
    private let height: CGFloat = 506

    private var hills: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
            func paint(_ path: Path, _ colors: [Color], _ from: CGPoint, _ to: CGPoint) {
                context.fill(path, with: .linearGradient(Gradient(colors: colors), startPoint: from, endPoint: to))
            }

            let whole = Path(CGRect(origin: .zero, size: size))
            paint(
                whole,
                [
                    Color(red: 0.42, green: 0.70, blue: 0.83),
                    Color(red: 0.84, green: 0.88, blue: 0.85),
                    Color(red: 0.99, green: 0.82, blue: 0.64),
                    Color(red: 0.52, green: 0.53, blue: 0.76),
                    Color(red: 0.17, green: 0.25, blue: 0.49),
                ], point(0.02, 0.32), point(0.86, -0.2))

            func ridge(
                _ left: CGFloat, _ m: CGFloat, _ right: CGFloat, _ slope: CGFloat,
                _ colors: [Color]
            ) {
                var p = Path()
                p.move(to: point(0, left))
                p.addCurve(
                    to: point(0.49, m), control1: point(0.17, left + slope),
                    control2: point(0.33, m - slope * 0.7))
                p.addCurve(
                    to: point(1, right), control1: point(0.69, m + slope * 0.9),
                    control2: point(0.85, right - slope))
                p.addLine(to: point(1, 1))
                p.addLine(to: point(0, 1))
                p.closeSubpath()
                paint(p, colors, point(0.21, left - 0.22), point(0.67, m + 0.3))
            }

            ridge(
                0.42, 0.57, 0.26, -0.24,
                [
                    Color(red: 0.92, green: 0.69, blue: 0.56), Color(red: 0.93, green: 0.79, blue: 0.74),
                    Color(red: 0.42, green: 0.46, blue: 0.67),
                ])
            ridge(
                0.28, 0.47, 0.64, 0.06,
                [
                    Color(red: 0.44, green: 0.71, blue: 0.66), Color(red: 0.77, green: 0.84, blue: 0.72),
                    Color(red: 0.24, green: 0.46, blue: 0.60),
                ])
            ridge(
                0.48, 0.68, 0.37, -0.21,
                [
                    Color(red: 0.2, green: 0.55, blue: 0.53), Color(red: 0.51, green: 0.70, blue: 0.69),
                    Color(red: 0.14, green: 0.32, blue: 0.50),
                ])
            ridge(
                0.77, 0.78, 0.69, 0.17,
                [
                    Color(red: 0.08, green: 0.32, blue: 0.38), Color(red: 0.32, green: 0.52, blue: 0.54),
                    Color(red: 0.07, green: 0.18, blue: 0.30),
                ])
            ridge(
                0.74, 0.91, 0.94, -0.12,
                [
                    Color(red: 0.04, green: 0.24, blue: 0.29), Color(red: 0.07, green: 0.29, blue: 0.35),
                    Color(red: 0.03, green: 0.12, blue: 0.22),
                ])
        }
        .frame(width: width, height: height)
    }

    private func panel(_ screen: Screen, dark: Bool, offset: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return Panel(screen: screen, mode: .standard, health: Demo.health) { _ in }
            .environment(\.colorScheme, dark ? .dark : .light)
            .background {
                hills.blur(radius: 15).offset(x: -offset, y: 8)
                    .overlay((dark ? Color.black : Color.white).opacity(dark ? 0.41 : 0.46))
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(dark ? 0.28 : 0.72), lineWidth: 1))
            .compositingGroup()
            .shadow(color: .black.opacity(0.20), radius: 17, y: 9)
            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
            .offset(x: offset, y: -8)
    }

    var body: some View {
        ZStack {
            hills
            panel(reached, dark: false, offset: -205)
            panel(charging, dark: true, offset: 205)
            Text("ChargeCare    /    电量 80%    ·    日常上限从 80% 调到 85%    ·    模拟数据与背景")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.95))
                .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                .offset(y: height / 2 - 30)
        }
        .frame(width: width, height: height).clipped()
    }
}
