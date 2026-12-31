import Foundation

public enum ProviderID: String, Codable, Sendable, CaseIterable {
    case codex, claude, gemini

    public var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        }
    }
}

public enum WindowKind: String, Codable, Sendable {
    /// Short rolling window (hours), shown as "세션".
    case session
    /// Roughly 7-day window, shown as "주간".
    case weekly
    /// A window the service reported whose length fits neither slot.
    case other
}

/// One subscription rate-limit window, exactly as reported by the service.
public struct LimitWindow: Codable, Equatable, Sendable {
    public var kind: WindowKind
    public var usedPercent: Double
    public var windowMinutes: Int?
    public var resetsAt: Date?

    public init(kind: WindowKind, usedPercent: Double, windowMinutes: Int?, resetsAt: Date?) {
        self.kind = kind
        self.usedPercent = usedPercent
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
    }

    public var remainingPercent: Double { max(0, min(100, 100 - usedPercent)) }

    public static func classify(minutes: Int?) -> WindowKind {
        guard let minutes else { return .other }
        if minutes <= 24 * 60 { return .session }
        if (6 * 24 * 60...8 * 24 * 60).contains(minutes) { return .weekly }
        return .other
    }
}

public struct ProviderSnapshot: Codable, Equatable, Sendable {
    public var provider: ProviderID
    /// False when limits cannot be queried at all (not an error: there is nothing to retry).
    public var queryable: Bool
    public var unavailableReason: String?
    public var plan: String?
    public var windows: [LimitWindow]
    public var limitReached: Bool
    /// Time of the last *successful* fetch that produced `windows`.
    public var fetchedAt: Date?
    public var lastAttemptAt: Date?
    /// Set when the most recent attempt failed; `windows` then holds the last good values.
    public var lastError: String?
    public var source: String

    public init(provider: ProviderID, queryable: Bool, unavailableReason: String? = nil, plan: String? = nil,
                windows: [LimitWindow] = [], limitReached: Bool = false, fetchedAt: Date? = nil,
                lastAttemptAt: Date? = nil, lastError: String? = nil, source: String) {
        self.provider = provider
        self.queryable = queryable
        self.unavailableReason = unavailableReason
        self.plan = plan
        self.windows = windows
        self.limitReached = limitReached
        self.fetchedAt = fetchedAt
        self.lastAttemptAt = lastAttemptAt
        self.lastError = lastError
        self.source = source
    }

    public func window(_ kind: WindowKind) -> LimitWindow? { windows.first { $0.kind == kind } }
}

public struct UsageSnapshot: Codable, Equatable, Sendable {
    public static let currentSchema = 1
    public var schema: Int
    public var generatedAt: Date
    public var providers: [ProviderSnapshot]

    public init(generatedAt: Date, providers: [ProviderSnapshot]) {
        self.schema = Self.currentSchema
        self.generatedAt = generatedAt
        self.providers = providers
    }

    public func provider(_ id: ProviderID) -> ProviderSnapshot? { providers.first { $0.provider == id } }

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}

/// Result of one fetch attempt against a provider.
public enum FetchResult: Equatable, Sendable {
    case success(plan: String?, windows: [LimitWindow], limitReached: Bool)
    /// Limits cannot be queried in this setup (missing CLI, logged out, no supported interface).
    case unavailable(reason: String, plan: String?)
    /// Transient failure; previous values stay on screen, flagged as an error.
    case failure(message: String)
}

public enum SnapshotReducer {
    public static func apply(_ result: FetchResult, to previous: ProviderSnapshot?, provider: ProviderID,
                             source: String, now: Date) -> ProviderSnapshot {
        switch result {
        case let .success(plan, windows, limitReached):
            return ProviderSnapshot(provider: provider, queryable: true, plan: plan, windows: windows,
                                    limitReached: limitReached, fetchedAt: now, lastAttemptAt: now, source: source)
        case let .unavailable(reason, plan):
            return ProviderSnapshot(provider: provider, queryable: false, unavailableReason: reason, plan: plan,
                                    lastAttemptAt: now, source: source)
        case let .failure(message):
            var next = previous.flatMap { $0.queryable ? $0 : nil }
                ?? ProviderSnapshot(provider: provider, queryable: true, source: source)
            next.lastAttemptAt = now
            next.lastError = message
            return next
        }
    }
}

public enum SharedConfig {
    /// Loopback-only port the menu bar app serves the latest snapshot on for the widget.
    public static let port: UInt16 = 47613
    public static var snapshotURL: URL { URL(string: "http://127.0.0.1:\(port)/snapshot.json")! }
    public static let pollInterval: TimeInterval = 60
    /// Data older than this is flagged as stale.
    public static let staleAfter: TimeInterval = 10 * 60
    public static let widgetKind = "UsageLimitsWidget"
    public static var systemURL: URL { URL(string: "http://127.0.0.1:\(port)/system.json")! }
    public static let systemWidgetKind = "SystemStatsWidget"
    public static let systemSampleInterval: TimeInterval = 2
    /// System readings older than this are flagged as stale in the widget.
    public static let systemStaleAfter: TimeInterval = 10 * 60
}
