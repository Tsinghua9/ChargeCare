import AppKit
import SwiftUI
import Testing

@testable import PanelUI

// Inject just the event delivery boundary. These tests never install global
// monitors, post input or activate a real controller.
@MainActor
private final class Clicks {
    private(set) var installs = 0
    private(set) var removals = 0
    private(set) var send: MenuPanel.ClickHandler?

    func install(_ receive: @escaping MenuPanel.ClickHandler) -> () -> Void {
        installs += 1
        send = receive
        return { [weak self] in
            self?.removals += 1
            self?.send = nil
        }
    }
}

@MainActor
@Test("面板没有键盘焦点时，首次外部按下也会收起且不重复关闭")
func clickOutsideInactivePanel() throws {
    _ = NSApplication.shared
    #expect(MenuPanel.dismissClicks == [.leftMouseDown, .rightMouseDown, .otherMouseDown])
    for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
        let clicks = Clicks()
        var dismissals = 0
        let panel = MenuPanel(anchor: NSView(), content: Text("样例")) { dismissals += 1 }
        #expect(!panel.isKeyWindow && panel.styleMask.contains(.nonactivatingPanel))
        panel.observeOutsideClicks(using: clicks.install)
        panel.observeOutsideClicks(using: clicks.install)
        #expect(clicks.installs == 1)
        let delayed = try #require(clicks.send)
        delayed(nil, type)
        #expect(dismissals == 1 && clicks.removals == 1 && clicks.send == nil)
        delayed(nil, type)
        panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        panel.observeOutsideClicks(using: clicks.install)
        #expect(dismissals == 1 && clicks.installs == 1 && clicks.removals == 1)
    }
}

@MainActor
@Test("点面板内部不收起，菜单栏图标自行切换，点本应用其他窗口收起")
func localClickRouting() throws {
    _ = NSApplication.shared
    let status = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    let other = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    let anchor = try #require(status.contentView)
    let clicks = Clicks()
    var dismissals = 0
    let panel = MenuPanel(anchor: anchor, content: Text("样例")) { dismissals += 1 }
    panel.observeOutsideClicks(using: clicks.install)
    let send = try #require(clicks.send)
    for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown] {
        send(panel, type)
    }
    send(status, .leftMouseDown)
    #expect(dismissals == 0 && clicks.removals == 0)
    send(other, .leftMouseDown)
    #expect(dismissals == 1 && clicks.removals == 1)
}

@MainActor
@Test("Esc 或再次点击图标关闭时移除监听，过期事件不能关掉下一次打开的面板")
func staleClickAfterReopening() throws {
    _ = NSApplication.shared
    let clicks = Clicks()
    var dismissals = 0
    let anchor = NSView()
    let first = MenuPanel(anchor: anchor, content: Text("样例一")) { dismissals += 1 }
    first.observeOutsideClicks(using: clicks.install)
    let stale = try #require(clicks.send)
    first.cancelOperation(nil)
    #expect(dismissals == 1 && clicks.removals == 1)
    let second = MenuPanel(anchor: anchor, content: Text("样例二")) { dismissals += 1 }
    second.observeOutsideClicks(using: clicks.install)
    stale(nil, .leftMouseDown)
    #expect(dismissals == 1 && clicks.installs == 2 && clicks.removals == 1)
    second.close()
    #expect(dismissals == 2 && clicks.removals == 2 && clicks.send == nil)
}
