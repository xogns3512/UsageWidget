import Foundation

/// Reads Gemini model quota through the official Antigravity CLI's own read-only command
/// `agy usage --json`. This is the quota of the Antigravity account the CLI is signed in to;
/// it is not Gemini API billing and not the Gemini app's own limits.
public enum GeminiProvider {
    public static let source = "agy usage --json · Gemini Models"

    public static func fetch(timeout: TimeInterval = 20) -> FetchResult {
        guard let cli = ProcessRunner.locate("agy", overrideEnv: "USAGEWIDGET_AGY_PATH") else {
            return .unavailable(reason: "Antigravity CLI(agy)를 찾을 수 없습니다", plan: nil)
        }
        do {
            return parseUsage(try ProcessRunner.run(executable: cli, arguments: ["usage", "--json"], timeout: timeout))
        } catch ProcessRunnerError.timedOut {
            return .failure(message: "agy usage 응답 시간 초과 (\(Int(timeout))초)")
        } catch {
            return .failure(message: "agy 실행 실패: \(error)")
        }
    }

    public static func parseUsage(_ data: Data) -> FetchResult {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(message: "agy usage 출력을 해석할 수 없습니다")
        }
        let groups = ((obj["command"] as? [String: Any])?["data"] as? [String: Any])?["groups"] as? [[String: Any]]
        guard (obj["status"] as? String) == "SUCCESS", let groups else {
            let detail = ((obj["response"] as? String) ?? (obj["error"] as? String) ?? "").prefix(120)
            let lowered = detail.lowercased()
            if lowered.contains("login") || lowered.contains("sign in") || lowered.contains("logged") || lowered.contains("auth") {
                return .unavailable(reason: "Antigravity 로그인이 필요합니다: \(detail)", plan: nil)
            }
            return .failure(message: "agy usage 실패: \(detail.isEmpty ? "상태 \(obj["status"] ?? "없음")" : String(detail))")
        }
        // Antigravity also reports a separate quota for third-party models; only the Gemini buckets are shown.
        let buckets = groups.flatMap { ($0["buckets"] as? [[String: Any]]) ?? [] }
            .filter { (($0["id"] as? String) ?? "").hasPrefix("gemini-") }
        guard !buckets.isEmpty else { return .failure(message: "agy usage 응답에 Gemini 한도가 없습니다") }

        let iso = ISO8601DateFormatter()
        var windows: [LimitWindow] = []
        for bucket in buckets {
            guard let remaining = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue else { continue }
            let (kind, minutes): (WindowKind, Int?)
            switch bucket["window"] as? String {
            case "5h": (kind, minutes) = (.session, 300)
            case "weekly": (kind, minutes) = (.weekly, 10080)
            default: (kind, minutes) = (.other, nil)
            }
            let used = ((1 - max(0, min(1, remaining))) * 1000).rounded() / 10
            let resets = (bucket["reset_time"] as? String).flatMap { iso.date(from: $0) }
            windows.append(LimitWindow(kind: kind, usedPercent: used, windowMinutes: minutes, resetsAt: resets))
        }
        guard !windows.isEmpty else { return .failure(message: "agy usage 응답에 남은 비율이 없습니다") }
        windows.sort { ($0.windowMinutes ?? .max) < ($1.windowMinutes ?? .max) }
        return .success(plan: nil, windows: windows, limitReached: windows.contains { $0.usedPercent >= 100 })
    }
}
