import Foundation

/// 啟動器設定。對應 Windows 版的 community-v34/launcher.config.xml，
/// 只保留 Mac 第一版用得到的欄位。所有欄位都有預設值，JSON 裡可以只寫想改的。
struct LauncherConfig {
    // ---- Codex 位置 ----
    /// 2026-07 起 Codex 桌面版併入 ChatGPT 桌面版（/Applications/ChatGPT.app）。
    /// 留空 = 自動尋找；填路徑則優先用這個 App。
    var codexAppPath = ""
    /// 合併後的 ChatGPT.app 沿用舊 Codex 的 bundle id（依第三方資料，尚未在你的 Mac 上確認）。
    /// 舊的獨立 ChatGPT（ChatGPT Classic）bundle id 不同，所以先用 bundle id 找最準。
    var codexBundleIdentifier = "com.openai.codex"
    /// 傳給 Codex 的額外命令列參數（預設不傳）。
    var codexArguments: [String] = []

    // ---- 影片（路徑相對於媒體資料夾，與 Windows Release ZIP 內的路徑相同）----
    /// 單段影片模式用的 8 秒影片（Windows 的 videoFile）。
    var videoFile = "output/codex-startup-2k-144fps-crf16.mp4"
    /// 三段式「活的」開場：開場 → 待機循環（等 Codex 準備好）→ 收尾。
    var startupIntroFile = "output/versions/startup-living-v6/startup-intro.mp4"
    var startupIdleFile = "output/versions/startup-living-v6/startup-idle.mp4"
    var startupFinaleFile = "output/versions/startup-living-v6/startup-finale.mp4"
    /// 三段影片都在時優先用三段式；設 false 強制用單段影片。
    var preferLivingFilm = true

    // ---- 時間（數值沿用 Windows 版 launcher.config.xml）----
    var handoffAtSeconds = 7.60          // 單段模式：播到這裡開始交接
    var handoffFadeSeconds = 1.10        // 動畫視窗淡出秒數
    var handoffWaitSeconds = 6.0         // 單段模式：到交接點時 Codex 還沒好，最多再等幾秒
    var finaleImpactSeconds = 2.6527777777777777  // 三段模式：收尾片段播到這裡開始交接
    var minimumIdleSeconds = 8.0         // 三段模式：從啟動算起至少播這麼久才進收尾（Windows 為 8 秒）
    var readyStableSeconds = 1.0         // 【猜測】Codex 視窗出現後再穩定多久才算準備好
    var startupReadyTimeoutSeconds = 90.0
    var respectReducedMotion = true      // 系統開啟「減少動態效果」時跳過動畫

    static func load() -> LauncherConfig {
        var config = LauncherConfig()
        var sources: [URL] = []
        if let bundled = Bundle.main.url(forResource: "launcher", withExtension: "json") {
            sources.append(bundled)
        }
        sources.append(Paths.supportDirectory.appendingPathComponent("launcher.json"))
        for url in sources where FileManager.default.fileExists(atPath: url.path) {
            do {
                let data = try Data(contentsOf: url)
                guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    Log.write("設定檔不是 JSON 物件，略過：\(url.path)")
                    continue
                }
                config.apply(dict)
                Log.write("已讀取設定：\(url.path)")
            } catch {
                Log.write("設定檔讀取失敗，略過：\(url.path)：\(error.localizedDescription)")
            }
        }
        return config
    }

    private mutating func apply(_ d: [String: Any]) {
        func str(_ k: String) -> String? { d[k] as? String }
        func num(_ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        func bool(_ k: String) -> Bool? { (d[k] as? NSNumber)?.boolValue }

        if let v = str("codexAppPath") { codexAppPath = v }
        if let v = str("codexBundleIdentifier") { codexBundleIdentifier = v }
        if let v = d["codexArguments"] as? [String] { codexArguments = v }
        if let v = str("videoFile") { videoFile = v }
        if let v = str("startupIntroFile") { startupIntroFile = v }
        if let v = str("startupIdleFile") { startupIdleFile = v }
        if let v = str("startupFinaleFile") { startupFinaleFile = v }
        if let v = bool("preferLivingFilm") { preferLivingFilm = v }
        if let v = num("handoffAtSeconds") { handoffAtSeconds = v }
        if let v = num("handoffFadeSeconds") { handoffFadeSeconds = v }
        if let v = num("handoffWaitSeconds") { handoffWaitSeconds = v }
        if let v = num("finaleImpactSeconds") { finaleImpactSeconds = v }
        if let v = num("minimumIdleSeconds") { minimumIdleSeconds = v }
        if let v = num("readyStableSeconds") { readyStableSeconds = v }
        if let v = num("startupReadyTimeoutSeconds") { startupReadyTimeoutSeconds = v }
        if let v = bool("respectReducedMotion") { respectReducedMotion = v }
    }
}

enum Paths {
    /// 使用者自行放影片與覆寫設定的位置：~/Library/Application Support/CodexDragonLauncher/
    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CodexDragonLauncher", isDirectory: true)
    }

    /// 使用者放影片的資料夾（不必重新打包 App 就能換影片）。
    static var userMediaDirectory: URL {
        supportDirectory.appendingPathComponent("media", isDirectory: true)
    }

    /// 依序尋找媒體檔：1) App 內 Contents/Resources/media  2) ~/Library/Application Support/CodexDragonLauncher/media
    static var mediaRoots: [URL] {
        var roots: [URL] = []
        if let res = Bundle.main.resourceURL {
            roots.append(res.appendingPathComponent("media", isDirectory: true))
        }
        roots.append(userMediaDirectory)
        return roots
    }

    static func media(_ relative: String) -> URL? {
        for root in mediaRoots {
            let url = root.appendingPathComponent(relative)
            if FileManager.default.isReadableFile(atPath: url.path) { return url }
        }
        return nil
    }
}
