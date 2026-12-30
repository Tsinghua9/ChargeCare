import ChargeCore
import Foundation
import IOKit
import IOKit.ps

/// All keys other than the public IOPS temperature are optional diagnostics.
/// No SMC, HID input monitoring, subprocess, serial numbers or sensor writes.
package enum Sensors {
    static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, nil, 0)?.takeRetainedValue()
    }

    static func firmware() -> String {
        let node = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/chosen")
        guard node != 0 else { return "?" }
        defer { IOObjectRelease(node) }
        guard let d = property(node, "system-firmware-version") as? Data, d.count < 128,
            let value = String(data: d.prefix(while: { $0 != 0 }), encoding: .ascii),
            value.hasPrefix("mBoot-")
        else { return "?" }
        return String(value.dropFirst(6))
    }

    static func scalar(_ raw: Any?) -> Double? {
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
            n.doubleValue.isFinite, n.doubleValue.rounded() == n.doubleValue
        else { return nil }
        return n.doubleValue
    }

    // Restrict the untyped pack key to the measured schema + host. Never
    // guess Celsius / decikelvin by magnitude or use a lifetime statistic.
    package static func resolve(
        publicC: Any?, pack: Any?, stamp: Date?, trusted: Bool,
        now: Date = Date()
    ) -> BatteryTemperature {
        let publicValue = scalar(publicC).flatMap { (1...75).contains($0) ? $0 : nil }
        let packValue = scalar(pack).flatMap { (100...7500).contains($0) ? $0 / 100 : nil }
        if let stamp, !(-5...180).contains(now.timeIntervalSince(stamp)) {
            return .unavailable("电池数据已过期或时间异常")
        }
        if let publicValue {
            if let packValue, abs(publicValue - packValue) <= 2, stamp != nil {
                return .measured(celsius: packValue, source: .corroborated, sample: stamp ?? now)
            }
            if trusted && pack != nil { return .unavailable("电池温度来源不一致") }
            return .measured(celsius: publicValue, source: .iops, sample: stamp ?? now)
        }
        if trusted, let packValue, let stamp, publicC == nil {
            return .measured(celsius: packValue, source: .pack, sample: stamp)
        }
        if publicC != nil || trusted && pack != nil { return .unavailable("电池读数异常或缺少时间戳") }
        return .unavailable(pack != nil ? "此配置的电池温度单位尚未核实" : "系统未提供可验证的电池温度")
    }

    static func sample(host: MacProfile, publicC: Any?) -> BatteryTemperature {
        let node = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard node != 0 else { return resolve(publicC: publicC, pack: nil, stamp: nil, trusted: false) }
        defer { IOObjectRelease(node) }
        let stamp = scalar(property(node, "UpdateTime")).map(Date.init(timeIntervalSince1970:))
        var it: io_iterator_t = 0
        var raw: Any?
        var count = 0
        if IORegistryEntryGetChildIterator(node, kIOServicePlane, &it) == KERN_SUCCESS {
            defer { IOObjectRelease(it) }
            while true {
                let child = IOIteratorNext(it)
                if child == 0 { break }
                defer { IOObjectRelease(child) }
                if IOObjectConformsTo(child, "AppleSmartBatteryPack") != 0 {
                    count += 1
                    raw = (property(child, "BatteryData") as? [String: Any])?["Temperature"]
                }
            }
        }
        if count > 1 { return .unavailable("检测到多个电池包，尚未核实映射") }
        return resolve(publicC: publicC, pack: raw, stamp: stamp, trusted: host.recognized)
    }
}
