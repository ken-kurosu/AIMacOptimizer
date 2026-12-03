import AppKit
import UserNotifications

/// Checks GitHub Releases for newer builds and directs users to the official release page.
@MainActor
final class UpdateService: ObservableObject {
    static let shared = UpdateService()

    /// GitHub Release の "latest" を常に指す固定 URL（毎リリースで中身が更新される）
    private let manifestURL = URL(string: "https://github.com/ken-kurosu/AIMacOptimizer/releases/latest/download/latest.json")!
    private let releasesPageURL = URL(string: "https://github.com/ken-kurosu/AIMacOptimizer/releases/latest")!
    static let automaticCheckKey = "autoUpdateEnabled"
    private let lastNotifiedBuildKey = "updateLastNotifiedBuild"
    private let lastCheckKey = "updateLastCheck"
    private let checkInterval: TimeInterval = 6 * 60 * 60

    @Published private(set) var statusMessage: String = ""
    @Published private(set) var isBusy = false

    private init() {}

    private var automaticCheckEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.automaticCheckKey) as? Bool ?? true
    }

    var currentBuild: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0") ?? 0 }
    var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }

    private struct Manifest: Decodable {
        let build: Int
        let version: String
    }

    // MARK: - 定期チェック（AppDelegate のタイマーから）
    func autoCheckIfDue() {
        guard automaticCheckEnabled else { return }
        let now = Date().timeIntervalSince1970
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        guard now - last >= checkInterval else { return }
        UserDefaults.standard.set(now, forKey: lastCheckKey)
        Task { await check(userInitiated: false) }
    }

    /// 起動時チェック（6時間の間隔を無視）。
    func checkOnLaunch() {
        guard automaticCheckEnabled else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        Task { await check(userInitiated: false) }
    }

    // TODO: Use Sparkle 2 with EdDSA-signed updates before restoring in-app installation.
    func check(userInitiated: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        if userInitiated { statusMessage = L10n.updateChecking }

        guard let manifest = await fetchManifest() else {
            if userInitiated { statusMessage = L10n.updateCheckFailed }
            return
        }
        guard manifest.build > currentBuild else {
            if userInitiated { statusMessage = L10n.updateCurrent(currentVersion) }
            return
        }

        let message = L10n.updateAvailable(manifest.version)
        if userInitiated {
            statusMessage = message
            openReleasesPage()
        } else {
            let defaults = UserDefaults.standard
            guard automaticCheckEnabled, manifest.build > defaults.integer(forKey: lastNotifiedBuildKey) else { return }
            notify(title: message, body: L10n.updateNotificationBody)
            defaults.set(manifest.build, forKey: lastNotifiedBuildKey)
        }
    }

    func openReleasesPage() { NSWorkspace.shared.open(releasesPageURL) }

    // MARK: - 取得
    private func fetchManifest() async -> Manifest? {
        var req = URLRequest(url: manifestURL)
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.timeoutInterval = 15
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
