import Foundation
import UsageCore

/// Prints one live snapshot as JSON plus a human-readable summary. For checking the real connection.
/// With `--system`, prints one reading of this Mac's resource usage instead.
@main
struct Probe {
    static func main() {
        if CommandLine.arguments.contains("--system") {
            let sampler = SystemSampler()
            Thread.sleep(forTimeInterval: 1)
            let encoder = UsageSnapshot.encoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: (try? encoder.encode(sampler.sample())) ?? Data(), as: UTF8.self))
            return
        }
        let snapshot = UsageFetcher.refresh(previous: nil)
        let encoder = UsageSnapshot.encoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: (try? encoder.encode(snapshot)) ?? Data(), as: UTF8.self))
        let now = Date()
        for p in snapshot.providers {
            let state = Display.stateLabel(Display.state(of: p, now: now))
            FileHandle.standardError.write(Data("[\(p.provider.displayName)] \(state) plan=\(p.plan ?? "-") \(p.unavailableReason ?? p.lastError ?? "")\n".utf8))
            for w in p.windows {
                let reset = w.resetsAt.map { "\(Display.dayAndTime($0)) (\(Display.until($0, now: now)))" } ?? "-"
                FileHandle.standardError.write(Data("  \(Display.slotTitle(w.kind, window: w)): 사용 \(Display.percent(w.usedPercent)) / 남음 \(Display.percent(w.remainingPercent)), 초기화 \(reset)\n".utf8))
            }
        }
    }
}
