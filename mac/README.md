# Codex Dragon for Mac（第一版：只有啟動動畫）

把 Windows 版 `community-v34/src/FilmSplashV2.cs` 的啟動動畫，用 Swift / AppKit / AVPlayer 重寫成 macOS App。
這個資料夾是新加的，沒有改動 `community-v34/` 裡任何檔案。

## 它做什麼

1. 在背景啟動 ChatGPT 桌面版（不搶前景）。2026 年 7 月起 Codex 桌面版已併入 ChatGPT 桌面版，App 叫 `ChatGPT.app`，沿用舊 Codex 的 bundle id `com.openai.codex`。
2. 全螢幕、無邊框、黑底播放啟動動畫，蓋住選單列和 Dock。
3. **ESC / Enter / 空白鍵 / 右上角 ×** 都能跳過，直接進 Codex。
4. 偵測到 Codex 主視窗出現後播收尾，動畫淡出（1.1 秒），把 Codex 帶到前景，自己結束。

兩種播放模式（自動選）：

| 模式 | 影片 | 流程 |
| --- | --- | --- |
| 三段式（優先） | `startup-intro.mp4`、`startup-idle.mp4`、`startup-finale.mp4` | 開場 → 待機循環到 Codex 就緒且滿 8 秒 → 收尾播到 2.65 秒時交接 |
| 單段 | `codex-startup-2k-144fps-crf16.mp4` | 播到 7.6 秒交接；Codex 還沒好就停在該畫面最多再等 6 秒 |

時間數值都沿用 `community-v34/launcher.config.xml`。

## 放影片（必要）

這個資料夾**沒有影片**。請從 Windows 完整包
`CodexDragon-V34-Portable-Windows-x64-r5.zip` 解壓，把 `output/` 資料夾複製到 `mac/media/`：

```
mac/media/output/codex-startup-2k-144fps-crf16.mp4
mac/media/output/versions/startup-living-v6/startup-intro.mp4
mac/media/output/versions/startup-living-v6/startup-idle.mp4
mac/media/output/versions/startup-living-v6/startup-finale.mp4
```

`build.sh` 只會打包這 4 支，並對照 `community-v34/media-manifest.json` 檢查 SHA-256。
也可以不打包，改放到 `~/Library/Application Support/CodexDragonLauncher/media/output/...`，App 執行時會去那裡找。

## 編譯

需要 Xcode 或 Command Line Tools（`xcode-select --install`）。

```bash
cd mac
./build.sh               # 產生 build/Codex Dragon.app
./build.sh --install     # 另外複製到 ~/Applications
ARCHS="arm64 x86_64" ./build.sh   # 通用版
```

App 用 ad-hoc 簽章，自己的電腦用沒問題；要給別人用需要 Developer ID 簽章與公證。

## 設定

預設設定在 App 內的 `Contents/Resources/launcher.json`（來源：`Resources/launcher.json`）。
想改又不重新編譯，可以建立 `~/Library/Application Support/CodexDragonLauncher/launcher.json`，只寫要改的欄位，例如：

```json
{ "codexAppPath": "/Applications/ChatGPT.app", "preferLivingFilm": false }
```

## 日誌

`~/Library/Logs/CodexDragonLauncher/launcher.log`（每次啟動覆寫）。

## 標為【猜測】、尚未在實機確認的地方

- 找 App 的順序：設定的 `codexAppPath` → bundle id `com.openai.codex` → `/Applications/ChatGPT.app` → `~/Applications/ChatGPT.app` → 舊的 `Codex.app`。合併後的 ChatGPT.app 沿用 `com.openai.codex` 是第三方資料（Addigy、multiplecodex.com），還沒在你的 Mac 上確認。
- 目前只是一般開啟 ChatGPT，會停在它上次的畫面，不會自動切到 Codex 分頁（沒找到官方的深層連結或啟動參數）。
- 「Codex 就緒」的判斷：Codex 有一個 ≥ 400×300 的一般視窗持續 1 秒。Electron 視窗可能先出現再載入內容，若交接時畫面還是空白，把 `readyStableSeconds` 調大。
- 視窗層級用 `.screenSaver` 蓋住選單列與 Dock。
- 只在主螢幕播放（`NSScreen.main`）。

## 和 Windows 版相比還沒做的

- 動態壁紙（需要用 `--remote-debugging-pipe` 接上 Codex 再注入 `renderer.js`，另外處理）。
- 交接時的衝擊波紋（`PulseReveal.cs` + `handoff-impact.png`）、畫面上的文字排版（`TerminalTypography`）。
- Codex 已在執行時的「重播並回到已有視窗」邏輯（目前會照常播動畫，再把已有的 Codex 帶到前景）。
- 身分／簽章驗證、診斷報告工具。

## 檔案

```
mac/
  build.sh                    編譯 + 打包 + 簽章
  Resources/Info.plist        App 資訊
  Resources/launcher.json     預設設定
  Sources/main.swift          App 進入點、找影片、缺檔提示
  Sources/SplashController.swift  全螢幕播放、三段切換、跳過、淡出交接
  Sources/CodexLauncher.swift 找 / 啟動 Codex、偵測主視窗
  Sources/Config.swift        設定與媒體路徑
  Sources/Log.swift           日誌
  media/PUT-MP4-HERE.txt      影片放置說明
```
