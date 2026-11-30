# 龍娘動態壁紙：Mac 版（第一階段）

把 Windows 版的動態壁紙搬到 Mac 的 ChatGPT 桌面版（原 Codex App）上。啟動動畫留到下一階段。

## 第一次試用（建議用前景模式，看得到狀況）

1. 在 ChatGPT 裡按 ⌘Q 完全結束它。
2. 打開終端機，執行：
   ```bash
   cd ~/codex-startup-animation-mac/mac-wallpaper && python3 codex_wallpaper_mac.py
   ```
3. ChatGPT 會自己打開，幾秒內壁紙應該出現在介面後面。
4. 這個終端機視窗要一直開著。按 Ctrl+C 或關掉視窗，ChatGPT 也會一起關閉。

## 之後日常使用

雙擊 `Start-Dragon-Wallpaper.command`（第一次可能要在「系統設定 › 隱私權與安全性」允許）。它會在背景執行，可以關掉終端機。

- 停止：`python3 codex_wallpaper_mac.py --stop`（ChatGPT 會一起關閉）
- 記錄檔：`~/Library/Application Support/CodexDragonMac/host.log`
- 一定要透過這個程式開 ChatGPT。直接點 App 圖示開的 ChatGPT 不會有壁紙。

## 如果沒有壁紙

終端機若出現「目前畫面還不支援壁紙」，約 30 秒後會印出一段「版面結構」JSON。把它貼回來就好。renderer.js 是照 Windows 版 Codex 的介面寫的，Mac 版 ChatGPT 的介面結構可能不同，需要依那段資訊調整。

## 安全性

- 只對官方 App 注入：bundle id 必須是 `com.openai.codex`，簽章 Team ID 必須是 `2DC432GLL2`，並通過 `codesign --verify`。
- 只在 `app://-/index.html` 頁面注入 `renderer-mac.js`。這是 Mac 版專用的簡化 renderer：Windows 版 renderer.js 靠 CSS 雜湊類名辨識版面，Mac 版 ChatGPT 沒有這些類名，所以改認 `data-app-shell-*` 屬性。
- 影片檔 `media/dragon-wallpaper-ambient-2k-144fps.mp4` 取自社群版 community-v34-r5 發布包，SHA-256 與 `media-manifest.json` 一致：`7D72905FCC39478E0D8006F712549FA78F100036FAFA09D506DE209ACFFD9EBA`。
- 不讀取對話內容，不連網。
