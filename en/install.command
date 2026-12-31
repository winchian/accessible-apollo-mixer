#!/bin/bash
# Installs into your own account. No administrator password, no system settings changed. Run it again to update; saved mixer settings are kept.
set -e
SRC="$(cd "$(dirname "$0")" && pwd)"; X="$HOME/Applications/Apollo Mixer.app"; export DEVELOPER_DIR=/Library/Developer/CommandLineTools
[ -x "$DEVELOPER_DIR/usr/bin/swiftc" ] || { echo "The Apple Command Line Tools are needed. Run xcode-select --install and try again when they are installed."; exit 1; }
mkdir -p "$X/Contents/MacOS" "$X/Contents/Resources"
/usr/bin/xcrun swiftc -O "$SRC/mixer.swift" -o "$X/Contents/MacOS/mixer"
cp "$SRC/Info.plist" "$X/Contents/"; cp "$SRC/mix" "$SRC/UAD.pm" "$X/Contents/Resources/"
/usr/bin/codesign -s - --force "$X" 2>/dev/null
echo "Installed: $X"
