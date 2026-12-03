import Foundation

struct MemoryMeasurement: Codable, Equatable {
    let pressure: MemoryPressureLevel
    let swapMB: Double
    let compressedMB: Double
    let freeMB: Double

    init?(_ memory: SystemMemoryInfo) {
        guard memory.totalMB > 0 else { return nil }
        pressure = memory.pressureLevel
        swapMB = memory.swapUsedMB
        compressedMB = memory.compressedMB
        freeMB = memory.freeMB
    }
}

struct MemoryRun: Codable {
    struct Action: Codable {
        let type: SuggestionType
        let title: String
        let targets: [TargetOutcome]

        var confirmedExits: Int { targets.filter(\.processExited).count }
        var confirmedTabCloses: Int {
            guard type == .closeTab || type == .closeSafariTab else { return 0 }
            return count(.completed)
        }

        func count(_ status: TargetOutcome.Status) -> Int {
            targets.filter { $0.status == status }.count
        }
    }

    struct FollowUp: Codable {
        let date: Date
        let measurement: MemoryMeasurement
    }

    enum Trend: Equatable {
        case rebound(swapMB: Double, compressedMB: Double, pressure: MemoryPressureLevel?)
        case improvementHeld
        case improvedAtFollowUp
        case noMeasuredImprovement
    }

    let actions: [Action]
    let before: MemoryMeasurement?
    let after: MemoryMeasurement?
    let bootTime: Int?
    var followUp: FollowUp?
    var followUpMissed = false

    var exitedFootprintMB: Double? {
        let readings = actions.flatMap(\.targets).compactMap(\.exitedFootprintMB)
        return readings.isEmpty ? nil : readings.reduce(0, +)
    }

    var trend: Trend? {
        guard let before, let after, let followUp else { return nil }
        let later = followUp.measurement
        let swapIncrease = later.swapMB - after.swapMB
        let compressedIncrease = later.compressedMB - after.compressedMB
        let pressureIncrease = later.pressure.rank > after.pressure.rank
        if swapIncrease >= 64 || compressedIncrease >= 32 || pressureIncrease {
            return .rebound(swapMB: swapIncrease >= 64 ? swapIncrease : 0,
                            compressedMB: compressedIncrease >= 32 ? compressedIncrease : 0,
                            pressure: pressureIncrease ? later.pressure : nil)
        }
        guard later.hasImproved(from: before) else { return .noMeasuredImprovement }
        return after.hasImproved(from: before) ? .improvementHeld : .improvedAtFollowUp
    }
}

private extension MemoryMeasurement {
    func hasImproved(from before: Self) -> Bool {
        before.swapMB - swapMB >= 64 || before.compressedMB - compressedMB >= 32
            || pressure.rank < before.pressure.rank
    }
}

private extension MemoryPressureLevel {
    var rank: Int {
        switch self {
        case .green: return 0
        case .yellow: return 1
        case .red: return 2
        }
    }
}
