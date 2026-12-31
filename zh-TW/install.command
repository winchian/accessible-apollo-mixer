#!/bin/bash
# 安裝到自己的帳號底下，不需要管理者密碼，不改系統設定。重複執行就是更新，存過的混音設定會留著。
set -e
SRC="$(cd "$(dirname "$0")" && pwd)"; X="$HOME/Applications/Apollo 混音器.app"; export DEVELOPER_DIR=/Library/Developer/CommandLineTools
[ -x "$DEVELOPER_DIR/usr/bin/swiftc" ] || { echo "要先裝 Apple 的 Command Line Tools。請執行 xcode-select --install，裝好後再來一次。"; exit 1; }
mkdir -p "$X/Contents/MacOS" "$X/Contents/Resources"
/usr/bin/xcrun swiftc -O "$SRC/mixer.swift" -o "$X/Contents/MacOS/mixer"
cp "$SRC/Info.plist" "$X/Contents/"; cp "$SRC/mix" "$SRC/UAD.pm" "$X/Contents/Resources/"
/usr/bin/codesign -s - --force "$X" 2>/dev/null
echo "安裝完成：$X"
