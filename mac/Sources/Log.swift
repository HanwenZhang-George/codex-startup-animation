import Foundation

/// 簡單的檔案日誌：~/Library/Logs/CodexDragonLauncher/launcher.log
/// 每次啟動會覆寫，只保留最近一次的紀錄。
enum Log {
    static let fileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/CodexDragonLauncher", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("launcher.log")
    }()

    private static let start = Date()

    static func reset() {
        try? Data().write(to: fileURL)
    }

    static func write(_ text: String) {
        let t = String(format: "%7.3f", Date().timeIntervalSince(start))
        let line = "[\(t)s] \(text)\n"
        FileHandle.standardError.write(line.data(using: .utf8) ?? Data())
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: fileURL)
        }
    }
}
