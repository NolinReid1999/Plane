import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 1. 成熟 AVFoundation 视频播放状态模型

@MainActor
final class VideoPlayerModel: ObservableObject {
    @Published private(set) var player: AVPlayer? = nil

    @Published private(set) var currentURL: URL?
    @Published var isPlaying: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var volume: Float = 1.0 {
        didSet {
            player?.volume = isMuted ? 0 : volume
        }
    }
    @Published var isMuted: Bool = false {
        didSet {
            player?.isMuted = isMuted
            player?.volume = isMuted ? 0 : volume
        }
    }
    @Published var playbackRate: Float = 1.0 {
        didSet {
            if isPlaying {
                player?.rate = playbackRate
            }
        }
    }
    @Published var isLooping: Bool = true
    @Published var isBuffering: Bool = false
    @Published var naturalSize: CGSize = .zero
    @Published var loadErrorMessage: String? = nil

    nonisolated(unsafe) private var timeObserverToken: Any?
    nonisolated(unsafe) private weak var observedPlayer: AVPlayer?
    nonisolated(unsafe) private var statusObservation: NSKeyValueObservation?
    nonisolated(unsafe) private var itemDurationObservation: NSKeyValueObservation?
    nonisolated(unsafe) private var itemStatusObservation: NSKeyValueObservation?
    nonisolated(unsafe) private var endObserver: NSObjectProtocol?
    nonisolated(unsafe) private var failedEndObserver: NSObjectProtocol?
    private var naturalSizeTask: Task<Void, Never>?
    @Published private(set) var isScrubbing: Bool = false

    init() {
        // 按需初始化：不在启动时提前创建 AVPlayer（避免常驻占用 ~10MB caulk 音频缓冲与 FigPlayer 管线）
    }

    deinit {
        naturalSizeTask?.cancel()
        if let token = timeObserverToken, let av = observedPlayer {
            av.removeTimeObserver(token)
        }
        statusObservation?.invalidate()
        itemDurationObservation?.invalidate()
        itemStatusObservation?.invalidate()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let failedEndObserver {
            NotificationCenter.default.removeObserver(failedEndObserver)
        }
    }

    private func ensurePlayer() -> AVPlayer {
        if let existing = player {
            return existing
        }
        let av = AVPlayer()
        av.volume = isMuted ? 0 : volume
        av.isMuted = isMuted
        self.player = av
        self.observedPlayer = av
        setupPlayerObservers(for: av)
        return av
    }

    private func teardownPlayerObservers() {
        if let token = timeObserverToken, let av = observedPlayer ?? player {
            av.removeTimeObserver(token)
        }
        timeObserverToken = nil
        observedPlayer = nil
        statusObservation?.invalidate()
        statusObservation = nil
        itemDurationObservation?.invalidate()
        itemDurationObservation = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failedEndObserver {
            NotificationCenter.default.removeObserver(failedEndObserver)
            self.failedEndObserver = nil
        }
    }

