#!/usr/bin/env bash
# Build dashy and wrap it in an .app bundle (needed for notifications, Dock badge, menu bar).
set -euo pipefail

cd "$(dirname "$0")/.."
config="${1:-debug}"
version="${VERSION:-0.1.0}"
# `make debug-app` bundles a separate "Dashy Debug" app (own bundle id, own data) that can run next to the primary.
name="${APP_NAME:-Dashy}"
bundle_id="${BUNDLE_ID:-dev.meain.dashy}"
# dashy:// links go to the release app; Dashy Debug claims dashy-debug:// so it never steals them.
url_scheme="${URL_SCHEME:-dashy}"

# The default swiftbuild backend fails with only CommandLineTools installed; use native.
build=(swift build --build-system native -c "$config")
"${build[@]}" --product dashy
"${build[@]}" --product dashy-cli
bin="$("${build[@]}" --show-bin-path)/dashy"

app="build/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/dashy"
cp "$(dirname "$bin")/dashy-cli" "$app/Contents/MacOS/dashy-cli"
cp scripts/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
# pele renders ```mermaid blocks (see MermaidView.swift).
cp Vendor/pele/pele.global.js "$app/Contents/Resources/pele.js"
# The plugin every agent loads (the `dashy` skill); DashyMCP.pluginPath passes it to each session.
cp -R Plugin "$app/Contents/Resources/dashy-plugin"
# The iroh sidecar (phone remote away from the local network). Skipped with a warning when cargo is missing.
if command -v cargo >/dev/null 2>&1; then
  profile_flag=(); [ "$config" = release ] && profile_flag=(--release)
  (cd iroh && cargo build ${profile_flag[@]+"${profile_flag[@]}"} >&2) && cp "iroh/target/$config/dashy-iroh" "$app/Contents/MacOS/dashy-iroh" || echo "warning: dashy-iroh not built; the remote works on the local network only" >&2
else
  echo "warning: cargo not found; the remote works on the local network only" >&2
fi


cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>${bundle_id}</string>
  <key>CFBundleName</key><string>${name}</string>
  <key>CFBundleDisplayName</key><string>${name}</string>
  <key>CFBundleExecutable</key><string>dashy</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${version}</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>${bundle_id}</string>
    <key>CFBundleURLSchemes</key><array><string>${url_scheme}</string></array>
  </dict></array>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSCalendarsUsageDescription</key><string>Lets agents started from Dashy read your calendar.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Lets agents started from Dashy read your calendar.</string>
  <key>NSRemindersUsageDescription</key><string>Lets agents started from Dashy read and add reminders.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Lets agents started from Dashy read and add reminders.</string>
  <key>NSContactsUsageDescription</key><string>Lets agents started from Dashy look up your contacts.</string>
  <key>NSPhotoLibraryUsageDescription</key><string>Lets agents started from Dashy read your photo library.</string>
  <key>NSAppleEventsUsageDescription</key><string>Lets agents started from Dashy control other apps, such as Finder or Mail.</string>
  <key>NSDesktopFolderUsageDescription</key><string>Lets agents started from Dashy work in your Desktop folder.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Lets agents started from Dashy work in your Documents folder.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Lets agents started from Dashy work in your Downloads folder.</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$app" >/dev/null
echo "$app"
