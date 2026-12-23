import Foundation

/// Latest data pushed by the opt-in status line bridge (scripts/claude-statusline.sh).
public struct ClaudeBridgeState: Equatable, Sendable {
    /// Last time the bridge posted anything, with or without limits.
    public var lastContact: Date
    public var windows: [LimitWindow]
    /// Last time a post actually carried `rate_limits`. nil if none has so far.
    public var dataAt: Date?

    public init(lastContact: Date, windows: [LimitWindow] = [], dataAt: Date? = nil) {
        self.lastContact = lastContact
        self.windows = windows
        self.dataAt = dataAt
    }

    /// Folds one bridge post into the state. A post without limits never erases earlier values.
    public static func receiving(_ payload: Data, previous: ClaudeBridgeState?, now: Date) -> ClaudeBridgeState? {
        guard let parsed = ClaudeProvider.parseStatusline(payload) else { return nil }
        var next = previous ?? ClaudeBridgeState(lastContact: now)
        next.lastContact = now
        if let windows = parsed {
            let (merged, accepted) = merge(current: next.windows, incoming: windows)
            next.windows = merged
            // A post that only repeats older numbers does not count as a refresh.
            if accepted { next.dataAt = now }
        }
        return next
    }

    /// Several Claude Code sessions post independently, each with the numbers from its own last API
    /// response, so an idle session can deliver older values after a busy one. Per window, a post is
    /// accepted only if it is not older than what is held: a later reset time means a newer window,
    /// and within the same window usage never goes down.
    static func merge(current: [LimitWindow], incoming: [LimitWindow]) -> (windows: [LimitWindow], accepted: Bool) {
        var accepted = false
        var result: [LimitWindow] = []
        for kind in [WindowKind.session, .weekly] {
            let old = current.first { $0.kind == kind }
            guard let new = incoming.first(where: { $0.kind == kind }) else {
                if let old { result.append(old) }
                continue
            }
            guard let old else {
                result.append(new)
                accepted = true
                continue
            }
            let newer: Bool
            if let a = new.resetsAt, let b = old.resetsAt, abs(a.timeIntervalSince(b)) > 60 {
                newer = a > b
            } else {
                newer = new.usedPercent >= old.usedPercent
            }
            result.append(newer ? new : old)
            accepted = accepted || newer
        }
        return (result, accepted)
    }
}

/// Claude Code exposes subscription limits only to an interactive session's status line
/// (`rate_limits` in the statusLine stdin JSON); there is no non-interactive query.
/// Limits therefore arrive only through the opt-in status line bridge. `claude auth status`
/// supplies login state and plan name.
public enum ClaudeProvider {
    public static let authSource = "claude auth status (로그인 상태만)"
    public static let bridgeSource = "Claude Code statusline · rate_limits"
    public static let noInterface = "statusline 연동에서 받은 값이 아직 없습니다 (Claude Code 대화형 세션의 첫 응답 이후 수신)"
    public static let bridgeWithoutLimits = "statusline은 연결됐지만 rate_limits가 오지 않았습니다 (세션 첫 응답 전이거나 이 플랜에서 미제공)"

    public static func fetch(timeout: TimeInterval = 15) -> FetchResult {
        guard let cli = ProcessRunner.locate("claude", overrideEnv: "USAGEWIDGET_CLAUDE_PATH") else {
            return .unavailable(reason: "claude CLI를 찾을 수 없습니다", plan: nil)
        }
        guard let output = try? ProcessRunner.run(executable: cli, arguments: ["auth", "status"], timeout: timeout) else {
            return .unavailable(reason: noInterface, plan: nil)
        }
        return parseAuthStatus(output)
    }

    /// Reads only `loggedIn` and `subscriptionType`; every other field is ignored.
    public static func parseAuthStatus(_ data: Data) -> FetchResult {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loggedIn = obj["loggedIn"] as? Bool else {
            return .unavailable(reason: noInterface, plan: nil)
        }
        guard loggedIn else { return .unavailable(reason: "Claude에 로그인되어 있지 않습니다", plan: nil) }
        return .unavailable(reason: noInterface, plan: obj["subscriptionType"] as? String)
    }

