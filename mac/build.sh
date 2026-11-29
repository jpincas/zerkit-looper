#!/usr/bin/env bash
# Build Zerkit for Mac with plain swiftc and clang (no Xcode project).
#   ./build.sh                  -> build/Zerkit-Dev.app   "Zerkit Dev", eu.pincas.zerkit.dev
#   FLAVOR=release ./build.sh   -> build/Zerkit.app       "Zerkit", eu.pincas.zerkit.app
#                                  (scripts/mac.sh install puts it in /Applications)
#   ./build.sh test             -> .build/tests/ZerkitTests, the headless Swift tests (Tests/)
# The audio core (core/, C++) is compiled with clang into .build/core/ (changed files only) and
# imported into Swift as the module ZerkitCore (core/include/module.modulemap).
# Dev and release keep their own settings and logs (Flavor in Sources/App/Support.swift).
set -euo pipefail
cd "$(dirname "$0")"
FLAVOR="${FLAVOR:-dev}"
if [[ "$FLAVOR" == release ]]; then
  BUNDLE_ID=eu.pincas.zerkit.app; NAME="Zerkit"; EXE=Zerkit; APP="build/Zerkit.app"
else
  FLAVOR=dev; BUNDLE_ID=eu.pincas.zerkit.dev; NAME="Zerkit Dev"; EXE=Zerkit-Dev; APP="build/Zerkit-Dev.app"
fi

SDK="${SDK:-$(xcrun --show-sdk-path)}"
TARGET="$(uname -m)-apple-macos15.0"
JOBS="-j $(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
mkdir -p .build/core

# The core: rebuilt file by file when a source changes, all of it when a header does.
newest_header="$(ls -t core/src/*.h core/include/*.h | head -1)"
for src in core/src/*.cpp; do
  obj=".build/core/$(basename "${src%.cpp}").o"
  if [[ ! -f "$obj" || "$src" -nt "$obj" || "$newest_header" -nt "$obj" ]]; then
    clang++ -std=c++20 -O3 -Wall -Wextra -isysroot "$SDK" -target "$TARGET" -Icore/include -Icore/src -c "$src" -o "$obj" &
  fi
done
wait

SWIFT_FLAGS=(-parse-as-library -swift-version 5 $JOBS -sdk "$SDK" -target "$TARGET" -module-name Zerkit -I core/include)

if [[ "${1:-}" == test ]]; then
  mkdir -p .build/tests
  swiftc -Onone "${SWIFT_FLAGS[@]}" \
    $(find Sources -name '*.swift' ! -path 'Sources/App/ZerkitApp.swift' | sort) $(find Tests -name '*.swift' | sort) \
    .build/core/*.o -lc++ -o .build/tests/ZerkitTests
  echo "built $(pwd)/.build/tests/ZerkitTests"
  exit 0
fi

BIN=".build/Zerkit"
swiftc -O "${SWIFT_FLAGS[@]}" $(find Sources -name '*.swift' | sort) .build/core/*.o -lc++ -o "$BIN"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXE"
# The sounds and grooves the browser version ships, from the repository's root.
cp -R ../instruments ../kits "$APP/Contents/Resources/"
cp ../src/grooves-data.js "$APP/Contents/Resources/"
cp Resources/* "$APP/Contents/Resources/"     # presets.json (tools/export_presets.mjs)

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$EXE</string>
  <key>ZerkitFlavor</key><string>$FLAVOR</string>
  <key>ZerkitCommit</key><string>${COMMIT:-unknown}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.${BUILD:-0}</string>
  <key>CFBundleVersion</key><string>${BUILD:-0}</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSMicrophoneUsageDescription</key><string>Audio tracks record your instruments' audio inputs.</string>
</dict>
</plist>
PLIST

# The stable self-signed identity Topophile uses (its scripts/mac.sh signing-setup), so the
# microphone permission survives rebuilds. Ad-hoc without it.
KC=~/Library/Keychains/mygps-signing.keychain-db
if [[ -f "$KC" ]]; then
  security unlock-keychain -p "$(cat ~/.mygps-signing-password)" "$KC"
  codesign --force --keychain "$KC" --sign "My GPS Local Signing" "$APP"
else
  codesign --force --sign - "$APP"
fi
echo "built $(pwd)/$APP"
