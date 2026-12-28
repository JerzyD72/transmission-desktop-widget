#!/bin/bash
# Buduje widget i instaluje go w ~/Applications
set -euo pipefail
cd "$(dirname "$0")"
APP="$HOME/Applications/TransmissionWidget.app"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/"
swiftc -O -target "$(uname -m)-apple-macos14.0" main.swift -o "$APP/Contents/MacOS/TransmissionWidget"
# Certyfikat deweloperski, jeśli jest. Inaczej podpis lokalny ("-").
ID=$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')
codesign --force --sign "${ID:--}" "$APP"
echo "Gotowe: $APP"
