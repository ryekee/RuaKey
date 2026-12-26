#!/usr/bin/env bash
# Run from the repository root with a signed RuaKey.app and a new output path.
set -euo pipefail
APP="${1:?signed RuaKey.app}"
DMG="${2:?output.dmg}"
: "${SIGN_IDENTITY:?Set Developer ID Application identity}"
: "${TEAM_ID:?Set Apple Developer team ID}"
[[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || exit 1
[ ! -e "$DMG" ] || { echo "Output already exists: $DMG"; exit 1; }
codesign --verify --deep --strict -R '=anchor apple generic and identifier "com.ryekee.RuaKey" and certificate leaf[subject.OU] = "'"$TEAM_ID"'"' "$APP"
WORK="$(mktemp -d "${DMG%.dmg}.work.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
SRC="$WORK/src"
INSTALLER="$SRC/Install RuaKey.app"
CONTENTS="$INSTALLER/Contents"
mkdir -p "$CONTENTS"/{MacOS,Helpers,Resources}
ditto "$APP" "$CONTENTS/Helpers/RuaKey.app"
cp "$APP/Contents/Resources/AppIcon.icns" "$CONTENTS/Resources/"
# Sparkle reads archive metadata from the top-level bundle. Its updater
# recursively finds the signed RuaKey.app by name or bundle identifier.
python3 - "$APP/Contents/Info.plist" "$CONTENTS/Info.plist" <<'PY'
import os, plistlib, sys
with open(sys.argv[1], "rb") as f:
    source = plistlib.load(f)
info = {key: source[key] for key in ("CFBundleVersion", "CFBundleShortVersionString",
        "LSMinimumSystemVersion", "SUPublicEDKey", "SUFeedURL")}
info.update(CFBundleIdentifier="com.ryekee.RuaKey.Installer", CFBundleName="Install RuaKey",
            CFBundleExecutable="InstallRuaKey", CFBundlePackageType="APPL", CFBundleIconFile="AppIcon.icns",
            SigningTeam=os.environ["TEAM_ID"], LSUIElement=True, LSMultipleInstancesProhibited=True)
with open(sys.argv[2], "wb") as f:
    plistlib.dump(info, f)
PY
VERSION="$(plutil -extract CFBundleShortVersionString raw "$CONTENTS/Info.plist")"
swiftc -O -target arm64-apple-macos15.0 scripts/installer/{Install,main}.swift -o "$CONTENTS/MacOS/InstallRuaKey"
codesign --timestamp --options runtime --sign "$SIGN_IDENTITY" "$INSTALLER"
codesign --verify --deep --strict "$INSTALLER"
python3 scripts/dmg-background.py "$WORK/bg.png"
tiffutil -cathidpicheck "$WORK/bg.png" "$WORK/bg@2x.png" -out "$WORK/bg.tiff"
create-dmg --volname "RuaKey $VERSION" --background "$WORK/bg.tiff" \
  --window-pos 200 120 --window-size 600 380 --icon-size 104 --text-size 13 \
  --icon "Install RuaKey.app" 300 145 --hide-extension "Install RuaKey.app" \
  --no-internet-enable "$DMG" "$SRC"
codesign --timestamp --sign "$SIGN_IDENTITY" "$DMG"
codesign --verify --strict "$DMG"
