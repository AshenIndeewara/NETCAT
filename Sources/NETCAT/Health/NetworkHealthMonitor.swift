import SwiftUI

// STUB — owned by the Health agent.
@MainActor
final class NetworkHealthMonitor: ObservableObject {
    func start() {}
}

/// Overview cards: Wi-Fi health, ping, public IP / VPN.
struct HealthCards: View {
    var body: some View { Card(title: "Wi-Fi", systemImage: "wifi") { Text("Coming soon") } }
}

/// Shown when the footer's Speed Test button is pressed.
struct SpeedTestView: View {
    var body: some View { EmptyStateView(title: "Speed Test", systemImage: "speedometer") }
}
