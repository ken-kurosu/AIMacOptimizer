import Foundation
import AppKit

/// Rule-based AI advisor that generates optimization suggestions
final class SmartAdvisor {

    private let chromeAnalyzer = ChromeTabAnalyzer()
    private let optimizer = MemoryOptimizer()

    /// 自動推奨(isRecommended)で終了候補に出す既知の背面アプリ名（部分一致）。
    /// 「メモリの多いアプリ」枠では二重掲載を避けるためここに含まれるものを除外する。
    private let knownBackgroundApps: Set<String> = [
        "Adobe Creative Cloud", "Creative Cloud Helper",
        "Spotify", "Spotify Helper",
        "Discord", "Discord Helper",
        "Amazon Music",
        "LINE", "LINE Helper",
        "Docker Desktop", "Docker",
        "Dropbox", "OneDrive", "Google Drive",
        "Todoist", "Fantastical",
        "Zoom", "zoom.us",
        "Microsoft Teams", "Teams",
        "Notion", "Notion Helper",
        "Steam", "Steam Helper",
        "Epic Games", "Battle.net",
    ]

    /// Analyze the current system state and generate suggestions.
    func analyze(
        systemMemory: SystemMemoryInfo,
        processes: [ProcessMemoryInfo],
        browserTabs: [TabBrowser: BrowserTabSnapshot] = [:],
        includeBrowserTabs: Bool = true
    ) async -> [OptimizationSuggestion] {
        var suggestions: [OptimizationSuggestion] = []
        let apps = ProcessMonitor.aggregateByApp(processes)

        if includeBrowserTabs {
            for browser in TabBrowser.allCases {
                if let tabs = browserTabs[browser]?.tabs, let suggestion = tabSuggestion(tabs, browser: browser) {
                    suggestions.append(suggestion)
                }
            }
        }

        // 3. Background apps
        let backgroundApps = findBackgroundApps(apps)
        if !backgroundApps.isEmpty {
            let totalMB = backgroundApps.reduce(0.0) { $0 + $1.memoryMB }
            let appDetails = backgroundApps.map { app -> SuggestionDetailItem in
                SuggestionDetailItem(
                    name: app.name,
                    detail: "バックグラウンドで動作中。終了しても保存済みデータは消えません。使用中でなければ安全に終了できます",
                    sizeMB: app.memoryMB,
                    isSelected: true,
                    isRecommended: app.memoryMB > 200
                )
            }

            suggestions.append(OptimizationSuggestion(
                type: .quitApp,
                title: L10n.suggestQuitBackgroundApps(count: backgroundApps.count),
                description: L10n.estimatedFreeMB(Int(totalMB)),
                estimatedSavingMB: totalMB,
                detailItems: appDetails,
                action: { [weak self] selected in
                    guard let self else { return ActionOutcome(succeeded: false) }
                    let targets = zip(backgroundApps, selected).filter { $0.1.isSelected }.map { $0.0 }
                    return await self.optimizer.quitApps(targets)
                }
            ))
        }

        // 3.5 メモリ使用量の多いアプリ（選択式・自動終了しない）
        //   固定26リストに無い実際のRAM大食いアプリを、ユーザーが自分で選んで終了できる枠。
        //   全件デフォルト未チェック・isRecommended=false のため、ワンクリック実行では
        //   （detailItems.contains(where: isSelected) が false になり）自動実行されない。
        let topApps = topMemoryCandidates(apps)
        if !topApps.isEmpty {
            let appDetails = topApps.map { app -> SuggestionDetailItem in
                var lastUsed = ""
                // プロセス情報側にbundleIDが無いアプリ(例: Chrome)はpidから補完する
                let bundle = app.bundleIdentifier
                    ?? NSRunningApplication(processIdentifier: app.id)?.bundleIdentifier
                if let bundle,
                   let minutes = AppActivityTracker.shared.minutesSinceActive(bundle) {
                    lastUsed = "最終使用: 約\(Int(minutes))分前。"
                }
                return SuggestionDetailItem(
                    name: app.name,
                    detail: "\(app.memoryFormatted) 使用中。\(lastUsed)未保存の作業があれば先に保存してください。通常の「終了」と同じ動作です",
                    sizeMB: app.memoryMB,
                    isSelected: false,      // 自動終了しない：既定は未チェック
                    isRecommended: false    // 推奨マークは付けない（推奨枠は既存26リストに一本化）
                )
            }

            suggestions.append(OptimizationSuggestion(
                type: .quitHeavyApp,
                title: "メモリ使用量の多いアプリ（\(topApps.count)件）",
                description: "終了するものを選んでください。自動では終了しません",
                estimatedSavingMB: topApps.reduce(0.0) { $0 + $1.memoryMB },  // 並び替え用（表示はしない）
                detailItems: appDetails,
                action: { [weak self] selected in
                    guard let self else { return ActionOutcome(succeeded: false) }
                    let targets = zip(topApps, selected).filter { $0.1.isSelected }.map { $0.0 }
                    guard !targets.isEmpty else { return ActionOutcome(succeeded: false) }
                    return await self.optimizer.quitApps(targets)
                }
            ))
        }

        if ProcessIdentity.supportsVerifiedSignal {
            let shells: Set<String> = ["login", "zsh", "bash", "fish", "sh", "tmux", "screen"]
            let jobs = Array(apps.filter {
                $0.isTerminalJob && !$0.isSystemProcess && $0.id != getpid()
                    && $0.memoryMB >= 200 && !shells.contains($0.name)
            }.prefix(5))
            if !jobs.isEmpty {
                let details = jobs.map { job in
                    let name = "\(job.name) · PID \(job.id)"
                    let parent = job.parentName ?? ""
                    return SuggestionDetailItem(
                        name: name,
                        detail: L10n.memoryText("\(parent) で実行中。終了すると処理が中断します。",
                                                "Running under \(parent). Quitting interrupts its work.",
                                                "由 \(parent) 启动，退出会中断正在进行的任务。"),
                        sizeMB: job.memoryMB, isSelected: false
                    )
                }
                suggestions.append(OptimizationSuggestion(
                    type: .quitHeavyApp,
                    title: L10n.memoryText("ターミナルの処理を終了", "Quit terminal jobs", "退出终端任务"),
                    description: L10n.quitSaveWorkNote,
                    estimatedSavingMB: 0,
                    detailItems: details,
                    action: { [optimizer] selected in
                        let targets = zip(jobs, selected).filter { $0.1.isSelected }.map { $0.0 }
                        return await optimizer.quitApps(targets, allowCommandLine: true)
                    }
                ))
            }
        }

        // 4. Memory leak candidates (apps using excessive memory)
        let leakThreshold = max(500, systemMemory.totalMB * 0.05)
        // Avoid offering two actions on the same app in a single batch.
        let quitCandidates = Set((backgroundApps + topApps).map(\.id))
        let essentialApps = ["Google Chrome", "Cursor", "Xcode", "Safari"]
        let leakCandidates = apps.filter {
            $0.memoryMB > leakThreshold && isQuittableApp($0, excludeInUse: true)
                && !quitCandidates.contains($0.id) && !essentialApps.contains($0.name)
        }
        for app in leakCandidates {

            // 再起動の解放量は予測しない（実際の解放量は実行後に実測表示）。使用量の事実だけ示す。
            let details = [
                SuggestionDetailItem(
                    name: "\(app.name) のメモリ使用量",
                    detail: "\(app.memoryFormatted) を使用中（全メモリの\(Int(app.memoryMB / systemMemory.totalMB * 100))%）。長時間起動でメモリがたまっている場合、再起動でリセットされます。作業中のデータは事前に保存してください",
                    sizeMB: app.memoryMB,
                    isSelected: false,
                    isRecommended: true
                )
            ]

            suggestions.append(OptimizationSuggestion(
                type: .restartApp,
                title: L10n.suggestRestartApp(app.name),
                description: L10n.suggestAppMemoryUsing(app.memoryFormatted),
                estimatedSavingMB: app.memoryMB,   // 並び替え用（表示はしない。実解放は実測）
                detailItems: details,
                action: { [weak self] selected in
                    guard selected.first?.isSelected ?? true else { return ActionOutcome(succeeded: false) }
                    guard let self else { return ActionOutcome(succeeded: false) }
                    let result = await self.optimizer.terminate(app.identity, name: app.name, restart: true)
                    return ActionOutcome(targets: [result])
                }
            ))
        }

        // 5. Browser cache cleanup
        let browserCaches = optimizer.getBrowserCacheInfo()
        if !browserCaches.isEmpty {
            let totalCacheMB = browserCaches.reduce(0.0) { $0 + $1.sizeMB }
            let cacheDetails = browserCaches.map { cache -> SuggestionDetailItem in
                SuggestionDetailItem(
                    name: cache.browser,
                    detail: "キャッシュ \(String(format: "%.0f MB", cache.sizeMB))。削除は取り消せませんが自動再構築され、ブックマーク・パスワード・履歴には影響しません",
                    sizeMB: cache.sizeMB,
                    isSelected: false,
                    isRecommended: cache.sizeMB > 200
                )
            }

            suggestions.append(OptimizationSuggestion(
                type: .clearBrowserCache,
                title: L10n.suggestClearBrowserCache(count: browserCaches.count),
                description: L10n.estimatedFreeMB(Int(totalCacheMB)),
                estimatedSavingMB: totalCacheMB,
                detailItems: cacheDetails,
                action: { [weak self] selected in
                    guard let self else { return ActionOutcome(succeeded: false) }
                    let targets = zip(browserCaches, selected).filter { $0.1.isSelected }.map { $0.0 }
                    var totalFreed: Double = 0
                    var outcomes: [TargetOutcome] = []
                    for cache in targets {
                        let freed = self.optimizer.clearBrowserCache(paths: cache.paths)
                        totalFreed += freed
                        outcomes.append(.init(status: freed > 0 ? .completed : .failed, target: cache.browser))
                    }
                    var outcome = ActionOutcome(targets: outcomes)
                    outcome.freedDiskMB = totalFreed
                    return outcome
                }
            ))
        }

        // 6. Chrome extensions (info only — heavy extensions)
        let extensions = optimizer.getChromeExtensions()
        let heavyExtensions = extensions.filter { $0.sizeMB > 5 }
        if !heavyExtensions.isEmpty {
            let extDetails = heavyExtensions.map { ext -> SuggestionDetailItem in
                SuggestionDetailItem(
                    name: ext.name,
                    detail: L10n.memoryText("不要なら chrome://extensions で無効化できます。",
                                            "Disable extensions you no longer use at chrome://extensions.",
                                            "可以在 chrome://extensions 停用不再使用的扩展。"),
                    sizeMB: ext.sizeMB,
                    isSelected: false, // don't auto-select — info only
                    isRecommended: ext.sizeMB > 20
                )
            }

            suggestions.append(OptimizationSuggestion(
                type: .reviewChromeExtensions,
                title: L10n.suggestHeavyChromeExtensions(count: heavyExtensions.count),
                description: "",
                estimatedSavingMB: 0,
                detailItems: extDetails,
                action: { _ in ActionOutcome(succeeded: true) } // Info-only — user manually disables in Chrome
            ))
        }

        // 7. Login items using memory
        let loginItems = optimizer.getLoginItems(processes: processes)
        if !loginItems.isEmpty {
            let totalLoginMB = loginItems.reduce(0.0) { $0 + $1.memoryMB }
            let loginDetails = loginItems.map { item -> SuggestionDetailItem in
                SuggestionDetailItem(
                    name: item.name,
                    detail: item.isRunning
                        ? "\(String(format: "%.0f MB", item.memoryMB)) 使用中。ここでは自動無効化しません。システム設定 > ログイン項目 で手動無効化できます"
                        : "ログイン時に自動起動・現在停止中。無効化はシステム設定から行えます",
                    sizeMB: item.memoryMB,
                    isSelected: false, // don't auto-select — user decides
                    isRecommended: item.memoryMB > 100
                )
            }

            suggestions.append(OptimizationSuggestion(
                type: .disableLoginItem,
                title: L10n.suggestReviewLoginItems(count: loginItems.count),
                description: L10n.suggestLoginItemsUsing(Int(totalLoginMB)),
                estimatedSavingMB: 0,
                detailItems: loginDetails,
                action: { _ in ActionOutcome(succeeded: true) } // Info-only — user disables in System Settings
            ))
        }

        // Emptying the Trash requires an explicit selection.
        let trashMB = optimizer.getTrashSizeMB()
        if trashMB > 100 {
            suggestions.append(OptimizationSuggestion(
                type: .emptyTrash,
                title: L10n.suggestEmptyTrash,
                description: L10n.estimatedFreeMB(Int(trashMB)),
                estimatedSavingMB: trashMB,
                detailItems: [SuggestionDetailItem(
                    name: L10n.suggestEmptyTrash,
                    detail: L10n.emptyTrashWarning,
                    sizeMB: trashMB,
                    isSelected: false,
                    isRecommended: false
                )],
                action: { [weak self] selected in
                    guard let self, selected.contains(where: \.isSelected) else {
                        return ActionOutcome(succeeded: false)
                    }
                    let freed = await self.optimizer.emptyTrash()
                    return ActionOutcome(succeeded: freed > 0, freedDiskMB: freed)
                }
            ))
        }

        // Font troubleshooting remains available by explicit selection.
        suggestions.append(OptimizationSuggestion(
            type: .flushFontCache,
            title: L10n.suggestFlushFontCache,
            description: L10n.flushFontCacheDescription,
            estimatedSavingMB: 0,
            detailItems: [SuggestionDetailItem(
                name: L10n.suggestFlushFontCache,
                detail: L10n.flushFontCacheDescription,
                sizeMB: 0,
                isSelected: false,
                isRecommended: false
            )],
            action: { [weak self] selected in
                guard let self, selected.contains(where: \.isSelected) else {
                    return ActionOutcome(succeeded: false)
                }
                let success = await self.optimizer.clearFontCache(level: .safe)
                return ActionOutcome(succeeded: success)
            }
        ))

        // Swap warning (if excessive)
        let swapInfo = optimizer.getSwapInfo(systemMemory: systemMemory, processes: apps)
        if swapInfo.isExcessive {
            // 高メモリアプリを実メモリ付きで提示し、選択したものを実際に終了できるようにする
            // 終了できない CLI/ヘルパー(例: "Codex (Renderer)")は出さない
            let listedPIDs = Set((backgroundApps + topApps + leakCandidates).map(\.id))
            let swappers = swapInfo.topSwappers.filter {
                !listedPIDs.contains($0.id) && isQuittableApp($0, excludeInUse: false)
            }
            let swapDetails = swappers.map { proc -> SuggestionDetailItem in
                SuggestionDetailItem(
                    name: proc.name,
                    detail: "メモリ \(proc.memoryFormatted) を使用。終了する場合は作業中のデータを先に保存してください",
                    sizeMB: proc.memoryMB,
                    isSelected: false,
                    isRecommended: proc.memoryMB > 500
                )
            }
            let swapUsedFmt = swapInfo.usedMB >= 1024
                ? String(format: "%.1f GB", swapInfo.usedMB / 1024)
                : String(format: "%.0f MB", swapInfo.usedMB)
            let totalSwapperMB = swappers.reduce(0.0) { $0 + $1.memoryMB }

            suggestions.append(OptimizationSuggestion(
                type: .swapWarning,
                title: L10n.suggestSwapHigh(swapUsedFmt),
                description: L10n.phase1SwapHelp,
                estimatedSavingMB: totalSwapperMB,
                detailItems: swapDetails,
                action: { [weak self] selected in
                    guard let self else { return ActionOutcome(succeeded: false) }
                    let targets = zip(swappers, selected).filter { $0.1.isSelected }.map { $0.0 }
                    guard !targets.isEmpty else { return ActionOutcome(succeeded: false) }
                    return await self.optimizer.quitApps(targets)
                }
            ))
        }

        // Sort by estimated savings (highest first), but swap warning always at top if present
        return suggestions.sorted { a, b in
            if (a.type == .swapWarning) != (b.type == .swapWarning) { return a.type == .swapWarning }
            return a.estimatedSavingMB > b.estimatedSavingMB
        }
    }

