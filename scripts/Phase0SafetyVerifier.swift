import Foundation

@main
struct Phase0SafetyVerifier {
    @MainActor
    static func main() async {
        await checkOptimizationDefaults()
        checkPreview()
        checkLegacyDiagnosis()
        checkAffiliateOptOut()
    }

    @MainActor
    private static func checkOptimizationDefaults() async {
        let memory = SystemMemoryInfo(totalMB: 8192, usedMB: 7500, freeMB: 692, compressedMB: 500, swapUsedMB: 4096)
        let advisor = SmartAdvisor()
        let suggestions = await advisor.analyze(systemMemory: memory, processes: [], includeBrowserTabs: false)
        let viewModel = PopoverViewModel()
        viewModel.suggestions = suggestions
        precondition(viewModel.optimizePreview == nil, "maintenance must have no default selection")
        precondition(suggestions.contains { $0.type == .flushFontCache }, "manual font troubleshooting is still available")
        print("PASS: memory maintenance has no default selection")
    }

    @MainActor
    private static func checkPreview() {
        let model = PopoverViewModel()
        for language in AppLanguage.allCases {
            L10n.current = language
            model.suggestions = [suggestion(.quitApp), suggestion(.closeTab), suggestion(.clearBrowserCache), suggestion(.emptyTrash)]
            guard let mixed = model.optimizePreview else { preconditionFailure("missing mixed preview") }
            precondition(mixed.deletesFiles && mixed.count == 4)
            precondition(mixed.riskNote.contains(L10n.browserCacheDeletionNote))
            precondition(mixed.riskNote.contains(L10n.emptyTrashWarning))
            precondition(mixed.riskNote.contains(L10n.quitSaveWorkNote))
            precondition(mixed.riskNote.contains(L10n.closedTabsNote))

            model.suggestions = [suggestion(.quitApp), suggestion(.clearBrowserCache, selected: false)]
            guard let quitOnly = model.optimizePreview else { preconditionFailure("missing quit preview") }
            precondition(!quitOnly.deletesFiles && quitOnly.count == 1)
            precondition(quitOnly.riskNote == L10n.quitSaveWorkNote)
        }
        print("PASS: mixed deletion and quit/tab warnings in Japanese, English and Chinese")
    }

    private static func suggestion(_ type: SuggestionType, selected: Bool = true) -> OptimizationSuggestion {
        OptimizationSuggestion(
            type: type,
            title: type.rawValue,
            description: "",
            estimatedSavingMB: 100,
            detailItems: [.init(name: "Fixture", detail: "", sizeMB: 100, isSelected: selected)],
            action: { _ in preconditionFailure("the preview must not run the action") }
        )
    }

    private static func checkLegacyDiagnosis() {
        let json = Data(#""purge_ram""#.utf8)
        guard let action = try? JSONDecoder().decode(DiagnosisFixAction.self, from: json) else {
            preconditionFailure("legacy purge action must still decode")
        }
        let finding = DiagnosisFinding(
            category: .memory, severity: .warning, title: "Legacy finding",
            detail: "", suggestion: "", isAutoFixable: true, fixAction: action
        )
        precondition(!finding.canExecuteFix)
        print("PASS: legacy RAM purge decodes and is excluded from diagnosis repair")
    }

    @MainActor
    private static func checkAffiliateOptOut() {
        let defaults = UserDefaults.standard
        let originalArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain) }
        let key = AffiliateManager.recommendationsEnabledKey
        let manager = AffiliateManager.shared
        let analytics = AnalyticsService.shared

        // Use an in-process domain without writing preferences or sending analytics.
        defaults.setVolatileDomain([key: true, "analyticsEnabled": true], forName: UserDefaults.argumentDomain)
        let recommendations = manager.getRecommendations(memoryUsagePercent: 90, storageFreeGB: 10, storageTotalGB: 100)
        precondition(recommendations.count == 2)
        precondition(analytics.isEventEnabled("storage_affiliate_impression"))
        guard let recommendation = recommendations.last else { preconditionFailure("missing recommendation") }
        let counter = "affiliate_clicks_\(recommendation.category.rawValue)"
        let clicksBefore = defaults.integer(forKey: counter)

        defaults.setVolatileDomain([key: false, "analyticsEnabled": true], forName: UserDefaults.argumentDomain)
        precondition(manager.getRecommendations(memoryUsagePercent: 90, storageFreeGB: 10, storageTotalGB: 100).isEmpty)
        manager.trackClick(recommendation: recommendation)
        precondition(defaults.integer(forKey: counter) == clicksBefore)
        for event in ["storage_affiliate_impression", "storage_affiliate_click", "affiliate_click"] {
            precondition(!analytics.isEventEnabled(event), "affiliate event enabled: \(event)")
        }
        precondition(analytics.isEventEnabled("app_open"))
        print("PASS: affiliate OFF suppresses recommendations, local clicks and analytics")
    }
}
