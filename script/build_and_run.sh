#!/bin/bash
# Build a separate, in-memory preview. Leave any installed release running.
set -euo pipefail
cd "$(dirname "$0")/.."
action=build
case "${1:-run}" in
    run|--build) ;;
    --test) action=test ;;
    *) echo 'Usage: script/build_and_run.sh [--build|--test]' >&2; exit 2 ;;
esac
xcodegen generate
dd="$PWD/build/community"
args=(-project RuaKey.xcodeproj -scheme RuaKey -configuration Debug
      -destination "platform=macOS,arch=arm64" -derivedDataPath "$dd" -skipPackageUpdates)
if [[ -n "${RUAKEY_PACKAGES_DIR:-}" ]]; then
    args+=(-clonedSourcePackagesDirPath "$RUAKEY_PACKAGES_DIR")
fi
xcodebuild "${args[@]}" "$action"
if [[ "${1:-run}" == run ]]; then
    app="$dd/Build/Products/Debug/RuaKey.app"
    [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == com.ryekee.RuaKey.Debug ]]
    open "$app" --args --brief-preview
fi
