#!/usr/bin/env bash
#
# package.sh — 打一个可发给朋友试用的 RuaKey 分发包(DMG)。
#
#   Release 构建 → Developer ID 签名 → DMG → Apple 公证 + staple。
#   版本号从 project.yml 的 MARKETING_VERSION 读；发布说明在创建 GitHub Release 时传入。
#
#   用法:  ./scripts/package.sh
#   产物:  build/dist/RuaKey-<版本>.dmg
#
# 依赖:create-dmg(brew install create-dmg)、python3 + Pillow(画背景箭头)。
# 注意:create-dmg 会用 Finder 摆图标位置,首次可能弹「控制 Finder」
#       的自动化授权,同意即可;需在已登录的图形会话里跑。
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

SCHEME="RuaKey"
PROJECT="RuaKey.xcodeproj"
: "${SIGN_IDENTITY:?Set Developer ID Application identity}"
: "${TEAM_ID:?Set Apple Developer team ID}"
: "${NOTARY_PROFILE:?Set notarytool keychain profile}"
SPARKLE_BIN="scripts/.sparkle-bin"

command -v create-dmg >/dev/null || { echo "✗ 缺 create-dmg:brew install create-dmg"; exit 1; }
[ -x "$SPARKLE_BIN/generate_appcast" ] || { echo "✗ 缺少 Sparkle generate_appcast"; exit 1; }
security find-identity -p codesigning -v | grep -F "\"$SIGN_IDENTITY\"" >/dev/null \
  || { echo "✗ 钥匙串里没有可用签名身份:$SIGN_IDENTITY"; exit 1; }

# 1) 版本号(project.yml 为源真)
VERSION="$(grep -E '^\s*MARKETING_VERSION:' project.yml | head -1 | sed -E 's/.*"([^"]+)".*/\1/')"
[ -n "$VERSION" ] || { echo "✗ 无法从 project.yml 读出 MARKETING_VERSION"; exit 1; }
echo "▸ 打包 RuaKey $VERSION (dmg)"

# 2) xcodeproj 与 project.yml 同步
if command -v xcodegen >/dev/null 2>&1; then
  echo "▸ xcodegen generate"; xcodegen generate >/dev/null
fi

# 3) Release 构建
DD="build/release-dd"
echo "▸ xcodebuild Release(Apple silicon)…"
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  -derivedDataPath "$DD" build >/dev/null
APP="$DD/Build/Products/Release/$SCHEME.app"
[ -d "$APP" ] || { echo "✗ 构建产物缺失:$APP"; exit 1; }
[ "$(lipo -archs "$APP/Contents/MacOS/$SCHEME")" = arm64 ] \
  || { echo "✗ 发布包必须只包含 arm64 App 可执行文件"; exit 1; }

# 4) 中间产物都放进 dist/.work(收尾删掉),dist/ 下只留最终 .dmg。
#    DMG 源目录只放 App;Applications 链接由 create-dmg 的 --app-drop-link 生成。
#    不放 README —— 拖到 Applications 直接覆盖即可,无须说明。
DIST="build/dist"
WORK="$DIST/.work"
SRC="$WORK/dmg-src"
mkdir -p "$SRC"
cp -R "$APP" "$SRC/$SCHEME.app"

# 5) 清扩展属性 + 对 App/Sparkle 嵌套组件统一做 Developer ID 签名。
#    preserve entitlements:保留主 App 与 Sparkle XPC 各自已有的权限声明。
xattr -cr "$SRC/$SCHEME.app"
codesign --force --deep --timestamp --options runtime --sign "$SIGN_IDENTITY" \
  --preserve-metadata=entitlements "$SRC/$SCHEME.app"
GOT="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$SRC/$SCHEME.app/Contents/Info.plist")"
[ "$GOT" = "$VERSION" ] || { echo "✗ 包内版本 $GOT ≠ $VERSION"; exit 1; }
codesign --verify --deep --strict --verbose=2 "$SRC/$SCHEME.app"
codesign -dvvv "$SRC/$SCHEME.app" 2>&1 | grep -F "TeamIdentifier=$TEAM_ID" >/dev/null \
  || { echo "✗ App Team ID 不是 $TEAM_ID"; exit 1; }
echo "▸ Developer ID 签名校验通过"

# 6) 生成「拖入 Applications」背景(640x400 + @2x)
BG="$WORK/dmg-bg.png"
python3 scripts/dmg-background.py "$BG" "$VERSION" >/dev/null

# 7) 历史版本不保留:建新包前清掉旧 dmg/appcast + create-dmg 残留。
#    appcast 必须等新 DMG staple 后重签,不能让 timeout 路径留下旧版文件供误发布。
rm -f "$DIST"/RuaKey-*.dmg "$DIST"/rw.*.dmg
rm -f "$DIST"/appcast.xml "$DIST"/notary-log-*.json
rm -rf "$DIST"/.tmp_*
DMG="$DIST/RuaKey-$VERSION.dmg"

# create-dmg —— 图标摆位和背景箭头对齐(App 左、Applications 右)。
# 偶尔会因无法给 dmg 签名而返回非零;靠产物是否存在判定成败。
create-dmg \
  --volname "RuaKey $VERSION" \
  --background "$BG" \
  --window-pos 200 120 \
  --window-size 640 400 \
  --icon-size 110 \
  --text-size 13 \
  --icon "$SCHEME.app" 150 215 \
  --app-drop-link 490 215 \
  --hide-extension "$SCHEME.app" \
  --no-internet-enable \
  "$DMG" "$SRC" || true

# 8) 收尾:删中间产物 + create-dmg 临时残留,dist 下只剩最终 dmg。
rm -rf "$WORK" "$DIST"/.tmp_* "$DIST"/rw.*.dmg

[ -f "$DMG" ] || { echo "✗ DMG 未生成(create-dmg 失败,可能是 Finder 自动化未授权)"; exit 1; }

# 9) 签名 DMG → Apple 公证 → 附加 ticket。appcast 必须在 staple 后生成,
#    否则 DMG 内容变化会让 Sparkle 的 EdDSA 签名失效。
echo "▸ 签名 DMG…"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
codesign --verify --strict --verbose=2 "$DMG"

echo "▸ 提交 Apple 公证…"
SUBMISSION_JSON=""
UPLOAD_OK=0
for ATTEMPT in 1 2 3; do
  if SUBMISSION_JSON="$(xcrun notarytool submit "$DMG" \
      --keychain-profile "$NOTARY_PROFILE" --output-format json)"; then
    UPLOAD_OK=1
    break
  fi
  [ "$ATTEMPT" -eq 3 ] || echo "⚠ 公证上传失败($ATTEMPT/3),重试…"
done
[ "$UPLOAD_OK" -eq 1 ] || { echo "✗ 公证上传连续失败 3 次"; exit 1; }
SUBMISSION_ID="$(printf '%s' "$SUBMISSION_JSON" | plutil -extract id raw -o - -)"
[ -n "$SUBMISSION_ID" ] || { echo "✗ 公证响应缺 submission ID"; exit 1; }
echo "  submission:$SUBMISSION_ID"

# 上传与处理分开:上传成功后绝不因 wait timeout 重复提交同一 DMG。
# 30 分钟仍 In Progress 就保留 submission ID,改天直接查同一任务。
xcrun notarytool wait "$SUBMISSION_ID" --keychain-profile "$NOTARY_PROFILE" \
  --timeout 30m || true
NOTARY_INFO="$(xcrun notarytool info "$SUBMISSION_ID" \
  --keychain-profile "$NOTARY_PROFILE" --output-format json)"
NOTARY_STATUS="$(printf '%s' "$NOTARY_INFO" | plutil -extract status raw -o - -)"
case "$NOTARY_STATUS" in
  Accepted) ;;
  "In Progress")
    echo "⚠ 公证 30 分钟后仍在处理;不要重新提交。明天查询:$SUBMISSION_ID"
    echo "  xcrun notarytool info $SUBMISSION_ID --keychain-profile $NOTARY_PROFILE"
    # ponytail:submission ID 也保留在 notary history;timeout 常态化后再加 --resume 分支。
    exit 2
    ;;
  *)
    echo "✗ 公证状态:$NOTARY_STATUS"
    xcrun notarytool log "$SUBMISSION_ID" --keychain-profile "$NOTARY_PROFILE" \
      "$DIST/notary-log-$SUBMISSION_ID.json" || true
    exit 1
    ;;
