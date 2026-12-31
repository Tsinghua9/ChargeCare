import Foundation
import Testing

@testable import ChargeCore
@testable import NativePower

private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

private final class Memory: JournalStore {
    var state = Journal(enabled: true)
    var failSave = false
    var failLoad = false
    func load() throws -> Journal {
        if failLoad { throw ChargeError("读取失败") }
        return state
    }
    func save(_ value: Journal) throws {
        if failSave { throw ChargeError("磁盘已满") }
        state = value
    }
}

private final class Fake: PowerPort {
    let memory = Memory()
    var level = 80
    var cable = true
    var realAC: Bool?
    var charging: Bool?
    var systemLimitStatus: LimitStatus?
    var full = false
    var requiredConsent: String?
    var cableKnown = true
    var temperature = BatteryTemperature.unavailable("missing")
    var cap = 80
    var mode: UInt64 = 1
    var available = [80, 85, 90, 95, 100]
    var heat: Battery.Heat = .normal
    var mockFault: ChargeError?
    var silent = false
    var noBattery = false
    var badRead = false
    var enforcement: Enforcement?
    var noWriter = false
    var failReadAfterWrite = false
    var beforeWrite: [Journal] = []
    var changes: [Change] = []
    var app: Controller { Controller(port: self, store: memory) }

    func read() -> Reading {
        let b = Battery(
            percent: level, connected: cable, charging: charging ?? (cable && level < cap),
            full: full, heat: heat, onAC: realAC, connectionVerified: cableKnown)
        let p = Policy(limit: cap, mode: mode, options: available, hasWriter: !noWriter)
        return Reading(
            battery: noBattery ? nil : b, policy: badRead ? nil : p,
            enforcement: enforcement ?? (mode == 1 ? .limit(cap) : .absent), temperature: temperature,
            systemLimitStatus: systemLimitStatus)
    }

    func apply(_ change: Change, expecting prior: Reading) throws {
        beforeWrite.append(memory.state)
        changes.append(change)
        if let mockFault { throw mockFault }
        if silent { return }
        switch change {
        case .fullOnce:
            mode = 3
            cap = 100
        case .setLimit(let value):
            mode = 1
            cap = value
        }
        if failReadAfterWrite { badRead = true }
    }
}

@Test("日常改档后即使 IOPS 不变，刷新也重读系统界面状态且不重复写入")
func refreshLimitStatus() {
    let port = Fake()
    port.charging = false
    port.systemLimitStatus = .reached
    let app = port.app
    let initial = app.handle(.launch, now: start)
    let raised = app.handle(.setLimit(85), now: start)
    #expect(raised.receipt == .verified && raised.pendingDaily == nil)
    #expect(raised.chargeHeadline == nil)
    port.systemLimitStatus = .charging
    let updated = app.handle(.refresh, now: start.addingTimeInterval(16))
    #expect(initial.reading.battery == updated.reading.battery)
    #expect(updated.chargeHeadline == "正在充电至 85% 上限")
    #expect(updated.powerDescription.contains("尚未报告充电"))
    port.systemLimitStatus = .reached
    let restored = app.handle(.setLimit(80), now: start.addingTimeInterval(17))
    #expect(restored.chargeHeadline == initial.chargeHeadline)
    #expect(restored.powerDescription == initial.powerDescription)
    #expect(port.changes == [.setLimit(85), .setLimit(80)])
    #expect(port.memory.state == Journal(enabled: true))
}

