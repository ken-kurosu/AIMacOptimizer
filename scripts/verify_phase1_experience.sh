#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE_DIR="$PROJECT_DIR/AIMacOptimizer/Sources"
VERIFY_TMP="$(mktemp -d /tmp/aimac-phase1-experience.XXXXXX)"
trap 'rm -rf "$VERIFY_TMP"' EXIT

SOURCES=()
while IFS= read -r source; do SOURCES+=("$source"); done < <(
    find "$SOURCE_DIR" -name '*.swift' ! -name 'App.swift' | sort
)
swiftc -parse-as-library "${SOURCES[@]}" "$PROJECT_DIR/scripts/Phase1ExperienceVerifier.swift" -o "$VERIFY_TMP/Phase1ExperienceVerifier"
"$VERIFY_TMP/Phase1ExperienceVerifier" "$VERIFY_TMP"