    private func setupPlayerObservers(for av: AVPlayer) {
        teardownPlayerObservers()
        timeObserverToken = av.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, !self.isScrubbing else { return }
                let sec = CMTimeGetSeconds(time)
                if sec.isFinite && sec >= 0 {
                    self.currentTime = sec
                }
            }
        }

        statusObservation = av.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] avPlayer, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPlaying = (avPlayer.timeControlStatus == .playing)
                self.isBuffering = (avPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate)
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                guard let self, let av = self.player else { return }
                guard let item = notification.object as? AVPlayerItem,
                      item === av.currentItem else { return }
                if self.isLooping {
                    let expectedItem = item
                    av.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak av] finished in
                        guard finished else { return }
                        Task { @MainActor [weak self, weak av] in
                            guard let self, let av, self.player === av, av.currentItem === expectedItem, self.isLooping else { return }
                            av.playImmediately(atRate: self.playbackRate)
                        }
                    }
                } else {
                    self.isPlaying = false
                }
            }
        }

        failedEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                guard let self, let av = self.player else { return }
                guard let item = notification.object as? AVPlayerItem,
                      item === av.currentItem else { return }
                let err = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                self.isPlaying = false
                self.isBuffering = false
                self.loadErrorMessage = err?.localizedDescription ?? "视频播放失败（文件可能已损坏或格式不受支持）"
            }
        }
    }

    func currentCMTime() -> CMTime {
        player?.currentTime() ?? .zero
    }

    func seek(to time: CMTime) {
        player?.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func load(url: URL, autoPlay: Bool = true) {
        let std = url.standardizedFileURL
        let av = ensurePlayer()
        if currentURL == std, av.currentItem != nil, loadErrorMessage == nil {
            if autoPlay && !isPlaying {
                av.playImmediately(atRate: playbackRate)
            }
            return
        }

        itemDurationObservation?.invalidate()
        itemDurationObservation = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        naturalSizeTask?.cancel()
        naturalSizeTask = nil

        currentURL = std
        currentTime = 0
        duration = 0
        naturalSize = .zero
        isScrubbing = false
        isBuffering = false
        loadErrorMessage = nil

        let asset = AVURLAsset(url: std)
        let item = AVPlayerItem(asset: asset)
        av.replaceCurrentItem(with: item)
        av.volume = isMuted ? 0 : volume
        av.isMuted = isMuted

        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] it, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player?.currentItem === it else { return }
                if it.status == .failed {
                    self.isPlaying = false
                    self.isBuffering = false
                    let detail = it.error?.localizedDescription
                    self.loadErrorMessage = detail?.isEmpty == false
                        ? "无法播放该视频：\(detail!)"
                        : "无法解码或播放该视频（文件可能已损坏、为空或格式不受支持）"
                } else if it.status == .readyToPlay {
                    self.loadErrorMessage = nil
                }
            }
        }

        itemDurationObservation = item.observe(\.duration, options: [.initial, .new]) { [weak self] it, _ in
            let sec = CMTimeGetSeconds(it.duration)
            if sec.isFinite && sec > 0 {
                Task { @MainActor [weak self] in
                    guard let self, self.player?.currentItem === it else { return }
                    self.duration = sec
                }
            }
        }

        naturalSizeTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard !Task.isCancelled else { return }
            let tracks = try? await asset.loadTracks(withMediaType: .video)
            guard !Task.isCancelled else { return }
            if let track = tracks?.first {
                let nat = (try? await track.load(.naturalSize)) ?? .zero
                let xf = (try? await track.load(.preferredTransform)) ?? .identity
                guard !Task.isCancelled else { return }
                let transformed = nat.applying(xf)
                let size = CGSize(width: abs(transformed.width), height: abs(transformed.height))
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, self.currentURL == std else { return }
                    self.naturalSize = size
                }
            }
        }

        if autoPlay {
            av.playImmediately(atRate: playbackRate)
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func stopAndRelease() {
        naturalSizeTask?.cancel()
        naturalSizeTask = nil
        player?.pause()
        teardownPlayerObservers()
        player?.replaceCurrentItem(with: nil)
        player = nil
        currentURL = nil
        currentTime = 0
        duration = 0
        naturalSize = .zero
        isPlaying = false
        isBuffering = false
        isScrubbing = false
        loadErrorMessage = nil
    }

    func togglePlayPause() {
        guard let av = player else { return }
        if isPlaying {
            av.pause()
        } else {
            if duration > 0 && currentTime >= duration - 0.1 {
                av.seek(to: .zero)
            }
            av.playImmediately(atRate: playbackRate)
        }
    }

    func beginScrubbing() {
        isScrubbing = true
    }

    func scrub(to seconds: Double) {
        let clamped = max(0, min(duration > 0 ? duration : seconds, seconds))
        currentTime = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player?.seek(to: target, toleranceBefore: CMTime(seconds: 0.05, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.05, preferredTimescale: 600))
    }

    func endScrubbing(to seconds: Double) {
        let clamped = max(0, min(duration > 0 ? duration : seconds, seconds))
        currentTime = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        if let av = player {
            av.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isScrubbing = false
                }
            }
        } else {
            isScrubbing = false
        }
    }

    func skip(by delta: Double) {
        guard duration > 0 else { return }
        let target = max(0, min(duration, currentTime + delta))
        scrub(to: target)
    }

    func stepFrame(forward: Bool) {
        player?.pause()
        player?.currentItem?.step(byCount: forward ? 1 : -1)
    }

    func captureCurrentFrameCGImage() async -> CGImage? {
        guard let av = player, let asset = av.currentItem?.asset else { return nil }
        let atTime = av.currentTime()
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        return try? await withCheckedThrowingContinuation { cont in
            gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: atTime)]) { _, image, _, _, error in
                if let image {
                    cont.resume(returning: image)
                } else {
                    cont.resume(throwing: error ?? NSError(domain: "LiteViewVideo", code: -1))
                }
            }
        }
    }

    static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(floor(seconds))
        let hrs = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - 2. AVPlayerLayer AppKit 画布桥接

