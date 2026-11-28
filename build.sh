#!/bin/zsh
# Builds nosMac.app into ./dist. Needs Xcode and Homebrew's mingw-w64
# (for the Windows helper gfpipe.exe).
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:$PATH"

make -C helper/gfpipe
make -C helper/cefshim
swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)"

APP=dist/nosMac.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/NosMac" "$APP/Contents/MacOS/NosMac"
cp helper/gfpipe/gfpipe.exe helper/cefshim/libcef.dll "$APP/Contents/Resources/"
cp Sources/NosMac/Resources/gameforge_cert.pem "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>nosMac</string>
  <key>CFBundleDisplayName</key><string>nosMac</string>
  <key>CFBundleIdentifier</key><string>local.nosmac.app</string>
  <key>CFBundleExecutable</key><string>NosMac</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.4</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSExceptionDomains</key>
    <dict>
      <!-- Gameforge's version file and patch server are plain HTTP; files are SHA-1/SHA-512 checked. -->
      <key>dl.tnt.gameforge.com</key><dict><key>NSExceptionAllowsInsecureHTTPLoads</key><true/></dict>
      <key>patches.gameforge.com</key><dict><key>NSExceptionAllowsInsecureHTTPLoads</key><true/></dict>
    </dict>
  </dict>
</dict>
</plist>
PLIST

# Ad-hoc signature. Mach9's wine.app inside Application Support keeps its own signature.
codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP"
