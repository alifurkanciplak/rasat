#!/bin/zsh
# Builds dist/Rasat.app (release, ad-hoc signed). Needs only the Command Line Tools.
set -e
cd "${0:A:h}/.."
swift build -c release --product Rasat
app=dist/Rasat.app
if [[ ! -f Resources/AppIcon.icns ]]; then
  icons=$(mktemp -d)/AppIcon.iconset
  swift Scripts/make-icon.swift "$icons"
  iconutil -c icns "$icons" -o Resources/AppIcon.icns
fi
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Rasat "$app/Contents/MacOS/Rasat"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
strip -x "$app/Contents/MacOS/Rasat"
codesign --force --sign - --options runtime "$app"
codesign --verify --strict "$app"
echo "$app hazır ($(du -sh "$app" | cut -f1 | tr -d ' '))"
