import AVFoundation
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 1. 主多轨时间轴 Dock 视图

struct LiteVideoEditorTimelineView: View {
    @ObservedObject var state: VideoEditorState
    @ObservedObject private var viewport: VideoEditorTimelineViewport

    private let frameStripHeight: CGFloat = 54
    private let segmentTrackHeight: CGFloat = 32
    private let trackSpacing: CGFloat = 5
    private static let playheadFollowMargin: CGFloat = 28

    @State private var pinchBaselineZoom: CGFloat?
    @State private var pinchAnchorTime: TimeInterval?

    init(state: VideoEditorState) {
        self.state = state
        _viewport = ObservedObject(wrappedValue: state.timelineViewport)
    }

    private var tracksHeight: CGFloat {
        var h = EditorTimelineRulerView.height + trackSpacing + frameStripHeight
        if state.isZoomTrackVisible { h += trackSpacing + segmentTrackHeight }
        if state.isTransitionTrackVisible, !state.isGIF { h += trackSpacing + segmentTrackHeight }
        if state.isSpeedTrackVisible, !state.isGIF { h += trackSpacing + segmentTrackHeight }
        return h
    }

    var body: some View {
        VStack(spacing: 8) {
            timelineToolbar

            GeometryReader { geometry in
                let viewportWidth = max(120, geometry.size.width)

                timelineContent
                    .frame(width: viewport.contentWidth, alignment: .leading)
                    .overlay(alignment: .topLeading) {
                        EditorTimelinePlayheadView(
                            playbackState: state.playbackState,
                            duration: state.timelineDuration,
                            timelineWidth: viewport.contentWidth,
                            totalHeight: tracksHeight
                        )
                    }
                    .offset(x: -viewport.scrollOffset)
                    .frame(width: viewportWidth, alignment: .topLeading)
                    .clipped()
                    .background(EditorTimelineScrollCatcher(viewport: viewport))
                    .simultaneousGesture(magnificationGesture)
                    .onAppear { syncViewport(width: viewportWidth) }
                    .onChange(of: viewportWidth) { _, newW in syncViewport(width: newW) }
                    .onChange(of: state.duration) { _, _ in syncViewportDuration() }
                    .onChange(of: state.clips) { _, _ in syncViewportDuration() }
                    .onReceive(state.playbackState.$currentTime) { time in
                        followPlayheadIfNeeded(viewport.x(for: CMTimeGetSeconds(time)))
                    }
            }
            .frame(height: tracksHeight)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    // MARK: - 顶部时间轴操作栏（剪辑快捷指令 + 缩放）

    private var timelineToolbar: some View {
        HStack(spacing: 6) {
            // 左侧：片段 & 轨道快捷操作（所有按钮单行固定不折行，极窄窗口时可横向滚动而不挤压变形）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        toolbarActionButton(
                            icon: "scissors",
                            label: "分割",
                            tint: .primary,
                            disabled: !state.canSplitAtPlayhead,
                            help: "在播放头位置分割视频片段 (S)"
                        ) {
                            state.splitAtPlayhead()
                        }

                        toolbarActionButton(
                            icon: "plus.rectangle.on.rectangle",
                            label: "插入",
                            tint: .primary,
                            disabled: state.isGIF,
                            help: "在当前位置插入另一段视频进行拼接"
                        ) {
                            promptInsertVideoClip()
                        }

                        toolbarActionButton(
                            icon: "trash",
                            label: "删片段",
                            tint: .red,
                            disabled: !state.canDeleteSelectedClip,
                            help: "删除选中片段并自动波纹合拢 (至少保留一段)"
                        ) {
                            state.deleteSelectedClip()
                        }
                    }

                    Divider().frame(height: 16).opacity(0.35)

                    HStack(spacing: 4) {
                        toolbarActionButton(
                            icon: "plus.magnifyingglass",
                            label: "+运镜",
                            tint: EditorTrackColors.zoomPrimary,
                            disabled: state.isGIF,
                            help: "在播放头添加局部放大运镜 (Z)"
                        ) {
                            let t = CMTimeGetSeconds(state.currentTime)
                            _ = state.addZoom(at: t)
                            state.activeTab = .zoom
                        }

                        if !state.isGIF {
                            toolbarActionButton(
                                icon: "sparkles.rectangle.stack",
                                label: "+转场",
                                tint: EditorTrackColors.transitionPrimary,
                                disabled: false,
                                help: "在播放头添加转场效果"
                            ) {
                                let t = CMTimeGetSeconds(state.currentTime)
                                let id = state.addTransition(at: t)
                                state.selectTransition(id: id)
                            }

                            toolbarActionButton(
                                icon: "gauge.with.dots.needle.67percent",
                                label: "+变速",
                                tint: EditorTrackColors.speedUp,
                                disabled: false,
                                help: "在播放头添加快放或慢放区间"
                            ) {
                                let t = CMTimeGetSeconds(state.currentTime)
                                _ = state.addSpeed(at: t, rate: 2.0)
                                state.activeTab = .edit
                            }
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 26)

            // 右侧：轨道显隐 + 时间轴缩放
            HStack(spacing: 5) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        state.isZoomTrackVisible.toggle()
                    }
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(state.isZoomTrackVisible ? EditorTrackColors.zoomPrimary : .secondary)
                        .frame(width: 24, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(state.isZoomTrackVisible ? EditorTrackColors.zoomPrimary.opacity(0.14) : Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help(state.isZoomTrackVisible ? "隐藏运镜轨" : "显示运镜轨")

                if !state.isGIF {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            state.isTransitionTrackVisible.toggle()
                        }
                    } label: {
                        Image(systemName: "sparkles.rectangle.stack")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(state.isTransitionTrackVisible ? EditorTrackColors.transitionPrimary : .secondary)
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(state.isTransitionTrackVisible ? EditorTrackColors.transitionPrimary.opacity(0.14) : Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(state.isTransitionTrackVisible ? "隐藏转场轨" : "显示转场轨")

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            state.isSpeedTrackVisible.toggle()
                        }
                    } label: {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(state.isSpeedTrackVisible ? EditorTrackColors.speedUp : .secondary)
                            .frame(width: 24, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(state.isSpeedTrackVisible ? EditorTrackColors.speedUp.opacity(0.14) : Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(state.isSpeedTrackVisible ? "隐藏变速轨" : "显示变速轨")
                }

                Divider().frame(height: 14).opacity(0.35)

                Button {
                    let anchor = CMTimeGetSeconds(state.currentTime)
                    viewport.zoom(by: 0.75, anchorTime: anchor, anchorViewportX: viewport.viewportWidth * 0.5)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .disabled(!viewport.canZoomOut)

                Slider(
                    value: Binding(
                        get: { Double(viewport.zoomLevel) },
                        set: { newZoom in
                            let anchor = CMTimeGetSeconds(state.currentTime)
                            let ax = max(0, min(viewport.x(for: anchor) - viewport.scrollOffset, viewport.viewportWidth))
                            viewport.setZoom(CGFloat(newZoom), keepingTimeAtViewportX: anchor, anchorViewportX: ax)
                        }
                    ),
                    in: Double(VideoEditorTimelineViewport.minZoom)...Double(VideoEditorTimelineViewport.maxZoom)
                )
                .controlSize(.mini)
                .frame(width: 72)

                Button {
                    let anchor = CMTimeGetSeconds(state.currentTime)
                    viewport.zoom(by: 1.33, anchorTime: anchor, anchorViewportX: viewport.viewportWidth * 0.5)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .disabled(!viewport.canZoomIn)

                if viewport.zoomLevel > 1.02 {
                    Button("适应") {
                        viewport.resetZoom()
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func toolbarActionButton(
        icon: String,
        label: String,
        tint: Color,
        disabled: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(disabled ? Color.secondary.opacity(0.45) : tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(disabled ? 0.03 : 0.07))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(disabled)
        .help(help)
    }

    private func promptInsertVideoClip() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie, .avi]
        panel.prompt = "插入片段"
        panel.message = "选择要插入到当前视频时间线的另一段视频"

        let handle: (NSApplication.ModalResponse) -> Void = { resp in
            guard resp == .OK, let url = panel.url else { return }
            Task { @MainActor in
                _ = await state.insertClip(url: url)
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.windows.first {
            panel.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(panel.runModal())
        }
    }

    // MARK: - 轨道主体堆叠

    private var timelineContent: some View {
        let contentWidth = viewport.contentWidth
        return VStack(spacing: trackSpacing) {
            EditorTimelineRulerView(
                duration: state.timelineDuration,
                timelineWidth: contentWidth,
                visibleRange: renderRange
            )
            .contentShape(Rectangle())
            .gesture(scrubGesture(timelineWidth: contentWidth))

            if state.isGIF {
                gifFrameStrip
                    .frame(height: frameStripHeight)
                    .contentShape(Rectangle())
                    .gesture(scrubGesture(timelineWidth: contentWidth))
            } else {
                EditorClipStripView(
                    state: state,
                    thumbnailCache: state.clipThumbnailCache,
                    timelineWidth: contentWidth,
                    trackHeight: frameStripHeight,
                    visibleRange: renderRange
                )
                .frame(height: frameStripHeight)
            }

            if state.isZoomTrackVisible {
                EditorZoomTimelineTrack(
                    state: state,
                    timelineWidth: contentWidth,
                    trackHeight: segmentTrackHeight,
                    visibleRange: renderRange
                )
            }

            if state.isTransitionTrackVisible, !state.isGIF {
                EditorTransitionTimelineTrack(
                    state: state,
                    timelineWidth: contentWidth,
                    trackHeight: segmentTrackHeight,
                    visibleRange: renderRange
                )
            }

            if state.isSpeedTrackVisible, !state.isGIF {
                EditorSpeedTimelineTrack(
                    state: state,
                    timelineWidth: contentWidth,
                    trackHeight: segmentTrackHeight,
                    visibleRange: renderRange
                )
            }
        }
    }

    @ViewBuilder
    private var gifFrameStrip: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.22))
            Text("GIF 帧序列 · \(state.gifFrameCount) 帧（请在右侧「导出」面板调整尺寸）")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private var renderRange: ClosedRange<CGFloat> {
        let leading = min(viewport.contentWidth, max(0, viewport.scrollOffset - viewport.viewportWidth))
        let trailing = max(leading, min(viewport.contentWidth, viewport.scrollOffset + 2 * viewport.viewportWidth))
        return leading ... trailing
    }

    private func syncViewport(width: CGFloat) {
        viewport.viewportWidth = width
        syncViewportDuration()
    }

    private func syncViewportDuration() {
        viewport.durationSeconds = max(0, CMTimeGetSeconds(state.timelineDuration))
        viewport.clampScroll()
    }

    private func followPlayheadIfNeeded(_ contentX: CGFloat) {
        guard state.isPlaying, !state.isScrubbing else { return }
        guard let target = viewport.targetScrollToKeepVisible(
            contentX: contentX,
            margin: Self.playheadFollowMargin
        ) else { return }
        viewport.scrollOffset = target
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                if pinchBaselineZoom == nil {
                    pinchBaselineZoom = viewport.zoomLevel
                    pinchAnchorTime = CMTimeGetSeconds(state.currentTime)
                }
                guard let baseline = pinchBaselineZoom else { return }
                let anchor = pinchAnchorTime ?? 0
                let ax = max(0, min(viewport.x(for: anchor) - viewport.scrollOffset, viewport.viewportWidth))
                viewport.setZoom(baseline * value, keepingTimeAtViewportX: anchor, anchorViewportX: ax)
            }
            .onEnded { _ in
                pinchBaselineZoom = nil
                pinchAnchorTime = nil
            }
    }

    private func scrubGesture(timelineWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !state.isScrubbing { state.startScrubbing() }
                let axis = max(0.0001, CMTimeGetSeconds(state.timelineDuration))
                let progress = max(0, min(value.location.x / max(1, timelineWidth), 1))
                state.scrub(to: CMTime(seconds: progress * axis, preferredTimescale: 600))
            }
            .onEnded { _ in
                state.endScrubbing()
            }
    }
}

// MARK: - 2. 轨道视觉配色

private enum EditorTrackColors {
    static let zoomPrimary = Color(red: 0.44, green: 0.36, blue: 0.94)
    static let transitionPrimary = Color(red: 0.14, green: 0.72, blue: 0.68)
    static let speedUp = Color(red: 0.94, green: 0.52, blue: 0.14)
    static let slowDown = Color(red: 0.18, green: 0.56, blue: 0.95)
    static let neutral = Color.gray.opacity(0.6)
    static let disabled = Color.gray.opacity(0.35)

    static func fill(forRate rate: Double, enabled: Bool) -> Color {
        guard enabled else { return disabled }
        if rate > 1.0 { return speedUp }
        if rate < 1.0 { return slowDown }
        return neutral
    }
}

// MARK: - 3. 播放指示线（红色游标）

private struct EditorTimelinePlayheadView: View {
    @ObservedObject var playbackState: VideoEditorPlaybackState
    let duration: CMTime
    let timelineWidth: CGFloat
    let totalHeight: CGFloat

    private static let arrowW: CGFloat = 11
    private static let arrowH: CGFloat = 7

    var body: some View {
        let secs = CMTimeGetSeconds(duration)
        let progress = secs > 0 ? max(0, min(1, CMTimeGetSeconds(playbackState.currentTime) / secs)) : 0
        let xOffset = CGFloat(progress) * timelineWidth - Self.arrowW * 0.5

        VStack(spacing: 0) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addLine(to: CGPoint(x: Self.arrowW, y: 0))
                p.addLine(to: CGPoint(x: Self.arrowW * 0.5, y: Self.arrowH))
                p.closeSubpath()
            }
            .fill(Color.red)
            .frame(width: Self.arrowW, height: Self.arrowH)

            Rectangle()
                .fill(Color.red)
                .frame(width: 2, height: max(0, totalHeight - Self.arrowH))
        }
        .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
        .offset(x: xOffset)
        .allowsHitTesting(false)
    }
}

// MARK: - 4. 时间刻度尺

private struct EditorTimelineRulerView: View {
    let duration: CMTime
    let timelineWidth: CGFloat
    let visibleRange: ClosedRange<CGFloat>

    static let height: CGFloat = 18
    private static let majorSteps: [TimeInterval] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600]

    var body: some View {
        ZStack(alignment: .leading) {
            Canvas { context, size in
                var ctx = context
                ctx.translateBy(x: -visibleRange.lowerBound, y: 0)
                drawRuler(in: ctx, size: CGSize(width: timelineWidth, height: size.height))
            }
            .frame(width: max(0, visibleRange.upperBound - visibleRange.lowerBound), height: Self.height)
            .offset(x: visibleRange.lowerBound)
        }
        .frame(width: timelineWidth, height: Self.height, alignment: .leading)
    }

    private func drawRuler(in context: GraphicsContext, size: CGSize) {
        let dur = max(0, CMTimeGetSeconds(duration))
        guard dur > 0, timelineWidth > 0 else { return }
        let pps = timelineWidth / CGFloat(dur)
        let majorStep = Self.majorSteps.first { CGFloat($0) * pps >= 48 } ?? 600
        let minorStep = majorStep / 2
        let count = Int((dur / minorStep).rounded(.up))
        let first = max(0, Int(floor(Double(visibleRange.lowerBound / pps) / minorStep)) - 1)
        let last = min(count, Int(ceil(Double(visibleRange.upperBound / pps) / minorStep)) + 1)
        guard first <= last else { return }

        for i in first ... last {
            let t = TimeInterval(i) * minorStep
            guard t <= dur + 1e-6 else { break }
            let x = CGFloat(t / dur) * timelineWidth
            let isMajor = (i % 2 == 0)
            var tick = Path()
            tick.addRect(CGRect(x: min(x, timelineWidth - 1), y: 0, width: 1, height: isMajor ? 7 : 4))
            context.fill(tick, with: .color(Color.primary.opacity(isMajor ? 0.35 : 0.16)))

            if isMajor {
                let text = Text(Self.formatTick(t, includeHours: dur >= 3600))
                    .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.secondary)
                let centerX = max(14, min(x, timelineWidth - 14))
                context.draw(text, at: CGPoint(x: centerX, y: 13), anchor: .center)
            }
        }
    }

    private static func formatTick(_ seconds: TimeInterval, includeHours: Bool) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return includeHours ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

// MARK: - 5. 触控板滚轮平移 + ⌘滚轮缩放捕获器

private struct EditorTimelineScrollCatcher: NSViewRepresentable {
    let viewport: VideoEditorTimelineViewport

    func makeNSView(context _: Context) -> EditorTimelineScrollCatcherView {
        let v = EditorTimelineScrollCatcherView()
        v.viewport = viewport
        return v
    }

    func updateNSView(_ nsView: EditorTimelineScrollCatcherView, context _: Context) {
        nsView.viewport = viewport
    }

    static func dismantleNSView(_ nsView: EditorTimelineScrollCatcherView, coordinator _: ()) {
        nsView.cleanup()
    }
}

@MainActor
private final class EditorTimelineScrollCatcherView: NSView {
    weak var viewport: VideoEditorTimelineViewport?
    private var monitor: Any?
    private var isZoomGesture = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.handleScroll(event) else { return event }
            return nil
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let monitor {
            if Thread.isMainThread {
                NSEvent.removeMonitor(monitor)
            } else {
                DispatchQueue.main.async {
                    NSEvent.removeMonitor(monitor)
                }
            }
        }
    }

    func cleanup() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    private func handleScroll(_ event: NSEvent) -> Bool {
        guard let viewport, event.window === window else { return false }
        let loc = convert(event.locationInWindow, from: nil)
        guard bounds.contains(loc),
              event.scrollingDeltaX.isFinite,
              event.scrollingDeltaY.isFinite,
              event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0
        else { return false }

        if event.modifierFlags.contains(.command),
           let factor = VideoEditorTimelineViewport.scrollZoomFactor(
            deltaY: event.scrollingDeltaY,
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas
           ) {
            let prevZoom = viewport.zoomLevel
            let prevScroll = viewport.scrollOffset
            let ax = max(0, min(loc.x, viewport.viewportWidth))
            let anchorTime = viewport.time(for: viewport.scrollOffset + ax)
            viewport.zoom(by: factor, anchorTime: anchorTime, anchorViewportX: ax)
            let changed = viewport.zoomLevel != prevZoom || viewport.scrollOffset != prevScroll
            isZoomGesture = changed
            return changed
        }

        if isZoomGesture, !event.momentumPhase.isEmpty { return true }
        isZoomGesture = false

        let prev = viewport.scrollOffset
        let mult: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 18
        viewport.pan(byContentDeltaX: event.scrollingDeltaX * mult, contentDeltaY: event.scrollingDeltaY * mult)
        return viewport.scrollOffset != prev
    }
}

// MARK: - 6. 片段序列条（黄色无损裁剪手柄 / 重排 / 分割）

private struct EditorClipStripView: View {
    @ObservedObject var state: VideoEditorState
    @ObservedObject var thumbnailCache: VideoEditorClipThumbnailCache
    let timelineWidth: CGFloat
    let trackHeight: CGFloat
    let visibleRange: ClosedRange<CGFloat>

