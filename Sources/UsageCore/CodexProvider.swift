import Foundation

/// Reads ChatGPT-subscription Codex rate limits through the official CLI's own
/// `codex app-server` JSON-RPC interface (`account/rateLimits/read`).
/// The CLI handles authentication itself; this code never touches credentials.
public enum CodexProvider {
    public static let source = "codex app-server · account/rateLimits/read"

    static let requestID = 2

    public static var requestPayload: Data {
        let lines = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"usage-widget","title":"Usage Widget","version":"0.1.0"}}}"#,
            #"{"jsonrpc":"2.0","method":"initialized"}"#,
            // Read-only usage poll. excludeResetCreditDetails keeps it to the plain usage read.
            #"{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read","params":{"excludeResetCreditDetails":true}}"#,
        ]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    public static func fetch(timeout: TimeInterval = 20) -> FetchResult {
        guard let cli = ProcessRunner.locate("codex", overrideEnv: "USAGEWIDGET_CODEX_PATH") else {
            return .unavailable(reason: "codex CLI를 찾을 수 없습니다", plan: nil)
        }
        do {
            let output = try ProcessRunner.run(executable: cli, arguments: ["app-server"], stdin: requestPayload,
                                               timeout: timeout) { responseLine(in: $0) != nil }
            guard let line = responseLine(in: output) else {
                return .failure(message: "codex app-server가 응답 없이 종료했습니다")
            }
            return parseResponse(line)
        } catch ProcessRunnerError.timedOut {
            return .failure(message: "codex app-server 응답 시간 초과 (\(Int(timeout))초)")
        } catch {
            return .failure(message: "codex 실행 실패: \(error)")
        }
    }

    /// Finds the complete JSON-RPC line answering our rate-limit request.
    public static func responseLine(in output: Data) -> Data? {
        for line in output.split(separator: UInt8(ascii: "\n")) {
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  (obj["id"] as? Int) == requestID else { continue }
            return Data(line)
        }
        return nil
    }

    public static func parseResponse(_ data: Data) -> FetchResult {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(message: "응답을 해석할 수 없습니다")
        }
        if let error = obj["error"] as? [String: Any] {
            let message = (error["message"] as? String) ?? "알 수 없는 오류"
            let lowered = message.lowercased()
            if lowered.contains("auth") || lowered.contains("login") || lowered.contains("logged") {
                return .unavailable(reason: "Codex 로그인이 필요합니다: \(message)", plan: nil)
            }
            return .failure(message: "Codex 오류: \(message)")
        }
        guard let result = obj["result"] as? [String: Any] else {
            return .failure(message: "응답에 result가 없습니다")
        }
        let byID = result["rateLimitsByLimitId"] as? [String: Any]
        guard let limits = (byID?["codex"] as? [String: Any]) ?? (result["rateLimits"] as? [String: Any]) else {
            return .failure(message: "응답에 rateLimits가 없습니다")
        }
        var windows: [LimitWindow] = []
        for key in ["primary", "secondary"] {
            guard let w = limits[key] as? [String: Any], let used = (w["usedPercent"] as? NSNumber)?.doubleValue else { continue }
            let minutes = (w["windowDurationMins"] as? NSNumber)?.intValue
            let resets = (w["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            windows.append(LimitWindow(kind: LimitWindow.classify(minutes: minutes), usedPercent: used,
                                       windowMinutes: minutes, resetsAt: resets))
        }
        let reached = !(limits["rateLimitReachedType"] is NSNull) && limits["rateLimitReachedType"] != nil
            || (result["ordinaryUsageAllowed"] as? Bool) == false
        return .success(plan: limits["planType"] as? String, windows: windows, limitReached: reached)
    }
}
