import SwiftUI
import AppKit

/// 通知タップ等から「ポップオーバーの表示タブ」を外部指定するための共有ナビ
final class PopoverNavigation: ObservableObject {
    static let shared = PopoverNavigation()
    /// 表示したいタブ(0=メモリ,1=ストレージ,2=診断,3=ツール)。処理後 nil に戻す
    @Published var requestedTab: Int?
    @Published private(set) var memoryBoardRequest = UUID()

    func openMemoryBoard() {
        requestedTab = 0
        memoryBoardRequest = UUID()
    }

    private init() {}
}

/// Main popover view with Memory, Storage, and Diagnosis tabs
struct PopoverView: View {
    @ObservedObject var monitor: ProcessMonitor
    @StateObject private var license = LicenseManager.shared
    @StateObject private var diagnosisEngine: DeepDiagnosisEngine
    @StateObject private var chatService = AIChatService()
    @StateObject private var batteryMonitor = BatteryMonitor()
    @StateObject private var memoryViewModel = PopoverViewModel()
    @ObservedObject private var popNav = PopoverNavigation.shared
    @State private var selectedTab = 0
    /// 「設定」タブはウィンドウを開くランチャーなので、実際に表示する内容タブは別管理（チラつき防止）
    @State private var lastContentTab = 0
    @State private var showChat = false

    init(monitor: ProcessMonitor) {
        self._monitor = ObservedObject(wrappedValue: monitor)
        self._diagnosisEngine = StateObject(wrappedValue: DeepDiagnosisEngine(processMonitor: monitor))
    }

    var body: some View {
        VStack(spacing: 0) {
            if showChat {
                AIChatView(chatService: chatService, license: license, onBack: {
                    withAnimation { showChat = false }
                })
            } else {
                // Pro badge or Free tier indicator
                tierBadge

                // 既定ONにした匿名統計を、既存ユーザーへ一度だけ正直に伝える
                if showAnalyticsNotice {
                    analyticsNoticeBanner
                }

                // Tab Selector（上部セグメント）
                Picker("", selection: $selectedTab) {
                    Text(L10n.memoryUsage).tag(0)
                    Text(L10n.storageUsage).tag(1)
                    Text(L10n.tools).tag(3)
                    Text(L10n.diagnosis).tag(2)
                    Text(L10n.settings).tag(4)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .onChange(of: selectedTab) { newValue in
                    // どのタブを見たか（匿名）
                    let tabName = ["memory", "storage", "diagnosis", "tools", "settings"]
                    let idx = [0, 1, 2, 3, 4].firstIndex(of: newValue) ?? 0
                    AnalyticsService.shared.track("tab_view", ["tab": tabName[idx]])
                    // 一番右「設定」は独立ウィンドウで開き、タブ表示は直前の内容へ戻す
                    if newValue == 4 {
                        openSettings()
                        DispatchQueue.main.async { selectedTab = lastContentTab }
                    } else {
                        lastContentTab = newValue
                    }
                }

                if lastContentTab == 0 {
                    MemoryTabView(monitor: monitor, viewModel: memoryViewModel)
                } else if lastContentTab == 1 {
                    StorageTabView(license: license)
                } else if lastContentTab == 3 {
                    ToolsTabView(batteryMonitor: batteryMonitor, license: license)
                } else {
                    DiagnosisView(engine: diagnosisEngine, license: license, onOpenChat: {
                        // Inject diagnosis context into chat
                        if let report = diagnosisEngine.lastReport {
                            chatService.setDiagnosisContext(report)
                        }
                        withAnimation { showChat = true }
                    })
                }
            }
        }
        .frame(width: 320, height: 580)
        // 通知タップ等でタブ指定が来たら切り替える（例: レポート通知→診断タブ）
        .onChange(of: popNav.requestedTab) { newValue in
            guard let t = newValue else { return }
            showChat = false
            selectedTab = t
            lastContentTab = t
            popNav.requestedTab = nil
        }
        .onAppear {
            if let t = popNav.requestedTab {
                selectedTab = t
                lastContentTab = t
                popNav.requestedTab = nil
            }
        }
    }

    @State private var showAnalyticsNotice = AnalyticsService.shared.needsNotice
        && UserDefaults.standard.bool(forKey: "onboardingCompleted")

    private var analyticsNoticeBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("匿名の利用統計を送るようになりました")
                .font(.caption).bold()
            Text("改善のため、起動回数・使ったタブ・バージョン等の匿名イベントだけを送ります。ファイル名・メモリ内容・診断結果・個人データは送りません。")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("OFFにする") {
                    AnalyticsService.shared.enabled = false
                    AnalyticsService.shared.acknowledgeNotice()
                    withAnimation { showAnalyticsNotice = false }
                }
                Spacer()
                Button("OK") {
                    AnalyticsService.shared.acknowledgeNotice()
                    withAnimation { showAnalyticsNotice = false }
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(Color.blue.opacity(0.06))
        .cornerRadius(8)
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    private var tierBadge: some View {
        HStack(spacing: 6) {
            if license.currentTier.isPro {
                HStack(spacing: 4) {
                    Image(systemName: "crown.fill")
                        .font(.system(size: 10))
                        .foregroundColor(.orange)
                    Text(license.currentTier.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.orange)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.orange.opacity(0.15))
                .cornerRadius(10)
            } else {
                HStack(spacing: 4) {
                    Text("Free")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            if !license.currentTier.isPro {
                Button(action: { openSettings(initialTab: 1) }) {
                    Text(L10n.upgradeToPro)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            LinearGradient(
                                colors: [.blue, .purple],
                                startPoint: .leading, endPoint: .trailing
                            )
                        )
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}

// MARK: - Memory Tab

struct MemoryTabView: View {
    @ObservedObject var monitor: ProcessMonitor
    @ObservedObject var viewModel: PopoverViewModel
    @ObservedObject private var navigation = PopoverNavigation.shared
    @AppStorage(AffiliateManager.recommendationsEnabledKey)
    private var showAffiliateRecommendations = AffiliateManager.recommendationsEnabledByDefault
    @State private var affiliateRecs: [AffiliateRecommendation] = []
    @State private var showAllProcesses = false

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    processListSection.id("memory-board")
                    Divider()
                    memoryGaugeSection
                    Divider()
                    MemoryRunHistoryView().id("memory-history")

                    if !viewModel.suggestions.isEmpty {
                        suggestionsSection
                        Divider()
                    }

                    actionSection

                    if showAffiliateRecommendations && !affiliateRecs.isEmpty {
                        Divider()
                        affiliateBannerSection
                    }
                }
            }
            .onReceive(navigation.$memoryBoardRequest.dropFirst()) { _ in
                scroll.scrollTo("memory-board", anchor: .top)
            }
            .onReceive(viewModel.$completedRunID.dropFirst().receive(on: DispatchQueue.main)) { id in
                guard id != nil else { return }
                withAnimation { scroll.scrollTo("memory-history", anchor: .top) }
            }
        }
        .task { await analyzeCurrentMemory() }
        .task(id: showAffiliateRecommendations) {
            guard showAffiliateRecommendations else {
                affiliateRecs = []
                return
            }
            let storageInfo = StorageAnalyzer().getStorageInfo()
            affiliateRecs = AffiliateManager.shared.getRecommendations(
                memoryUsagePercent: monitor.systemMemory.usagePercent,
                storageFreeGB: storageInfo.freeGB,
                storageTotalGB: storageInfo.totalGB
            ).filter { $0.category != .storage }
        }
    }

    private func analyzeCurrentMemory() async {
        let memory = monitor.systemMemory.totalMB > 0 ? monitor.systemMemory : monitor.sampleMemory()
        let processes = monitor.processes.isEmpty ? monitor.getAllProcesses() : monitor.processes
        await viewModel.loadSuggestions(systemMemory: memory, processes: processes)
    }

    // MARK: - Memory Gauge

    private var memoryGaugeSection: some View {
        VStack(spacing: 8) {
            HStack {
                Text(L10n.memoryUsage)
                    .font(.headline)
                Spacer()
                severityBadge
            }

            ZStack {
                Circle()
                    .stroke(Color.gray.opacity(0.2), lineWidth: 8)
                Circle()
                    .trim(from: 0, to: monitor.systemMemory.usagePercent / 100)
                    .stroke(gaugeColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.5), value: monitor.systemMemory.usagePercent)

                VStack(spacing: 2) {
                    Text("\(Int(monitor.systemMemory.usagePercent))%")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                    Text(L10n.used)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: 100, height: 100)

            HStack(spacing: 16) {
                memoryDetail(L10n.used, monitor.systemMemory.usedFormatted, .blue)
                memoryDetail(L10n.free, monitor.systemMemory.freeFormatted, .green)
                memoryDetail(L10n.swap, monitor.systemMemory.swapFormatted, .orange)
            }
            .font(.caption)

            DisclosureGroup(L10n.memoryText("メモリの指標", "About these readings", "了解这些指标")) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.phase1PressureHelp)
                    Text(L10n.phase1SwapHelp)
                    Text(L10n.phase1CompressedHelp)
                    Text("\(L10n.phase1Compressed) \(L10n.memorySize(monitor.systemMemory.compressedMB))")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundColor(.secondary)
            }
            .font(.caption2)
        }
        .padding()
    }

    private var severityBadge: some View {
        Text("\(L10n.phase1Pressure) · \(monitor.systemMemory.severity.localizedName)")
            .font(.caption)
            .fontWeight(.medium)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(severityColor.opacity(0.15))
            .foregroundColor(severityColor)
            .cornerRadius(4)
    }

    private func memoryDetail(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(color)
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Process List

    private var processListSection: some View {
        let processes = monitor.topProcesses.filter { !$0.isSystemProcess }
        let uptime = MemoryOptimizer.bootTime.map { Date().timeIntervalSince1970 - Double($0) }
            ?? ProcessInfo.processInfo.systemUptime
        return VStack(alignment: .leading, spacing: 6) {
            Text(L10n.phase1Board)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal)
            if let main = processes.first {
                Text(L10n.phase1Largest(main))
                    .font(.caption.weight(.medium))
                    .padding(.horizontal)
                    .lineLimit(2)
            }
            if SmartAdvisor.shouldSuggestMacRestart(swapMB: monitor.systemMemory.swapUsedMB, uptime: uptime) {
                Text(L10n.phase1Restart(days: Int(uptime / 86_400), swap: monitor.systemMemory.swapFormatted))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.horizontal)
            }

            ForEach(showAllProcesses ? processes : Array(processes.prefix(4))) { process in
                processRow(process)
            }

            if processes.count > 4 {
                Button(showAllProcesses ? L10n.memoryText("折りたたむ", "Show fewer", "收起")
                       : L10n.showTopProcesses(count: processes.count)) {
                    withAnimation(.easeInOut(duration: 0.2)) { showAllProcesses.toggle() }
                }
                .buttonStyle(.link)
                .font(.caption2)
                .padding(.horizontal)
            }
            if (showAllProcesses ? processes : Array(processes.prefix(4))).contains(where: \.includesResidentFallback) {
                Text(L10n.memoryText("※ 一部に常駐メモリ（RSS）を使用。共有メモリを含む場合があります。",
                                     "* Some readings use RSS and may include shared memory.",
                                     "※ 部分读数使用常驻内存（RSS），可能包含共享内存。"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.horizontal)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
    }

    private func processRow(_ process: ProcessMemoryInfo) -> some View {
        HStack {
            Circle()
                .fill(process.isSystemProcess ? Color.gray : Color.blue)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 1) {
                Text(process.name)
                    .font(.caption)
                    .lineLimit(1)
                if !process.relatedProcessNames.isEmpty {
                    Text(process.relatedProcessNames.joined(separator: " + "))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .help(process.relatedProcessNames.joined(separator: ", "))
                } else if let parent = process.parentName {
                    Text(L10n.memoryText("親: \(parent)", "Parent: \(parent)", "父进程：\(parent)"))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            GeometryReader { geo in
                let maxMB = monitor.topProcesses.first?.memoryMB ?? 1
                let width = min(geo.size.width, geo.size.width * (process.memoryMB / maxMB))
                RoundedRectangle(cornerRadius: 2)
                    .fill(barColor(for: process.memoryMB))
                    .frame(width: width, height: 6)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(width: 60, height: 6)

            Text(process.memoryFormatted + (process.includesResidentFallback ? "*" : ""))
                .font(.caption2)
                .foregroundColor(.secondary)
                .frame(width: 62, alignment: .trailing)
        }
        .padding(.horizontal)
        .padding(.vertical, 2)
    }

    // MARK: - Suggestions (Expandable) with Free Limit

    private var suggestionsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "lightbulb.fill")
                    .foregroundColor(.yellow)
                    .font(.caption)
                Text(L10n.suggestions)
                    .font(.subheadline)
                    .fontWeight(.medium)

                Spacer()
            }
            .padding(.horizontal)
            .padding(.top, 8)

            // メモリ最適化提案は全ユーザー無制限（回数制限は撤廃）
            ForEach(Array(viewModel.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                SuggestionExpandableRow(
                    suggestion: $viewModel.suggestions[index]
                )
            }
        }
        .padding(.bottom, 8)
    }

    // MARK: - Affiliate Banner

    private var affiliateBannerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "sparkles")
                    .foregroundColor(.blue)
                    .font(.system(size: 10))
                Text(L10n.recommendations)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                Text(L10n.affiliateLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.gray.opacity(0.15))
                    .cornerRadius(3)
            }
            .padding(.horizontal)
            .padding(.top, 6)

