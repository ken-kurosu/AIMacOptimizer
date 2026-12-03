import AppKit
import Carbon
import Foundation

@main
struct Phase1ExperienceVerifier {
    @MainActor
    static func main() async throws {
        let fixtureDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        checkShortcut()
        try await checkProcessIdentity()
        await checkExitWait()
        try await checkTabs()
        checkAggregation()
        checkPressure()
        try await checkHistory(in: fixtureDirectory)
        checkEstimate()
    }

    private static func checkShortcut() {
        precondition(GlobalHotKey.defaultKeyCode == UInt32(kVK_ANSI_M))
        precondition(GlobalHotKey.defaultModifiers == UInt32(controlKey | optionKey | cmdKey))
        let originalLanguage = L10n.current
        defer { L10n.current = originalLanguage }
        for language in AppLanguage.allCases {
            L10n.current = language
            precondition(L10n.phase1ShortcutLabel(GlobalHotKey.shortcutDisplay).contains("⌃⌥⌘M"))
            precondition(!L10n.phase1ShortcutHelp.isEmpty)
            precondition(L10n.phase1ShortcutError(-9878).contains("-9878"))
            precondition(L10n.phase1BrowserState(.notRunning) != L10n.phase1BrowserState(.unavailable))
        }
        print("PASS: ⌃⌥⌘M Carbon modifiers and localized shortcut/browser status")
    }

    private final class ExitClock: Clock, @unchecked Sendable {
        private let start = ContinuousClock().now
        private let lock = NSLock()
        private var offset: Duration = .zero

        var elapsed: Duration { lock.withLock { offset } }
        var minimumResolution: Duration { .milliseconds(1) }
        var now: ContinuousClock.Instant { start + elapsed }

