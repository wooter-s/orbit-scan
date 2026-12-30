#!/bin/bash
# 在装了 Xcode 的 Mac 上运行：跑 ScanCore 单元测试，再做一次不签名的真机 Release 编译。
# 不安装、不签名、不访问相机。
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d -t orbitscan-validation)"
trap 'rm -rf -- "$work"' EXIT

swift test --scratch-path "$work/spm"

if ! xcodebuild -project OrbitScan.xcodeproj -scheme OrbitScan -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$work/build" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO COMPILER_INDEX_STORE_ENABLE=NO \
    build > "$work/build.log" 2>&1; then
    grep -E "error:" "$work/build.log" | sort -u >&2 || true
    tail -60 "$work/build.log" >&2
    exit 1
fi
app="$work/build/Build/Products/Release-iphoneos/OrbitScan.app"
test -x "$app/OrbitScan"
plutil -extract NSCameraUsageDescription raw "$app/Info.plist" > /dev/null

swift build -c release --package-path Tools/MacReconstruct --scratch-path "$work/mac" > /dev/null
echo "单元测试、iOS Release 编译和 Mac 重建工具编译通过。未签名、未安装。"
