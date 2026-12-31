import Foundation
import IOKit
import IOKit.ps

/// One reading of this Mac's resource usage. Every optional is nil when the value could not be read;
/// nothing is estimated or filled in.
public struct SystemSnapshot: Codable, Equatable, Sendable {
    public var sampledAt: Date
    /// Seconds of history the `*Average` fields actually cover (shorter right after launch).
    public var averageSeconds: Int
    /// CPU busy share across all cores over the last sampling interval, 0–100.
    public var cpuPercent: Double?
    public var cpuAverage: Double?
    public var coreCount: Int
    /// GPU utilization as reported by the graphics driver, 0–100.
    public var gpuPercent: Double?
    public var gpuAverage: Double?
    public var memoryUsed: UInt64?
    public var memoryTotal: UInt64
    public var diskAvailable: Int64?
    public var diskTotal: Int64?
    public var batteryPercent: Int?
    public var batteryCharging: Bool?
    public var thermal: ThermalLevel

    public init(sampledAt: Date, averageSeconds: Int, cpuPercent: Double?, cpuAverage: Double?, coreCount: Int,
                gpuPercent: Double?, gpuAverage: Double?, memoryUsed: UInt64?, memoryTotal: UInt64,
                diskAvailable: Int64?, diskTotal: Int64?, batteryPercent: Int?, batteryCharging: Bool?,
                thermal: ThermalLevel) {
        self.sampledAt = sampledAt
        self.averageSeconds = averageSeconds
        self.cpuPercent = cpuPercent
        self.cpuAverage = cpuAverage
        self.coreCount = coreCount
        self.gpuPercent = gpuPercent
        self.gpuAverage = gpuAverage
        self.memoryUsed = memoryUsed
        self.memoryTotal = memoryTotal
        self.diskAvailable = diskAvailable
        self.diskTotal = diskTotal
        self.batteryPercent = batteryPercent
        self.batteryCharging = batteryCharging
        self.thermal = thermal
    }

    public var memoryPercent: Double? {
        guard let memoryUsed, memoryTotal > 0 else { return nil }
        return Double(memoryUsed) / Double(memoryTotal) * 100
    }

    public var diskUsedPercent: Double? {
        guard let diskAvailable, let diskTotal, diskTotal > 0 else { return nil }
        return Double(diskTotal - diskAvailable) / Double(diskTotal) * 100
    }
}

public enum ThermalLevel: String, Codable, Sendable {
    case nominal, fair, serious, critical, unknown

    public var label: String {
        switch self {
        case .nominal: return "정상"
        case .fair: return "약간 높음"
        case .serious: return "높음"
        case .critical: return "매우 높음"
        case .unknown: return "알 수 없음"
        }
    }

    public init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .unknown
        }
    }
}

/// Cumulative CPU time counters summed over all cores.
public struct CPUTicks: Equatable, Sendable {
    public var busy: UInt64
    public var total: UInt64

    public init(busy: UInt64, total: UInt64) {
        self.busy = busy
        self.total = total
    }

    /// Busy share between two readings, 0–100. nil when no time passed or the counters went backwards.
    public static func usage(from old: CPUTicks, to new: CPUTicks) -> Double? {
        guard new.total > old.total, new.busy >= old.busy else { return nil }
        return min(100, Double(new.busy - old.busy) / Double(new.total - old.total) * 100)
    }
}

/// Mean of the values recorded within a trailing time window.
public struct RollingAverage: Sendable {
    public let window: TimeInterval
    private var samples: [(at: Date, value: Double)] = []

    public init(window: TimeInterval) { self.window = window }

    public mutating func add(_ value: Double, at date: Date) {
        samples.append((date, value))
        samples.removeAll { date.timeIntervalSince($0.at) > window }
    }

    public var average: Double? {
        samples.isEmpty ? nil : samples.reduce(0) { $0 + $1.value } / Double(samples.count)
    }

    /// Seconds between the oldest and newest retained sample.
    public var covered: TimeInterval {
        guard let first = samples.first, let last = samples.last else { return 0 }
        return last.at.timeIntervalSince(first.at)
    }
}