@Test("接线不变也能更新供电来源，拔电、接线不明、重新接电均不沿用上一次状态")
func powerSourceTransitions() {
    let port = Fake()
    port.systemLimitStatus = .reached
    let app = port.app
    let initial = app.handle(.launch)
    #expect(initial.powerDescription == "已接电 · 外部供电 · 未充电")
    port.realAC = false
    let onBattery = app.handle(.refresh)
    #expect(onBattery.chargeHeadline == nil)
    #expect(onBattery.powerDescription == "已接电 · 电池供电 · 未充电")
    port.cable = false
    #expect(app.handle(.disconnected).powerDescription == "未接电 · 电池供电 · 未充电")
    port.cableKnown = false
    #expect(app.handle(.refresh).powerDescription == "接线未知 · 电池供电 · 未充电")
    port.cableKnown = true
    port.cable = true
    port.realAC = true
    let restored = app.handle(.refresh)
    #expect(restored.chargeHeadline == initial.chargeHeadline)
    #expect(restored.powerDescription == initial.powerDescription)
    #expect(port.changes.isEmpty)
}

@Test("每档原值先保存，充满时不恢复，拔电恢复设定，接电再核对", arguments: Policy.daily)
func fullTrip(original: Int) {
    let port = Fake()
    port.cap = original
    port.level = original
    let app = port.app
    let charging = app.handle(.topUp)
    #expect(charging.state.trip?.stage == .active)
    #expect(port.beforeWrite.first?.trip?.original == original)
    #expect(port.beforeWrite.first?.trip?.stage == .starting)
    #expect(charging.reading.policy?.limit == 100)
    port.level = 100
    port.full = true
    app.handle(.topUp)
    app.handle(.refresh)
    app.handle(.setLimit(95))
    #expect(port.changes == [.fullOnce])
    port.cable = false
    let offline = app.handle(.refresh)
    #expect(offline.reading.battery?.percent == 100)
    #expect(offline.reading.policy?.limit == original)
    #expect(offline.state.trip?.stage == .ending)
    port.level = 43
    port.full = false
    port.cable = true
    let back = app.handle(.refresh)
    #expect(back.state.trip == nil)
    #expect(back.reading.policy?.limit == original)
    #expect(back.warning == nil)
    #expect(port.changes == [.fullOnce, .setLimit(original)])
}

@Test("只读默认不写，授权操作本身不写，锁定禁止写入")
func lockedByDefault() {
    let p = Fake()
    p.memory.state = Journal()
    let app = p.app
    for e in [Event.launch, .topUp, .cancel, .setLimit(85), .wake, .refresh, .allow] { app.handle(e) }
    #expect(p.changes.isEmpty)
    app.handle(.setLimit(85))
    app.handle(.lock)
    app.handle(.topUp)
    #expect(p.changes == [.setLimit(85)])
}

@Test("修改日常档后恢复修改后的值，拒绝无效档和永久 100%")
func limits() {
    let p = Fake()
    let app = p.app
    for n in [0, 79, 80, 83, 100, 101, 90] { app.handle(.setLimit(n)) }
    #expect(p.changes == [.setLimit(90)])
    app.handle(.topUp)
    app.handle(.cancel)
    #expect(p.changes == [.setLimit(90), .fullOnce, .setLimit(90)])
    #expect(p.memory.state.trip == nil)
}

@Test("未满提前拔电，连续的拔插事件不会丢失")
func transientDisconnect() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.level = 89
    let back = app.handle(.disconnected)  // AC already back by the time this event runs
    #expect(back.state.trip == nil)
    #expect(p.cap == 80)
    #expect(p.level == 89)
}

@Test("接电时唤醒或重启提示核对，既不重发也不静默恢复", arguments: [Event.wake, .launch])
func interruption(event: Event) {
    let p = Fake()
    let live = p.app
    live.handle(.topUp)
    let after = event == .launch ? p.app : live
    let resumed = after.handle(event)
    #expect(resumed.state.trip?.interrupted == true)
    #expect(after.handle(.refresh).state.trip?.stage == .active)
    #expect(p.changes == [.fullOnce])
    #expect(after.handle(.acknowledgeGap).state.trip?.interrupted == false)
    p.cable = false
    after.handle(.disconnected)
    #expect(p.changes == [.fullOnce, .setLimit(80)])
}

