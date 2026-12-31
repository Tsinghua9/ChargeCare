import ChargeCore
import Foundation

// In-memory battery shared by interactive previews and documentation.
// PanelUI has no dependency on the system charging bridge.
package final class Demo: PowerPort, JournalStore {
    package static let health = BatteryHealth(
        condition: .value(.normal, .demo),
        maximum: .value(96, .demo), cycles: .value(128, .demo))

    private var journal = Journal(enabled: true)
    private var limit = 80
    private var percent = 80
    private var plugged = true
    package var celsius: Double? = 27.4
    private var sampleAge: TimeInterval = 0

    package func simulateHeat(_ hot: Bool, using controller: Controller) -> Screen {
        celsius = hot ? 43.2 : 27.4
        sampleAge = 45
        controller.handle(.refresh)
        sampleAge = 0
        return controller.handle(.refresh)
    }
    package init() {}

    package func load() -> Journal { journal }
    package func save(_ state: Journal) { journal = state }

    package func read() -> Reading {
        let battery = Battery(
            percent: percent, connected: plugged, charging: plugged && percent < limit,
            full: percent == 100 && plugged, heat: .normal)
        let policy = Policy(
            limit: limit, mode: limit == 100 ? 3 : 1,
            options: Policy.daily + [100], hasWriter: true)
        // Simulate settled macOS readings only in the in-memory demo.
        let daily = plugged && policy.isDaily
        let status: LimitStatus? = daily && percent <= limit ? (battery.charging ? .charging : .reached) : nil
        return Reading(
            battery: battery, policy: policy, enforcement: daily ? .limit(limit) : .absent,
            temperature: celsius.map {
                .measured(celsius: $0, source: .demo, sample: Date().addingTimeInterval(-sampleAge))
            }
                ?? .unavailable("模拟传感器缺失"),
            systemLimitStatus: status)
    }

    package func apply(_ change: Change, expecting: Reading) {
        switch change {
        case .fullOnce: limit = 100
        case .setLimit(let daily): limit = daily
        }
    }

    package func simulate(percent: Int, plugged: Bool) {
        self.percent = percent
        self.plugged = plugged
    }
}
