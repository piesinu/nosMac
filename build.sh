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

# App icon: the logo SVG wraps a PNG, so pull that out, add the background, render every size.
ICONSET=.build/AppIcon.iconset
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
python3 -I -c 'import base64,re,sys; svg=open(sys.argv[1]).read(); open(sys.argv[2],"wb").write(base64.b64decode(re.search(r"data:image/png;base64,([A-Za-z0-9+/=]+)",svg).group(1)))' \
  Resources/nosMac-logo.svg .build/logo.png
sips -c 619 1018 --cropOffset 328 125 .build/logo.png --out .build/logo.png >/dev/null
swift helper/icon/makeicon.swift .build/logo.png .build/icon.png
cp .build/logo.png "$APP/Contents/Resources/logo.png"
for size in 16 32 128 256 512; do
  sips -z $size $size .build/icon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) .build/icon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>nosMac</string>
  <key>CFBundleDisplayName</key><string>nosMac</string>
  <key>CFBundleIdentifier</key><string>local.nosmac.app</string>
  <key>CFBundleExecutable</key><string>NosMac</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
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
