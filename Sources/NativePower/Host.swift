import Darwin
import Foundation

package struct MacProfile: Sendable {
    package let model: String
    package let build: String
    package let arm: Bool
    package let chip: String
    package let firmware: String
    package let os: OperatingSystemVersion

    package init(
        model: String, build: String, arm: Bool, chip: String, firmware: String,
        os: OperatingSystemVersion = .init(majorVersion: 27, minorVersion: 3, patchVersion: 1)
    ) {
        self.model = model
        self.build = build
        self.arm = arm
        self.chip = chip
        self.firmware = firmware
        self.os = os
    }

    package var nativeCandidate: Bool {
        arm && (os.majorVersion > 26 || (os.majorVersion == 26 && os.minorVersion >= 4))
    }

    package var recognized: Bool {
        arm && model == "Mac15,6" && build == "26C91" && firmware == "20457.61.4"
            && chip == "Apple M3 Pro" && os.majorVersion == 27 && os.minorVersion == 3 && os.patchVersion == 1
    }

    var consentID: String { "0.2/\(model)/\(chip)/\(build)/\(firmware)" }
    package var summary: String {
        let osVersion = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let control: String
        if recognized {
            control = "已适配 PowerUI · 单次充满写入与恢复待验证"
        } else if nativeCandidate {
            control = "可尝试读取活动策略 · 此配置未适配控制"
        } else {
            control = "基础监测 · 此配置不探测原生充电上限"
        }
        let arch = arm ? "arm64" : "x86_64"
        return "\(model) · \(chip) · \(arch)\nmacOS \(osVersion) (\(build)) · 固件 \(firmware)\n\(control)"
    }

    package static let local: MacProfile = {
        func key(_ name: String) -> String {
            var data = [CChar](repeating: 0, count: 128)
            var size = data.count
            guard sysctlbyname(name, &data, &size, nil, 0) == 0 else { return "?" }
            return data.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        }
        #if arch(arm64)
            let arm = true
        #else
            let arm = false
        #endif
        return MacProfile(
            model: key("hw.model"), build: key("kern.osversion"), arm: arm,
            chip: key("machdep.cpu.brand_string"), firmware: Sensors.firmware(),
            os: ProcessInfo.processInfo.operatingSystemVersion)
    }()
}
