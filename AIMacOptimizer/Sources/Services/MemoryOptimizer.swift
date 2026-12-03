import Foundation
import AppKit

/// Executes memory optimization actions
final class MemoryOptimizer {

    private let fileManager = FileManager.default
    private let measurementMonitor = ProcessMonitor()
    @MainActor private static var terminationsInFlight: Set<ProcessIdentity> = []
    // Suggestions can call different optimizer instances. Keep the inventory with the run that approved them.
    @TaskLocal private static var batchProcessGroups: [pid_t: [ProcessMemoryInfo]]?

    static let bootTime: Int? = {
        var bootTime = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &bootTime, &size, nil, 0) == 0 else { return nil }
        return bootTime.tv_sec
    }()

    /// ブラウザ単位のキャッシュ情報。表示に合算した全パスを削除時にも保持する。
    struct BrowserCacheInfo {
        let browser: String
        let paths: [String]
        let sizeMB: Double
    }

    // MARK: - App Management

    /// Only the identity captured when the user saw the candidate may receive a request.
    @MainActor
    func terminate(_ expected: ProcessIdentity?, name: String, allowCommandLine: Bool = false,
                   restart: Bool = false) async -> TargetOutcome {
        guard let identity = expected, identity.pid != getpid(),
              identity.matches(ProcessIdentity.read(identity.pid)) else {
            return .init(status: .skipped, reason: .targetChanged, target: name)
        }
        guard Self.terminationsInFlight.insert(identity).inserted else {
            return .init(status: .skipped, reason: .alreadyRequested, target: name)
        }
        defer { Self.terminationsInFlight.remove(identity) }

        let pid = identity.pid
        let runningApplication = NSRunningApplication(processIdentifier: pid)
        let app = runningApplication?.bundleURL == nil ? nil : runningApplication
        let relaunchURL = app?.bundleURL
        guard app != nil || allowCommandLine, !restart || relaunchURL != nil else {
            return .init(status: .skipped, reason: .unavailable, target: name)
        }

        let members: [(ProcessIdentity, Double)]
        if app?.activationPolicy == .regular, let group = Self.batchProcessGroups?[pid],
           group.contains(where: { $0.id == pid && identity.matches($0.identity) }) {
            members = group.compactMap { sample in
                guard let id = sample.identity, let footprint = sample.footprintMB,
                      id.matches(ProcessIdentity.read(id.pid)) else { return nil }
                return (id, footprint)
            }
        } else if let footprint = ProcessMonitor.physicalFootprintMB(pid) {
            members = [(identity, footprint)]
        } else {
            members = []
        }

        if let app {
            guard identity.matches(ProcessIdentity.read(pid)), !app.isTerminated else {
                return .init(status: .skipped, reason: .targetChanged, target: name)
            }
            guard app.terminate() else {
                return .init(status: .failed, reason: .requestRejected, target: name)
            }
        } else {
            guard ProcessIdentity.supportsVerifiedSignal,
                  ProcessIdentity.bsdInfo(pid)?.pbi_uid == geteuid(),
                  let token = identity.auditToken() else {
                return .init(status: .skipped, reason: .unavailable, target: name)
            }
            let status = ProcessIdentity.sendVerifiedSignal(SIGTERM, token: token)
            if status == ESRCH || status == ESTALE {
                return .init(status: .skipped, reason: .targetChanged, target: name)
            }
            guard status == 0 else {
                return .init(status: .failed, reason: .requestRejected, target: name)
            }
        }

        let exited = await Self.waitForExit(restart: restart, clock: ContinuousClock()) {
            app?.isTerminated == true || identity.hasExited()
        }
        guard exited else { return .init(status: .requested, target: name) }
        let exitedMembers = members.filter { $0.0 == identity || $0.0.hasExited() }
        let exitedMB = exitedMembers.isEmpty ? nil : exitedMembers.reduce(0.0) { $0 + $1.1 }

        if restart, let relaunchURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            guard let launched = try? await NSWorkspace.shared.openApplication(at: relaunchURL, configuration: config),
                  !launched.isTerminated else {
                return .init(status: .failed, reason: .relaunchFailed,
                             exitedFootprintMB: exitedMB, target: name, processExited: true)
            }
        }
        return .init(status: .completed, exitedFootprintMB: exitedMB, target: name, processExited: true)
    }

    @MainActor
    static func waitForExit<C: Clock>(restart: Bool, clock: C, hasExited: () -> Bool) async -> Bool
        where C.Duration == Duration {
        let deadline = clock.now.advanced(by: .seconds(restart ? 15 : 2))
        while !hasExited() {
            let now = clock.now
            guard now < deadline, !Task.isCancelled else { return false }
            do {
                try await clock.sleep(until: min(now.advanced(by: .milliseconds(200)), deadline), tolerance: nil)
            } catch {
                return false
            }
        }
        return true
    }

    @MainActor
    func quitApps(_ apps: [ProcessMemoryInfo], allowCommandLine: Bool = false) async -> ActionOutcome {
        var outcomes: [TargetOutcome] = []
        for app in apps {
            outcomes.append(await terminate(app.identity, name: app.name, allowCommandLine: allowCommandLine))
        }
        return .init(targets: outcomes)
    }

    // MARK: - DNS Cache Flush

    /// Flush macOS name resolution caches for network troubleshooting.
    func flushDNSCache() async -> Bool {
        await runShellCommand("/usr/bin/dscacheutil", arguments: ["-flushcache"])
    }

    // MARK: - Font Cache Clear

    /// Font cache safety level
    enum FontCacheSafety {
        case safe      // Only flush ATS server cache (no file deletion)
        case moderate  // Flush + remove user font cache only
        case aggressive // Full removal including system font DB (DANGEROUS)
    }

    /// Clear font caches safely
    /// ⚠️ IMPORTANT: atsutil databases -remove can break web browser font rendering.
    /// Default is .safe which only flushes the in-memory cache without deleting files.
    func clearFontCache(level: FontCacheSafety = .safe) async -> Bool {
        switch level {
        case .safe:
            // Only flush the ATS font server's in-memory cache
            // This frees some memory without deleting any font database files
            // Fonts will reload normally — no risk of breaking browsers
            return await runShellCommand("/usr/bin/atsutil", arguments: ["server", "-shutdown"])
            // macOS will auto-restart the ATS server

        case .moderate:
            // Flush server + remove ONLY the user-level font cache (not system DB)
            _ = await runShellCommand("/usr/bin/atsutil", arguments: ["server", "-shutdown"])
            let userFontCache = "\(NSHomeDirectory())/Library/Caches/com.apple.FontRegistry"
            if fileManager.fileExists(atPath: userFontCache) {
                try? fileManager.removeItem(atPath: userFontCache)
            }
            return true

        case .aggressive:
            // ⚠️ DANGEROUS: Removes the font database entirely
            // This can cause browsers to fail loading web fonts
            // Requires logout/restart to fully rebuild
            // NOT recommended for automated use
            let result = await runShellCommand("/usr/bin/atsutil", arguments: ["databases", "-remove"])
            return result
        }
    }

    /// Get font cache size (for display purposes only)
    func getFontCacheSizeMB() -> Double {
        let home = NSHomeDirectory()
        return getDirectorySizeMB("\(home)/Library/Caches/com.apple.FontRegistry")
    }

    // MARK: - Trash

    func getTrashSizeMB() -> Double {
        getDirectorySizeMB("\(NSHomeDirectory())/.Trash")
    }

    /// Empty the user's Trash
    func emptyTrash() async -> Double {
        let trashPath = "\(NSHomeDirectory())/.Trash"
        let sizeBefore = getDirectorySizeMB(trashPath)

        if let contents = try? fileManager.contentsOfDirectory(atPath: trashPath) {
            for item in contents {
                try? fileManager.removeItem(atPath: "\(trashPath)/\(item)")
            }
        }

        // 実際に減った分だけを解放量として返す（ロック中等で消えなかった分は除外）
        return max(0, sizeBefore - getDirectorySizeMB(trashPath))
    }

    // MARK: - Login Items Detection

    /// Represents a login item (app that launches at startup)
    struct LoginItem {
        let name: String
        let path: String
        let bundleIdentifier: String?
        let isRunning: Bool
        let memoryMB: Double
    }

    /// Get login items (apps that start at login) using SMAppService if available, fallback to LaunchAgents
    func getLoginItems(processes: [ProcessMemoryInfo]) -> [LoginItem] {
        var items: [LoginItem] = []

        // Scan LaunchAgents directories for plist files
        let launchAgentPaths = [
            "\(NSHomeDirectory())/Library/LaunchAgents",
        ]

        for agentPath in launchAgentPaths {
            guard let files = try? fileManager.contentsOfDirectory(atPath: agentPath) else { continue }
            for file in files where file.hasSuffix(".plist") {
                let fullPath = "\(agentPath)/\(file)"
                if let plist = NSDictionary(contentsOfFile: fullPath),
                   let label = plist["Label"] as? String {
                    // Check if RunAtLoad is true
                    let runAtLoad = plist["RunAtLoad"] as? Bool ?? false
                    guard runAtLoad else { continue }

                    let appName = label
                        .replacingOccurrences(of: "com.", with: "")
                        .replacingOccurrences(of: ".", with: " ")
                        .capitalized

                    // Check if it's currently running and using memory
                    let matchingProcess = processes.first { proc in
                        label.lowercased().contains(proc.name.lowercased()) ||
                        proc.name.lowercased().contains(label.components(separatedBy: ".").last?.lowercased() ?? "")
                    }

                    items.append(LoginItem(
                        name: appName,
                        path: fullPath,
                        bundleIdentifier: label,
                        isRunning: matchingProcess != nil,
                        memoryMB: matchingProcess?.memoryMB ?? 0
                    ))
                }
            }
        }

        // Also check running apps with LSUIElement (background-only apps)
        let runningApps = NSWorkspace.shared.runningApplications
        let bgApps = runningApps.filter { app in
            guard let bundleID = app.bundleIdentifier else { return false }
            // Known startup apps not in LaunchAgents
            let knownStartupBundleIDs: Set<String> = [
                "com.spotify.client", "com.tinyspeck.slackmacgap",
                "com.hnc.Discord", "com.docker.docker",
                "com.getdropbox.dropbox", "com.microsoft.OneDrive",
                "com.google.GoogleDrive", "com.adobe.acc.AdobeCreativeCloud",
                "us.zoom.xos", "com.microsoft.teams2",
            ]
            return knownStartupBundleIDs.contains(bundleID)
        }

        for app in bgApps {
            let appName = app.localizedName ?? "Unknown"
            // Check if already found via LaunchAgents
            if items.contains(where: { $0.name.lowercased().contains(appName.lowercased()) }) { continue }

            let matchingProcess = processes.first { $0.name.contains(appName) }

            items.append(LoginItem(
                name: appName,
                path: app.bundleURL?.path ?? "",
                bundleIdentifier: app.bundleIdentifier,
                isRunning: true,
                memoryMB: matchingProcess?.memoryMB ?? 50
            ))
        }

        return items.filter { $0.memoryMB > 20 }.sorted { $0.memoryMB > $1.memoryMB }
    }

    // MARK: - Browser Cache Analysis

    /// Get browser cache sizes
    func getBrowserCacheInfo() -> [BrowserCacheInfo] {
        let home = NSHomeDirectory()
        var caches: [BrowserCacheInfo] = []

        // Chrome cache
        let chromeCachePaths = [
            "\(home)/Library/Caches/Google/Chrome/Default/Cache",
            "\(home)/Library/Caches/Google/Chrome/Default/Code Cache",
            "\(home)/Library/Application Support/Google/Chrome/Default/Service Worker/CacheStorage",
        ]
        var chromeTotal: Double = 0
        for path in chromeCachePaths {
            chromeTotal += getDirectorySizeMB(path)
        }
        if chromeTotal > 50 {
            caches.append(BrowserCacheInfo(
                browser: "Google Chrome キャッシュ",
                paths: chromeCachePaths,
                sizeMB: chromeTotal
            ))
        }

        // Safari cache
        let safariCachePaths = [
            "\(home)/Library/Caches/com.apple.Safari",
            "\(home)/Library/Caches/com.apple.Safari.SafeBrowsing",
        ]
        var safariTotal: Double = 0
        for path in safariCachePaths {
            safariTotal += getDirectorySizeMB(path)
        }
        if safariTotal > 30 {
            caches.append(BrowserCacheInfo(
                browser: "Safari キャッシュ",
                paths: safariCachePaths,
                sizeMB: safariTotal
            ))
        }

        // Firefox cache
        let firefoxCache = "\(home)/Library/Caches/Firefox/Profiles"
        let firefoxSize = getDirectorySizeMB(firefoxCache)
        if firefoxSize > 50 {
            caches.append(BrowserCacheInfo(
                browser: "Firefox キャッシュ",
                paths: [firefoxCache],
                sizeMB: firefoxSize
            ))
        }

        // Arc cache
        let arcCache = "\(home)/Library/Caches/company.thebrowser.Browser"
        let arcSize = getDirectorySizeMB(arcCache)
        if arcSize > 50 {
            caches.append(BrowserCacheInfo(
                browser: "Arc キャッシュ",
                paths: [arcCache],
                sizeMB: arcSize
            ))
        }

        return caches.sorted { $0.sizeMB > $1.sizeMB }
    }

    /// 表示時に合算した全ディレクトリを削除し、実際に減った物理サイズだけを返す。
    func clearBrowserCache(paths: [String]) -> Double {
        let sizeBefore = paths.reduce(0.0) { $0 + getDirectorySizeMB($1) }
        for path in paths {
            if let contents = try? fileManager.contentsOfDirectory(atPath: path) {
                for file in contents {
                    try? fileManager.removeItem(atPath: "\(path)/\(file)")
                }
            }
        }
        let sizeAfter = paths.reduce(0.0) { $0 + getDirectorySizeMB($1) }
        return max(0, sizeBefore - sizeAfter)
    }

    // MARK: - Swap Analysis

    /// Detailed swap information
    struct SwapInfo {
        let usedMB: Double
        let totalMB: Double
        let isExcessive: Bool   // > 2GB or > 50% of RAM
        let topSwappers: [ProcessMemoryInfo]  // 実メモリ付き（表示・終了対象に使う）
    }

    /// Get detailed swap usage info
    func getSwapInfo(systemMemory: SystemMemoryInfo, processes: [ProcessMemoryInfo]) -> SwapInfo {
        let swapUsed = systemMemory.swapUsedMB
        let isExcessive = swapUsed > 2048 || swapUsed > systemMemory.totalMB * 0.5

        // Processes most likely causing swap (high memory usage)
        let topSwappers = processes
            .filter { !$0.isSystemProcess && $0.memoryMB > 200 }
            .sorted { $0.memoryMB > $1.memoryMB }
            .prefix(5)

        return SwapInfo(
            usedMB: swapUsed,
            totalMB: systemMemory.totalMB,
            isExcessive: isExcessive,
            topSwappers: Array(topSwappers)
        )
    }

    // MARK: - Chrome Extension Detection

    /// Detect Chrome extensions and estimate their memory footprint
    func getChromeExtensions() -> [(name: String, id: String, sizeMB: Double)] {
        let extensionsPath = "\(NSHomeDirectory())/Library/Application Support/Google/Chrome/Default/Extensions"
        var extensions: [(name: String, id: String, sizeMB: Double)] = []

        guard let ids = try? fileManager.contentsOfDirectory(atPath: extensionsPath) else { return [] }

        for extID in ids {
            let extPath = "\(extensionsPath)/\(extID)"
            let sizeMB = getDirectorySizeMB(extPath)
            guard sizeMB > 1 else { continue }

            // Try to get extension name from manifest.json
            var extName = extID
            if let versions = try? fileManager.contentsOfDirectory(atPath: extPath),
               let latestVersion = versions.sorted().last {
                let manifestPath = "\(extPath)/\(latestVersion)/manifest.json"
                if let data = fileManager.contents(atPath: manifestPath),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let name = json["name"] as? String {
                    // Some names start with "__MSG_" which are localized — skip those
                    if !name.hasPrefix("__MSG_") {
                        extName = name
                    }
                }
            }

            extensions.append((name: extName, id: extID, sizeMB: sizeMB))
        }

        return extensions.sorted { $0.sizeMB > $1.sizeMB }
    }

    // MARK: - Batch Optimization

    /// Records actual outcomes and system measurements for the approved suggestions.
    @discardableResult
    func executeOptimizations(
        _ suggestions: [OptimizationSuggestion],
        source: String = "one_click",
        auditStore: OptimizationAuditStore = .shared,
        onProgress: (@MainActor (_ index: Int, _ done: Bool) -> Void)? = nil
    ) async -> OptimizationAuditStore.ExecutionRecord? {
        let approved = suggestions.filter(\.hasSelectedTargets)
        guard !approved.isEmpty else { return nil }

        let before = MemoryMeasurement(measurementMonitor.sampleMemory())
        let mayTerminateProcesses = approved.contains { suggestion in
            switch suggestion.type {
            case .quitApp, .quitHeavyApp, .restartApp, .swapWarning: return true
            default: return false
            }
        }
        let groups = mayTerminateProcesses ? ProcessMonitor.groupByOwner(measurementMonitor.getAllProcesses()) : nil
        var actions: [MemoryRun.Action] = []
        var freedDiskMB = 0.0
        var anySucceeded = false
        await Self.$batchProcessGroups.withValue(groups) {
            for (index, suggestion) in approved.enumerated() {
                if let onProgress { await onProgress(index, false) }
                let outcome = await suggestion.action(suggestion.detailItems)
                var targets = outcome.targets
                if targets.isEmpty {
                    targets = [.init(status: outcome.succeeded ? .completed : .failed)]
                }
                actions.append(.init(type: suggestion.type, title: suggestion.title, targets: targets))
                freedDiskMB += outcome.freedDiskMB
                anySucceeded = anySucceeded || outcome.succeeded
                if let onProgress { await onProgress(index, true) }
            }
        }

        // Let the OS reflect completed actions before taking the second snapshot.
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let after = MemoryMeasurement(measurementMonitor.sampleMemory())
        let freeDelta = before.flatMap { start in after.map { $0.freeMB - start.freeMB } } ?? 0
        let run = MemoryRun(actions: actions, before: before, after: after, bootTime: Self.bootTime)
        return auditStore.recordExecution(
            source: source, action: approved.map { $0.type.rawValue }.joined(separator: " / "),
            succeeded: anySucceeded, freedDiskMB: freedDiskMB, freedMemoryMB: freeDelta,
            memoryRun: run
        )
    }

    // MARK: - Helpers

    private func runShellCommand(_ path: String, arguments: [String]) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                    process.waitUntilExit()
                    continuation.resume(returning: process.terminationStatus == 0)
                } catch {
                    print("Command failed: \(error)")
                    continuation.resume(returning: false)
                }
            }
        }
    }

    func getDirectorySizeMB(_ path: String) -> Double {
        // 論理サイズ(.size)ではなく物理割当サイズで測る（削除して実際に空く量に一致させる）。
        return DiskSize.allocatedMB(atPath: path)
    }
}
