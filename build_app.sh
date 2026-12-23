#!/bin/bash
# リリース版を作り、dist/Test Strage M-<版>.app に置く。
# 署名はアドホック (この Mac で使う前提。証明書は要らない)。
#   ./build_app.sh --team  → Xcode の自動署名 (チーム F6HH4RQ4QY の証明書が要る)
set -euo pipefail
cd "$(dirname "$0")"

sign=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
[ "${1:-}" = "--team" ] && sign=()

xcodebuild -project "Test Strage M.xcodeproj" -scheme "Test Strage M" -configuration Release \
    -derivedDataPath build ${sign[@]+"${sign[@]}"} build

version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "Test Strage M/Info.plist")
app="dist/Test Strage M-$version.app"
mkdir -p dist
rm -rf "$app"
ditto "build/Build/Products/Release/Test Strage M.app" "$app"
echo "作成: $app"
