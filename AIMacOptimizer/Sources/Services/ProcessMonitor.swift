import Foundation
import AppKit
import Darwin

/// Monitors system processes and memory usage using libproc and sysctl
final class ProcessMonitor: ObservableObject {
    @Published var systemMemory = SystemMemoryInfo(
        totalMB: 0, usedMB: 0, freeMB: 0, compressedMB: 0, swapUsedMB: 0
    )
    @Published var processes: [ProcessMemoryInfo] = []
    @Published var topProcesses: [ProcessMemoryInfo] = []

    private var timer: Timer?
    private let vmSampleLock = NSLock()
    private var previousVMSample: (uptime: TimeInterval, swapIns: UInt64, swapOuts: UInt64)?
    // パネル表示中はプロセス一覧も更新。非表示中はメニューバーの%に必要な systemMemory だけを
    // 低頻度で更新し、高コストな全プロセス列挙を行わない（常時稼働の電力消費を抑える）。
    private let activeInterval: TimeInterval = 2.0
    private let idleInterval: TimeInterval = 10.0
    private var isActive = false

    /// Known system processes that should not be terminated
    private let systemProcessNames: Set<String> = [
        "kernel_task", "WindowServer", "loginwindow", "Finder",
        "Dock", "SystemUIServer", "mds", "mds_stores",
        "corespotlightd", "launchd", "cfprefsd", "distnoted",
        "trustd", "securityd", "opendirectoryd", "powerd",
        "coreduetd", "thermalmonitord", "syslogd"
    ]

    // MARK: - Lifecycle