@Test("进程中断于意图落盘和确认之间，绝不自动接管外部覆盖")
func crashBetweenWrites() {
    let p = Fake()
    p.memory.state.trip = Trip(original: 95, started: start)
    p.cap = 100
    p.mode = 3
    let app = p.app
    let after = app.handle(.launch, now: start)
    #expect(after.warning != nil && after.state.trip?.original == 95)
    #expect(p.changes.isEmpty)
    #expect(app.handle(.cancel, now: start).state.trip == nil)
    #expect(p.changes == [.setLimit(95)])
}

@Test("拔电时权限不足，不轮询重写，重启与接电后有限重试")
func offlineFailure() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.cable = false
    p.mockFault = ChargeError("权限不足")
    let failed = app.handle(.refresh)
    #expect(failed.warning != nil)
    #expect(failed.note == nil)
    for _ in 0..<10 { app.handle(.refresh) }
    let reboot = p.app
    reboot.handle(.launch)
    #expect(p.changes.count == 2)
    p.mockFault = nil
    p.cable = true
    let back = reboot.handle(.refresh)
    #expect(back.state.trip == nil)
    #expect(back.warning == nil)
    #expect(p.changes == [.fullOnce, .setLimit(80), .setLimit(80)])
}

@Test("拔电时暂时读不到策略，接电后继续核对")
func noPolicyDuringTrip() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.cable = false
    p.badRead = true
    let missing = app.handle(.refresh)
    #expect(missing.state.trip?.stage == .ending)
    #expect(missing.warning != nil)
    #expect(p.changes.count == 1)
    p.cable = true
    p.badRead = false
    #expect(app.handle(.refresh).state.trip == nil)
    #expect(p.cap == 80)
}

@Test("其他控制器设置新上限时保留新值")
func conflict() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.mode = 1
    p.cap = 90
    let other = app.handle(.cancel)
    #expect(other.warning != nil)
    #expect(other.state.trip?.conflict == true)
    #expect(other.state.trip?.original == 80)
    #expect(app.handle(.keepCurrent).state.trip == nil)
    #expect(p.changes == [.fullOnce])
    #expect(p.cap == 90)
}

@Test("读到系统自动恢复时不重复写入")
func alreadyRestored() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.mode = 1
    p.cap = 80
    #expect(app.handle(.refresh).state.trip == nil)
    #expect(p.changes == [.fullOnce])
}

@Test("普通校准或外部 100% 不触发写入")
func outsideOverride() {
    let p = Fake()
    p.mode = 3
    p.cap = 100
    let app = p.app
    for e in [Event.launch, .topUp, .disconnected, .wake, .cancel, .refresh] { app.handle(e) }
    #expect(p.changes.isEmpty)
}

@Test("策略异常、未接电、热压力和权限都阻止发起")
func unsupported() {
    for configure: (Fake) -> Void in [
        { $0.cable = false }, { $0.noBattery = true }, { $0.heat = .critical },
        { $0.badRead = true }, { $0.heat = .serious }, { $0.level = 100 },
        { $0.full = true }, { $0.noWriter = true }, { $0.mode = 99 },
        { $0.available = [80] }, { $0.available = [100] }, { $0.realAC = false },
    ] {
        let p = Fake()
        configure(p)
        p.app.handle(.topUp)
        #expect(p.changes.isEmpty)
        #expect(p.memory.state.trip == nil)
    }
}

@Test("无法保存或读取记录就不发起写操作")
func persistenceFailures() {
    for load in [true, false] {
        let p = Fake()
        p.memory.failSave = !load
        p.memory.failLoad = load
        let result = p.app.handle(.topUp)
        #expect(result.locked)
        #expect(result.warning != nil)
        #expect(p.changes.isEmpty)
    }
}

@Test("预检失败不接管其他会话，写入被拒绝不报成功")
func refused() {
    let p = Fake()
    let app = p.app
    p.mockFault = ChargeError("策略已变", notSent: true)
    #expect(app.handle(.topUp).state.trip == nil)
    p.mockFault = ChargeError("权限不足")
    let limit = app.handle(.setLimit(85))
    #expect(limit.warning != nil && limit.note == nil)
    let sent = app.handle(.topUp)
    #expect(sent.warning != nil && sent.note == nil)
    #expect(sent.state.trip?.stage == .ending)
    #expect(p.cap == 80)
}

