import SwiftUI

// STUB — owned by the History agent.
@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var databaseSizeBytes: Int64 = 0
    let databaseURL = URL.applicationSupportDirectory.appending(path: "NETCAT/history.sqlite")

    func start() {}
    /// Whole-machine bytes since the previous tick (called every second).
    func record(down: UInt64, up: UInt64) {}
    /// Per-host/process deltas (called every traffic sample).
    func record(deltas: [TrafficDelta]) {}
    func clearHistory() {}
    func exportCSV(to url: URL) throws {}
}

struct HistoryView: View {
    var body: some View { EmptyStateView(title: "History", systemImage: "chart.xyaxis.line") }
}
