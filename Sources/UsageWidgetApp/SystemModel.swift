import Foundation
import SwiftUI
import UsageCore
import WidgetKit

/// Samples this Mac's resource usage on a short timer, publishes it to the panel,
/// and hands the latest reading to the loopback server for the widget.
@MainActor
final class SystemModel: ObservableObject {
    @Published private(set) var snapshot: SystemSnapshot?

    private let sampler = SystemSampler()
    private var timer: Timer?
    private var lastWidgetReload = Date()
    weak var server: SnapshotServer?

    init() {
        let timer = Timer(timeInterval: SharedConfig.systemSampleInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let reading = sampler.sample()
        snapshot = reading
        if let data = try? UsageSnapshot.encoder().encode(reading) { server?.updateSystem(data) }
        // The widget cannot follow a 2-second cadence. Ask for a redraw every 5 minutes;
        // macOS decides whether and when to honor it.
        if reading.sampledAt.timeIntervalSince(lastWidgetReload) >= 5 * 60 {
            lastWidgetReload = reading.sampledAt
            WidgetCenter.shared.reloadTimelines(ofKind: SharedConfig.systemWidgetKind)
        }
    }
}