@Test("未读回目标时不报成功，避免重复发起，允许异步生效")
func delayedReadback() {
    let p = Fake()
    let app = p.app
    p.silent = true
    let pending = app.handle(.topUp, now: start)
    #expect(pending.state.trip?.stage == .starting)
    #expect(pending.note == nil)
    app.handle(.topUp, now: start.addingTimeInterval(10))
    #expect(p.changes == [.fullOnce])
    p.mode = 3
    p.cap = 100
    #expect(app.handle(.refresh, now: start.addingTimeInterval(20)).state.trip?.stage == .active)
    let fail = app.handle(.cancel, now: start.addingTimeInterval(25))
    #expect(fail.warning != nil && fail.note == nil)
    #expect(fail.state.trip?.stage == .ending)
    p.silent = false
    #expect(app.handle(.cancel, now: start.addingTimeInterval(30)).state.trip == nil)
}

@Test("回读中断，记录保留到重新确认")
func lostRead() {
    let p = Fake()
    let app = p.app
    p.failReadAfterWrite = true
    let pending = app.handle(.topUp)
    #expect(pending.warning != nil && pending.note == nil)
    #expect(pending.state.trip?.original == 80)
    p.badRead = false
    p.failReadAfterWrite = false
    #expect(app.handle(.cancel).state.trip == nil)
    #expect(p.cap == 80)
}

@Test("恢复目标不在可选档位，拒绝猜测默认值")
func missingChoice() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.available = [85, 90, 95, 100]
    let result = app.handle(.cancel)
    #expect(result.state.trip?.original == 80 && result.warning != nil)
    #expect(p.changes == [.fullOnce])
}

@Test("满电保持不依赖墙钟，长时间接电和时间回拨不结束请求", arguments: [-1.0, 43200.0, 172800.0])
func timeout(seconds: Double) {
    let p = Fake()
    let app = p.app
    app.handle(.topUp, now: start)
    p.level = 100
    p.full = true
    #expect(app.handle(.refresh, now: start.addingTimeInterval(seconds)).state.trip?.stage == .active)
    #expect(p.cap == 100 && p.changes == [.fullOnce])
}

@Test("生效策略延迟时保留原值，直到设置和策略都吻合")
func enforcementLag() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.enforcement = .absent
    let after = app.handle(.cancel)
    #expect(after.state.trip?.stage == .ending)
    #expect(after.note == nil)
    #expect(after.warning != nil)
    p.enforcement = .limit(80)
    let verified = app.handle(.refresh)
    #expect(verified.state.trip == nil && verified.warning == nil)
    #expect(p.changes.count == 2)
}

@Test("生效策略不明或有分歧时无法发起充满", arguments: [Enforcement.unknown, .absent, .conflict, .limit(85)])
func inconsistent(_ enforcement: Enforcement) {
    let p = Fake()
    p.enforcement = enforcement
    p.app.handle(.topUp)
    #expect(p.changes.isEmpty)
}

@Test("临时阶段有其他策略时不擅自覆盖，用户可放弃跟踪")
func anotherController() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.enforcement = .limit(95)
    #expect(app.handle(.cancel).warning != nil)
    #expect(app.handle(.keepCurrent).state.trip == nil)
    #expect(p.changes == [.fullOnce])
}

@Test("设置写入没有效果时不显示成功，允许延迟的系统读数")
func noEffect() {
    let p = Fake()
    let app = p.app
    p.silent = true
    let limit = app.handle(.setLimit(90), now: start)
    #expect(limit.note == nil && limit.warning != nil)
    app.handle(.refresh, now: start.addingTimeInterval(61))
    app.handle(.topUp, now: start.addingTimeInterval(62))
    let stale = app.handle(.refresh, now: start.addingTimeInterval(122))
    #expect(stale.warning != nil && stale.state.trip?.original == 80 && stale.note == nil)
}

