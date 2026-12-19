import SwiftUI

// STUB — owned by the Devices agent.
@MainActor
final class DeviceScanner: ObservableObject {
    func start() {}
    /// Clears custom names and trusted marks.
    func resetLabels() {}
}

struct DevicesView: View {
    var body: some View { EmptyStateView(title: "Devices", systemImage: "wifi.router") }
}
