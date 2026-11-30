# Mac 可行性測試：Codex 能不能接上 CDP 管道

> 2026 年 7 月起，Codex 桌面版已經併入 ChatGPT 桌面版。腳本會自動找 `/Applications/ChatGPT.app`（bundle id `com.openai.codex`）。

Windows 版的壁紙靠 `--remote-debugging-pipe` 把 renderer.js 注入 Codex。這支腳本只確認 Mac 版 Codex 也接受同樣的做法。腳本是唯讀的，不會修改 Codex 的檔案、設定或畫面。

## 步驟

1. **完全結束 ChatGPT**：在 ChatGPT 裡按 ⌘Q（只關視窗不算）。
2. 打開「終端機」，切到腳本所在的資料夾，例如：
   ```bash
   cd ~/路徑/codex-startup-animation-mac/mac-feasibility
   ```
3. 執行：
   ```bash
   python3 codex_cdp_probe.py
   ```
   - 如果跳出「需要安裝命令列開發者工具」，按「安裝」，裝完再跑一次。
   - 如果 ChatGPT 不在 `/Applications`，請加上路徑：`python3 codex_cdp_probe.py --app "/你的路徑/Codex.app"`
4. Codex 會自己開起來。看到終端機出現「管道仍開著」時，確認 Codex 視窗正常，然後按 Enter。按下後 Codex 可能會跟著關閉，這是預期的，重新打開即可。
5. 把終端機的輸出，或桌面上的 `codex-cdp-probe-report.json` 貼回來。

## 怎麼看結果

| 看到 | 意思 |
|---|---|
| 最後一行「✅ 可以接上」 | Mac 版壁紙路線可行，可以開始移植 |
| 「管道被 Codex 關閉（EOF）」 | 這版 Codex 可能停用了 `--remote-debugging-pipe`，需要改走其他路線 |
| 「沒有回應」或 Codex 直接退出 | 請一併附上桌面的 `codex-cdp-probe-codex.log` |

## 腳本做了什麼

1. 讀 Codex.app 的 bundle id、版本和簽章 Team ID（之後用來做身分檢查）。
2. 以 `--remote-debugging-pipe` 啟動 Codex，CDP 接在 fd 3（寫）和 fd 4（讀），訊息用 NUL 分隔。這跟 Windows 版的 `--remote-debugging-io-pipes` 是同一套協定。
3. 只送唯讀指令：`Browser.getVersion`、`Target.getTargets`、`Target.attachToTarget`，以及一次 `Runtime.evaluate`，讀取標題、視窗大小和背景色。
