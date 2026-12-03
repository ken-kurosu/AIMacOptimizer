import SwiftUI

struct MemoryRunHistoryView: View {
    @State private var records = OptimizationAuditStore.shared.recentMemoryRuns

    var body: some View {
        Group {
            if let latest = records.first {
                history(latest)
                Divider()
            }
        }
        .onReceive(OptimizationAuditStore.shared.memoryRunsChanged.receive(on: DispatchQueue.main)) { _ in
            records = OptimizationAuditStore.shared.recentMemoryRuns
        }
        .onAppear { records = OptimizationAuditStore.shared.recentMemoryRuns }
    }

    private func history(_ latest: OptimizationAuditStore.ExecutionRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.memoryText("最新の実行結果", "Latest result", "最新执行结果"))
                .font(.subheadline.weight(.semibold))
            resultCard(latest)
            if records.count > 1 {
                DisclosureGroup(L10n.memoryText("実行履歴", "Run history", "执行记录")) {
                    ForEach(records.dropFirst()) { record in
                        DisclosureGroup {
                            resultCard(record)
                        } label: {
                            Text(record.date.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                }
                .font(.caption)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resultCard(_ record: OptimizationAuditStore.ExecutionRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let run = record.memoryRun {
                Text(record.date.formatted(date: .abbreviated, time: .shortened))
                    .foregroundColor(.secondary)

                ForEach(Array(run.actions.enumerated()), id: \.offset) { _, action in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.title).fontWeight(.medium)
                        Text(actionSummary(action))
                        let exited = action.targets.filter(\.processExited).compactMap(\.target)
                        if !exited.isEmpty {
                            Text(exited.joined(separator: " · ")).foregroundColor(.secondary)
                        }
                        ForEach(reasons(for: action), id: \.self) { reason in
                            Text(reason).foregroundColor(.secondary)
                        }
                    }
                }

                if let measuredMB = run.exitedFootprintMB {
                    let footprint = L10n.memorySize(measuredMB)
                    Text(L10n.memoryText("終了したプロセスが使っていたメモリ \(footprint)（実測 footprint）",
                                         "Prior memory of processes confirmed exited: \(footprint) (physical footprint)",
                                         "已退出进程之前占用的内存 \(footprint)（实测物理内存负载）"))
                } else if run.actions.contains(where: { $0.confirmedExits > 0 }) {
                    Text(L10n.memoryText("終了したプロセスのメモリ量は取得できませんでした。",
                                         "Prior memory of the exited processes is unavailable.",
                                         "无法获取已退出进程之前占用的内存。"))
                }

                if let before = run.before, let after = run.after {
                    Divider()
                    measurementChange(L10n.phase1Pressure, before.pressure.severity.localizedName,
                                      after.pressure.severity.localizedName)
                    measurementChange("Swap", L10n.memorySize(before.swapMB), L10n.memorySize(after.swapMB))
                    measurementChange(L10n.phase1Compressed, L10n.memorySize(before.compressedMB),
                                      L10n.memorySize(after.compressedMB))
                    let delta = after.freeMB - before.freeMB
                    let value = (delta > 0 ? "+" : "") + L10n.memorySize(delta)
                    Text(L10n.memoryText("空き RAM の差 \(value)（OS の自然変動を含む参考値）",
                                         "Available RAM change: \(value). Includes normal OS fluctuations.",
                                         "可用内存变化 \(value)（含系统自然波动，仅供参考）"))
                        .foregroundColor(.secondary)
                } else {
                    Text(L10n.memoryText("前後のメモリ計測を取得できませんでした。",
                                         "Memory measurements are unavailable.",
                                         "无法获取操作前后的内存测量值。"))
                        .foregroundColor(.secondary)
                }
                if record.freedDiskMB >= 1 {
                    Text(L10n.diskAmount(L10n.memorySize(record.freedDiskMB)))
                }

                Divider()
                Text(followUpText(run))
                    .foregroundColor(.secondary)
                if let followUp = run.followUp {
                    let pressure = followUp.measurement.pressure.severity.localizedName
                    let swap = L10n.memorySize(followUp.measurement.swapMB)
                    let compressed = L10n.memorySize(followUp.measurement.compressedMB)
                    let time = followUp.date.formatted(date: .omitted, time: .shortened)
                    Text("\(time) · \(pressure) · Swap \(swap) · \(L10n.phase1Compressed) \(compressed)")
                        .foregroundColor(.secondary)
                }
            }
        }
        .font(.caption2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func measurementChange(_ label: String, _ before: String, _ after: String) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: 8)
            Text("\(before) → \(after)").monospacedDigit()
        }
    }

