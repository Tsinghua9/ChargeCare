import AppKit
import ChargeCore
import ImageIO
import PanelUI
import SwiftUI
import UniformTypeIdentifiers

// This target has no link to NativePower. The same controller and SwiftUI panel
// that ship in the app drive each frame, using only the in-memory demo.
private struct Mark: View {
    let size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 21, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.48, green: 0.63, blue: 0.33),
                            Color(red: 0.15, green: 0.26, blue: 0.14),
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().trim(from: 0, to: 0.8)
                .stroke(.white.opacity(0.93), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(80)).padding(13)
            Path { path in
                path.move(to: CGPoint(x: 30, y: 63))
                path.addCurve(
                    to: CGPoint(x: 70, y: 29), control1: CGPoint(x: 23, y: 37),
                    control2: CGPoint(x: 51, y: 39))
                path.addCurve(
                    to: CGPoint(x: 35, y: 67), control1: CGPoint(x: 70, y: 55),
                    control2: CGPoint(x: 56, y: 74))
                path.addLine(to: CGPoint(x: 54, y: 47))
                path.closeSubpath()
            }.fill(Color(red: 0.85, green: 0.94, blue: 0.66))
        }
        .frame(width: 100, height: 100)
        .scaleEffect(size / 100).frame(width: size, height: size)
    }
}

private struct Frame {
    let screen: Screen
    let step: Int
    let title: String
    let copy: String
    var click: Double = 0
    var duration: Double = 2.1
}

private struct ProductShot: View {
    let frame: Frame
    let dark: Bool
    let mint = Color(red: 0.84, green: 0.90, blue: 0.76)
    let ink = Color(red: 0.135, green: 0.21, blue: 0.12)
    var accent: Color { dark ? mint : Color(red: 0.25, green: 0.39, blue: 0.18) }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: dark
                    ? [ink, Color(red: 0.06, green: 0.085, blue: 0.05)]
                    : [Color(red: 0.99, green: 0.975, blue: 0.93), mint],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            ForEach(0..<4, id: \.self) { i in
                Circle()
                    .stroke(accent.opacity(0.09), lineWidth: 1)
                    .frame(width: CGFloat(450 + i * 100)).offset(x: 298, y: 45)
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 11) {
                    Mark(size: 39)
                    Text("ChargeCare").font(.system(size: 24, weight: .bold, design: .rounded))
                    Text("充电养护").font(.system(size: 15, weight: .medium)).foregroundStyle(accent)
                }
                Spacer()
                HStack(spacing: 9) {
                    Text("0\(frame.step + 1) / 05").font(.system(size: 14, weight: .semibold, design: .rounded))
                    ForEach(0..<5, id: \.self) { i in
                        Capsule().fill(accent.opacity(frame.step == i ? 1 : 0.18))
                            .frame(width: frame.step == i ? 31 : 13, height: 4)
                    }
                }.foregroundStyle(accent)
                Text(frame.title).font(.system(size: 38, weight: .semibold)).padding(.top, 12)
                Text(frame.copy).lineSpacing(7).font(.system(size: 18, weight: .regular))
                    .fixedSize().padding(.top, 14).opacity(0.84)
                Spacer()
                Label("模拟数据  ·  拔电恢复待实测", systemImage: "play.rectangle")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(accent)
            }
            .foregroundStyle(dark ? Color.white : ink)
            .frame(width: 400, height: 375, alignment: .leading)
            .offset(x: -175)
            Panel(screen: frame.screen, mode: .standard, health: Demo.health, rendering: .solid) { _ in }
                .environment(\.colorScheme, dark ? .dark : .light)
                .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 21).stroke(.white.opacity(0.34)))
                .compositingGroup()
                .shadow(color: ink.opacity(0.17), radius: 24, x: 0, y: 14)
                .shadow(color: ink.opacity(0.06), radius: 2, y: 2)
                .offset(x: 192)
            if frame.click > 0 {
                Circle().stroke(Color.white.opacity(1 - frame.click), lineWidth: 2)
                    .frame(width: 10 + 46 * frame.click).offset(x: 256, y: 114)
                Image(systemName: "cursorarrow").font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color.white).shadow(radius: 3).offset(x: 263, y: 124)
            }
        }
        .frame(width: 850, height: 540).clipped()
    }
}

