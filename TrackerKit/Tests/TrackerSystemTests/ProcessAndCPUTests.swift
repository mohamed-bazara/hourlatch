import Darwin
import Foundation
import Testing
import TrackerCore
@testable import TrackerSystem

@Suite("CPU usage and process matching")
struct ProcessAndCPUTests {
    let appleSilicon = mach_timebase_info_data_t(numer: 125, denom: 3)
    let identity = mach_timebase_info_data_t(numer: 1, denom: 1)

    @Test("Mach ticks are converted with the timebase")
    func conversion() {
        #expect(CPUUsage.nanoseconds(fromMachTicks: 3, timebase: appleSilicon) == 125)
        #expect(CPUUsage.nanoseconds(fromMachTicks: 24_000_000, timebase: appleSilicon) == 1_000_000_000)
        #expect(CPUUsage.nanoseconds(fromMachTicks: 42, timebase: identity) == 42)
    }

    @Test("CPU percent of one core between two samples")
    func percent() {
        // 1 s of CPU (24 M ticks on Apple Silicon) within 2 s of wall time = 50%.
        #expect(CPUUsage.percent(cpuTicksDelta: 24_000_000, wallNanoseconds: 2_000_000_000, timebase: appleSilicon) == 50)
        // Two cores fully busy = 200%.
        #expect(CPUUsage.percent(cpuTicksDelta: 4_000_000_000, wallNanoseconds: 2_000_000_000, timebase: identity) == 200)
        #expect(CPUUsage.percent(cpuTicksDelta: 1_000, wallNanoseconds: 0, timebase: identity) == 0)
    }

    @Test("Most specific rule wins, case-insensitive contains")
    func ruleMatching() {
        let rules = ["whisper", "macwhisper", "ffmpeg", "claude helper (renderer)"]
        #expect(BackgroundProcessMatcher.bestRuleIndex(forProcessName: "MacWhisper", loweredRuleNames: rules) == 1)
        #expect(BackgroundProcessMatcher.bestRuleIndex(forProcessName: "whisper-cli", loweredRuleNames: rules) == 0)
        #expect(BackgroundProcessMatcher.bestRuleIndex(forProcessName: "FFmpeg", loweredRuleNames: rules) == 2)
        #expect(BackgroundProcessMatcher.bestRuleIndex(forProcessName: "Claude Helper (Renderer)", loweredRuleNames: rules) == 3)
        #expect(BackgroundProcessMatcher.bestRuleIndex(forProcessName: "Finder", loweredRuleNames: rules) == nil)
        #expect(BackgroundProcessMatcher.bestRuleIndex(forProcessName: "anything", loweredRuleNames: [""]) == nil)
    }

    @Test("libproc wrappers see this process")
    func ownProcess() throws {
        let pid = getpid()
        #expect(ProcessTable.allPIDs().contains(pid))
        let name = try #require(ProcessTable.name(of: pid))
        #expect(ProcessTable.containsProcess(named: name))
        #expect(ProcessTable.executableName(of: pid) != nil)
        let cpu = try #require(ProcessTable.cpuTime(of: pid))
        #expect(cpu.ticks > 0)
        #expect(cpu.startTime > 0)
    }

    @Test("A CPU-busy child process is reported as background work")
    func busyProcess() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer { child.terminate() }

        let detector = BackgroundWorkDetector(
            claudeProjectsDirectory: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)"),
            homeDirectory: "/Users/nobody"
        )
        let rule = BackgroundProcessRule(processName: "yes", kind: .export, label: "Busy test", minCPUPercent: 5)
        let input = BackgroundWorkDetector.Input(
            rules: [rule], claudeCodeActivityWindow: 90, knownProjects: [], projectRoots: [], now: Date()
        )
        #expect(detector.sample(input).isEmpty) // first pass only records CPU time
        try await Task.sleep(for: .milliseconds(800))
        #expect(detector.sample(input) == [BackgroundWorkSignal(kind: .export, label: "Busy test")])

        let idleRule = BackgroundProcessRule(processName: "yes", kind: .export, label: "Busy test", minCPUPercent: 10_000)
        let idleInput = BackgroundWorkDetector.Input(
            rules: [idleRule], claudeCodeActivityWindow: 90, knownProjects: [], projectRoots: [], now: Date()
        )
        try await Task.sleep(for: .milliseconds(200))
        #expect(detector.sample(idleInput).isEmpty)
    }
}