    private static let clipGap: CGFloat = 3
    private static let handleWidth: CGFloat = 11
    private static let handleReach: CGFloat = 8
    private static let coordSpace = "EditorClipStripSpace"

    @State private var drag: DragSession?

    private struct DragSession {
        let clipId: UUID
        let fromIndex: Int
        var translation: CGFloat = 0
        var isReordering = false
        var isScrubbing = false
        var isTrimming = false
        var targetIndex: Int
        var anchorStart: TimeInterval = 0
        var anchorEnd: TimeInterval = 0
        var anchorX: CGFloat = 0
    }

    private var axisDuration: TimeInterval {
        max(0.0001, CMTimeGetSeconds(state.timelineDuration))
    }

    private var pps: CGFloat {
        timelineWidth / CGFloat(axisDuration)
    }

    private func x(for time: TimeInterval) -> CGFloat {
        CGFloat(time / axisDuration) * timelineWidth
    }

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.24))

            if state.isExtractingFrames, state.frameThumbnails.isEmpty {
                HStack(spacing: 6) {
                    Spacer()
                    ProgressView().controlSize(.small)
                    Text("正在生成视频帧预览...")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                ForEach(state.placements) { placement in
                    let pStartX = x(for: placement.start)
                    let pEndX = x(for: placement.end)
                    if placement.clip.id == drag?.clipId || placement.clip.id == state.selectedClipId || (pEndX >= visibleRange.lowerBound && pStartX <= visibleRange.upperBound) {
                        clipBlock(placement)
                    }
                }
            }
        }
        .frame(width: timelineWidth, height: trackHeight, alignment: .leading)
        .coordinateSpace(name: Self.coordSpace)
        .onAppear { preloadInsertedThumbnails() }
        .onChange(of: state.clips) { _, _ in preloadInsertedThumbnails() }
    }

    private func clipBlock(_ placement: TimelineSequence.Placement) -> some View {
        let clip = placement.clip
        let isSelected = state.selectedClipId == clip.id
        let isDragging = drag?.clipId == clip.id && drag?.isReordering == true
        let rawW = x(for: placement.end) - x(for: placement.start)
        let blockW = max(8, rawW - Self.clipGap)
        let offsetX = x(for: placement.start) + Self.clipGap * 0.5

        return ZStack(alignment: .leading) {
            thumbnails(for: clip, blockWidth: blockW)
            inactiveTrimMask(clip: clip, width: blockW)

            if !clip.isPrimary {
                ZStack(alignment: .bottomLeading) {
                    Color.blue.opacity(0.18)
                    if blockW > 54 {
                        Text(clip.url?.lastPathComponent ?? "插入片段")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 4))
                            .padding(3)
                    }
                }
                .allowsHitTesting(false)
            }

            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(isSelected ? Color.yellow : Color.white.opacity(0.18), lineWidth: isSelected ? 2.2 : 1)
                .allowsHitTesting(false)
        }
        .frame(width: blockW, height: trackHeight)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(Rectangle())
        .overlay(alignment: .leading) {
            if isSelected {
                trimHandle(clip: clip, isLeading: true)
                    .offset(x: clip.slotDuration > 0 ? blockW * CGFloat(max(0, clip.sourceStart - clip.slotStart) / clip.slotDuration) : 0)
            }
        }
        .overlay(alignment: .trailing) {
            if isSelected {
                let trailingRatio = clip.slotDuration > 0 ? CGFloat(max(0, clip.sourceEnd - clip.slotStart) / clip.slotDuration) : 1
                trimHandle(clip: clip, isLeading: false)
                    .offset(x: -(blockW - blockW * trailingRatio))
            }
        }
        .shadow(color: .black.opacity(isDragging ? 0.45 : 0), radius: isDragging ? 6 : 0)
        .opacity(isDragging ? 0.85 : 1)
        .offset(x: offsetX + (isDragging ? (drag?.translation ?? 0) : 0))
        .zIndex(isDragging ? 2 : (isSelected ? 1 : 0))
        .gesture(bodyGesture(placement))
        .contextMenu {
            Button {
                state.selectClip(id: clip.id)
                state.splitAtPlayhead()
            } label: {
                Label("在此分割", systemImage: "scissors")
            }
            .disabled(!state.canSplitAtPlayhead)

            Divider()

            Button {
                state.moveClip(id: clip.id, by: -1)
            } label: {
                Label("向左移动", systemImage: "arrow.left")
            }
            .disabled(placement.index == 0)

            Button {
                state.moveClip(id: clip.id, by: 1)
            } label: {
                Label("向右移动", systemImage: "arrow.right")
            }
            .disabled(placement.index >= state.clips.count - 1)

            Divider()

            Button(role: .destructive) {
                state.removeClip(id: clip.id)
            } label: {
                Label("删除片段", systemImage: "trash")
            }
            .disabled(state.clips.count <= 1)
        }
    }

    @ViewBuilder
    private func inactiveTrimMask(clip: TimelineClip, width: CGFloat) -> some View {
        if clip.slotDuration > 0 {
            let leadW = width * CGFloat(max(0, clip.sourceStart - clip.slotStart) / clip.slotDuration)
            let trailW = width * CGFloat(max(0, clip.slotEnd - clip.sourceEnd) / clip.slotDuration)
            ZStack(alignment: .leading) {
                if leadW > 0.5 {
                    Color.black.opacity(0.60).frame(width: leadW, height: trackHeight)
                }
                if trailW > 0.5 {
                    Color.black.opacity(0.60).frame(width: trailW, height: trackHeight)
                        .offset(x: width - trailW)
                }
            }
            .frame(width: width, height: trackHeight, alignment: .leading)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func thumbnails(for clip: TimelineClip, blockWidth: CGFloat) -> some View {
        let images = clip.isPrimary ? state.frameThumbnails : thumbnailCache.strip(for: clip.url ?? state.sourceURL)
        if images.isEmpty {
            Color.white.opacity(0.08)
        } else {
            let scale = clip.slotDuration > 0 ? blockWidth / CGFloat(clip.slotDuration) : 0
            let fullW = max(blockWidth, scale * CGFloat(clip.sourceDuration))
            let cellW = fullW / CGFloat(images.count)
            HStack(spacing: 0) {
                ForEach(0 ..< images.count, id: \.self) { idx in
                    Image(nsImage: images[idx])
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: cellW, height: trackHeight)
                        .clipped()
                }
            }
            .frame(width: fullW, alignment: .leading)
            .offset(x: -scale * CGFloat(clip.slotStart))
            .frame(width: blockWidth, alignment: .leading)
            .clipped()
        }
    }

    private func trimHandle(clip: TimelineClip, isLeading: Bool) -> some View {
        let visual = RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(Color.yellow)
            .frame(width: Self.handleWidth, height: trackHeight)
            .overlay(
                Image(systemName: isLeading ? "chevron.compact.left" : "chevron.compact.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.65))
            )
        return HStack(spacing: 0) {
            if isLeading {
                visual
                Color.clear.frame(width: Self.handleReach)
            } else {
                Color.clear.frame(width: Self.handleReach)
                visual
            }
        }
        .frame(height: trackHeight)
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.coordSpace))
                .onChanged { value in
                    if drag == nil {
                        state.beginClipTrim(id: clip.id)
                        drag = DragSession(
                            clipId: clip.id,
                            fromIndex: 0,
                            isTrimming: true,
                            targetIndex: 0,
                            anchorStart: clip.sourceStart,
                            anchorEnd: clip.sourceEnd,
                            anchorX: value.location.x
                        )
                    }
                    guard let s = drag, s.clipId == clip.id, s.isTrimming, pps > 0 else { return }
                    let delta = TimeInterval((value.location.x - s.anchorX) / pps)
                    if isLeading {
                        state.updateClip(id: clip.id, sourceStart: s.anchorStart + delta)
                    } else {
                        state.updateClip(id: clip.id, sourceEnd: s.anchorEnd + delta)
                    }
                }
                .onEnded { _ in
                    state.endClipTrim()
                    drag = nil
                }
        )
        .onHover { hovering in
            if hovering { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
        }
        .onDisappear {
            NSCursor.arrow.set()
        }
    }

    private func bodyGesture(_ placement: TimelineSequence.Placement) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.coordSpace))
            .onChanged { value in
                if drag == nil {
                    drag = DragSession(clipId: placement.clip.id, fromIndex: placement.index, targetIndex: placement.index)
                    state.selectClip(id: placement.clip.id)
                }
                guard var s = drag, s.clipId == placement.clip.id, !s.isTrimming else { return }
                s.translation = value.translation.width
                if s.isScrubbing {
                    let secs = TimeInterval(value.location.x / max(pps, 0.0001))
                    state.scrub(to: CMTime(seconds: secs, preferredTimescale: 600))
                } else if !s.isReordering, abs(value.translation.width) > 6 {
                    if state.placements.count <= 1 {
                        s.isScrubbing = true
                        state.startScrubbing()
                        let secs = TimeInterval(value.location.x / max(pps, 0.0001))
                        state.scrub(to: CMTime(seconds: secs, preferredTimescale: 600))
                    } else {
                        s.isReordering = true
                        s.targetIndex = dropIndex(for: placement, translation: value.translation.width)
                    }
                } else if s.isReordering {
                    s.targetIndex = dropIndex(for: placement, translation: value.translation.width)
                }
                drag = s
            }
            .onEnded { value in
                defer { drag = nil }
                state.selectClip(id: placement.clip.id)
                guard let s = drag, s.clipId == placement.clip.id, !s.isTrimming else {
                    if drag == nil {
                        let secs = TimeInterval(value.location.x / max(pps, 0.0001))
                        state.seek(to: CMTime(seconds: secs, preferredTimescale: 600))
                    }
                    return
                }
                if s.isScrubbing {
                    state.endScrubbing()
                } else if s.isReordering {
                    state.moveClip(id: placement.clip.id, toIndex: s.targetIndex)
                } else {
                    let secs = TimeInterval(value.location.x / max(pps, 0.0001))
                    state.seek(to: CMTime(seconds: secs, preferredTimescale: 600))
                }
            }
    }

    private func dropIndex(for placement: TimelineSequence.Placement, translation: CGFloat) -> Int {
        let centre = x(for: placement.start) + (x(for: placement.end) - x(for: placement.start)) * 0.5
        let seconds = TimeInterval((centre + translation) / max(pps, 0.0001))
        guard let hit = state.placement(atSequence: seconds) else {
            return translation < 0 ? 0 : max(0, state.clips.count - 1)
        }
        return hit.index
    }

    private func preloadInsertedThumbnails() {
        for clip in state.clips {
            if case .file(let url) = clip.source {
                thumbnailCache.ensureLoaded(for: url)
            }
        }
    }
}

