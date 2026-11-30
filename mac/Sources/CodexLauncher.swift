import AppKit
import CoreGraphics

/// 負責找到並啟動 ChatGPT.app（2026-07 起 Codex 桌面版已併入 ChatGPT 桌面版），以及判斷 Codex 的主視窗是否已出現。
///
/// 和 Windows 版的差異：Windows 版會做 MSIX 身分驗證、CDP 管道與 Win32 視窗交接；
/// Mac 第一版只用 NSWorkspace 一般方式開啟 Codex，不注入任何東西。
@MainActor
final class CodexLauncher {
    enum State { case idle, launching, launched, failed(String) }

    private let config: LauncherConfig
    private(set) var state: State = .idle
    private(set) var app: NSRunningApplication?
    private(set) var appURL: URL?

    init(config: LauncherConfig) {
        self.config = config
    }

    var isFinishedLaunching: Bool {
        switch state {
        case .launched, .failed: return true
        default: return false
        }
    }

    /// 尋找順序：設定的路徑 → bundle id（合併後的 ChatGPT.app）→ 常見路徑。
    func resolveAppURL() -> URL? {
        let fm = FileManager.default
        if !config.codexAppPath.isEmpty, fm.fileExists(atPath: config.codexAppPath) {
            return URL(fileURLWithPath: config.codexAppPath)
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: config.codexBundleIdentifier) {
            return url
        }
        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            "/Applications/ChatGPT.app", "\(home)/Applications/ChatGPT.app",
            "/Applications/Codex.app", "\(home)/Applications/Codex.app",
        ]
        for path in candidates where fm.fileExists(atPath: path) {
            let id = Bundle(path: path)?.bundleIdentifier ?? "?"
            Log.write("用路徑找到 \(path)（bundle id \(id)）")
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// 在背景啟動 Codex（不搶前景），讓它在動畫後面載入。
    func launchInBackground(completion: @escaping @MainActor (Bool) -> Void) {
        guard let url = resolveAppURL() else {
            state = .failed("找不到 ChatGPT.app（含 Codex）")
            Log.write("找不到 ChatGPT.app / Codex.app（bundle id \(config.codexBundleIdentifier)）")
            completion(false)
            return
        }
        appURL = url
        state = .launching
        Log.write("啟動 ChatGPT（Codex）：\(url.path)")

        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.addsToRecentItems = false
        cfg.arguments = config.codexArguments

        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { running, error in
            Task { @MainActor in
                if let error {
                    self.state = .failed(error.localizedDescription)
                    Log.write("Codex 啟動失敗：\(error.localizedDescription)")
                    completion(false)
                    return
                }
                self.app = running
                self.state = .launched
                let bid = running?.bundleIdentifier ?? "?"
                Log.write("Codex 已啟動 pid=\(running?.processIdentifier ?? -1) bundleId=\(bid)")
                if bid != self.config.codexBundleIdentifier {
                    Log.write("提醒：實際 bundle id 與設定不同（設定為 \(self.config.codexBundleIdentifier)）。這只影響找 App，不影響播放。")
                }
                completion(true)
            }
        }
    }

    /// Codex 是否已有一個看得見、夠大的一般視窗（layer 0）。
    /// 只讀視窗的擁有者與大小，不需要「螢幕錄製」權限。
    var hasMainWindow: Bool {
        guard let pid = app?.processIdentifier, app?.isTerminated == false else { return false }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid else { continue }
            guard (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 else { continue }
            guard let b = w[kCGWindowBounds as String] as? [String: Any],
                  let width = (b["Width"] as? NSNumber)?.doubleValue,
                  let height = (b["Height"] as? NSNumber)?.doubleValue else { continue }
            if width >= 400 && height >= 300 { return true }
        }
        return false
    }

    /// 把 Codex 帶到前景。再次呼叫 openApplication 比 NSRunningApplication.activate
    /// 在 macOS 14 以後的「協作式啟用」規則下更可靠。
    func bringToFront() {
        guard let url = appURL else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        cfg.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, error in
            if let error { Log.write("把 Codex 帶到前景失敗：\(error.localizedDescription)") }
        }
        app?.unhide()
    }
}