            Text(L10n.affiliateDisclosure)
                .font(.caption2)
                .foregroundColor(.secondary)
                .padding(.horizontal)

            ForEach(affiliateRecs) { rec in
                Button(action: {
                    guard AffiliateManager.recommendationsEnabled, let url = URL(string: rec.affiliateURL) else { return }
                    AffiliateManager.shared.trackClick(recommendation: rec)
                    NSWorkspace.shared.open(url)
                }) {
                    HStack(spacing: 8) {
                        Image(systemName: rec.icon)
                            .font(.system(size: 14))
                            .foregroundColor(.blue)
                            .frame(width: 24)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(rec.title)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.primary)
                            Text(rec.description)
                                .font(.system(size: 9))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 10))
                            .foregroundColor(.blue)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.blue.opacity(0.04))
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
            }
        }
        .padding(.bottom, 6)
    }

    // MARK: - Actions

    /// ボタン文言：実行中は状況、待機中は「ワンクリック最適化（N件）」で件数を見せる。
    private var optimizeButtonLabel: String {
        if viewModel.isOptimizing { return viewModel.optimizingStatus }
        if let preview = viewModel.optimizePreview { return "\(L10n.oneClickOptimize)（\(preview.count)件）" }
        return L10n.oneClickOptimize
    }

    private var actionSection: some View {
        VStack(spacing: 8) {
            browserStatusSection

            // 実行する操作と、削除やアプリ終了の注意点を予告
            if !viewModel.isOptimizing, let preview = viewModel.optimizePreview {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10))
                            .foregroundColor(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(preview.lines, id: \.self) { line in
                                Text("・\(line)")
                                    .font(.system(size: 10))
                                    .foregroundColor(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if preview.estimatedMB >= 1 {
                                Text(L10n.memoryText("対象のディスク使用量 約\(preview.estimatedFormatted)",
                                                     "Selected disk usage: about \(preview.estimatedFormatted)",
                                                     "选择项目占用磁盘约 \(preview.estimatedFormatted)"))
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    if !preview.riskNote.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: preview.deletesFiles ? "exclamationmark.triangle.fill" : "info.circle")
                                .font(.system(size: 9))
                                .foregroundColor(preview.deletesFiles ? .orange : .secondary)
                            Text(preview.riskNote)
                                .font(.system(size: 9))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.05))
                .cornerRadius(8)
            }

            Button(action: {
                Task { await viewModel.optimize(processes: monitor.processes) }
            }) {
                HStack {
                    if viewModel.isOptimizing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "bolt.fill")
                    }
                    Text(optimizeButtonLabel)
                        .fontWeight(.medium)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .disabled(viewModel.isOptimizing || viewModel.isAnalyzing || viewModel.optimizePreview == nil)

            // ② 実行中は「今どの処理をしているか」を1件ずつ実況（チェックが付いていく）
            if viewModel.isOptimizing, !viewModel.steps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(viewModel.steps.enumerated()), id: \.element.id) { idx, step in
                        let isActive = !step.done && viewModel.steps.prefix(idx).allSatisfy(\.done)
                        HStack(spacing: 6) {
                            if step.done {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundColor(.green)
                            } else if isActive {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.6)
                                    .frame(width: 11, height: 11)
                            } else {
                                Image(systemName: "circle")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary.opacity(0.4))
                            }
                            Text(isActive ? step.label + "…" : step.label)
                                .font(.system(size: 10))
                                .foregroundColor(step.done || isActive ? .primary : .secondary)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.04))
                .cornerRadius(8)
                .transition(.opacity)
            }

            HStack {
                Button(action: { openSettings() }) {
                    Text(L10n.settings)
                }
                .font(.caption)
                .foregroundColor(.secondary)
                Spacer()
                Button(L10n.quit) {
                    NSApplication.shared.terminate(nil)
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
        }
        .padding()
    }

    // MARK: - Helpers

    private var gaugeColor: Color {
        switch monitor.systemMemory.severity {
        case .low: return .green
        case .medium: return .yellow
        case .high: return .red
        }
    }

    private var severityColor: Color { gaugeColor }

    private func barColor(for memoryMB: Double) -> Color {
        if memoryMB > 1024 { return .red }
        if memoryMB > 500 { return .orange }
        return .blue
    }

    private var browserStatusSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            if viewModel.browserStates.values.contains(.permissionDenied) {
                Text(L10n.memoryText("ブラウザタブの分析権限が未許可です。",
                                     "Permission to analyze browser tabs is missing.",
                                     "尚未授予分析浏览器标签页的权限。"))
                    .foregroundColor(.orange)
                Button(L10n.openAutomationSettings) { ChromeTabAnalyzer.openAutomationPreferences() }
                    .buttonStyle(.link)
            }
            ForEach(TabBrowser.allCases, id: \.self) { browser in
                if let state = viewModel.browserStates[browser] {
                    Text("\(browser.name) · \(L10n.phase1BrowserState(state))")
                        .foregroundColor(.secondary)
                }
            }
            Button(viewModel.isAnalyzing ? L10n.analyzing
                   : L10n.memoryText("候補を再分析", "Refresh suggestions", "重新分析建议")) {
                Task { await analyzeCurrentMemory() }
            }
            .disabled(viewModel.isOptimizing || viewModel.isAnalyzing)
        }
        .font(.caption2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Suggestion Expandable Row

struct SuggestionExpandableRow: View {
    @Binding var suggestion: OptimizationSuggestion
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header row (tappable)
            Button(action: { withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() } }) {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .frame(width: 12)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(suggestion.title)
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.primary)
                        // 解放量の「目安」は、実測で数値を出せる操作（アプリ終了・キャッシュ/一時ファイル削除）
                        // に限って表示する。タブ/DNS/拡張/ログイン項目/Swap等は予測が当てにならない、
                        // または情報提供のみで実際は解放しないため、緑の数値は出さない（実測結果は実行後に表示）。
                        if showsSavingEstimate(suggestion) {
                            Text(L10n.maxSavingEstimate(suggestion.savingFormatted))
                                .font(.caption2)
                                .foregroundColor(.green)
                        }
                    }
                    Spacer()

                    if !suggestion.isInformational && !suggestion.detailItems.isEmpty {
                        Text("\(suggestion.detailItems.filter(\.isSelected).count)/\(suggestion.detailItems.count)")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.gray.opacity(0.1))
                            .cornerRadius(4)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal)
            .padding(.vertical, 4)

            // Expanded detail items
            if isExpanded && !suggestion.detailItems.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(suggestion.detailItems.enumerated()), id: \.element.id) { index, item in
                        SuggestionDetailRow(item: $suggestion.detailItems[index], isSelectable: !suggestion.isInformational)
                    }
                }
                .padding(.leading, 28)
                .padding(.trailing, 12)
                .padding(.bottom, 6)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(isExpanded ? Color.gray.opacity(0.04) : Color.clear)
        .cornerRadius(6)
    }

    /// 実測で解放量を出せる操作だけ「目安」を表示する。
    /// タブ/再起動/フォント/拡張/ログイン項目/Swap は予測が当てにならない or 情報提供のみのため数値を出さない。
    private func showsSavingEstimate(_ s: OptimizationSuggestion) -> Bool {
        switch s.type {
        case .clearBrowserCache, .emptyTrash:
            return s.estimatedSavingMB >= 1
        default:
            return false
        }
    }
}