esac
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl -a -vv -t open --context context:primary-signature "$DMG"

echo "✓ 完成:$ROOT/$DMG"
du -h "$DMG" | awk '{print "  大小:", $1}'

# 10) Sparkle 自动更新:EdDSA 签名 DMG + 生成 appcast.xml(跟 DMG 一起上传到 release)。
#    私钥在登录钥匙串(generate_keys 已建),generate_appcast 会自动取用并签名。
#    --download-url-prefix 指向「该 tag 的 release 资产」——enclosure 必须指向具体 tag,
#    不能用 latest/download(新版发布后 latest 会换、老 DMG 链接失效)。SUFeedURL 那头用
#    latest/download/appcast.xml 取最新 appcast 即可。
echo "▸ 生成 appcast.xml(EdDSA 签名)…"
"$SPARKLE_BIN/generate_appcast" \
  --download-url-prefix "https://github.com/ryekee/RuaKey/releases/download/v$VERSION/" \
  "$DIST" >/dev/null
HARDWARE_REQUIREMENT="$(xmllint --xpath \
  'string(/rss/channel/item/*[local-name()="hardwareRequirements" and namespace-uri()="http://www.andymatuschak.org/xml-namespaces/sparkle"])' \
  "$DIST/appcast.xml")"
[ "$HARDWARE_REQUIREMENT" = arm64 ] \
  || { echo "✗ appcast 缺少 Apple silicon 硬件要求"; exit 1; }
echo "✓ appcast:$ROOT/$DIST/appcast.xml"

echo
echo "▸ 发布到 GitHub(public 发布仓):"
echo "    gh release create v$VERSION --repo ryekee/RuaKey \\"
echo "      --title \"RuaKey $VERSION\" --notes \"…release note…\" \\"
echo "      \"$DMG\" \"$DIST/appcast.xml\""
