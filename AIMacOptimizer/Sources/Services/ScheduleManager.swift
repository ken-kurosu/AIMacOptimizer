import Foundation
import UserNotifications

/// Manages scheduled automatic optimization
final class ScheduleManager: ObservableObject {
    static let shared = ScheduleManager()

    @Published var schedule: OptimizationSchedule
    @Published var lastAutoRun: Date?
    @Published var nextAutoRun: Date?
    @Published var isAutoRunning = false

    private var timer: Timer?
    private let learner = PatternLearner.shared
    /// ワンショットのプロセス/メモリ取得専用（監視ループ startMonitoring は呼ばない）
    private let procSource = ProcessMonitor()
    private let optimizer = MemoryOptimizer()
    private let scheduleKey = "ai_mac_optimizer_schedule"
    private let autoOptimizeThresholdKey = "autoOptimizeThreshold"

    private init() {
        // Load saved schedule
        if let data = UserDefaults.standard.data(forKey: scheduleKey),
           let saved = try? JSONDecoder().decode(OptimizationSchedule.self, from: data) {
            self.schedule = saved
        } else {
            self.schedule = OptimizationSchedule()
        }

        if schedule.enabled {
            startSchedule()
        }
    }

    // MARK: - Schedule Control

    func enableSchedule(_ enabled: Bool) {
        schedule.enabled = enabled
        saveSchedule()

        if enabled {
            startSchedule()
            requestNotificationPermission()
        } else {
            stopSchedule()
        }
    }

    func updateInterval(_ minutes: Int) {
        schedule.intervalMinutes = minutes
        saveSchedule()
        if schedule.enabled {
            stopSchedule()
            startSchedule()
        }
    }

    func setOnlyWhenIdle(_ value: Bool) {
        schedule.onlyWhenIdle = value
        saveSchedule()
    }

    /// 学習用にプロセスを一度だけ記録する（スケジュール有効時のみ、低頻度で呼ぶ）。
    /// パネル非表示中でも学習を進めるためのワンショット取得。
    func recordLearningSnapshot() {
        let procs = procSource.fetchOnce().processes
        learner.recordSnapshot(processes: ProcessMonitor.aggregateByApp(procs))
    }

    private func startSchedule() {
        stopSchedule()
        let interval = TimeInterval(schedule.intervalMinutes * 60)
        nextAutoRun = Date().addingTimeInterval(interval)

        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { [weak self] in
                await self?.runAutoOptimization()
            }
        }
    }

    private func stopSchedule() {
        timer?.invalidate()
        timer = nil
        nextAutoRun = nil
    }

    // MARK: - Auto Optimization

    private func runAutoOptimization() async {
        let hour = Calendar.current.component(.hour, from: Date())

        // Check quiet hours
        guard !schedule.isQuietHour(hour) else {
            print("Skipping auto-optimization: quiet hours")
            return
        }

        // Check if Mac is idle (no user input for 5+ minutes)
        if schedule.onlyWhenIdle {
            let idleTime = getSystemIdleTime()
            guard idleTime > 300 else { // 5 minutes
                print("Skipping auto-optimization: user is active")
                return
            }
        }

        // ワンショットで現在のプロセス/メモリを取得（パネル非表示中でも動くよう監視ループには依存しない）
        let snap = procSource.fetchOnce()

        // 設定画面のしきい値を実際の発火条件として使用する。
        // AppStorage の既定値と同じ90%を、未保存時のフォールバックにする。
        let configuredThreshold = UserDefaults.standard.object(forKey: autoOptimizeThresholdKey)
            .map { ($0 as? NSNumber)?.doubleValue ?? 90 } ?? 90
        guard snap.memory.usagePercent >= configuredThreshold else {
            print("Skipping auto-optimization: memory usage \(Int(snap.memory.usagePercent))% < threshold \(Int(configuredThreshold))%")
            return
        }
        guard AutoOptimizationPolicy.systemAllows(memory: snap.memory, usageThreshold: configuredThreshold) else {
            print("Skipping auto-optimization: memory pressure is green or no current swap activity")
            return
        }

        await MainActor.run { isAutoRunning = true }

        // 学習ベースの提案（profiles 読み取りはメインで、データ競合を避ける）
        let suggestions = await MainActor.run {
            learner.getSmartSuggestions(processes: snap.processes, systemMemory: snap.memory)
        }

        var approved: [(suggestion: OptimizationSuggestion, appName: String)] = []
        for suggestion in suggestions.prefix(schedule.maxAutoActions) where suggestion.type == .quitApp {
            let appName = suggestion.title
                .replacingOccurrences(of: "[高確度] ", with: "")
                .replacingOccurrences(of: "[中確度] ", with: "")
                .replacingOccurrences(of: " を終了", with: "")
            let eligible = await MainActor.run { () -> Bool in
                guard let profile = learner.profiles[appName] else { return false }
                return AutoOptimizationPolicy.profileAllows(profile, atHour: hour)
            }
            if eligible { approved.append((suggestion, appName)) }
        }

        let record = await optimizer.executeOptimizations(approved.map(\.suggestion), source: "scheduled")
        let actions = record?.memoryRun?.actions ?? []
        for (candidate, action) in zip(approved, actions) where action.confirmedExits > 0 {
            await MainActor.run { learner.recordOptimized(appName: candidate.appName) }
        }

        await MainActor.run {
            lastAutoRun = Date()
            nextAutoRun = Date().addingTimeInterval(TimeInterval(schedule.intervalMinutes * 60))
            isAutoRunning = false
        }

        if !actions.isEmpty {
            let exited = actions.reduce(0) { $0 + $1.confirmedExits }
            let requested = actions.reduce(0) { $0 + $1.count(.requested) }
            sendNotification(
                title: "自動最適化の結果",
                body: "終了確認 \(exited)件、終了要求送信 \(requested)件。詳細はメモリタブの実行履歴で確認できます。"
            )
        }
    }

    // MARK: - System Idle Time

    private func getSystemIdleTime() -> TimeInterval {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOHIDSystem"),
            &iterator
        ) == KERN_SUCCESS else { return 0 }

        let entry = IOIteratorNext(iterator)
        defer {
            IOObjectRelease(iterator)
            IOObjectRelease(entry)
        }

        var unmanagedDict: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &unmanagedDict, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = unmanagedDict?.takeRetainedValue() as? [String: Any],
              let idleNS = dict["HIDIdleTime"] as? Int64
        else { return 0 }

        return TimeInterval(idleNS) / 1_000_000_000 // Convert nanoseconds to seconds
    }

    // MARK: - Notifications

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func sendNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = NotificationService.memoryCategory

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil // Deliver immediately
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - Persistence

    private func saveSchedule() {
        guard let data = try? JSONEncoder().encode(schedule) else { return }
        UserDefaults.standard.set(data, forKey: scheduleKey)
    }
}
