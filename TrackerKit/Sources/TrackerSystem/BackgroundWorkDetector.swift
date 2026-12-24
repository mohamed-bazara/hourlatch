import Darwin
import Foundation
import TrackerCore

/// Finds work that continues without input: Claude Code sessions and CPU-busy processes
/// (Whisper, ffmpeg, exports, builds …). Not thread-safe: use it from one serial queue.
final class BackgroundWorkDetector: @unchecked Sendable {
    /// Everything one sample needs, captured on the main actor.
    struct Input: Sendable {
        var rules: [BackgroundProcessRule]
        var claudeCodeActivityWindow: TimeInterval
        var knownProjects: [String]
        var projectRoots: [String]
        var now: Date
    }

    static let claudeCodeLabel = "Claude Code"

    private struct CPUSample {
        var ticks: UInt64
        var startTime: UInt64
        var wallNanoseconds: UInt64
    }

    private let scanner: ClaudeCodeActivityScanner
    private let homeDirectory: String
    private var previousSamples: [pid_t: CPUSample] = [:]

    init(
        claudeProjectsDirectory: URL = ClaudeCodeActivityScanner.defaultProjectsDirectory,
        homeDirectory: String = NSHomeDirectory()
    ) {
        self.scanner = ClaudeCodeActivityScanner(projectsDirectory: claudeProjectsDirectory)
        self.homeDirectory = homeDirectory
    }

    /// One detection pass. Process signals need two passes (CPU time is measured between passes).
    func sample(_ input: Input) -> [BackgroundWorkSignal] {
        claudeCodeSignals(input) + processSignals(input)
    }

    // MARK: Claude Code

    func claudeCodeSignals(_ input: Input) -> [BackgroundWorkSignal] {
        guard input.claudeCodeActivityWindow > 0 else { return [] }
        let directories = scanner.activeProjectDirectories(now: input.now, window: input.claudeCodeActivityWindow)
        var seen = Set<String>()
        var signals: [BackgroundWorkSignal] = []
        for directory in directories {
            let hint = ClaudeCodeProjects.projectHint(
                forDirectoryName: directory,
                knownProjects: input.knownProjects,
                homeDirectory: homeDirectory,
                projectRoots: input.projectRoots
            )
            guard seen.insert(hint ?? "").inserted else { continue }
            signals.append(BackgroundWorkSignal(kind: .claudeCode, label: Self.claudeCodeLabel, projectHint: hint))
        }
        return signals
    }

    // MARK: Processes

    func processSignals(_ input: Input) -> [BackgroundWorkSignal] {
        let rules = input.rules.filter { !$0.processName.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !rules.isEmpty else {
            previousSamples = [:]
            return []
        }
        let loweredNames = rules.map { $0.processName.lowercased() }
        let now = ProcessTable.uptimeNanoseconds()
        let ownPID = getpid()

        var percentPerRule = [Double](repeating: 0, count: rules.count)
        var measured = [Bool](repeating: false, count: rules.count)
        var nextSamples: [pid_t: CPUSample] = [:]

        for pid in ProcessTable.allPIDs() where pid != ownPID {
            guard let name = ProcessTable.name(of: pid) else { continue }
            var ruleIndex = BackgroundProcessMatcher.bestRuleIndex(forProcessName: name, loweredRuleNames: loweredNames)
            // proc_name may be truncated; fall back to the executable's file name.
            if ruleIndex == nil, name.utf8.count >= 15, let executable = ProcessTable.executableName(of: pid) {
                ruleIndex = BackgroundProcessMatcher.bestRuleIndex(forProcessName: executable, loweredRuleNames: loweredNames)
            }
            guard let ruleIndex, let cpu = ProcessTable.cpuTime(of: pid) else { continue }

            let current = CPUSample(ticks: cpu.ticks, startTime: cpu.startTime, wallNanoseconds: now)
            nextSamples[pid] = current
            if let previous = previousSamples[pid],
               previous.startTime == current.startTime,
               current.ticks >= previous.ticks,
               current.wallNanoseconds > previous.wallNanoseconds {
                percentPerRule[ruleIndex] += CPUUsage.percent(
                    cpuTicksDelta: current.ticks - previous.ticks,
                    wallNanoseconds: current.wallNanoseconds - previous.wallNanoseconds,
                    timebase: CPUUsage.timebase
                )
                measured[ruleIndex] = true
            }
        }
        previousSamples = nextSamples

        var seen = Set<BackgroundWorkSignal>()
        var signals: [BackgroundWorkSignal] = []
        for (index, rule) in rules.enumerated() where measured[index] && percentPerRule[index] >= rule.minCPUPercent {
            let signal = BackgroundWorkSignal(kind: rule.kind, label: rule.label)
            if seen.insert(signal).inserted { signals.append(signal) }
        }
        return signals
    }
}
