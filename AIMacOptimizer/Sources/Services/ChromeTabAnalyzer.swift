import AppKit
import Foundation

/// Reads and verifies Chrome and Safari tabs through their scripting dictionaries.
final class ChromeTabAnalyzer {
    @MainActor
    static func openAutomationPreferences() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
        else { return }
        NSWorkspace.shared.open(url)
    }

    @MainActor
    func fetchTabs(in browser: TabBrowser = .chrome) -> BrowserTabSnapshot {
        let app = runningProcess(for: browser)
        guard let process = app.identity else {
            return .init(state: app.isRunning ? .unavailable : .notRunning)
        }
        let script = Self.fetchScript(for: browser)
        let reply = execute(script)
        let current = runningProcess(for: browser)
        guard current.isRunning else { return .init(state: .notRunning) }
        guard let rows = reply.value, rows.descriptorType == typeAEList, process.matches(current.identity) else {
            return .init(state: reply.permissionDenied ? .permissionDenied : .unavailable)
        }

        var tabs: [ChromeTab] = []
        guard rows.numberOfItems > 0 else { return .init(state: .empty) }
        for index in 1...rows.numberOfItems {
            guard let row = rows.atIndex(index), row.numberOfItems == 5,
                  let windowValue = row.atIndex(1),
                  let position = row.atIndex(2)?.int32Value, position > 0 else {
                return .init(state: .unavailable)
            }
            // Chrome exposes both IDs as text. Safari exposes a numeric window ID.
            let window = browser == .chrome ? windowValue.stringValue.flatMap(Int.init)
                                             : Int(windowValue.int32Value)
            let nativeID = row.atIndex(3)?.stringValue.flatMap(Int.init)
            guard let window, window != 0, browser != .chrome || nativeID != nil else {
                return .init(state: .unavailable)
            }
            let title = row.atIndex(4)?.stringValue ?? ""
            let url = row.atIndex(5)?.stringValue ?? ""
            tabs.append(ChromeTab(
                id: index, browser: browser, browserProcess: process, windowID: window,
                tabIndex: Int(position), nativeID: browser == .chrome ? nativeID : nil,
                title: title, url: url, category: categorize(title: title, url: url)
            ))
        }
        return .init(state: .available, tabs: tabs)
    }

    static func fetchScript(for browser: TabBrowser) -> String {
        let nameProperty = browser == .chrome ? "title" : "name"
        let tabID = browser == .chrome ? "id of theTab" : "0"
        return """
        tell application id "\(browser.rawValue)"
            if it is not running then return missing value
            with timeout of 5 seconds
                set tabList to {}
                repeat with w in windows
                    set windowID to id of w
                    repeat with i from 1 to count of tabs of w
                        set theTab to tab i of w
                        set tabTitle to \(nameProperty) of theTab
                        set tabURL to URL of theTab
                        set end of tabList to {windowID, i, \(tabID), tabTitle, tabURL}
                    end repeat
                end repeat
                return tabList
            end timeout
        end tell
        """
    }

    static func preflight(_ tab: ChromeTab, in current: BrowserTabSnapshot) -> TargetOutcome.Reason? {
        switch current.state {
        case .permissionDenied: return .permissionDenied
        case .unavailable: return .unavailable
        case .notRunning: return .targetChanged
        case .available, .empty: break
        }
        guard current.tabs.contains(where: tab.matches) else { return .targetChanged }
        if tab.browser == .safari {
            let matches = current.tabs.filter { $0.title == tab.title && $0.url == tab.url }
            if matches.count != 1 { return .ambiguousTab }
        }
        return nil
    }

    @MainActor
    func closeTabs(_ targets: [ChromeTab]) -> ActionOutcome {
        guard let first = targets.first else { return .init(succeeded: false) }
        let current = fetchTabs(in: first.browser)
        let ordered = targets.sorted { ($0.windowID, $0.tabIndex) > ($1.windowID, $1.tabIndex) }
        return .init(targets: ordered.map { tab in
            if let reason = Self.preflight(tab, in: current) {
                return .init(status: .skipped, reason: reason)
            }
            return closeVerifiedTab(tab)
        })
    }

    @MainActor
    private func closeVerifiedTab(_ tab: ChromeTab) -> TargetOutcome {
        guard let script = Self.closeScript(for: tab),
              tab.browserProcess.matches(runningProcess(for: tab.browser).identity) else {
            return .init(status: .skipped, reason: .targetChanged)
        }
        let reply = execute(script)
        switch reply.value?.stringValue {
        case "closed": return .init(status: .completed)
        case "changed": return .init(status: .skipped, reason: .targetChanged)
        default:
            if reply.permissionDenied { return .init(status: .skipped, reason: .permissionDenied) }
            if reply.error == -1728 || reply.error == -600 {
                return .init(status: .skipped, reason: .targetChanged)
            }
            return .init(status: .failed, reason: .unavailable)
        }
    }

    static func closeScript(for tab: ChromeTab) -> String? {
        guard tab.tabIndex > 0, !tab.url.isEmpty, let url = literal(tab.url) else { return nil }
        let window: String
        let verify: String
        let specifier: String
        switch tab.browser {
        case .chrome:
            guard let id = tab.nativeID, let textID = literal(String(id)),
                  let textWindowID = literal(String(tab.windowID)) else { return nil }
            window = textWindowID
            verify = """
            if id of tab \(tab.tabIndex) of targetWindow is not \(textID) then return "changed"
            """
            specifier = "first tab of targetWindow whose id is \(textID) and URL is \(url)"
        case .safari:
            guard let title = literal(tab.title) else { return nil }
            window = String(tab.windowID)
            verify = """
            set selectedTab to a reference to tab \(tab.tabIndex) of targetWindow
            if name of selectedTab is not \(title) then return "changed"
            """
            specifier = "first tab of targetWindow whose index is \(tab.tabIndex) and URL is \(url) and name is \(title)"
        }

        // The close command itself carries a filtered specifier, so it cannot resolve to a
        // different URL at that index after the explicit check. Missing targets fail closed.
        return """
        tell application id "\(tab.browser.rawValue)"
            if it is not running then return "changed"
            with timeout of 5 seconds
                considering case, diacriticals, hyphens, punctuation and white space
                    if not (exists window id \(window)) then return "changed"
                    set targetWindow to a reference to window id \(window)
                    if (count of tabs of targetWindow) < \(tab.tabIndex) then return "changed"
                    \(verify)
                    if URL of tab \(tab.tabIndex) of targetWindow is not \(url) then return "changed"
                    close (\(specifier))
                    return "closed"
                end considering
            end timeout
        end tell
        """
    }

    private func runningProcess(for browser: TabBrowser) -> (identity: ProcessIdentity?, isRunning: Bool) {
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: browser.rawValue)
            .filter { !$0.isTerminated }
        guard instances.count == 1 else { return (nil, !instances.isEmpty) }
        return (ProcessIdentity.read(instances[0].processIdentifier), true)
    }

    static func literal(_ value: String) -> String? {
        guard !value.unicodeScalars.contains(where: { $0.value < 32 && ![9, 10, 13].contains($0.value) })
        else { return nil }
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    private struct ScriptReply {
        let value: NSAppleEventDescriptor?
        let error: Int?
        var permissionDenied: Bool { error == -1743 || error == -1744 }
    }

    @MainActor
    private func execute(_ source: String) -> ScriptReply {
        var error: NSDictionary?
        let value = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return .init(value: value, error: error?[NSAppleScript.errorNumber] as? Int)
    }

    // MARK: - Rule-based Tab Categorization

    /// Categorize a tab based on URL and title patterns
    private func categorize(title: String, url: String) -> TabCategory {
        let lowTitle = title.lowercased()
        let lowURL = url.lowercased()

        // Definitely closeable
        if isDefinitelyCloseable(title: lowTitle, url: lowURL) {
            return .closeable
        }

        // Likely work-related
        if isWorkRelated(title: lowTitle, url: lowURL) {
            return .working
        }

        // Everything else needs review
        return .needsReview
    }

    private func isDefinitelyCloseable(title: String, url: String) -> Bool {
        // Empty / new tabs
        if title == "new tab" || title == "新しいタブ" || url == "chrome://newtab/" || url == "about:blank" {
            return true
        }

        // Error pages
        let errorPatterns = [
            "アクセスが拒否", "access denied", "404", "not found",
            "page not found", "err_", "この接続ではプライバシー",
            "このサイトにアクセスできません"
        ]
        if errorPatterns.contains(where: { title.contains($0) || url.contains($0) }) {
            return true
        }

        return false
    }

    private func isWorkRelated(title: String, url: String) -> Bool {
        let workDomains = [
            "docs.google.com", "sheets.google.com", "slides.google.com",
            "mail.google.com", "calendar.google.com",
            "notion.so", "slack.com", "github.com", "gitlab.com",
            "figma.com", "linear.app", "jira.atlassian.com",
            "confluence.atlassian.com", "trello.com",
            "drive.google.com", "dropbox.com",
            "zoom.us", "teams.microsoft.com",
            "analytics.google.com", "lookerstudio.google.com",
            "redash", "metabase"
        ]

        if workDomains.contains(where: { url.contains($0) }) {
            return true
        }

        // Spreadsheets and documents
        let docPatterns = ["スプレッドシート", "spreadsheet", "document", "ドキュメント"]
        if docPatterns.contains(where: { title.contains($0) }) {
            return true
        }

        return false
    }

    // MARK: - Duplicate Detection

    /// Find duplicate tabs (same URL)
    func findDuplicates(in tabs: [ChromeTab]) -> [ChromeTab] {
        var seenURLs: [String: ChromeTab] = [:]
        var duplicates: [ChromeTab] = []

        for tab in tabs {
            if seenURLs[tab.url] != nil {
                duplicates.append(tab)
            } else {
                seenURLs[tab.url] = tab
            }
        }

        return duplicates
    }

}