    /// Parses a bridge post `{"rate_limits": {...} | null}`.
    /// Outer nil: not a bridge payload. Inner nil: valid post that carried no limits.
    public static func parseStatusline(_ data: Data) -> [LimitWindow]?? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["rate_limits"] else { return nil }
        guard let limits = raw as? [String: Any] else { return .some(nil) }
        var windows: [LimitWindow] = []
        for (key, kind, minutes) in [("five_hour", WindowKind.session, 300), ("seven_day", WindowKind.weekly, 10080)] {
            guard let w = limits[key] as? [String: Any],
                  let used = (w["used_percentage"] as? NSNumber)?.doubleValue else { continue }
            let resets = (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            windows.append(LimitWindow(kind: kind, usedPercent: used, windowMinutes: minutes, resetsAt: resets))
        }
        return windows.isEmpty ? .some(nil) : .some(windows)
    }

    /// Combines login state with bridge data. Values are stamped with the time the bridge delivered them.
    public static func snapshot(auth: FetchResult, bridge: ClaudeBridgeState?, now: Date) -> ProviderSnapshot {
        guard case let .unavailable(reason, plan) = auth else {
            return ProviderSnapshot(provider: .claude, queryable: false, unavailableReason: noInterface,
                                    lastAttemptAt: now, source: authSource)
        }
        // Missing CLI or logged out: bridge values would belong to no current login.
        guard reason == noInterface else {
            return ProviderSnapshot(provider: .claude, queryable: false, unavailableReason: reason, plan: plan,
                                    lastAttemptAt: now, source: authSource)
        }
        guard let bridge else {
            return ProviderSnapshot(provider: .claude, queryable: false, unavailableReason: noInterface, plan: plan,
                                    lastAttemptAt: now, source: authSource)
        }
        guard let dataAt = bridge.dataAt else {
            return ProviderSnapshot(provider: .claude, queryable: false, unavailableReason: bridgeWithoutLimits,
                                    plan: plan, lastAttemptAt: bridge.lastContact, source: bridgeSource)
        }
        return ProviderSnapshot(provider: .claude, queryable: true, plan: plan, windows: bridge.windows,
                                limitReached: bridge.windows.contains { $0.usedPercent >= 100 },
                                fetchedAt: dataAt, lastAttemptAt: bridge.lastContact, source: bridgeSource)
    }
}

extension UsageSnapshot {
    /// Right after the menu bar app restarts it has no Claude values until a Claude Code session
    /// posts again. A reader that still holds earlier Claude values keeps them for that gap,
    /// with their original timestamp, so they show as stale once old enough.
    public func keepingEarlierClaudeValues(from earlier: UsageSnapshot?) -> UsageSnapshot {
        guard let now = provider(.claude), !now.queryable, now.unavailableReason == ClaudeProvider.noInterface,
              let kept = earlier?.provider(.claude), kept.queryable, kept.fetchedAt != nil else { return self }
        var copy = self
        copy.providers = providers.map { $0.provider == .claude ? kept : $0 }
        return copy
    }
}

public enum UsageFetcher {
    /// Fetches every provider once and folds the results into the previous snapshot.
    public static func refresh(previous: UsageSnapshot?, claudeBridge: ClaudeBridgeState? = nil,
                               now: @Sendable () -> Date = { Date() }) -> UsageSnapshot {
        let codex = SnapshotReducer.apply(CodexProvider.fetch(), to: previous?.provider(.codex), provider: .codex,
                                          source: CodexProvider.source, now: now())
        let claude = ClaudeProvider.snapshot(auth: ClaudeProvider.fetch(), bridge: claudeBridge, now: now())
        let gemini = SnapshotReducer.apply(GeminiProvider.fetch(), to: previous?.provider(.gemini), provider: .gemini,
                                           source: GeminiProvider.source, now: now())
        return UsageSnapshot(generatedAt: now(), providers: [codex, claude, gemini])
    }
}