private struct AVPlayerLayerSurface: NSViewRepresentable {
    let player: AVPlayer?
    let seekStepSeconds: Double
    let onTogglePlayPause: () -> Void
    let onSkipSeconds: (Double) -> Void
    let onPreviousMedia: () -> Void
    let onNextMedia: () -> Void
    let onUserActivity: () -> Void
    let onBuildContextMenu: () -> NSMenu
    var onHostWindowChange: ((NSWindow?) -> Void)? = nil

    func makeNSView(context: Context) -> PlayerSurfaceNSView {
        let view = PlayerSurfaceNSView()
        view.playerLayer.player = player
        view.seekStepSeconds = seekStepSeconds
        view.onTogglePlayPause = onTogglePlayPause
        view.onSkipSeconds = onSkipSeconds
        view.onPreviousMedia = onPreviousMedia
        view.onNextMedia = onNextMedia
        view.onUserActivity = onUserActivity
        view.onBuildContextMenu = onBuildContextMenu
        view.onHostWindowChange = onHostWindowChange
        return view
    }

    func updateNSView(_ nsView: PlayerSurfaceNSView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
        nsView.seekStepSeconds = seekStepSeconds
        nsView.onTogglePlayPause = onTogglePlayPause
        nsView.onSkipSeconds = onSkipSeconds
        nsView.onPreviousMedia = onPreviousMedia
        nsView.onNextMedia = onNextMedia
        nsView.onUserActivity = onUserActivity
        nsView.onBuildContextMenu = onBuildContextMenu
        nsView.onHostWindowChange = onHostWindowChange
        if let win = nsView.window {
            onHostWindowChange?(win)
        }
    }

    static func dismantleNSView(_ nsView: PlayerSurfaceNSView, coordinator: ()) {
        nsView.playerLayer.player = nil
    }
}

final class PlayerSurfaceNSView: NSView {
    let playerLayer = AVPlayerLayer()
    var seekStepSeconds: Double = 5.0
    var onTogglePlayPause: (() -> Void)?
    var onSkipSeconds: ((Double) -> Void)?
    var onPreviousMedia: (() -> Void)?
    var onNextMedia: (() -> Void)?
    var onUserActivity: (() -> Void)?
    var onBuildContextMenu: (() -> NSMenu)?
    var onHostWindowChange: ((NSWindow?) -> Void)?

