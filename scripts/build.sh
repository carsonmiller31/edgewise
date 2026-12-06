#!/bin/zsh
# Builds Edgewise.app, signs it, and (with --install) replaces /Applications/Edgewise.app.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
IDENTITY="${EDGEWISE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')}"
APP="build/Edgewise.app"

[[ -f Resources/AppIcon.icns ]] || swift scripts/make-icon.swift Resources/AppIcon.icns

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Edgewise"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Edgewise"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

if [[ -n "$IDENTITY" ]]; then
  codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP"
else
  echo "No Apple Development identity found; signing ad-hoc." >&2
  codesign --force --sign - "$APP"
fi
codesign --verify --strict "$APP"
echo "Built $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
  osascript -e 'tell application id "dev.waveflow.Edgewise" to quit' 2>/dev/null || true
  sleep 1
  rm -rf /Applications/Edgewise.app
  cp -R "$APP" /Applications/Edgewise.app
  open /Applications/Edgewise.app
  echo "Installed /Applications/Edgewise.app"
fi
