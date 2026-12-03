#!/bin/bash
set -euo pipefail
command -v rg >/dev/null || { echo 'rg が必要です' >&2; exit 1; }

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE_DIR="$PROJECT_DIR/AIMacOptimizer/Sources"
VERIFY_TMP="$(mktemp -d /tmp/aimac-phase0-safety.XXXXXX)"
trap 'rm -rf "$VERIFY_TMP"' EXIT

SOURCES=()
while IFS= read -r source; do SOURCES+=("$source"); done < <(
    find "$SOURCE_DIR" -name '*.swift' ! -name 'App.swift' | sort
)
swiftc -parse-as-library "${SOURCES[@]}" "$PROJECT_DIR/scripts/Phase0SafetyVerifier.swift" -o "$VERIFY_TMP/Phase0SafetyVerifier"
"$VERIFY_TMP/Phase0SafetyVerifier"

UPDATE="$SOURCE_DIR/Services/UpdateService.swift"
if rg -n 'URLSession[^ ]*\.download|\.download\(|\b(Process|FileManager)\b|NSApp\.terminate|hdiutil|ditto|-noverify|[Mm]anifest\.url' "$UPDATE"; then
    echo 'FAIL: the updater contains an install or download path' >&2
    exit 1
fi
rg -q -F 'https://github.com/ken-kurosu/AIMacOptimizer/releases/latest"' "$UPDATE"
rg -q -F 'NSWorkspace.shared.open(releasesPageURL)' "$UPDATE"
echo 'PASS: updater opens the fixed official release page and has no install path'

if rg -n '/tmp|clearTempFiles|\.flushDNS|\.purgeRAM' "$SOURCE_DIR/Services/SmartAdvisor.swift" ||
    rg -n '"/tmp"|clearTempFiles' "$SOURCE_DIR/Services/MemoryOptimizer.swift"; then
    echo 'FAIL: memory optimization includes retired operations' >&2
    exit 1
fi
echo 'PASS: /tmp, DNS flush and RAM purge are absent from memory suggestions'

POPOVER="$SOURCE_DIR/Views/PopoverView.swift"
[[ "$(rg -c -F 'if showAffiliateRecommendations && !affiliateRecs.isEmpty' "$POPOVER")" == 2 ]]
rg -q -F 'showAffiliateRecommendations || $0.type != .openAffiliateURL' "$SOURCE_DIR/Views/AIChatView.swift"
rg -q -F 'guard isEventEnabled(name) else { return }' "$SOURCE_DIR/Services/AnalyticsService.swift"
echo 'PASS: affiliate views and analytics dispatch are wired to their opt-out'
