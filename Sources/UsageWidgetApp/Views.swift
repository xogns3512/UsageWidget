import SwiftUI
import UsageCore

@main
struct UsageWidgetApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: model.hasProblem ? "exclamationmark.triangle" : "gauge.with.dots.needle.33percent")
                if let text = model.menuBarText { Text(text) }
            }
        }
        .menuBarExtraStyle(.window)

        // Separate menu bar item for this Mac's resource usage.
        MenuBarExtra {
            SystemPanelView(system: model.system)
        } label: {
            SystemMenuLabel(system: model.system)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menu bar text for the system item: current CPU usage, refreshed with each sample.
struct SystemMenuLabel: View {
    @ObservedObject var system: SystemModel

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "cpu")
            if let cpu = system.snapshot?.cpuPercent { Text("\(Int(cpu.rounded()))%") }
        }
    }
}

struct SystemPanelView: View {
    let system: SystemModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SystemSection(system: system)
            Divider()
            Text("약 \(Int(SharedConfig.systemSampleInterval))초마다 측정한 순간값입니다. 데스크톱 위젯은 macOS가 허용하는 시점에만 갱신되며 CPU·GPU는 최근 1분 평균을 표시합니다.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("종료") { NSApplication.shared.terminate(nil) }.controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

struct PanelView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("구독 사용량 한도").font(.headline)
                Spacer()
                if model.isRefreshing { ProgressView().controlSize(.small) }
                Button {
                    model.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(model.isRefreshing)
                .help("지금 새로 고침")
            }
            if let snapshot = model.snapshot {
                ForEach(snapshot.providers, id: \.provider) { provider in
                    ProviderCard(provider: provider, now: model.now)
                }
            } else {
                Text("처음 조회하는 중…").foregroundStyle(.secondary)
            }
            if let error = model.server.startError {
                Label("위젯용 로컬 포트를 열지 못했습니다: \(error)", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            Group {
                if let fetched = model.server.lastWidgetFetch {
                    Text("위젯이 마지막으로 값을 가져간 시각 \(Display.clock(fetched)) (\(Display.age(since: fetched, now: model.now)))")
                } else {
                    Text("앱 시작 후 위젯이 아직 값을 가져가지 않았습니다")
                }
            }
            .font(.caption2).foregroundStyle(.secondary)
            Divider()
            Text("구독 플랜의 사용 한도입니다. API 과금·크레딧 잔액과는 별개입니다. 메뉴 막대는 약 \(Int(SharedConfig.pollInterval))초마다 조회하고, 데스크톱 위젯은 macOS가 허용하는 시점에만 갱신됩니다.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("종료") { NSApplication.shared.terminate(nil) }.controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

struct StateBadge: View {
    let state: DisplayState

    var color: Color {
        switch state {
        case .fresh: return .green
        case .stale: return .orange
        case .error: return .red
        case .unavailable, .loading: return .gray
        }
    }

    var body: some View {
        Text(Display.stateLabel(state))
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

struct ProviderCard: View {
    let provider: ProviderSnapshot
    let now: Date

    var body: some View {
        let state = Display.state(of: provider, now: now)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(provider.provider.displayName).font(.subheadline.weight(.semibold))
                if let plan = provider.plan { Text(plan).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                StateBadge(state: state)
            }
            switch state {
            case .unavailable:
                Label(provider.unavailableReason ?? "조회할 수 없습니다", systemImage: "nosign")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("세션·주간 한도: 표시할 실제 값 없음").font(.caption2).foregroundStyle(.tertiary)
            case .loading:
                Text("조회 중…").font(.caption).foregroundStyle(.secondary)
            default:
                if provider.limitReached {
                    Label("한도에 도달했거나 사용이 차단된 상태입니다", systemImage: "hand.raised.fill")
                        .font(.caption).foregroundStyle(.red)
                }
                if provider.fetchedAt != nil {
                    ForEach([WindowKind.session, .weekly], id: \.self) { kind in
                        WindowRow(kind: kind, window: provider.window(kind), now: now, dimmed: state != .fresh)
                    }
                    ForEach(Array(provider.windows.filter { $0.kind == .other }.enumerated()), id: \.offset) { _, w in
                        WindowRow(kind: .other, window: w, now: now, dimmed: state != .fresh)
                    }
                }
                if let error = provider.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                if case .stale = state {
                    Label("마지막 성공 조회가 \(Int(SharedConfig.staleAfter / 60))분 이상 지났습니다", systemImage: "clock.badge.exclamationmark")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            footer
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder var footer: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let fetched = provider.fetchedAt {
                Text("마지막 갱신 \(Display.clock(fetched)) (\(Display.age(since: fetched, now: now)))")
            }
            if provider.lastError != nil, let attempt = provider.lastAttemptAt {
                Text("마지막 시도 \(Display.clock(attempt)) 실패")
            }
            if !provider.queryable, let attempt = provider.lastAttemptAt {
                Text("상태 확인 \(Display.clock(attempt))")
            }
            Text("출처: \(provider.source)")
        }
        .font(.caption2).foregroundStyle(.tertiary)
    }
}

struct WindowRow: View {
    let kind: WindowKind
    let window: LimitWindow?
    let now: Date
    let dimmed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let window {
                let passed = Display.resetPassed(window, now: now)
                HStack {
                    Text(Display.slotTitle(kind, window: window)).font(.caption.weight(.medium))
                    Spacer()
                    Text("남음 \(Display.percent(window.remainingPercent)) · 사용 \(Display.percent(window.usedPercent))")
                        .font(.caption.monospacedDigit())
                }
                ProgressView(value: min(100, max(0, window.usedPercent)), total: 100)
                    .tint(window.usedPercent >= 90 ? .red : window.usedPercent >= 70 ? .orange : .accentColor)
                if passed {
                    Text("초기화 시각이 지났습니다 — 위 값은 초기화 전 값입니다").font(.caption2).foregroundStyle(.orange)
                } else if let resets = window.resetsAt {
                    Text("초기화 \(Display.dayAndTime(resets)) · \(Display.until(resets, now: now))")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text("초기화 시각: 서비스가 제공하지 않음").font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    Text(Display.slotTitle(kind, window: nil)).font(.caption.weight(.medium))
                    Spacer()
                    Text("서비스 응답에 없음").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .opacity(dimmed ? 0.6 : 1)
    }
}

/// Live readings of this Mac, refreshed every couple of seconds while the panel is open.
struct SystemSection: View {
    @ObservedObject var system: SystemModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("이 Mac 사용 현황").font(.headline)
                Spacer()
                if let s = system.snapshot {
                    Text("발열 \(s.thermal.label)").font(.caption2)
                        .foregroundStyle(s.thermal == .nominal ? Color.secondary : Color.orange)
                }
            }
            if let s = system.snapshot {
                meter("CPU", s.cpuPercent, detail: "\(s.coreCount)코어")
                meter("GPU", s.gpuPercent, detail: nil)
                meter("메모리", s.memoryPercent,
                      detail: s.memoryUsed.map { "\(SystemMath.bytes($0)) / \(SystemMath.bytes(s.memoryTotal))" })
                meter("디스크", s.diskUsedPercent,
                      detail: s.diskAvailable.map { "여유 \(SystemMath.bytes(UInt64(max(0, $0))))" })
                if let battery = s.batteryPercent {
                    meter("배터리", Double(battery), detail: s.batteryCharging == true ? "충전 중" : nil, warnHigh: false)
                }
            } else {
                Text("측정 중…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func meter(_ title: String, _ value: Double?, detail: String?, warnHigh: Bool = true) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.caption.weight(.medium)).frame(width: 44, alignment: .leading)
            if let value {
                ProgressView(value: min(100, max(0, value)), total: 100)
                    .tint(!warnHigh ? (value <= 20 ? .red : .accentColor) : value >= 90 ? .red : value >= 70 ? .orange : .accentColor)
                Text("\(Int(value.rounded()))%").font(.caption.monospacedDigit()).frame(width: 36, alignment: .trailing)
            } else {
                Text("읽을 수 없음").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            if let detail {
                Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1).frame(width: 96, alignment: .trailing)
            }
        }
    }
}
