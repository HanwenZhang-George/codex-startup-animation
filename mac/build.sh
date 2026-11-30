#!/bin/bash
# 編譯並打包 Codex Dragon.app（Mac 版啟動動畫）
#
# 需求：macOS 12+，Xcode 或 Command Line Tools（沒有的話先執行 xcode-select --install）
#
# 用法：
#   ./build.sh                      # 依本機架構編譯，輸出 build/Codex Dragon.app
#   ARCHS="arm64 x86_64" ./build.sh # 編成 Apple Silicon + Intel 通用版
#   ./build.sh --install            # 編譯後複製到 ~/Applications
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Codex Dragon"
EXE_NAME="CodexDragon"
BUILD="$HERE/build"
APP="$BUILD/$APP_NAME.app"
MANIFEST="$HERE/../community-v34/media-manifest.json"
ARCHS="${ARCHS:-$(uname -m)}"
MIN_MACOS="12.0"

# 只打包第一版會用到的影片（壁紙大檔不打包）
MEDIA_FILES=(
  "output/codex-startup-2k-144fps-crf16.mp4"
  "output/versions/startup-living-v6/startup-intro.mp4"
  "output/versions/startup-living-v6/startup-idle.mp4"
  "output/versions/startup-living-v6/startup-finale.mp4"
)

command -v swiftc >/dev/null || { echo "找不到 swiftc。請先執行：xcode-select --install"; exit 1; }

echo "==> 清理 $BUILD"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> 編譯（$ARCHS）"
SLICES=()
for arch in $ARCHS; do
  out="$BUILD/$EXE_NAME-$arch"
  swiftc -O -swift-version 5 \
    -target "$arch-apple-macos$MIN_MACOS" \
    -framework AppKit -framework AVFoundation \
    "$HERE"/Sources/*.swift -o "$out"
  SLICES+=("$out")
done
if [ "${#SLICES[@]}" -gt 1 ]; then
  lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/$EXE_NAME"
else
  cp "${SLICES[0]}" "$APP/Contents/MacOS/$EXE_NAME"
fi
rm -f "${SLICES[@]}"

cp "$HERE/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$HERE/Resources/launcher.json" "$APP/Contents/Resources/launcher.json"

# 圖示：借用已安裝的 ChatGPT.app（Codex 已併入）圖示，找不到就用系統預設圖示
CODEX_APP=""
for c in "/Applications/ChatGPT.app" "$HOME/Applications/ChatGPT.app" "/Applications/Codex.app"; do
  if [ -d "$c" ]; then CODEX_APP="$c"; break; fi
done
if [ -n "$CODEX_APP" ] && [ -d "$CODEX_APP" ]; then
  icon_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$CODEX_APP/Contents/Info.plist" 2>/dev/null || true)"
  icon_name="${icon_name%.icns}"
  if [ -n "$icon_name" ] && [ -f "$CODEX_APP/Contents/Resources/$icon_name.icns" ]; then
    cp "$CODEX_APP/Contents/Resources/$icon_name.icns" "$APP/Contents/Resources/AppIcon.icns"
    echo "==> 已使用 $(basename "$CODEX_APP") 的圖示"
  fi
fi

# 影片：從 mac/media/ 複製，並對照 media-manifest.json 檢查 SHA-256
echo "==> 打包影片"
found=0
for rel in "${MEDIA_FILES[@]}"; do
  src="$HERE/media/$rel"
  if [ ! -f "$src" ]; then
    echo "    缺少（略過）：media/$rel"
    continue
  fi
  if [ -f "$MANIFEST" ]; then
    expected="$(grep -A2 "\"path\": \"$rel\"" "$MANIFEST" | sed -n 's/.*"sha256": "\([0-9A-Fa-f]*\)".*/\1/p' | tr 'a-f' 'A-F')"
    actual="$(shasum -a 256 "$src" | awk '{print toupper($1)}')"
    if [ -n "$expected" ] && [ "$expected" != "$actual" ]; then
      echo "    ⚠️ SHA-256 與 media-manifest.json 不符：$rel"
      echo "       預期 $expected"
      echo "       實際 $actual"
    else
      echo "    OK：$rel"
    fi
  fi
  mkdir -p "$APP/Contents/Resources/media/$(dirname "$rel")"
  cp "$src" "$APP/Contents/Resources/media/$rel"
  found=$((found + 1))
done
if [ "$found" -eq 0 ]; then
  echo "    ⚠️ 沒有打包任何影片。App 執行時會改到"
  echo "       ~/Library/Application Support/CodexDragonLauncher/media/ 找，找不到會跳出提示。"
  echo "       放法見 media/PUT-MP4-HERE.txt"
fi

echo "==> 簽章（ad-hoc，本機自用）"
codesign --force --deep --sign - "$APP"

echo "==> 完成：$APP"

if [ "${1:-}" = "--install" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/$APP_NAME.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "==> 已安裝到 ~/Applications/$APP_NAME.app"
fi
