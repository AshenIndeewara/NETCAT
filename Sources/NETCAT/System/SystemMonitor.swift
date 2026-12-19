import SwiftUI

// STUB — owned by the System agent.
@MainActor
final class SystemMonitor: ObservableObject {
    func start() {}
}

/// Overview row of CPU / RAM / Disk rings.
struct SystemRings: View {
    var body: some View { Card(title: "System", systemImage: "cpu") { Text("Coming soon") } }
}

struct SystemView: View {
    var body: some View { EmptyStateView(title: "System", systemImage: "cpu") }
}
