import AppKit
import SwiftUI
import Testing

@testable import ChargeCore
@testable import PanelUI

@MainActor
@Test("减少透明度、增强对比度或实色快照均关闭透色")
func solidSurfaceSelection() {
    for mode in [PanelRendering.live, .solid, .glassPreview] {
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
                        #expect((0.035...0.20).contains(pixel.alphaComponent))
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
        let level: Double = dark ? 0.30 : 0.78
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
                let glass = try size(.glassPreview)
                #expect(surface.width == 362 && surface == glass)
            }
        }
    }
}