@main enum Showcase {
    @MainActor private static func render(_ view: some View, scale: CGFloat) -> CGImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.cgImage else { fatalError("SwiftUI rendering failed") }
        return image
    }

    private static func png(_ image: CGImage, path: String) {
        let url = URL(fileURLWithPath: path)
        let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, image, nil)
        precondition(CGImageDestinationFinalize(writer))
    }

    private static func timeline() -> [Frame] {
        let demo = Demo()
        let app = Controller(port: demo, store: demo)
        let first = Frame(
            screen: app.handle(.launch), step: 0, title: "平时，充到 80%",
            copy: "已到上限，电池未在充电。\n此时 Mac 正在使用外部电源。")
        var frames = [first]
        for i in 1...6 {
            var click = first
            click.click = Double(i) / 6
            click.duration = 0.08
            frames.append(click)
        }
        app.handle(.topUp)
        for percent in stride(from: 80, through: 100, by: 2) {
            demo.simulate(percent: percent, plugged: true)
            frames.append(
                Frame(
                    screen: app.handle(.refresh), step: percent == 100 ? 2 : 1,
                    title: percent == 100 ? "已满，等你出发" : "出门前，这次充满",
                    copy: percent == 100 ? "接着电，保留本次目标。\n满电和计时都不会触发恢复。" : "一键申请本次充到 100%。\n原上限已经记好，随时可以取消。",
                    duration: percent == 100 ? 2.3 : 0.21))
        }
        demo.simulate(percent: 100, plugged: false)
        frames.append(
            Frame(
                screen: app.handle(.disconnected), step: 3, title: "拔电，恢复原设定",
                copy: "上限回到 80%，手里还是满电。\n接上电源时，再核对一次。", duration: 2.6))
        demo.simulate(percent: 57, plugged: true)
        frames.append(
            Frame(
                screen: app.handle(.refresh), step: 4, title: "回到桌前，照常充",
                copy: "接电后核对 80% 是否生效。\n读数不符时，面板会提示你复核。", duration: 2.7))
        return frames
    }

    @MainActor static func main() throws {
        _ = NSApplication.shared
        if CommandLine.arguments.dropFirst() == ["--icon"] {
            let folder = ".build/ChargeCare.iconset"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            for n in [16, 32, 128, 256, 512] {
                for scale in [1, 2] {
                    let name = "icon_\(n)x\(n)" + (scale == 2 ? "@2x" : "") + ".png"
                    let icon = Mark(size: 824).frame(width: 1024, height: 1024)
                    png(render(icon, scale: Double(n * scale) / 1024), path: folder + "/" + name)
                }
            }
            return
        }
        let frames = timeline()
        let demo = Demo()
        let controller = Controller(port: demo, store: demo)
        controller.handle(.launch)
        let charging = controller.handle(.setLimit(85))
        let reached = controller.handle(.setLimit(80))
        precondition(reached.reading.battery?.percent == 80)
        precondition(reached.chargeHeadline == "已充至 80% 上限")
        precondition(reached.powerDescription == "已接电 · 外部供电 · 未充电")
        precondition(charging.chargeHeadline == "正在充电至 85% 上限")
        precondition(charging.powerDescription == "已接电 · 外部供电 · 充电中")
        precondition(charging.reading.battery?.percent == 80)
        png(render(GlassPreview(reached: reached, charging: charging), scale: 2), path: "Docs/Glass.png")
        if CommandLine.arguments.dropFirst() == ["--glass"] { return }
        precondition(frames[0].screen.reading.enforcement == .limit(80))
        precondition(frames[13].screen.state.trip?.stage == .active)
        precondition(frames[17].screen.reading.battery?.percent == 100)
        precondition(frames[17].screen.state.trip?.stage == .active)
        precondition(frames[18].screen.reading.policy?.limit == 80)
        precondition(frames[18].screen.reading.battery?.percent == 100)
        precondition(frames[19].screen.state.trip == nil && frames[19].screen.reading.enforcement == .limit(80))
        precondition(frames.allSatisfy { $0.screen.warning == nil })
        let file = URL(fileURLWithPath: "Docs/ChargeCare.gif")
        let gif = CGImageDestinationCreateWithURL(
            file as CFURL, UTType.gif.identifier as CFString, frames.count, nil)!
        CGImageDestinationSetProperties(
            gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (index, frame) in frames.enumerated() {
            autoreleasepool {
                let image = render(ProductShot(frame: frame, dark: false), scale: 1.4)
                let delay = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: frame.duration]]
                CGImageDestinationAddImage(gif, image, delay as CFDictionary)
                if [0, 6, 13, 17, 18, 19].contains(index) {
                    png(image, path: ".build/step-\(index).png")
                }
            }
        }
        precondition(CGImageDestinationFinalize(gif))
        guard let decoded = CGImageSourceCreateWithURL(file as CFURL, nil),
            CGImageSourceGetCount(decoded) == frames.count
        else { fatalError("Unexpected animation length") }
        for index in frames.indices {
            guard let frame = CGImageSourceCreateImageAtIndex(decoded, index, nil),
                frame.width == 1190 && frame.height == 756
            else { fatalError("Invalid animation frame") }
        }
        print("ChargeCare 五步演示已验证，共 \(frames.count) 帧。")
        png(render(ProductShot(frame: frames[13], dark: true), scale: 1.5), path: "Docs/Night.png")
        let hotDemo = Demo()
        let hotApp = Controller(port: hotDemo, store: hotDemo)
        let hot = hotDemo.simulateHeat(true, using: hotApp)
        precondition(hot.heatWarning)
        png(
            render(Panel(screen: hot, mode: .demo, health: Demo.health, rendering: .solid) { _ in }, scale: 2),
            path: "Docs/Heat.png")
        let analysis = Panel(
            screen: frames[0].screen, mode: .demo, health: Demo.health,
            page: .analysis, rendering: .solid
        ) { _ in }
        png(render(analysis, scale: 2), path: "Docs/Analysis.png")
        png(render(analysis.environment(\.colorScheme, .dark), scale: 2), path: ".build/analysis-dark.png")
        let missing = Panel(
            screen: frames[0].screen, mode: .demo, health: .unavailable(.missing),
            page: .analysis, rendering: .solid
        ) { _ in }
        png(render(missing, scale: 2), path: ".build/analysis-missing.png")
        let invalid = Screen(reading: Reading(battery: nil, policy: nil), state: Journal())
        let empty = Panel(screen: invalid, mode: .inspectOnly, health: .unavailable(.noBattery), rendering: .solid)
        {
            _ in
        }
        png(render(empty, scale: 2), path: ".build/empty.png")
        var readOnly = frames[0].screen
        readOnly.state = Journal()
        readOnly.authorized = false
        png(
            render(
                Panel(screen: readOnly, mode: .inspectOnly, health: Demo.health, rendering: .solid) { _ in },
                scale: 2),
            path: ".build/read-only.png")
        readOnly.reading.capabilities = "模拟数据 · 示例 Mac · arm64\n示例系统 · 仅监测，控制未适配"
        let help = Panel(
            screen: readOnly, mode: .inspectOnly, health: Demo.health, page: .about, rendering: .solid
        ) { _ in }
        png(render(help, scale: 2), path: "Docs/Guide.png")
        png(render(help.environment(\.colorScheme, .dark), scale: 2), path: ".build/monitor-guide-dark.png")
    }
}