// MARK: - 7. 运镜轨道 (Zoom Track)

private struct EditorZoomTimelineTrack: View {
    @ObservedObject var state: VideoEditorState
    let timelineWidth: CGFloat
    let trackHeight: CGFloat
    let visibleRange: ClosedRange<CGFloat>

    private let handleW: CGFloat = 8
    private let minVisualW: CGFloat = 56

    @State private var dragMode: DragMode = .none
    @State private var dragSegmentId: UUID?
    @State private var dragInitialStart: TimeInterval = 0
    @State private var dragInitialEnd: TimeInterval = 0
    @State private var dragPreview: ZoomSegment?
    @State private var lastUpdateTime: TimeInterval = 0

    @State private var isHovering = false
    @State private var hoverLoc: CGPoint = .zero
    @State private var hoveredSegId: UUID?
    @State private var isEdgeHover = false

    private enum DragMode { case none, position, startEdge, endEdge }

    private var videoDuration: TimeInterval { max(0.0001, CMTimeGetSeconds(state.timelineDuration)) }

    private func seqTime(atX x: CGFloat) -> TimeInterval {
        guard timelineWidth > 0 else { return 0 }
        return max(0, min(TimeInterval(x / timelineWidth) * videoDuration, videoDuration))
    }

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                )

            HStack(spacing: 4) {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 9.5))
                Text("运镜")
                    .font(.system(size: 9.5, weight: .medium))
                Spacer()
            }
            .foregroundStyle(.secondary.opacity(0.7))
            .padding(.leading, 8)
            .allowsHitTesting(false)

            ForEach(state.zoomSegments) { seg in
                let display = dragPreview?.id == seg.id ? (dragPreview ?? seg) : seg
                let layout = layout(for: display.startTime, end: display.endTime)
                if display.id == dragSegmentId || display.id == state.selectedZoomId || (layout.end >= visibleRange.lowerBound && layout.start <= visibleRange.upperBound) {
                    zoomBlockVisual(display, x: layout.start, width: layout.width)
                }
            }

            if isHovering, dragMode == .none, hoveredSegId == nil, state.isPlayableMaterial(atSequence: seqTime(atX: hoverLoc.x)) {
                let pw = min(timelineWidth, max(minVisualW, CGFloat(ZoomSegment.defaultDuration / videoDuration) * timelineWidth))
                let px = max(0, min(hoverLoc.x - pw * 0.5, timelineWidth - pw))
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(EditorTrackColors.zoomPrimary.opacity(0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(EditorTrackColors.zoomPrimary.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [5, 3]))
                    )
                    .overlay(
                        Text("+ 运镜")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(EditorTrackColors.zoomPrimary)
                    )
                    .frame(width: pw, height: trackHeight - 4)
                    .offset(x: px)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: timelineWidth, height: trackHeight, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .highPriorityGesture(dragGesture)
        .onTapGesture { loc in
            if let (seg, _) = hitTest(atX: loc.x) {
                state.selectZoom(id: seg.id)
                return
            }
            let t = seqTime(atX: loc.x)
            if state.isPlayableMaterial(atSequence: t) {
                _ = state.addZoom(at: t)
                state.activeTab = .zoom
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let loc):
                isHovering = true
                hoverLoc = loc
                if let (seg, layout) = hitTest(atX: loc.x) {
                    hoveredSegId = seg.id
                    isEdgeHover = loc.x <= layout.start + handleW || loc.x >= layout.end - handleW
                    (isEdgeHover ? NSCursor.resizeLeftRight : NSCursor.pointingHand).set()
                } else {
                    hoveredSegId = nil
                    isEdgeHover = false
                    NSCursor.crosshair.set()
                }
            case .ended:
                isHovering = false
                hoveredSegId = nil
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            NSCursor.arrow.set()
        }
        .contextMenu {
            Button {
                _ = state.addZoom(at: CMTimeGetSeconds(state.currentTime))
                state.activeTab = .zoom
            } label: {
                Label("在此添加运镜", systemImage: "plus.magnifyingglass")
            }

            if let sel = state.selectedZoomSegment {
                Divider()
                Button {
                    state.toggleZoomEnabled(id: sel.id)
                } label: {
                    Label(sel.isEnabled ? "禁用选中运镜" : "启用选中运镜", systemImage: sel.isEnabled ? "eye.slash" : "eye")
                }
                Button(role: .destructive) {
                    state.removeZoom(id: sel.id)
                } label: {
                    Label("删除选中运镜", systemImage: "trash")
                }
            }
        }
    }

    private func zoomBlockVisual(_ seg: ZoomSegment, x: CGFloat, width: CGFloat) -> some View {
        let isSelected = state.selectedZoomId == seg.id
        let isHovered = hoveredSegId == seg.id
        let fill = seg.isEnabled ? EditorTrackColors.zoomPrimary : EditorTrackColors.disabled

        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(fill.opacity(isHovered ? 0.92 : 0.82))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isSelected ? Color.white : Color.white.opacity(0.22), lineWidth: isSelected ? 1.8 : 0.75)
                )

            HStack(spacing: 4) {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(seg.formattedZoomLevel)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                if width > 95 {
                    Spacer(minLength: 0)
                    Text(seg.zoomType.displayName)
                        .font(.system(size: 8.5, weight: .medium))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.white.opacity(0.2)))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, handleW + 2)
        }
        .frame(width: width, height: trackHeight - 4)
        .offset(x: x)
        .opacity(seg.isEnabled ? 1 : 0.55)
        .allowsHitTesting(false)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                if dragMode == .none {
                    guard let (seg, lay) = hitTest(atX: value.startLocation.x) else { return }
                    dragSegmentId = seg.id
                    dragInitialStart = seg.startTime
                    dragInitialEnd = seg.endTime
                    dragPreview = seg
                    if value.startLocation.x <= lay.start + handleW {
                        dragMode = .startEdge
                    } else if value.startLocation.x >= lay.end - handleW {
                        dragMode = .endEdge
                    } else {
                        dragMode = .position
                    }
                    state.selectZoom(id: seg.id)
                    state.beginZoomEdit(id: seg.id)
                }
                guard let id = dragSegmentId,
                      timelineWidth > 0,
                      let seg = state.zoomSegments.first(where: { $0.id == id }) else { return }
                let deltaTime = TimeInterval(value.translation.width / timelineWidth) * videoDuration
                let initialDuration = dragInitialEnd - dragInitialStart
                var preview = seg
                switch dragMode {
                case .none: return
                case .position:
                    preview.startTime = max(0, min(dragInitialStart + deltaTime, max(0, videoDuration - initialDuration)))
                    preview.duration = initialDuration
                case .startEdge:
                    let maxStart = max(0, dragInitialEnd - ZoomSegment.minDuration)
                    let clampedStart = max(0, min(dragInitialStart + deltaTime, maxStart))
                    preview.startTime = clampedStart
                    preview.duration = max(ZoomSegment.minDuration, dragInitialEnd - clampedStart)
                case .endEdge:
                    let newEnd = max(dragInitialStart + ZoomSegment.minDuration, min(videoDuration, dragInitialEnd + deltaTime))
                    preview.startTime = dragInitialStart
                    preview.duration = max(ZoomSegment.minDuration, newEnd - dragInitialStart)
                }
                if let resolved = state.resolvedZoomSegment(id: id, startTime: preview.startTime, duration: preview.duration) {
                    dragPreview = resolved
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastUpdateTime >= 1.0 / 30.0 {
                        state.updateZoom(id: id, startTime: resolved.startTime, duration: resolved.duration)
                        lastUpdateTime = now
                    }
                }
            }
            .onEnded { _ in
                if let id = dragSegmentId, let preview = dragPreview {
                    state.updateZoom(id: id, startTime: preview.startTime, duration: preview.duration)
                    state.endZoomEdit(id: id)
                }
                dragMode = .none
                dragSegmentId = nil
                dragPreview = nil
            }
    }

    private func layout(for start: TimeInterval, end: TimeInterval) -> (start: CGFloat, end: CGFloat, width: CGFloat) {
        let sx = CGFloat(max(0, min(start, videoDuration)) / videoDuration) * timelineWidth
        let ex = CGFloat(max(start, min(end, videoDuration)) / videoDuration) * timelineWidth
        let vw = min(timelineWidth, max(minVisualW, ex - sx))
        let clampedX = max(0, min(sx, timelineWidth - vw))
        return (clampedX, clampedX + vw, vw)
    }

    private func hitTest(atX x: CGFloat) -> (ZoomSegment, (start: CGFloat, end: CGFloat, width: CGFloat))? {
        for seg in state.zoomSegments.reversed() {
            let lay = layout(for: seg.startTime, end: seg.endTime)
            if x >= lay.start, x <= lay.end {
                return (seg, lay)
            }
        }
        return nil
    }
}

