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
    private var pollTimer: Timer?
    private var clockTimer: Timer?
    private var lastWidgetReload = Date.distantPast
    private var claudeBridge: ClaudeBridgeState?

    init() {
        server.onBridgePost = { [weak self] payload in
            Task { @MainActor in self?.receiveBridge(payload) }
        }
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
        let auth = FetchResult.unavailable(reason: old.queryable ? ClaudeProvider.noInterface : (old.unavailableReason ?? ClaudeProvider.noInterface), plan: old.plan)
        let claude = ClaudeProvider.snapshot(auth: Self.normalized(auth), bridge: state, now: date)
        next.providers = next.providers.map { $0.provider == .claude ? claude : $0 }
        next.generatedAt = date
        publish(next, previous: previous)
    }

    /// Bridge-related reasons are recomputed from bridge state; only login problems carry over.
    private static func normalized(_ auth: FetchResult) -> FetchResult {
        guard case let .unavailable(reason, plan) = auth else { return auth }
        let carried = reason == ClaudeProvider.bridgeWithoutLimits ? ClaudeProvider.noInterface : reason
        return .unavailable(reason: carried, plan: plan)
    }

    private func finish(_ next: UsageSnapshot, previous: UsageSnapshot?) {
        isRefreshing = false
        var next = next
        // A bridge post may have landed while this poll was running; never overwrite it with older data.
        if let live = snapshot?.provider(.claude), let polled = next.provider(.claude),
           (live.fetchedAt ?? .distantPast) > (polled.fetchedAt ?? .distantPast) {
            next.providers = next.providers.map { $0.provider == .claude ? live : $0 }
        }
        publish(next, previous: previous)
    }

    private func publish(_ next: UsageSnapshot, previous: UsageSnapshot?) {
        snapshot = next
        now = Date()
        if let data = try? UsageSnapshot.encoder().encode(next) { server.update(data) }
        // Ask WidgetKit to reload when shown values changed, otherwise at most every 15 minutes.
        // This is a request: macOS decides when the widget actually redraws.
        let changed = previous.map { Self.visible($0) != Self.visible(next) } ?? true
        if changed || now.timeIntervalSince(lastWidgetReload) > 15 * 60 {
            lastWidgetReload = now
            WidgetCenter.shared.reloadTimelines(ofKind: SharedConfig.widgetKind)
        }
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