    private func actionSummary(_ action: MemoryRun.Action) -> String {
        let complete = action.count(.completed)
        let pending = action.count(.requested)
        let skipped = action.count(.skipped)
        let failed = action.count(.failed)
        let exit = action.confirmedExits
        let completed: String
        switch action.type {
        case .quitApp, .quitHeavyApp, .swapWarning:
            completed = L10n.memoryText("終了確認 \(exit)", "Quit confirmed \(exit)", "确认退出 \(exit)")
        case .restartApp:
            completed = L10n.memoryText("終了確認 \(exit) · 再起動 \(complete)",
                                        "Quit confirmed \(exit) · Relaunched \(complete)",
                                        "确认退出 \(exit) · 已重启 \(complete)")
        case .closeTab, .closeSafariTab:
            let closed = action.confirmedTabCloses
            completed = L10n.memoryText("閉じたタブ \(closed)", "Tabs closed \(closed)", "已关闭 \(closed)")
        default:
            completed = L10n.memoryText("完了 \(complete)", "Completed \(complete)", "已完成 \(complete)")
        }
        return [completed,
                L10n.memoryText("要求送信 \(pending)", "Requests sent \(pending)", "已发送请求 \(pending)"),
                L10n.memoryText("スキップ \(skipped)", "Skipped \(skipped)", "已跳过 \(skipped)"),
                L10n.memoryText("失敗 \(failed)", "Failed \(failed)", "失败 \(failed)")].joined(separator: " · ")
    }

    private func reasons(for action: MemoryRun.Action) -> [String] {
        let reasons = action.targets.compactMap { target -> String? in
            if let reason = target.reason {
                let message = L10n.phase1Reason(reason)
                return target.target.map { "\($0) · \(message)" } ?? message
            }
            if target.status == .requested {
                if action.type == .restartApp {
                    return L10n.memoryText("終了要求を送信済み。再起動は未実行です。アプリが閉じたら、必要に応じて手動で開いてください。",
                                           "Quit requested. Relaunch has not started. Once the app closes, reopen it manually if needed.",
                                           "已发送退出请求，尚未重新启动。应用关闭后，如有需要请手动重新打开。")
                }
                return L10n.memoryText("終了要求を送信済み。保存確認などで待機中です。",
                                       "Quit requested. The app may be waiting for you to save.",
                                       "已请求退出，应用可能正在等待保存确认。")
            }
            return nil
        }
        return Dictionary(grouping: reasons, by: { $0 }).sorted(by: { $0.key < $1.key }).map { text, matches in
            matches.count > 1 ? "\(text) ×\(matches.count)" : text
        }
    }

    private func followUpText(_ run: MemoryRun) -> String {
        switch run.trend {
        case .rebound(let swap, let compressed, let pressure):
            var increases: [String] = []
            if swap > 0 { increases.append("Swap +\(L10n.memorySize(swap))") }
            if compressed > 0 { increases.append("\(L10n.phase1Compressed) +\(L10n.memorySize(compressed))") }
            if let pressure { increases.append("\(L10n.phase1Pressure) ↑ \(pressure.severity.localizedName)") }
            let values = increases.joined(separator: " · ")
            return L10n.memoryText("再測定で再増加 · \(values)", "Increased at recheck · \(values)", "复测时回升 · \(values)")
        case .improvementHeld:
            return L10n.memoryText("再測定で改善を維持中", "Improvement held at recheck", "复测显示改善仍在持续")
        case .improvedAtFollowUp:
            return L10n.memoryText("再測定で改善を確認しました。", "Improvement measured at recheck.", "复测时确认有所改善。")
        case .noMeasuredImprovement:
            return L10n.memoryText("再測定で明確な改善は確認できませんでした。",
                                   "No clear improvement at recheck.", "复测未发现明显改善。")
        case nil:
            if run.followUpMissed || run.followUp != nil {
                return L10n.memoryText("再測定結果を比較できませんでした。",
                                       "No comparable recheck available.", "没有可比较的复测结果。")
            }
            return L10n.memoryText("約3分後に自動で再測定します。",
                                   "Automatic recheck in about 3 minutes.", "约 3 分钟后自动复测。")
        }
    }

}