    // MARK: - Background App Detection

    /// Find apps that are likely running in the background and not actively used
    private func findBackgroundApps(_ processes: [ProcessMemoryInfo]) -> [ProcessMemoryInfo] {
        return processes.filter { proc in
            isQuittableApp(proc, excludeInUse: true) &&
            proc.memoryMB > 50 &&
            knownBackgroundApps.contains(where: { proc.name.contains($0) })
        }
    }

    private func isQuittableApp(_ proc: ProcessMemoryInfo, excludeInUse: Bool) -> Bool {
        guard proc.id != getpid(), !proc.isSystemProcess, proc.isRegularApplication,
              let identity = proc.identity, identity.pid == proc.id,
              let bundle = proc.bundleIdentifier,
              !Self.neverAutoQuitBundleIDs.contains(bundle.lowercased()), !ProcessMonitor.isTerminal(bundle)
        else { return false }
        if !excludeInUse { return true }
        if bundle == NSWorkspace.shared.frontmostApplication?.bundleIdentifier { return false }
        return !AppActivityTracker.shared.wasActiveWithin(minutes: 10, bundleID: bundle)
    }

    // MARK: - Heavy Memory Apps (選択式・自動終了しない)

    /// Keep core macOS apps and VM hosts out of regular quit suggestions.
    private static let neverAutoQuitBundleIDs: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow",
        "com.apple.systemuiserver", "com.apple.controlcenter",
        "com.parallels.desktop.console",
        "com.vmware.fusion", "com.utmapp.utm",
    ]

    /// Selected-only app candidates, ordered by the app's measured memory including helpers.
    func findTopMemoryApps(_ processes: [ProcessMemoryInfo]) -> [ProcessMemoryInfo] {
        topMemoryCandidates(ProcessMonitor.aggregateByApp(processes))
    }

    private func topMemoryCandidates(_ apps: [ProcessMemoryInfo]) -> [ProcessMemoryInfo] {
        Array(apps.filter { proc in
            proc.memoryMB >= 200 && isQuittableApp(proc, excludeInUse: true)
                && !knownBackgroundApps.contains(where: { proc.name.contains($0) })
        }.prefix(5))
    }

    private func tabSuggestion(_ tabs: [ChromeTab], browser: TabBrowser) -> OptimizationSuggestion? {
        let duplicates = Set(chromeAnalyzer.findDuplicates(in: tabs).map(\.id))
        let candidates = tabs.filter { tab in
            guard !tab.url.isEmpty else { return false }
            return tab.requiresExplicitSelection || tab.category == .closeable
                || (browser == .chrome && duplicates.contains(tab.id))
        }
        guard !candidates.isEmpty else { return nil }

        let details = candidates.map { tab in
            let isBlank = tab.url == "about:blank" || tab.url == "chrome://newtab/"
            return SuggestionDetailItem(
                name: tab.title.isEmpty ? browser.name : String(tab.title.prefix(40)),
                detail: tab.requiresExplicitSelection ? L10n.phase1ProtectedTab : classifyTabReason(tab),
                sizeMB: 0,
                isSelected: isBlank && !tab.requiresExplicitSelection,
                isRecommended: isBlank && !tab.requiresExplicitSelection
            )
        }
        return OptimizationSuggestion(
            type: browser == .chrome ? .closeTab : .closeSafariTab,
            title: browser == .chrome ? L10n.suggestCloseChromeTabs(count: candidates.count)
                                      : L10n.suggestCloseSafariTabs(count: candidates.count),
            description: L10n.closedTabsNote,
            estimatedSavingMB: 0,
            detailItems: details,
            action: { [chromeAnalyzer] selected in
                let targets = zip(candidates, selected).filter { $0.1.isSelected }.map { $0.0 }
                return await chromeAnalyzer.closeTabs(targets)
            }
        )
    }

    static func shouldSuggestMacRestart(swapMB: Double, uptime: TimeInterval) -> Bool {
        swapMB >= 8_192 && uptime >= 7 * 86_400
    }

    // MARK: - Tab Classification

    private func classifyTabReason(_ tab: ChromeTab) -> String {
        if tab.url == "chrome://newtab/" || tab.url == "about:blank" { return "空の新しいタブ — 閉じる推奨" }
        if tab.url.contains("login") || tab.url.contains("auth") { return "ログインページ — 再ログイン不要なら閉じる推奨" }
        if tab.title.contains("404") || tab.title.lowercased().contains("error") { return "エラーページ — 閉じる推奨" }
        if tab.title.lowercased().contains("not found") { return "ページ未検出 — 閉じる推奨" }
        if tab.url.contains("google.com/search") || tab.url.contains("bing.com/search") { return "検索結果ページ — 閲覧済みなら閉じる推奨" }
        if tab.category == .closeable { return "長時間未使用 — 閉じる推奨" }
        return "重複タブ — 1つだけ残せば十分"
    }

}
