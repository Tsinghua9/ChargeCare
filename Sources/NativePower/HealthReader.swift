import ChargeCore
import Foundation
import IOKit
import IOKit.ps

/// An on-demand read outside the charging worker. Parse only the matching
/// battery, never retain the profiler response, battery identifiers or logs.
package enum HealthReader {
    package static func read() -> BatteryHealth {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [AnyObject]
        else { return .unavailable(.failed) }
        let internalRows = list.compactMap { source -> [String: Any]? in
            guard let row = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                row[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                row[kIOPSIsPresentKey] as? Bool == true
            else { return nil }
            return row
        }
        guard internalRows.count == 1, let row = internalRows.first else {
            return .unavailable(internalRows.isEmpty ? .noBattery : .multiple)
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        defer { if service != 0 { IOObjectRelease(service) } }
        var count: Any?
        if service != 0 {
            if let packs = Sensors.scalar(Sensors.property(service, "BatteryPackCount")), packs > 1 {
                return .unavailable(.multiple)
            }
            count = Sensors.property(service, "CycleCount")
        }
        return parse(
            profiler(), iopsHealth: row[kIOPSBatteryHealthKey],
            iopsCondition: row[kIOPSBatteryHealthConditionKey], cycleCount: count)
    }

    private static func profiler() -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        proc.arguments = ["SPPowerDataType", "-json", "-detailLevel", "mini", "-timeout", "4"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let timer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 6, execute: timer)
        defer { timer.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, data.count < 1_048_576 else { return nil }
        return data
    }

    private static func status(_ raw: Any?, from source: HealthSource, missing: HealthIssue)
        -> HealthMetric<HealthCondition>
    {
        guard let raw else { return .unavailable(missing) }
        guard let text = raw as? String else { return .unavailable(.invalid) }
        switch text.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "Good", "Normal", "正常": return .value(.normal, source)
        case "Fair": return .value(.fair, source)
        case "Poor": return .value(.poor, source)
        case "Check Battery": return .value(.check, source)
        case "Service Recommended", "Service Battery", "Permanent Battery Failure", "建议维修", "修理电池":
            return .value(.service, source)
        case "Replace Soon", "尽快更换": return .value(.replaceSoon, source)
        case "Replace Now", "现在更换": return .value(.replaceNow, source)
        default: return .unavailable(.unknown)
        }
    }

    private static func validatedCycle(_ raw: Any?) -> Int? {
        if let n = Sensors.scalar(raw), (0..<65535).contains(n) { return Int(n) }
        if let text = raw as? String, text.utf8.allSatisfy({ (48...57).contains($0) }),
            let n = Int(text), (0..<65535).contains(n)
        {
            return n
        }
        return nil
    }

    // Only a percentage from the named health field carries the intended unit.
    // Never derive it from IOPS Max Capacity, design charge or fuel gauge data.
    private static func maximum(_ raw: Any?, missing: HealthIssue) -> HealthMetric<Int> {
        guard let raw else { return .unavailable(missing) }
        guard let string = raw as? String else { return .unavailable(.invalid) }
        let token = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasSuffix("%") || token.hasSuffix("％") else { return .unavailable(.invalid) }
        let digits = token.dropLast().trimmingCharacters(in: .whitespaces)
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(digits),
            (1...100).contains(value)
        else { return .unavailable(.invalid) }
        return .value(value, .system)
    }

    package static func parse(
        _ data: Data?, iopsHealth: Any? = nil, iopsCondition: Any? = nil,
        cycleCount: Any? = nil, now: Date = Date()
    ) -> BatteryHealth {
        let root = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let items = root?["SPPowerDataType"] as? [[String: Any]]
        let batteries = items?.filter { $0["_name"] as? String == "spbattery_information" } ?? []
        guard batteries.count <= 1 else { return .unavailable(.multiple) }
        let values = batteries.first?["sppower_battery_health_info"] as? [String: Any]
        let issue: HealthIssue = data == nil ? .failed : items == nil ? .invalid : .missing

        let reported = values?["sppower_battery_health"]
        var health = status(reported, from: .system, missing: issue)
        if let candidate = iopsCondition ?? iopsHealth {
            let other = status(candidate, from: .iops, missing: .missing)
            if reported == nil {
                health = other
            } else if let left = health.value, let right = other.value, (left == .normal) != (right == .normal) {
                health = .unavailable(.conflict)
            } else if iopsCondition != nil && other.value == nil && health.value == .normal {
                health = .unavailable(.unknown)
            }
        }

        let rawCount = values?["sppower_battery_cycle_count"]
        let count: HealthMetric<Int>
        if let current = validatedCycle(rawCount) {
            if let other = validatedCycle(cycleCount), other != current {
                count = .unavailable(.conflict)
            } else {
                count = .value(current, .system)
            }
        } else if rawCount != nil {
            count = .unavailable(.invalid)
        } else if let fallback = validatedCycle(cycleCount) {
            count = .value(fallback, .registry)
        } else {
            count = .unavailable(cycleCount == nil ? issue : .invalid)
        }
        return BatteryHealth(
            condition: health,
            maximum: maximum(values?["sppower_battery_health_maximum_capacity"], missing: issue),
            cycles: count, capturedAt: now)
    }
}
