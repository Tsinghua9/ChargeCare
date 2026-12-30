import AppKit
import ChargeCore
import IOKit.ps
import NativePower
import PanelUI
import SwiftUI

/// The UI serializes actions, including rapid power transitions. No shell
/// processes or private messages run on the main thread.
private actor Worker {
    private let controller: Controller?
    private let demo: Demo?
    private let monitor: NativePower?

    init(mode: Mode) {
        switch mode {
        case .standard:
            let file = URL.applicationSupportDirectory
                .appending(path: "ChargeCare").appending(path: "state.json")
            controller = Controller(port: NativePower(), store: DiskJournal(at: file))
            monitor = nil
            demo = nil
        case .inspectOnly:
            controller = nil
            monitor = NativePower()
            demo = nil
        case .demo:
            let simulated = Demo()
            controller = Controller(port: simulated, store: simulated)
            demo = simulated
            monitor = nil
        }
    }

    private var monitorHeat = HeatWatch()
    func run(_ action: Action, previous: Screen) -> Screen {
        if case .sample = action, demo == nil {
            let sample = NativePower.temperature()
            if let controller { return controller.sample(sample, on: previous) }
            var result = previous
            result.reading.temperature = sample
            result.heatWarning = monitorHeat.observe(sample, enabled: true, now: Date())
            return result
        }
        if let monitor {
            var result = Screen(reading: monitor.read(), state: Journal())
            result.heatWarning = monitorHeat.observe(result.reading.temperature, enabled: true, now: Date())
            return result
        }
        guard let controller else { preconditionFailure("Missing controller") }
        switch action {
        case .event(let e): return controller.handle(e)
        case .heat(let hot):
            return demo?.simulateHeat(hot, using: controller) ?? previous
        case .simulate(let percent, let plugged):
            demo?.simulate(percent: percent, plugged: plugged)
            return controller.handle(.refresh)
        default: return controller.handle(.refresh)
        }
    }
}

@MainActor
final class MenuApp: NSObject, NSApplicationDelegate, NSPopoverDelegate, ObservableObject {
    @Published var screen = Screen(
        reading: Reading(battery: nil, policy: nil, problem: "正在读取电池…"),
        state: Journal())
    @Published private(set) var busy = false
    @Published private(set) var health = BatteryHealth.unavailable(.loading)
    private var readingHealth = false
    let mode: Mode
    private lazy var worker = Worker(mode: mode)
    private var item: NSStatusItem!
    private var popover: NSPopover?
    private var powerSource: CFRunLoopSource?
    private var timer: Timer?
    private var temperatureOnly = false
    private var queue: [Action] = []
    private var consuming = false
    private var finishing = false
    private var lastBattery: Battery?
    private var instanceLock: Int32 = -1

