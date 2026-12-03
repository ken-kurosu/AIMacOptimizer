#!/bin/bash
# AI Mac Optimizer — SwiftPM 用 リリースビルド（署名・公証・DMG化）
# 前提:
#   - Developer ID Application 証明書がキーチェーンにある
#   - notarytool プロファイル（既定名 "AIMacOptimizer"）が設定済み
#       xcrun notarytool store-credentials "AIMacOptimizer" --apple-id <id> --team-id <team> --password <app専用pw>
# 使い方: ./scripts/build_dmg.sh ["リリースノート"]
set -euo pipefail

if [ "$#" -gt 1 ]; then
    echo '使い方: ./scripts/build_dmg.sh ["リリースノート"]' >&2
    exit 2
fi

APP_NAME="AI Mac Optimizer"
BUNDLE_ID="com.aimacoptimizer.app"
TEAM_ID="AUJDN6C7VB"
SIGN_ID="Developer ID Application: KEN KUROSU (${TEAM_ID})"
NOTARY_PROFILE="AIMacOptimizer"

PROJ="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$PROJ/AIMacOptimizer"
# バージョン/ビルド番号は Info.plist を唯一の真実として読む（更新通知の比較基準）
VERSION="$(plutil -extract CFBundleShortVersionString raw "$SRC/Info.plist")"
BUILD="$(plutil -extract CFBundleVersion raw "$SRC/Info.plist")"
RELEASE_NOTES="${1:-バージョン ${VERSION}（ビルド ${BUILD}）の詳細は公式リリースページをご覧ください。}"
ENTITLEMENTS="$SRC/AIMacOptimizer.entitlements"
OUT="$PROJ/build/release"
APP="$OUT/${APP_NAME}.app"
STAGING="$OUT/dmg_staging"
DMG="$OUT/AIMacOptimizer-v${VERSION}.dmg"

echo "▶ 1/8 ビルド (swift build -c release)"
swift build -c release --package-path "$PROJ" >/dev/null
EXE="$PROJ/.build/release/AIMacOptimizer"
[ -f "$EXE" ] || { echo "❌ 実行ファイルが見つかりません: $EXE"; exit 1; }

echo "▶ 2/8 .app バンドル組み立て"
rm -rf "$APP" "$STAGING"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$EXE" "$APP/Contents/MacOS/AIMacOptimizer"
sed -e "s/\$(EXECUTABLE_NAME)/AIMacOptimizer/g" \
    -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/${BUNDLE_ID}/g" \
    -e "s/\$(PRODUCT_NAME)/${APP_NAME}/g" \
    "$SRC/Info.plist" > "$APP/Contents/Info.plist"
# アイコン (あれば)
[ -f "$SRC/Resources/AppIcon.icns" ] && cp "$SRC/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "▶ 3/8 署名 (Developer ID + hardened runtime)"
codesign --force --options runtime --timestamp \
    --sign "$SIGN_ID" \
    --entitlements "$ENTITLEMENTS" \
    "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

notarize() {
    local result status
    result="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
    printf '%s\n' "$result"
    status="$(printf '%s' "$result" | plutil -extract status raw -)"
    if [ "$status" != "Accepted" ]; then
        echo "公証に失敗しました: $1 ($status)" >&2
        return 1
    fi
}

echo "▶ 4/8 .app の公証・ステープル・検証"
NOTARY_TMP="$(mktemp -d "$OUT/notary.XXXXXX")"
trap 'rm -rf "$NOTARY_TMP"' EXIT
# notarytool は ZIP を受け付ける。チケットは .app に貼り付けてから DMG へ収録する。
ditto -c -k --keepParent "$APP" "$NOTARY_TMP/app.zip"
notarize "$NOTARY_TMP/app.zip"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

echo "▶ 5/8 DMG 作成・署名"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"

echo "▶ 6/8 DMG の公証・ステープル"
notarize "$DMG"
xcrun stapler staple "$DMG"

echo "▶ 7/8 DMG の検証"
xcrun stapler validate "$DMG"
spctl -a -t open --context context:primary-signature -vv "$DMG" || true

echo "▶ 8/8 更新確認マニフェスト (latest.json) 生成"
# LP と既存配布版が参照する固定名を維持する。
LATEST_DMG="$OUT/AIMacOptimizer-latest.dmg"
UPDATE_DMG="$OUT/AIMacOptimizer-update.dmg"
cp "$DMG" "$LATEST_DMG"
cp "$DMG" "$UPDATE_DMG"

MANIFEST="$NOTARY_TMP/latest.plist"
plutil -create xml1 "$MANIFEST"
plutil -insert build -integer "$BUILD" "$MANIFEST"
plutil -insert version -string "$VERSION" "$MANIFEST"
plutil -insert url -string "https://github.com/ken-kurosu/AIMacOptimizer/releases/latest/download/AIMacOptimizer-update.dmg" "$MANIFEST"
plutil -insert notes -string "$RELEASE_NOTES" "$MANIFEST"
plutil -convert json -o "$OUT/latest.json" "$MANIFEST"
echo "   $OUT/latest.json (build ${BUILD}, v${VERSION})"

echo ""
echo "✅ 完成: $DMG"
echo "   リリース時に次の3つをアップロード:"
printf '     gh release upload <tag> "%s" "%s" "%s"\n' "$LATEST_DMG" "$UPDATE_DMG" "$OUT/latest.json"
