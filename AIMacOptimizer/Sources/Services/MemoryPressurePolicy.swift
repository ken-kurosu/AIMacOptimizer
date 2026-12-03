import Foundation

/// メモリ診断・通知・自動化が共有する、実測ベースの発火ポリシー。
enum MemoryPressurePolicy {
    static func classify(
        reclaimableRatio: Double,
        compressedRatio: Double,
        swapInsMBPerSecond: Double,
        swapOutsMBPerSecond: Double
    ) -> MemoryPressureLevel {
        let pagingActive = swapInsMBPerSecond > 0.01 || swapOutsMBPerSecond > 0.01
        if pagingActive && reclaimableRatio < 0.04 && swapOutsMBPerSecond > 0.10 {
            return .red
        }
        if pagingActive && (reclaimableRatio < 0.12 || compressedRatio > 0.25) {
            return .yellow
        }
        return .green
    }

    /// 高使用率だけでは発火させない。しきい値、黄/赤、直近Swapの全条件を必須にする。
    static func shouldAct(memory: SystemMemoryInfo, usageThreshold: Double) -> Bool {
        memory.usagePercent >= usageThreshold
            && memory.pressureLevel != .green
            && memory.hasRecentSwapActivity
    }
}

/// Notification rules are independent of the opt-in automatic quit policy.
struct MemoryAlertTracker {
    enum Reason: Equatable {
        case pressure(MemoryPressureLevel)
        case swapIO(Double)
        case swapGrowth(Double)
    }

    private var pressureSince: TimeInterval?
    private var samples: [(uptime: TimeInterval, swapMB: Double)] = []
    private let pressureDuration: TimeInterval = 30
    private let swapWindow: TimeInterval = 60

    mutating func observe(_ memory: SystemMemoryInfo, uptime: TimeInterval) -> Reason? {
        guard memory.totalMB > 0 else {
            self = Self()
            return nil
        }

        // A gap can include sleep or a paused monitoring loop. Do not infer sustained pressure across it.
        if let last = samples.last, uptime - last.uptime > 25 || uptime < last.uptime {
            self = Self()
        }
        samples.removeAll { uptime - $0.uptime > swapWindow }
        let baseline = samples.map(\.swapMB).min() ?? memory.swapUsedMB
        if samples.last.map({ uptime - $0.uptime >= 1 }) ?? true {
            samples.append((uptime, memory.swapUsedMB))
        }

        if memory.pressureLevel == .green {
            pressureSince = nil
        } else {
            pressureSince = pressureSince ?? uptime
        }

        if let pressureSince, uptime - pressureSince >= pressureDuration {
            return .pressure(memory.pressureLevel)
        }
        let ioRate = memory.swapInsMBPerSecond + memory.swapOutsMBPerSecond
        if ioRate >= 10 { return .swapIO(ioRate) }
        let growth = memory.swapUsedMB - baseline
        if growth >= 512 { return .swapGrowth(growth) }
        return nil
    }
}
