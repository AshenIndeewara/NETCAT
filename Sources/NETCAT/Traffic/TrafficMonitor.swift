import SwiftUI

// STUB — owned by the Traffic agent.
@MainActor
final class TrafficMonitor: ObservableObject {
    /// Must be called once per sample with per-host, per-process byte deltas.
    var onDeltas: (([TrafficDelta]) -> Void)?
    func start() {}
}

struct TrafficView: View {
    var body: some View { EmptyStateView(title: "Traffic", systemImage: "arrow.up.arrow.down") }
}
