import Foundation
import SwiftUI
import UsageCore
import WidgetKit

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var snapshot: UsageSnapshot?
    @Published private(set) var isRefreshing = false
    /// Ticks so relative times and stale flags re-render between fetches.
    @Published private(set) var now = Date()

    let server = SnapshotServer()
    /// Separate object so its 2-second updates redraw only the panel's system section.
    let system = SystemModel()
    private var pollTimer: Timer?
    private var clockTimer: Timer?
    private var lastWidgetReload = Date.distantPast
    private var claudeBridge: ClaudeBridgeState?

    init() {
        server.onBridgePost = { [weak self] payload in
            Task { @MainActor in self?.receiveBridge(payload) }
        }
        system.server = server
        server.start()
        refresh()
        pollTimer = Timer.scheduledTimer(withTimeInterval: SharedConfig.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        clockTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let previous = snapshot
        let bridge = claudeBridge
        Task.detached(priority: .utility) {
            let next = UsageFetcher.refresh(previous: previous, claudeBridge: bridge)
            await MainActor.run { self.finish(next, previous: previous) }
        }
    }

    /// A Claude Code session pushed its status line `rate_limits`; show them without waiting for the next poll.
    private func receiveBridge(_ payload: Data) {
        let date = Date()
        guard let state = ClaudeBridgeState.receiving(payload, previous: claudeBridge, now: date) else { return }
        claudeBridge = state
        guard let previous = snapshot, let old = previous.provider(.claude) else { return }
        var next = previous
        let claude = Self.claude(from: old, bridge: state, now: date)
        next.providers = next.providers.map { $0.provider == .claude ? claude : $0 }
        next.generatedAt = date
        publish(next, previous: previous)
    }

    /// Login state and plan come from the last poll; limits come from the bridge.
    /// Bridge-related reasons are recomputed from bridge state, so only login problems carry over.
    private static func claude(from polled: ProviderSnapshot, bridge: ClaudeBridgeState, now: Date) -> ProviderSnapshot {
        var reason = polled.queryable ? ClaudeProvider.noInterface : (polled.unavailableReason ?? ClaudeProvider.noInterface)
        if reason == ClaudeProvider.bridgeWithoutLimits { reason = ClaudeProvider.noInterface }
        return ClaudeProvider.snapshot(auth: .unavailable(reason: reason, plan: polled.plan), bridge: bridge, now: now)
    }

    private func finish(_ next: UsageSnapshot, previous: UsageSnapshot?) {
        isRefreshing = false
        var next = next
        // The poll captured bridge state when it started. Rebuild Claude from the state held now,
        // so a post that landed during the poll (or before the first poll finished) is not dropped.
        if let bridge = claudeBridge, let polled = next.provider(.claude) {
            let claude = Self.claude(from: polled, bridge: bridge, now: Date())
            next.providers = next.providers.map { $0.provider == .claude ? claude : $0 }
        }
        publish(next, previous: previous)
    }

    private func publish(_ next: UsageSnapshot, previous: UsageSnapshot?) {
        snapshot = next
        now = Date()
        if let data = try? UsageSnapshot.encoder().encode(next) { server.update(data) }
        // Ask WidgetKit to reload when shown values changed, otherwise every 15 minutes.
        // This is a request: macOS decides when the widget actually redraws, and requests made in
        // quick succession were observed to be dropped. So requests are spaced out, and a change
        // that lands inside the gap is sent once the gap ends instead of being lost.
        let changed = previous.map { Self.visible($0) != Self.visible(next) } ?? true
        guard changed || now.timeIntervalSince(lastWidgetReload) > 15 * 60 else { return }
        let wait = Self.minReloadGap - now.timeIntervalSince(lastWidgetReload)
        if wait <= 0 {
            requestWidgetReload()
        } else if pendingReload == nil {
            pendingReload = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.requestWidgetReload() }
            }
        }
    }

    private static let minReloadGap: TimeInterval = 120
    private var pendingReload: Timer?

    private func requestWidgetReload() {
        pendingReload?.invalidate()
        pendingReload = nil
        lastWidgetReload = Date()
        WidgetCenter.shared.reloadTimelines(ofKind: SharedConfig.widgetKind)
    }

    private static func visible(_ s: UsageSnapshot) -> [ProviderSnapshot] {
        s.providers.map { p in
            var p = p
            p.fetchedAt = nil
            p.lastAttemptAt = nil
            return p
        }
    }

    /// Menu bar text: the highest used percentage among real, current values. Nothing is shown if none exist.
    var menuBarText: String? {
        guard let snapshot else { return nil }
        let values = snapshot.providers
            .filter { Display.state(of: $0, now: now) == .fresh }
            .flatMap(\.windows)
            .filter { !Display.resetPassed($0, now: now) }
            .map(\.usedPercent)
        return values.max().map { Display.percent($0) }
    }

    var hasProblem: Bool {
        guard let snapshot else { return false }
        return snapshot.providers.contains {
            switch Display.state(of: $0, now: now) {
            case .error, .stale: return true
            default: return false
            }
        }
    }
}
