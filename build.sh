#!/bin/sh
# Buduje ClaudeTouchBar.app (wystarczą Command Line Tools, Xcode niepotrzebny).
set -e
cd "$(dirname "$0")"
APP="ClaudeTouchBar.app"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
clang -fobjc-arc -O2 -Wall -framework Cocoa -o "$APP/Contents/MacOS/ClaudeTouchBar" main.m
codesign --force --sign - "$APP"
echo "OK: $(pwd)/$APP"
