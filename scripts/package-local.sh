#!/usr/bin/env bash
# Build a locally signed app and ZIP for this Mac. No installation or restart.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
derived="${ROCKSHOT_PACKAGE_DERIVED_DATA:-$HOME/Library/Caches/rockshot-manual-derived-data}"
output="$PWD/build/Rockshot-Local-$(date +%Y%m%d-%H%M%S)"
log="$PWD/.build/$(basename "$output").log"
mkdir -p .build build

echo "Building Rockshot for $(uname -m). Build log: $log"
if ! xcodebuild -project Rockshot.xcodeproj -scheme Rockshot -configuration Release \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$derived" \
  -skipPackageUpdates -disableAutomaticPackageResolution \
  CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO ONLY_ACTIVE_ARCH=YES \
  SWIFT_COMPILATION_MODE=incremental SWIFT_OPTIMIZATION_LEVEL=-O \
  DEBUG_INFORMATION_FORMAT=dwarf ENABLE_DEBUG_DYLIB=NO ENABLE_PREVIEWS=NO \
  build > "$log" 2>&1; then
  tail -n 35 "$log" >&2
  exit 1
fi

app="$derived/Build/Products/Release/Rockshot.app"
binary="$app/Contents/MacOS/Rockshot"
test -x "$app/Contents/Helpers/rockshot"
links=$(otool -L "$binary")
if [[ -e "$app/Contents/Frameworks/Sparkle.framework" || "$links" == *Sparkle.framework* ]] ||
   plutil -extract SUFeedURL raw "$app/Contents/Info.plist" >/dev/null 2>&1; then
  echo "Unexpected updater in build. Check dependencies and the build cache at $derived." >&2
  exit 1
fi

mkdir "$output"
ditto "$app" "$output/Rockshot.app"
codesign --verify --deep --strict "$output/Rockshot.app"
ditto -c -k --keepParent "$output/Rockshot.app" "$output.zip"
unzip -tq "$output.zip"
printf 'App: %s\nZIP: %s\n' "$output/Rockshot.app" "$output.zip"
