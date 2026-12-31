import ChargeCore
import Darwin
import Foundation
import IOKit
import IOKit.ps
import PowerBridge

package final class NativePower: PowerPort {
    package let host = MacProfile.local
    package init() {}
    package var requiredConsent: String? { host.consentID }

    // IOPS names the *source* in use. A Mac may run on battery with the cable
    // still attached. Keep a separate validity flag for physical unplug events.
    private static func attached() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, "ExternalConnected" as CFString, nil, 0)?
            .takeRetainedValue() as? Bool
    }

    package static func battery() -> Battery? { snapshot()?.battery }

    static func parseBattery(_ row: [String: Any], attached: Bool?, heat: Battery.Heat) -> Battery? {
        guard row[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
            row[kIOPSIsPresentKey] as? Bool == true,
            let current = row[kIOPSCurrentCapacityKey] as? Int,
            let maxValue = row[kIOPSMaxCapacityKey] as? Int,
            maxValue > 0, (0...maxValue).contains(current),
            let power = row[kIOPSPowerSourceStateKey] as? String,
            power == kIOPSACPowerValue || power == kIOPSBatteryPowerValue,
            let charging = row[kIOPSIsChargingKey] as? Bool
        else { return nil }

        // While charging, IOPS can publish Is Finishing Charge and omit Is Charged.
        // Keep rejecting a malformed value or a missing flag in other states.
        let full = row[kIOPSIsChargedKey] as? Bool
        guard full != nil || (charging && row[kIOPSIsChargedKey] == nil) else { return nil }
        let percent = Int((Double(current) * 100 / Double(maxValue)).rounded())
        let onAC = power == kIOPSACPowerValue
        let connected = attached ?? onAC
        return Battery(
            percent: percent, connected: connected, charging: charging, full: full == true, heat: heat, onAC: onAC,
            connectionVerified: attached != nil && (connected || !onAC))
    }

    private static func snapshot() -> (battery: Battery, rawTemperature: Any?)? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [AnyObject]
        else { return nil }
        let heat: Battery.Heat =
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: .normal
            case .fair: .fair
            case .serious: .serious
            case .critical: .critical
            @unknown default: .unknown
            }
        let flag = attached()
        for source in sources {
            guard let row = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                let battery = parseBattery(row, attached: flag, heat: heat)
            else { continue }
            return (battery, row[kIOPSTemperatureKey])
        }
        return nil
    }

    package static func reportedLevels(low: UInt64, high: UInt64) -> [Int] {
        (0...100).filter { level in
            let bits = level < 64 ? low : high
            return (bits & (UInt64(1) << (level % 64))) != 0
        }
    }

    private func decode(_ native: CareReading) -> Policy? {
        guard native.valid else { return nil }
        let options = Self.reportedLevels(low: native.levelsLow, high: native.levelsHigh)
        return Policy(limit: Int(native.limit), mode: native.mode, options: options, hasWriter: native.hasWriter)
    }

    // Observed against Battery settings on the allowlisted build only.
    static func limitStatus(_ value: UInt64) -> LimitStatus? {
        switch value {
        case 13: .charging
        case 14: .reached
        default: nil
        }
    }

    package static func temperature() -> BatteryTemperature {
        guard let data = snapshot() else { return .unavailable("未找到内置电池") }
        return Sensors.sample(host: .local, publicC: data.rawTemperature)
    }

    package func read() -> Reading {
        guard let data = Self.snapshot() else {
            return Reading(battery: nil, policy: nil, problem: "内置电池或完整的供电数据不可用", capabilities: host.summary)
        }
        let temp = Sensors.sample(host: host, publicC: data.rawTemperature)
        let enforcement = host.nativeCandidate ? Self.readPolicy() : .unknown
        var displayState = UInt64.max
        let policy = host.recognized ? decode(CareRead(&displayState)) : nil
        let reason: String?
        if !host.recognized {
            reason = host.nativeCandidate ? "此机型、系统或固件仅支持监测，控制未验证" : "此配置仅监测，不支持面板控制"
        } else if policy == nil {
            reason = "上限读取失败，接口或权限不可用"
        } else {
            reason = nil
        }
        return Reading(
            battery: data.battery, policy: policy, enforcement: enforcement, problem: reason,
            temperature: temp, capabilities: host.summary, systemLimitStatus: Self.limitStatus(displayState))
    }

    // Read-only cross-check for a fresh top-up. Treat missing fields, conflicting
    // policies and explicit restrictions as a veto. Never invoke a pmset setter.
    package static func parsePolicy(_ output: Data) -> Enforcement {
        if String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            == "No battery level limits set"
        {
            return .absent
        }
        guard let first = output.firstIndex(of: 40),
            let policies = try? PropertyListSerialization.propertyList(
                from: Data(output[first...]), format: nil) as? [[String: Any]]
        else { return .unknown }
        var observed: Int?
        for entry in policies {
            if entry["Terminated"] as? String == "1" { continue }
            guard entry["Terminated"] as? String == "0", let raw = entry["chargeSocLimitSoc"] as? String,
                let value = Int(raw), (0...100).contains(value)
            else { return .unknown }
            guard entry["chargeSocLimitReason"] as? String == "manualChargeLimit",
                entry["chargeSocLimitNoChargeToFull"] as? String == "0",
                observed == nil || observed == value
            else { return .conflict }
            observed = value
        }
        return observed.map(Enforcement.limit) ?? .absent
    }

    private static func readPolicy() -> Enforcement {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "battlimit"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return .unknown }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if process.isRunning { process.terminate() }
        }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? parsePolicy(output) : .unknown
    }

    package func apply(_ change: Change, expecting prior: Reading) throws {
        guard host.recognized, let expected = prior.policy, prior.block == nil else {
            throw ChargeError("设备或系统不支持此次操作。", notSent: true)
        }
        let target: UInt8
        switch change {
        case .fullOnce:
            guard prior.topUpBlock == nil else {
                throw ChargeError("系统充电策略不允许或无法核对，请查看电池菜单。", notSent: true)
            }
            target = 0
        case .setLimit(let limit):
            guard Policy.daily.contains(limit), expected.options.contains(limit) else {
                throw ChargeError("此上限不可用。", notSent: true)
            }
            target = UInt8(limit)
        }
        let confirmed = Self.readPolicy()
        guard confirmed == prior.enforcement, confirmed != .unknown && confirmed != .conflict,
            expected.isDaily
                ? prior.dailyBlock == nil
                : (confirmed == .absent || confirmed == .limit(100) || confirmed == .limit(Int(target)))
        else { throw ChargeError("活动策略变化，未发出请求。", notSent: true) }
        let native = CareRead(nil)
        guard decode(native) == expected, let battery = Self.battery(), battery.connectionVerified,
            prior.battery?.connected == battery.connected,
            change != .fullOnce
                || Reading(
                    battery: battery, policy: expected,
                    enforcement: prior.enforcement
                ).topUpBlock == nil
        else { throw ChargeError("电源或上限已变化，请重新确认。", notSent: true) }
        let result = CareChange(native, change == .fullOnce, target)
        if result < 0 { throw ChargeError("系统状态已变化，没有发出请求。", notSent: true) }
        if result != 1 {
            throw ChargeError("系统未确认写入，可能缺少权限。请检查电池设置。")
        }
    }
}
