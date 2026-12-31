import AppKit
import SwiftUI
import Testing

@testable import ChargeCore
@testable import PanelUI

@MainActor
@Test("减少透明度、增强对比度或实色快照均关闭透色")
func solidSurfaceSelection() {
    for mode in [PanelRendering.live, .solid] {
        for reduced in [false, true] {
            for increased in [false, true] {
                let solid = PanelBackdrop.needsSolidSurface(
                    reduceTransparency: reduced, increasedContrast: increased, rendering: mode)
                if reduced || increased || mode == .solid {
                    #expect(solid)
                } else {
                    #expect(!solid)
                }
            }
        }
    }
}

@MainActor
@Test("实色回退完全覆盖底图，正常模式仅保留轻薄的应用底色")
func backdropPixels() throws {
    for dark in [false, true] {
        for solid in [false, true] {
            let view = PanelBackdrop(colors: Palette(dark: dark), opaque: solid)
                .frame(width: 120, height: 120)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            for y in stride(from: 3, through: 118, by: 13) {
                for x in stride(from: 3, through: 118, by: 13) {
                    let pixel = try #require(bitmap.colorAt(x: x, y: y))
                    if solid {
                        #expect(pixel.alphaComponent > 0.99)
                    } else {
                        let expected: ClosedRange<CGFloat> = dark ? 0.22...0.30 : 0.05...0.13
                        #expect(expected.contains(pixel.alphaComponent))
                    }
                }
            }
        }
    }
}

@MainActor
@Test("浅深色普通文本、次要字、强调字和实色按钮在样例底色上对比度至少 4.5 比 1")
func sampleContrast() throws {
    func luminance(_ color: Color) throws -> CGFloat {
        let rgb = try #require(NSColor(color).usingColorSpace(.sRGB))
        func linear(_ x: CGFloat) -> CGFloat {
            x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent)
            + 0.0722 * linear(rgb.blueComponent)
    }
    for dark in [false, true] {
        let palette = Palette(dark: dark)
        // Explicit neutral samples. This is not a measurement of the compositor on every desktop.
        let level: Double = dark ? 0.38 : 0.70
        let sample = Color(.sRGB, red: level, green: level, blue: level, opacity: 1)
        for surface in [sample, palette.surface] {
            let bg = try luminance(surface)
            for color in [palette.ink, palette.muted, palette.tint, palette.amber] {
                let fg = try luminance(color)
                let ratio = (max(fg, bg) + 0.05) / (min(fg, bg) + 0.05)
                #expect(ratio >= 4.5)
            }
        }
    }
}

@MainActor
@Test("同一上限标题下切换充电标志，不悬停也能看到首页读数变化")
func visiblePowerReadings() throws {
    func home(_ screen: Screen, _ scheme: ColorScheme) throws -> CGImage {
        let panel = Panel(screen: screen, mode: .inspectOnly, health: Demo.health, rendering: .solid) { _ in }
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: panel)
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }
    for (limit, status) in [(80, LimitStatus.reached), (85, .charging)] {
        func screen(_ charging: Bool) -> Screen {
            let b = Battery(percent: 80, connected: true, charging: charging, full: false, heat: .normal)
            let p = Policy(limit: limit, mode: 1, options: Policy.daily + [100], hasWriter: true)
            return Screen(
                reading: Reading(battery: b, policy: p, enforcement: .limit(limit), systemLimitStatus: status),
                state: Journal())
        }
        let idle = screen(false)
        let flowing = screen(true)
        #expect(idle.chargeHeadline != nil && idle.chargeHeadline == flowing.chargeHeadline)
        for scheme in [ColorScheme.light, .dark] {
            let a = try home(idle, scheme)
            let b = try home(flowing, scheme)
            #expect(a.width == 362 && a.width == b.width && a.height == b.height)
            let before = try #require(a.dataProvider?.data) as Data
            let after = try #require(b.dataProvider?.data) as Data
            #expect(before != after)
        }
    }
}

