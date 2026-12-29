#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
APP="dist/NightRelay.app"
if [[ "$#" -gt 0 ]]; then
  [[ "$1" == "--stage" && "$#" == 1 ]] || { echo "Usage: $0 [--stage]" >&2; exit 2; }
  mkdir -p .build
  APP="$(mktemp -d .build/stage.XXXXXXXX)/NightRelay.app"
elif [[ -e "$APP/Contents/MacOS/NightRelay" ]] && /usr/sbin/lsof -t "$APP/Contents/MacOS/NightRelay" >/dev/null 2>&1; then
  echo "NightRelay 正在运行。请用 ./scripts/build.sh --stage 创建独立安装包。" >&2
  exit 1
fi
OUT="$APP/Contents"
mkdir -p .build/module-cache .build/AppIcon.iconset "$OUT/MacOS" "$OUT/Resources/Services" "$OUT/Helpers"
flags=(-swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path .build/module-cache)
xcrun swiftc "${flags[@]}" Sources/Core/*.swift Sources/App/*.swift -o .build/NightRelay
xcrun swiftc "${flags[@]}" Sources/Core/*.swift Sources/Bridge/*.swift -o .build/RelayBridge
xcrun swiftc "${flags[@]}" scripts/Icon.swift -o .build/icon
.build/icon .build/AppIcon.iconset
iconutil --convert icns .build/AppIcon.iconset --output "$OUT/Resources/AppIcon.icns"
cp Resources/Info.plist "$OUT/Info.plist"
mkdir -p "$OUT/Resources/Languages"
cp Resources/Languages/*.json "$OUT/Resources/Languages/"
# Bundle this Mac's original product icons for offline use. Runtime can also
# resolve the installed apps directly on Macs without the standard paths.
for icon in /Applications/ChatGPT.app/Contents/Resources/icon-codex-{light,dark-color}.png \
            /Applications/Antigravity.app/Contents/Resources/icon.icns; do
  if [[ -f "$icon" ]]; then cp "$icon" "$OUT/Resources/Services/"; fi
done
cp .build/NightRelay "$OUT/MacOS/NightRelay"
cp .build/RelayBridge "$OUT/Helpers/RelayBridge"
codesign -f -s - --identifier local.nightrelay.bridge "$OUT/Helpers/RelayBridge"
if [ -x .tools/agy ]; then
  codesign --verify --strict -R '=anchor apple generic and certificate leaf[subject.OU] = "EQHXZ8M8AV"' .tools/agy
  cp .tools/agy "$OUT/Helpers/agy"
fi
codesign -f -s - "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
echo "已生成 $APP"

