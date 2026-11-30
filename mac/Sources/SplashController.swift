import AppKit
import AVFoundation

// MARK: - 視窗與檢視

/// 無邊框視窗預設不能成為 key window，覆寫後才收得到 ESC。
final class SplashWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// 接收 ESC / Enter / 空白鍵（與 Windows 版相同的三個跳過鍵）。
final class SplashRootView: NSView {
    var onSkipKey: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53, 36, 76, 49: onSkipKey?()   // Esc, Return, 數字鍵盤 Enter, Space
        default: super.keyDown(with: event)
        }
    }
}

/// 右上角 ×。acceptsFirstMouse 讓 App 不在前景時第一下也能按到。
final class SkipButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - 一段影片

/// 一段影片 = 一個 AVPlayer + 一個 AVPlayerLayer。待機片段用 AVPlayerLooper 無縫循環。
@MainActor
final class VideoSlot {
    let role: String
    let player: AVPlayer
    let layer: AVPlayerLayer
    let item: AVPlayerItem
    private var looper: AVPlayerLooper?

    init(url: URL, role: String, loop: Bool, container: CALayer) {
        let template = AVPlayerItem(url: url)
        let newPlayer: AVPlayer
        var newLooper: AVPlayerLooper?
        if loop {
            let queue = AVQueuePlayer()
            newLooper = AVPlayerLooper(player: queue, templateItem: template)
            newPlayer = queue
        } else {
            newPlayer = AVPlayer(playerItem: template)
            newPlayer.actionAtItemEnd = .pause
        }
        newPlayer.isMuted = true                       // Windows 版也是靜音播放
        newPlayer.automaticallyWaitsToMinimizeStalling = false

        let newLayer = AVPlayerLayer(player: newPlayer)
        newLayer.videoGravity = .resizeAspect          // 對應 WPF Stretch.Uniform
        newLayer.backgroundColor = NSColor.black.cgColor
        newLayer.frame = container.bounds
        newLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        newLayer.opacity = 0
        container.addSublayer(newLayer)

        self.role = role
        self.item = template
        self.player = newPlayer
        self.layer = newLayer
        self.looper = newLooper
    }

    var seconds: Double {
        let t = player.currentTime().seconds
        return t.isFinite ? t : 0
    }

    var duration: Double {
        // 循環片段實際播放的是 looper 複製出來的 item，所以先看 currentItem。
        let d = (player.currentItem ?? item).duration.seconds
        return d.isFinite ? d : 0
    }

    var isReady: Bool {
        if let looper { return looper.status == .ready || player.currentItem?.status == .readyToPlay }
        return item.status == .readyToPlay
    }

    var failed: Bool {
        if let looper, looper.status == .failed { return true }
        return item.status == .failed || player.currentItem?.status == .failed
    }

    var errorText: String {
        (player.currentItem?.error ?? item.error)?.localizedDescription ?? "未知錯誤"
    }

    func tearDown() {
        player.pause()
        looper?.disableLooping()
        layer.removeFromSuperlayer()
        layer.player = nil
    }
}

// MARK: - 主控制器

/// 對應 Windows 版 FilmSplashV2.cs 的 FilmSplash + LivingFilmPlayback，簡化為：
///
///   三段模式：開場(intro) → 待機循環(idle，等 Codex 視窗出現) → 收尾(finale) → 淡出交給 Codex
///   單段模式：播 8 秒影片 → 到 handoffAtSeconds 時淡出交給 Codex
///
/// 沒有移植的部分：衝擊波紋 PulseReveal、文字排版 TerminalTypography、
/// 鍵盤守衛、動態壁紙（需要 CDP，另案處理）。
@MainActor
final class SplashController: NSObject {
    enum Media {
        case living(intro: URL, idle: URL, finale: URL)
        case single(URL)
    }

    private enum Phase: String { case intro, idle, finale, single, holding, handoff, done }

    private let config: LauncherConfig
    private let launcher: CodexLauncher
    private let media: Media
    private let onFinished: () -> Void

    private var window: SplashWindow!
    private var videoContainer: NSView!
    private var tickTimer: Timer?
    private let startedAt = Date()
    private var phase: Phase = .intro
    private var readySince: Date?
    private var holdingSince: Date?
    private var lastActivateAt = Date.distantPast

    private var intro: VideoSlot?
    private var idle: VideoSlot?
    private var finale: VideoSlot?
    private var single: VideoSlot?

    init(config: LauncherConfig, launcher: CodexLauncher, media: Media, onFinished: @escaping () -> Void) {
        self.config = config
        self.launcher = launcher
        self.media = media
        self.onFinished = onFinished
        super.init()
    }

    private var elapsed: Double { Date().timeIntervalSince(startedAt) }