    private var trackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onHostWindowChange?(window)
        guard let win = window else { return }
        DispatchQueue.main.async { [weak self, weak win] in
            guard let self, let win, self.window === win, !self.isHiddenOrHasHiddenAncestor else { return }
            if !(win.firstResponder is NSTextView || win.firstResponder is NSTextField) {
                win.makeFirstResponder(self)
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds.insetBy(dx: 14, dy: 14)
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        onUserActivity?()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onUserActivity?()
        if event.clickCount == 2 {
            onTogglePlayPause?()
        }
    }

    override func keyDown(with event: NSEvent) {
        onUserActivity?()
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let hasCmdOrCtrl = flags.contains(.command) || flags.contains(.control)
        switch event.keyCode {
        case 49: // Space
            guard !hasCmdOrCtrl else {
                super.keyDown(with: event)
                return
            }
            onTogglePlayPause?()
        case 123: // Left
            if flags.contains(.option) && !hasCmdOrCtrl {
                onSkipSeconds?(-seekStepSeconds)
            } else if !hasCmdOrCtrl {
                onPreviousMedia?()
            } else {
                super.keyDown(with: event)
            }
        case 124: // Right
            if flags.contains(.option) && !hasCmdOrCtrl {
                onSkipSeconds?(seekStepSeconds)
            } else if !hasCmdOrCtrl {
                onNextMedia?()
            } else {
                super.keyDown(with: event)
            }
        default:
            guard !hasCmdOrCtrl else {
                super.keyDown(with: event)
                return
            }
            if event.charactersIgnoringModifiers?.lowercased() == "j" {
                onSkipSeconds?(-seekStepSeconds)
            } else if event.charactersIgnoringModifiers?.lowercased() == "l" {
                onSkipSeconds?(seekStepSeconds)
            } else if event.charactersIgnoringModifiers?.lowercased() == "k" {
                onTogglePlayPause?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        onBuildContextMenu?()
    }
}

// MARK: - 3. 现代 Liquid Glass 悬浮视频播放视图

private final class WeakVideoHostWindowBox: ObservableObject {
    weak var window: NSWindow?
}

struct VideoCanvasView: View {
    @ObservedObject var playerModel: VideoPlayerModel
    let bottomSafeInset: CGFloat
    var isHoveringHUDZone: Bool = false
    var isBottomBarVisible: Bool = false
    var isBottomBarPinned: Bool = false
    let seekStepSeconds: Double
    let controlsHideDelay: Double
    let onPreviousMedia: () -> Void
    let onNextMedia: () -> Void
    let onCaptureFrame: (CGImage) -> Void
    var onCaptureFrameFailed: (() -> Void)? = nil
    var onEnterVideoEdit: (() -> Void)? = nil
    var onDropURLs: (([URL]) -> Void)? = nil

    @State private var isHoveringControls: Bool = false
    @State private var isWindowFullScreen: Bool = false
    @State private var isRecentlyActive: Bool = false
    @State private var controlsHideTask: Task<Void, Never>? = nil
    @StateObject private var hostWindowBox = WeakVideoHostWindowBox()

    private var shouldShowHUD: Bool {
        isHoveringHUDZone || isHoveringControls || isBottomBarVisible || isBottomBarPinned || playerModel.isScrubbing || isRecentlyActive
    }

    private func triggerUserActivity() {
        if !isRecentlyActive {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                isRecentlyActive = true
            }
        }
        controlsHideTask?.cancel()
        let delay = max(0.5, controlsHideDelay)
        controlsHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if !isHoveringControls && !playerModel.isScrubbing {
                withAnimation(.easeOut(duration: 0.24)) {
                    isRecentlyActive = false
                }
            }
        }
    }

    private func activeHostWindow() -> NSWindow? {
        if let own = hostWindowBox.window { return own }
        if let key = NSApp.keyWindow, !(key is NSPanel) { return key }
        if let main = NSApp.mainWindow, !(main is NSPanel) { return main }
        return NSApp.windows.first { $0.isVisible && !($0 is NSPanel) }
    }

    private func syncFullScreenState() {
        isWindowFullScreen = activeHostWindow()?.styleMask.contains(.fullScreen) ?? false
    }

    private func toggleWindowFullScreen() {
        activeHostWindow()?.toggleFullScreen(nil)
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        guard let onDropURLs else { return false }
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in fileProviders {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                } else if let url = item as? URL {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty {
                onDropURLs(urls)
            }
        }
        return true
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            AVPlayerLayerSurface(
                player: playerModel.player,
                seekStepSeconds: seekStepSeconds,
                onTogglePlayPause: { playerModel.togglePlayPause() },
                onSkipSeconds: { playerModel.skip(by: $0) },
                onPreviousMedia: onPreviousMedia,
                onNextMedia: onNextMedia,
                onUserActivity: { triggerUserActivity() },
                onBuildContextMenu: { buildVideoContextMenu() },
                onHostWindowChange: { win in
                    if hostWindowBox.window !== win {
                        hostWindowBox.window = win
                        syncFullScreenState()
                    }
                }
            )
            .ignoresSafeArea()

            if let errMsg = playerModel.loadErrorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "video.slash")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(errMsg)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            } else if playerModel.isBuffering {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
            }