@MainActor
@Test("首页、电池分析、说明和错误状态在两种材质下尺寸一致")
func samePanelGeometry() throws {
    let demo = Demo()
    let ready = Controller(port: demo, store: demo).handle(.launch)
    let empty = Screen(reading: Reading(battery: nil, policy: nil), state: Journal())
    for screen in [ready, empty] {
        for page in [Details.none, .analysis, .about] {
            for scheme in [ColorScheme.light, .dark] {
                func size(_ rendering: PanelRendering) throws -> CGSize {
                    let view = Panel(
                        screen: screen, mode: .inspectOnly,
                        health: screen.reading.battery == nil ? .unavailable(.noBattery) : Demo.health,
                        page: page, rendering: rendering
                    ) { _ in
                        Issue.record("Rendering a panel must not send an action")
                    }
                    .environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 1
                    let image = try #require(renderer.cgImage)
                    return CGSize(width: image.width, height: image.height)
                }
                let surface = try size(.solid)
                let glass = try size(.live)
                #expect(surface.width == 362 && surface == glass)
            }
        }
    }
}

@Test("靠近屏幕左右边缘和位于负坐标副屏的状态栏均保留边距")
func placementOnMultipleDisplays() {
    for x in [-1728.0, 0.0, 1728.0] {
        let visible = CGRect(x: x, y: -250, width: 1728, height: 990)
        for midX in [visible.minX + 11, visible.midX, visible.maxX - 11] {
            let button = CGRect(x: midX - 11, y: visible.maxY, width: 22, height: 24)
            let rect = PanelPlacement.frame(for: CGSize(width: 362, height: 421), anchor: button, visible: visible)
            #expect(visible.insetBy(dx: 6, dy: 6).contains(rect))
            #expect(rect.size == CGSize(width: 362, height: 421))
            #expect(rect.maxY == visible.maxY - 6)
            if midX == visible.midX { #expect(rect.midX == midX) }
        }
    }
}

@Test("分析页与说明页向下展开，长内容限制在可见区内")
func placementWhenChangingPages() {
    let visible = CGRect(x: 0, y: 35, width: 1280, height: 620)
    let anchor = CGRect(x: 1017, y: 639, width: 32, height: 22)
    let cases: [(CGFloat, CGFloat)] = [(396, 396), (496, 496), (720, 593)]
    for (height, expectedHeight) in cases {
        let rect = PanelPlacement.frame(for: CGSize(width: 362, height: height), anchor: anchor, visible: visible)
        #expect(rect.maxY == anchor.minY - 5 && rect.midX == anchor.midX)
        #expect(rect.minY >= visible.minY + 6)
        #expect(rect.height == expectedHeight)
    }
}

@MainActor
@Test("面板只使用一个系统背景，文字与控件没有整体淡化")
func nativeBackdrop() throws {
    _ = NSApplication.shared
    let effect = MenuPanel.makeBackdrop()
    #expect(effect.alphaValue == 1)
    #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let glass = try #require(effect as? NSGlassEffectView)
            #expect(glass.style == .regular && glass.cornerRadius == PanelPlacement.radius)
            return
        }
    #endif
    let legacy = try #require(effect as? NSVisualEffectView)
    #expect(legacy.material == .popover && legacy.blendingMode == .behindWindow)
    #expect(legacy.maskImage != nil)
}

@MainActor
@Test("透明小面板支持键盘与滚动，关闭回调只运行一次")
func panelDismissal() throws {
    _ = NSApplication.shared
    let anchor = NSView()
    var dismissals = 0
    let panel = MenuPanel(anchor: anchor, content: Text("样例").frame(width: 362, height: 820)) {
        dismissals += 1
    }
    #expect(panel.canBecomeKey && !panel.canBecomeMain)
    #expect(!panel.isOpaque && panel.alphaValue == 1 && panel.backgroundColor.alphaComponent == 0)
    let views = try #require(panel.contentView?.subviews)
    #expect(views.count == 2)
    let scroll = try #require(views.last as? NSScrollView)
    #expect(!scroll.drawsBackground && scroll.hasVerticalScroller)
    #expect(scroll.documentView?.alphaValue == 1)
    #expect(scroll.documentView?.frame.size == CGSize(width: 362, height: 820))
    panel.cancelOperation(nil)
    panel.close()
    #expect(dismissals == 1)
}