@Test("在恢复意图落盘前磁盘失败时不写，之前的会话可在重开后处理")
func diskFailureBeforeRecovery() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.memory.failSave = true
    let stopped = app.handle(.disconnected)
    #expect(stopped.locked && stopped.warning != nil)
    #expect(p.changes == [.fullOnce])
    p.memory.failSave = false
    let restarted = p.app
    #expect(restarted.handle(.launch).state.trip?.interrupted == true)
    #expect(restarted.handle(.cancel).state.trip == nil)
    #expect(p.cap == 80)
}

@Test("取消遇到延迟的充满回执时不丢失恢复意图")
func cancelDuringStart() {
    let p = Fake()
    p.silent = true
    let app = p.app
    app.handle(.topUp, now: start)
    #expect(app.handle(.cancel, now: start).state.trip?.stage == .ending)
    p.mode = 3
    p.cap = 100
    p.silent = false
    app.handle(.refresh, now: start.addingTimeInterval(5))
    #expect(p.cap == 80 && p.memory.state.trip == nil)
}

@Test("真实 JSON 文件在三次进程重建中保留状态，只对模拟电源执行")
func diskRoundtrip() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appending(path: "state.json")
    let p = Fake()
    p.cap = 90
    let first = Controller(port: p, store: DiskJournal(at: path))
    first.handle(.allow)
    first.handle(.topUp)
    #expect(try DiskJournal(at: path).load().trip?.original == 90)
    p.cable = false
    let second = Controller(port: p, store: DiskJournal(at: path))
    #expect(second.handle(.launch).state.trip?.stage == .ending)
    #expect(p.cap == 90)
    p.cable = true
    let third = Controller(port: p, store: DiskJournal(at: path))
    #expect(third.handle(.launch).state.trip == nil)
    #expect(try DiskJournal(at: path).load() == Journal(enabled: true))
    #expect(p.changes == [.fullOnce, .setLimit(90)])
}

@Test("损坏 JSON 或伪造无效原上限时拒绝写入")
func invalidDisk() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appending(path: "state.json")
    let p = Fake()
    let bogus = Journal(enabled: true, trip: Trip(original: 1, started: start))
    for data in [Data("bad".utf8), try JSONEncoder().encode(bogus)] {
        try data.write(to: path)
        let result = Controller(port: p, store: DiskJournal(at: path)).handle(.launch)
        #expect(result.locked && result.warning != nil)
    }
    #expect(p.changes.isEmpty)
}

@Test("只有探测过的机型、系统构建号和架构可以进入专用后端")
func hostGate() {
    #expect(
        MacProfile(model: "Mac15,6", build: "26C91", arm: true, chip: "Apple M3 Pro", firmware: "20457.61.4")
            .recognized)
    #expect(
        !MacProfile(model: "Mac15,7", build: "26C91", arm: true, chip: "Apple M3 Pro", firmware: "20457.61.4")
            .recognized)
    #expect(
        !MacProfile(model: "Mac15,6", build: "26C92", arm: true, chip: "Apple M3 Pro", firmware: "20457.61.4")
            .recognized)
    #expect(
        !MacProfile(model: "Mac15,6", build: "26C91", arm: false, chip: "Apple M3 Pro", firmware: "20457.61.4")
            .recognized)
}

@Test("pmset 只读输出兼容重复策略，拒绝限制、冲突和格式变化")
func parseLimits() {
    let a =
        "{Terminated=0;chargeSocLimitReason=manualChargeLimit;chargeSocLimitSoc=80;chargeSocLimitNoChargeToFull=0;}"
    func parse(_ line: String) -> Enforcement {
        NativePower.parsePolicy(Data("Battery level limits:\n(\(line))".utf8))
    }
    #expect(parse(a + "," + a) == .limit(80))
    #expect(parse(a + "," + a.replacingOccurrences(of: "80", with: "90")) == .conflict)
    #expect(parse(a.replacingOccurrences(of: "ToFull=0", with: "ToFull=1")) == .conflict)
    #expect(parse(a.replacingOccurrences(of: "Terminated=0", with: "Terminated=1")) == .absent)
    #expect(parse(a.replacingOccurrences(of: "manualChargeLimit", with: "other")) == .conflict)
    #expect(parse("broken") == .unknown)
    #expect(NativePower.parsePolicy(Data("No battery level limits set\n".utf8)) == .absent)
    #expect(NativePower.parsePolicy(Data()) == .unknown)
}