    init(mode: Mode) {
        self.mode = mode
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if mode == .demo { print("ChargeCare 已启动模拟模式。") }
        if mode == .standard {
            // Prevent concurrent owners when invoked from a second Terminal or another copy.
            let path = FileManager.default.temporaryDirectory.appending(path: "app.chargecare.menu.lock").path
            instanceLock = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard instanceLock >= 0, flock(instanceLock, LOCK_EX | LOCK_NB) == 0 else {
                print("无法获得单实例锁，请检查是否已打开 ChargeCare。")
                NSApp.terminate(nil)
                return
            }
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePanel)
            button.setAccessibilityLabel(mode == .inspectOnly ? "ChargeCare 隔离只读" : "ChargeCare 充电养护")
        }
        updateIcon()
        if mode != .demo { listen() }
        submit(.event(.launch))
    }

    private func listen() {
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        powerSource = IOPSNotificationCreateRunLoopSource(
            { context in
                guard let context else { return }
                MainActor.assumeIsolated {
                    Unmanaged<MenuApp>.fromOpaque(context).takeUnretainedValue().powerChanged()
                }
            }, pointer)?.takeRetainedValue()
        if let powerSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(woke),
            name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(thermalChanged),
            name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
    }

    @objc nonisolated private func thermalChanged() { Task { @MainActor in self.powerChanged() } }
    @objc private func woke() {
        health = .unavailable(.loading)
        if popover?.isShown == true { refreshHealth() }
        submit(.event(.wake))
    }
    private func powerChanged() {
        let current = NativePower.battery()
        guard current != lastBattery else { return }
        let unplugged =
            current?.connectionVerified == true && current?.connected == false
            && (lastBattery?.connected != false || lastBattery?.connectionVerified != true)
        lastBattery = current
        submit(.event(unplugged ? .disconnected : .refresh))
    }

    private func scheduleRefresh() {
        timer?.invalidate()
        timer = nil
        guard mode != .demo else { return }
        temperatureOnly = false
        let seconds: TimeInterval
        if screen.pendingDaily != nil {
            seconds = 6
        } else if let trip = screen.state.trip {
            if !trip.sawOverride && (0..<60).contains(Date().timeIntervalSince(trip.started)) {
                seconds = 4
            } else if trip.stage == .ending && screen.reading.battery?.connected == false {
                seconds = 180
            } else if trip.stage == .ending && popover?.isShown == true {
                seconds = 15
            } else {
                seconds = 60
            }
        } else if popover?.isShown == true {
            seconds = 20
        } else if powerSource == nil {
            seconds = 120
        } else if let interval = screen.passiveSampleInterval {
            seconds = interval
            temperatureOnly = true
        } else {
            return
        }
        let next = Timer(
            timeInterval: seconds, target: self, selector: #selector(tick), userInfo: nil, repeats: false)
        next.tolerance = seconds * 0.15
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    @objc private func tick() { submit(temperatureOnly ? .sample : .event(.refresh)) }

    // A slow system report must never delay a disconnect or a recovery.
    // Only a user-visible panel can start a report. Neither timers nor the
    // charger controller call this path.
    private func refreshHealth(force: Bool = false) {
        guard mode != .demo else {
            health = Demo.health
            return
        }
        guard !readingHealth, force || health.needsRefresh(at: Date()) else { return }
        readingHealth = true
        health = .unavailable(.loading)
        Task {
            let report = await Task.detached(priority: .utility) { HealthReader.read() }.value
            health = report
            readingHealth = false
        }
    }

    func submit(_ action: Action) {
        switch action {
        case .health:
            refreshHealth()
            return
        case .refreshPanel:
            refreshHealth(force: true)
            submit(.event(.refresh))
            return
        case .quit:
            NSApp.terminate(nil)
            return
        case .settings:
            if mode != .demo,
                let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")
            {
                popover?.performClose(nil)
                NSWorkspace.shared.open(url)
            }
            return
        case .sample:
            if consuming { return }
        case .event(.refresh):
            if case .event(.refresh) = queue.last { return }
        case .event(.launch), .event(.wake), .event(.disconnected): break
        default:
            guard !busy else { return }
            busy = true
        }
        queue.append(action)
        guard !consuming else { return }
        consuming = true
        Task {
            while !queue.isEmpty {
                let action = queue.removeFirst()
                let result = await worker.run(action, previous: screen)
                if mode != .demo, (screen.reading.battery == nil) != (result.reading.battery == nil) {
                    // Recheck the independent health source when the power snapshot disappears or returns.
                    health = .unavailable(.loading)
                    if popover?.isShown == true { refreshHealth() }
                }
                screen = result
                lastBattery = result.reading.battery
                updateIcon()
                if case .event(.launch) = action {
                    if mode == .demo { presentDemoWhenReady() }
                    if mode == .inspectOnly {
                        let status = "ChargeCare · 隔离只读已启动。点击菜单栏圆圈叶片查看读数与兼容性。\n"
                        try? FileHandle.standardOutput.write(contentsOf: Data(status.utf8))
                    }
                }
            }
            busy = false
            consuming = false
            scheduleRefresh()
            if finishing { finishQuit() }
        }
    }

    private func updateIcon() {
        guard let button = item.button else { return }
        let failed =
            screen.warning != nil || screen.locked || screen.state.trip?.interrupted == true
            || (screen.state.trip != nil && !screen.authorized)
        let symbol =
            failed
            ? "exclamationmark.triangle"
            : screen.heatWarning
                ? "thermometer.high"
                : mode == .demo
                    ? "play.circle"
                    : mode == .inspectOnly ? "leaf.circle" : screen.state.trip == nil ? "leaf" : "paperplane.fill"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "ChargeCare")
        image?.isTemplate = true
        button.image = image ?? NSImage(systemSymbolName: "leaf", accessibilityDescription: "ChargeCare")
        let show = screen.state.showTemperature == true || screen.heatWarning
        item.length = show ? NSStatusItem.variableLength : NSStatusItem.squareLength
        button.imagePosition = show ? .imageLeading : .imageOnly
        button.title = show ? " " + screen.reading.temperature.label : ""
        let level = screen.reading.battery.map { "\($0.percent)%" } ?? "未知"
        let phase =
            mode == .inspectOnly
            ? "隔离只读" : screen.state.trip == nil ? "日常" : screen.state.trip?.stage == .ending ? "恢复核对" : "这次充满"
        let temperature = screen.reading.temperature.label
        let heat = screen.heatWarning ? "电池偏热，请保持通风 · " : ""
        button.toolTip =
            "ChargeCare · \(level) · \(heat)电池温度 \(temperature) · \(screen.warning ?? screen.reading.block ?? phase)"
        button.setAccessibilityValue(button.toolTip)
    }

    private func presentDemoWhenReady() {
        Task {
            // Menu extras can attach to their window after didFinishLaunching.
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(100))
                if item.button?.window?.isVisible == true && item.button?.bounds.isEmpty == false { break }
            }
            if popover == nil { togglePanel() }
        }
    }

    @objc private func togglePanel() {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = item.button else { return }
        refreshHealth()
        let popover = NSPopover()
        popover.delegate = self
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let host = NSHostingController(rootView: LivePanel(app: self))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        self.popover = popover
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        submit(.event(.refresh))
    }

    func popoverDidClose(_ notification: Notification) {
        popover = nil
        scheduleRefresh()
    }

    func popoverDidShow(_ notification: Notification) {
        if mode == .demo, let panel = popover {
            print("ChargeCare 模拟面板已显示，尺寸 \(panel.contentSize)。仅使用内存样例。")
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard mode == .standard && (busy || screen.state.trip != nil || consuming) else { return .terminateNow }
        if finishing { return .terminateLater }
        finishing = true
        // Quitting is not the same as cancelling. Let queued operations settle,
        // then offer to keep monitoring. Never send a setter on termination.
        if !consuming { Task { @MainActor in self.finishQuit() } }
        return .terminateLater
    }

    private func finishQuit() {
        finishing = false
        var quit = true
        if let trip = screen.state.trip {
            let alert = NSAlert()
            alert.messageText = "原上限仍待核对"
            alert.informativeText = "原值为 \(trip.original)%。退出不会取消。离线期间可能漏过拔插，重新打开后请核对；如需立即恢复，请继续运行并取消。"
            alert.addButton(withTitle: "继续运行")
            alert.addButton(withTitle: "仍要退出")
            quit = alert.runModal() == .alertSecondButtonReturn
        }
        NSApp.reply(toApplicationShouldTerminate: quit)
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        if instanceLock >= 0 { close(instanceLock) }
    }
}

private struct LivePanel: View {
    @ObservedObject var app: MenuApp
    var body: some View {
        Panel(screen: app.screen, mode: app.mode, busy: app.busy, health: app.health, act: app.submit)
    }
}