struct SuggestionDetailRow: View {
    @Binding var item: SuggestionDetailItem
    var isSelectable = true

    var body: some View {
        HStack(spacing: 6) {
            if isSelectable {
                Toggle(isOn: $item.isSelected) { Text(item.name) }
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .accessibilityLabel(item.name)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(item.name)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .foregroundColor(item.isSelected ? .primary : .secondary)

                    if item.isRecommended {
                        Text(L10n.recommended)
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.orange)
                            .cornerRadius(3)
                    }
                }

                Text(item.detail)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(3)
            }

            Spacer()

            if item.sizeMB > 0 {
                Text(item.sizeFormatted)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Storage Tab (Expandable) with Pro Gating

struct StorageTabView: View {
    @StateObject private var analyzer = StorageAnalyzer()
    @ObservedObject var license: LicenseManager
    @ObservedObject private var diskGuard = DiskGuard.shared
    @State private var confirmSubItems: [StorageSubItem] = []
    @State private var confirmParentName: String = ""
    @State private var confirmAction: StorageAction?
    @State private var confirmCategory: StorageCategory?
    @State private var cleanupMessage: String?
    @State private var enableAutoFromNow = false
    // ストレージ文脈のおすすめ（アフィリ）＝外付けSSD等。空き容量の直下に表示
    @AppStorage(AffiliateManager.recommendationsEnabledKey)
    private var showAffiliateRecommendations = AffiliateManager.recommendationsEnabledByDefault
    @State private var affiliateRecs: [AffiliateRecommendation] = []
    // iCloud Drive のローカル実体サイズ（退避で空けられる見込み量）と退避中フラグ
    @State private var iCloudLocalMB: Double = 0
    @State private var iCloudEvicting = false

    var body: some View {
        // 画面全体をスクロール可能に（バナーが増えても下のスキャン/一覧まで到達できる）
        ScrollView {
        VStack(spacing: 0) {
            // ストレージ圧迫検知時の「安全に空ける」提案バナー
            if let plan = diskGuard.pendingPlan, !plan.isEmpty {
                diskPressureBanner(plan)
            }

            // 自動削除が有効なときは常に状態と「停止」を表示（後から止められるように）
            if diskGuard.settings.autoClean {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.badge.automatic.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.storageAutoCleanEnabled)
                            .font(.system(size: 11, weight: .semibold))
                        Text(L10n.storageAutoCleanDesc)
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(L10n.stop) {
                        diskGuard.settings.autoClean = false
                    }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(8)
                .background(Color.blue.opacity(0.06))
                .cornerRadius(8)
                .padding(.horizontal, 8)
                .padding(.top, 4)
            }

            storageOverview
            storageAffiliateBanner
            iCloudEvictAction
            Divider()

            if analyzer.isScanning {
                ProgressView(L10n.analyzing)
                    .padding(.vertical, 40)
            } else if analyzer.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.largeTitle)
                        .foregroundColor(.green)
                    Text(L10n.noSuggestions)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.top, 30)

                Button(L10n.startScan) {
                    Task { await analyzer.scan() }
                }
                .buttonStyle(.borderedProminent)
                .padding()
            } else {
                // Free tier: show items but lock deletion actions
                if !license.canDeleteStorage {
                    storageProUpgradeBanner
                }
                storageItemsList
            }

        }
        }
        // 確認と結果は画面の下に固定して出す。スクロール先頭に出すと、下の方のファイルで
        // ゴミ箱を押したときに画面外になり、押しても何も起きないように見えていた
        .safeAreaInset(edge: .bottom, spacing: 0) {
            storageBottomBar
        }
        .animation(.easeOut(duration: 0.18), value: confirmAction)
        .animation(.easeOut(duration: 0.18), value: cleanupMessage)
        // 表示時と、削除で空きが変わった時に「〇〇GB空き」を即更新する
        .task(id: showAffiliateRecommendations) {
            analyzer.storageInfo = analyzer.getStorageInfo()
            refreshAffiliateRecommendations()
        }
        .onChange(of: diskGuard.lastAutoCleanSummary) { _ in
            analyzer.storageInfo = analyzer.getStorageInfo()
        }
    }

    // MARK: - 画面下の確認バー／結果

    @ViewBuilder
    private var storageBottomBar: some View {
        if let action = confirmAction, !confirmSubItems.isEmpty {
            storageConfirmBar(action)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let message = cleanupMessage {
            let failed = message.contains("❌")
            HStack(spacing: 6) {
                Image(systemName: failed ? "xmark.octagon.fill" : "checkmark.circle.fill")
                    .foregroundColor(failed ? .red : .green)
                Text(message)
                    .font(.system(size: 11, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke((failed ? Color.red : Color.green).opacity(0.5), lineWidth: 1))
            .shadow(color: .black.opacity(0.15), radius: 6, y: -1)
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .onAppear {
                // 4秒で自動的に消す
                let shown = message
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    if cleanupMessage == shown { withAnimation { cleanupMessage = nil } }
                }
            }
        }
    }

    /// ゴミ箱/iCloud へ移す前の確認（popover を閉じないよう .alert ではなくその場に出す）
    private func storageConfirmBar(_ action: StorageAction) -> some View {
        let totalSizeMB = confirmSubItems.reduce(0.0) { $0 + $1.sizeMB }
        let sizeStr = totalSizeMB >= 1024
            ? String(format: "%.1f GB", totalSizeMB / 1024)
            : String(format: "%.0f MB", totalSizeMB)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                    .font(.system(size: 15))
                Text(L10n.confirm)
                    .font(.system(size: 12, weight: .bold))
                Spacer()
            }
            Text(L10n.confirmStorageAction(parent: confirmParentName, count: confirmSubItems.count, size: sizeStr, action: action.localizedName))
                .font(.system(size: 11))
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer()
                Button {
                    confirmSubItems = []
                    confirmAction = nil
                    confirmCategory = nil
                } label: {
                    Text(L10n.cancel)
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .keyboardShortcut(.cancelAction)

                Button {
                    executeConfirmedAction()
                } label: {
                    Text(action.localizedName)
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.regular)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange, lineWidth: 1.5))
        .shadow(color: .black.opacity(0.25), radius: 10, y: -2)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }

    private func refreshAffiliateRecommendations() {
        affiliateRecs = AffiliateManager.shared.getRecommendations(
            memoryUsagePercent: 0,
            storageFreeGB: analyzer.storageInfo.freeGB,
            storageTotalGB: analyzer.storageInfo.totalGB
        ).filter { $0.category == .storage }
    }

    // MARK: - ストレージ圧迫「安全に空ける」提案バナー

    @ViewBuilder
    private func diskPressureBanner(_ plan: SafeCleanupPlan) -> some View {
        let emergency = diskGuard.pressureLevel == .emergency
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: emergency ? "exclamationmark.triangle.fill" : "internaldrive.fill")
                    .foregroundColor(emergency ? .red : .orange)
                    .font(.system(size: 14))
                Text(emergency ? "緊急：空き容量が極めて少ない" : L10n.storagePressureDetected)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(emergency ? .red : .primary)
                Spacer()
                Text(L10n.storageUsageSummary(percent: Int(plan.usagePercentBefore), freeGB: String(format: "%.1f", plan.freeGBBefore)))
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }

            Text(L10n.safeCleanupAvailable(plan.totalFormatted))
                .font(.system(size: 11))
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)

            // なぜほぼリスク0か・何を消すのかを明示（データ損失の不安を取り除く）
            Text("対象は、アプリ・ブラウザ・開発ツールが自動で作り直すキャッシュ/ログだけです。写真・書類・アプリ本体・設定・フォントは対象外で、削除してもデータは失われません（各項目の内訳は下に表示）。")
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // 何を消すか + 安全度の内訳
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(plan.candidates) { item in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: item.safety.icon)
                                .font(.system(size: 9))
                                .foregroundColor(safetyColor(item.safety))
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(item.name)
                                        .font(.system(size: 10, weight: .medium))
                                        .lineLimit(1)
                                    Text(item.safety.localizedName)
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundColor(safetyColor(item.safety))
                                    Spacer()
                                    Text(item.sizeFormatted)
                                        .font(.system(size: 9))
                                        .foregroundColor(.secondary)
                                }
                                Text(item.reason)
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 150)
            .scrollIndicators(.visible)

            Toggle(isOn: $enableAutoFromNow) {
                Text(L10n.autoCleanFromNow)
                    .font(.system(size: 10))
            }
            .toggleStyle(.checkbox)

            HStack(spacing: 10) {
                Button {
                    diskGuard.dismissPendingPlan()
                } label: {
                    Text(L10n.later)
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button {
                    diskGuard.approvePendingPlan(enableAutoFromNow: enableAutoFromNow)
                    // 実際の解放量は削除完了後に通知でお知らせ（ここでは見込み値を断定しない）
                    cleanupMessage = L10n.cleanupStarted
                } label: {
                    Text(L10n.cleanNowSafely(plan.totalFormatted))
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background((emergency ? Color.red : Color.blue).opacity(0.08))
        .cornerRadius(8)
        .padding(.horizontal, 8)
        .padding(.top, 4)
    }

    private func safetyColor(_ safety: CleanupSafety) -> Color {
        switch safety {
        case .safe: return .green
        case .caution: return .orange
        }
    }

    // MARK: - Pro Upgrade Banner for Storage

    private var storageProUpgradeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.system(size: 12))
                .foregroundColor(.orange)

            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.proRequiredForDeletion)
                    .font(.system(size: 11, weight: .semibold))
                Text(L10n.scanResultsFreeOK)
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button(action: { openSettings(initialTab: 1) }) {
                Text(L10n.toPro)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        LinearGradient(
                            colors: [.blue, .purple],
                            startPoint: .leading, endPoint: .trailing
                        )
                    )
                    .cornerRadius(8)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.06))
    }

    /// MB を読みやすい単位に。
    private func fmtGB(_ mb: Double) -> String {
        mb >= 1024 ? String(format: "%.1fGB", mb / 1024) : String(format: "%.0fMB", mb)
    }

    // iCloud Drive をローカルから退避（evict）。空きが少ない時に表示。クラウドには残る＝安全。
    // 「何が起きて・どれだけ空くか」を明示して効果を分かりやすくする。
    @ViewBuilder
    private var iCloudEvictAction: some View {
        if analyzer.storageInfo.totalGB > 0, analyzer.storageInfo.freeGB < 20 {
            let hasSize = iCloudLocalMB >= 100
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 12)).foregroundColor(.blue)
                    Text("iCloud Driveをローカルから退避")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    if hasSize {
                        Text("約\(fmtGB(iCloudLocalMB))解放")
                            .font(.system(size: 10, weight: .bold)).foregroundColor(.blue)
                    }
                }

                // 効果（どれだけ空くか）
                Text(hasSize
                     ? "今この Mac には iCloud のファイル実体が約\(fmtGB(iCloudLocalMB))ぶん保存されています。退避するとその実体を消して、これだけ空きが増えます。"
                     : "同期のためローカルに保持しているiCloudファイルの実体を消して空きを増やします。")
                    .font(.system(size: 9)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // 安全性（データは消えない）
                Text("ファイルはiCloud上にそのまま残り、開いた時に自動で再ダウンロードされます。写真・書類は失われません。")
                    .font(.system(size: 9)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    iCloudEvicting = true
                    cleanupMessage = "iCloud Driveを退避中…"
                    let analyzer = analyzer
                    DispatchQueue.global(qos: .userInitiated).async {
                        let freed = analyzer.evictICloudDrive()
                        DispatchQueue.main.async {
                            analyzer.storageInfo = analyzer.getStorageInfo()
                            iCloudEvicting = false
                            iCloudLocalMB = 0
                            cleanupMessage = freed > 100
                                ? "iCloud Driveを退避し約\(fmtGB(freed))空けました（クラウドには残っています）"
                                : "iCloud Driveの退避を実行しました（反映に少し時間がかかる場合があります）"
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if iCloudEvicting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.down.circle.fill").font(.system(size: 11))
                        }
                        Text(hasSize ? "今すぐ退避して約\(fmtGB(iCloudLocalMB))空ける" : "iCloud Driveを退避")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent).tint(.blue).controlSize(.small)
                .disabled(iCloudEvicting)
            }
            .padding(10)
            .background(Color.blue.opacity(0.05))
            .cornerRadius(8)
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .onAppear {
                // ローカル占有サイズを一度だけ背景で測る（UIはブロックしない）
                if iCloudLocalMB == 0, !iCloudEvicting {
                    let analyzer = analyzer
                    DispatchQueue.global(qos: .utility).async {
                        let mb = analyzer.iCloudLocalSizeMB()
                        DispatchQueue.main.async { iCloudLocalMB = mb }
                    }
                }
            }
        }
    }

    // ストレージ文脈のおすすめ（アフィリ＝AffiliateManager・外付けSSD等）。空き容量の直下に分かりやすく表示
    @ViewBuilder
    private var storageAffiliateBanner: some View {
        if showAffiliateRecommendations && !affiliateRecs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "externaldrive.badge.plus")
                        .font(.system(size: 11)).foregroundColor(.blue)
                    Text(L10n.recommendations)
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text(L10n.affiliateLabel)
                        .font(.caption2.weight(.semibold)).foregroundColor(.primary)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.gray.opacity(0.15)).cornerRadius(3)
                }
                Text(L10n.affiliateDisclosure)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                ForEach(affiliateRecs) { rec in
                    Button {
                        guard AffiliateManager.recommendationsEnabled, let url = URL(string: rec.affiliateURL) else { return }
                        AffiliateManager.shared.trackClick(recommendation: rec)
                        AnalyticsService.shared.track("storage_affiliate_click", ["title": rec.title])
                        NSWorkspace.shared.open(url)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: rec.icon)
                                .font(.system(size: 14)).foregroundColor(.blue).frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(rec.title).font(.system(size: 11, weight: .medium)).foregroundColor(.primary)
                                Text(rec.description).font(.system(size: 9)).foregroundColor(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right.square").font(.system(size: 10)).foregroundColor(.blue)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Color.blue.opacity(0.06)).cornerRadius(8)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .onAppear { AnalyticsService.shared.track("storage_affiliate_impression", ["count": affiliateRecs.count]) }
        }
    }

    private var storageOverview: some View {
        VStack(spacing: 8) {
            HStack {
                Text(L10n.storageUsage)
                    .font(.headline)
                Spacer()
                Text(analyzer.storageInfo.freeFormatted + " " + L10n.free)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            GeometryReader { geo in
                let usageRatio = analyzer.storageInfo.totalGB > 0
                    ? analyzer.storageInfo.usedGB / analyzer.storageInfo.totalGB
                    : 0

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.gray.opacity(0.2))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(usageRatio > 0.9 ? Color.red : usageRatio > 0.7 ? Color.orange : Color.blue)
                        .frame(width: geo.size.width * usageRatio)
                }
            }
            .frame(height: 12)

            HStack {
                Text("\(analyzer.storageInfo.usedFormatted) / \(analyzer.storageInfo.totalFormatted)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
            }
        }
        .padding()
        .onAppear {
            analyzer.storageInfo = analyzer.getStorageInfo()
        }
    }

    private var storageItemsList: some View {
        // 外側が ScrollView なので、ここは素の LazyVStack（二重スクロールを避ける）
        LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(analyzer.items.enumerated()), id: \.element.id) { index, item in
                    StorageExpandableRow(
                        item: $analyzer.items[index],
                        analyzer: analyzer,
                        isProUser: license.canDeleteStorage,
                        onSubItemAction: { parentItem, selectedSubs, action in
                            // Gate deletion behind Pro
                            guard license.canDeleteStorage else { return }

                            if parentItem.category == .cache || parentItem.category == .log {
                                let result = analyzer.clearSelectedSubItems(selectedSubs)
                                if result.success > 0 {
                                    cleanupMessage = L10n.clearedCount(result.success)
                                    Task {
                                        await analyzer.scan()
                                        analyzer.storageInfo = analyzer.getStorageInfo()
                                    }
                                }
                            } else {
                                confirmSubItems = selectedSubs
                                confirmParentName = parentItem.name
                                confirmAction = action
                                confirmCategory = parentItem.category
                            }
                        }
                    )
                }
            }
            .padding(.vertical, 4)
    }

    private func executeConfirmedAction() {
        guard let action = confirmAction, !confirmSubItems.isEmpty else { return }

        let result: (success: Int, failed: Int)
        switch action {
        case .delete, .moveToTrash:
            result = analyzer.moveSubItemsToTrash(confirmSubItems)
        case .moveToICloud:
            result = analyzer.moveSubItemsToICloud(confirmSubItems)
        }

        if result.success > 0 {
            cleanupMessage = L10n.actionDoneCount(result.success, action: action.localizedName)
            if result.failed > 0 {
                cleanupMessage! += L10n.actionFailedCount(result.failed)
            }
            Task {
                await analyzer.scan()
                analyzer.storageInfo = analyzer.getStorageInfo()
            }
        } else {
            cleanupMessage = L10n.operationFailed
        }

        confirmSubItems = []
        confirmAction = nil
        confirmCategory = nil
    }
}

