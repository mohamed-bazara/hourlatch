import Darwin
import Foundation

/// Thin wrappers around libproc. Only process names, executable names and CPU times are read –
/// never arguments, environment or memory of other processes.
enum ProcessTable {
    /// All process IDs on the system.
    static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).filter { $0 > 0 }
    }

    /// Short process name (up to 32 characters).
    static func name(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 128)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return string(from: buffer, length: Int(length))
    }

    /// File name of the executable (no directories).
    static func executableName(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        guard let path = string(from: buffer, length: Int(length)) else { return nil }
        return (path as NSString).lastPathComponent
    }

    /// Accumulated user + system CPU time in mach absolute time units, plus the process start time
    /// (to detect PID reuse). nil for processes we may not inspect (other users).
    static func cpuTime(of pid: pid_t) -> (ticks: UInt64, startTime: UInt64)? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V2, rebound)
            }
        }
        guard result == 0 else { return nil }
        return (info.ri_user_time &+ info.ri_system_time, info.ri_proc_start_abstime)
    }

    /// True if a process with exactly this name (case-insensitive) is running.
    static func containsProcess(named name: String) -> Bool {
        allPIDs().contains { pid in
            self.name(of: pid).map { $0.caseInsensitiveCompare(name) == .orderedSame } ?? false
        }
    }

    /// Monotonic clock in nanoseconds that, like process CPU time, stops while the Mac sleeps.
    static func uptimeNanoseconds() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    private static func string(from buffer: [CChar], length: Int) -> String? {
        let bytes = buffer.prefix(min(length, buffer.count)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let string = String(decoding: bytes, as: UTF8.self)
        return string.isEmpty ? nil : string
    }
}

/// CPU usage arithmetic. Pure, unit-tested.
enum CPUUsage {
    /// The system's mach timebase (ticks → nanoseconds), read once.
    static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// Converts mach absolute time units to nanoseconds (Apple Silicon: 125/3 ns per tick).
    static func nanoseconds(fromMachTicks ticks: UInt64, timebase: mach_timebase_info_data_t) -> Double {
        guard timebase.denom != 0 else { return Double(ticks) }
        return Double(ticks) * Double(timebase.numer) / Double(timebase.denom)
    }

    /// CPU usage in percent of one core between two samples.
    static func percent(
        cpuTicksDelta: UInt64,
        wallNanoseconds: UInt64,
        timebase: mach_timebase_info_data_t
    ) -> Double {
        guard wallNanoseconds > 0 else { return 0 }
        return nanoseconds(fromMachTicks: cpuTicksDelta, timebase: timebase) / Double(wallNanoseconds) * 100
    }
}

/// Matches process names against `TrackerSettings.backgroundProcesses`. Pure, unit-tested.
enum BackgroundProcessMatcher {
    /// Index of the most specific rule (longest `processName`) whose name is contained in
    /// `processName`, case-insensitively. `loweredRuleNames` must be lower-cased.
    static func bestRuleIndex(forProcessName processName: String, loweredRuleNames: [String]) -> Int? {
        let lower = processName.lowercased()
        var best: (index: Int, length: Int)?
        for (index, rule) in loweredRuleNames.enumerated() where !rule.isEmpty && lower.contains(rule) {
            if rule.count > (best?.length ?? 0) {
                best = (index, rule.count)
            }
        }
        return best?.index
    }
}
