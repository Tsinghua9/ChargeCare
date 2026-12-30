import Foundation

/// Serialized by Worker. Only an explicit .topUp can start the temporary override.
package final class Controller {
    private let port: PowerPort
    private let store: JournalStore
    private var state: Journal
    private var locked = false
    private var note: String?
    private var notedLimit: Int?
    private var warning: String?
    private var pendingDaily: (value: Int, since: Date)?
    private var watch = HeatWatch()
    private var receipt: Receipt?
    private var authorized: Bool {
        state.enabled && !locked && state.consent == port.requiredConsent
    }

    package init(port: PowerPort, store: JournalStore) {
        self.port = port
        self.store = store
        do {
            state = try store.load()
            try state.validate()
        } catch {
            state = Journal()
            locked = true
            warning = "无法读取恢复记录，已锁定。请在系统电池设置中核对。"
        }
    }

    /// A temperature-only refresh cannot run recovery, launch pmset or mutate the journal.
    package func sample(_ temperature: BatteryTemperature, on old: Screen, now: Date = Date()) -> Screen {
        var result = old
        result.reading.temperature = temperature
        result.heatWarning = watch.observe(temperature, enabled: state.alertsEnabled, now: now)
        return result
    }

    @discardableResult
    package func handle(_ event: Event, now: Date = Date()) -> Screen {
        var reading = port.read()
        if reading.policy?.limit != notedLimit || reading.block != nil
            || (reading.battery?.connected == true && notedLimit.map { reading.enforcement != .limit($0) } == true)
        {
            note = nil
            if state.trip == nil && pendingDaily == nil { receipt = nil }
        }
        if !locked {
            do { try advance(event, now: now, reading: &reading) } catch {
                warning = error.localizedDescription
                note = nil
            }
        }
        var screen = Screen(reading: reading, state: state, note: note, warning: warning)
        screen.pendingDaily = pendingDaily?.value
        screen.locked = locked
        screen.authorized = authorized
        screen.receipt = locked ? nil : receipt
        screen.heatWarning = watch.observe(reading.temperature, enabled: state.alertsEnabled, now: now)
        return screen
    }

    // Persist intent before a side effect. A failed disk operation disarms all writes.
    private func commit(_ next: Journal) throws {
        guard state != next else { return }
        do {
            try store.save(next)
            state = next
        } catch {
            locked = true
            throw ChargeError("无法保存恢复记录，已停止控制。请在系统设置中核对上限。")
        }
    }

    private func remember(_ trip: Trip?) throws {
        var next = state
        next.trip = trip
        try commit(next)
    }

    private func advance(_ event: Event, now: Date, reading: inout Reading) throws {
        var next = state
        switch event {
        case .menuTemperature(let value):
            next.showTemperature = value
            try commit(next)
            return
        case .alerts(let value):
            next.heatAlerts = value
            try commit(next)
            return
        case .deferHot(let value):
            next.deferHotTopUp = value
            try commit(next)
            return
        case .allow:
            guard reading.block == nil else { return }
            next.enabled = true
            next.consent = port.requiredConsent
            try commit(next)
            warning = nil
            note = nil
            return
        case .keepCurrent where state.trip != nil:
            try remember(nil)
            warning = nil
            receipt = nil
            note = "已停止跟踪，请在系统设置中核对当前上限。"
            return
        case .lock where state.trip == nil:
            next.enabled = false
            next.consent = nil
            try commit(next)
            pendingDaily = nil
            warning = nil
            receipt = nil
            note = nil
            return
        default: break
        }
        if let trip = state.trip {
            try reconcile(trip, event: event, now: now, reading: &reading)
            return
        }
        guard authorized else { return }
        if pendingDaily != nil {
            checkDailyReadback(reading, now: now)
            return
        }
        guard let policy = reading.policy, reading.block == nil else { return }
        switch event {
        case .setLimit(let value):
            guard Policy.daily.contains(value), policy.options.contains(value), policy.limit != value else {
                return
            }
            if let block = reading.dailyBlock { throw ChargeError(block) }
            if let error = send(.setLimit(value), reading: &reading) { throw error }
            pendingDaily = (value, now)
            checkDailyReadback(reading, now: now)
        case .topUp:
            if let block = reading.topUpBlock(deferIfHot: state.deferEnabled) { throw ChargeError(block) }
            var trip = Trip(original: policy.limit, started: now)
            try remember(trip)
            if let error = send(.fullOnce, reading: &reading) {
                if error.notSent {
                    try remember(nil)
                } else {
                    trip.accepted = false
                    trip.stage = .ending
                    try remember(trip)
                }
                throw error
            }
            trip.accepted = true
            try remember(trip)
            warning = nil
            try reconcile(trip, event: .refresh, now: now, reading: &reading)
        default: break
        }
    }

    private func checkDailyReadback(_ reading: Reading, now: Date) {
        guard let (value, since) = pendingDaily else { return }
        let elapsed = now.timeIntervalSince(since)
        let matched = reading.block == nil && reading.policy?.isDaily == true && reading.policy?.limit == value
        if matched, let b = reading.battery, b.connectionVerified,
            !b.connected || reading.enforcement == .limit(value)
        {
            pendingDaily = nil
            warning = nil
            notedLimit = value
            receipt = b.connected ? .verified : .setting
            note = b.connected ? "已核对日常上限 \(value)%" : "已读回 \(value)% 设定，接电后请核对策略"
        } else {
            note = nil
            receipt = matched ? .setting : .accepted
            if elapsed < 0 || elapsed >= 60 {
                pendingDaily = nil
                warning = "未能核对 \(value)% 上限，请检查系统电池设置。"
            } else {
                warning = "尚未确认 \(value)% 上限，正在等待系统读回。"
            }
        }
    }

    private func send(_ action: Change, reading: inout Reading) -> ChargeError? {
        note = nil
        notedLimit = nil
        defer { reading = port.read() }
        do {
            try port.apply(action, expecting: reading)
            receipt = .accepted
            return nil
        } catch {
            let result = error as? ChargeError ?? ChargeError(error.localizedDescription)
            receipt = result.notSent ? .rejected : .sent
            return result
        }
    }

    // Never infer a cable change from elapsed time, a clock change, full charge,
    // sleep, or process absence. Explicitly surface blind intervals on AC.
    private func reconcile(_ previous: Trip, event: Event, now: Date, reading: inout Reading) throws {
        var trip = previous
        let age = now.timeIntervalSince(trip.started)
        let retry = event == .cancel
        let disconnected = reading.battery.map { $0.connectionVerified && !$0.connected } == true
        if retry || event == .disconnected || disconnected {
            trip.stage = .ending
            trip.interrupted = false
        } else if trip.stage != .ending {
            if event == .wake || event == .launch { trip.interrupted = true }
            if event == .acknowledgeGap { trip.interrupted = false }
        }
        if retry, reading.enforcement != .unknown, reading.block == nil { trip.conflict = false }
        try remember(trip)

        if trip.restoreRequested != nil {
            receipt = trip.restoreAccepted == true ? .accepted : trip.restoreAccepted == false ? .sent : .prepared
        } else if trip.restoreAccepted == false {
            receipt = .rejected
        } else {
            receipt = trip.accepted == true ? .accepted : trip.accepted == false ? .sent : .prepared
        }
        guard let policy = reading.policy, let battery = reading.battery,
            reading.block == nil, battery.connectionVerified, policy.options.contains(trip.original)
        else {
            if reading.enforcement == .conflict {
                trip.conflict = true
                try remember(trip)
            }
            throw ChargeError("原上限 \(trip.original)% 待核对，暂不写入。\(reading.block ?? "连接或可选档位不明确。")")
        }
        if policy.isDaily {
            if policy.limit != trip.original {
                trip.conflict = true
                try remember(trip)
                receipt = nil
                throw ChargeError("外部上限已改为 \(policy.limit)%，保留新设定。原值 \(trip.original)%，可停止跟踪。")
            }
            // Receipt may be delayed for an arbitrary time. A timeout is NOT
            // evidence that an unobserved override never happened.
            if !trip.sawOverride {
                if age < 0 || age >= 60 {
                    throw ChargeError("未读回临时设定，保留 \(trip.original)% 记录。请核对系统设置，确认无误后可停止跟踪。")
                }
                if trip.accepted != true { throw ChargeError("请求结果不确定，已保留原上限。请核对系统设置。") }
                return
            }
            trip.stage = .ending
            try remember(trip)
            receipt = .setting
            guard battery.connected else {
                warning = nil
                return
            }
            guard reading.enforcement == .limit(trip.original) else {
                throw ChargeError("已读回原设定，仍在核对接电后的策略。")
            }
            try finish(trip, unexpected: previous.stage == .active && !retry && event != .disconnected)
            return
        }

        guard policy.isOverride else { throw ChargeError("临时状态未知，请核对系统设置。") }
        if case .limit(let current) = reading.enforcement, current != 100 && current != trip.original {
            trip.conflict = true
            try remember(trip)
            throw ChargeError("检测到另一条 \(current)% 策略，已暂停自动恢复。")
        }
        guard reading.enforcement != .unknown else { throw ChargeError("无法核对策略，保留记录，暂不控制。") }
        if trip.conflict == true {
            throw ChargeError("曾发现外部修改，请核对后重试恢复，或停止跟踪。")
        }
        guard trip.accepted == true || retry || trip.sawOverride else {
            throw ChargeError("无法确认临时设定归属。请核对后手动恢复或停止跟踪。")
        }
        trip.sawOverride = true
        if trip.stage != .ending {
            let applied = reading.enforcement == .absent || reading.enforcement == .limit(100)
            trip.stage = applied ? .active : .starting
            try remember(trip)
            receipt = reading.enforcement == .limit(100) ? .verified : .setting
            warning = applied ? nil : "临时设定已读回，日常策略仍在生效。"
            return
        }
        guard authorized else { throw ChargeError("控制未授权。请在系统中恢复 \(trip.original)%，或重新确认权限。") }

        // One automatic attempt per source, even across process restarts.
        let attempted = battery.connected ? trip.triedOnAC : trip.triedOnBattery
        if attempted && !retry {
            warning = "尚未读回 \(trip.original)%，请重试或在系统设置中恢复。"
            return
        }
        if battery.connected { trip.triedOnAC = true } else { trip.triedOnBattery = true }
        trip.restoreRequested = now
        trip.restoreAccepted = nil
        try remember(trip)
        let failure = send(.setLimit(trip.original), reading: &reading)
        trip.restoreAccepted = failure == nil
        if failure?.notSent == true { trip.restoreRequested = nil }
        try remember(trip)
        if let failure { throw failure }
        guard reading.block == nil, reading.policy?.isDaily == true, reading.policy?.limit == trip.original else {
            throw ChargeError("尚未读回 \(trip.original)%，请重试或在系统设置中核对。")
        }
        warning = nil
        receipt = .setting
        guard reading.battery?.connectionVerified == true, reading.battery?.connected == true else { return }
        guard reading.enforcement == .limit(trip.original) else {
            throw ChargeError("已读回设定，等待系统应用 \(trip.original)% 上限。")
        }
        try finish(trip, unexpected: false)
    }

    private func finish(_ trip: Trip, unexpected: Bool) throws {
        try remember(nil)
        notedLimit = trip.original
        receipt = .verified
        warning = unexpected ? "系统已提前返回 \(trip.original)%，本次充满已结束，未重复发起。" : nil
        note = unexpected ? nil : "已核对原上限 \(trip.original)%"
    }
}