@Test("日常档位的设定和策略分批读回，核对完成才清除警告")
func delayedDaily() {
    let p = Fake()
    let app = p.app
    p.enforcement = .limit(80)
    let request = app.handle(.setLimit(85), now: start)
    #expect(request.pendingDaily == 85)
    #expect(request.warning != nil && request.note == nil)
    app.handle(.topUp, now: start.addingTimeInterval(3))
    p.enforcement = .limit(85)
    let verified = app.handle(.refresh, now: start.addingTimeInterval(6))
    #expect(verified.pendingDaily == nil && verified.warning == nil)
    #expect(verified.note != nil)
    #expect(p.changes == [.setLimit(85)])
}

@Test("日常档位读回超时后停止追踪，没有后台重复写入")
func dailyTimeout() {
    let p = Fake()
    let app = p.app
    p.silent = true
    app.handle(.setLimit(90), now: start)
    let expired = app.handle(.refresh, now: start.addingTimeInterval(61))
    #expect(expired.pendingDaily == nil && expired.warning != nil)
    #expect(expired.note == nil && p.cap == 80)
    #expect(p.changes == [.setLimit(90)])
}

@Test("升级后不沿用旧同意，权限确认本身不写，授权只对匹配的配置有效")
func consentScope() {
    let p = Fake()
    p.requiredConsent = "test/firmware-a"
    let app = p.app
    #expect(!app.handle(.topUp).authorized)
    #expect(app.handle(.allow).authorized)
    #expect(p.changes.isEmpty)
    app.handle(.topUp)
    p.requiredConsent = "test/firmware-b"
    p.cable = false
    let restart = p.app
    let prompted = restart.handle(.launch)
    #expect(!prompted.authorized && prompted.state.trip?.original == 80)
    #expect(prompted.warning != nil && p.changes == [.fullOnce])
    restart.handle(.allow)
    #expect(p.changes == [.fullOnce])
    restart.handle(.cancel)
    #expect(p.changes == [.fullOnce, .setLimit(80)])
}

@Test("系统已接受、设定读回和实际策略分开显示，迟来的原策略不算已放开")
func receipts() {
    let p = Fake()
    p.silent = true
    let app = p.app
    #expect(app.handle(.topUp, now: start).receipt == .accepted)
    p.cap = 100
    p.mode = 3
    p.enforcement = .limit(80)
    let busy = app.handle(.refresh, now: start)
    #expect(busy.receipt == .setting && busy.state.trip?.stage == .starting)
    p.enforcement = .absent
    let released = app.handle(.refresh, now: start)
    #expect(released.receipt == .setting && released.state.trip?.stage == .active)
    p.enforcement = .limit(100)
    #expect(app.handle(.refresh).receipt == .verified)
    #expect(p.changes == [.fullOnce])
}

@Test("请求已发送但权限结果未知时，不能把另一个 100% 当成本次成功")
func unknownOutcome() {
    let p = Fake()
    p.mockFault = ChargeError("权限不足")
    let app = p.app
    let result = app.handle(.topUp)
    #expect(result.receipt == .sent && result.warning != nil)
    p.mockFault = nil
    p.mode = 3
    p.cap = 100
    let delayed = app.handle(.disconnected)
    #expect(delayed.warning != nil && delayed.state.trip != nil)
    #expect(p.changes == [.fullOnce])
}

