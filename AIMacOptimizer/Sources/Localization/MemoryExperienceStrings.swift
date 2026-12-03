import Foundation

extension L10n {
    static func memoryText(_ japanese: @autoclosure () -> String,
                           _ english: @autoclosure () -> String,
                           _ chinese: @autoclosure () -> String) -> String {
        switch current {
        case .japanese: return japanese()
        case .english: return english()
        case .chinese: return chinese()
        }
    }

    static var phase1Pressure: String { memoryText("圧迫度", "Memory pressure", "内存压力") }
    static var phase1Compressed: String { memoryText("圧縮メモリ", "Compressed memory", "压缩内存") }
    static var phase1PressureHelp: String {
        memoryText("圧迫度は、Mac が作業用メモリを確保する難しさです。",
                   "Memory pressure shows how hard it is for your Mac to make memory available.",
                   "内存压力反映 Mac 为任务腾出内存的难度。")
    }
    static var phase1SwapHelp: String {
        memoryText("Swap はディスクで代用しているメモリです。",
                   "Swap is disk space used in place of RAM.",
                   "Swap 是用磁盘空间暂时代替的内存。")
    }
    static var phase1CompressedHelp: String {
        memoryText("圧縮メモリは、場所を節約するために小さくまとめたメモリです。",
                   "Compressed memory is RAM the Mac has packed down to save space.",
                   "压缩内存是 Mac 为节省空间而压缩的内存。")
    }
    static var phase1ProtectedTab: String {
        memoryText("ログインや検索に使うタブです。閉じる場合は個別に選んでください。",
                   "Select this sign-in or search tab explicitly if you want to close it.",
                   "这是登录或搜索标签页。若要关闭，请单独勾选。")
    }
    static var phase1OpenMemory: String {
        memoryText("タップして犯人ボードを開く", "Tap to open memory contributors", "点按查看主要内存占用")
    }
    static var phase1Board: String {
        memoryText("メモリの犯人ボード", "Memory contributors", "主要内存占用")
    }
    static var phase1NotificationRule: String {
        memoryText("メモリ圧迫が続くときや、Swap の出入り・使用量が急に増えたときに通知します。",
                   "Alerts when memory pressure persists, swap I/O is high, or swap use grows quickly.",
                   "内存压力持续、交换读写频繁或交换用量快速上升时发出通知。")
    }

    static func phase1AlertBody(_ reason: MemoryAlertTracker.Reason, memory: SystemMemoryInfo,
                                culprit: ProcessMemoryInfo?) -> String {
        let summary: String
        switch reason {
        case .pressure(let pressure):
            let level = pressure.severity.localizedName
            summary = memoryText("メモリ圧迫が続いています（\(level)）",
                                 "Memory pressure remains elevated (\(level))", "内存压力持续偏高（\(level)）")
        case .swapIO(let rate):
            let formatted = String(format: "%.1f MB/s", rate)
            summary = memoryText("Swap の読み書きが増えています（\(formatted)）",
                                 "High swap I/O (\(formatted))", "交换读写频繁（\(formatted)）")
        case .swapGrowth(let amount):
            let formatted = memorySize(amount)
            summary = memoryText("Swap が直近1分以内に \(formatted) 増えました",
                                 "Swap grew by \(formatted) within a minute", "一分钟内交换用量增加了 \(formatted)")
        }
        let usage = "Swap \(memory.swapFormatted)"
        return [summary, usage, culprit.map(phase1Largest)].compactMap { $0 }.joined(separator: " · ")
    }

    static func phase1Largest(_ process: ProcessMemoryInfo) -> String {
        let value = "\(process.name) \(process.memoryFormatted)"
        return memoryText("最大の使用元は \(value)", "Largest contributor is \(value)", "最大占用来自 \(value)")
    }

    static func phase1Restart(days: Int, swap: String) -> String {
        memoryText("作業を保存し、Mac を再起動するのが最も確実です（連続稼働\(days)日・Swap \(swap)）。",
                   "Save your work and restart your Mac for the most reliable reset (\(days) days running, \(swap) swap).",
                   "请先保存工作。重启 Mac 是最可靠的恢复方式（已连续运行 \(days) 天、使用 \(swap) 交换空间）。")
    }

    static func phase1BrowserState(_ state: TabAnalysisState) -> String {
        switch state {
        case .available: return memoryText("分析済み", "Analyzed", "已分析")
        case .empty: return memoryText("開いているタブなし", "No open tabs", "没有打开的标签页")
        case .permissionDenied: return memoryText("権限なし", "Permission denied", "权限未授予")
        case .unavailable: return memoryText("分析できません", "Unavailable", "无法分析")
        }
    }

    static func phase1Reason(_ reason: TargetOutcome.Reason) -> String {
        switch reason {
        case .targetChanged: return memoryText("対象が移動または変更済み", "Target moved or changed", "目标已移动或更改")
        case .ambiguousTab: return memoryText("同じタイトルとURLのタブが複数", "Multiple tabs share this title and URL", "多张标签页的标题和网址相同")
        case .permissionDenied: return phase1BrowserState(.permissionDenied)
        case .unavailable: return memoryText("対象を確認できません", "Target could not be verified", "无法确认目标")
        case .requestRejected: return memoryText("終了要求が拒否されました", "Quit request was rejected", "退出请求被拒绝")
        case .relaunchFailed: return memoryText("終了確認済み・起動に失敗", "Quit confirmed, relaunch failed", "已确认退出，重新启动失败")
        case .alreadyRequested: return memoryText("終了処理中", "Quit already in progress", "正在退出")
        }
    }

    static func memorySize(_ mb: Double) -> String {
        abs(mb) >= 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }
}
