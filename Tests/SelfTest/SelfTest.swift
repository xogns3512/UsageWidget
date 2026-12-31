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

func staleSessionPostsDoNotOverwriteNewerValues() {
    func post(_ body: String, _ prev: ClaudeBridgeState?, _ at: TimeInterval) -> ClaudeBridgeState? {
        ClaudeBridgeState.receiving(json(body), previous: prev, now: t0.addingTimeInterval(at))
    }
    let busy = post(#"{"rate_limits":{"five_hour":{"used_percentage":12,"resets_at":1800010000},"seven_day":{"used_percentage":14,"resets_at":1800500000}}}"#, nil, 0)
    // An idle session repeats older numbers: lower weekly usage, and no 5-hour window at all.
    let idle = post(#"{"rate_limits":{"seven_day":{"used_percentage":11,"resets_at":1800500000}}}"#, busy, 600)
    expect(idle?.windows == busy?.windows)
    expect(idle?.dataAt == t0)
    expect(idle?.lastContact == t0.addingTimeInterval(600))
    // Same window, higher usage: accepted.
    let more = post(#"{"rate_limits":{"five_hour":{"used_percentage":15,"resets_at":1800010000}}}"#, idle, 700)
    expect(more?.windows.map(\.usedPercent) == [15, 14] && more?.dataAt == t0.addingTimeInterval(700))
    // Equal values confirm freshness.
    let same = post(#"{"rate_limits":{"five_hour":{"used_percentage":15,"resets_at":1800010030}}}"#, more, 800)
    expect(same?.dataAt == t0.addingTimeInterval(800))
    // A later reset time is a new window, even though usage dropped.
    let rolled = post(#"{"rate_limits":{"five_hour":{"used_percentage":1,"resets_at":1800028000}}}"#, same, 900)
    expect(rolled?.windows.first?.usedPercent == 1 && rolled?.dataAt == t0.addingTimeInterval(900))
    // ...and a leftover post from the previous window is ignored.
    let leftover = post(#"{"rate_limits":{"five_hour":{"used_percentage":99,"resets_at":1800010000}}}"#, rolled, 950)
    expect(leftover?.windows.first?.usedPercent == 1 && leftover?.dataAt == t0.addingTimeInterval(900))
}

func readerKeepsClaudeValuesAcrossAppRestart() {
    let w = LimitWindow(kind: .weekly, usedPercent: 15, windowMinutes: 10080, resetsAt: nil)
    let loggedIn = FetchResult.unavailable(reason: ClaudeProvider.noInterface, plan: "team")
    let withData = ClaudeProvider.snapshot(auth: loggedIn, bridge: ClaudeBridgeState(lastContact: t0, windows: [w], dataAt: t0), now: t0)
    let earlier = UsageSnapshot(generatedAt: t0, providers: [withData])
    let later = t0.addingTimeInterval(3600)

    let afterRestart = UsageSnapshot(generatedAt: later, providers: [ClaudeProvider.snapshot(auth: loggedIn, bridge: nil, now: later)])
    let kept = afterRestart.keepingEarlierClaudeValues(from: earlier).provider(.claude)
    expect(kept?.windows == [w] && kept?.fetchedAt == t0)
    expect(kept.map { Display.state(of: $0, now: later) } == .stale)

    // Logged out is a real state change: earlier values are not carried over.
    let loggedOut = UsageSnapshot(generatedAt: later, providers: [
        ClaudeProvider.snapshot(auth: .unavailable(reason: "Claude에 로그인되어 있지 않습니다", plan: nil), bridge: nil, now: later)])
    expect(loggedOut.keepingEarlierClaudeValues(from: earlier) == loggedOut)
    expect(afterRestart.keepingEarlierClaudeValues(from: nil) == afterRestart)
    expect(afterRestart.keepingEarlierClaudeValues(from: afterRestart) == afterRestart)
    expect(earlier.keepingEarlierClaudeValues(from: afterRestart) == earlier)
}

func systemMath() {
    expect(CPUTicks.usage(from: CPUTicks(busy: 100, total: 1000), to: CPUTicks(busy: 150, total: 1200)) == 25)
    expect(CPUTicks.usage(from: CPUTicks(busy: 0, total: 0), to: CPUTicks(busy: 500, total: 500)) == 100)
    // No elapsed time, or counters that went backwards, give no reading rather than 0%.
    expect(CPUTicks.usage(from: CPUTicks(busy: 1, total: 10), to: CPUTicks(busy: 1, total: 10)) == nil)
    expect(CPUTicks.usage(from: CPUTicks(busy: 9, total: 10), to: CPUTicks(busy: 1, total: 20)) == nil)

    var avg = RollingAverage(window: 60)
    expect(avg.average == nil && avg.covered == 0)
    avg.add(10, at: t0)
    avg.add(30, at: t0.addingTimeInterval(30))
    expect(avg.average == 20 && avg.covered == 30)
    avg.add(50, at: t0.addingTimeInterval(70))          // the t0 sample is now older than the window
    expect(avg.average == 40 && avg.covered == 40)

    expect(SystemMath.memoryUsedPages(internalPages: 100, purgeable: 10, wired: 20, compressor: 5) == 115)
    expect(SystemMath.memoryUsedPages(internalPages: 5, purgeable: 10, wired: 20, compressor: 5) == 25)
    expect(SystemMath.bytes(17_179_869_184) == "16.0GB")
    expect(SystemMath.bytes(536_870_912) == "512MB")
    expect(SystemMath.bytes(536_870_912_000) == "500GB")
}

func systemSnapshotDerivedValuesAndRoundTrip() throws {
    var s = SystemSnapshot(sampledAt: t0, averageSeconds: 60, cpuPercent: 12.5, cpuAverage: 20, coreCount: 8,
                           gpuPercent: nil, gpuAverage: nil, memoryUsed: 8, memoryTotal: 16,
                           diskAvailable: 25, diskTotal: 100, batteryPercent: nil, batteryCharging: nil, thermal: .fair)
    expect(s.memoryPercent == 50 && s.diskUsedPercent == 75)
    let decoded = try UsageSnapshot.decoder().decode(SystemSnapshot.self, from: UsageSnapshot.encoder().encode(s))
    expect(decoded == s && decoded.gpuPercent == nil)
    s.memoryUsed = nil
    s.diskAvailable = nil
    expect(s.memoryPercent == nil && s.diskUsedPercent == nil)
    expect(ThermalLevel(.serious) == .serious && ThermalLevel.nominal.label == "정상")
}

func liveSystemSampleIsPlausible() {
    let sampler = SystemSampler()
    Thread.sleep(forTimeInterval: 0.3)
    let s = sampler.sample()
    expect(s.coreCount > 0 && s.memoryTotal > 0)
    if let cpu = s.cpuPercent { expect((0...100).contains(cpu)) } else { fail("CPU could not be read on this Mac") }
    if let used = s.memoryUsed { expect(used > 0 && used <= s.memoryTotal) } else { fail("memory could not be read") }
    if let gpu = s.gpuPercent { expect((0...100).contains(gpu)) }
    if let free = s.diskAvailable, let total = s.diskTotal { expect(free >= 0 && free <= total) }
    if let battery = s.batteryPercent { expect((0...100).contains(battery)) }
}

func geminiUsageParsing() {
    let ok = json(#"""
    {"status":"SUCCESS","response":"text","command":{"name":"usage","data":{"groups":[
      {"name":"Gemini Models","buckets":[
        {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.75,"reset_time":"2027-01-15T08:00:00Z"},
        {"id":"gemini-5h","window":"5h","remaining_fraction":0.9987,"reset_time":"2027-01-15T10:00:00Z"}]},
      {"name":"Other models","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":0.1}]}]}}}
    """#)
    guard case let .success(plan, windows, reached) = GeminiProvider.parseUsage(ok) else { fail("expected success"); return }
    expect(plan == nil && !reached)
    // Only gemini-* buckets, session first; the other group's 90% used must not leak in.
    expect(windows.map(\.kind) == [.session, .weekly])
    expect(windows.map(\.usedPercent) == [0.1, 25])
    expect(windows[1].resetsAt == ISO8601DateFormatter().date(from: "2027-01-15T08:00:00Z"))

    let exhausted = json(#"{"status":"SUCCESS","command":{"data":{"groups":[{"buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0}]}]}}}"#)
    if case let .success(_, w, reached) = GeminiProvider.parseUsage(exhausted) {
        expect(reached && w[0].usedPercent == 100 && w[0].resetsAt == nil)
    } else { fail("expected exhausted success") }

    if case .failure = GeminiProvider.parseUsage(json(#"{"status":"SUCCESS","command":{"data":{"groups":[{"buckets":[{"id":"3p-5h","window":"5h","remaining_fraction":1}]}]}}}"#)) {} else { fail("no gemini buckets") }
    if case .failure = GeminiProvider.parseUsage(json(#"{"status":"ERROR","response":"quota service unavailable"}"#)) {} else { fail("error status") }
    if case .unavailable = GeminiProvider.parseUsage(json(#"{"status":"ERROR","response":"Please sign in first"}"#)) {} else { fail("login needed") }
    if case .failure = GeminiProvider.parseUsage(json("Gemini Models\tWeekly")) {} else { fail("plain text") }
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
            ("staleSessionPostsDoNotOverwriteNewerValues", staleSessionPostsDoNotOverwriteNewerValues),
            ("readerKeepsClaudeValuesAcrossAppRestart", readerKeepsClaudeValuesAcrossAppRestart),
            ("geminiUsageParsing", geminiUsageParsing),
            ("systemMath", systemMath),
            ("systemSnapshotDerivedValuesAndRoundTrip", systemSnapshotDerivedValuesAndRoundTrip),
            ("liveSystemSampleIsPlausible", liveSystemSampleIsPlausible),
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