@Test("超时后仍保留取消意图，延迟到达的覆盖可以恢复")
func lateAcknowledgement() {
    let p = Fake()
    let app = p.app
    p.silent = true
    app.handle(.topUp, now: start)
    p.cable = false
    app.handle(.disconnected, now: start.addingTimeInterval(70))
    p.cable = true
    p.cap = 100
    p.mode = 3
    p.silent = false
    let restored = p.app.handle(.launch, now: start.addingTimeInterval(100))
    #expect(restored.receipt == .verified && restored.state.trip == nil)
    #expect(p.changes == [.fullOnce, .setLimit(80)])
}

@Test("供电来源变化和连接字段缺失不能冒充拔线")
func noFalseDisconnect() {
    let p = Fake()
    let app = p.app
    p.cableKnown = false
    app.handle(.topUp)
    #expect(p.changes.isEmpty)
    p.cableKnown = true
    app.handle(.topUp)
    p.realAC = false
    #expect(app.handle(.refresh).state.trip?.stage == .active)
    p.cableKnown = false
    p.cable = false
    #expect(app.handle(.wake).warning != nil)
    #expect(p.changes == [.fullOnce])
    p.cableKnown = true
    app.handle(.refresh)
    #expect(p.cap == 80)
}

@Test("外部改档后又出现相同临时值，刷新不自动接管")
func stickyConflict() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.cap = 85
    p.mode = 1
    app.handle(.refresh)
    p.cap = 100
    p.mode = 3
    p.cable = false
    let result = p.app.handle(.launch)
    #expect(result.state.trip?.conflict == true)
    #expect(p.changes == [.fullOnce])
}

@Test("禁止擅改其他控制器的覆盖或冲突策略")
func noExternalDailyWrite() {
    for bad in [Enforcement.unknown, .absent, .conflict, .limit(90)] {
        let p = Fake()
        p.enforcement = bad
        p.app.handle(.setLimit(85))
        #expect(p.changes.isEmpty)
    }
    let p = Fake()
    p.mode = 3
    p.cap = 100
    p.app.handle(.setLimit(85))
    #expect(p.changes.isEmpty)
}

@Test("偏热提醒与暂缓发起可独立关闭，采样不下发控制")
func temperatureControls() {
    let p = Fake()
    let app = p.app
    let hot = BatteryTemperature.measured(celsius: 43, source: .demo, sample: start)
    p.temperature = hot
    let screen = app.handle(.deferHot(true), now: start)
    #expect(screen.topUpBlock != nil && !screen.heatWarning)
    app.handle(.topUp, now: start)
    #expect(p.changes.isEmpty)
    let later = start.addingTimeInterval(45)
    p.temperature = .measured(celsius: 43, source: .demo, sample: later)
    let alert = app.sample(p.temperature, on: screen, now: later)
    #expect(alert.heatWarning && p.changes.isEmpty)
    let off = app.handle(.alerts(false), now: later)
    #expect(!off.heatWarning && off.topUpBlock != nil)
    app.handle(.deferHot(false), now: later)
    app.handle(.topUp, now: later)
    app.handle(.alerts(true), now: later)
    app.handle(.refresh, now: later)
    #expect(p.changes == [.fullOnce])
}

@Test("旧版磁盘记录只读迁移，不继承控制授权或丢失原值")
func migrateV1() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: "state.json")
    let before = Data(#"{"enabled":true,"version":1}"#.utf8)
    try before.write(to: url)
    let disk = DiskJournal(at: url)
    #expect(try disk.load().enabled == false)
    #expect(try Data(contentsOf: url) == before)
    var prior = Journal(enabled: true, trip: Trip(original: 85, started: start))
    prior.version = 1
    prior.trip?.sawOverride = true
    prior.trip?.stage = .active
    try JSONEncoder().encode(prior).write(to: url)
    let p = Fake()
    p.requiredConsent = "new-backend"
    p.cable = false
    p.mode = 3
    p.cap = 100
    let state = Controller(port: p, store: disk).handle(.launch)
    #expect(state.state.version == 2 && state.state.trip?.original == 85)
    #expect(!state.authorized && p.changes.isEmpty)
}

