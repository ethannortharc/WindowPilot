#!/bin/bash
# Assemble and sign a WindowPilot.app from the release build in .build/release.
# Used by release.sh and preview.sh, so what you try is put together exactly
# like what ships.
#
# Usage:   scripts/assemble.sh <path/to/App.app> <version>
# Env:     FEED_URL   SUFeedURL (default: GitHub raw appcast)
#          IDENTITY   codesigning identity
set -euo pipefail
cd "$(dirname "$0")/.."

APP="${1:?usage: scripts/assemble.sh <app> <version>}"
VERSION="${2:?usage: scripts/assemble.sh <app> <version>}"
FEED_URL="${FEED_URL:-https://raw.githubusercontent.com/ethannortharc/WindowPilot/main/appcast.xml}"
IDENTITY="${IDENTITY:-Developer ID Application: HONGBO ZHOU (SBU743JJ9S)}"
PUBKEY="$(cat scripts/sparkle_public_key.txt)"

# --- Bundle contents
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
[ -f "$APP/Contents/Resources/AppIcon.icns" ] || cp Sources/App/AppIcon.icns "$APP/Contents/Resources/"
cp .build/release/WindowPilot "$APP/Contents/MacOS/WindowPilot"
cp .build/release/windowpilot-cli "$APP/Contents/MacOS/windowpilot-cli"
FRAMEWORK_SRC=$(find .build/artifacts -type d -name "Sparkle.framework" | head -1)
[ -n "$FRAMEWORK_SRC" ] || { echo "Sparkle.framework not found in .build/artifacts" >&2; exit 1; }
rm -rf "$APP/Contents/Frameworks"
mkdir -p "$APP/Contents/Frameworks"
cp -R "$FRAMEWORK_SRC" "$APP/Contents/Frameworks/"

# --- Info.plist (regenerated every time — single source of truth)
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key><string>WindowPilot</string>
    <key>CFBundleExecutable</key><string>WindowPilot</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>com.windowpilot.app</string>
    <key>CFBundleName</key><string>WindowPilot</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>© 2026 Ethan H.B. Zhou</string>
    <key>NSAppTransportSecurity</key><dict>
        <key>NSAllowsLocalNetworking</key><true/>
        <key>NSExceptionDomains</key><dict>
            <key>100.64.0.0/10</key><dict><key>NSExceptionAllowsInsecureHTTPLoads</key><true/></dict>
        </dict>
    </dict>
    <key>NSLocalNetworkUsageDescription</key><string>WindowPilot reaches the AI server you entered in Settings, if it is on your own network.</string>
    <key>NSAppleEventsUsageDescription</key><string>WindowPilot lists your open Google Chrome tabs and switches to the one you pick.</string>
    <key>SUFeedURL</key><string>${FEED_URL}</string>
    <key>SUPublicEDKey</key><string>${PUBKEY}</string>
    <key>SUEnableAutomaticChecks</key><true/>
</dict>
</plist>
PLIST

# --- Codesign, inner-first (Sparkle helpers must be signed or notarization fails).
# The hardened runtime refuses to send Apple Events (Chrome tabs) without the
# entitlement; the CLI sends them too.
ENTITLEMENTS="scripts/WindowPilot.entitlements"
SPARKLE_FW="$APP/Contents/Frameworks/Sparkle.framework"
sign() { codesign --force --options runtime --sign "$IDENTITY" "$@"; }
sign "$SPARKLE_FW/Versions/B/XPCServices/Downloader.xpc"
sign "$SPARKLE_FW/Versions/B/XPCServices/Installer.xpc"
sign "$SPARKLE_FW/Versions/B/Autoupdate"
sign "$SPARKLE_FW/Versions/B/Updater.app"
sign "$SPARKLE_FW"
sign --entitlements "$ENTITLEMENTS" "$APP/Contents/MacOS/windowpilot-cli"
sign --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --strict "$APP"
