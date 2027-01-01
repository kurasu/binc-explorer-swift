#!/bin/sh
# Builds build/Binc Explorer.app, which Finder can open documents with
set -e
cd "$(dirname "$0")"
swift build -c release --product BincExplorer
app="build/Binc Explorer.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/BincExplorer" "$app/Contents/MacOS/BincExplorer"
swift make-icon.swift "$app/Contents/Resources/Icon.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>io.github.kurasu.binc-explorer</string>
    <key>CFBundleName</key><string>Binc Explorer</string>
    <key>CFBundleExecutable</key><string>BincExplorer</string>
    <key>CFBundleIconFile</key><string>Icon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Binc document</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key><array><string>io.github.kurasu.binc</string></array>
            <key>NSDocumentClass</key><string>ExplorerDocument</string>
        </dict>
    </array>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key><string>Binc document on a server</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>CFBundleURLSchemes</key><array><string>binc</string><string>bincs</string><string>binc+tcp</string></array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>io.github.kurasu.binc</string>
            <key>UTTypeDescription</key><string>Binc document</string>
            <key>UTTypeConformsTo</key><array><string>public.data</string><string>public.content</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>binc</string></array></dict>
        </dict>
    </array>
</dict>
</plist>
PLIST
codesign --force --sign - "$app" 2>/dev/null
echo "$app"
