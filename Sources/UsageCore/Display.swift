import Foundation

public enum DisplayState: Equatable, Sendable {
    case fresh
    case stale
    /// Latest attempt failed. `hasData` tells whether older values are still shown.
    case error(hasData: Bool)
    case unavailable
    /// Queryable, but no attempt has finished yet.
    case loading
}

public enum Display {
    public static func state(of p: ProviderSnapshot, now: Date,
                             staleAfter: TimeInterval = SharedConfig.staleAfter) -> DisplayState {
        guard p.queryable else { return .unavailable }
        if p.lastError != nil { return .error(hasData: p.fetchedAt != nil) }
        guard let fetchedAt = p.fetchedAt else { return .loading }
        return now.timeIntervalSince(fetchedAt) > staleAfter ? .stale : .fresh
    }

    /// True when the window's reset time passed after the value was fetched, so the percentage is outdated.
    public static func resetPassed(_ w: LimitWindow, now: Date) -> Bool {
        guard let r = w.resetsAt else { return false }
        return r <= now
    }

    public static func stateLabel(_ s: DisplayState) -> String {
        switch s {
        case .fresh: return "정상"
        case .stale: return "오래됨"
        case .error(let hasData): return hasData ? "오류 · 이전 값" : "오류"
        case .unavailable: return "조회 불가"
        case .loading: return "조회 중"
        }
    }

    public static func percent(_ v: Double) -> String {
        v == v.rounded() ? "\(Int(v))%" : String(format: "%.1f%%", v)
    }

    public static func slotTitle(_ kind: WindowKind, window: LimitWindow?) -> String {
        switch kind {
        case .session:
            if let m = window?.windowMinutes { return "세션 (\(durationLabel(minutes: m)))" }
            return "세션"
        case .weekly: return "주간"
        case .other:
            if let m = window?.windowMinutes { return "기타 (\(durationLabel(minutes: m)))" }
            return "기타"
        }
    }

    public static func durationLabel(minutes: Int) -> String {
        if minutes % (24 * 60) == 0 { return "\(minutes / (24 * 60))일" }
        if minutes % 60 == 0 { return "\(minutes / 60)시간" }
        return "\(minutes)분"
    }

    public static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }

    public static func dayAndTime(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.timeZone = timeZone
        f.dateFormat = "M/d(E) HH:mm"
        return f.string(from: date)
    }

    public static func until(_ date: Date, now: Date) -> String {
        let s = Int(date.timeIntervalSince(now))
        if s <= 0 { return "시각 경과" }
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "\(d)일 \(h)시간 후" }
        if h > 0 { return "\(h)시간 \(m)분 후" }
        return "\(max(1, m))분 후"
    }

    public static func age(since date: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "방금" }
        if s < 3600 { return "\(s / 60)분 전" }
        if s < 86400 { return "\(s / 3600)시간 전" }
        return "\(s / 86400)일 전"
    }
}