// MARK: - 8. 变速轨道 (Speed Track)

private struct EditorSpeedTimelineTrack: View {
    @ObservedObject var state: VideoEditorState
    let timelineWidth: CGFloat
    let trackHeight: CGFloat
    let visibleRange: ClosedRange<CGFloat>

    private let handleW: CGFloat = 8
    private let minVisualW: CGFloat = 56

    @State private var dragMode: DragMode = .none
    @State private var dragSegmentId: UUID?
    @State private var dragInitialStart: TimeInterval = 0
    @State private var dragInitialEnd: TimeInterval = 0
    @State private var dragPreview: SpeedSegment?
    @State private var lastUpdateTime: TimeInterval = 0

    @State private var isHovering = false
    @State private var hoverLoc: CGPoint = .zero
    @State private var hoveredSegId: UUID?

    private enum DragMode { case none, position, startEdge, endEdge }
    private var videoDuration: TimeInterval { max(0.0001, CMTimeGetSeconds(state.timelineDuration)) }

    private func seqTime(atX x: CGFloat) -> TimeInterval {
        guard timelineWidth > 0 else { return 0 }
        return max(0, min(TimeInterval(x / timelineWidth) * videoDuration, videoDuration))
    }

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                )

            HStack(spacing: 4) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 9.5))
                Text("变速")
                    .font(.system(size: 9.5, weight: .medium))
                Spacer()
            }
            .foregroundStyle(.secondary.opacity(0.7))
            .padding(.leading, 8)
            .allowsHitTesting(false)

            ForEach(state.speedSegments) { seg in
                let display = dragPreview?.id == seg.id ? (dragPreview ?? seg) : seg
                let layout = layout(for: display.startTime, end: display.endTime)
                if display.id == dragSegmentId || display.id == state.selectedSpeedId || (layout.end >= visibleRange.lowerBound && layout.start <= visibleRange.upperBound) {
                    speedBlockVisual(display, x: layout.start, width: layout.width)
                }
            }

            if isHovering, dragMode == .none, hoveredSegId == nil, state.isPlayableMaterial(atSequence: seqTime(atX: hoverLoc.x)) {
                let pw = min(timelineWidth, max(minVisualW, CGFloat(SpeedSegment.defaultDuration / videoDuration) * timelineWidth))
                let px = max(0, min(hoverLoc.x - pw * 0.5, timelineWidth - pw))
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(EditorTrackColors.speedUp.opacity(0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(EditorTrackColors.speedUp.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [5, 3]))
                    )
                    .overlay(
                        Text("+ 变速")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(EditorTrackColors.speedUp)
                    )
                    .frame(width: pw, height: trackHeight - 4)
                    .offset(x: px)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: timelineWidth, height: trackHeight, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .highPriorityGesture(dragGesture)
        .onTapGesture { loc in
            if let (seg, _) = hitTest(atX: loc.x) {
                state.selectSpeed(id: seg.id)
                return
            }
            let t = seqTime(atX: loc.x)
            if state.isPlayableMaterial(atSequence: t) {
                _ = state.addSpeed(at: t, rate: 2.0)
                state.activeTab = .edit
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let loc):
                isHovering = true
                hoverLoc = loc
                if let (seg, layout) = hitTest(atX: loc.x) {
                    hoveredSegId = seg.id
                    let edge = loc.x <= layout.start + handleW || loc.x >= layout.end - handleW
                    (edge ? NSCursor.resizeLeftRight : NSCursor.pointingHand).set()
                } else {
                    hoveredSegId = nil
                    NSCursor.crosshair.set()
                }
            case .ended:
                isHovering = false
                hoveredSegId = nil
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            NSCursor.arrow.set()
        }
        .contextMenu {
            Button {
                _ = state.addSpeed(at: CMTimeGetSeconds(state.currentTime), rate: 2.0)
            } label: {
                Label("在此添加变速", systemImage: "gauge.with.dots.needle.67percent")
            }

            if let sel = state.selectedSpeedSegment {
                Divider()
                Menu("设置倍速 (\(sel.formattedRate))") {
                    ForEach(SpeedSegment.presets, id: \.self) { rate in
                        Button("\(String(format: "%.2gx", rate))") {
                            state.updateSpeed(id: sel.id, rate: rate)
                        }
                    }
                }
                Button {
                    state.toggleSpeedEnabled(id: sel.id)
                } label: {
                    Label(sel.isEnabled ? "禁用选中变速" : "启用选中变速", systemImage: sel.isEnabled ? "eye.slash" : "eye")
                }
                Button(role: .destructive) {
                    state.removeSpeed(id: sel.id)
                } label: {
                    Label("删除选中变速", systemImage: "trash")
                }
            }
        }
    }

    private func speedBlockVisual(_ seg: SpeedSegment, x: CGFloat, width: CGFloat) -> some View {
        let isSelected = state.selectedSpeedId == seg.id
        let isHovered = hoveredSegId == seg.id
        let fill = EditorTrackColors.fill(forRate: seg.rate, enabled: seg.isEnabled)

        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(fill.opacity(isHovered ? 0.92 : 0.82))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isSelected ? Color.white : Color.white.opacity(0.22), lineWidth: isSelected ? 1.8 : 0.75)
                )

            HStack(spacing: 4) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(seg.formattedRate)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                if width > 88 {
                    Spacer(minLength: 0)
                    Text(seg.rate > 1 ? "快放" : (seg.rate < 1 ? "慢放" : "原速"))
                        .font(.system(size: 8.5, weight: .medium))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.white.opacity(0.2)))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, handleW + 2)
        }
        .frame(width: width, height: trackHeight - 4)
        .offset(x: x)
        .opacity(seg.isEnabled ? 1 : 0.55)
        .allowsHitTesting(false)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                if dragMode == .none {
                    guard let (seg, lay) = hitTest(atX: value.startLocation.x) else { return }
                    dragSegmentId = seg.id
                    dragInitialStart = seg.startTime
                    dragInitialEnd = seg.endTime
                    dragPreview = seg
                    if value.startLocation.x <= lay.start + handleW {
                        dragMode = .startEdge
                    } else if value.startLocation.x >= lay.end - handleW {
                        dragMode = .endEdge
                    } else {
                        dragMode = .position
                    }
                    state.selectSpeed(id: seg.id)
                    state.beginSpeedEdit(id: seg.id)
                }
                guard let id = dragSegmentId,
                      timelineWidth > 0,
                      let seg = state.speedSegments.first(where: { $0.id == id }) else { return }
                let deltaTime = TimeInterval(value.translation.width / timelineWidth) * videoDuration
                let initialDuration = dragInitialEnd - dragInitialStart
                var preview = seg
                switch dragMode {
                case .none: return
                case .position:
                    preview.startTime = max(0, min(dragInitialStart + deltaTime, max(0, videoDuration - initialDuration)))
                    preview.duration = initialDuration
                case .startEdge:
                    let maxStart = max(0, dragInitialEnd - SpeedSegment.minDuration)
                    let clampedStart = max(0, min(dragInitialStart + deltaTime, maxStart))
                    preview.startTime = clampedStart
                    preview.duration = max(SpeedSegment.minDuration, dragInitialEnd - clampedStart)
                case .endEdge:
                    let newEnd = max(dragInitialStart + SpeedSegment.minDuration, min(videoDuration, dragInitialEnd + deltaTime))
                    preview.startTime = dragInitialStart
                    preview.duration = max(SpeedSegment.minDuration, newEnd - dragInitialStart)
                }
                if let resolved = state.resolvedSpeedSegment(id: id, startTime: preview.startTime, duration: preview.duration) {
                    dragPreview = resolved
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastUpdateTime >= 1.0 / 30.0 {
                        state.updateSpeed(id: id, startTime: resolved.startTime, duration: resolved.duration)
                        lastUpdateTime = now
                    }
                }
            }
            .onEnded { _ in
                if let id = dragSegmentId, let preview = dragPreview {
                    state.updateSpeed(id: id, startTime: preview.startTime, duration: preview.duration)
                    state.endSpeedEdit(id: id)
                }
                dragMode = .none
                dragSegmentId = nil
                dragPreview = nil
            }
    }

    private func layout(for start: TimeInterval, end: TimeInterval) -> (start: CGFloat, end: CGFloat, width: CGFloat) {
        let sx = CGFloat(max(0, min(start, videoDuration)) / videoDuration) * timelineWidth
        let ex = CGFloat(max(start, min(end, videoDuration)) / videoDuration) * timelineWidth
        let vw = min(timelineWidth, max(minVisualW, ex - sx))
        let clampedX = max(0, min(sx, timelineWidth - vw))
        return (clampedX, clampedX + vw, vw)
    }

    private func hitTest(atX x: CGFloat) -> (SpeedSegment, (start: CGFloat, end: CGFloat, width: CGFloat))? {
        for seg in state.speedSegments.reversed() {
            let lay = layout(for: seg.startTime, end: seg.endTime)
            if x >= lay.start, x <= lay.end {
                return (seg, lay)
            }
        }
        return nil
    }
}

