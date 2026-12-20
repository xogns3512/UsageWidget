import Foundation
import UsageCore

// Runs without XCTest/Swift Testing, because `swift test` cannot execute tests with only the
// Command Line Tools installed. Run: swift run usage-selftest
// All values below are synthetic fixtures for parser tests; none is shown in the app.

private func json(_ s: String) -> Data { Data(s.utf8) }
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

func parsesWeeklyOnlyResponse() {
    let r = CodexProvider.parseResponse(json(#"""
    {"id":2,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"primary":{"usedPercent":9,"windowDurationMins":1,"resetsAt":1}},
    "rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":42,"windowDurationMins":10080,"resetsAt":1800000600},
    "secondary":null,"planType":"plus","rateLimitReachedType":null}}}}
    """#))
    expect(r == .success(plan: "plus", windows: [
        LimitWindow(kind: .weekly, usedPercent: 42, windowMinutes: 10080, resetsAt: Date(timeIntervalSince1970: 1_800_000_600))
    ], limitReached: false))
}

func parsesSessionAndWeeklyAndLimitReached() {
    let r = CodexProvider.parseResponse(json(#"""
    {"id":2,"result":{"rateLimits":{"primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":1800003600},
    "secondary":{"usedPercent":12,"windowDurationMins":10080,"resetsAt":null},"planType":"pro","rateLimitReachedType":"rate_limit_reached"}}}
    """#))
    guard case let .success(plan, windows, reached) = r else { fail("expected success"); return }
    expect(plan == "pro")
    expect(windows.map(\.kind) == [.session, .weekly])
    expect(windows[0].remainingPercent == 0)
    expect(windows[1].resetsAt == nil)
    expect(reached)
}

func ordinaryUsageBlockedCountsAsReached() {
    let r = CodexProvider.parseResponse(json(#"{"id":2,"result":{"ordinaryUsageAllowed":false,"rateLimits":{"primary":{"usedPercent":3}}}}"#))
    guard case let .success(_, windows, reached) = r else { fail("expected success"); return }
    expect(reached)
    expect(windows.first?.kind == .other)
}

func errorResponses() {
    expect(CodexProvider.parseResponse(json(#"{"id":2,"error":{"code":-1,"message":"backend unavailable"}}"#))
            == .failure(message: "Codex 오류: backend unavailable"))
    if case .unavailable = CodexProvider.parseResponse(json(#"{"id":2,"error":{"message":"Not logged in"}}"#)) {} else {
        fail("auth error should be unavailable")
    }
    if case .failure = CodexProvider.parseResponse(json("garbage")) {} else { fail("garbage should fail") }
    if case .failure = CodexProvider.parseResponse(json(#"{"id":2,"result":{}}"#)) {} else { fail("missing limits should fail") }
}

func findsResponseLineAmongNotifications() {
    let out = json("{\"id\":1,\"result\":{}}\n{\"method\":\"x\"}\n{\"id\":2,\"result\":{\"a\":1}}\n{\"id\":2,\"resu")
    expect(CodexProvider.responseLine(in: out) == json(#"{"id":2,"result":{"a":1}}"#))
    expect(CodexProvider.responseLine(in: json("{\"id\":1,\"result\":{}}\n{\"id\":2,\"res")) == nil)
}

func requestIsReadOnly() {
    let text = String(decoding: CodexProvider.requestPayload, as: UTF8.self)
    let methods = text.split(separator: "\n").compactMap {
        (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["method"] as? String
    }
    expect(methods == ["initialize", "initialized", "account/rateLimits/read"])
}

func authStatusAloneNeverYieldsLimits() {
    for raw in [#"{"loggedIn":true,"subscriptionType":"max"}"#, #"{"loggedIn":false}"#, "not json"] {
        guard case let .unavailable(reason, _) = ClaudeProvider.parseAuthStatus(json(raw)) else {
            fail("Claude must be unavailable"); continue
        }
        expect(!reason.isEmpty)
    }
    expect(ClaudeProvider.parseAuthStatus(json(#"{"loggedIn":true,"subscriptionType":"max"}"#))
            == .unavailable(reason: ClaudeProvider.noInterface, plan: "max"))
}

func statuslineBridgeParsing() {
    let full = json(#"{"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1800003600},"seven_day":{"used_percentage":41.2,"resets_at":1800500000}}}"#)
    guard case let .some(.some(windows)) = ClaudeProvider.parseStatusline(full) else { fail("expected windows"); return }
    expect(windows == [
        LimitWindow(kind: .session, usedPercent: 23.5, windowMinutes: 300, resetsAt: Date(timeIntervalSince1970: 1_800_003_600)),
        LimitWindow(kind: .weekly, usedPercent: 41.2, windowMinutes: 10080, resetsAt: Date(timeIntervalSince1970: 1_800_500_000)),
    ])
    // One window may be absent on its own.
    if case let .some(.some(w)) = ClaudeProvider.parseStatusline(json(#"{"rate_limits":{"seven_day":{"used_percentage":5}}}"#)) {
        expect(w.map(\.kind) == [.weekly] && w[0].resetsAt == nil)
    } else { fail("expected weekly only") }
    // Valid post without limits vs. something that is not a bridge post at all.
    if case .some(.none) = ClaudeProvider.parseStatusline(json(#"{"rate_limits":null}"#)) {} else { fail("null limits") }
    if case .some(.none) = ClaudeProvider.parseStatusline(json(#"{"rate_limits":{}}"#)) {} else { fail("empty limits") }
    if case .none = ClaudeProvider.parseStatusline(json(#"{"cost":{"total_cost_usd":3}}"#)) {} else { fail("cost is not limits") }
    if case .none = ClaudeProvider.parseStatusline(json("junk")) {} else { fail("junk") }
}

func bridgeStateAndSnapshot() {
    let loggedIn = FetchResult.unavailable(reason: ClaudeProvider.noInterface, plan: "team")
    expect(!ClaudeProvider.snapshot(auth: loggedIn, bridge: nil, now: t0).queryable)

    // Bridge alive but no limits delivered: still unavailable, with a distinct reason.
    let empty = ClaudeBridgeState.receiving(json(#"{"rate_limits":null}"#), previous: nil, now: t0)
    let noLimits = ClaudeProvider.snapshot(auth: loggedIn, bridge: empty, now: t0)
    expect(!noLimits.queryable && noLimits.unavailableReason == ClaudeProvider.bridgeWithoutLimits)

    let post = json(#"{"rate_limits":{"five_hour":{"used_percentage":100,"resets_at":1800003600}}}"#)
    let withData = ClaudeBridgeState.receiving(post, previous: empty, now: t0.addingTimeInterval(10))
    // A later post without limits keeps the values and their original timestamp.
    let later = ClaudeBridgeState.receiving(json(#"{"rate_limits":null}"#), previous: withData, now: t0.addingTimeInterval(900))
    expect(later?.dataAt == t0.addingTimeInterval(10) && later?.lastContact == t0.addingTimeInterval(900))

    let snap = ClaudeProvider.snapshot(auth: loggedIn, bridge: later, now: t0.addingTimeInterval(900))
    expect(snap.queryable && snap.plan == "team" && snap.limitReached)
    expect(snap.fetchedAt == t0.addingTimeInterval(10))
    expect(snap.source == ClaudeProvider.bridgeSource)
    // Freshness follows when the values arrived, not when the app last polled.
    expect(Display.state(of: snap, now: t0.addingTimeInterval(900)) == .stale)
    expect(snap.window(.weekly) == nil)

    // Logged out: bridge values are not shown.
    let out = ClaudeProvider.snapshot(auth: .unavailable(reason: "Claude에 로그인되어 있지 않습니다", plan: nil), bridge: later, now: t0)
    expect(!out.queryable && out.windows.isEmpty)
    expect(ClaudeBridgeState.receiving(json("junk"), previous: withData, now: t0) == nil)
}

func windowClassification() {
    expect(LimitWindow.classify(minutes: 300) == .session)
    expect(LimitWindow.classify(minutes: 10080) == .weekly)
    expect(LimitWindow.classify(minutes: 43200) == .other)
    expect(LimitWindow.classify(minutes: nil) == .other)
}

func reducerKeepsLastGoodValuesOnFailure() {
    let w = LimitWindow(kind: .weekly, usedPercent: 10, windowMinutes: 10080, resetsAt: nil)
    let ok = SnapshotReducer.apply(.success(plan: "plus", windows: [w], limitReached: false), to: nil,
                                   provider: .codex, source: "s", now: t0)
    let failed = SnapshotReducer.apply(.failure(message: "boom"), to: ok, provider: .codex, source: "s",
                                       now: t0.addingTimeInterval(60))
    expect(failed.windows == [w])
    expect(failed.fetchedAt == t0)
    expect(failed.lastAttemptAt == t0.addingTimeInterval(60))
    expect(Display.state(of: failed, now: t0.addingTimeInterval(61)) == .error(hasData: true))

    let recovered = SnapshotReducer.apply(.success(plan: "plus", windows: [w], limitReached: false), to: failed,
                                          provider: .codex, source: "s", now: t0.addingTimeInterval(120))
    expect(recovered.lastError == nil)

    let firstFailure = SnapshotReducer.apply(.failure(message: "boom"), to: nil, provider: .codex, source: "s", now: t0)
    expect(Display.state(of: firstFailure, now: t0) == .error(hasData: false))
}

func displayStates() {
    let ok = SnapshotReducer.apply(.success(plan: nil, windows: [], limitReached: false), to: nil,
                                   provider: .codex, source: "s", now: t0)
    expect(Display.state(of: ok, now: t0.addingTimeInterval(599)) == .fresh)
    expect(Display.state(of: ok, now: t0.addingTimeInterval(601)) == .stale)
    let na = SnapshotReducer.apply(.unavailable(reason: "r", plan: nil), to: ok, provider: .claude, source: "s", now: t0)
    expect(Display.state(of: na, now: t0) == .unavailable)
    expect(na.windows.isEmpty)
    expect(Display.state(of: ProviderSnapshot(provider: .codex, queryable: true, source: "s"), now: t0) == .loading)
}

func resetPassedAndFormatting() {
    let w = LimitWindow(kind: .session, usedPercent: 37.5, windowMinutes: 300, resetsAt: t0)
    expect(!Display.resetPassed(w, now: t0.addingTimeInterval(-1)))
    expect(Display.resetPassed(w, now: t0))
    expect(Display.percent(37.5) == "37.5%")
    expect(Display.percent(1) == "1%")
    expect(Display.slotTitle(.session, window: w) == "세션 (5시간)")
    expect(Display.durationLabel(minutes: 10080) == "7일")
    expect(Display.until(t0.addingTimeInterval(90_000), now: t0) == "1일 1시간 후")
    expect(Display.until(t0.addingTimeInterval(3700), now: t0) == "1시간 1분 후")
    expect(Display.until(t0, now: t0) == "시각 경과")
    expect(Display.age(since: t0, now: t0.addingTimeInterval(125)) == "2분 전")
}

func snapshotRoundTrips() throws {
    let w = LimitWindow(kind: .weekly, usedPercent: 10, windowMinutes: 10080, resetsAt: t0)
    let s = UsageSnapshot(generatedAt: t0, providers: [
        SnapshotReducer.apply(.success(plan: "plus", windows: [w], limitReached: false), to: nil, provider: .codex, source: "s", now: t0),
        SnapshotReducer.apply(.unavailable(reason: "r", plan: "team"), to: nil, provider: .claude, source: "s", now: t0),
    ])
    let decoded = try UsageSnapshot.decoder().decode(UsageSnapshot.self, from: UsageSnapshot.encoder().encode(s))
    expect(decoded == s)
}

// MARK: - Minimal runner

nonisolated(unsafe) var failures = 0

func expect(_ condition: @autoclosure () -> Bool, file: StaticString = #fileID, line: UInt = #line) {
    if !condition() { fail("expectation failed", file: file, line: line) }
}

func fail(_ message: String, file: StaticString = #fileID, line: UInt = #line) {
    failures += 1
    print("    FAIL \(file):\(line) \(message)")
}

@main
struct SelfTest {
    static func main() throws {
        let tests: [(String, () throws -> Void)] = [
            ("parsesWeeklyOnlyResponse", parsesWeeklyOnlyResponse),
            ("parsesSessionAndWeeklyAndLimitReached", parsesSessionAndWeeklyAndLimitReached),
            ("ordinaryUsageBlockedCountsAsReached", ordinaryUsageBlockedCountsAsReached),
            ("errorResponses", errorResponses),
            ("findsResponseLineAmongNotifications", findsResponseLineAmongNotifications),
            ("requestIsReadOnly", requestIsReadOnly),
            ("authStatusAloneNeverYieldsLimits", authStatusAloneNeverYieldsLimits),
            ("statuslineBridgeParsing", statuslineBridgeParsing),
            ("bridgeStateAndSnapshot", bridgeStateAndSnapshot),
            ("windowClassification", windowClassification),
            ("reducerKeepsLastGoodValuesOnFailure", reducerKeepsLastGoodValuesOnFailure),
            ("displayStates", displayStates),
            ("resetPassedAndFormatting", resetPassedAndFormatting),
            ("snapshotRoundTrips", snapshotRoundTrips),
        ]
        for (name, body) in tests {
            let before = failures
            try body()
            print("\(failures == before ? "ok  " : "FAIL") \(name)")
        }
        print("\(tests.count) tests, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