    func startMonitoring() {
        refreshMemoryOnly()   // 起動直後にメニューバーの%を表示
        scheduleTimer()
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = isActive ? activeInterval : idleInterval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.isActive { self.refreshFull() } else { self.refreshMemoryOnly() }
        }
    }

    /// パネルの表示/非表示に応じて監視粒度を切り替える。
    /// 表示中: systemMemory ＋ 全プロセス一覧（2秒）。非表示中: systemMemory のみ（10秒）。
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            refreshFull()   // 開いた瞬間に一覧を即更新（空表示を防ぐ）
        } else {
            // 非表示中は全プロセスの配列を保持しない（メモリ節約。再表示時に即再取得する）
            Task { @MainActor in
                self.processes = []
                self.topProcesses = []
            }
        }
        scheduleTimer()
    }

    // MARK: - Data Collection

    /// メニューバー表示用：安価な systemMemory のみ更新（非表示中はこれだけ）
    func refreshMemoryOnly() {
        let mem = getSystemMemory()
        Task { @MainActor in self.systemMemory = mem }
    }

    /// 学習/自動最適化用のワンショット取得（監視ループとは独立・@Publishedを更新しない）。
    /// スケジュール機能が有効なときだけ低頻度で呼ぶ想定。
    func fetchOnce() -> (memory: SystemMemoryInfo, processes: [ProcessMemoryInfo]) {
        (getSystemMemory(), getAllProcesses())
    }

    /// 診断用の即時メモリサンプル。連続呼び出しでswap in/outの速度を算出する。
    func sampleMemory() -> SystemMemoryInfo {
        getSystemMemory()
    }

    /// 診断用のアプリ単位メモリサンプル。
    func fetchTopProcessesOnce() -> [ProcessMemoryInfo] {
        Self.aggregateByApp(getAllProcesses())
    }

    /// パネル表示用：systemMemory ＋ 全プロセス列挙
    func refreshFull() {
        let mem = getSystemMemory()
        let procs = getAllProcesses()
        let top = Array(Self.aggregateByApp(procs).prefix(20))
        Task { @MainActor in
            self.systemMemory = mem
            self.processes = procs
            self.topProcesses = top
        }
    }

    /// Get system-wide memory statistics using host_statistics64
    private func getSystemMemory() -> SystemMemoryInfo {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return SystemMemoryInfo(totalMB: 0, usedMB: 0, freeMB: 0, compressedMB: 0, swapUsedMB: 0)
        }

        let pageSize = Double(vm_kernel_page_size)
        let totalMB = Double(ProcessInfo.processInfo.physicalMemory) / 1024 / 1024

        let activeMB = Double(stats.active_count) * pageSize / 1024 / 1024
        let wiredMB = Double(stats.wire_count) * pageSize / 1024 / 1024
        let compressedMB = Double(stats.compressor_page_count) * pageSize / 1024 / 1024

        let usedMB = activeMB + wiredMB + compressedMB

        // Get swap info via sysctl
        let swapMB = getSwapUsage()

        let now = ProcessInfo.processInfo.systemUptime
        let swapRates: (ins: Double, outs: Double) = vmSampleLock.withLock {
            let sample = (now, UInt64(stats.swapins), UInt64(stats.swapouts))
            guard let previous = previousVMSample else {
                previousVMSample = sample
                return (0, 0)
            }
            let elapsed = now - previous.uptime
            guard elapsed > 0.05 else { return (0, 0) }
            previousVMSample = sample
            guard elapsed <= 25 else { return (0, 0) }
            let insPages = UInt64(stats.swapins) >= previous.swapIns
                ? UInt64(stats.swapins) - previous.swapIns : 0
            let outPages = UInt64(stats.swapouts) >= previous.swapOuts
                ? UInt64(stats.swapouts) - previous.swapOuts : 0
            let mbPerPage = pageSize / 1024 / 1024
            return (Double(insPages) * mbPerPage / elapsed,
                    Double(outPages) * mbPerPage / elapsed)
        }

        // macOSの非公開アルゴリズムを装わず、回収可能ページ・圧縮率・直近のpagingを
        // 組み合わせた保守的な「相当値」。高使用率だけでは黄/赤にしない。
        let totalPages = max(1, totalMB * 1024 * 1024 / pageSize)
        let reclaimablePages = Double(stats.free_count)
            + Double(stats.inactive_count)
            + Double(stats.speculative_count)
            + Double(stats.purgeable_count)
        let reclaimableRatio = reclaimablePages / totalPages
        let compressedRatio = Double(stats.compressor_page_count) / totalPages
        let estimatedPressure = MemoryPressurePolicy.classify(
            reclaimableRatio: reclaimableRatio,
            compressedRatio: compressedRatio,
            swapInsMBPerSecond: swapRates.ins,
            swapOutsMBPerSecond: swapRates.outs
        )

        return SystemMemoryInfo(
            totalMB: totalMB,
            usedMB: usedMB,
            freeMB: max(0, totalMB - usedMB),
            compressedMB: compressedMB,
            swapUsedMB: swapMB,
            pressureLevel: Self.kernelPressure() ?? estimatedPressure,
            swapInsMBPerSecond: swapRates.ins,
            swapOutsMBPerSecond: swapRates.outs
        )
    }

    private static func kernelPressure() -> MemoryPressureLevel? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0
        else { return nil }
        // This sysctl reports the dispatch/knote flags, not the kernel's internal enum.
        switch level {
        case 1: return .green
        case 2: return .yellow
        case 4: return .red
        default: return nil
        }
    }

    /// Get swap usage via sysctl
    private func getSwapUsage() -> Double {
        var swapUsage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let result = sysctlbyname("vm.swapusage", &swapUsage, &size, nil, 0)
        guard result == 0 else { return 0 }
        return Double(swapUsage.xsu_used) / 1024 / 1024
    }

    /// Get all running processes with their memory usage using libproc
    func getAllProcesses() -> [ProcessMemoryInfo] {
        // Get number of processes
        let bufferSize = proc_listallpids(nil, 0)
        guard bufferSize > 0 else { return [] }

        // Get all PIDs
        var pids = [pid_t](repeating: 0, count: Int(bufferSize))
        let actualSize = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard actualSize > 0 else { return [] }

        let runningByPID = Dictionary(
            NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var bundleIDs: [String: String] = [:]
        var results: [ProcessMemoryInfo] = []

        for pid in pids.prefix(Int(actualSize)) {
            guard let sample = ProcessIdentity.snapshot(pid) else { continue }
            let identity = sample.identity
            let name = (identity.executablePath as NSString).lastPathComponent
            let footprint = Self.physicalFootprintMB(pid)
            let memory = footprint ?? Self.residentMemoryMB(pid)
            guard let memory, identity.matches(ProcessIdentity.read(pid)) else { continue }

            let app = runningByPID[pid]
            let appPath = identity.appPath
            if let appPath, bundleIDs[appPath] == nil {
                bundleIDs[appPath] = Bundle(path: appPath)?.bundleIdentifier ?? ""
            }
            let bundleID = appPath.flatMap { bundleIDs[$0] }.flatMap { $0.isEmpty ? nil : $0 }
            results.append(ProcessMemoryInfo(
                id: pid, name: name, memoryMB: memory,
                isSystemProcess: systemProcessNames.contains(name),
                bundleIdentifier: app?.bundleIdentifier ?? bundleID,
                identity: identity, parentPID: sample.parentPID, footprintMB: footprint,
                appName: app?.localizedName,
                isRegularApplication: app?.activationPolicy == .regular,
                includesResidentFallback: footprint == nil
            ))
        }
        return results.sorted(by: >)
    }

    static func physicalFootprintMB(_ pid: pid_t) -> Double? {
        var usage = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        guard result == 0 else { return nil }
        return Double(usage.ri_phys_footprint) / 1_048_576
    }

    private static func residentMemoryMB(_ pid: pid_t) -> Double? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        return Double(info.pti_resident_size) / 1_048_576
    }

    /// Prefer a live app ancestor, with a unique app path/bundle as fallback for reparented helpers.
    /// Shell jobs stay separate from their terminal so the board can show what is consuming memory.
    static func groupByOwner(_ processes: [ProcessMemoryInfo]) -> [pid_t: [ProcessMemoryInfo]] {
        let byPID = Dictionary(uniqueKeysWithValues: processes.map { ($0.id, $0) })
        let apps = processes.filter(\.isRegularApplication)
        let byPath = Dictionary(grouping: apps, by: { $0.identity?.appPath })
        let byBundle = Dictionary(grouping: apps, by: \.bundleIdentifier)

        func owner(of process: ProcessMemoryInfo) -> ProcessMemoryInfo? {
            if process.isRegularApplication { return process }
            guard !process.isSystemProcess else { return nil }
            if let parent = regularAncestor(of: process, byPID: byPID) {
                if !isTerminal(parent.bundleIdentifier)
                    || (process.identity?.appPath != nil && process.identity?.appPath == parent.identity?.appPath) {
                    return parent
                }
            }
            if let path = process.identity?.appPath, let matches = byPath[path], matches.count == 1 {
                return matches[0]
            }
            if let bundle = process.bundleIdentifier, let matches = byBundle[bundle], matches.count == 1 {
                return matches[0]
            }
            return nil
        }

        var groups: [pid_t: [ProcessMemoryInfo]] = [:]
        for process in processes {
            let root = owner(of: process) ?? process
            groups[root.id, default: []].append(process)
        }
        return groups
    }

    static func isTerminal(_ bundle: String?) -> Bool {
        guard let bundle = bundle?.lowercased() else { return false }
        return ["com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable",
                "com.mitchellh.ghostty", "io.alacritty", "net.kovidgoyal.kitty",
                "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper"].contains(bundle)
    }

    private static func regularAncestor(of process: ProcessMemoryInfo,
                                        byPID: [pid_t: ProcessMemoryInfo]) -> ProcessMemoryInfo? {
        var child = process
        var visited: Set<pid_t> = [process.id]
        while let pid = child.parentPID, let parent = byPID[pid], visited.insert(pid).inserted {
            guard let childID = child.identity, let parentID = parent.identity,
                  (parentID.startedSeconds, parentID.startedMicroseconds)
                    <= (childID.startedSeconds, childID.startedMicroseconds) else { break }
            if parent.isRegularApplication { return parent }
            child = parent
        }
        return nil
    }

    static func aggregateByApp(_ processes: [ProcessMemoryInfo]) -> [ProcessMemoryInfo] {
        let byPID = Dictionary(uniqueKeysWithValues: processes.map { ($0.id, $0) })
        return groupByOwner(processes).compactMap { pid, members in
            guard let root = members.first(where: { $0.id == pid }) else { return nil }
            let memory = members.reduce(0.0) { $0 + $1.memoryMB }
            guard memory > 1 else { return nil }

            var group = ProcessMemoryInfo(
                id: pid, name: root.appName ?? root.name, memoryMB: memory,
                isSystemProcess: root.isSystemProcess, bundleIdentifier: root.bundleIdentifier,
                identity: root.identity, parentPID: root.parentPID,
                footprintMB: members.compactMap(\.footprintMB).reduce(0, +),
                appName: root.appName, isRegularApplication: root.isRegularApplication,
                includesResidentFallback: members.contains(where: \.includesResidentFallback)
            )
            group.relatedProcessNames = Set(members.filter { $0.id != pid }.map {
                $0.name.contains("Renderer") ? "Renderer" : $0.name
            }).sorted()
            if !root.isRegularApplication {
                let ancestor = regularAncestor(of: root, byPID: byPID)
                if let ancestor, isTerminal(ancestor.bundleIdentifier) {
                    group.isTerminalJob = root.identity?.appPath == nil
                    group.parentName = ancestor.appName ?? ancestor.name
                } else if let parentPID = root.parentPID, let parent = byPID[parentPID] {
                    group.parentName = parent.appName ?? parent.name
                }
            }
            return group
        }.sorted { $0.memoryMB == $1.memoryMB ? $0.id < $1.id : $0.memoryMB > $1.memoryMB }
    }

}
