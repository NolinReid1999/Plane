import AVFoundation
import AppKit
import SwiftUI

struct LiteVideoEditorView: View {
    @ObservedObject var state: VideoEditorState
    @Binding var isStageExpanded: Bool
    @ObservedObject private var playbackState: VideoEditorPlaybackState

    @State private var currentZoomLevel: CGFloat = 1.0
    @State private var currentZoomCenter: CGPoint = CGPoint(x: 0.5, y: 0.5)
    @State private var keyMonitor: Any?

    init(state: VideoEditorState, isStageExpanded: Binding<Bool> = .constant(false)) {
        self.state = state
        self._isStageExpanded = isStageExpanded
        _playbackState = ObservedObject(wrappedValue: state.playbackState)
    }

    var body: some View {
        ZStack {
            if isStageExpanded {
                ZStack(alignment: .bottom) {
                    previewStage
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    transportBar
                        .padding(.bottom, 20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    // 1. 实时效果画布预览区（支持背景/圆角/阴影/实时运镜动画/对比原片）
                    previewStage
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // 2. 紧凑液态玻璃播控条
                    transportBar

                    // 3. 多轨交互式时间轴 Dock（片段 / 运镜 / 转场 / 变速 / 刻度尺 / 缩放平移）
                    LiteVideoEditorTimelineView(state: state)
                }
                .padding(.horizontal, 14)
            }

            // 编辑器内联提示浮条（如无效插入、音频提示、变速回退）
            if let notice = state.editorNotice, !state.isExporting {
                VStack {
                    Text(notice)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                        .padding(.top, 12)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // 导出进度浮层
            if state.isExporting {
                exportProgressOverlay
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .onAppear {
            updateCamera(at: CMTimeGetSeconds(playbackState.currentTime))
            installKeyMonitor()
        }
        .onDisappear {
            removeKeyMonitor()
        }
        .onReceive(playbackState.$currentTime) { time in
            updateCamera(at: CMTimeGetSeconds(time))
        }
        .onChange(of: state.zoomSegments) { _, _ in
            updateCamera(at: CMTimeGetSeconds(playbackState.currentTime))
        }
        .onChange(of: state.isComparingOriginal) { _, _ in
            updateCamera(at: CMTimeGetSeconds(playbackState.currentTime))
        }
        .onChange(of: state.zoomTransitionDuration) { _, _ in
            updateCamera(at: CMTimeGetSeconds(playbackState.currentTime))
        }
        .onChange(of: state.autoFocusPathRevision) { _, _ in
            updateCamera(at: CMTimeGetSeconds(playbackState.currentTime))
        }
    }

    // MARK: - 1. 实时画布预览区

    private var previewStage: some View {
        GeometryReader { geo in
            let container = geo.size
            let comparing = state.isComparingOriginal
            let effectiveExportSize = state.exportSettings.exportSize(from: state.naturalSize)
            let canvasSize = comparing
                ? state.naturalSize
                : VideoEditorExportLayout.canvasSize(
                    exportSize: effectiveExportSize,
                    backgroundStyle: state.backgroundStyle,
                    padding: state.backgroundPadding
                )
            let safeCanvas = (canvasSize.width > 0 && canvasSize.height > 0) ? canvasSize : CGSize(width: 16, height: 9)
            let compositeSize = VideoEditorExportLayout.aspectFitRect(sourceSize: safeCanvas, in: container).size
            let scaleFactor = safeCanvas.width > 0 ? (compositeSize.width / safeCanvas.width) : 1.0

            let paddingPt = comparing ? 0 : state.backgroundPadding * scaleFactor
            let radiusPt = comparing ? 0 : state.backgroundCornerRadius * scaleFactor
            let shadowIntensity = comparing ? 0 : state.backgroundShadowIntensity

            let innerFrameSize = CGSize(
                width: max(4, compositeSize.width - paddingPt * 2),
                height: max(4, compositeSize.height - paddingPt * 2)
            )
            let fittedVideoRect = VideoEditorExportLayout.aspectFitRect(
                sourceSize: state.naturalSize.width > 0 ? state.naturalSize : CGSize(width: 16, height: 9),
                in: innerFrameSize
            )

            ZStack {
                if state.isGIF {
                    gifPreview(size: fittedVideoRect.size)
                } else {
                    ZStack {
                        // 背景画布
                        if !comparing, state.backgroundStyle != .none {
                            backgroundLayer
                                .frame(width: compositeSize.width, height: compositeSize.height)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        // 视频本体 + 实时硬件运镜缩放 + 转场动画 + 圆角 + 阴影
                        let transFx = activeTransitionEffect(
                            at: CMTimeGetSeconds(playbackState.currentTime),
                            videoWidth: fittedVideoRect.width,
                            comparing: comparing
                        )
                        ZStack {
                            EditorVideoLayerView(
                                player: state.player,
                                zoomLevel: comparing ? 1.0 : currentZoomLevel * transFx.scale,
                                zoomCenter: comparing ? CGPoint(x: 0.5, y: 0.5) : currentZoomCenter,
                                cornerRadius: radiusPt
                            )
                            .opacity(transFx.opacity)
                            .blur(radius: transFx.blur)
                            .offset(x: transFx.offsetX)
                            .frame(width: fittedVideoRect.width, height: fittedVideoRect.height)
                            .clipped()
                            .shadow(
                                color: .black.opacity(Double(shadowIntensity) * 0.55),
                                radius: shadowIntensity * 22 * scaleFactor,
                                x: 0,
                                y: shadowIntensity * 9 * scaleFactor
                            )
                            .overlay(alignment: .topTrailing) {
                                if !comparing, currentZoomLevel > 1.02 {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus.magnifyingglass")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(String(format: "%.1fx", currentZoomLevel))
                                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(.black.opacity(0.6)))
                                    .padding(8)
                                    .allowsHitTesting(false)
                                }
                            }
                            .overlay {
                                // 如果当前在运镜面板且选中手动运镜（且未处于画面编辑面板），支持直接在画面点击/拖拽焦距点
                                if !comparing,
                                   !state.isPictureEditPanelActive,
                                   state.activeTab == .zoom,
                                   let seg = state.selectedZoomSegment,
                                   seg.zoomType == .manual || !state.hasMouseTrackingData {
                                    CanvasFocusOverlay(
                                        center: seg.zoomCenter,
                                        size: fittedVideoRect.size,
                                        onBeginEdit: { state.beginZoomEdit(id: seg.id) },
                                        onChange: { newCenter in
                                            state.updateZoom(id: seg.id, zoomCenter: newCenter)
                                        },
                                        onEndEdit: { state.endZoomEdit(id: seg.id) }
                                    )
                                }
                            }
                        }
                        .frame(width: innerFrameSize.width, height: innerFrameSize.height, alignment: swiftUIAlignment)
                        .padding(paddingPt)
                    }
                    .frame(width: compositeSize.width, height: compositeSize.height)
                    .overlay(alignment: .topLeading) {
                        if comparing {
                            Text("原片对照中")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.accentColor))
                                .padding(10)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func activeTransitionEffect(
        at time: TimeInterval,
        videoWidth: CGFloat,
        comparing: Bool
    ) -> (opacity: Double, blur: CGFloat, offsetX: CGFloat, scale: CGFloat) {
        guard !comparing else { return (1.0, 0, 0, 1.0) }
        var opacity = 1.0
        var blur: CGFloat = 0
        var offsetX: CGFloat = 0
        var scale: CGFloat = 1.0
        for tr in state.transitions where tr.isEnabled {
            let env = tr.envelope(at: time)
            guard env > 0.001 else { continue }
            switch tr.style {
            case .fade:
                opacity *= max(0.08, 1.0 - env * 0.85)
            case .dissolve:
                opacity *= max(0.25, 1.0 - env * 0.65)
                blur += CGFloat(env * 0.012) * max(1, videoWidth)
            case .slideLeft, .slideRight:
                let u = min(max((time - tr.startTime) / max(0.01, tr.duration), 0), 1)
                let dir: CGFloat = tr.style == .slideLeft ? -1.0 : 1.0
                offsetX += u < 0.5
                    ? dir * CGFloat(u * 2.0) * videoWidth * 0.35
                    : -dir * CGFloat((1.0 - u) * 2.0) * videoWidth * 0.35
                opacity *= max(0.35, 1.0 - env * 0.5)
            case .zoomPulse:
                scale *= (1.0 + CGFloat(env) * 0.16)
            }
        }
        return (opacity, blur, offsetX, scale)
    }

    @State private var cachedGIFImage: NSImage? = nil
    @State private var cachedGIFCacheKey: String? = nil
    @State private var hostWindowID: ObjectIdentifier? = nil

    private func currentGIFCacheKey(for url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return "\(url.standardizedFileURL.path)#\(mtime)#\(size)"
    }

    @ViewBuilder
    private func gifPreview(size: CGSize) -> some View {
        let cacheKey = currentGIFCacheKey(for: state.sourceURL)
        let resolvedImage: NSImage? = (cachedGIFCacheKey == cacheKey) ? cachedGIFImage : nil
        Group {
            if let nsImage = resolvedImage {
                GIFAnimatedPreviewRepresentable(image: nsImage)
                    .frame(width: max(40, size.width), height: max(40, size.height))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Text("GIF 预览加载中...")
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: cacheKey) {
            let url = state.sourceURL
            let loaded: NSImage? = await Task.detached(priority: .userInitiated) {
                NSImage(contentsOf: url)
            }.value
            guard !Task.isCancelled else { return }
            cachedGIFCacheKey = cacheKey
            cachedGIFImage = loaded
        }
    }

    @ViewBuilder
    private var backgroundLayer: some View {
        switch state.backgroundStyle {
        case .none:
            Color.clear
        case .gradient(let preset):
            LinearGradient(colors: preset.swiftUIColors, startPoint: .topLeading, endPoint: .bottomTrailing)
        case .solidColor(let codable):
            codable.swiftUIColor
        case .image:
            if let img = state.cachedBackgroundImage {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                Color.black
            }
        case .blurredImage:
            if let blurred = state.cachedBlurredImage ?? state.cachedBackgroundImage {
                Image(nsImage: blurred).resizable().aspectRatio(contentMode: .fill)
            } else {
                Color.black
            }
        }
    }

    private var swiftUIAlignment: Alignment {
        switch state.backgroundAlignment {
        case .topLeft: return .topLeading
        case .top: return .top
        case .topRight: return .topTrailing
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        case .bottomLeft: return .bottomLeading
        case .bottom: return .bottom
        case .bottomRight: return .bottomTrailing
        }
    }

    // MARK: - 2. 悬浮液态玻璃播控胶囊

    private var transportBar: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    isStageExpanded.toggle()
                }
            } label: {
                Image(systemName: isStageExpanded
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isStageExpanded ? Color.accentColor : Color.primary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help(isStageExpanded ? "返回视频编辑 (Esc)" : "展开全窗口播放")

            Divider().frame(height: 14).opacity(0.35)

            if !state.isGIF {
                HStack(spacing: 4) {
                    Button {
                        state.stepTimeline(by: -1.0 / 30.0)
                    } label: {
                        Image(systemName: "backward.frame.fill")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("上一帧 (⌥←，← 后退 0.1s)")

                    Button {
                        state.togglePlayback()
                    } label: {
                        Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 28, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("播放 / 暂停 (Space)")

                    Button {
                        state.stepTimeline(by: 1.0 / 30.0)
                    } label: {
                        Image(systemName: "forward.frame.fill")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("下一帧 (⌥→，→ 前进 0.1s)")
                }

                Divider().frame(height: 14).opacity(0.35)
            }

            if isStageExpanded, !state.isGIF {
                let totalSec = max(0.1, CMTimeGetSeconds(state.timelineDuration))
                Slider(
                    value: Binding(
                        get: { min(totalSec, max(0, CMTimeGetSeconds(playbackState.currentTime))) },
                        set: { sec in
                            state.scrub(to: CMTime(seconds: sec, preferredTimescale: 600))
                        }
                    ),
                    in: 0...totalSec,
                    onEditingChanged: { editing in
                        if editing {
                            state.startScrubbing()
                        } else {
                            state.endScrubbing()
                        }
                    }
                )
                .controlSize(.small)
                .frame(width: 180)
            }

            HStack(spacing: 4) {
                Text(state.formattedCurrentTime)
                    .foregroundStyle(.primary)
                Text("/")
                    .foregroundStyle(.secondary)
                Text(state.formattedOutputDuration)
                    .foregroundStyle(state.hasSpeedSegments || state.hasSequenceEdits ? Color.accentColor : .secondary)
            }
            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())

            if !state.isGIF {
                Divider().frame(height: 14).opacity(0.35)

                Button {
                    state.toggleMute()
                } label: {
                    Image(systemName: state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(state.isMuted ? Color.red : Color.primary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(state.isMuted ? "取消静音" : "静音")

                Button {
                    state.isLooping.toggle()
                } label: {
                    Image(systemName: "repeat")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(state.isLooping ? Color.accentColor : Color.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(state.isLooping ? "已启用循环播放" : "启用循环播放")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    // MARK: - 3. 导出进度浮层

    private var exportProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.35)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(spacing: 12) {
                ProgressView(value: Double(state.exportProgress), total: 1.0)
                    .progressViewStyle(.linear)
                    .frame(width: 220)

                Text(state.exportStatusMessage)
                    .font(.system(size: 13, weight: .semibold))

                Text("\(Int((state.exportProgress * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)

                if let onCancel = state.onCancelExport {
                    Button {
                        onCancel()
                    } label: {
                        Text("取消导出")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(Color.red.opacity(0.12))
                            )
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 22)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
        }
    }

    // MARK: - 相机追踪 & 键盘快捷键

    private func updateCamera(at time: TimeInterval) {
        let cam = state.cameraState(at: time)
        currentZoomLevel = cam.zoomLevel
        currentZoomCenter = cam.center
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard !state.isExporting else { return event }
            guard let evWin = event.window,
                  evWin === NSApp.keyWindow,
                  !(evWin is NSPanel),
                  evWin.attachedSheet == nil,
                  evWin.identifier?.rawValue == "LiteViewMainWindow",
                  (AppWindowRegistry.shared.viewModel(for: evWin)?.videoEditorState === state) else {
                return event
            }
            if evWin.firstResponder is NSTextView || evWin.firstResponder is NSTextField {
                return event
            }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            // ⌘Z / ⇧⌘Z
            if flags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "z" {
                if flags.contains(.shift) {
                    state.redo()
                } else {
                    state.undo()
                }
                return nil
            }
            guard !flags.contains(.command), !flags.contains(.control) else { return event }

            let hasShiftOrOption = flags.contains(.shift) || flags.contains(.option)

            switch event.keyCode {
            case 53: // Esc
                if isStageExpanded {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        isStageExpanded = false
                    }
                    return nil
                }
            case 49: // Space
                guard !state.isGIF, !hasShiftOrOption else { return event }
                state.togglePlayback()
                return nil
            case 123: // Left arrow
                guard !state.isGIF, !flags.contains(.shift) else { return event }
                state.stepTimeline(by: flags.contains(.option) ? -(1.0 / 30.0) : -0.1)
                return nil
            case 124: // Right arrow
                guard !state.isGIF, !flags.contains(.shift) else { return event }
                state.stepTimeline(by: flags.contains(.option) ? (1.0 / 30.0) : 0.1)
                return nil
            case 51, 117: // Delete / Forward Delete
                if let zid = state.selectedZoomId {
                    state.removeZoom(id: zid)
                    return nil
                } else if let tid = state.selectedTransitionId {
                    state.removeTransition(id: tid)
                    return nil
                } else if let sid = state.selectedSpeedId {
                    state.removeSpeed(id: sid)
                    return nil
                } else if state.canDeleteSelectedClip {
                    state.deleteSelectedClip()
                    return nil
                }
            default:
                if !hasShiftOrOption, let ch = event.charactersIgnoringModifiers?.lowercased() {
                    if ch == "s", state.canSplitAtPlayhead {
                        state.splitAtPlayhead()
                        return nil
                    } else if ch == "z", !state.isGIF {
                        _ = state.addZoom(at: CMTimeGetSeconds(state.currentTime))
                        state.activeTab = .zoom
                        return nil
                    }
                }
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }
}

// MARK: - 4. 画布直接交互设定运镜焦点浮层

private struct CanvasFocusOverlay: View {
    let center: CGPoint
    let size: CGSize
    let onBeginEdit: () -> Void
    let onChange: (CGPoint) -> Void
    let onEndEdit: () -> Void

    @State private var dragging = false

    var body: some View {
        let px = center.x * size.width
        let py = center.y * size.height

        ZStack {
            Color.clear.contentShape(Rectangle())

            ZStack {
                Circle()
                    .strokeBorder(Color.white, lineWidth: 2)
                    .frame(width: 28, height: 28)
                Circle()
                    .strokeBorder(Color(red: 0.44, green: 0.36, blue: 0.94), lineWidth: 1.5)
                    .frame(width: 18, height: 18)
                Circle()
                    .fill(Color.white)
                    .frame(width: 4, height: 4)
            }
            .shadow(color: .black.opacity(0.6), radius: 3)
            .position(x: px, y: py)
            .allowsHitTesting(false)
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !dragging {
                        dragging = true
                        onBeginEdit()
                    }
                    let nx = max(0.05, min(value.location.x / max(1, size.width), 0.95))
                    let ny = max(0.05, min(value.location.y / max(1, size.height), 0.95))
                    onChange(CGPoint(x: nx, y: ny))
                }
                .onEnded { value in
                    let nx = max(0.05, min(value.location.x / max(1, size.width), 0.95))
                    let ny = max(0.05, min(value.location.y / max(1, size.height), 0.95))
                    onChange(CGPoint(x: nx, y: ny))
                    dragging = false
                    onEndEdit()
                }
        )
    }
}

// MARK: - 5. 硬件级 AVPlayerLayer 预览宿主（原生坐标系裁切 + 圆角无溢边）

private struct EditorVideoLayerView: NSViewRepresentable {
    let player: AVPlayer
    let zoomLevel: CGFloat
    let zoomCenter: CGPoint
    let cornerRadius: CGFloat

    func makeNSView(context _: Context) -> EditorVideoPlayerNSView {
        let v = EditorVideoPlayerNSView()
        v.playerLayer.player = player
        return v
    }

    func updateNSView(_ nsView: EditorVideoPlayerNSView, context _: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
        nsView.zoomLevel = zoomLevel
        nsView.zoomCenter = zoomCenter
        nsView.cornerRadius = cornerRadius
        nsView.applyLayoutTransform()
    }
}

private final class EditorVideoPlayerNSView: NSView {
    let playerLayer = AVPlayerLayer()
    var zoomLevel: CGFloat = 1.0
    var zoomCenter: CGPoint = CGPoint(x: 0.5, y: 0.5)
    var cornerRadius: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        applyLayoutTransform()
    }

    func applyLayoutTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true
        let w = bounds.width
        let h = bounds.height
        let transform = ZoomCalculator.calculateTransform(zoomLevel: zoomLevel, center: zoomCenter, viewSize: bounds.size)
        let scaledW = w * transform.scale
        let scaledH = h * transform.scale
        let originX = (w - scaledW) * 0.5 + transform.offset.width
        let originY = (h - scaledH) * 0.5 + transform.offset.height
        playerLayer.frame = CGRect(x: originX, y: originY, width: scaledW, height: scaledH)
        CATransaction.commit()
    }
}

// MARK: - 6. 动图 GIF 预览辅助视图

private struct GIFAnimatedPreviewRepresentable: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context _: Context) -> NSImageView {
        let iv = NSImageView()
        iv.image = image
        iv.animates = true
        iv.imageScaling = .scaleProportionallyUpOrDown
        return iv
    }

    func updateNSView(_ nsView: NSImageView, context _: Context) {
        if nsView.image !== image {
            nsView.image = image
        }
        nsView.animates = true
    }
}
