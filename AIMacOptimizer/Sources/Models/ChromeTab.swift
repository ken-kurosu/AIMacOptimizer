import Foundation

enum TabBrowser: String, CaseIterable {
    case chrome = "com.google.Chrome"
    case safari = "com.apple.Safari"

    var name: String { self == .chrome ? "Chrome" : "Safari" }
}

enum TabAnalysisState: Equatable {
    case available, empty, permissionDenied, notRunning, unavailable
}

struct BrowserTabSnapshot {
    let state: TabAnalysisState
    var tabs: [ChromeTab] = []
}

/// Safari's scripting dictionary exposes a window ID and tab index, but no persistent tab ID.
struct ChromeTab: Identifiable {
    let id: Int
    let browser: TabBrowser
    let browserProcess: ProcessIdentity
    let windowID: Int
    let tabIndex: Int
    let nativeID: Int?
    let title: String
    let url: String
    var category: TabCategory = .unknown

    var requiresExplicitSelection: Bool {
        let title = title.lowercased()
        if ["ログイン", "検索結果", "登录", "搜索结果"].contains(where: title.contains) { return true }
        let words = title.split { !$0.isLetter && !$0.isNumber }
        if zip(words, words.dropFirst()).contains(where: { first, second in
            ((first == "log" || first == "sign") && second == "in") || (first == "search" && second == "results")
        }) { return true }

        // 解析できない URL は判定できないので、安全側（明示選択が必要）に倒す。
        guard let location = URLComponents(string: url) else { return true }
        let host = (location.host ?? "").lowercased().split(separator: ".")
        if host.contains(where: { Self.containsAuthenticationWord($0) }) { return true }
        let segments = location.path.lowercased().split(separator: "/")
        if segments.contains(where: { segment in
            // `wp-login.php` や `customer_login` のような連結語も単語単位で照合する。
            Self.containsAuthenticationWord(segment) || Self.words(in: segment).first == "search"
        }) { return true }
        return location.queryItems?.contains { $0.name.lowercased() == "q" } == true
    }

    private static let authenticationTerms: Set<Substring> = [
        "account", "accounts", "auth", "authenticate", "authorization", "authorize",
        "login", "logon", "signin", "signon", "oauth", "oauth2", "oidc", "saml", "saml2", "sso"
    ]

    private static func words(in part: Substring) -> [Substring] {
        part.split { $0 == "-" || $0 == "_" || $0 == "." || $0 == "+" }
    }

    /// `lessons` / `association` のような部分一致は拾わず、区切られた単語と
    /// `log in` / `sign in` の2語の並びだけを認証系とみなす。
    private static func containsAuthenticationWord(_ part: Substring) -> Bool {
        let words = words(in: part)
        if words.contains(where: authenticationTerms.contains) { return true }
        return zip(words, words.dropFirst()).contains { first, second in
            (first == "log" || first == "sign") && (second == "in" || second == "on")
        }
    }

    func matches(_ current: Self) -> Bool {
        guard browser == current.browser, browserProcess == current.browserProcess,
              windowID == current.windowID, tabIndex == current.tabIndex,
              url.utf8.elementsEqual(current.url.utf8) else { return false }
        switch browser {
        case .chrome: return nativeID != nil && nativeID == current.nativeID
        case .safari: return title.utf8.elementsEqual(current.title.utf8)
        }
    }
}

/// AI-suggested category for a Chrome tab
enum TabCategory: String, CaseIterable {
    case closeable = "閉じて良い"
    case working = "業務中"
    case needsReview = "要確認"
    case unknown = "未分類"

    var emoji: String {
        switch self {
        case .closeable: return "🔴"
        case .working: return "🟢"
        case .needsReview: return "🟡"
        case .unknown: return "⚪"
        }
    }
}

/// 最適化アクションの実行結果。
/// 「メモリ解放」と「ディスク解放」は別物なので分けて返す。
/// （キャッシュ/ゴミ箱の削除はディスクを空けるがRAMは増やさない。
///  これらをRAM解放量として表示していたため「2GB解放と出たのに実測0MB」が起きていた）
struct ActionOutcome {
    var succeeded: Bool
    var freedDiskMB: Double = 0
    var targets: [TargetOutcome] = []

    init(succeeded: Bool, freedDiskMB: Double = 0) {
        self.succeeded = succeeded
        self.freedDiskMB = freedDiskMB
    }

    init(targets: [TargetOutcome]) {
        self.succeeded = targets.contains { $0.status == .completed && $0.reason == nil }
        self.targets = targets
    }
}

struct TargetOutcome: Codable, Equatable {
    enum Status: String, Codable { case completed, requested, skipped, failed }
    enum Reason: String, Codable, Equatable {
        case targetChanged, ambiguousTab, permissionDenied, unavailable, requestRejected, relaunchFailed, alreadyRequested
    }

    let status: Status
    var reason: Reason?
    var exitedFootprintMB: Double?
    var target: String?    // App names only. Do not persist browser history.
    var processExited = false
}

/// Suggestion from the smart advisor
struct OptimizationSuggestion: Identifiable {
    let id = UUID()
    let type: SuggestionType
    let title: String
    let description: String
    let estimatedSavingMB: Double
    /// 実行時に「現在選択中の detailItems」を受け取り、選択された対象だけに作用する。
    /// （ユーザーがチェックを外した項目を誤って処理しないため）
    let action: ([SuggestionDetailItem]) async -> ActionOutcome
    /// Detailed sub-items the user can expand and select/deselect
    var detailItems: [SuggestionDetailItem]

    init(type: SuggestionType, title: String, description: String,
         estimatedSavingMB: Double, detailItems: [SuggestionDetailItem] = [],
         action: @escaping ([SuggestionDetailItem]) async -> ActionOutcome) {
        self.type = type
        self.title = title
        self.description = description
        self.estimatedSavingMB = estimatedSavingMB
        self.detailItems = detailItems
        self.action = action
    }

    var isInformational: Bool { type == .reviewChromeExtensions || type == .disableLoginItem }

    var hasSelectedTargets: Bool {
        guard !isInformational else { return false }
        // A swap warning can be shown even when there are no apps the user can quit.
        if detailItems.isEmpty { return type != .swapWarning }
        return detailItems.contains(where: \.isSelected)
    }

    var savingFormatted: String {
        if estimatedSavingMB >= 1024 {
            return String(format: "%.1f GB", estimatedSavingMB / 1024)
        }
        return String(format: "%.0f MB", estimatedSavingMB)
    }
}

/// A selectable sub-item within a suggestion (e.g. individual tab, file)
struct SuggestionDetailItem: Identifiable {
    let id = UUID()
    let name: String
    let detail: String       // short reason or description
    let sizeMB: Double
    var isSelected: Bool = true
    var isRecommended: Bool = false  // AI recommends removing this

    var sizeFormatted: String {
        if sizeMB >= 1024 {
            return String(format: "%.1f GB", sizeMB / 1024)
        }
        return String(format: "%.0f MB", sizeMB)
    }
}

enum SuggestionType: String, Codable {
    case closeTab = "タブを閉じる"
    case closeSafariTab = "Safariタブを閉じる"
    case quitApp = "アプリを終了"
    case quitHeavyApp = "メモリの多いアプリを終了"
    case restartApp = "アプリを再起動"
    case reviewChromeExtensions = "Chrome拡張機能を見直し"
    case flushFontCache = "フォントキャッシュをクリア"
    case emptyTrash = "ゴミ箱を空にする"
    case disableLoginItem = "ログイン項目を無効化"
    case swapWarning = "Swap使用量の警告"
    case clearBrowserCache = "ブラウザキャッシュを削除"
}
