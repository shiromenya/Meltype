#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Meltype Contributors
#
# Builds Meltype.Core.CApi with .NET 10 NativeAOT for:
#   --host : macOS arm64/x64 dylib (used by `swift test` on macOS)
#   --ios  : ios-arm64 + iossimulator-arm64 packaged into ios/Frameworks/MeltypeNative.xcframework
set -euo pipefail

MODE="${1:---ios}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IOS_DIR="$ROOT/ios"
CSPROJ="$ROOT/src/Meltype.Core.CApi/Meltype.Core.CApi.csproj"
VERSION="${MELTYPE_VERSION:-$(dotnet msbuild "$ROOT/src/Meltype.Core/Meltype.Core.csproj" -nologo -getProperty:Version)}"

make_framework() {
  local dylib_path="$1"
  local fw_dir="$2"
  local platform_plist="$3"

  rm -rf "$fw_dir"
  mkdir -p "$fw_dir"
  cp "$dylib_path" "$fw_dir/MeltypeNative"
  chmod 755 "$fw_dir/MeltypeNative"
  install_name_tool -id "@rpath/MeltypeNative.framework/MeltypeNative" "$fw_dir/MeltypeNative"

  cat > "$fw_dir/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>MeltypeNative</string>
  <key>CFBundleIdentifier</key>
  <string>app.meltype.ios.native</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>MeltypeNative</string>
  <key>CFBundlePackageType</key>
  <string>FMWK</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>MinimumOSVersion</key>
  <string>16.0</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>${platform_plist}</string>
  </array>
</dict>
</plist>
EOF
  codesign --force --sign - "$fw_dir"
}

if [[ "$MODE" == "--host" ]]; then
  case "$(uname -m)" in
    arm64) HOST_RID="osx-arm64" ;;
    x86_64) HOST_RID="osx-x64" ;;
    *) echo "Unsupported macOS architecture: $(uname -m)" >&2; exit 1 ;;
  esac
  OUT_HOST="$IOS_DIR/build/host-$HOST_RID"
  rm -rf "$OUT_HOST"
  echo "== Building MeltypeNative ($HOST_RID) for Swift tests =="
  dotnet publish "$CSPROJ" -c Release -r "$HOST_RID" \
    -p:PublishAot=true -p:NativeLib=Shared -p:StripSymbols=true \
    -p:Version="$VERSION" -o "$OUT_HOST"
  codesign --force --sign - "$OUT_HOST/MeltypeNative.dylib"
  echo "Built: $OUT_HOST/MeltypeNative.dylib"
  exit 0
fi

if [[ "$MODE" != "--ios" ]]; then
  echo "Usage: $0 [--ios | --host]" >&2
  exit 1
fi

STAGE="$IOS_DIR/build/native-ios"
rm -rf "$STAGE" "$IOS_DIR/Frameworks/MeltypeNative.xcframework"
mkdir -p "$STAGE" "$IOS_DIR/Frameworks"

for spec in "ios-arm64:iPhoneOS" "iossimulator-arm64:iPhoneSimulator"; do
  IFS=: read -r RID PLATFORM <<< "$spec"
  PUB="$STAGE/publish-$RID"
  echo "== Building MeltypeNative ($RID) =="
  dotnet publish "$CSPROJ" -c Release -r "$RID" \
    -p:PublishAot=true -p:NativeLib=Shared -p:StripSymbols=true \
    -p:DisableUnsupportedError=true -p:PublishAotUsingRuntimePack=true \
    -p:InvariantGlobalization=true \
    -p:OptimizationPreference=Size \
    -p:StackTraceSupport=false -p:IlcGenerateStackTraceData=false \
    -p:EventSourceSupport=false -p:DebuggerSupport=false \
    -p:Version="$VERSION" -o "$PUB"

  DYLIB="$(find "$PUB" -maxdepth 1 -type f \( -name "MeltypeNative.dylib" -o -name "libMeltypeNative.dylib" \) -print -quit)"
  if [[ -z "$DYLIB" || ! -f "$DYLIB" ]]; then
    echo "Expected NativeAOT dylib not found in $PUB:" >&2
    ls -la "$PUB" >&2
    exit 1
  fi
  make_framework "$DYLIB" "$STAGE/$RID/MeltypeNative.framework" "$PLATFORM"
done

echo "== Creating MeltypeNative.xcframework =="
xcodebuild -create-xcframework \
  -framework "$STAGE/ios-arm64/MeltypeNative.framework" \
  -framework "$STAGE/iossimulator-arm64/MeltypeNative.framework" \
  -output "$IOS_DIR/Frameworks/MeltypeNative.xcframework"

echo "Created: $IOS_DIR/Frameworks/MeltypeNative.xcframework"