    // MARK: 開始

    func start() {
        buildWindow()
        let container = videoContainer.layer!

        switch media {
        case let .living(introURL, idleURL, finaleURL):
            let a = VideoSlot(url: introURL, role: "intro", loop: false, container: container)
            let b = VideoSlot(url: idleURL, role: "idle", loop: true, container: container)
            let c = VideoSlot(url: finaleURL, role: "finale", loop: false, container: container)
            intro = a; idle = b; finale = c
            a.layer.opacity = 1
            NotificationCenter.default.addObserver(self, selector: #selector(itemEnded(_:)),
                                                   name: .AVPlayerItemDidPlayToEndTime, object: a.item)
            NotificationCenter.default.addObserver(self, selector: #selector(itemEnded(_:)),
                                                   name: .AVPlayerItemDidPlayToEndTime, object: c.item)
            phase = .intro
            a.player.play()
            Log.write("三段模式開始：intro=\(introURL.lastPathComponent)")
        case let .single(url):
            let s = VideoSlot(url: url, role: "single", loop: false, container: container)
            single = s
            s.layer.opacity = 1
            NotificationCenter.default.addObserver(self, selector: #selector(itemEnded(_:)),
                                                   name: .AVPlayerItemDidPlayToEndTime, object: s.item)
            phase = .single
            s.player.play()
            Log.write("單段模式開始：\(url.lastPathComponent)")
        }

        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.contentView)
        NSApp.activate(ignoringOtherApps: true)
        NSCursor.setHiddenUntilMouseMoves(true)

