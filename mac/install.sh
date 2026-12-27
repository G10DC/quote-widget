#!/usr/bin/env bash
# Compila, prova e installa il widget (avvio automatico al login). «install.sh --remove» lo toglie.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
ID=it.gdc410.quote-widget
APP="/Applications/QuoteWidget.app"
AGENT="$HOME/Library/LaunchAgents/$ID.plist"
DOMAIN="gui/$(id -u)"

stop() {
  launchctl bootout "$DOMAIN/$ID" 2>/dev/null || true
  pkill -x QuoteWidget 2>/dev/null || true
  for _ in {1..20}; do launchctl print "$DOMAIN/$ID" >/dev/null 2>&1 || break; sleep 0.2; done
}

if [[ "${1:-}" == --remove ]]; then
  stop
  rm -rf "$APP" "$AGENT" "$HOME/Library/Caches/$ID"
  defaults delete "$ID" 2>/dev/null || true
  echo "Widget rimosso"
  exit 0
fi

BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT
swiftc -O -framework Cocoa "$ROOT/main.swift" -o "$BUILD/QuoteWidget"
"$BUILD/QuoteWidget" --self-test "$ROOT/../test/fixtures"

stop
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$HOME/Library/LaunchAgents"
install -m 755 "$BUILD/QuoteWidget" "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>QuoteWidget</string>
  <key>CFBundleIdentifier</key><string>$ID</string>
  <key>CFBundleName</key><string>Quote AI</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
# KeepAlive solo dopo un arresto anomalo: «Esci» dal menu lo chiude davvero, fino al prossimo login
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$ID</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/QuoteWidget</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
</dict></plist>
PLIST
launchctl bootstrap "$DOMAIN" "$AGENT"
echo "Installato e avviato: $APP"