        func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
            try Task.checkCancellation()
            lock.withLock { offset = start.duration(to: deadline) }
        }
    }

    @MainActor
    private static func checkExitWait() async {
        let quit = ExitClock()
        let quitConfirmed = await MemoryOptimizer.waitForExit(restart: false, clock: quit) {
            quit.elapsed >= .seconds(9)
        }
        precondition(!quitConfirmed && quit.elapsed == .seconds(2))

        let restart = ExitClock()
        let exitConfirmed = await MemoryOptimizer.waitForExit(restart: true, clock: restart) {
            restart.elapsed >= .seconds(9)
        }
        precondition(exitConfirmed && restart.elapsed == .seconds(9), "Restart can proceed as soon as the app exits")
        let timeout = ExitClock()
        let lateExit = await MemoryOptimizer.waitForExit(restart: true, clock: timeout) { false }
        precondition(!lateExit && timeout.elapsed == .seconds(15), "An outstanding quit remains pending")
        print("PASS: regular quit waits 2s; restart confirms a 9s exit and stops waiting at 15s")
    }

    @MainActor
    private static func checkProcessIdentity() async throws {
        let current = try require(ProcessIdentity.read(getpid()), "current process identity")
        func changed(pid: pid_t, seconds: UInt64, micros: UInt64, path: String) -> ProcessIdentity {
            .init(pid: pid, startedSeconds: seconds, startedMicroseconds: micros, executablePath: path)
        }
        precondition(current.matches(current))
        precondition(!current.matches(nil))
        precondition(!current.matches(changed(pid: current.pid + 1, seconds: current.startedSeconds,
                                             micros: current.startedMicroseconds, path: current.executablePath)))
        precondition(!current.matches(changed(pid: current.pid, seconds: current.startedSeconds + 1,
                                             micros: current.startedMicroseconds, path: current.executablePath)))
        precondition(!current.matches(changed(pid: current.pid, seconds: current.startedSeconds,
                                             micros: current.startedMicroseconds + 1, path: current.executablePath)))
        precondition(!current.matches(changed(pid: current.pid, seconds: current.startedSeconds,
                                             micros: current.startedMicroseconds, path: "/fixture/other")))

        let legacy = Data("""
        {"id":"10000000-0000-0000-0000-000000000001","category":"CPU負荷","severity":"warning",
        "title":"fixture","detail":"","suggestion":"","isAutoFixable":true,"fixAction":"quit_app",
        "fixTarget":"fixture","rawData":{"pid":"1"}}
        """.utf8)
        let finding = try JSONDecoder().decode(DiagnosisFinding.self, from: legacy)
        let optimizer = MemoryOptimizer()
        let outcome = await optimizer.terminate(finding.processIdentity, name: finding.fixTarget, allowCommandLine: true)
        precondition(outcome.status == .skipped && outcome.reason == .targetChanged)
        precondition((ProcessMonitor.physicalFootprintMB(getpid()) ?? 0) > 0)
        if ProcessIdentity.supportsVerifiedSignal {
            precondition(current.auditToken()?.val.5 == UInt32(getpid()))
        }
        print("PASS: PID, start time and executable path must match; legacy diagnosis skipped; live footprint readable")
    }

    @MainActor
    private static func checkTabs() async throws {
        let process = ProcessIdentity(pid: 101, startedSeconds: 10, startedMicroseconds: 1, executablePath: "/fixture/browser")
        func tab(_ browser: TabBrowser = .chrome, nativeID: Int? = 12, window: Int = 7, index: Int = 2,
                 title: String = "Fixture", url: String = "https://example.com/Current") -> ChromeTab {
            .init(id: index, browser: browser, browserProcess: process, windowID: window, tabIndex: index,
                  nativeID: browser == .chrome ? nativeID : nil, title: title, url: url)
        }
        func preflight(_ expected: ChromeTab, _ live: [ChromeTab]) -> TargetOutcome.Reason? {
            ChromeTabAnalyzer.preflight(expected, in: .init(state: .available, tabs: live))
        }
        let approved = tab()
        precondition(preflight(approved, [tab()]) == nil)
        precondition(preflight(approved, [tab(nativeID: 13)]) == .targetChanged)
        precondition(preflight(approved, [tab(window: 8)]) == .targetChanged)
        precondition(preflight(approved, [tab(index: 3)]) == .targetChanged)
        precondition(preflight(approved, [tab(url: "https://example.com/current")]) == .targetChanged)
        precondition(ChromeTabAnalyzer.preflight(approved, in: .init(state: .permissionDenied)) == .permissionDenied)
        precondition(ChromeTabAnalyzer.preflight(approved, in: .init(state: .unavailable)) == .unavailable)
        precondition(ChromeTabAnalyzer.preflight(approved, in: .init(state: .notRunning)) == .targetChanged)
        precondition(ChromeTabAnalyzer.preflight(approved, in: .init(state: .empty)) == .targetChanged)

        let safari = tab(.safari)
        precondition(preflight(safari, [tab(.safari)]) == nil)
        precondition(preflight(safari, [tab(.safari, title: "Other")]) == .targetChanged)
        precondition(preflight(safari, [tab(.safari, window: 8)]) == .targetChanged)
        precondition(preflight(safari, [tab(.safari), tab(.safari, index: 3)]) == .ambiguousTab)
        precondition(ChromeTabAnalyzer.closeScript(for: tab(nativeID: nil)) == nil)

        let protectedURLs = [
            "https://sso.example.com/dashboard", "https://portal.sso.example.com",
            "https://example.com/identity/%73so", "https://example.com/login.php",
            "https://example.com/oauth2/authorize", "https://example.com/search/",
            "https://example.com/results?src=menu&q=fixture",
            "https://example.com/wp-login.php", "https://example.com/user/login-redirect",
            "https://example.com/customer_login", "https://example.com/signin-oidc",
            "https://example.com/users/sign_in", "https://example.com/log-in",
            "https://accounts.google.com/o", "https://login.microsoftonline.com/common",
            "https://example.com/search-results"
        ]
        let unrelatedURLs = [
            "https://example.com/lessons", "https://association.example.com",
            "https://example.com/association", "https://example.com/searching",
            "https://example.com/author", "https://example.com/?next=login"
        ]
        for url in protectedURLs {
            precondition(tab(url: url).requiresExplicitSelection, url)
        }
        for url in unrelatedURLs {
            precondition(!tab(url: url).requiresExplicitSelection, url)
        }
        precondition(!tab(title: "Design insights").requiresExplicitSelection)
        precondition(tab(title: "Sign in to continue").requiresExplicitSelection)
        print("PASS: authentication and search protection uses host, path, query and title boundaries")

        let login = tab(title: "Sign in", url: "https://accounts.example.com/oauth")
        let search = tab(.safari, title: "Search results", url: "https://example.com/search?q=fixture")
        let scans: [TabBrowser: BrowserTabSnapshot] = [
            .chrome: .init(state: .available, tabs: [login]), .safari: .init(state: .available, tabs: [search])
        ]
        let suggestions = await SmartAdvisor().analyze(systemMemory: memory(), processes: [], browserTabs: scans)
        for type in [SuggestionType.closeTab, .closeSafariTab] {
            let suggestion = try require(suggestions.first { $0.type == type }, "tab suggestion")
            precondition(!suggestion.hasSelectedTargets && suggestion.detailItems.allSatisfy { !$0.isRecommended })
        }

        // Compile the exact scripts against installed dictionaries; do not execute them or read tabs.
        for browser in TabBrowser.allCases {
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.rawValue) != nil else {
                print("SKIP: \(browser.name) dictionary not installed")
                continue
            }
            let target = tab(browser, title: "Quote \" \\ line\n日本語", url: "https://example.com/a?b=\"x\"")
            let close = try require(ChromeTabAnalyzer.closeScript(for: target), "close script")
            precondition(close.contains("whose") && close.contains("URL of tab"))
            for source in [ChromeTabAnalyzer.fetchScript(for: browser), close] {
                var error: NSDictionary?
                let script = try require(NSAppleScript(source: source), "script")
                precondition(script.compileAndReturnError(&error), "\(browser.name): \(String(describing: error))")
            }
            print("PASS: \(browser.name) dictionaries compile for scan and guarded close")
        }
        print("PASS: browser IDs, URLs, Safari title/ambiguity, permission states and default selection")
    }

    private static func checkAggregation() {
        func process(_ pid: pid_t, _ name: String, _ memory: Double, path: String, parent: pid_t? = nil,
                     bundle: String? = nil, app: Bool = false, fallback: Bool = false) -> ProcessMemoryInfo {
            .init(id: pid, name: name, memoryMB: memory, isSystemProcess: false, bundleIdentifier: bundle,
                  identity: .init(pid: pid, startedSeconds: UInt64(pid), startedMicroseconds: 1, executablePath: path),
                  parentPID: parent, footprintMB: fallback ? nil : memory, isRegularApplication: app,
                  includesResidentFallback: fallback)
        }
        let path = "/Applications/T3 Code.app/Contents/"
        let processes: [ProcessMemoryInfo] = [
            process(10, "T3 Code", 400, path: path + "MacOS/T3 Code", bundle: "fixture.t3", app: true),
            process(11, "T3 (Renderer)", 1800, path: path + "Frameworks/Helper.app/Contents/MacOS/T3 (Renderer)", parent: 10),
            process(12, "node", 768, path: "/usr/local/bin/node", parent: 11),
            process(13, "GPU", 80, path: path + "Frameworks/Helper.app/Contents/MacOS/GPU", parent: 1, fallback: true),
            process(20, "Terminal", 300, path: "/Terminal.app/Contents/MacOS/Terminal", bundle: "com.apple.Terminal", app: true),
            process(21, "zsh", 10, path: "/bin/zsh", parent: 20),
            process(22, "node", 500, path: "/usr/local/bin/node", parent: 21),
            process(30, "worker", 120, path: "/usr/local/bin/worker", parent: 90, bundle: "fixture.t3"),
            process(50, "unrelated", 100, path: "/usr/local/bin/unrelated", parent: 70),
            process(70, "New process", 100, path: "/Other.app/Contents/MacOS/Other", app: true)
        ]
        let groups = ProcessMonitor.aggregateByApp(processes)
        let app = groups.first { $0.id == 10 }
        precondition(app?.memoryMB == 3168 && app?.footprintMB == 3088 && app?.includesResidentFallback == true)
        precondition(app?.relatedProcessNames.contains("Renderer") == true)
        precondition(app?.relatedProcessNames.contains("node") == true)
        precondition(groups.first { $0.id == 20 }?.memoryMB == 300)
        let node = groups.first { $0.id == 22 }
        precondition(node?.memoryMB == 500 && node?.parentName == "Terminal" && node?.isTerminalJob == true)
        precondition(groups.contains { $0.id == 50 }, "A reused parent PID cannot absorb an older child")
        precondition(SmartAdvisor.shouldSuggestMacRestart(swapMB: 8192, uptime: 7 * 86_400))
        precondition(!SmartAdvisor.shouldSuggestMacRestart(swapMB: 8192, uptime: 6 * 86_400))
        print("PASS: parent, bundle and .app grouping; separate terminal jobs; footprint/RSS distinction")
    }

    private static func checkPressure() {
        let yellow = memory(pressure: .yellow, swapMB: 15 * 1024)
        precondition(abs(yellow.usagePercent - 79.6) < 0.0001)
        var tracker = MemoryAlertTracker()
        for uptime in [0.0, 10, 20] { precondition(tracker.observe(yellow, uptime: uptime) == nil) }
        let warning = tracker.observe(yellow, uptime: 30)
        precondition(warning == .pressure(.yellow))
        let chrome = ProcessMemoryInfo(id: 7, name: "Chrome", memoryMB: 5632, isSystemProcess: false, bundleIdentifier: nil)
        let alert = L10n.phase1AlertBody(.pressure(.yellow), memory: yellow, culprit: chrome)
        precondition(alert.contains("15.0 GB") && alert.contains("Chrome 5.5 GB"))
        precondition(tracker.observe(yellow, uptime: 60) == nil, "Monitoring gaps reset persistence")
        precondition(tracker.observe(memory(), uptime: 70) == nil)
        precondition(tracker.observe(memory(io: 11), uptime: 80) == .swapIO(11))
        tracker = MemoryAlertTracker()
        precondition(tracker.observe(memory(swapMB: 1024), uptime: 0) == nil)
        precondition(tracker.observe(memory(swapMB: 1650), uptime: 10) == .swapGrowth(626))
        tracker = MemoryAlertTracker()
        precondition(tracker.observe(memory(swapMB: 15 * 1024, usage: 99), uptime: 10) == nil)
        print("PASS: 79.6% use / 15 GB swap / sustained yellow alerts; separate swap I/O and growth rules")
    }

    private static func checkHistory(in directory: URL) async throws {
        let file = directory.appendingPathComponent("fixture-audit.json")
        let legacy = """
        {"executions":[{"id":"20000000-0000-0000-0000-000000000001","date":0,
        "source":"one_click","action":"legacy","succeeded":true,"freedDiskMB":128,"freedMemoryMB":64}],
        "cumulativeFreedDiskMB":128,"lastSeenByIssue":{},"activeIssueKeys":[],"recurrences":[]}
        """
        try Data(legacy.utf8).write(to: file)
        let store = OptimizationAuditStore(fileURL: file)
        precondition(store.cumulativeFreedDiskMB == 128 && store.lastExecution?.action == "legacy")
        let outcomes = [
            TargetOutcome(status: .completed, exitedFootprintMB: 256, target: "Fixture", processExited: true),
            .init(status: .requested),
            .init(status: .skipped, reason: .targetChanged),
            .init(status: .failed, reason: .requestRejected)
        ]
        let fixture = OptimizationSuggestion(type: .quitApp, title: "Fixture", description: "", estimatedSavingMB: 4096) { _ in
            ActionOutcome(targets: outcomes)
        }
        let written = await MemoryOptimizer().executeOptimizations([fixture], auditStore: store)
        let record = try require(written, "recorded mixed result")
        let loaded = OptimizationAuditStore(fileURL: file)
        let run = try require(loaded.recentMemoryRuns.first?.memoryRun, "persisted result card")
        let action = try require(run.actions.first, "persisted action")
        precondition(loaded.recentMemoryRuns.first?.id == record.id)
        precondition(action.targets == outcomes && action.confirmedExits == 1)
        precondition(action.count(.completed) == 1 && action.count(.requested) == 1)
        precondition(action.count(.failed) == 1 && action.count(.skipped) == 1)
        precondition(run.exitedFootprintMB == 256, "Do not record the estimate or count unconfirmed quits")
        precondition(run.before != nil && run.after != nil)

        let before = MemoryMeasurement(memory(pressure: .yellow, swapMB: 4096, compressedMB: 1024))
        let after = MemoryMeasurement(memory(swapMB: 1024, compressedMB: 256))
        let testRun = MemoryRun(actions: [action], before: before, after: after, bootTime: 1)
        let start = record.date
        let first = loaded.recordExecution(source: "fixture", action: "first", succeeded: true,
                                           memoryRun: testRun, date: start)
        let laterRun = loaded.recordExecution(source: "fixture", action: "later", succeeded: true,
                                              memoryRun: testRun, date: start.addingTimeInterval(90))
        let sample = MemoryMeasurement(memory(swapMB: 1536, compressedMB: 320))
        loaded.remeasureDueRuns(at: start.addingTimeInterval(179), bootTime: 1, measurement: sample)
        precondition(loaded.recentMemoryRuns.allSatisfy { $0.memoryRun?.followUp == nil })
        loaded.remeasureDueRuns(at: start.addingTimeInterval(180), bootTime: 1, measurement: sample)
        let reopened = OptimizationAuditStore(fileURL: file)
        let entries = reopened.recentMemoryRuns
        precondition(entries.first { $0.id == first.id }?.memoryRun?.trend == .rebound(swapMB: 512, compressedMB: 64, pressure: nil))
        precondition(entries.first { $0.id == laterRun.id }?.memoryRun?.followUp == nil)
        reopened.remeasureDueRuns(at: start.addingTimeInterval(270), bootTime: 1, measurement: after)
        precondition(reopened.recentMemoryRuns.first { $0.id == laterRun.id }?.memoryRun?.trend == .improvementHeld)
        precondition(reopened.recentMemoryRuns.first { $0.id == first.id }?.memoryRun?.followUp?.measurement == sample)

        let missed = reopened.recordExecution(source: "fixture", action: "late", succeeded: true,
                                             memoryRun: testRun, date: start)
        reopened.remeasureDueRuns(at: start.addingTimeInterval(301), bootTime: 1, measurement: after)
        let missedRun = OptimizationAuditStore(fileURL: file).recentMemoryRuns.first { $0.id == missed.id }?.memoryRun
        precondition(missedRun?.followUpMissed == true && missedRun?.followUp == nil)
        print("PASS: legacy audit, mixed result persistence, follow-up window, UUID association and rebound/maintenance")
    }

    @MainActor
    private static func checkEstimate() {
        let info = OptimizationSuggestion(type: .reviewChromeExtensions, title: "Fixture", description: "",
                                          estimatedSavingMB: 2048) { _ in preconditionFailure("Info-only") }
        precondition(!PopoverViewModel.contributesToEstimate(info))
        precondition(!info.hasSelectedTargets)
        let model = PopoverViewModel()
        model.suggestions = [info]
        precondition(model.optimizePreview == nil)
        print("PASS: reviewing Chrome extensions never contributes to the estimate or executes")
    }

    private static func memory(pressure: MemoryPressureLevel = .green, swapMB: Double = 0,
                               compressedMB: Double = 128, usage: Double = 79.6, io: Double = 0) -> SystemMemoryInfo {
        let total = 32_768.0
        let used = total * usage / 100
        return .init(totalMB: total, usedMB: used, freeMB: total - used, compressedMB: compressedMB,
                     swapUsedMB: swapMB, pressureLevel: pressure, swapOutsMBPerSecond: io)
    }

    private static func require<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw NSError(domain: "Phase1ExperienceVerifier.\(label)", code: 1) }
        return value
    }
}