// MARK: - Storage Expandable Row

struct StorageExpandableRow: View {
    @Binding var item: StorageItem
    let analyzer: StorageAnalyzer
    let isProUser: Bool
    /// Callback with (parentItem, selectedSubItems, action)
    let onSubItemAction: (StorageItem, [StorageSubItem], StorageAction) -> Void

    @State private var isExpanded = false
    @State private var subItemsLoaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                // Expand button
                Button(action: {
                    // 展開自体は即反応させ、重いファイルI/O(サブ項目取得)は背景で行ってから反映する
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
                    if isExpanded && !subItemsLoaded {
                        subItemsLoaded = true
                        let snapshot = item
                        let analyzer = analyzer
                        DispatchQueue.global(qos: .userInitiated).async {
                            let subs = analyzer.getSubItems(for: snapshot)
                            DispatchQueue.main.async { item.subItems = subs }
                        }
                    }
                }) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .frame(width: 12)
                }
                .buttonStyle(.plain)

                Image(systemName: item.category.icon)
                    .foregroundColor(.secondary)
                    .frame(width: 16)
                    .font(.system(size: 11))

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name)
                        .font(.caption)
                        .lineLimit(1)
                    Text(item.category.localizedName)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Text(item.sizeFormatted)
                    .font(.caption2)
                    .foregroundColor(.secondary)

                // Action menu - disabled for Free users
                if isProUser {
                    Menu {
                        if item.category == .cache || item.category == .log {
                            Button(L10n.clearChecked) {
                                let targets = selectedOrAllSubItems()
                                guard !targets.isEmpty else { return }
                                onSubItemAction(item, targets, .delete)
                            }
                            .disabled(subItemsLoaded && item.subItems.filter(\.isSelected).isEmpty)
                        } else {
                            Button(L10n.moveCheckedToTrash) {
                                let targets = selectedOrAllSubItems()
                                guard !targets.isEmpty else { return }
                                onSubItemAction(item, targets, .moveToTrash)
                            }
                            .disabled(subItemsLoaded && item.subItems.filter(\.isSelected).isEmpty)
                            Button(L10n.moveCheckedToICloud) {
                                let targets = selectedOrAllSubItems()
                                guard !targets.isEmpty else { return }
                                onSubItemAction(item, targets, .moveToICloud)
                            }
                            .disabled(subItemsLoaded && item.subItems.filter(\.isSelected).isEmpty)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.caption)
                            .foregroundColor(.blue)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)   // 「⋯」の右に出る紛らわしいドロップダウン矢印を消す
                    .fixedSize()
                    .frame(width: 24)
                } else {
                    // Lock icon for Free users
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundColor(.gray)
                        .frame(width: 24)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 4)

            // Expanded sub-items
            if isExpanded {
                if item.subItems.isEmpty {
                    HStack {
                        Spacer()
                        Text(L10n.noFiles)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(item.subItems.enumerated()), id: \.element.id) { subIndex, subItem in
                            StorageSubItemRow(subItem: $item.subItems[subIndex])
                        }

                        // Action buttons for selected sub-items (Pro only)
                        if isProUser {
                            let selectedSubs = item.subItems.filter(\.isSelected)
                            if !selectedSubs.isEmpty {
                                Divider().padding(.vertical, 4)
                                HStack(spacing: 8) {
                                    Text(L10n.selectedCount(selectedSubs.count))
                                        .font(.system(size: 10))
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    if item.category == .cache || item.category == .log {
                                        Button {
                                            onSubItemAction(item, selectedSubs, .delete)
                                        } label: {
                                            Text(L10n.clear)
                                                .font(.system(size: 11, weight: .medium))
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.blue)
                                        .controlSize(.small)
                                    } else {
                                        Button {
                                            onSubItemAction(item, selectedSubs, .moveToTrash)
                                        } label: {
                                            Text(L10n.toTrash)
                                                .font(.system(size: 11, weight: .medium))
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(.red)
                                        .controlSize(.small)

                                        Button {
                                            onSubItemAction(item, selectedSubs, .moveToICloud)
                                        } label: {
                                            Text(L10n.iCloud)
                                                .font(.system(size: 11, weight: .medium))
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.leading, 36)
                    .padding(.trailing, 12)
                    .padding(.bottom, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .background(isExpanded ? Color.gray.opacity(0.04) : Color.clear)
        .cornerRadius(6)
    }

    /// Returns only checked sub-items. If none expanded yet, treats as whole item selected.
    private func selectedOrAllSubItems() -> [StorageSubItem] {
        if subItemsLoaded && !item.subItems.isEmpty {
            let selected = item.subItems.filter(\.isSelected)
            // Only return checked items — never fall back to all
            return selected
        }
        // Not yet expanded — treat the whole category as one item
        return [StorageSubItem(
            path: item.path, name: item.name, sizeMB: item.sizeMB,
            isSelected: true, isRecommended: true, reason: ""
        )]
    }
}

struct StorageSubItemRow: View {
    @Binding var subItem: StorageSubItem

    var body: some View {
        HStack(spacing: 6) {
            Button(action: { subItem.isSelected.toggle() }) {
                Image(systemName: subItem.isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 11))
                    .foregroundColor(subItem.isSelected ? .blue : .gray)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(subItem.name)
                        .font(.system(size: 10))
                        .lineLimit(1)
                        .foregroundColor(subItem.isSelected ? .primary : .secondary)

                    if subItem.isRecommended {
                        Text(L10n.recommended)
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.orange)
                            .cornerRadius(3)
                    }
                }

                if !subItem.reason.isEmpty {
                    Text(subItem.reason)
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .lineLimit(3)
                }
            }

            Spacer()

            Text(subItem.sizeFormatted)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 2)
    }
}


// MARK: - Tools Tab (Battery Health + App Uninstaller)
struct ToolsTabView: View {
    @ObservedObject var batteryMonitor: BatteryMonitor
    @ObservedObject var license: LicenseManager
    @StateObject private var uninstaller = AppUninstaller()
    @State private var selectedSection = 0 // 0: battery, 1: uninstaller
    
    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedSection) {
                Text(L10n.battery).tag(0)
                Text(L10n.appManagement).tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 8)
            
            if selectedSection == 0 {
                batterySection
            } else {
                uninstallerSection
            }
        }
    }
    
    // MARK: - Battery Health
    private var batterySection: some View {
        ScrollView {
            VStack(spacing: 12) {
                if batteryMonitor.isAvailable {
                    // Battery gauge
                    VStack(spacing: 8) {
                        HStack {
                            Text(L10n.batteryHealth)
                                .font(.headline)
                            Spacer()
                            Text(batteryMonitor.conditionLocalized)
                                .font(.caption)
                                .fontWeight(.medium)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(batteryConditionColor.opacity(0.15))
                                .foregroundColor(batteryConditionColor)
                                .cornerRadius(4)
                        }
                        
                        // Health gauge
                        ZStack {
                            Circle()
                                .stroke(Color.gray.opacity(0.2), lineWidth: 8)
                            Circle()
                                .trim(from: 0, to: Double(batteryMonitor.healthPercent) / 100)
                                .stroke(batteryHealthColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            VStack(spacing: 2) {
                                Text("\(batteryMonitor.healthPercent)%")
                                    .font(.system(size: 24, weight: .bold, design: .rounded))
                                    .foregroundColor(batteryHealthColor)
                                Text(L10n.healthLevel)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .frame(width: 80, height: 80)
                    }
                    .padding()
                    
                    // Battery details grid
                    VStack(spacing: 6) {
                        batteryRow(L10n.chargingStatus, batteryMonitor.isCharging ? L10n.charging : L10n.onBattery,
                                   icon: batteryMonitor.isCharging ? "bolt.fill" : "battery.100")
                        batteryRow(L10n.batteryLevel, "\(batteryMonitor.batteryLevel)%", icon: "battery.75")
                        batteryRow(L10n.chargeCycles, L10n.cycleCountValue(batteryMonitor.cycleCount), icon: "arrow.triangle.2.circlepath")
                        batteryRow(L10n.maxCapacity, "\(batteryMonitor.maxCapacity) mAh", icon: "bolt.batteryblock")
                        batteryRow(L10n.designCapacity, "\(batteryMonitor.designCapacity) mAh", icon: "square.and.pencil")
                        if batteryMonitor.temperature > 0 {
                            batteryRow(L10n.temperature, String(format: "%.1f°C", batteryMonitor.temperature), icon: "thermometer.medium")
                        }
                        if !batteryMonitor.timeRemaining.isEmpty {
                            batteryRow(L10n.timeRemainingLabel, batteryMonitor.timeRemainingLocalized, icon: "clock")
                        }
                    }
                    .padding(.horizontal)
                    
                    // Battery tips
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Image(systemName: "lightbulb.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.yellow)
                            Text(L10n.batteryTips)
                                .font(.system(size: 11, weight: .medium))
                        }
                        Text(batteryMonitor.cycleCount > 800
                            ? L10n.batteryTipReplace
                            : L10n.batteryTipRange)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    .padding(10)
                    .background(Color.yellow.opacity(0.05))
                    .cornerRadius(8)
                    .padding(.horizontal)
                    
                } else {
                    VStack(spacing: 12) {
                        Spacer().frame(height: 40)
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 40))
                            .foregroundColor(.secondary)
                        Text(L10n.noBattery)
                            .font(.headline)
                        Text(L10n.noBatteryDesc)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                }
                
                Spacer()
            }
        }
    }
    
    private func batteryRow(_ label: String, _ value: String, icon: String) -> some View {
        HStack {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .frame(width: 16)
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
        }
        .padding(.vertical, 2)
    }
    
    private var batteryHealthColor: Color {
        if batteryMonitor.healthPercent >= 80 { return .green }
        if batteryMonitor.healthPercent >= 60 { return .orange }
        return .red
    }
    
    private var batteryConditionColor: Color {
        switch batteryMonitor.conditionKind {
        case .normal, .good: return .green
        case .warning: return .orange
        case .replace: return .red
        case .unknown, .desktop: return .secondary
        }
    }
    
    // MARK: - App Uninstaller
    private var uninstallerSection: some View {
        VStack(spacing: 0) {
            if uninstaller.isScanning {
                VStack(spacing: 12) {
                    Spacer().frame(height: 60)
                    ProgressView()
                    Text(L10n.scanningApps)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
            } else if uninstaller.apps.isEmpty {
                VStack(spacing: 12) {
                    Spacer().frame(height: 40)
                    Image(systemName: "app.badge.checkmark")
                        .font(.system(size: 36))
                        .foregroundColor(.blue)
                    Text(L10n.appManagement)
                        .font(.headline)
                    Text(L10n.detectLeftovers)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button(action: {
                        Task { await uninstaller.scanInstalledApps() }
                    }) {
                        HStack {
                            Image(systemName: "magnifyingglass")
                            Text(L10n.startScan)
                                .fontWeight(.medium)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .padding(.horizontal, 40)
                    Spacer()
                }
            } else {
                // App list with leftover info
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L10n.appsCount(uninstaller.apps.count))
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        let totalLeftover = uninstaller.apps.reduce(0.0) { $0 + $1.leftoverSizeMB }
                        if totalLeftover > 0 {
                            Text(L10n.leftoverTotal(formatSize(totalLeftover)))
                                .font(.system(size: 10))
                                .foregroundColor(.orange)
                        }
                        Button(action: {
                            Task { await uninstaller.scanInstalledApps() }
                        }) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
                
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(uninstaller.apps.filter { $0.leftoverSizeMB > 1 }.prefix(30)) { app in
                            AppUninstallRow(app: app, uninstaller: uninstaller, isProUser: license.currentTier.isPro)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
    
    private func formatSize(_ mb: Double) -> String {
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
        return String(format: "%.0f MB", mb)
    }
}

// MARK: - App Uninstall Row
struct AppUninstallRow: View {
    let app: InstalledApp
    let uninstaller: AppUninstaller
    let isProUser: Bool
    @State private var isExpanded = false
    @State private var resultMessage: String?
    @State private var pendingAction: PendingUninstallAction?
    /// チェックを入れた残留パス（既定は空＝すべて未選択。誤削除を防ぐため）
    @State private var selected: Set<String> = []

    /// 確認待ちの破壊的操作
    private enum PendingUninstallAction: Equatable {
        case leftoversOnly  // 残留削除
        case uninstall      // アンインストール
    }

    /// 残留削除で実際に消す対象（選択中のパス）
    private var selectedLeftoverPaths: [String] {
        app.leftovers.map(\.path).filter { selected.contains($0) }
    }

    // MARK: マスターチェック（アプリ名の左＝クリックで全選択/全解除）
    private var allSelected: Bool {
        !app.leftovers.isEmpty && selected.count == app.leftovers.count
    }
    private var someSelected: Bool { !selected.isEmpty }
    private var masterIcon: String {
        allSelected ? "checkmark.square.fill" : (someSelected ? "minus.square.fill" : "square")
    }
    private var masterColor: Color { someSelected ? .blue : .gray }

    /// マスターチェックのトグル：全選択済みなら全解除、そうでなければ全選択。
    private func toggleAllLeftovers() {
        if allSelected { selected.removeAll() }
        else { selected = Set(app.leftovers.map(\.path)) }
    }

    private func leftoverRiskColor(_ risk: LeftoverRisk) -> Color {
        risk == .medium ? .orange : .green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                // 展開トグル（シェブロン）
                Button(action: { withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() } }) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .frame(width: 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // マスターチェック：クリックでこのアプリの残留を全選択/全解除（既定は未選択）
                Button(action: toggleAllLeftovers) {
                    Image(systemName: masterIcon)
                        .font(.system(size: 14))
                        .foregroundColor(masterColor)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(app.leftovers.isEmpty)
                .help("このアプリの残留ファイルをすべて選択/解除")

                // 名前＋サイズ（タップで展開）
                Button(action: { withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() } }) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name)
                                .font(.caption)
                                .fontWeight(.medium)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                if app.leftoverSizeMB > 0 {
                                    Text(L10n.leftoverLabel(formatSize(app.leftoverSizeMB)))
                                        .font(.system(size: 9))
                                        .foregroundColor(.orange)
                                }
                                Text(L10n.totalLabel(formatSize(app.totalSizeMB)))
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    // 「残留ファイル」とは何かの説明
                    Text(L10n.leftoverExplanation)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !app.leftovers.isEmpty {
                        Text(L10n.leftoverHeader(count: app.leftovers.count, size: formatSize(app.leftoverSizeMB)))
                            .font(.system(size: 10, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(app.leftovers) { item in
                            let isOn = selected.contains(item.path)
                            Button(action: {
                                if isOn { selected.remove(item.path) } else { selected.insert(item.path) }
                            }) {
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: isOn ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 11))
                                        .foregroundColor(isOn ? .blue : .gray)
                                        .padding(.top, 1)
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 4) {
                                            Text(item.category)
                                                .font(.system(size: 10, weight: .medium))
                                            Text(L10n.leftoverRiskLabel(item.risk.localizedName))
                                                .font(.system(size: 8, weight: .bold))
                                                .foregroundColor(leftoverRiskColor(item.risk))
                                            Spacer()
                                            Text(item.sizeFormatted)
                                                .font(.system(size: 9))
                                                .foregroundColor(.secondary)
                                        }
                                        Text(item.reason)
                                            .font(.system(size: 9))
                                            .foregroundColor(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text(item.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                            .font(.system(size: 8))
                                            .foregroundColor(.secondary.opacity(0.7))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if isProUser {
                        if let pending = pendingAction {
                            confirmPanel(pending)
                        } else {
                            // 2つの選択肢を、効果とリスクつきで提示
                            VStack(alignment: .leading, spacing: 8) {
                                if app.leftoverSizeMB > 0 {
                                    actionChoice(
                                        title: selectedLeftoverPaths.isEmpty
                                            ? L10n.leftoverRemoveTitle
                                            : "\(L10n.leftoverRemoveTitle)（\(selectedLeftoverPaths.count)件）",
                                        tint: .orange,
                                        risk: L10n.riskLow,
                                        desc: selectedLeftoverPaths.isEmpty
                                            ? "上のチェックで消す残留を選ぶか、アプリ名の左の □ で全選択してください。"
                                            : L10n.leftoverRemoveDesc,
                                        disabled: selectedLeftoverPaths.isEmpty,
                                        action: { pendingAction = .leftoversOnly }
                                    )
                                }
                                actionChoice(
                                    title: L10n.uninstallTitle,
                                    tint: .red,
                                    risk: L10n.riskMedium,
                                    desc: L10n.uninstallDesc,
                                    action: { pendingAction = .uninstall }
                                )
                            }
                        }
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                            Text(L10n.proFeature)
                                .font(.system(size: 9))
                        }
                        .foregroundColor(.orange)
                    }

                    if let msg = resultMessage {
                        Text(msg)
                            .font(.system(size: 10))
                            .foregroundColor(.green)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.leading, 36)
                .padding(.trailing, 12)
                .padding(.bottom, 6)
            }
        }
        .background(isExpanded ? Color.gray.opacity(0.04) : Color.clear)
        .cornerRadius(6)
    }
    
    private func formatSize(_ mb: Double) -> String {
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
        return String(format: "%.0f MB", mb)
    }

    /// 選択肢（ボタン＋リスク＋効果説明）。disabled 時はボタンを無効化する。
    @ViewBuilder
    private func actionChoice(title: String, tint: Color, risk: String, desc: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Button(action: action) {
                    Text(title).font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(tint)
                .controlSize(.small)
                .disabled(disabled)
                Text(risk)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(tint)
            }
            Text(desc)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 実行前の確認パネル（破壊的操作は理解・納得のうえ実行できるように）
    @ViewBuilder
    private func confirmPanel(_ pending: PendingUninstallAction) -> some View {
        let isUninstall = (pending == .uninstall)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(isUninstall ? .red : .orange)
                Text(isUninstall ? L10n.uninstallConfirmTitle : L10n.removeLeftoversConfirmTitle)
                    .font(.system(size: 11, weight: .bold))
            }
            Text(isUninstall
                ? L10n.uninstallConfirmDesc(app: app.name)
                : L10n.removeLeftoversConfirmDesc(count: selectedLeftoverPaths.count))
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(L10n.trashRecoverable)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
            HStack(spacing: 8) {
                Button(L10n.cancel) { pendingAction = nil }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer()
                Button(isUninstall ? L10n.uninstallAction : L10n.removeLeftoversAction) {
                    executeAction(pending)
                }
                .font(.system(size: 10, weight: .semibold))
                .buttonStyle(.borderedProminent)
                .tint(isUninstall ? .red : .orange)
                .controlSize(.small)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((isUninstall ? Color.red : Color.orange).opacity(0.08))
        .cornerRadius(6)
    }

    private func executeAction(_ pending: PendingUninstallAction) {
        switch pending {
        case .leftoversOnly:
            let result = uninstaller.removeLeftovers(paths: selectedLeftoverPaths)
            resultMessage = L10n.leftoversMovedResult(count: result.removedCount, freed: formatSize(result.freedMB))
                + (result.errors.isEmpty ? "" : L10n.partialFailure(result.errors.count))
        case .uninstall:
            // チェックを外した残留は削除しない（leftoversOnly と同じ選択集合を渡す）
            let result = uninstaller.uninstallApp(app, leftoverPaths: selectedLeftoverPaths)
            resultMessage = result.errors.isEmpty
                ? L10n.appUninstalledResult(app: app.name, count: result.removedCount, freed: formatSize(result.freedMB))
                : L10n.uninstallPartialFailure(success: result.removedCount, errors: result.errors.count)
        }
        pendingAction = nil
    }
}

// MARK: - Settings Helper (macOS 13+ compatible)

/// Open the Settings window using our own window controller
private func openSettings(initialTab: Int? = nil) {
    SettingsWindowController.shared.showSettings(initialTab: initialTab)
}

// MARK: - ViewModel

@MainActor
final class PopoverViewModel: ObservableObject {
    @Published var suggestions: [OptimizationSuggestion] = []
    @Published var isOptimizing = false
    @Published var optimizingStatus: String = ""
    @Published private(set) var isAnalyzing = false
    @Published private(set) var browserStates: [TabBrowser: TabAnalysisState] = [:]
    @Published private(set) var completedRunID: UUID?
    /// 実行中の各ステップ（1件ずつチェックが付く実況表示に使う）
    @Published var steps: [OptStep] = []

    /// ワンクリック実行の1ステップ。UI で ✓ / 実行中… / 待機 を出し分ける。
    struct OptStep: Identifiable {
        let id = UUID()
        let label: String
        var done: Bool = false
    }

    /// 押す前に「これから何をするか」を要約したプレビュー。
    struct OptimizePreview {
        let count: Int
        let lines: [String]      // 実行内容を1件1行で（例: "使っていないアプリを終了：Adobe Creative Cloud"）
        let riskNote: String
        let deletesFiles: Bool
        let estimatedMB: Double
        var estimatedFormatted: String {
            estimatedMB >= 1024 ? String(format: "%.1f GB", estimatedMB / 1024)
                                : String(format: "%.0f MB", estimatedMB)
        }
    }

    /// 現在の選択状態から、実行内容の予告を組み立てる（選択が無ければ nil）。
    /// 「何をするか」を人が読める動作名で並べ、あわせて安全性の一言を添える。
    var optimizePreview: OptimizePreview? {
        let active = suggestions.filter(\.hasSelectedTargets)
        guard !active.isEmpty else { return nil }

        var lines: [String] = []
        var est = 0.0
        var hasQuit = false, hasTab = false
        for s in active {
            // 親の全量ではなく、現在チェックされている実行対象だけを合算する。
            // ディスク削除候補の使用量だけを、選択済みの子項目から合算する。
            if Self.contributesToEstimate(s) {
                est += s.detailItems.isEmpty
                    ? s.estimatedSavingMB
                    : s.detailItems.filter(\.isSelected).reduce(0.0) { $0 + $1.sizeMB }
            }
            lines.append(Self.previewLine(for: s))
            if s.type == .quitApp || s.type == .quitHeavyApp || s.type == .swapWarning || s.type == .restartApp { hasQuit = true }
            if s.type == .closeTab || s.type == .closeSafariTab { hasTab = true }
        }

        let clearsBrowserCache = active.contains { $0.type == .clearBrowserCache }
        let emptiesTrash = active.contains { $0.type == .emptyTrash }
        let deletesFiles = clearsBrowserCache || emptiesTrash
        var riskNotes: [String] = []
        if clearsBrowserCache { riskNotes.append(L10n.browserCacheDeletionNote) }
        if emptiesTrash { riskNotes.append(L10n.emptyTrashWarning) }
        if hasQuit { riskNotes.append(L10n.quitSaveWorkNote) }
        if hasTab { riskNotes.append(L10n.closedTabsNote) }

        let checkedCount = active.reduce(0) { $0 + ($1.detailItems.isEmpty ? 1 : $1.detailItems.filter(\.isSelected).count) }
        return OptimizePreview(
            count: checkedCount,
            lines: lines,
            riskNote: riskNotes.joined(separator: " "),
            deletesFiles: deletesFiles,
            estimatedMB: est
        )
    }

    /// 予告に出す、人が読める動作名（短い動詞句）。
    static func previewActionName(for s: OptimizationSuggestion) -> String {
        switch s.type {
        case .closeTab, .closeSafariTab: return "使っていないタブを閉じる"
        case .quitApp: return "使っていないアプリを終了"
        case .quitHeavyApp: return "選んだアプリを終了"
        case .restartApp: return "メモリが膨らんだアプリを再起動"
        case .swapWarning: return "選んだアプリを終了"
        case .disableLoginItem: return "ログイン項目を見直し"
        case .reviewChromeExtensions: return s.title
        case .clearBrowserCache: return "キャッシュを削除"
        case .emptyTrash: return L10n.suggestEmptyTrash
        case .flushFontCache: return "フォントキャッシュを再構築"
        }
    }

    /// 予告の1行：「動作：対象」（対象はチェックされた子項目の名前。多い時は2件＋ほかN件）
    static func previewLine(for s: OptimizationSuggestion) -> String {
        let action = previewActionName(for: s)
        if s.type == .flushFontCache || s.type == .emptyTrash { return action }
        let names = s.detailItems.filter(\.isSelected).map {
            $0.name.replacingOccurrences(of: " のメモリ使用量", with: "")
        }
        guard !names.isEmpty else { return action }
        let shown = names.prefix(2).joined(separator: "、")
        return names.count > 2 ? "\(action)：\(shown) ほか\(names.count - 2)件" : "\(action)：\(shown)"
    }

    /// 見込み量に含めるか。実際に空きとして残る操作だけを数える（盛らない）。
    static func contributesToEstimate(_ s: OptimizationSuggestion) -> Bool {
        switch s.type {
        case .clearBrowserCache, .emptyTrash: return true
        default: return false
        }
    }

    /// 各候補を「何をするか」の短い名詞句にする（実況の行ラベル）。
    static func stepLabel(for s: OptimizationSuggestion) -> String {
        switch s.type {
        case .closeTab: return "使っていないタブを閉じる"
        case .closeSafariTab: return "Safariの重いタブを閉じる"
        case .quitApp: return "\(s.title) を終了"
        case .quitHeavyApp: return "選んだアプリを終了"
        case .reviewChromeExtensions: return s.title
        case .clearBrowserCache: return "キャッシュを削除"
        case .flushFontCache: return "フォントキャッシュをクリア"
        case .emptyTrash: return L10n.suggestEmptyTrash
        default: return "\(s.title) を実行"
        }
    }

    private let advisor = SmartAdvisor()
    private let optimizer = MemoryOptimizer()
    private let chromeAnalyzer = ChromeTabAnalyzer()

    func loadSuggestions(systemMemory: SystemMemoryInfo, processes: [ProcessMemoryInfo]) async {
        guard !isAnalyzing, !isOptimizing else { return }
        isAnalyzing = true
        defer { isAnalyzing = false }

        let scans = Dictionary(uniqueKeysWithValues: TabBrowser.allCases.map {
            ($0, chromeAnalyzer.fetchTabs(in: $0))
        })
        let candidates = await advisor.analyze(systemMemory: systemMemory, processes: processes, browserTabs: scans)
        guard !Task.isCancelled else { return }
        browserStates = scans.mapValues(\.state)
        suggestions = candidates
    }

    func optimize(processes: [ProcessMemoryInfo]) async {
        guard !isOptimizing, !isAnalyzing else { return }
        let toExecute = suggestions.filter(\.hasSelectedTargets)
        guard !toExecute.isEmpty else { return }
        isOptimizing = true
        defer {
            optimizingStatus = ""
            isOptimizing = false
            steps = []
        }

        PatternLearner.shared.recordSnapshot(processes: ProcessMonitor.aggregateByApp(processes))
        steps = toExecute.map { OptStep(label: Self.stepLabel(for: $0)) }
        optimizingStatus = L10n.optimizing(count: toExecute.count)
        let record = await optimizer.executeOptimizations(toExecute) { [weak self] index, done in
            guard let self, done, index < self.steps.count else { return }
            withAnimation(.easeInOut(duration: 0.2)) { self.steps[index].done = true }
        }

        if let record, let run = record.memoryRun {
            for action in run.actions where action.type == .quitApp || action.type == .restartApp {
                for result in action.targets where result.status == .completed {
                    if let appName = result.target { PatternLearner.shared.recordOptimized(appName: appName) }
                }
            }
            completedRunID = record.id
        }
        let executedIDs = Set(toExecute.map(\.id))
        suggestions.removeAll { executedIDs.contains($0.id) }
    }
}
