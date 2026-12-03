import Combine
import Foundation
import OSLog

/// 実測した最適化結果と診断課題の再発だけを永続化するローカル監査ログ。
/// 推定値は保存せず、累積解放量には実行後に計測できた値だけを加算する。
final class OptimizationAuditStore {
    static let shared = OptimizationAuditStore(fileURL: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AIMacOptimizer/optimization_audit.json"))
    let memoryRunsChanged = PassthroughSubject<Void, Never>()
    private let logger = Logger(subsystem: "AIMacOptimizer", category: "OptimizationAudit")

    struct ExecutionRecord: Codable, Identifiable {
        let id: UUID
        let date: Date
        let source: String
        let action: String
        let succeeded: Bool
        let freedDiskMB: Double
        let freedMemoryMB: Double
        var memoryRun: MemoryRun?
    }

    struct RecurrenceRecord: Codable, Identifiable {
        let id: UUID
        let issueKey: String
        let title: String
        let days: Int
        let detectedAt: Date
    }

    private struct State: Codable {
        var executions: [ExecutionRecord] = []
        var cumulativeFreedDiskMB: Double = 0
        var lastSeenByIssue: [String: Date] = [:]
        var activeIssueKeys: Set<String> = []
        var recurrences: [RecurrenceRecord] = []
    }

    private let lock = NSLock()
    private let fileURL: URL
    private var state: State

    init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(State.self, from: data) {
            state = decoded
        } else {
            state = State()
        }
    }

    var cumulativeFreedDiskMB: Double {
        lock.withLock { state.cumulativeFreedDiskMB }
    }

    var lastExecution: ExecutionRecord? {
        lock.withLock { state.executions.last }
    }

    var recentRecurrences: [RecurrenceRecord] {
        lock.withLock { Array(state.recurrences.suffix(10)).reversed() }
    }

    var recentMemoryRuns: [ExecutionRecord] {
        lock.withLock { Array(state.executions.reversed().lazy.filter { $0.memoryRun != nil }.prefix(20)) }
    }

    @discardableResult
    func recordExecution(source: String, action: String, succeeded: Bool,
                         freedDiskMB: Double = 0, freedMemoryMB: Double = 0,
                         memoryRun: MemoryRun? = nil, date: Date = Date()) -> ExecutionRecord {
        let record = ExecutionRecord(
            id: UUID(), date: date, source: source, action: action,
            succeeded: succeeded, freedDiskMB: max(0, freedDiskMB),
            freedMemoryMB: max(0, freedMemoryMB), memoryRun: memoryRun
        )
        lock.withLock {
            state.executions.append(record)
            state.cumulativeFreedDiskMB += record.freedDiskMB
            state.executions = Array(state.executions.suffix(500))
            saveLocked()
        }
        if memoryRun != nil { memoryRunsChanged.send() }
        return record
    }

    /// Uses the live monitor, including while the popover is closed. Ignore late samples and reboots.
    func remeasureDueRuns(at date: Date, bootTime: Int?, measurement: MemoryMeasurement?) {
        let changed = lock.withLock {
            var changed = false
            for index in state.executions.indices {
                let record = state.executions[index]
                guard var run = record.memoryRun, run.followUp == nil, !run.followUpMissed else { continue }
                let elapsed = date.timeIntervalSince(record.date)
                guard elapsed >= 180 else { continue }
                if elapsed > 300 || (run.bootTime != nil && bootTime != nil && run.bootTime != bootTime) {
                    run.followUpMissed = true
                } else if let measurement {
                    run.followUp = .init(date: date, measurement: measurement)
                } else {
                    continue
                }
                state.executions[index].memoryRun = run
                changed = true
            }
            if changed { saveLocked() }
            return changed
        }
        if changed { memoryRunsChanged.send() }
    }

    /// 警告/重大項目が一度消えた後に再登場したときだけ「再発」として記録する。
    func recordDiagnosis(_ report: DiagnosisReport) {
        let significant = report.findings.filter { $0.severity == .warning || $0.severity == .critical }
        var current: [String: String] = [:]
        for finding in significant { current[issueKey(for: finding)] = finding.title }
        let now = report.timestamp

        lock.withLock {
            for (key, title) in current where !state.activeIssueKeys.contains(key) {
                if let previous = state.lastSeenByIssue[key] {
                    let days = max(1, Calendar.current.dateComponents([.day], from: previous, to: now).day ?? 1)
                    state.recurrences.append(RecurrenceRecord(
                        id: UUID(), issueKey: key, title: title, days: days, detectedAt: now
                    ))
                }
            }
            for key in current.keys { state.lastSeenByIssue[key] = now }
            state.activeIssueKeys = Set(current.keys)
            state.recurrences = Array(state.recurrences.suffix(100))
            saveLocked()
        }
    }

    private func issueKey(for finding: DiagnosisFinding) -> String {
        let stableTarget = finding.rawData["path"]
            ?? finding.rawData["process"]
            ?? (finding.fixTarget.isEmpty ? nil : finding.fixTarget)
        if let stableTarget {
            return "\(finding.category.rawValue)|\(finding.fixAction.rawValue)|\(stableTarget)"
        }
        let normalizedTitle = finding.title.replacingOccurrences(
            of: #"[0-9]+(?:[.,][0-9]+)?"#, with: "#", options: .regularExpression
        )
        return "\(finding.category.rawValue)|\(normalizedTitle)"
    }

    private func saveLocked() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(state)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Could not save optimization history: \(error.localizedDescription, privacy: .private)")
        }
    }
}
