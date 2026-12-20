import SwiftUI
import UsageCore
import WidgetKit

@main
struct UsageWidgetBundle: WidgetBundle {
    var body: some Widget { UsageLimitsWidget() }
}

struct UsageLimitsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SharedConfig.widgetKind, provider: UsageTimelineProvider()) { entry in
            UsageWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("구독 사용량 한도")
        .description("Codex·Claude 구독 한도와 초기화 시각. 갱신 시점은 macOS가 정합니다.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct UsageEntry: TimelineEntry {
    let date: Date
    /// nil means no real data has ever been received; the view then shows dashes, never sample numbers.
    let snapshot: UsageSnapshot?
    /// False when the menu bar app did not answer and `snapshot` comes from the widget's own cache.
    let appReachable: Bool
}

struct UsageTimelineProvider: TimelineProvider {
    private static let cacheKey = "lastSnapshot"

    func placeholder(in context: Context) -> UsageEntry {
        UsageEntry(date: Date(), snapshot: nil, appReachable: true)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (UsageEntry) -> Void) {
        load { completion($0) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<UsageEntry>) -> Void) {
        load { first in
            // Extra entries re-render the same data at moments its meaning changes
            // (turns stale, a window's reset time passes) without needing a new fetch.
            let horizon = first.date.addingTimeInterval(15 * 60)
            var moments: [Date] = []
            for p in first.snapshot?.providers ?? [] {
                if let f = p.fetchedAt { moments.append(f.addingTimeInterval(SharedConfig.staleAfter + 1)) }
                moments += p.windows.compactMap(\.resetsAt)
            }
            let extra = Set(moments.filter { $0 > first.date && $0 < horizon }).sorted().map {
                UsageEntry(date: $0, snapshot: first.snapshot, appReachable: first.appReachable)
            }
            completion(Timeline(entries: [first] + extra, policy: .after(horizon)))
        }
    }

    private func load(_ completion: @escaping @Sendable (UsageEntry) -> Void) {
        var request = URLRequest(url: SharedConfig.snapshotURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 4
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let now = Date()
            if let data, let snapshot = try? UsageSnapshot.decoder().decode(UsageSnapshot.self, from: data) {
                UserDefaults.standard.set(data, forKey: Self.cacheKey)
                completion(UsageEntry(date: now, snapshot: snapshot, appReachable: true))
            } else {
                let cached = UserDefaults.standard.data(forKey: Self.cacheKey)
                    .flatMap { try? UsageSnapshot.decoder().decode(UsageSnapshot.self, from: $0) }
                completion(UsageEntry(date: now, snapshot: cached, appReachable: false))
            }
        }.resume()
    }
}

struct UsageWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: UsageEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if family == .systemMedium {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(ProviderID.allCases, id: \.self) { id in
                        ProviderColumn(id: id, provider: entry.snapshot?.provider(id), entry: entry, compact: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                ForEach(ProviderID.allCases, id: \.self) { id in
                    ProviderColumn(id: id, provider: entry.snapshot?.provider(id), entry: entry, compact: true)
                }
            }
            Spacer(minLength: 0)
            footer
        }
    }

    private var footer: some View {
        Group {
            if !entry.appReachable {
                Text(entry.snapshot == nil ? "메뉴 막대 앱 미실행 · 데이터 없음" : "메뉴 막대 앱 미실행 · 저장된 값")
                    .foregroundStyle(.orange)
            } else if let latest = entry.snapshot?.providers.compactMap(\.fetchedAt).max() {
                Text("갱신 \(Display.clock(latest)) · 구독 한도")
            } else {
                Text("구독 한도")
            }
        }
        .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
    }
}

struct ProviderColumn: View {
    let id: ProviderID
    let provider: ProviderSnapshot?
    let entry: UsageEntry
    let compact: Bool

    private var state: DisplayState? { provider.map { Display.state(of: $0, now: entry.date) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(id.displayName).font(.caption.weight(.semibold))
                Spacer(minLength: 0)
                if let state { badge(state) }
            }
            if let provider, let state {
                switch state {
                case .unavailable:
                    Text(compact ? "한도 조회 불가" : "한도 조회 불가\n공식 조회 인터페이스 없음")
                        .font(.caption2).foregroundStyle(.secondary)
                case .loading:
                    Text("조회 중").font(.caption2).foregroundStyle(.secondary)
                default:
                    if provider.fetchedAt == nil {
                        Text("값 없음").font(.caption2).foregroundStyle(.secondary)
                    } else {
                        let kinds: [WindowKind] = compact ? [.session, .weekly].filter { provider.window($0) != nil } : [.session, .weekly]
                        ForEach(kinds, id: \.self) { kind in
                            row(kind, provider.window(kind), dimmed: state != .fresh)
                        }
                        if provider.limitReached {
                            Text("한도 도달").font(.caption2.weight(.semibold)).foregroundStyle(.red)
                        }
                    }
                }
            } else {
                Text("—").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func badge(_ state: DisplayState) -> some View {
        let color: Color = {
            switch state {
            case .fresh: return .green
            case .stale: return .orange
            case .error: return .red
            case .unavailable, .loading: return .gray
            }
        }()
        return Text(Display.stateLabel(state)).font(.system(size: 8, weight: .semibold)).foregroundStyle(color).lineLimit(1)
    }

    @ViewBuilder private func row(_ kind: WindowKind, _ window: LimitWindow?, dimmed: Bool) -> some View {
        let title = kind == .session ? "세션" : "주간"
        if let window {
            let passed = Display.resetPassed(window, now: entry.date)
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(title).font(.caption2)
                    Spacer(minLength: 0)
                    Text("남음 \(Display.percent(window.remainingPercent))").font(.caption2.monospacedDigit().weight(.medium))
                }
                ProgressView(value: min(100, max(0, window.usedPercent)), total: 100)
                    .tint(window.usedPercent >= 90 ? .red : window.usedPercent >= 70 ? .orange : .accentColor)
                if !compact {
                    Group {
                        if passed {
                            Text("초기화 시각 경과 · 이전 값").foregroundStyle(.orange)
                        } else if let resets = window.resetsAt {
                            Text("초기화 \(Display.dayAndTime(resets))").foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .opacity(dimmed || passed ? 0.6 : 1)
        } else {
            HStack {
                Text(title).font(.caption2)
                Spacer(minLength: 0)
                Text("응답에 없음").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}