// MARK: - 9. 转场轨道 (Transition Track)

private struct EditorTransitionTimelineTrack: View {
    @ObservedObject var state: VideoEditorState
    let timelineWidth: CGFloat
    let trackHeight: CGFloat
    let visibleRange: ClosedRange<CGFloat>

    private let handleW: CGFloat = 8
    private let minVisualW: CGFloat = 56

    @State private var dragMode: DragMode = .none
    @State private var dragSegmentId: UUID?
    @State private var dragInitialStart: TimeInterval = 0
    @State private var dragInitialEnd: TimeInterval = 0
    @State private var dragPreview: VideoTransitionSegment?
    @State private var lastUpdateTime: TimeInterval = 0

    @State private var isHovering = false
    @State private var hoverLoc: CGPoint = .zero
    @State private var hoveredSegId: UUID?

    private enum DragMode { case none, position, startEdge, endEdge }
    private var videoDuration: TimeInterval { max(0.0001, CMTimeGetSeconds(state.timelineDuration)) }

    private func seqTime(atX x: CGFloat) -> TimeInterval {
        guard timelineWidth > 0 else { return 0 }
        return max(0, min(TimeInterval(x / timelineWidth) * videoDuration, videoDuration))
    }

    var body: some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                )

            HStack(spacing: 4) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 9.5))
                Text("转场")
                    .font(.system(size: 9.5, weight: .medium))
                Spacer()
            }
            .foregroundStyle(.secondary.opacity(0.7))
            .padding(.leading, 8)
            .allowsHitTesting(false)

            ForEach(state.transitions) { seg in
                let display = dragPreview?.id == seg.id ? (dragPreview ?? seg) : seg
                let layout = layout(for: display.startTime, end: display.endTime)
                if display.id == dragSegmentId || display.id == state.selectedTransitionId || (layout.end >= visibleRange.lowerBound && layout.start <= visibleRange.upperBound) {
                    transitionBlockVisual(display, x: layout.start, width: layout.width)
                }
            }

            if isHovering, dragMode == .none, hoveredSegId == nil, state.isPlayableMaterial(atSequence: seqTime(atX: hoverLoc.x)) {
                let pw = min(timelineWidth, max(minVisualW, CGFloat(VideoTransitionSegment.defaultDuration / videoDuration) * timelineWidth))
                let px = max(0, min(hoverLoc.x - pw * 0.5, timelineWidth - pw))
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(EditorTrackColors.transitionPrimary.opacity(0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(EditorTrackColors.transitionPrimary.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [5, 3]))
                    )
                    .overlay(
                        Text("+ 转场")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(EditorTrackColors.transitionPrimary)
                    )
                    .frame(width: pw, height: trackHeight - 4)
                    .offset(x: px)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: timelineWidth, height: trackHeight, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .highPriorityGesture(dragGesture)
        .onTapGesture { loc in
            if let (seg, _) = hitTest(atX: loc.x) {
                state.selectTransition(id: seg.id)
                state.seek(to: CMTime(seconds: seg.startTime + seg.duration * 0.5, preferredTimescale: 600))
                return
            }
            let t = seqTime(atX: loc.x)
            if state.isPlayableMaterial(atSequence: t) {
                let id = state.addTransition(at: t)
                state.selectTransition(id: id)
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let loc):
                isHovering = true
                hoverLoc = loc
                if let (seg, layout) = hitTest(atX: loc.x) {
                    hoveredSegId = seg.id
                    let edge = loc.x <= layout.start + handleW || loc.x >= layout.end - handleW
                    (edge ? NSCursor.resizeLeftRight : NSCursor.pointingHand).set()
                } else {
                    hoveredSegId = nil
                    NSCursor.crosshair.set()
                }
            case .ended:
                isHovering = false
                hoveredSegId = nil
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            NSCursor.arrow.set()
        }
        .contextMenu {
            Button {
                let id = state.addTransition(at: CMTimeGetSeconds(state.currentTime))
                state.selectTransition(id: id)
            } label: {
                Label("在此添加转场", systemImage: "sparkles.rectangle.stack")
            }

            if let sel = state.selectedTransitionSegment {
                Divider()
                Menu("切换转场样式 (\(sel.style.rawValue))") {
                    ForEach(VideoTransitionStyle.allCases) { style in
                        Button {
                            state.updateTransition(id: sel.id, style: style)
                        } label: {
                            Label(style.rawValue, systemImage: style.iconName)
                        }
                    }
                }
                Button {
                    state.toggleTransitionEnabled(id: sel.id)
                } label: {
                    Label(sel.isEnabled ? "禁用选中转场" : "启用选中转场", systemImage: sel.isEnabled ? "eye.slash" : "eye")
                }
                Button(role: .destructive) {
                    state.removeTransition(id: sel.id)
                } label: {
                    Label("删除选中转场", systemImage: "trash")
                }
            }
        }
    }

    private func transitionBlockVisual(_ seg: VideoTransitionSegment, x: CGFloat, width: CGFloat) -> some View {
        let isSelected = state.selectedTransitionId == seg.id
        let isHovered = hoveredSegId == seg.id
        let fill = seg.isEnabled ? EditorTrackColors.transitionPrimary : EditorTrackColors.disabled

        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(fill.opacity(isHovered ? 0.92 : 0.82))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isSelected ? Color.white : Color.white.opacity(0.22), lineWidth: isSelected ? 1.8 : 0.75)
                )

            HStack(spacing: 4) {
                Image(systemName: seg.style.iconName)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(seg.style.rawValue)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                if width > 96 {
                    Spacer(minLength: 0)
                    Text(String(format: "%.1fs", seg.duration))
                        .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.white.opacity(0.2)))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, handleW + 2)
        }
        .frame(width: width, height: trackHeight - 4)
        .offset(x: x)
        .opacity(seg.isEnabled ? 1 : 0.55)
        .allowsHitTesting(false)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                if dragMode == .none {
                    guard let (seg, lay) = hitTest(atX: value.startLocation.x) else { return }
                    dragSegmentId = seg.id
                    dragInitialStart = seg.startTime
                    dragInitialEnd = seg.endTime
                    dragPreview = seg
                    if value.startLocation.x <= lay.start + handleW {
                        dragMode = .startEdge
                    } else if value.startLocation.x >= lay.end - handleW {
                        dragMode = .endEdge
                    } else {
                        dragMode = .position
                    }
                    state.selectTransition(id: seg.id)
                    state.beginTransitionEdit(id: seg.id)
                }
                guard let id = dragSegmentId,
                      timelineWidth > 0,
                      let seg = state.transitions.first(where: { $0.id == id }) else { return }
                let deltaTime = TimeInterval(value.translation.width / timelineWidth) * videoDuration
                let initialDuration = dragInitialEnd - dragInitialStart
                var preview = seg
                switch dragMode {
                case .none: return
                case .position:
                    preview.startTime = max(0, min(dragInitialStart + deltaTime, max(0, videoDuration - initialDuration)))
                    preview.duration = initialDuration
                case .startEdge:
                    let maxStart = max(0, dragInitialEnd - VideoTransitionSegment.minDuration)
                    let minStart = max(0, dragInitialEnd - VideoTransitionSegment.maxDuration)
                    let clampedStart = max(minStart, min(dragInitialStart + deltaTime, maxStart))
                    preview.startTime = clampedStart
                    preview.duration = max(VideoTransitionSegment.minDuration, min(VideoTransitionSegment.maxDuration, dragInitialEnd - clampedStart))
                case .endEdge:
                    let newEnd = max(dragInitialStart + VideoTransitionSegment.minDuration, min(videoDuration, dragInitialEnd + deltaTime))
                    preview.startTime = dragInitialStart
                    preview.duration = max(VideoTransitionSegment.minDuration, min(VideoTransitionSegment.maxDuration, newEnd - dragInitialStart))
                }
                if let resolved = state.resolvedTransitionSegment(id: id, startTime: preview.startTime, duration: preview.duration) {
                    dragPreview = resolved
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - lastUpdateTime >= 1.0 / 30.0 {
                        state.updateTransition(id: id, startTime: resolved.startTime, duration: resolved.duration)
                        lastUpdateTime = now
                    }
                }
            }
            .onEnded { _ in
                if let id = dragSegmentId, let preview = dragPreview {
                    state.updateTransition(id: id, startTime: preview.startTime, duration: preview.duration)
                    state.endTransitionEdit(id: id)
                }
                dragMode = .none
                dragSegmentId = nil
                dragPreview = nil
            }
    }

    private func layout(for start: TimeInterval, end: TimeInterval) -> (start: CGFloat, end: CGFloat, width: CGFloat) {
        let sx = CGFloat(max(0, min(start, videoDuration)) / videoDuration) * timelineWidth
        let ex = CGFloat(max(start, min(end, videoDuration)) / videoDuration) * timelineWidth
        let vw = min(timelineWidth, max(minVisualW, ex - sx))
        let clampedX = max(0, min(sx, timelineWidth - vw))
        return (clampedX, clampedX + vw, vw)
    }

    private func hitTest(atX x: CGFloat) -> (VideoTransitionSegment, (start: CGFloat, end: CGFloat, width: CGFloat))? {
        for seg in state.transitions.reversed() {
            let lay = layout(for: seg.startTime, end: seg.endTime)
            if x >= lay.start, x <= lay.end {
                return (seg, lay)
            }
        }
        return nil
    }
}