        let timer = Timer(timeInterval: 1.0 / 30.0, target: self, selector: #selector(tick),
                          userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func buildWindow() {
        let screen = NSScreen.main ?? NSScreen.screens.first!
        let frame = screen.frame
        let w = SplashWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.setFrame(frame, display: false)
        // 蓋住選單列與 Dock。【猜測】.screenSaver 層級在所有情境都夠高；若與其他 App 衝突可改 .statusBar。
        w.level = .screenSaver
        w.backgroundColor = .black
        w.isOpaque = true
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.animationBehavior = .none

        let root = SplashRootView(frame: NSRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        root.onSkipKey = { [weak self] in self?.skip(source: "keyboard") }

        let container = NSView(frame: root.bounds)
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        root.addSubview(container)

        let button = SkipButton(frame: NSRect(x: frame.width - 62, y: frame.height - 58, width: 48, height: 48))
        button.autoresizingMask = [.minXMargin, .minYMargin]
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.attributedTitle = NSAttributedString(string: "×", attributes: [
            .font: NSFont.systemFont(ofSize: 28, weight: .light),
            .foregroundColor: NSColor(calibratedRed: 0.68, green: 0.85, blue: 0.90, alpha: 1), // LightBlue
        ])
        button.toolTip = "跳過動畫，繼續啟動 Codex"
        button.target = self
        button.action = #selector(skipButtonPressed)
        root.addSubview(button)

        w.contentView = root
        window = w
        videoContainer = container
    }

    // MARK: 每幀檢查

    @objc private func tick() {
        guard phase != .handoff && phase != .done else { return }

        // Codex 啟動時可能搶走前景，讓 ESC 送不到這裡。交接前把前景拿回來（最多每 0.5 秒一次）。
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           Date().timeIntervalSince(lastActivateAt) > 0.5 {
            lastActivateAt = Date()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }

        if case .failed = launcher.state {
            fail("Codex 無法啟動")
            return
        }

        updateReadiness()

        for slot in [intro, idle, finale, single].compactMap({ $0 }) where slot.failed {
            fail("影片解碼失敗（\(slot.role)）：\(slot.errorText)")
            return
        }

        if elapsed > 10, let first = (intro ?? single), !first.isReady {
            fail("影片 10 秒內沒有準備好")
            return
        }

        switch phase {
        case .intro:
            break // 等 intro 播完的通知
        case .idle:
            tickIdle()
        case .finale:
            if let f = finale, f.seconds >= config.finaleImpactSeconds {
                beginHandoff(reason: "finale 到達交接點 \(String(format: "%.2f", f.seconds))s")
            }
        case .single:
            tickSingle()
        case .holding:
            let waited = Date().timeIntervalSince(holdingSince ?? Date())
            if isCodexReady {
                beginHandoff(reason: "等待後 Codex 就緒")
            } else if waited >= config.handoffWaitSeconds {
                beginHandoff(reason: "等待 \(config.handoffWaitSeconds) 秒仍未偵測到 Codex 視窗，直接交接")
            }
        case .handoff, .done:
            break
        }

        if phase != .handoff && phase != .done && elapsed >= config.startupReadyTimeoutSeconds {
            beginHandoff(reason: "等待 Codex 超過 \(Int(config.startupReadyTimeoutSeconds)) 秒，直接交接")
        }
    }

    private func updateReadiness() {
        if launcher.hasMainWindow {
            if readySince == nil {
                readySince = Date()
                Log.write("偵測到 Codex 主視窗")
            }
        } else {
            readySince = nil
        }
    }

    private var isCodexReady: Bool {
        guard let since = readySince else { return false }
        return Date().timeIntervalSince(since) >= config.readyStableSeconds
    }

    private func tickIdle() {
        guard let idle, let finale else { return }
        guard elapsed >= config.minimumIdleSeconds, isCodexReady, finale.isReady else { return }
        // 待機循環是 4 秒，1.35–1.73 秒是眨眼。眨眼中不切換，等眼睛張開（沿用 Windows 版的 1.25–1.85 保護區間）。
        let p = idle.seconds.truncatingRemainder(dividingBy: max(idle.duration, 0.1))
        if p >= 1.25 && p <= 1.85 { return }
        switchTo(finale, from: idle)
        phase = .finale
        Log.write("進入收尾 finale（待機位置 \(String(format: "%.2f", p))s）")
    }

    private func tickSingle() {
        guard let single else { return }
        let d = single.duration
        let handoffAt = d > 0.1 ? min(config.handoffAtSeconds, d - 0.05) : config.handoffAtSeconds
        guard single.seconds >= handoffAt else { return }
        if isCodexReady {
            beginHandoff(reason: "單段影片到達交接點")
        } else {
            single.player.pause()
            phase = .holding
            holdingSince = Date()
            Log.write("單段影片到交接點但 Codex 未就緒，停在最後畫面等待")
        }
    }

    // MARK: 片段切換

    @objc private func itemEnded(_ note: Notification) {
        guard let ended = note.object as? AVPlayerItem else { return }
        if let intro, ended === intro.item, phase == .intro, let idle {
            switchTo(idle, from: intro)
            phase = .idle
            Log.write("intro 結束，進入待機循環")
        } else if let finale, ended === finale.item, phase == .finale {
            beginHandoff(reason: "finale 播完")
        } else if let single, ended === single.item, phase == .single {
            // 影片比 handoffAtSeconds 短時會走到這裡
            if isCodexReady { beginHandoff(reason: "單段影片播完") }
            else { phase = .holding; holdingSince = Date() }
        }
    }

    /// 新片段從第 0 秒開始播，在上層用 0.12 秒淡入（Windows 版是舊片段 120ms 淡出，視覺相同）。
    private func switchTo(_ next: VideoSlot, from current: VideoSlot) {
        next.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        next.player.play()
        next.layer.removeFromSuperlayer()
        videoContainer.layer?.addSublayer(next.layer)   // 移到最上層

        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        next.layer.opacity = 1
        CATransaction.commit()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard self != nil else { return }
            current.player.pause()
            current.layer.opacity = 0
        }
    }

    // MARK: 交接、跳過、失敗

    private func beginHandoff(reason: String) {
        guard phase != .handoff && phase != .done else { return }
        phase = .handoff
        Log.write("開始交接：\(reason)")
        launcher.bringToFront()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = config.handoffFadeSeconds
            window.animator().alphaValue = 0
        }
        perform(#selector(finish), with: nil, afterDelay: config.handoffFadeSeconds + 0.05)
    }

    @objc private func skipButtonPressed() {
        skip(source: "close-button")
    }

    func skip(source: String) {
        guard phase != .handoff && phase != .done else { return }
        Log.write("使用者跳過動畫（\(source)）")
        phase = .handoff
        stopAllPlayers()
        window.orderOut(nil)
        launcher.bringToFront()
        finish()
    }

    private func fail(_ message: String) {
        guard phase != .handoff && phase != .done else { return }
        Log.write("動畫中止：\(message)")
        phase = .handoff
        stopAllPlayers()
        window.orderOut(nil)
        launcher.bringToFront()
        finish()
    }

    private func stopAllPlayers() {
        for slot in [intro, idle, finale, single].compactMap({ $0 }) { slot.player.pause() }
    }

    @objc private func finish() {
        guard phase != .done else { return }
        phase = .done
        tickTimer?.invalidate()
        tickTimer = nil
        NotificationCenter.default.removeObserver(self)
        for slot in [intro, idle, finale, single].compactMap({ $0 }) { slot.tearDown() }
        intro = nil; idle = nil; finale = nil; single = nil
        window.orderOut(nil)
        Log.write("動畫結束，共 \(String(format: "%.2f", elapsed)) 秒")
        onFinished()
    }
}
