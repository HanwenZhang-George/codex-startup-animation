import AppKit

/// Codex Dragon 啟動器（Mac 版第一版）
///
/// 流程：
///   1. 讀設定、找影片
///   2. 在背景啟動 ChatGPT.app（Codex 已併入 ChatGPT 桌面版，不搶前景）
///   3. 全螢幕無邊框播放啟動動畫（ESC / Enter / 空白鍵 / 右上角 × 可跳過）
///   4. Codex 主視窗出現後播收尾，淡出並把 Codex 帶到前景，然後本程式結束
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var config = LauncherConfig()
    private var launcher: CodexLauncher!
    private var splash: SplashController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.reset()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        Log.write("Codex Dragon 啟動器 \(version)，macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")

        config = LauncherConfig.load()
        launcher = CodexLauncher(config: config)

        if config.respectReducedMotion && NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            Log.write("系統開啟了「減少動態效果」，略過動畫")
            openCodexAndQuit()
            return
        }

        guard let media = findMedia() else {
            Log.write("找不到啟動影片。搜尋位置：\(Paths.mediaRoots.map(\.path).joined(separator: "、"))")
            showMissingMediaAlert()
            return
        }

        guard launcher.resolveAppURL() != nil else {
            showMissingCodexAlert()
            return
        }

        // 先啟動 Codex，讓它在動畫後面載入
        launcher.launchInBackground { _ in }

        let controller = SplashController(config: config, launcher: launcher, media: media) { [weak self] in
            self?.quitSoon()
        }
        splash = controller
        controller.start()
    }

    /// 優先用三段式影片；缺任何一段就退回單段影片。
    private func findMedia() -> SplashController.Media? {
        if config.preferLivingFilm,
           let a = Paths.media(config.startupIntroFile),
           let b = Paths.media(config.startupIdleFile),
           let c = Paths.media(config.startupFinaleFile) {
            return .living(intro: a, idle: b, finale: c)
        }
        if let v = Paths.media(config.videoFile) {
            return .single(v)
        }
        return nil
    }

    private func openCodexAndQuit() {
        guard let url = launcher.resolveAppURL() else {
            showMissingCodexAlert()
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        cfg.arguments = config.codexArguments
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, error in
            if let error { Log.write("開啟 Codex 失敗：\(error.localizedDescription)") }
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    /// 等 Codex 的啟動回呼回來（最多 5 秒）再結束，避免 Codex 還沒被帶到前景。
    private func quitSoon(waited: Double = 0) {
        if launcher.isFinishedLaunching || waited >= 5 {
            if waited > 0 { launcher.bringToFront() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.quitSoon(waited: waited + 0.1)
            }
        }
    }

    private func showMissingMediaAlert() {
        NSApp.activate(ignoringOtherApps: true)
        try? FileManager.default.createDirectory(at: Paths.userMediaDirectory, withIntermediateDirectories: true)
        let alert = NSAlert()
        alert.messageText = "找不到啟動動畫影片"
        alert.informativeText = """
        請把 Windows 完整包（Release ZIP）裡的 output 資料夾複製到：

        \(Paths.userMediaDirectory.path)

        需要的檔案（擇一組）：
        • 三段式：\(config.startupIntroFile)
                       \(config.startupIdleFile)
                       \(config.startupFinaleFile)
        • 單段：\(config.videoFile)
        """
        alert.addButton(withTitle: "打開放置資料夾")
        alert.addButton(withTitle: "直接開啟 ChatGPT")
        alert.addButton(withTitle: "結束")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSWorkspace.shared.open(Paths.userMediaDirectory)
            NSApp.terminate(nil)
        case .alertSecondButtonReturn:
            openCodexAndQuit()
        default:
            NSApp.terminate(nil)
        }
    }

    private func showMissingCodexAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "找不到 ChatGPT 桌面版（含 Codex）"
        alert.informativeText = """
        請先安裝 ChatGPT 桌面版（Codex 已併入其中），或在下面的設定檔裡填入 codexAppPath：

        \(Paths.supportDirectory.appendingPathComponent("launcher.json").path)
        """
        alert.addButton(withTitle: "結束")
        alert.runModal()
        NSApp.terminate(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
