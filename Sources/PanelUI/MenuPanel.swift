import AppKit
import SwiftUI

/// Keep the top of the panel under the menu item when switching pages.
/// The anchor and visible frame are both in screen coordinates, including on a secondary display.
struct PanelPlacement {
    static let radius: CGFloat = 22

    static func frame(for size: CGSize, anchor: CGRect, visible: CGRect) -> CGRect {
        let bounds = visible.insetBy(dx: 6, dy: 6)
        let top = min(anchor.minY - 5, bounds.maxY)
        let width = min(ceil(size.width), bounds.width)
        let height = min(ceil(size.height), max(0, top - bounds.minY))
        let left = min(max(round(anchor.midX - width / 2), bounds.minX), bounds.maxX - width)
        return CGRect(x: left, y: top - height, width: width, height: height)
    }
}

/// A single, window-sized optical surface. AppKit's standard popover would put
/// another material behind this one. Text, controls and hit targets are siblings
/// of the effect view so they never inherit a reduced opacity.
@MainActor
package final class MenuPanel: NSPanel, NSWindowDelegate {
    private weak var anchor: NSView?
    private let viewport = NSScrollView()
    private var dismissHandler: (() -> Void)?
    private var stopObservingClicks: (() -> Void)?
    private var measuring = false
    private var contentSize: CGSize = .zero

    package override var canBecomeKey: Bool { true }
    package override var canBecomeMain: Bool { false }

    package init<Content: View>(anchor: NSView, content: Content, onDismiss: @escaping () -> Void) {
        self.anchor = anchor
        self.dismissHandler = onDismiss
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "ChargeCare"
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        hidesOnDeactivate = false
        level = .statusBar
        collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .none : .utilityWindow
        delegate = self

        let root = NSView()
        contentView = root
        let backdrop = Self.makeBackdrop()
        backdrop.autoresizingMask = [.width, .height]
        root.addSubview(backdrop)

        // The longer details and recovery pages remain reachable on small displays.
        viewport.drawsBackground = false
        viewport.hasVerticalScroller = true
        viewport.autohidesScrollers = true
        viewport.scrollerStyle = .overlay
        viewport.autoresizingMask = [.width, .height]
        viewport.wantsLayer = true
        viewport.layer?.cornerRadius = PanelPlacement.radius
        viewport.layer?.cornerCurve = .continuous
        viewport.layer?.masksToBounds = true
        root.addSubview(viewport)

        let page = content.fixedSize()
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: { [weak self] newSize in
                self?.requestLayout(newSize)
            }
        let host = NSHostingView(rootView: page)
        contentSize = host.fittingSize
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: contentSize)
        viewport.documentView = host
        if let window = anchor.window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(reposition), name: NSWindow.didMoveNotification, object: window)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(reposition), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
    }

    static func makeBackdrop() -> NSView {
        #if compiler(>=6.2)
            if #available(macOS 26, *) {
                let glass = NSGlassEffectView()
                glass.style = .regular
                glass.cornerRadius = PanelPlacement.radius
                return glass
            }
        #endif
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        let r = PanelPlacement.radius
        let mask = NSImage(size: CGSize(width: 2 * r + 1, height: 2 * r + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        mask.resizingMode = .stretch
        effect.maskImage = mask
        return effect
    }

    package func present() {
        reposition()
        guard dismissHandler != nil else { return }
        // Take keyboard focus without requiring the foreground app to give up activation.
        makeKeyAndOrderFront(nil)
        if isVisible { observeOutsideClicks(using: Self.monitorMouseDowns) }
    }

    // A menu extra may be visible without being the active app or the key window.
    // AppKit sends clicks in other processes and our own process to separate monitors.
    static let dismissClicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    // A nil destination represents an external click. Do not inspect another
    // process's window or record click locations. Local events always pass through.
    typealias ClickHandler = @MainActor (NSWindow?, NSEvent.EventType) -> Void

    private static func monitorMouseDowns(_ receive: @escaping ClickHandler) -> () -> Void {
        let external = NSEvent.addGlobalMonitorForEvents(matching: dismissClicks) { event in
            MainActor.assumeIsolated { receive(nil, event.type) }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: dismissClicks) { event in
            MainActor.assumeIsolated { receive(event.window, event.type) }
            return event
        }
        return {
            if let external { NSEvent.removeMonitor(external) }
            if let local { NSEvent.removeMonitor(local) }
        }
    }

    func observeOutsideClicks(using install: (@escaping ClickHandler) -> () -> Void) {
        guard stopObservingClicks == nil, dismissHandler != nil else { return }
        stopObservingClicks = install { [weak self] destination, type in
            guard let self, self.dismissHandler != nil, destination !== self else { return }
            // The status item toggles on left mouse down. Closing here as well
            // would let that same click immediately reopen the panel.
            if type == .leftMouseDown, let buttonWindow = self.anchor?.window, destination === buttonWindow {
                return
            }
            self.close()
        }
    }

    private func requestLayout(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != contentSize else { return }
        contentSize = size
        guard !measuring else { return }
        measuring = true
        // SwiftUI reports changes during layout. Resize AppKit after that pass.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.measuring = false
            self.reposition()
        }
    }

    @objc private func reposition() {
        guard dismissHandler != nil else { return }
        guard let anchor, let window = anchor.window, let screen = window.screen else {
            close()
            return
        }
        let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let target = PanelPlacement.frame(for: contentSize, anchor: rect, visible: screen.visibleFrame)
        guard !target.isEmpty else {
            close()
            return
        }
        viewport.documentView?.setFrameSize(contentSize)
        if frame != target {
            setFrame(target, display: true)
            invalidateShadow()
        }
    }

    package override func cancelOperation(_ sender: Any?) { close() }

    package func windowDidResignKey(_ notification: Notification) {
        if isVisible && dismissHandler != nil { close() }
    }

    package func windowWillClose(_ notification: Notification) {
        let callback = dismissHandler
        dismissHandler = nil
        stopObservingClicks?()
        stopObservingClicks = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: anchor?.window)
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        callback?()
    }
}
