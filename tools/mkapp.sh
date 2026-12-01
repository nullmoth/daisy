#!/bin/bash
# mkapp.sh <binary> <out.app> <name>: wrap a pe2mac program in a minimal app bundle
set -e
bin=$1; app=$2; name=$3
rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
cp "$bin" "$app/Contents/MacOS/$(basename "$bin")"
# the precompiled Metal shader library, when one was built next to the binary
[ -f "$(dirname "$bin")/shaders.metallib" ] && { mkdir -p "$app/Contents/Resources"; cp "$(dirname "$bin")/shaders.metallib" "$app/Contents/Resources/"; }
cat > "$app/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$(basename "$bin")</string>
<key>CFBundleIdentifier</key><string>com.pe2mac.$(basename "$bin")</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PL
codesign -s - --force "$app" 2>/dev/null || true
echo "$app"