@Test("选择偏热暂缓时，温度缺失明确阻止新请求，不影响取消")
func missingSensor() {
    let p = Fake()
    let app = p.app
    let sample = app.handle(.deferHot(true))
    #expect(sample.topUpBlock != nil)
    app.handle(.topUp)
    #expect(p.changes.isEmpty)
    app.handle(.deferHot(false))
    app.handle(.topUp)
    app.handle(.deferHot(true))
    app.handle(.cancel)
    #expect(p.changes == [.fullOnce, .setLimit(80)])
}

@Test("停用时仅更新显示偏好，绝不发送写请求")
func monitorPreferences() {
    let p = Fake()
    p.memory.state = Journal()
    let app = p.app
    app.handle(.menuTemperature(true))
    app.handle(.alerts(false))
    app.handle(.deferHot(true))
    let view = p.app.handle(.launch)
    #expect(!view.authorized && view.state.showTemperature == true)
    #expect(!view.state.alertsEnabled && view.state.deferEnabled)
    #expect(p.changes.isEmpty)
}

@Test("恢复请求被拒绝后证据保留，换电源也不能绕过策略冲突")
func retrySafety() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.cable = false
    p.mockFault = ChargeError("状态变化", notSent: true)
    #expect(app.handle(.disconnected).receipt == .rejected)
    p.cable = true
    p.mockFault = nil
    p.enforcement = .conflict
    let restarted = p.app
    #expect(restarted.handle(.launch).state.trip?.conflict == true)
    p.enforcement = nil
    #expect(restarted.handle(.refresh).warning != nil)
    #expect(p.changes.count == 2)
    #expect(restarted.handle(.cancel).state.trip == nil)
    #expect(p.changes.count == 3 && p.cap == 80)
}

@Test("已确认恢复后反复拔插、取消、唤醒与重开不会重复写")
func noReplay() {
    for original in Policy.daily {
        let p = Fake()
        p.cap = original
        let app = p.app
        app.handle(.topUp)
        p.cable = false
        app.handle(.disconnected)
        for _ in 0..<5 { app.handle(.cancel) }
        p.cable = true
        #expect(app.handle(.refresh).state.trip == nil)
        for event in [Event.disconnected, .refresh, .launch, .cancel, .wake, .cancel] {
            #expect(p.app.handle(event).state.trip == nil)
        }
        #expect(p.changes == [.fullOnce, .setLimit(original)])
    }
}

@Test("系统提前结束临时覆盖时告知用户，不声称仍在维持充满")
func userEndedOverride() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.cap = 80
    p.mode = 1
    p.level = 100
    p.full = true
    let result = app.handle(.refresh)
    #expect(result.state.trip == nil && result.warning != nil)
    #expect(result.note == nil && p.changes == [.fullOnce])
}

@Test("恢复读回意外失联，不因接电未变而丢弃恢复记录")
func disconnectedReadback() {
    let p = Fake()
    let app = p.app
    app.handle(.topUp)
    p.failReadAfterWrite = true
    let result = app.handle(.cancel)
    #expect(result.warning != nil && result.state.trip?.restoreAccepted == true)
    p.badRead = false
    #expect(p.app.handle(.launch).state.trip == nil)
    #expect(p.changes == [.fullOnce, .setLimit(80)])
}

@Test("日常上限仅能写入四个受支持的档位，额外返回值也不会下发或取整")
func unsupportedLevelDoesNotWrite() {
    let p = Fake()
    let app = p.app
    for value in 81...99 where !Policy.daily.contains(value) {
        app.handle(.setLimit(value))
    }
    p.available += [81, 82, 83]
    for value in [81, 82, 83] { app.handle(.setLimit(value)) }
    #expect(p.changes.isEmpty && p.cap == 80)
    app.handle(.setLimit(85))
    #expect(p.changes == [.setLimit(85)] && p.cap == 85)
}
