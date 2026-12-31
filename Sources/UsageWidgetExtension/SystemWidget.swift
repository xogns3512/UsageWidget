import SwiftUI
import UsageCore
import WidgetKit

struct SystemStatsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SharedConfig.systemWidgetKind, provider: SystemTimelineProvider()) { entry in
            SystemWidgetView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("이 Mac 사용 현황")
        .description("CPU·GPU·메모리·디스크 사용 현황. 실시간이 아니며, 갱신 시점은 macOS가 정합니다.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct SystemEntry: TimelineEntry {
    let date: Date
    /// nil when no reading was received. System readings are never cached: an old CPU value says nothing.
    let snapshot: SystemSnapshot?
    let appReachable: Bool
}

struct SystemTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> SystemEntry {
        SystemEntry(date: Date(), snapshot: nil, appReachable: true)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (SystemEntry) -> Void) {
        load { completion($0) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<SystemEntry>) -> Void) {
        load { first in
            // A second entry flips the same reading to "stale" if macOS has not reloaded by then.
            var entries = [first]
            if let sampled = first.snapshot?.sampledAt {
                let staleAt = sampled.addingTimeInterval(SharedConfig.systemStaleAfter + 1)
                if staleAt > first.date {
                    entries.append(SystemEntry(date: staleAt, snapshot: first.snapshot, appReachable: first.appReachable))
                }
            }
            completion(Timeline(entries: entries, policy: .after(first.date.addingTimeInterval(5 * 60))))
        }
    }

    private func load(_ completion: @escaping @Sendable (SystemEntry) -> Void) {
        var request = URLRequest(url: SharedConfig.systemURL, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 4
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let now = Date()
            guard let data else { return completion(SystemEntry(date: now, snapshot: nil, appReachable: false)) }
            let snapshot = try? UsageSnapshot.decoder().decode(SystemSnapshot.self, from: data)
            completion(SystemEntry(date: now, snapshot: snapshot, appReachable: true))
        }.resume()
    }
}

struct SystemWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SystemEntry

    private var stale: Bool {
        guard let s = entry.snapshot else { return false }
        return entry.date.timeIntervalSince(s.sampledAt) > SharedConfig.systemStaleAfter
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("이 Mac").font(.caption.weight(.semibold))
                Spacer(minLength: 0)
                if stale { Text("오래됨").font(.system(size: 8, weight: .semibold)).foregroundStyle(.orange) }
            }
            if let s = entry.snapshot {
                if family == .systemMedium {
                    HStack(alignment: .top, spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            meter("CPU", s.cpuAverage ?? s.cpuPercent)
                            meter("GPU", s.gpuAverage ?? s.gpuPercent)
                            meter("메모리", s.memoryPercent)
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            meter("디스크", s.diskUsedPercent)
                            if let battery = s.batteryPercent {
                                meter(s.batteryCharging == true ? "배터리 ⚡" : "배터리", Double(battery), lowIsBad: true)
                            }
                            detail(s)
                        }
                    }
                } else {
                    meter("CPU", s.cpuAverage ?? s.cpuPercent)
                    meter("GPU", s.gpuAverage ?? s.gpuPercent)
                    meter("메모리", s.memoryPercent)
                    meter("디스크", s.diskUsedPercent)
                }
            } else {
                Text(entry.appReachable ? "측정값 없음" : "메뉴 막대 앱 미실행")
                    .font(.caption2).foregroundStyle(entry.appReachable ? Color.secondary : Color.orange)
            }
            Spacer(minLength: 0)
            footer
        }
        .opacity(stale ? 0.6 : 1)
    }

    private func detail(_ s: SystemSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if let used = s.memoryUsed {
                Text("메모리 \(SystemMath.bytes(used)) / \(SystemMath.bytes(s.memoryTotal))")
            }
            if let free = s.diskAvailable {
                Text("디스크 여유 \(SystemMath.bytes(UInt64(max(0, free))))")
            }
            Text("발열 \(s.thermal.label)").foregroundStyle(s.thermal == .nominal ? Color.secondary : Color.orange)
        }
        .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
    }

    private var footer: some View {
        Group {
            if let s = entry.snapshot {
                let span = s.averageSeconds >= 5 ? "CPU·GPU \(s.averageSeconds)초 평균" : "CPU·GPU 순간값"
                Text("\(Display.clock(s.sampledAt)) 기준 · \(span)")
            } else {
                Text("실시간 아님")
            }
        }
        .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
    }

    private func meter(_ title: String, _ value: Double?, lowIsBad: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(title).font(.caption2)
                Spacer(minLength: 0)
                if let value {
                    Text("\(Int(value.rounded()))%").font(.caption2.monospacedDigit().weight(.medium))
                } else {
                    Text("읽을 수 없음").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if let value {
                ProgressView(value: min(100, max(0, value)), total: 100)
                    .tint(lowIsBad ? (value <= 20 ? .red : .accentColor) : value >= 90 ? .red : value >= 70 ? .orange : .accentColor)
            }
        }
    }
}