            transportHUD
                .padding(.horizontal, 24)
                .padding(.bottom, bottomSafeInset + 18)
                .opacity(shouldShowHUD ? 1.0 : 0.0)
                .offset(y: shouldShowHUD ? 0 : 12)
                .allowsHitTesting(shouldShowHUD)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDroppedProviders(providers)
        }
        .onAppear {
            syncFullScreenState()
            triggerUserActivity()
        }
        .onDisappear {
            controlsHideTask?.cancel()
            controlsHideTask = nil
            isRecentlyActive = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard let noteWin = note.object as? NSWindow, noteWin === activeHostWindow() else { return }
            syncFullScreenState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            guard let noteWin = note.object as? NSWindow, noteWin === activeHostWindow() else { return }
            syncFullScreenState()
        }
    }

    private var transportHUD: some View {
        VStack(spacing: 8) {
            // 进度时间轴
            HStack(spacing: 10) {
                Text(VideoPlayerModel.formatTime(playerModel.currentTime))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 46, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { playerModel.currentTime },
                        set: { playerModel.scrub(to: $0) }
                    ),
                    in: 0...max(0.1, playerModel.duration),
                    onEditingChanged: { editing in
                        if editing {
                            playerModel.beginScrubbing()
                        } else {
                            playerModel.endScrubbing(to: playerModel.currentTime)
                        }
                    }
                )
                .controlSize(.small)

                Text(VideoPlayerModel.formatTime(playerModel.duration))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 46, alignment: .leading)
            }

            // 居中：[上一个 | 播放/暂停 | 下一个]
            // 左侧（从中心向左）：前进5S -> 后退5S -> 循环 -> 截图  （即 L→R：截图 | 循环 | 后退5S | 前进5S）
            // 右侧（从中心向右）：倍速 -> 音量
            let stepSec = Int(seekStepSeconds.rounded())
            ZStack {
                HStack(spacing: 6) {
                    Button {
                        onPreviousMedia()
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help("上一个媒体")

                    Button {
                        playerModel.togglePlayPause()
                    } label: {
                        Image(systemName: playerModel.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17.5, weight: .semibold))
                            .frame(width: 34, height: 30)
                    }
                    .buttonStyle(.plain)
                    .help("播放 / 暂停 (Space)")

                    Button {
                        onNextMedia()
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help("下一个媒体")
                }

                HStack {
                    HStack(spacing: 4) {
                        Button {
                            Task {
                                if let cg = await playerModel.captureCurrentFrameCGImage() {
                                    onCaptureFrame(cg)
                                } else {
                                    onCaptureFrameFailed?()
                                }
                            }
                        } label: {
                            Image(systemName: "camera.aperture")
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.plain)
                        .help("截取当前画面")

                        Button {
                            playerModel.isLooping.toggle()
                        } label: {
                            Image(systemName: "repeat")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(playerModel.isLooping ? Color.accentColor : Color.secondary)
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.plain)
                        .help(playerModel.isLooping ? "已开启循环播放" : "开启循环播放")

                        Button {
                            playerModel.skip(by: -seekStepSeconds)
                        } label: {
                            Image(systemName: [5, 10, 15, 30].contains(stepSec) ? "gobackward.\(stepSec)" : "gobackward")
                                .font(.system(size: 14, weight: .medium))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .help("后退 \(stepSec) 秒 (J 或 ⌥←)")

                        Button {
                            playerModel.skip(by: seekStepSeconds)
                        } label: {
                            Image(systemName: [5, 10, 15, 30].contains(stepSec) ? "goforward.\(stepSec)" : "goforward")
                                .font(.system(size: 14, weight: .medium))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .help("前进 \(stepSec) 秒 (L 或 ⌥→)")
                    }

                    Spacer(minLength: 0)

                    HStack(spacing: 8) {
                        Button {
                            toggleWindowFullScreen()
                        } label: {
                            Image(systemName: isWindowFullScreen
                                  ? "arrow.down.right.and.arrow.up.left"
                                  : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.plain)
                        .help(isWindowFullScreen ? "退出全屏" : "全屏播放")

                        Menu {
                            ForEach([Float(0.5), 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                                Button {
                                    playerModel.playbackRate = rate
                                } label: {
                                    HStack {
                                        Text(String(format: "%.2gx", rate))
                                        if abs(playerModel.playbackRate - rate) < 0.01 {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            Text(String(format: "%.2gx", playerModel.playbackRate))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 7)
                                .frame(height: 24)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
                        }
                        .menuStyle(.borderlessButton)
                        .help("播放倍速")

                        HStack(spacing: 4) {
                            Button {
                                if playerModel.isMuted || playerModel.volume <= 0.01 {
                                    if playerModel.volume <= 0.01 {
                                        playerModel.volume = 0.5
                                    }
                                    playerModel.isMuted = false
                                } else {
                                    playerModel.isMuted = true
                                }
                            } label: {
                                Image(systemName: playerModel.isMuted || playerModel.volume <= 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .frame(width: 22, height: 24)
                            }
                            .buttonStyle(.plain)
                            .help(playerModel.isMuted ? "取消静音" : "静音")

                            Slider(
                                value: Binding(
                                    get: { Double(playerModel.isMuted ? 0 : playerModel.volume) },
                                    set: { val in
                                        playerModel.isMuted = (val <= 0.005)
                                        playerModel.volume = Float(val)
                                    }
                                ),
                                in: 0...1
                            )
                            .controlSize(.mini)
                            .frame(width: 58)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: 600)
        .blocksWindowDrag()
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .onHover { hovering in
            withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                isHoveringControls = hovering
            }
        }
    }

    private func buildVideoContextMenu() -> NSMenu {
        let menu = NSMenu()
        if let onEnterVideoEdit {
            let editItem = NSMenuItem(title: "视频编辑（剪辑 / 运镜 / 变速 / 背景）", action: nil, keyEquivalent: "")
            editItem.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
            editItem.representedObject = BlockAction { onEnterVideoEdit() }
            editItem.target = MenuActionDispatcher.shared
            editItem.action = #selector(MenuActionDispatcher.perform(_:))
            menu.addItem(editItem)
            menu.addItem(.separator())
        }

        let playItem = NSMenuItem(title: playerModel.isPlaying ? "暂停" : "播放", action: #selector(MenuActionDispatcher.perform(_:)), keyEquivalent: "")
        playItem.image = NSImage(systemSymbolName: playerModel.isPlaying ? "pause.fill" : "play.fill", accessibilityDescription: nil)
        playItem.representedObject = BlockAction { playerModel.togglePlayPause() }
        playItem.target = MenuActionDispatcher.shared
        menu.addItem(playItem)

        let muteItem = NSMenuItem(title: playerModel.isMuted ? "取消静音" : "静音", action: #selector(MenuActionDispatcher.perform(_:)), keyEquivalent: "")
        muteItem.image = NSImage(systemSymbolName: playerModel.isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill", accessibilityDescription: nil)
        muteItem.representedObject = BlockAction { playerModel.isMuted.toggle() }
        muteItem.target = MenuActionDispatcher.shared
        menu.addItem(muteItem)

        let capItem = NSMenuItem(title: "截取当前画面", action: #selector(MenuActionDispatcher.perform(_:)), keyEquivalent: "")
        capItem.image = NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: nil)
        capItem.representedObject = BlockAction {
            Task { @MainActor in
                if let cg = await playerModel.captureCurrentFrameCGImage() {
                    onCaptureFrame(cg)
                } else {
                    onCaptureFrameFailed?()
                }
            }
        }
        capItem.target = MenuActionDispatcher.shared
        menu.addItem(capItem)

        if let url = playerModel.currentURL {
            menu.addItem(.separator())
            let finderItem = NSMenuItem(title: "在访达中显示", action: #selector(MenuActionDispatcher.perform(_:)), keyEquivalent: "")
            finderItem.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            finderItem.representedObject = BlockAction { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            finderItem.target = MenuActionDispatcher.shared
            menu.addItem(finderItem)
        }
        return menu
    }
}

private final class BlockAction: NSObject {
    let block: () -> Void
    init(_ block: @escaping () -> Void) { self.block = block }
}

private final class MenuActionDispatcher: NSObject {
    static let shared = MenuActionDispatcher()
    @objc func perform(_ sender: NSMenuItem) {
        (sender.representedObject as? BlockAction)?.block()
    }
}
