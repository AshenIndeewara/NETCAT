import Foundation

/// Owns every monitor and wires their outputs together.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var isPanelVisible = false

    let speed = SpeedMonitor()
    let traffic = TrafficMonitor()
    let devices = DeviceScanner()
    let health = NetworkHealthMonitor()
    let history = HistoryStore()
    let system = SystemMonitor()

    /// Seconds between polls for the heavier monitors: the user's setting while the panel is open, slower while closed.
    var pollInterval: Double {
        let base = max(1, UserDefaults.standard.double(forKey: Pref.refreshInterval))
        return isPanelVisible ? base : max(5, base * 3)
    }

    func start() {
        speed.onTick = { [history] down, up in history.record(down: down, up: up) }
        traffic.onDeltas = { [history] deltas in history.record(deltas: deltas) }
        history.start()
        speed.start()
        traffic.start()
        devices.start()
        health.start()
        system.start()
    }
}