public enum SystemMath {
    /// Memory in use the way Activity Monitor counts it: app memory + wired + compressed.
    public static func memoryUsedPages(internalPages: UInt64, purgeable: UInt64, wired: UInt64, compressor: UInt64) -> UInt64 {
        (internalPages > purgeable ? internalPages - purgeable : 0) + wired + compressor
    }

    public static func bytes(_ value: UInt64) -> String {
        let gb = Double(value) / 1_073_741_824
        if gb >= 100 { return String(format: "%.0fGB", gb) }
        if gb >= 1 { return String(format: "%.1fGB", gb) }
        return String(format: "%.0fMB", Double(value) / 1_048_576)
    }
}

/// Reads live values from the OS. Keeps the previous CPU counters and a rolling history,
/// so call `sample()` at a steady interval from one thread.
public final class SystemSampler {
    public static let averageWindow: TimeInterval = 60

    private var previousTicks: CPUTicks?
    private var cpuHistory = RollingAverage(window: SystemSampler.averageWindow)
    private var gpuHistory = RollingAverage(window: SystemSampler.averageWindow)

    public init() { previousTicks = Self.readTicks() }

    public func sample(now: Date = Date()) -> SystemSnapshot {
        let ticks = Self.readTicks()
        var cpu: Double?
        if let ticks, let previousTicks { cpu = CPUTicks.usage(from: previousTicks, to: ticks) }
        if let ticks { previousTicks = ticks }
        if let cpu { cpuHistory.add(cpu, at: now) }

        let gpu = Self.readGPU()
        if let gpu { gpuHistory.add(gpu, at: now) }

        let disk = Self.readDisk()
        let battery = Self.readBattery()
        return SystemSnapshot(
            sampledAt: now,
            averageSeconds: Int(cpuHistory.covered.rounded()),
            cpuPercent: cpu, cpuAverage: cpuHistory.average,
            coreCount: ProcessInfo.processInfo.activeProcessorCount,
            gpuPercent: gpu, gpuAverage: gpuHistory.average,
            memoryUsed: Self.readMemoryUsed(), memoryTotal: ProcessInfo.processInfo.physicalMemory,
            diskAvailable: disk?.available, diskTotal: disk?.total,
            batteryPercent: battery?.percent, batteryCharging: battery?.charging,
            thermal: ThermalLevel(ProcessInfo.processInfo.thermalState))
    }

    static func readTicks() -> CPUTicks? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        var busy: UInt64 = 0, total: UInt64 = 0
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * Int(CPU_STATE_MAX)
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            busy += user + system + nice
            total += user + system + nice + idle
        }
        return CPUTicks(busy: busy, total: total)
    }

    static func readMemoryUsed() -> UInt64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else { return nil }
        let pages = SystemMath.memoryUsedPages(internalPages: UInt64(stats.internal_page_count),
                                               purgeable: UInt64(stats.purgeable_count),
                                               wired: UInt64(stats.wire_count),
                                               compressor: UInt64(stats.compressor_page_count))
        return pages * UInt64(pageSize)
    }

    /// GPU utilization from the graphics driver's published statistics. nil if no driver reports it.
    static func readGPU() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var highest: Double?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let value = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            highest = max(highest ?? 0, min(100, max(0, value)))
        }
        return highest
    }

    static func readDisk() -> (available: Int64, total: Int64)? {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let available = values.volumeAvailableCapacityForImportantUsage,
              let total = values.volumeTotalCapacity else { return nil }
        return (available, Int64(total))
    }

    /// nil on Macs without a battery.
    static func readBattery() -> (percent: Int, charging: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  (info[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let current = info[kIOPSCurrentCapacityKey] as? Int,
                  let capacity = info[kIOPSMaxCapacityKey] as? Int, capacity > 0 else { continue }
            return (Int((Double(current) / Double(capacity) * 100).rounded()), (info[kIOPSIsChargingKey] as? Bool) ?? false)
        }
        return nil
    }
}
