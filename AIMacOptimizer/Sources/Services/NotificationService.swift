import Foundation
import UserNotifications

class NotificationService {
    static let shared = NotificationService()
    
    private let defaults = UserDefaults.standard
    private var memoryAlerts = MemoryAlertTracker()
    static let memoryCategory = "MEMORY_PRESSURE"
    static let diskCategory = "DISK_PRESSURE"
    private let notificationCooldownInterval: TimeInterval = 2 * 60 * 60 // 2 hours（頻繁な通知を避ける）
    
    // UserDefaults keys
    private let enableNotificationsKey = "enableNotifications"
    private let lastMemoryAlertKey = "lastMemoryAlertTimestamp"
    private let lastDiskAlertKey = "lastDiskAlertTimestamp"
    
    private init() {
        setupDefaults()
    }
    
    // MARK: - Setup
    
    private func setupDefaults() {
        if defaults.object(forKey: enableNotificationsKey) == nil {
            defaults.set(true, forKey: enableNotificationsKey)
        }
    }
    
    // MARK: - Public Methods
    
    func requestPermission(completion: ((Bool) -> Void)? = nil) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error = error {
                print("Notification permission error: \(error.localizedDescription)")
            } else {
                print(granted ? "Notification permissions granted" : "Notification permissions denied")
            }
            DispatchQueue.main.async { completion?(granted) }
        }
    }

    /// 現在の通知許可状態を取得（設定画面で「なぜ通知が来ないか」を可視化するため）
    func authorizationStatus(_ completion: @escaping (UNAuthorizationStatus) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            DispatchQueue.main.async { completion(settings.authorizationStatus) }
        }
    }

    /// テスト通知を送る。未要求なら先に許可要求する。
    /// これが表示されれば「権限OK・配信経路OK」、出なければ権限が原因と切り分けできる。
    func sendTestNotification() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            if settings.authorizationStatus == .notDetermined {
                self.requestPermission()
            }
            let content = UNMutableNotificationContent()
            content.title = "AI Mac Optimizer"
            content.body = "テスト通知です。これが表示されれば通知は正常に届きます。"
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { error in
                if let error = error { print("Test notification failed: \(error.localizedDescription)") }
            }
        }
    }
    
    /// 定期最適化レポートを通知する。閾値通知とは別枠（クールダウン非対象）。
    func sendReport(title: String, body: String, subtitle: String) {
        guard defaults.bool(forKey: enableNotificationsKey) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        if !subtitle.isEmpty { content.subtitle = subtitle }
        content.body = body
        content.sound = .default
        content.categoryIdentifier = "STATUS_DIGEST" // タップで診断タブ(週次レポート)へ遷移させる
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error { print("Report notification failed: \(error.localizedDescription)") }
        }
    }

    /// Called from the live memory sampler. Enumerate apps only when delivering an alert.
    @MainActor
    func observeMemory(_ memory: SystemMemoryInfo, culprit: () -> ProcessMemoryInfo?) {
        guard defaults.bool(forKey: enableNotificationsKey) else {
            memoryAlerts = MemoryAlertTracker()
            return
        }
        guard let reason = memoryAlerts.observe(memory, uptime: ProcessInfo.processInfo.systemUptime),
              shouldSendNotification(type: "memory") else { return }
        let body = L10n.phase1AlertBody(reason, memory: memory, culprit: culprit())
        sendNotification(title: L10n.notifyMemoryTitle, body: body, suggestion: L10n.phase1OpenMemory,
                         category: Self.memoryCategory)
        updateNotificationTimestamp(type: "memory")
    }

    func checkDiskAlert(diskFreeGB: Double) {
        guard defaults.bool(forKey: enableNotificationsKey), diskFreeGB < 10,
              shouldSendNotification(type: "disk") else { return }
        sendNotification(title: L10n.notifyDiskTitle,
                         body: L10n.notifyDiskBody(freeGB: String(format: "%.1f", diskFreeGB)),
                         suggestion: L10n.notifyDiskSuggestion, category: Self.diskCategory)
        updateNotificationTimestamp(type: "disk")
    }

    private func shouldSendNotification(type: String) -> Bool {
        let key = type == "memory" ? lastMemoryAlertKey : lastDiskAlertKey
        guard let lastTimestamp = defaults.object(forKey: key) as? TimeInterval else {
            return true
        }
        
        let timeSinceLastNotification = Date().timeIntervalSince1970 - lastTimestamp
        return timeSinceLastNotification >= notificationCooldownInterval
    }
    
    private func updateNotificationTimestamp(type: String) {
        let key = type == "memory" ? lastMemoryAlertKey : lastDiskAlertKey
        defaults.set(Date().timeIntervalSince1970, forKey: key)
    }
    
    private func sendNotification(title: String, body: String, suggestion: String, category: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.badge = NSNumber(value: 1)
        // メモリ/ディスクの警告は重要。集中モード中でも届きやすいよう time-sensitive にする。
        content.interruptionLevel = .timeSensitive

        // Add subtitle with the suggestion
        content.subtitle = suggestion
        content.categoryIdentifier = category
        
        // Create a unique identifier for this notification
        let identifier = UUID().uuidString
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        
        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                print("Failed to send notification: \(error.localizedDescription)")
            } else {
                print("Notification sent: \(title)")
            }
        }
    }
}
