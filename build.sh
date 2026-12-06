#!/bin/zsh
# Builds Tunes and installs it in ~/Applications (a normal app: Dock, Launchpad, Spotlight).
set -euo pipefail
cd "$(dirname "$0")"

APP="$HOME/Applications/Tunes.app"
rm -rf build
mkdir -p build/Tunes.app/Contents/MacOS build/Tunes.app/Contents/Resources
cp Info.plist build/Tunes.app/Contents/Info.plist
cp AppIcon.icns Tunes.sdef build/Tunes.app/Contents/Resources/
# One app for every Mac: built for Apple chips and Intel, joined into a universal binary.
# MIN must match LSMinimumSystemVersion in Info.plist.
MIN=26.0
swiftc -O -swift-version 5 -target arm64-apple-macos$MIN main.swift -o build/Tunes-arm64
swiftc -O -swift-version 5 -target x86_64-apple-macos$MIN main.swift -o build/Tunes-x86_64
lipo -create build/Tunes-arm64 build/Tunes-x86_64 -output build/Tunes.app/Contents/MacOS/Tunes
rm -f build/Tunes-arm64 build/Tunes-x86_64
# Sign with the "Claude Projects Code Signing" certificate, made on the first build if this Mac
# doesn't have it yet (macOS asks once for your login password); see signing.sh.
source ./signing.sh
sign_app build/Tunes.app

pkill -x Tunes && sleep 1 || true      # a running copy is replaced
mkdir -p "$HOME/Applications"
rm -rf "$APP"
cp -R build/Tunes.app "$APP"
rm -rf build
echo "Installed $APP"
