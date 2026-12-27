import AVFoundation
import AppKit
import Combine
import CoreImage
import Foundation
import SwiftUI

// MARK: - 1. 实时倍速预览控制器

private nonisolated final class VideoEditorPreviewRateController: @unchecked Sendable {
    struct Span: Sendable {
        let start: TimeInterval
        let end: TimeInterval
        let rate: Float
    }

    private let player: AVPlayer
    private let queue = DispatchQueue(label: "com.nolin.LiteView.video-editor.preview-rate", qos: .userInitiated)
    private var spans: [Span] = []
    private var item: AVPlayerItem?
    private var enabled = false
    private var wantsPlayback = false
    private var generation = 0
    private var boundaryObserver: Any?
    private var periodicObserver: Any?
    private var seekLandingTimer: DispatchSourceTimer?
    private var pendingSeekTarget: TimeInterval?
    private var seekLandingReady = false
    private var seekLandingDeadline: TimeInterval = 0
    private static let seekLandingTimeout: TimeInterval = 1.8

    init(player: AVPlayer) {
        self.player = player
    }

    @discardableResult
    func configure(spans: [Span], item: AVPlayerItem?, enabled: Bool, wantsPlayback: Bool) -> Int {
        let currentGen = queue.sync {
            generation += 1
            self.spans = spans
            self.item = item
            self.enabled = enabled
            self.wantsPlayback = wantsPlayback
            self.seekLandingTimer?.cancel()
            self.seekLandingTimer = nil
            self.pendingSeekTarget = nil
            self.seekLandingReady = false
            self.seekLandingDeadline = 0
            return generation
        }
        removeObservers()

        if item != nil, spans.contains(where: { abs($0.rate - 1) > 0.001 }) {
            let boundaries = zip(spans, spans.dropFirst()).compactMap { prev, next -> NSValue? in
                guard abs(prev.rate - next.rate) > 0.001 else { return nil }
                return NSValue(time: CMTime(seconds: next.start, preferredTimescale: 600))
            }
            if !boundaries.isEmpty {
                boundaryObserver = player.addBoundaryTimeObserver(forTimes: boundaries, queue: DispatchQueue.main) { [weak self] in
                    self?.scheduleReconcileOnMain(expectedGeneration: currentGen)
                }
            }
            periodicObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                queue: DispatchQueue.main
            ) { [weak self] _ in
                self?.scheduleReconcileOnMain(expectedGeneration: currentGen)
            }
        }

        scheduleReconcileOnMain(expectedGeneration: currentGen)
        return currentGen
    }

    func setEnabled(_ enabled: Bool) {
        let currentGen = queue.sync {
            self.enabled = enabled
            return generation
        }
        if enabled {
            scheduleReconcileOnMain(expectedGeneration: currentGen)
        }
    }

    func setPlaybackIntent(_ wantsPlayback: Bool) {
        let currentGen = queue.sync {
            self.wantsPlayback = wantsPlayback
            if !wantsPlayback { enabled = false }
            return generation
        }
        if wantsPlayback {
            DispatchQueue.main.async { [weak self] in
                self?.performStartPlaybackIfReadyOnMain(expectedGeneration: currentGen)
            }
        }
    }

    func awaitSeekLanding(at sourceTime: TimeInterval, ifGeneration expectedGen: Int) {
        queue.sync {
            guard generation == expectedGen else { return }
            pendingSeekTarget = sourceTime
            seekLandingReady = false
            seekLandingDeadline = ProcessInfo.processInfo.systemUptime + Self.seekLandingTimeout
            seekLandingTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(8), repeating: .milliseconds(8))
            timer.setEventHandler { [weak self] in
                self?.checkSeekLanding(expectedGeneration: expectedGen)
            }
            seekLandingTimer = timer
            timer.resume()
        }
    }

    func resumeAfterSeek(ifGeneration expectedGen: Int) {
        queue.async { [weak self] in
            guard let self, self.generation == expectedGen else { return }
            self.finishSeekLanding()
        }
    }

    func invalidate() {
        queue.sync {
            generation += 1
            enabled = false
            wantsPlayback = false
            seekLandingTimer?.cancel()
            seekLandingTimer = nil
            pendingSeekTarget = nil
            seekLandingReady = false
            seekLandingDeadline = 0
        }
        if Thread.isMainThread {
            removeObservers()
        } else {
            let bObs = boundaryObserver
            let pObs = periodicObserver
            boundaryObserver = nil
            periodicObserver = nil
            let p = player
            DispatchQueue.main.async {
                if let bObs { p.removeTimeObserver(bObs) }
                if let pObs { p.removeTimeObserver(pObs) }
            }
        }
    }

    private func removeObservers() {
        if let boundaryObserver {
            player.removeTimeObserver(boundaryObserver)
            self.boundaryObserver = nil
        }
        if let periodicObserver {
            player.removeTimeObserver(periodicObserver)
            self.periodicObserver = nil
        }
    }

    private func checkSeekLanding(expectedGeneration: Int) {
        guard generation == expectedGeneration,
              let target = pendingSeekTarget,
              let targetItem = item else { return }
        if ProcessInfo.processInfo.systemUptime >= seekLandingDeadline {
            finishSeekLanding()
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.player.currentItem === targetItem else { return }
            let time = self.player.currentTime()
            guard time.isNumeric else { return }
            if abs(CMTimeGetSeconds(time) - target) <= 0.05 {
                self.queue.async { [weak self] in
                    guard let self, self.generation == expectedGeneration, self.pendingSeekTarget == target else { return }
                    self.finishSeekLanding()
                }
            }
        }
    }

    private func finishSeekLanding() {
        let shouldStart = (generation, wantsPlayback)
        seekLandingTimer?.cancel()
        seekLandingTimer = nil
        pendingSeekTarget = nil
        seekLandingReady = true
        if shouldStart.1 {
            DispatchQueue.main.async { [weak self] in
                self?.performStartPlaybackIfReadyOnMain(expectedGeneration: shouldStart.0)
            }
        }
    }

    private func scheduleReconcileOnMain(expectedGeneration: Int) {
        DispatchQueue.main.async { [weak self] in
            self?.performReconcileOnMain(expectedGeneration: expectedGeneration)
        }
    }

    private func performStartPlaybackIfReadyOnMain(expectedGeneration: Int) {
        let snapshot: (item: AVPlayerItem, spans: [Span])? = queue.sync {
            guard generation == expectedGeneration, wantsPlayback, seekLandingReady, let item else {
                return nil
            }
            enabled = true
            return (item, spans)
        }
        guard let snapshot, player.currentItem === snapshot.item else { return }
        let time = player.currentTime()
        guard time.isNumeric else { return }
        let sourceTime = CMTimeGetSeconds(time)
        let targetRate = snapshot.spans.first(where: { sourceTime >= $0.start && sourceTime < $0.end })?.rate ?? 1
        player.defaultRate = targetRate
        if player.rate == 0 {
            player.play()
        } else if abs(player.rate - targetRate) > 0.001 {
            player.rate = targetRate
        }
        NotificationCenter.default.post(name: Notification.Name("PlaneVideoEditorDidStartPlayback"), object: player)
    }

    private func performReconcileOnMain(expectedGeneration: Int) {
        let snapshot: (item: AVPlayerItem, spans: [Span])? = queue.sync {
            guard generation == expectedGeneration, enabled, let item else {
                return nil
            }
            return (item, spans)
        }
        guard let snapshot, player.currentItem === snapshot.item else { return }
        let time = player.currentTime()
        guard time.isNumeric else { return }
        let sourceTime = CMTimeGetSeconds(time)
        let targetRate = snapshot.spans.first(where: { sourceTime >= $0.start && sourceTime < $0.end })?.rate ?? 1
        if abs(player.defaultRate - targetRate) > 0.001 {
            player.defaultRate = targetRate
        }
        if player.rate > 0, abs(player.rate - targetRate) > 0.001 {
            player.rate = targetRate
        }
    }
}

// MARK: - 2. 高频播放状态隔离类

@MainActor
final class VideoEditorPlaybackState: ObservableObject {
    @Published private(set) var currentTime: CMTime = .zero
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isScrubbing: Bool = false

    func setCurrentTime(_ time: CMTime) {
        if CMTimeCompare(currentTime, time) != 0 {
            currentTime = time
        }
    }

    func setPlaying(_ playing: Bool) {
        if isPlaying != playing {
            isPlaying = playing
        }
    }

    func setScrubbing(_ scrubbing: Bool) {
        if isScrubbing != scrubbing {
            isScrubbing = scrubbing
        }
    }
}

// MARK: - 3. 主视频编辑器状态引擎

@MainActor
final class VideoEditorState: ObservableObject {
    // 源媒体
    let sourceURL: URL
    let asset: AVURLAsset
    let player: AVPlayer
    let playbackState = VideoEditorPlaybackState()
    let timelineViewport = VideoEditorTimelineViewport()
    let clipThumbnailCache = VideoEditorClipThumbnailCache()

    // 元数据
    @Published private(set) var duration: CMTime = .zero
    @Published private(set) var naturalSize: CGSize = .zero
    @Published private(set) var audioTrackRoles: [VideoEditorAudioTrackRole] = []
    @Published private(set) var gifFrameCount: Int = 0
    @Published private(set) var gifDuration: Double = 0

    // 导航面板标签（右侧五栏：剪辑 / 运镜 / 音频 / 画布 / 导出；可切换画面编辑 调整/滤镜）
    @Published var activeTab: VideoEditorTab = .edit
    @Published var isPictureEditPanelActive: Bool = false {
        didSet {
            if isPictureEditPanelActive {
                refreshPictureEditAssetsIfNeeded()
            }
        }
    }
    @Published var pictureEditTab: VideoPictureEditTab = .adjust {
        didSet {
            if isPictureEditPanelActive {
                refreshPictureEditAssetsIfNeeded()
            }
        }
    }
    @Published var isComparingOriginal: Bool = false {
        didSet {
            if isComparingOriginal && isPlaying {
                pause()
            }
            refreshPreviewPictureFilterComposition()
            syncSecondaryAudioPlayers()
        }
    }
    @Published var isLooping: Bool = true

    // 时间线轨道显示
    @Published var isZoomTrackVisible: Bool = true
    @Published var isTransitionTrackVisible: Bool = true
    @Published var isSpeedTrackVisible: Bool = true

    // 片段序列
    @Published private(set) var clips: [TimelineClip] = [] {
        didSet {
            guard clips != oldValue else { return }
            invalidateTimelineCaches()
            scheduleSpeedPreviewRebuild()
            updateHasUnsavedChanges()
            updateClipActionAvailability()
        }
    }
    @Published private(set) var selectedClipId: UUID? = nil
    @Published private(set) var canSplitAtPlayhead: Bool = false
    @Published private(set) var canDeleteSelectedClip: Bool = false

    // 运镜片段
    @Published var zoomSegments: [ZoomSegment] = [] {
        didSet {
            guard zoomSegments != oldValue else { return }
            rebuildAutoFocusPaths(for: zoomSegments)
            updateHasUnsavedChanges()
        }
    }
    @Published var selectedZoomId: UUID? = nil
    @Published var zoomTransitionDuration: TimeInterval = ZoomCalculator.defaultTransitionDuration {
        didSet {
            let clamped = ZoomCalculator.clampTransitionDuration(zoomTransitionDuration)
            if abs(clamped - zoomTransitionDuration) > 0.0001 {
                zoomTransitionDuration = clamped
            }
            updateHasUnsavedChanges()
        }
    }

    // 变速片段
    @Published var speedSegments: [SpeedSegment] = [] {
        didSet {
            guard speedSegments != oldValue else { return }
            cachedSequenceMap = nil
            scheduleSpeedPreviewRebuild()
            updateHasUnsavedChanges()
            recalculateEstimatedFileSize()
        }
    }
    @Published var selectedSpeedId: UUID? = nil

    // 转场片段（在运镜标签页管理）
    @Published var transitions: [VideoTransitionSegment] = [] {
        didSet {
            guard transitions != oldValue else { return }
            updateHasUnsavedChanges()
        }
    }
    @Published var selectedTransitionId: UUID? = nil

    // 音频控制（原声音量/变调变声 + 背景音乐添加与变调）
    @Published var isMuted: Bool = false {
        didSet {
            syncEffectiveMuteAndVolumes()
            updateHasUnsavedChanges()
            recalculateEstimatedFileSize()
        }
    }
    @Published var originalAudioSettings: VideoAudioTrackSettings = .init() {
        didSet {
            guard originalAudioSettings != oldValue else { return }
            if originalAudioSettings.isMuted != isMuted {
                isMuted = originalAudioSettings.isMuted
            }
            scheduleOriginalAudioFXRefresh(oldValue: oldValue)
            syncEffectiveMuteAndVolumes()
            updateHasUnsavedChanges()
            recalculateEstimatedFileSize()
        }
    }
    @Published var backgroundMusic: VideoBackgroundMusicTrack? = nil {
        didSet {
            guard backgroundMusic != oldValue else { return }
            scheduleBGMPlayerRefresh(oldValue: oldValue)
            updateHasUnsavedChanges()
            recalculateEstimatedFileSize()
        }
    }
    @Published var isProcessingAudioFX: Bool = false
    @Published var selectedAudioEditTarget: VideoAudioEditTarget = .original

    // 画面编辑状态（调整 & 滤镜，切换视频/画面编辑不丢失）
    @Published var colorAdjustments: ColorAdjustments = ColorAdjustments() {
        didSet {
            guard colorAdjustments != oldValue else { return }
            schedulePreviewPictureCompositionRefresh()
            updateHasUnsavedChanges()
        }
    }
    @Published var filterSettings: FilterSettings = FilterSettings() {
        didSet {
            guard filterSettings != oldValue else { return }
            schedulePreviewPictureCompositionRefresh()
            updateHasUnsavedChanges()
        }
    }
    @Published var filterThumbnails: [PhotoFilterPreset: CGImage] = [:]
    @Published var lightScrubStrip: [CGImage] = []
    @Published var colorScrubStrip: [CGImage] = []
    @Published var bwScrubStrip: [CGImage] = []
    @Published var histogramData: HistogramData? = nil
    @Published var activeSamplerMode: CanvasSamplerMode? = nil
    @Published var selectedCurveChannel: AdjustChannel = .rgb
    @Published var selectedLevelsChannel: AdjustChannel = .rgb
    @Published var selectedSelectiveColorTarget: SelectiveColorTarget = .red

    private var posterCIImage: CIImage?
    private var pictureAssetsLoaded = false
    private var isLoadingPictureAssets = false
    private var pictureFilterRefreshTask: Task<Void, Never>?
    private var pictureFilterBuildTask: Task<Void, Never>?
    private var pictureFilterRevision: UInt64 = 0
    private var audioMixTask: Task<Void, Never>?
    private var audioMixRevision: UInt64 = 0
    private var secondaryGainTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var secondaryGainRevisions: [ObjectIdentifier: UInt64] = [:]
    private var bgmPlayer: AVPlayer?
    private var bgmEndObserver: Any?
    private var processedOrigPlayer: AVPlayer?
    private var processedOrigTempURL: URL?
    private var processedBGMTempURL: URL?
    private var origAudioFXTask: Task<Void, Never>?
    private var bgmAudioFXTask: Task<Void, Never>?
    private var initialLoadTask: Task<Void, Never>?
    private var frameExtractionTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?

    // 画布与背景样式
    @Published var backgroundStyle: VideoEditorBackgroundStyle = .none {
        didSet {
            handleBackgroundStyleChange()
            updateHasUnsavedChanges()
            recalculateEstimatedFileSize()
        }
    }
    @Published var backgroundPadding: CGFloat = 0 {
        didSet {
            updateHasUnsavedChanges()
            recalculateEstimatedFileSize()
        }
    }
    @Published var backgroundShadowIntensity: CGFloat = 0 {
        didSet {
            updateHasUnsavedChanges()
        }
    }
    @Published var backgroundCornerRadius: CGFloat = 0 {
        didSet {
            updateHasUnsavedChanges()
        }
    }
    @Published var backgroundAlignment: VideoEditorImageAlignment = .center {
        didSet {
            updateHasUnsavedChanges()
        }
    }
    @Published var backgroundAspectRatio: VideoEditorAspectRatioOption = .auto {
        didSet {
            if !isSyncingAspectAndDimensionPreset {
                isSyncingAspectAndDimensionPreset = true
                defer { isSyncingAspectAndDimensionPreset = false }
                if let ratioPreset = backgroundAspectRatio.correspondingDimensionPreset {
                    if exportSettings.dimensionPreset != ratioPreset {
                        exportSettings.dimensionPreset = ratioPreset
                    }
                } else if ExportDimensionPreset.aspectPresets.contains(exportSettings.dimensionPreset) {
                    exportSettings.dimensionPreset = .original
                }
            }
            updateHasUnsavedChanges()
            recalculateEstimatedFileSize()
        }
    }
    @Published private(set) var cachedBackgroundImage: NSImage?
    @Published private(set) var cachedBlurredImage: NSImage?

    // 导出设置与状态
    @Published var exportSettings: ExportSettings = .init() {
        didSet {
            if !isSyncingAspectAndDimensionPreset && exportSettings.dimensionPreset != oldValue.dimensionPreset {
                isSyncingAspectAndDimensionPreset = true
                defer { isSyncingAspectAndDimensionPreset = false }
                switch exportSettings.dimensionPreset {
                case .ratio16x9:
                    if backgroundAspectRatio != .ratio16x9 { backgroundAspectRatio = .ratio16x9 }
                case .ratio4x3:
                    if backgroundAspectRatio != .ratio4x3 { backgroundAspectRatio = .ratio4x3 }
                case .ratio1x1:
                    if backgroundAspectRatio != .ratio1x1 { backgroundAspectRatio = .ratio1x1 }
                case .ratio9x16:
                    if backgroundAspectRatio != .ratio9x16 { backgroundAspectRatio = .ratio9x16 }
                case .original, .percent90, .percent75, .percent50, .percent25, .custom:
                    if backgroundAspectRatio != .auto {
                        backgroundAspectRatio = .auto
                    }
                }
            }
            updateHasUnsavedChanges()
            recalculateEstimatedFileSize()
        }
    }
    @Published private(set) var estimatedFileSize: Int64 = 0
    @Published var isExporting: Bool = false
    @Published var exportProgress: Float = 0
    @Published var exportStatusMessage: String = "正在准备导出..."
    @Published private(set) var editorNotice: String? = nil
    var onCancelExport: (() -> Void)?

    var hasOriginalAudioTrack: Bool {
        !audioTrackRoles.isEmpty
    }

    func showNotice(_ message: String) {
        noticeTask?.cancel()
        editorNotice = message
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.editorNotice == message {
                self.editorNotice = nil
            }
        }
    }

    // 撤销 / 前进
    @Published var hasUnsavedChanges: Bool = false
    @Published private(set) var canUndo: Bool = false
    @Published private(set) var canRedo: Bool = false

    // 帧缩略图条
    @Published private(set) var frameThumbnails: [NSImage] = []
    @Published private(set) var isExtractingFrames: Bool = false

    // 自动跟随数据
    @Published private(set) var recordingMetadata: RecordingMetadataLite?
    @Published private(set) var autoFocusPaths: [UUID: [AutoFocusCameraSample]] = [:]
    @Published private(set) var autoFocusPathRevision: UInt64 = 0

    // 私有缓存与播放管线
    private var initialClips: [TimelineClip] = []
    private var gifTrimStart: CMTime = .zero
    private var gifTrimEnd: CMTime = .zero

    private var cachedPlacements: [TimelineSequence.Placement]?
    private var cachedPlacementLookup: [UUID: TimelineSequence.Placement]?
    private var cachedPlaybackPlacements: [TimelineSequence.Placement]?
    private var cachedSequenceMap: TimelineSequenceMap?
    private var cachedSequenceDuration: TimeInterval?
    private var cachedTimelineDuration: CMTime?
    private var mappedAutoFocusPaths: [UUID: [AutoFocusCameraSample]] = [:]
    private var timelineLayoutRevision: UInt64 = 0
    private var clipAssets: [URL: AVURLAsset] = [:]

    private let primaryPlayerItem: AVPlayerItem
    private var activeItemSource: TimelineClip.Source?
    private var activeClipId: UUID?
    private var internalSeekToken: UUID?
    private var handoffSeekInFlight = false
    private var handoffSeekToken: UUID?

    private struct SpeedPreviewCompositorContext {
        let composition: AVMutableComposition
        let primaryTransform: CGAffineTransform
        let clipSegments: [CompositorClipSegment]
        let trackTransforms: [CMPersistentTrackID: CGAffineTransform]
        let frameDuration: CMTime
        let renderSize: CGSize
    }

    private var speedPreviewItem: AVPlayerItem?
    private var speedPreviewCompositorContext: SpeedPreviewCompositorContext?
    private var speedPreviewIsPreparing = false
    private var speedPreviewBuildFailed = false
    private var speedPreviewRevision = 0
    private var speedPreviewBuildTask: Task<Void, Never>?
    private var speedTrackDragInProgress = false
    private var speedTrackDragDidChange = false

    private var clipTrimOriginal: TimelineClip?
    private var zoomEditOriginals: [UUID: ZoomSegment] = [:]
    private var speedEditOriginals: [UUID: SpeedSegment] = [:]
    private var transitionEditOriginals: [UUID: VideoTransitionSegment] = [:]
    private var interruptedZoomEdits = Set<UUID>()
    private var interruptedSpeedEdits = Set<UUID>()
    private var interruptedTransitionEdits = Set<UUID>()

    private var timeObserver: Any?
    private var timeObserverGeneration = 0
    private var lastTimeObserverUpdate: TimeInterval = 0
    private var previewRateController: VideoEditorPreviewRateController?
    private var endObserver: NSObjectProtocol?
    private let autoFocusWorker = VideoEditorAutoFocusWorker()
    private var autoFocusBuildTask: Task<Void, Never>?
    private var mappedAutoFocusBuildTask: Task<Void, Never>?
    private var autoFocusRequestRevision: UInt64 = 0
    private var estimateTask: Task<Void, Never>?
    private var estimateRevision: UInt64 = 0
    private var loadingBackgroundURL: URL?
    private var isPerformanceWorkClosed = false
    private var isSyncingAspectAndDimensionPreset = false
    private let initialExportFormat: VideoEditorExportFormat
    private var pendingZoomTransitionOrigin: TimeInterval?
    private var pendingBackgroundEditOrigin: (
        style: VideoEditorBackgroundStyle,
        padding: CGFloat,
        shadow: CGFloat,
        corner: CGFloat,
        alignment: VideoEditorImageAlignment,
        aspectRatio: VideoEditorAspectRatioOption
    )?

    private var undoStack: [EditorAction] = []
    private var redoStack: [EditorAction] = []
    private let maxUndoStackSize = 50
    private var isUndoingOrRedoing = false

    // MARK: - 计算属性

    var isGIF: Bool {
        sourceURL.pathExtension.lowercased() == "gif"
    }

    var currentTime: CMTime { playbackState.currentTime }
    var isPlaying: Bool { playbackState.isPlaying }
    var isScrubbing: Bool { playbackState.isScrubbing }
    var filename: String { sourceURL.lastPathComponent }

    var hasMouseTrackingData: Bool {
        !(recordingMetadata?.mouseSamples.isEmpty ?? true)
    }

    var placements: [TimelineSequence.Placement] {
        if let cached = cachedPlacements { return cached }
        let laid = TimelineSequence.layout(clips)
        cachedPlacements = laid
        return laid
    }

    var playbackPlacements: [TimelineSequence.Placement] {
        if let cached = cachedPlaybackPlacements { return cached }
        let laid = TimelineSequence.playableLayout(clips)
        cachedPlaybackPlacements = laid
        return laid
    }

    var sequenceDuration: TimeInterval {
        if let cached = cachedSequenceDuration { return cached }
        let value = TimelineSequence.playableDuration(clips)
        cachedSequenceDuration = value
        return value
    }

    var sequenceMap: TimelineSequenceMap {
        if let cached = cachedSequenceMap { return cached }
        let map = TimelineSequenceMap(clips: clips, speedSegments: speedSegments)
        cachedSequenceMap = map
        return map
    }

    var timelineDuration: CMTime {
        if isGIF { return duration }
        if let cached = cachedTimelineDuration { return cached }
        let value = CMTime(seconds: TimelineSequence.duration(clips), preferredTimescale: 600)
        cachedTimelineDuration = value
        return value
    }

    var effectiveOutputDuration: CMTime {
        if isGIF { return CMTimeSubtract(gifTrimEnd, gifTrimStart) }
        return CMTime(seconds: sequenceMap.outputDuration, preferredTimescale: 600)
    }

    var hasSpeedSegments: Bool {
        speedSegments.contains { $0.isEnabled && abs($0.rate - 1.0) > 0.001 }
    }

    var hasSequenceEdits: Bool {
        clips.count > 1 || clips.contains { !$0.isPrimary }
    }

    var selectedClip: TimelineClip? {
        guard let id = selectedClipId else { return nil }
        return clips.first { $0.id == id }
    }

    var selectedZoomSegment: ZoomSegment? {
        guard let id = selectedZoomId else { return nil }
        return zoomSegments.first { $0.id == id }
    }

    var selectedSpeedSegment: SpeedSegment? {
        guard let id = selectedSpeedId else { return nil }
        return speedSegments.first { $0.id == id }
    }

    var targetClip: TimelineClip? {
        selectedClip ?? activePlacement?.clip
    }

    var activePlacement: TimelineSequence.Placement? {
        TimelineSequence.activePlacement(at: CMTimeGetSeconds(currentTime), in: placements)
    }

    var formattedDuration: String { Self.formatShortTime(CMTimeGetSeconds(duration)) }
    var formattedCurrentTime: String { Self.formatPrecisionTime(CMTimeGetSeconds(currentTime)) }
    var formattedOutputDuration: String { Self.formatPrecisionTime(CMTimeGetSeconds(effectiveOutputDuration)) }
    var resolutionString: String {
        guard naturalSize.width > 0, naturalSize.height > 0 else { return "—" }
        return "\(Int(naturalSize.width)) × \(Int(naturalSize.height))"
    }

    var isClean: Bool {
        !hasUnsavedChanges
    }

    // MARK: - 初始化与释放

    init(url: URL, initialTime: CMTime = .zero, isMuted: Bool = false) {
        let std = url.standardizedFileURL
        self.sourceURL = std
        self.asset = AVURLAsset(url: std)
        let item = AVPlayerItem(asset: asset)
        self.primaryPlayerItem = item
        self.player = AVPlayer(playerItem: item)
        self.player.isMuted = isMuted
        self.isMuted = isMuted
        self.previewRateController = VideoEditorPreviewRateController(player: player)
        self.recordingMetadata = RecordingMetadataLite.loadSidecar(for: std)

        let initialFormat: VideoEditorExportFormat = std.pathExtension.lowercased() == "mov" ? .mov : .mp4
        self.initialExportFormat = initialFormat
        self.exportSettings.format = initialFormat

        setupTimeObserver()
        setupEndObserver()
        didStartPlaybackObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("PlaneVideoEditorDidStartPlayback"),
            object: player,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isPerformanceWorkClosed, self.isPlaying else { return }
                self.syncSecondaryAudioTimes(to: CMTimeGetSeconds(self.currentTime))
                self.syncSecondaryAudioPlayers()
            }
        }

        initialLoadTask = Task { @MainActor [weak self] in
            guard let self, !self.isPerformanceWorkClosed else { return }
            await self.loadMetadata()
            guard !Task.isCancelled, !self.isPerformanceWorkClosed else { return }
            if CMTimeGetSeconds(initialTime) > 0.01 {
                self.seek(to: initialTime)
            }
            await self.extractFrames()
        }
    }

    private var didStartPlaybackObserver: NSObjectProtocol?

    deinit {
        previewRateController?.invalidate()
        initialLoadTask?.cancel()
        frameExtractionTask?.cancel()
        speedPreviewBuildTask?.cancel()
        autoFocusBuildTask?.cancel()
        mappedAutoFocusBuildTask?.cancel()
        estimateTask?.cancel()
        pictureFilterRefreshTask?.cancel()
        pictureFilterBuildTask?.cancel()
        audioMixTask?.cancel()
        noticeTask?.cancel()
        origAudioFXTask?.cancel()
        bgmAudioFXTask?.cancel()
        for task in secondaryGainTasks.values {
            task.cancel()
        }
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let bgmEndObserver {
            NotificationCenter.default.removeObserver(bgmEndObserver)
        }
        if let didStartPlaybackObserver {
            NotificationCenter.default.removeObserver(didStartPlaybackObserver)
        }
        if let url = processedOrigTempURL {
            try? FileManager.default.removeItem(at: url)
        }
        if let url = processedBGMTempURL {
            try? FileManager.default.removeItem(at: url)
        }
        let mainPlayer = player
        let timeObs = timeObserver
        let bgmP = bgmPlayer
        let procP = processedOrigPlayer
        if Thread.isMainThread {
            mainPlayer.pause()
            bgmP?.pause()
            procP?.pause()
            if let timeObs {
                mainPlayer.removeTimeObserver(timeObs)
            }
        } else {
            DispatchQueue.main.async {
                mainPlayer.pause()
                bgmP?.pause()
                procP?.pause()
                if let timeObs {
                    mainPlayer.removeTimeObserver(timeObs)
                }
            }
        }
    }

    func cleanup() {
        isPerformanceWorkClosed = true
        player.pause()
        bgmPlayer?.pause()
        processedOrigPlayer?.pause()
        previewRateController?.invalidate()
        initialLoadTask?.cancel()
        initialLoadTask = nil
        frameExtractionTask?.cancel()
        frameExtractionTask = nil
        speedPreviewBuildTask?.cancel()
        speedPreviewCompositorContext = nil
        autoFocusBuildTask?.cancel()
        mappedAutoFocusBuildTask?.cancel()
        estimateTask?.cancel()
        pictureFilterRefreshTask?.cancel()
        pictureFilterBuildTask?.cancel()
        audioMixTask?.cancel()
        noticeTask?.cancel()
        for task in secondaryGainTasks.values {
            task.cancel()
        }
        secondaryGainTasks.removeAll()
        origAudioFXTask?.cancel()
        bgmAudioFXTask?.cancel()
        if let observer = timeObserver {
            player.removeTimeObserver(observer)
            timeObserver = nil
        }
        if let observer = endObserver {
            NotificationCenter.default.removeObserver(observer)
            endObserver = nil
        }
        if let bgmEndObserver {
            NotificationCenter.default.removeObserver(bgmEndObserver)
            self.bgmEndObserver = nil
        }
        if let didStartPlaybackObserver {
            NotificationCenter.default.removeObserver(didStartPlaybackObserver)
            self.didStartPlaybackObserver = nil
        }
        bgmPlayer?.replaceCurrentItem(with: nil)
        bgmPlayer = nil
        processedOrigPlayer?.replaceCurrentItem(with: nil)
        processedOrigPlayer = nil
        if let url = processedOrigTempURL {
            try? FileManager.default.removeItem(at: url)
            processedOrigTempURL = nil
        }
        if let url = processedBGMTempURL {
            try? FileManager.default.removeItem(at: url)
            processedBGMTempURL = nil
        }
        player.replaceCurrentItem(with: nil)
    }

    // MARK: - 元数据与缩略图加载

    func loadMetadata() async {
        if isGIF {
            if let meta = GIFResizer.metadata(for: sourceURL) {
                naturalSize = meta.size
                gifFrameCount = meta.frameCount
                gifDuration = meta.duration
                duration = CMTime(seconds: meta.duration, preferredTimescale: 600)
                gifTrimEnd = duration
            }
            recalculateEstimatedFileSize(immediate: true)
            return
        }

        do {
            let loadedDuration = try await asset.load(.duration)
            guard !isPerformanceWorkClosed else { return }
            duration = loadedDuration

            if let track = try await asset.loadTracks(withMediaType: .video).first {
                guard !isPerformanceWorkClosed else { return }
                let rawSize = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let transformed = rawSize.applying(transform)
                naturalSize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
            }

            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard !isPerformanceWorkClosed else { return }
            audioTrackRoles = VideoEditorAudioTrackRole.roles(forAudioTrackCount: audioTracks.count)

            if clips.isEmpty {
                let rawDur = CMTimeGetSeconds(loadedDuration)
                let actualDur = (rawDur.isFinite && rawDur > 0) ? rawDur : 0.05
                let seed = TimelineClip(source: .primary, sourceDuration: actualDur)
                clips = [seed]
                initialClips = clips
                selectedClipId = seed.id
                activeClipId = seed.id
                activeItemSource = .primary
            }

            updateClipActionAvailability()
            updateHasUnsavedChanges()
            recalculateEstimatedFileSize(immediate: true)
        } catch {
            print("Failed to load video editor metadata: \(error)")
        }
    }

    func extractFrames() async {
        guard !isGIF, !isPerformanceWorkClosed else { return }
        let totalSeconds = CMTimeGetSeconds(duration)
        guard totalSeconds > 0 else { return }

        frameExtractionTask?.cancel()
        isExtractingFrames = true
        defer { isExtractingFrames = false }

        let targetCount = (naturalSize.width * naturalSize.height >= 4_000_000) ? 16 : 24
        let tolerance: CMTime = (naturalSize.width * naturalSize.height >= 4_000_000)
            ? CMTime(value: 1, timescale: 24)
            : .zero
        let url = sourceURL

        let workTask = Task.detached(priority: .userInitiated) { () -> [CGImage] in
            var slots: [CGImage?] = Array(repeating: nil, count: targetCount)
            autoreleasepool {
                let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 120, height: 68)
                gen.requestedTimeToleranceBefore = tolerance
                gen.requestedTimeToleranceAfter = tolerance

                for i in 0 ..< targetCount {
                    if Task.isCancelled {
                        gen.cancelAllCGImageGeneration()
                        return
                    }
                    let progress = (Double(i) + 0.5) / Double(targetCount)
                    let time = CMTime(seconds: totalSeconds * progress, preferredTimescale: 600)
                    if let cg = try? gen.copyCGImage(at: time, actualTime: nil) {
                        slots[i] = cg
                    }
                }
            }
            guard !Task.isCancelled else { return [] }

            var lastGood: CGImage?
            for i in 0 ..< targetCount {
                if let img = slots[i] { lastGood = img } else { slots[i] = lastGood }
            }
            var nextGood: CGImage?
            for i in stride(from: targetCount - 1, through: 0, by: -1) {
                if let img = slots[i] { nextGood = img } else { slots[i] = nextGood }
            }
            return slots.compactMap { $0 }
        }
        frameExtractionTask = Task { _ = await workTask.value }
        let cgImages = await withTaskCancellationHandler {
            await workTask.value
        } onCancel: {
            workTask.cancel()
        }
        frameExtractionTask = nil

        guard !Task.isCancelled, !isPerformanceWorkClosed, !cgImages.isEmpty else { return }
        frameThumbnails = cgImages.map { NSImage(cgImage: $0, size: NSSize(width: 120, height: 68)) }
    }

    // MARK: - 播放与拖动控制

    func play() {
        if speedPreviewBuildFailed {
            playbackState.setPlaying(true)
            scheduleSpeedPreviewRebuild()
            return
        }
        var waitingForSeek = speedPreviewIsPreparing || internalSeekToken != nil || handoffSeekInFlight
        if !speedPreviewIsPreparing, internalSeekToken == nil, !handoffSeekInFlight, !isGIF {
            let playableEnd = placements.last(where: { $0.activeEnd > $0.activeStart })?.activeEnd ?? CMTimeGetSeconds(timelineDuration)
            if let playerTime = currentPlayerTimelineTime() {
                let parkedAtEnd = playerTime.seconds.isFinite
                    && abs(playerTime.seconds - playableEnd) <= 0.1
                    && abs(playerTime.seconds - CMTimeGetSeconds(playbackState.currentTime)) > 0.05
                if parkedAtEnd {
                    waitingForSeek = true
                    let claimed = normalizedTimelineTime(playbackState.currentTime)
                    playbackState.setCurrentTime(claimed)
                    seekPlayerInternally(to: CMTimeGetSeconds(claimed))
                } else {
                    playbackState.setCurrentTime(playerTime)
                }
            } else {
                waitingForSeek = true
                let claimed = normalizedTimelineTime(playbackState.currentTime)
                playbackState.setCurrentTime(claimed)
                seekPlayerInternally(to: CMTimeGetSeconds(claimed))
            }
        }
        let playableTime = normalizedTimelineTime(currentTime)
        if CMTimeCompare(playableTime, currentTime) != 0 {
            playbackState.setCurrentTime(playableTime)
            seekPlayerInternally(to: CMTimeGetSeconds(playableTime))
        }
        player.currentItem?.audioTimePitchAlgorithm = .spectral
        playbackState.setPlaying(true)
        if waitingForSeek {
            if !speedPreviewIsPreparing {
                previewRateController?.setPlaybackIntent(true)
            }
            return
        }
        applyPreviewRate(speedPreviewItem == nil ? currentPreviewRate(at: currentTime) : 1, startPlayback: true)
        refreshPreviewRateSchedule()
    }

    func pause() {
        previewRateController?.setPlaybackIntent(false)
        player.pause()
        bgmPlayer?.pause()
        processedOrigPlayer?.pause()
        if !speedPreviewIsPreparing,
           internalSeekToken == nil,
           !handoffSeekInFlight,
           let playerTime = currentPlayerTimelineTime() {
            playbackState.setCurrentTime(playerTime)
        }
        playbackState.setPlaying(false)
    }

    private func pauseAtPendingPosition() {
        previewRateController?.setPlaybackIntent(false)
        player.pause()
        bgmPlayer?.pause()
        processedOrigPlayer?.pause()
        playbackState.setPlaying(false)
    }

    func togglePlayback() {
        if isPlaying { pause() } else { play() }
    }

    func toggleMute() {
        let oldMuted = isMuted
        let oldAudioMode = exportSettings.audioMode
        isMuted.toggle()
        if isMuted {
            exportSettings.audioMode = .mute
        } else if exportSettings.audioMode == .mute {
            exportSettings.audioMode = .keep
        }
        syncPlayerAudioWithExportSettings()
        recordAction(.toggleMute(
            oldMuted: oldMuted,
            newMuted: isMuted,
            oldAudioMode: oldAudioMode,
            newAudioMode: exportSettings.audioMode
        ))
    }

    func seek(to time: CMTime) {
        let clamped = normalizedTimelineTime(time)
        playbackState.setCurrentTime(clamped)
        seekPlayerInternally(to: CMTimeGetSeconds(clamped))
        syncSecondaryAudioTimes(to: CMTimeGetSeconds(clamped))
        updateClipActionAvailability()
    }

    func stepTimeline(by seconds: Double) {
        let stepped = CMTimeAdd(currentTime, CMTime(seconds: seconds, preferredTimescale: 600))
        seek(to: stepped)
    }

    func startScrubbing() {
        playbackState.setScrubbing(true)
        pause()
    }

    func scrub(to time: CMTime) {
        let clamped = normalizedTimelineTime(time)
        playbackState.setCurrentTime(clamped)
        seekPlayerInternally(to: CMTimeGetSeconds(clamped))
        syncSecondaryAudioTimes(to: CMTimeGetSeconds(clamped))
        updateClipActionAvailability()
    }

    func endScrubbing() {
        playbackState.setScrubbing(false)
    }

    func captureCurrentFrameCGImage() async -> CGImage? {
        let activeAsset = player.currentItem?.asset ?? asset
        let atTime = player.currentTime()
        let gen = AVAssetImageGenerator(asset: activeAsset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        return try? await withCheckedThrowingContinuation { cont in
            gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: atTime)]) { _, image, _, _, error in
                if let image {
                    cont.resume(returning: image)
                } else {
                    cont.resume(throwing: error ?? NSError(domain: "LiteViewVideoEditor", code: -1))
                }
            }
        }
    }

    // MARK: - 片段编排：分割 / 删除 / 重排 / 无损裁剪 / 插入

    func selectClip(id: UUID?) {
        selectedClipId = id
        if id != nil {
            selectedZoomId = nil
            selectedTransitionId = nil
            selectedSpeedId = nil
        }
        updateClipActionAvailability()
    }

    func clipAsset(for clip: TimelineClip) -> AVURLAsset {
        switch clip.source {
        case .primary:
            return asset
        case .file(let url):
            if let cached = clipAssets[url] { return cached }
            let loaded = AVURLAsset(url: url)
            clipAssets[url] = loaded
            return loaded
        }
    }

    func splitAtPlayhead() {
        guard !isGIF else { return }
        let t = CMTimeGetSeconds(currentTime)
        guard let placement = TimelineSequence.activePlacement(at: t, in: placements) else { return }
        let original = placement.clip
        let cutPoint = placement.sourceTime(at: t)
        guard cutPoint - original.sourceStart >= TimelineClip.minDuration,
              original.sourceEnd - cutPoint >= TimelineClip.minDuration
        else { return }

        let first = TimelineClip(
            source: original.source,
            sourceDuration: original.sourceDuration,
            sourceStart: original.sourceStart,
            sourceEnd: cutPoint,
            slotStart: original.slotStart,
            slotEnd: cutPoint
        )
        let second = TimelineClip(
            source: original.source,
            sourceDuration: original.sourceDuration,
            sourceStart: cutPoint,
            sourceEnd: original.sourceEnd,
            slotStart: cutPoint,
            slotEnd: original.slotEnd
        )

        var nextClips = clips
        nextClips.replaceSubrange(placement.index ... placement.index, with: [first, second])
        clips = nextClips
        recordAction(.splitClip(original: original, index: placement.index, first: first, second: second))
        selectedClipId = second.id
        updateClipActionAvailability()
    }

    func removeClip(id: UUID) {
        guard !isGIF, clips.count > 1, let index = clips.firstIndex(where: { $0.id == id }) else { return }
        let clip = clips[index]
        let gapStart = placements.first(where: { $0.clip.id == id })?.start ?? 0
        var nextClips = clips
        nextClips.remove(at: index)
        clips = nextClips
        reconcileEffectsToTimelineDuration()
        recordAction(.removeClip(clip: clip, index: index))
        selectedClipId = clips.indices.contains(index) ? clips[index].id : clips.last?.id
        let structuralDuration = CMTimeGetSeconds(timelineDuration)
        seek(to: CMTime(seconds: min(gapStart, structuralDuration), preferredTimescale: 600))
        updateClipActionAvailability()
    }

    func deleteSelectedClip() {
        guard let clip = targetClip else { return }
        removeClip(id: clip.id)
    }

    func moveClip(id: UUID, toIndex: Int) {
        guard !isGIF, let from = clips.firstIndex(where: { $0.id == id }) else { return }
        let target = max(0, min(toIndex, clips.count - 1))
        guard target != from else { return }
        var next = clips
        let clip = next.remove(at: from)
        next.insert(clip, at: target)
        clips = next
        reconcileEffectsToTimelineDuration()
        recordAction(.moveClip(id: id, fromIndex: from, toIndex: target))
        updateClipActionAvailability()
    }

    private func reconcileEffectsToTimelineDuration() {
        let total = CMTimeGetSeconds(timelineDuration)
        guard total.isFinite, total > 0 else { return }

        if !zoomSegments.isEmpty {
            let reconciledZooms: [ZoomSegment] = zoomSegments.compactMap { seg in
                guard seg.startTime < total - 0.01 else { return nil }
                if seg.endTime <= total + 0.001 { return seg }
                let avail = total - seg.startTime
                if avail >= ZoomSegment.minDuration {
                    var copy = seg
                    copy.duration = avail
                    return copy
                }
                return total >= ZoomSegment.minDuration ? seg.clamped(to: total) : nil
            }
            if reconciledZooms != zoomSegments {
                zoomSegments = reconciledZooms
                if let sel = selectedZoomId, !zoomSegments.contains(where: { $0.id == sel }) {
                    selectedZoomId = nil
                }
            }
        }

        if !speedSegments.isEmpty {
            let reconciledSpeeds: [SpeedSegment] = speedSegments.compactMap { seg in
                guard seg.startTime < total - 0.01 else { return nil }
                if seg.endTime <= total + 0.001 { return seg }
                let avail = total - seg.startTime
                if avail >= SpeedSegment.minDuration {
                    var copy = seg
                    copy.duration = avail
                    return copy
                }
                return total >= SpeedSegment.minDuration ? seg.clamped(to: total) : nil
            }
            if reconciledSpeeds != speedSegments {
                speedSegments = reconciledSpeeds
                if let sel = selectedSpeedId, !speedSegments.contains(where: { $0.id == sel }) {
                    selectedSpeedId = nil
                }
            }
        }

        if !transitions.isEmpty {
            let reconciledTransitions: [VideoTransitionSegment] = transitions.compactMap { seg in
                guard seg.startTime < total - 0.01 else { return nil }
                if seg.endTime <= total + 0.001 { return seg }
                let avail = total - seg.startTime
                if avail >= VideoTransitionSegment.minDuration {
                    var copy = seg
                    copy.duration = min(avail, VideoTransitionSegment.maxDuration)
                    return copy
                }
                return total >= VideoTransitionSegment.minDuration ? seg.clamped(to: total) : nil
            }
            if reconciledTransitions != transitions {
                transitions = reconciledTransitions
                if let sel = selectedTransitionId, !transitions.contains(where: { $0.id == sel }) {
                    selectedTransitionId = nil
                }
            }
        }
    }

    func moveClip(id: UUID, by delta: Int) {
        guard let from = clips.firstIndex(where: { $0.id == id }) else { return }
        moveClip(id: id, toIndex: from + delta)
    }

    func beginClipTrim(id: UUID) {
        clipTrimOriginal = clips.first { $0.id == id }
    }

    func updateClip(id: UUID, sourceStart: TimeInterval? = nil, sourceEnd: TimeInterval? = nil) {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return }
        let old = clips[index]
        guard sourceStart != nil || sourceEnd != nil else { return }

        let effMinDur = min(TimelineClip.minDuration, old.slotDuration)
        var newStart = sourceStart ?? old.sourceStart
        var newEnd = sourceEnd ?? old.sourceEnd
        if sourceStart != nil {
            newStart = max(old.slotStart, min(newStart, newEnd - effMinDur))
        }
        if sourceEnd != nil {
            newEnd = min(old.slotEnd, max(newEnd, newStart + effMinDur))
        }

        let new = TimelineClip(
            id: old.id,
            source: old.source,
            sourceDuration: old.sourceDuration,
            sourceStart: newStart,
            sourceEnd: newEnd,
            slotStart: old.slotStart,
            slotEnd: old.slotEnd
        )
        guard new != old else { return }
        var next = clips
        next[index] = new
        clips = next
        if clipTrimOriginal == nil {
            recordAction(.updateClip(old: old, new: new))
        }
        updateClipActionAvailability()
    }

    func endClipTrim() {
        defer { clipTrimOriginal = nil }
        guard let old = clipTrimOriginal,
              let new = clips.first(where: { $0.id == old.id }),
              new != old
        else { return }
        recordAction(.updateClip(old: old, new: new))
    }

    var insertionIndexAtPlayhead: Int {
        let t = CMTimeGetSeconds(currentTime)
        guard let placement = placement(atSequence: t) else { return clips.count }
        return abs(t - placement.start) < 0.01 ? placement.index : placement.index + 1
    }

    @discardableResult
    func insertClip(url: URL, at index: Int? = nil) async -> UUID? {
        guard !isGIF else { return nil }
        let std = url.standardizedFileURL
        let loaded = AVURLAsset(url: std)
        do {
            let videoTracks = try await loaded.loadTracks(withMediaType: .video)
            guard !videoTracks.isEmpty else {
                showNotice("无法插入：所选文件不包含有效视频轨道")
                return nil
            }
            let assetDuration = try await loaded.load(.duration)
            let seconds = CMTimeGetSeconds(assetDuration)
            guard seconds.isFinite, seconds >= TimelineClip.minDuration else {
                showNotice("无法插入：视频片段时长不足 \(String(format: "%.1fs", TimelineClip.minDuration))")
                return nil
            }
            clipAssets[std] = loaded
            let clip = TimelineClip(source: .file(url: std), sourceDuration: seconds)
            let target = max(0, min(index ?? insertionIndexAtPlayhead, clips.count))
            var next = clips
            next.insert(clip, at: target)
            clips = next
            recordAction(.addClip(clip: clip, index: target))
            selectedClipId = clip.id
            selectedZoomId = nil
            selectedTransitionId = nil
            selectedSpeedId = nil
            updateClipActionAvailability()
            return clip.id
        } catch {
            showNotice("无法读取视频片段：\(error.localizedDescription)")
            return nil
        }
    }

    func resetAllClipsAndTrim() {
        let full = CMTimeGetSeconds(duration)
        guard full > 0 else { return }
        clipTrimOriginal = nil
        pendingZoomTransitionOrigin = nil
        pendingBackgroundEditOrigin = nil
        zoomEditOriginals.removeAll()
        speedEditOriginals.removeAll()
        transitionEditOriginals.removeAll()
        interruptedZoomEdits.removeAll()
        interruptedSpeedEdits.removeAll()
        interruptedTransitionEdits.removeAll()
        clips = [TimelineClip(source: .primary, sourceDuration: full)]
        selectedClipId = clips.first?.id
        activeClipId = selectedClipId
        undoStack.removeAll()
        redoStack.removeAll()
        updateUndoRedoState()
        updateClipActionAvailability()
        updateHasUnsavedChanges()
        seek(to: .zero)
    }

    // MARK: - 运镜管理

    func beginZoomTransitionDurationEdit() {
        if pendingZoomTransitionOrigin == nil {
            pendingZoomTransitionOrigin = zoomTransitionDuration
        }
    }

    func endZoomTransitionDurationEdit() {
        guard let old = pendingZoomTransitionOrigin else { return }
        pendingZoomTransitionOrigin = nil
        if abs(old - zoomTransitionDuration) > 0.0001 {
            recordAction(.updateZoomTransitionDuration(old: old, new: zoomTransitionDuration))
        }
    }

    @discardableResult
    func addZoom(at time: TimeInterval) -> UUID {
        let videoDuration = CMTimeGetSeconds(timelineDuration)
        guard videoDuration > 0 else { return UUID() }
        let canAuto = hasMouseTrackingData && sourceContext(atSequence: time)?.clip.isPrimary == true
        let seg = ZoomSegment(
            startTime: max(0, time - ZoomSegment.defaultDuration * 0.5),
            duration: ZoomSegment.defaultDuration,
            zoomLevel: ZoomSegment.defaultZoomLevel,
            zoomCenter: CGPoint(x: 0.5, y: 0.5),
            zoomType: canAuto ? .auto : .manual
        ).clamped(to: videoDuration)
        zoomSegments.append(seg)
        selectedZoomId = seg.id
        selectedSpeedId = nil
        selectedTransitionId = nil
        isPictureEditPanelActive = false
        activeTab = .zoom
        isZoomTrackVisible = true
        recordAction(.addZoom(segment: seg))
        return seg.id
    }

    func removeZoom(id: UUID) {
        guard let seg = zoomSegments.first(where: { $0.id == id }) else { return }
        zoomSegments.removeAll { $0.id == id }
        if selectedZoomId == id { selectedZoomId = nil }
        recordAction(.removeZoom(segment: seg))
    }

    func selectZoom(id: UUID?) {
        selectedZoomId = id
        if id != nil {
            selectedTransitionId = nil
            selectedSpeedId = nil
            isPictureEditPanelActive = false
            activeTab = .zoom
        }
    }

    func beginZoomEdit(id: UUID) {
        guard !isPerformanceWorkClosed else { return }
        interruptedZoomEdits.remove(id)
        guard zoomEditOriginals[id] == nil, let seg = zoomSegments.first(where: { $0.id == id }) else { return }
        zoomEditOriginals[id] = seg
    }

    func endZoomEdit(id: UUID) {
        if interruptedZoomEdits.remove(id) != nil { return }
        guard !isPerformanceWorkClosed else {
            zoomEditOriginals.removeValue(forKey: id)
            return
        }
        guard let old = zoomEditOriginals.removeValue(forKey: id),
              let new = zoomSegments.first(where: { $0.id == id }),
              old != new else { return }
        recordAction(.updateZoom(old: old, new: new))
    }

    func resolvedZoomSegment(id: UUID, startTime: TimeInterval, duration: TimeInterval) -> ZoomSegment? {
        guard var seg = zoomSegments.first(where: { $0.id == id }) else { return nil }
        let upper = CMTimeGetSeconds(timelineDuration)
        seg.startTime = max(0, min(startTime, max(0, upper - ZoomSegment.minDuration)))
        seg.duration = max(ZoomSegment.minDuration, min(duration, max(ZoomSegment.minDuration, upper - seg.startTime)))
        return seg
    }

    func updateZoom(
        id: UUID,
        startTime: TimeInterval? = nil,
        duration: TimeInterval? = nil,
        zoomLevel: CGFloat? = nil,
        zoomCenter: CGPoint? = nil,
        zoomType: ZoomType? = nil,
        followSpeed: Double? = nil,
        focusMargin: CGFloat? = nil,
        isEnabled: Bool? = nil
    ) {
        guard !interruptedZoomEdits.contains(id),
              let index = zoomSegments.firstIndex(where: { $0.id == id }) else { return }
        var seg = zoomSegments[index]
        if startTime != nil || duration != nil,
           let resolved = resolvedZoomSegment(
            id: id,
            startTime: startTime ?? seg.startTime,
            duration: duration ?? seg.duration
           ) {
            seg.startTime = resolved.startTime
            seg.duration = resolved.duration
        }
        if let zoomLevel {
            seg.zoomLevel = max(ZoomSegment.minZoomLevel, min(zoomLevel, ZoomSegment.maxZoomLevel))
        }
        if let zoomCenter {
            seg.zoomCenter = CGPoint(x: max(0, min(zoomCenter.x, 1)), y: max(0, min(zoomCenter.y, 1)))
        }
        if let zoomType { seg.zoomType = zoomType }
        if let followSpeed { seg.followSpeed = AutoFocusSettings.clampFollowSpeed(followSpeed) }
        if let focusMargin { seg.focusMargin = AutoFocusSettings.clampFocusMargin(focusMargin) }
        if let isEnabled { seg.isEnabled = isEnabled }

        let old = zoomSegments[index]
        guard seg != old else { return }
        zoomSegments[index] = seg
        if zoomEditOriginals[id] == nil {
            recordAction(.updateZoom(old: old, new: seg))
        }
    }

    func toggleZoomEnabled(id: UUID) {
        guard let seg = zoomSegments.first(where: { $0.id == id }) else { return }
        updateZoom(id: id, isEnabled: !seg.isEnabled)
    }

    func cameraState(at time: TimeInterval) -> VideoEditorCameraState {
        if isComparingOriginal { return .identity }
        return VideoEditorAutoFocusEngine.resolvedCameraState(
            at: time,
            segments: zoomSegments,
            autoFocusPaths: mappedAutoFocusPaths,
            transitionDuration: zoomTransitionDuration
        )
    }

    // MARK: - 变速管理

    private func clampedSpeedRange(_ range: ClosedRange<TimeInterval>, excluding id: UUID?) -> (start: TimeInterval, duration: TimeInterval)? {
        let lower = 0.0
        let upper = CMTimeGetSeconds(timelineDuration)
        guard upper - lower >= SpeedSegment.minDuration else { return nil }
        var start = max(lower, range.lowerBound)
        var end = min(upper, range.upperBound)

        let neighbours = speedSegments.filter { $0.id != id && $0.isEnabled }
        let desiredMid = (start + end) * 0.5
        for other in neighbours {
            let oStart = max(lower, other.startTime)
            let oEnd = min(upper, other.endTime)
            guard oEnd > oStart else { continue }
            if oEnd <= desiredMid {
                start = max(start, oEnd)
            } else if oStart >= desiredMid {
                end = min(end, oStart)
            } else {
                return nil
            }
        }
        guard end - start >= SpeedSegment.minDuration else { return nil }
        return (start, end - start)
    }

    @discardableResult
    func addSpeed(at time: TimeInterval, rate: Double = SpeedSegment.defaultRate) -> UUID? {
        guard !isGIF else { return nil }
        let half = SpeedSegment.defaultDuration * 0.5
        guard let (start, dur) = clampedSpeedRange((time - half) ... (time + half), excluding: nil) else {
            return nil
        }
        let seg = SpeedSegment(startTime: start, duration: dur, rate: rate)
        speedSegments.append(seg)
        selectedSpeedId = seg.id
        selectedZoomId = nil
        selectedTransitionId = nil
        isPictureEditPanelActive = false
        activeTab = .edit
        isSpeedTrackVisible = true
        recordAction(.addSpeed(segment: seg))
        return seg.id
    }

    func removeSpeed(id: UUID) {
        endSpeedEdit(id: id)
        guard let seg = speedSegments.first(where: { $0.id == id }) else { return }
        speedSegments.removeAll { $0.id == id }
        if selectedSpeedId == id { selectedSpeedId = nil }
        recordAction(.removeSpeed(segment: seg))
    }

    func selectSpeed(id: UUID?) {
        selectedSpeedId = id
        if id != nil {
            selectedZoomId = nil
            selectedTransitionId = nil
            isPictureEditPanelActive = false
            activeTab = .edit
        }
    }

    func beginSpeedEdit(id: UUID) {
        guard !isPerformanceWorkClosed else { return }
        interruptedSpeedEdits.remove(id)
        guard speedEditOriginals[id] == nil, let seg = speedSegments.first(where: { $0.id == id }) else { return }
        speedEditOriginals[id] = seg
        beginSpeedTrackDrag()
    }

    func endSpeedEdit(id: UUID) {
        if interruptedSpeedEdits.remove(id) != nil { return }
        guard !isPerformanceWorkClosed else {
            speedEditOriginals.removeValue(forKey: id)
            return
        }
        if let old = speedEditOriginals.removeValue(forKey: id),
           let new = speedSegments.first(where: { $0.id == id }),
           old != new {
            recordAction(.updateSpeed(old: old, new: new))
        }
        endSpeedTrackDrag()
        recalculateEstimatedFileSize(immediate: true)
    }

    func resolvedSpeedSegment(id: UUID, startTime: TimeInterval, duration: TimeInterval) -> SpeedSegment? {
        guard var seg = speedSegments.first(where: { $0.id == id }),
              let range = clampedSpeedRange(startTime ... (startTime + max(0, duration)), excluding: id) else {
            return nil
        }
        seg.startTime = range.start
        seg.duration = range.duration
        return seg
    }

    func updateSpeed(
        id: UUID,
        rate: Double? = nil,
        startTime: TimeInterval? = nil,
        duration: TimeInterval? = nil,
        isEnabled: Bool? = nil
    ) {
        guard !interruptedSpeedEdits.contains(id),
              let index = speedSegments.firstIndex(where: { $0.id == id }) else { return }
        let old = speedSegments[index]
        var new = old
        if let rate { new.rate = SpeedSegment.clampRate(rate) }
        if let isEnabled { new.isEnabled = isEnabled }
        let enablingFromDisabled = (isEnabled == true && !old.isEnabled)
        if startTime != nil || duration != nil || enablingFromDisabled {
            let targetStart = startTime ?? old.startTime
            let targetDur = duration ?? old.duration
            guard let range = clampedSpeedRange(targetStart ... (targetStart + max(0, targetDur)), excluding: id) else {
                if enablingFromDisabled {
                    showNotice("该变速区间与已有变速区重叠，无法启用")
                }
                return
            }
            new.startTime = range.start
            new.duration = range.duration
        }
        guard new != old else { return }
        speedSegments[index] = new
        if speedEditOriginals[id] == nil {
            recordAction(.updateSpeed(old: old, new: new))
        }
    }

    func toggleSpeedEnabled(id: UUID) {
        guard let seg = speedSegments.first(where: { $0.id == id }) else { return }
        updateSpeed(id: id, isEnabled: !seg.isEnabled)
    }

    // MARK: - 画布样式与背景（支持撤销）

    func updateBackgroundStyle(
        style: VideoEditorBackgroundStyle? = nil,
        padding: CGFloat? = nil,
        shadow: CGFloat? = nil,
        cornerRadius: CGFloat? = nil,
        alignment: VideoEditorImageAlignment? = nil,
        aspectRatio: VideoEditorAspectRatioOption? = nil,
        recordUndo: Bool = true
    ) {
        let oldStyle = backgroundStyle
        let oldPadding = backgroundPadding
        let oldShadow = backgroundShadowIntensity
        let oldCorner = backgroundCornerRadius
        let oldAlign = backgroundAlignment
        let oldAspect = backgroundAspectRatio

        if let style { backgroundStyle = style }
        if let padding { backgroundPadding = max(0, min(140, padding)) }
        if let shadow { backgroundShadowIntensity = max(0, min(1, shadow)) }
        if let cornerRadius { backgroundCornerRadius = max(0, min(60, cornerRadius)) }
        if let alignment { backgroundAlignment = alignment }
        if let aspectRatio { backgroundAspectRatio = aspectRatio }

        if recordUndo {
            let changed = oldStyle != backgroundStyle || oldPadding != backgroundPadding
                || oldShadow != backgroundShadowIntensity || oldCorner != backgroundCornerRadius
                || oldAlign != backgroundAlignment || oldAspect != backgroundAspectRatio
            if changed {
                recordAction(.updateBackground(
                    oldStyle: oldStyle, newStyle: backgroundStyle,
                    oldPadding: oldPadding, newPadding: backgroundPadding,
                    oldShadow: oldShadow, newShadow: backgroundShadowIntensity,
                    oldCorner: oldCorner, newCorner: backgroundCornerRadius,
                    oldAlignment: oldAlign, newAlignment: backgroundAlignment,
                    oldAspectRatio: oldAspect, newAspectRatio: backgroundAspectRatio
                ))
            }
        }
    }

    func beginBackgroundDragEdit() {
        if pendingBackgroundEditOrigin == nil {
            pendingBackgroundEditOrigin = (
                backgroundStyle, backgroundPadding, backgroundShadowIntensity,
                backgroundCornerRadius, backgroundAlignment, backgroundAspectRatio
            )
        }
    }

    func endBackgroundDragEdit() {
        guard let old = pendingBackgroundEditOrigin else { return }
        pendingBackgroundEditOrigin = nil
        let changed = old.style != backgroundStyle
            || old.padding != backgroundPadding
            || old.shadow != backgroundShadowIntensity
            || old.corner != backgroundCornerRadius
            || old.alignment != backgroundAlignment
            || old.aspectRatio != backgroundAspectRatio
        if changed {
            recordAction(.updateBackground(
                oldStyle: old.style, newStyle: backgroundStyle,
                oldPadding: old.padding, newPadding: backgroundPadding,
                oldShadow: old.shadow, newShadow: backgroundShadowIntensity,
                oldCorner: old.corner, newCorner: backgroundCornerRadius,
                oldAlignment: old.alignment, newAlignment: backgroundAlignment,
                oldAspectRatio: old.aspectRatio, newAspectRatio: backgroundAspectRatio
            ))
        }
    }

    func resetBackground() {
        updateBackgroundStyle(
            style: VideoEditorBackgroundStyle.none,
            padding: 0,
            shadow: 0,
            cornerRadius: 0,
            alignment: VideoEditorImageAlignment.center,
            aspectRatio: VideoEditorAspectRatioOption.auto,
            recordUndo: true
        )
    }

    // MARK: - 还原全部编辑

    func resetAllEdits() {
        let full = CMTimeGetSeconds(duration)
        if full > 0 {
            clips = [TimelineClip(source: .primary, sourceDuration: full)]
            selectedClipId = clips.first?.id
        }
        zoomSegments.removeAll()
        selectedZoomId = nil
        transitions.removeAll()
        selectedTransitionId = nil
        speedSegments.removeAll()
        selectedSpeedId = nil
        backgroundStyle = .none
        backgroundPadding = 0
        backgroundShadowIntensity = 0
        backgroundCornerRadius = 0
        backgroundAlignment = .center
        backgroundAspectRatio = .auto
        isMuted = false
        originalAudioSettings = .init()
        backgroundMusic = nil
        selectedAudioEditTarget = .original
        transitionEditOriginals.removeAll()
        interruptedTransitionEdits.removeAll()
        colorAdjustments = ColorAdjustments()
        filterSettings = FilterSettings()
        exportSettings = ExportSettings(
            format: initialExportFormat
        )
        pendingZoomTransitionOrigin = nil
        pendingBackgroundEditOrigin = nil
        undoStack.removeAll()
        redoStack.removeAll()
        updateUndoRedoState()
        updateHasUnsavedChanges()
        refreshPreviewPictureFilterComposition()
        seek(to: .zero)
    }

    // MARK: - 音频同步与转场 / 手动出入点 / 画面调色滤镜预览

    func syncPlayerAudioWithExportSettings() {
        let shouldMute = exportSettings.audioMode == .mute
        if isMuted != shouldMute { isMuted = shouldMute }
        if originalAudioSettings.isMuted != shouldMute {
            originalAudioSettings.isMuted = shouldMute
        }
        syncEffectiveMuteAndVolumes()
    }

    func setBackgroundMusicURL(_ url: URL) {
        let std = url.standardizedFileURL
        Task { @MainActor [weak self] in
            guard let self, !self.isPerformanceWorkClosed else { return }
            let bgAsset = AVURLAsset(url: std)
            let dur = CMTimeGetSeconds((try? await bgAsset.load(.duration)) ?? .zero)
            guard dur > 0.05 else { return }
            var nextSettings = self.backgroundMusic?.settings ?? VideoAudioTrackSettings()
            nextSettings.isMuted = false
            self.backgroundMusic = VideoBackgroundMusicTrack(
                url: std,
                title: std.deletingPathExtension().lastPathComponent,
                durationSeconds: dur,
                loop: self.backgroundMusic?.loop ?? true,
                settings: nextSettings
            )
            self.selectedAudioEditTarget = .backgroundMusic
        }
    }

    func removeBackgroundMusic() {
        backgroundMusic = nil
        selectedAudioEditTarget = .original
    }

    private func applySecondaryPlayerGain(to targetPlayer: AVPlayer?, volume: Double) {
        guard let targetPlayer else { return }
        let key = ObjectIdentifier(targetPlayer)
        secondaryGainTasks[key]?.cancel()
        secondaryGainTasks.removeValue(forKey: key)
        let rev = (secondaryGainRevisions[key] ?? 0) &+ 1
        secondaryGainRevisions[key] = rev

        let clamped = Float(max(0.0, min(2.0, volume)))
        if clamped <= 1.01 {
            targetPlayer.volume = clamped
            targetPlayer.currentItem?.audioMix = nil
            return
        }
        targetPlayer.volume = 1.0
        guard let item = targetPlayer.currentItem else { return }
        let itemAsset = item.asset
        secondaryGainTasks[key] = Task { @MainActor [weak self] in
            let tracks = (try? await itemAsset.loadTracks(withMediaType: .audio)) ?? []
            guard !Task.isCancelled,
                  let self,
                  !self.isPerformanceWorkClosed,
                  self.secondaryGainRevisions[key] == rev,
                  targetPlayer.currentItem === item else { return }
            let mix = AVMutableAudioMix()
            mix.inputParameters = tracks.map { track in
                let p = AVMutableAudioMixInputParameters(track: track)
                p.setVolume(clamped, at: .zero)
                return p
            }
            item.audioMix = mix
        }
    }

    private func syncEffectiveMuteAndVolumes() {
        audioMixRevision &+= 1
        let rev = audioMixRevision
        audioMixTask?.cancel()
        audioMixTask = nil

        let comparing = isComparingOriginal
        if comparing {
            player.isMuted = isMuted
            player.volume = 1.0
            player.currentItem?.audioMix = nil
            bgmPlayer?.isMuted = true
            processedOrigPlayer?.isMuted = true
            return
        }

        let fxActive = originalAudioSettings.hasPitchOrEffect && processedOrigPlayer != nil
        let globalMute = isMuted || exportSettings.audioMode == .mute
        let effectiveMute = globalMute || originalAudioSettings.isMuted
        player.isMuted = effectiveMute || fxActive
        processedOrigPlayer?.isMuted = effectiveMute || !fxActive
        applySecondaryPlayerGain(to: processedOrigPlayer, volume: originalAudioSettings.volume)

        if let bgm = backgroundMusic {
            bgmPlayer?.isMuted = globalMute || bgm.settings.isMuted
            applySecondaryPlayerGain(to: bgmPlayer, volume: bgm.settings.volume)
        }

        let origVol = Float(originalAudioSettings.volume)
        let needsMix = (exportSettings.audioMode == .custom || abs(origVol - 1.0) > 0.01) && !fxActive
        guard needsMix else {
            player.volume = effectiveMute ? 0 : Float(min(1.0, origVol))
            player.currentItem?.audioMix = nil
            return
        }
        player.volume = 1.0
        let itemSnapshot = player.currentItem
        let assetSnapshot = itemSnapshot?.asset ?? asset
        let settingsSnapshot = exportSettings
        let rolesSnapshot = audioTrackRoles
        audioMixTask = Task { @MainActor [weak self] in
            let tracks = (try? await assetSnapshot.loadTracks(withMediaType: .audio)) ?? []
            guard !Task.isCancelled,
                  let self,
                  !self.isPerformanceWorkClosed,
                  self.audioMixRevision == rev,
                  self.player.currentItem === itemSnapshot else { return }
            let mix = AVMutableAudioMix()
            let resolvedRoles = rolesSnapshot.count == tracks.count
                ? rolesSnapshot
                : VideoEditorAudioTrackRole.roles(forAudioTrackCount: tracks.count)
            mix.inputParameters = zip(tracks, resolvedRoles).map { track, role in
                let param = AVMutableAudioMixInputParameters(track: track)
                let baseVol: Float = settingsSnapshot.audioMode == .custom
                    ? settingsSnapshot.effectiveVolume(for: role)
                    : 1.0
                param.setVolume(min(2.0, baseVol * origVol), at: .zero)
                return param
            }
            self.player.currentItem?.audioMix = mix
        }
    }

    private func syncSecondaryAudioPlayers() {
        syncEffectiveMuteAndVolumes()
        if isPlaying && !isComparingOriginal {
            let activeRate = currentPreviewRate(at: currentTime)
            if let proc = processedOrigPlayer {
                proc.currentItem?.audioTimePitchAlgorithm = .spectral
                proc.defaultRate = activeRate
                if proc.rate == 0 {
                    proc.play()
                }
                if abs(proc.rate - activeRate) > 0.01 {
                    proc.rate = activeRate
                }
            }
            if let bgmP = bgmPlayer, let bgm = backgroundMusic {
                let seqSec = max(0, CMTimeGetSeconds(currentTime))
                let outSec = previewOutputTime(atTimeline: seqSec) ?? seqSec
                let canPlayBGM = bgm.loop || outSec < bgm.durationSeconds - 0.02
                if canPlayBGM {
                    bgmP.defaultRate = 1.0
                    if bgmP.rate == 0 {
                        bgmP.play()
                    }
                } else {
                    bgmP.pause()
                }
            }
        } else {
            processedOrigPlayer?.pause()
            bgmPlayer?.pause()
        }
    }

    private func syncSecondaryAudioTimes(to sequenceSeconds: TimeInterval) {
        let clamped = max(0, sequenceSeconds)
        if let proc = processedOrigPlayer {
            let origTarget = sourceContext(atSequence: clamped)?.sourceTime ?? clamped
            proc.seek(to: CMTime(seconds: origTarget, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if let bgmPlayer, let bgm = backgroundMusic, bgm.durationSeconds > 0.05 {
            let outSec = max(0, previewOutputTime(atTimeline: clamped) ?? clamped)
            let pos = bgm.loop
                ? outSec.truncatingRemainder(dividingBy: bgm.durationSeconds)
                : min(outSec, bgm.durationSeconds)
            bgmPlayer.seek(to: CMTime(seconds: pos, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            if !bgm.loop && outSec >= bgm.durationSeconds - 0.02 {
                bgmPlayer.pause()
            }
        }
    }

    private func scheduleOriginalAudioFXRefresh(oldValue: VideoAudioTrackSettings) {
        let pitchChanged = abs(oldValue.pitchSemitones - originalAudioSettings.pitchSemitones) > 0.02
            || oldValue.voicePreset != originalAudioSettings.voicePreset
        guard pitchChanged else { return }

        origAudioFXTask?.cancel()
        guard originalAudioSettings.hasPitchOrEffect else {
            processedOrigPlayer?.pause()
            processedOrigPlayer = nil
            if let oldURL = processedOrigTempURL {
                try? FileManager.default.removeItem(at: oldURL)
                processedOrigTempURL = nil
            }
            syncEffectiveMuteAndVolumes()
            return
        }

        guard hasOriginalAudioTrack else {
            isProcessingAudioFX = false
            showNotice("当前视频不含原声音轨，无法应用原声变调/变声")
            return
        }

        let targetSettings = originalAudioSettings
        let srcURL = sourceURL
        isProcessingAudioFX = true
        origAudioFXTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 240_000_000)
            guard !Task.isCancelled, let self, !self.isPerformanceWorkClosed else { return }
            do {
                let fxURL = try await VideoAudioEffectProcessor.renderProcessedAudio(from: srcURL, settings: targetSettings)
                guard !Task.isCancelled, !self.isPerformanceWorkClosed else {
                    try? FileManager.default.removeItem(at: fxURL)
                    return
                }
                if let old = self.processedOrigTempURL {
                    try? FileManager.default.removeItem(at: old)
                }
                self.processedOrigTempURL = fxURL
                let fxPlayer = AVPlayer(url: fxURL)
                fxPlayer.currentItem?.audioTimePitchAlgorithm = .spectral
                self.processedOrigPlayer = fxPlayer
                self.isProcessingAudioFX = false
                self.syncSecondaryAudioTimes(to: CMTimeGetSeconds(self.currentTime))
                self.syncSecondaryAudioPlayers()
            } catch {
                self.isProcessingAudioFX = false
            }
        }
    }

    private func scheduleBGMPlayerRefresh(oldValue: VideoBackgroundMusicTrack?) {
        guard let bgm = backgroundMusic else {
            bgmAudioFXTask?.cancel()
            bgmPlayer?.pause()
            bgmPlayer = nil
            if let bgmEndObserver {
                NotificationCenter.default.removeObserver(bgmEndObserver)
                self.bgmEndObserver = nil
            }
            if let old = processedBGMTempURL {
                try? FileManager.default.removeItem(at: old)
                processedBGMTempURL = nil
            }
            return
        }

        let needsReload = oldValue?.url != bgm.url
            || abs((oldValue?.settings.pitchSemitones ?? 0) - bgm.settings.pitchSemitones) > 0.02
            || oldValue?.settings.voicePreset != bgm.settings.voicePreset
        guard needsReload else {
            let loopEnabledNow = (oldValue?.loop == false && bgm.loop)
            if loopEnabledNow {
                syncSecondaryAudioTimes(to: CMTimeGetSeconds(currentTime))
                syncSecondaryAudioPlayers()
            } else {
                syncEffectiveMuteAndVolumes()
            }
            return
        }

        bgmAudioFXTask?.cancel()
        if !bgm.settings.hasPitchOrEffect {
            if let old = processedBGMTempURL {
                try? FileManager.default.removeItem(at: old)
                processedBGMTempURL = nil
            }
            installBGMPlayer(url: bgm.url)
            return
        }

        let targetSettings = bgm.settings
        let rawURL = bgm.url
        isProcessingAudioFX = true
        bgmAudioFXTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 240_000_000)
            guard !Task.isCancelled, let self, !self.isPerformanceWorkClosed else { return }
            do {
                let fxURL = try await VideoAudioEffectProcessor.renderProcessedAudio(from: rawURL, settings: targetSettings)
                guard !Task.isCancelled, !self.isPerformanceWorkClosed else {
                    try? FileManager.default.removeItem(at: fxURL)
                    return
                }
                if let old = self.processedBGMTempURL {
                    try? FileManager.default.removeItem(at: old)
                }
                self.processedBGMTempURL = fxURL
                self.isProcessingAudioFX = false
                self.installBGMPlayer(url: fxURL)
            } catch {
                self.isProcessingAudioFX = false
                self.installBGMPlayer(url: rawURL)
            }
        }
    }

    private func installBGMPlayer(url: URL) {
        if let bgmEndObserver {
            NotificationCenter.default.removeObserver(bgmEndObserver)
            self.bgmEndObserver = nil
        }
        let p = AVPlayer(url: url)
        bgmPlayer = p
        if let item = p.currentItem {
            bgmEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let bgm = self.backgroundMusic, bgm.loop else { return }
                    self.bgmPlayer?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                    if self.isPlaying && !self.isComparingOriginal {
                        self.bgmPlayer?.play()
                    }
                }
            }
        }
        syncSecondaryAudioTimes(to: CMTimeGetSeconds(currentTime))
        syncSecondaryAudioPlayers()
    }

    // MARK: - 实时调色/滤镜预览（AVVideoComposition CIFilter）

    private func schedulePreviewPictureCompositionRefresh() {
        pictureFilterRefreshTask?.cancel()
        pictureFilterRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled, let self, !self.isPerformanceWorkClosed else { return }
            self.refreshPreviewPictureFilterComposition()
        }
    }

    func refreshPreviewPictureFilterComposition() {
        pictureFilterRevision &+= 1
        let rev = pictureFilterRevision
        pictureFilterBuildTask?.cancel()
        pictureFilterBuildTask = nil

        guard !isGIF, let item = player.currentItem else { return }

        // 多源混向变速预览项必须保留分轨方向合成器，即使无调色滤镜也需应用分轨方向
        if item === speedPreviewItem, let ctx = speedPreviewCompositorContext {
            let adj = isComparingOriginal ? ColorAdjustments() : colorAdjustments
            let filter = isComparingOriginal ? FilterSettings() : filterSettings
            pictureFilterBuildTask = Task { @MainActor [weak self] in
                let compositor = ZoomCompositor(
                    zooms: [],
                    transitions: [],
                    autoFocusPaths: [:],
                    renderSize: ctx.renderSize,
                    frameDuration: ctx.frameDuration,
                    transitionDuration: ZoomCalculator.defaultTransitionDuration,
                    backgroundStyle: .none,
                    backgroundPadding: 0,
                    cornerRadius: 0,
                    shadowIntensity: 0,
                    alignment: .center,
                    colorAdjustments: adj,
                    filterSettings: filter
                )
                let vc = try? await compositor.createVideoComposition(
                    for: ctx.composition,
                    timeRange: CMTimeRange(start: .zero, duration: ctx.composition.duration),
                    sourcePreferredTransform: ctx.primaryTransform,
                    clipSegments: ctx.clipSegments,
                    trackTransforms: ctx.trackTransforms
                )
                guard !Task.isCancelled,
                      let self,
                      !self.isPerformanceWorkClosed,
                      self.pictureFilterRevision == rev,
                      self.player.currentItem === item else { return }
                item.videoComposition = vc
                if !self.isPlaying {
                    await self.player.seek(to: self.player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
            return
        }

        if isComparingOriginal || (colorAdjustments.isDefault && filterSettings.isDefault) {
            if item.videoComposition != nil {
                item.videoComposition = nil
                if !isPlaying {
                    player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
            return
        }
        let adj = colorAdjustments
        let filter = filterSettings
        let itemAsset = item.asset
        pictureFilterBuildTask = Task { @MainActor [weak self] in
            let vc = try? await AVVideoComposition.videoComposition(with: itemAsset) { request in
                var img = request.sourceImage.clampedToExtent()
                if !adj.isDefault {
                    img = ImagePipelineRenderer.shared.applyColorAdjustments(adj, to: img)
                }
                if !filter.isDefault {
                    img = ImagePipelineRenderer.shared.applyFilterPreset(filter.preset, intensity: filter.intensity, to: img)
                }
                request.finish(with: img.cropped(to: request.sourceImage.extent), context: nil)
            }
            guard !Task.isCancelled,
                  let self,
                  !self.isPerformanceWorkClosed,
                  self.pictureFilterRevision == rev,
                  self.player.currentItem === item,
                  !self.isComparingOriginal else { return }
            item.videoComposition = vc
            if !self.isPlaying {
                await self.player.seek(to: self.player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    func refreshPictureEditAssetsIfNeeded() {
        guard !isGIF, !pictureAssetsLoaded, !isLoadingPictureAssets else { return }
        isLoadingPictureAssets = true
        let srcAsset = asset
        let atTime = player.currentTime()
        Task.detached(priority: .userInitiated) { [weak self] in
            let gen = AVAssetImageGenerator(asset: srcAsset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 720, height: 720)
            let cgImage: CGImage? = await withCheckedContinuation { cont in
                gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: atTime)]) { _, img, _, _, _ in
                    cont.resume(returning: img)
                }
            }
            guard let cg = cgImage else {
                await MainActor.run { [weak self] in
                    self?.isLoadingPictureAssets = false
                }
                return
            }
            let ci = CIImage(cgImage: cg)
            let strips = ImagePipelineRenderer.shared.generateMasterScrubStrips(from: ci)
            let hist = ImagePipelineRenderer.shared.computeHistogram(from: ci)
            let filterThumbs = ImagePipelineRenderer.shared.generateFilterThumbnails(from: ci)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isLoadingPictureAssets = false
                guard !self.isPerformanceWorkClosed else { return }
                self.posterCIImage = ci
                self.lightScrubStrip = strips.light
                self.colorScrubStrip = strips.color
                self.bwScrubStrip = strips.bw
                self.histogramData = hist
                self.filterThumbnails = filterThumbs
                self.pictureAssetsLoaded = true
            }
        }
    }

    // MARK: - 转场片段 CRUD 与手动时间解析

    var selectedTransitionSegment: VideoTransitionSegment? {
        guard let id = selectedTransitionId else { return nil }
        return transitions.first { $0.id == id }
    }

    func selectTransition(id: UUID?) {
        selectedTransitionId = id
        if id != nil {
            selectedZoomId = nil
            selectedSpeedId = nil
            isPictureEditPanelActive = false
            activeTab = .zoom
        }
    }

    func beginTransitionEdit(id: UUID) {
        guard !isPerformanceWorkClosed else { return }
        interruptedTransitionEdits.remove(id)
        guard transitionEditOriginals[id] == nil,
              let seg = transitions.first(where: { $0.id == id }) else { return }
        transitionEditOriginals[id] = seg
    }

    func endTransitionEdit(id: UUID) {
        if interruptedTransitionEdits.remove(id) != nil { return }
        guard !isPerformanceWorkClosed else {
            transitionEditOriginals.removeValue(forKey: id)
            return
        }
        guard let old = transitionEditOriginals.removeValue(forKey: id),
              let new = transitions.first(where: { $0.id == id }),
              old != new else { return }
        recordAction(.updateTransition(old: old, new: new))
    }

    func resolvedTransitionSegment(id: UUID, startTime: TimeInterval, duration: TimeInterval) -> VideoTransitionSegment? {
        guard var seg = transitions.first(where: { $0.id == id }) else { return nil }
        let total = max(0.5, CMTimeGetSeconds(timelineDuration))
        seg.startTime = startTime
        seg.duration = duration
        return seg.clamped(to: total)
    }

    func toggleTransitionEnabled(id: UUID) {
        guard let seg = transitions.first(where: { $0.id == id }) else { return }
        updateTransition(id: id, isEnabled: !seg.isEnabled)
    }

    @discardableResult
    func addTransition(at time: TimeInterval, style: VideoTransitionStyle = .fade) -> UUID {
        let total = max(0.5, CMTimeGetSeconds(timelineDuration))
        let seg = VideoTransitionSegment(
            startTime: max(0, time - VideoTransitionSegment.defaultDuration * 0.5),
            duration: VideoTransitionSegment.defaultDuration,
            style: style
        ).clamped(to: total)
        transitions.append(seg)
        selectedTransitionId = seg.id
        selectedZoomId = nil
        selectedSpeedId = nil
        isPictureEditPanelActive = false
        activeTab = .zoom
        isTransitionTrackVisible = true
        recordAction(.addTransition(segment: seg))
        return seg.id
    }

    func removeTransition(id: UUID) {
        endTransitionEdit(id: id)
        guard let existing = transitions.first(where: { $0.id == id }) else { return }
        transitions.removeAll { $0.id == id }
        if selectedTransitionId == id { selectedTransitionId = nil }
        recordAction(.removeTransition(segment: existing))
    }

    func updateTransition(
        id: UUID,
        startTime: TimeInterval? = nil,
        duration: TimeInterval? = nil,
        style: VideoTransitionStyle? = nil,
        isEnabled: Bool? = nil
    ) {
        guard !interruptedTransitionEdits.contains(id),
              let idx = transitions.firstIndex(where: { $0.id == id }) else { return }
        let old = transitions[idx]
        let total = max(0.5, CMTimeGetSeconds(timelineDuration))
        var next = old
        if let startTime { next.startTime = startTime }
        if let duration { next.duration = duration }
        if let style { next.style = style }
        if let isEnabled { next.isEnabled = isEnabled }
        next = next.clamped(to: total)
        guard next != old else { return }
        transitions[idx] = next
        if transitionEditOriginals[id] == nil {
            recordAction(.updateTransition(old: old, new: next))
        }
    }

    static func parseTimeInput(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":").map(String.init)
        switch parts.count {
        case 1:
            guard let sec = Double(parts[0]), sec.isFinite else { return nil }
            return max(0, sec)
        case 2:
            guard let mins = Double(parts[0]), let secs = Double(parts[1]),
                  mins.isFinite, secs.isFinite else { return nil }
            return max(0, mins * 60.0 + secs)
        case 3:
            guard let hrs = Double(parts[0]), let mins = Double(parts[1]), let secs = Double(parts[2]),
                  hrs.isFinite, mins.isFinite, secs.isFinite else { return nil }
            return max(0, hrs * 3600.0 + mins * 60.0 + secs)
        default:
            return nil
        }
    }

    func commitManualTrimInput(clipID: UUID, isStart: Bool, text: String) {
        guard let seconds = Self.parseTimeInput(text) else { return }
        if isStart {
            updateClip(id: clipID, sourceStart: seconds)
        } else {
            updateClip(id: clipID, sourceEnd: seconds)
        }
    }

    // MARK: - 撤销 / 前进

    private func recordAction(_ action: EditorAction) {
        guard !isUndoingOrRedoing else { return }
        undoStack.append(action)
        if undoStack.count > maxUndoStackSize { undoStack.removeFirst() }
        redoStack.removeAll()
        updateUndoRedoState()
    }

    private func finishSegmentEdits() {
        for id in Array(zoomEditOriginals.keys) { endZoomEdit(id: id) }
        for id in Array(speedEditOriginals.keys) { endSpeedEdit(id: id) }
        for id in Array(transitionEditOriginals.keys) { endTransitionEdit(id: id) }
        endZoomTransitionDurationEdit()
        endBackgroundDragEdit()
    }

    func undo() {
        finishSegmentEdits()
        guard let action = undoStack.popLast() else { return }
        isUndoingOrRedoing = true
        defer {
            isUndoingOrRedoing = false
            updateUndoRedoState()
        }
        applyUndoRedo(action, targetStack: &redoStack)
    }

    func redo() {
        finishSegmentEdits()
        guard let action = redoStack.popLast() else { return }
        isUndoingOrRedoing = true
        defer {
            isUndoingOrRedoing = false
            updateUndoRedoState()
        }
        applyUndoRedo(action, targetStack: &undoStack)
    }

    private func applyUndoRedo(_ action: EditorAction, targetStack: inout [EditorAction]) {
        switch action {
        case .trimStart(let old, let new):
            gifTrimStart = old
            targetStack.append(.trimStart(old: new, new: old))
        case .trimEnd(let old, let new):
            gifTrimEnd = old
            targetStack.append(.trimEnd(old: new, new: old))
        case .addZoom(let seg):
            zoomSegments.removeAll { $0.id == seg.id }
            if selectedZoomId == seg.id { selectedZoomId = nil }
            targetStack.append(.removeZoom(segment: seg))
        case .removeZoom(let seg):
            zoomSegments.append(seg)
            selectedZoomId = seg.id
            targetStack.append(.addZoom(segment: seg))
        case .updateZoom(let old, let new):
            if let idx = zoomSegments.firstIndex(where: { $0.id == new.id }) {
                zoomSegments[idx] = old
            }
            targetStack.append(.updateZoom(old: new, new: old))
        case .addSpeed(let seg):
            speedSegments.removeAll { $0.id == seg.id }
            if selectedSpeedId == seg.id { selectedSpeedId = nil }
            targetStack.append(.removeSpeed(segment: seg))
        case .removeSpeed(let seg):
            speedSegments.append(seg)
            selectedSpeedId = seg.id
            targetStack.append(.addSpeed(segment: seg))
        case .updateSpeed(let old, let new):
            if let idx = speedSegments.firstIndex(where: { $0.id == new.id }) {
                speedSegments[idx] = old
            }
            targetStack.append(.updateSpeed(old: new, new: old))
        case .toggleMute(let oldMuted, let newMuted, let oldAudioMode, let newAudioMode):
            isMuted = oldMuted
            exportSettings.audioMode = oldAudioMode
            syncPlayerAudioWithExportSettings()
            targetStack.append(.toggleMute(
                oldMuted: newMuted,
                newMuted: oldMuted,
                oldAudioMode: newAudioMode,
                newAudioMode: oldAudioMode
            ))
        case .updateZoomTransitionDuration(let old, let new):
            zoomTransitionDuration = old
            targetStack.append(.updateZoomTransitionDuration(old: new, new: old))
        case .updateBackground(let oS, let nS, let oP, let nP, let oSh, let nSh, let oC, let nC, let oAl, let nAl, let oAs, let nAs):
            backgroundStyle = oS
            backgroundPadding = oP
            backgroundShadowIntensity = oSh
            backgroundCornerRadius = oC
            backgroundAlignment = oAl
            backgroundAspectRatio = oAs
            targetStack.append(.updateBackground(
                oldStyle: nS, newStyle: oS,
                oldPadding: nP, newPadding: oP,
                oldShadow: nSh, newShadow: oSh,
                oldCorner: nC, newCorner: oC,
                oldAlignment: nAl, newAlignment: oAl,
                oldAspectRatio: nAs, newAspectRatio: oAs
            ))
        case .addClip(let clip, let idx):
            var next = clips
            next.removeAll { $0.id == clip.id }
            clips = next
            if selectedClipId == clip.id { selectedClipId = nil }
            targetStack.append(.removeClip(clip: clip, index: idx))
        case .removeClip(let clip, let idx):
            var next = clips
            next.insert(clip, at: max(0, min(idx, next.count)))
            clips = next
            selectedClipId = clip.id
            targetStack.append(.addClip(clip: clip, index: idx))
        case .updateClip(let old, let new):
            if let idx = clips.firstIndex(where: { $0.id == new.id }) {
                var next = clips
                next[idx] = old
                clips = next
            }
            targetStack.append(.updateClip(old: new, new: old))
        case .moveClip(let id, let from, let to):
            if let idx = clips.firstIndex(where: { $0.id == id }) {
                var next = clips
                let item = next.remove(at: idx)
                next.insert(item, at: max(0, min(from, next.count)))
                clips = next
            }
            targetStack.append(.moveClip(id: id, fromIndex: to, toIndex: from))
        case .splitClip(let orig, let idx, let first, let second):
            var next = clips
            next.removeAll { $0.id == first.id || $0.id == second.id }
            next.insert(orig, at: max(0, min(idx, next.count)))
            clips = next
            selectedClipId = orig.id
            targetStack.append(.mergeSplitClip(original: orig, index: idx, first: first, second: second))
        case .mergeSplitClip(let orig, let idx, let first, let second):
            var next = clips
            let insertAt = next.firstIndex(where: { $0.id == orig.id }) ?? max(0, min(idx, next.count))
            next.removeAll { $0.id == orig.id }
            next.insert(contentsOf: [first, second], at: max(0, min(insertAt, next.count)))
            clips = next
            selectedClipId = second.id
            targetStack.append(.splitClip(original: orig, index: insertAt, first: first, second: second))
        case .addTransition(let seg):
            transitions.removeAll { $0.id == seg.id }
            if selectedTransitionId == seg.id { selectedTransitionId = nil }
            targetStack.append(.removeTransition(segment: seg))
        case .removeTransition(let seg):
            transitions.append(seg)
            selectedTransitionId = seg.id
            targetStack.append(.addTransition(segment: seg))
        case .updateTransition(let old, let new):
            if let idx = transitions.firstIndex(where: { $0.id == new.id }) {
                transitions[idx] = old
            }
            targetStack.append(.updateTransition(old: new, new: old))
        }
    }

    private func updateUndoRedoState() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        updateHasUnsavedChanges()
    }

    // MARK: - 导出快照制作

    func makeExportSnapshot() async -> VideoEditorExportSnapshot {
        let computedPaths = await autoFocusWorker.paths(for: zoomSegments, metadata: recordingMetadata)
        return VideoEditorExportSnapshot(
            sourceURL: sourceURL,
            assetURL: sourceURL,
            clips: clips,
            zoomSegments: zoomSegments,
            transitions: transitions,
            speedSegments: speedSegments,
            autoFocusPaths: computedPaths,
            zoomTransitionDuration: zoomTransitionDuration,
            backgroundStyle: backgroundStyle,
            backgroundPadding: backgroundPadding,
            backgroundShadowIntensity: backgroundShadowIntensity,
            backgroundCornerRadius: backgroundCornerRadius,
            backgroundAlignment: backgroundAlignment,
            naturalSize: naturalSize,
            duration: duration,
            exportSettings: exportSettings,
            audioTrackRoles: audioTrackRoles,
            originalAudioSettings: originalAudioSettings,
            backgroundMusic: backgroundMusic,
            colorAdjustments: colorAdjustments,
            filterSettings: filterSettings
        )
    }

    // MARK: - 序列查询与辅助计算

    func placement(atSequence t: TimeInterval) -> TimelineSequence.Placement? {
        TimelineSequence.placement(at: t, in: placements)
    }

    func sourceContext(atSequence t: TimeInterval) -> (clip: TimelineClip, sourceTime: TimeInterval)? {
        guard let placement = TimelineSequence.activePlacement(at: t, in: placements) else { return nil }
        return (placement.clip, placement.sourceTime(at: t))
    }

    func isPlayableMaterial(atSequence t: TimeInterval) -> Bool {
        sourceContext(atSequence: t) != nil
    }

    private func placementForClip(_ id: UUID?) -> TimelineSequence.Placement? {
        guard let id else { return nil }
        if cachedPlacementLookup == nil {
            cachedPlacementLookup = Dictionary(uniqueKeysWithValues: placements.map { ($0.clip.id, $0) })
        }
        return cachedPlacementLookup?[id]
    }

    func playbackSequenceTime(atTimeline t: TimeInterval) -> TimeInterval? {
        guard let context = sourceContext(atSequence: t),
              let pPlacement = playbackPlacements.first(where: { $0.clip.id == context.clip.id })
        else { return nil }
        return pPlacement.sequenceTime(atSource: context.sourceTime)
    }

    // MARK: - 内部缓存失效 & 变速预览构建

    private func invalidateTimelineCaches() {
        cachedPlacements = nil
        cachedPlacementLookup = nil
        cachedPlaybackPlacements = nil
        cachedSequenceDuration = nil
        cachedTimelineDuration = nil
        cachedSequenceMap = nil
        timelineLayoutRevision &+= 1
        scheduleMappedAutoFocusPaths()
        recalculateEstimatedFileSize()
    }

    private func updateClipActionAvailability() {
        guard !isGIF else {
            canSplitAtPlayhead = false
            canDeleteSelectedClip = false
            return
        }
        if let placement = activePlacement {
            let cutPoint = placement.sourceTime(at: CMTimeGetSeconds(currentTime))
            canSplitAtPlayhead = cutPoint - placement.clip.sourceStart >= TimelineClip.minDuration
                && placement.clip.sourceEnd - cutPoint >= TimelineClip.minDuration
        } else {
            canSplitAtPlayhead = false
        }
        canDeleteSelectedClip = clips.count > 1 && targetClip != nil
    }

    private func updateHasUnsavedChanges() {
        let clipsChanged = clips != initialClips
        let zoomChanged = !zoomSegments.isEmpty
            || abs(zoomTransitionDuration - ZoomCalculator.defaultTransitionDuration) > 0.001
        let transitionChanged = !transitions.isEmpty
        let speedChanged = !speedSegments.isEmpty
        let bgChanged = backgroundStyle != .none
            || backgroundPadding > 0.5
            || backgroundShadowIntensity > 0.01
            || backgroundCornerRadius > 0.5
            || backgroundAlignment != .center
            || backgroundAspectRatio != .auto
        let muteChanged = isMuted
        let audioChanged = !originalAudioSettings.isDefault || backgroundMusic != nil
        let pictureChanged = !colorAdjustments.isDefault || !filterSettings.isDefault
        let defaultQuality = ExportSettings().quality
        let exportChanged = exportSettings.dimensionPreset != .original
            || exportSettings.audioMode != .keep
            || exportSettings.format != initialExportFormat
            || exportSettings.quality != defaultQuality
        hasUnsavedChanges = canUndo
            || clipsChanged
            || zoomChanged
            || transitionChanged
            || speedChanged
            || bgChanged
            || muteChanged
            || audioChanged
            || pictureChanged
            || exportChanged
    }

    func beginSpeedTrackDrag() {
        guard !isPerformanceWorkClosed else { return }
        speedTrackDragInProgress = true
        speedTrackDragDidChange = false
    }

    func endSpeedTrackDrag() {
        guard !isPerformanceWorkClosed, speedTrackDragInProgress else { return }
        speedTrackDragInProgress = false
        if speedTrackDragDidChange {
            speedTrackDragDidChange = false
            scheduleSpeedPreviewRebuild(immediate: true)
        }
    }

    private func scheduleSpeedPreviewRebuild(immediate: Bool = false) {
        guard !isPerformanceWorkClosed else { return }
        if speedTrackDragInProgress {
            speedTrackDragDidChange = true
            return
        }
        let debounce = !immediate && (speedPreviewIsPreparing || speedPreviewItem != nil)
        speedPreviewRevision += 1
        let revision = speedPreviewRevision
        speedPreviewBuildTask?.cancel()
        speedPreviewBuildTask = nil
        speedPreviewBuildFailed = false

        guard !isGIF, hasSpeedSegments, !clips.isEmpty else {
            speedPreviewIsPreparing = false
            speedPreviewCompositorContext = nil
            if speedPreviewItem != nil {
                speedPreviewItem = nil
                activeItemSource = nil
                seekPlayerInternally(to: CMTimeGetSeconds(currentTime))
            } else {
                refreshPreviewRateSchedule()
            }
            return
        }

        speedPreviewIsPreparing = true
        previewRateController?.setPlaybackIntent(false)
        previewRateController?.setEnabled(false)
        player.pause()
        internalSeekToken = nil
        handoffSeekToken = nil
        handoffSeekInFlight = false

        let clipsSnap = clips
        let mapSnap = sequenceMap
        speedPreviewBuildTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if debounce {
                    try await Task.sleep(nanoseconds: 120_000_000)
                }
                let built = try await makeSpeedPreviewItem(clips: clipsSnap, map: mapSnap)
                guard !Task.isCancelled, speedPreviewRevision == revision else { return }
                speedPreviewItem = built.item
                speedPreviewCompositorContext = built.compositorContext
                speedPreviewIsPreparing = false
                activeItemSource = nil
                player.replaceCurrentItem(with: built.item)
                built.item.audioTimePitchAlgorithm = .spectral
                syncPlayerAudioWithExportSettings()
                refreshPreviewPictureFilterComposition()
                seekPlayerInternally(to: CMTimeGetSeconds(currentTime))
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, speedPreviewRevision == revision else { return }
                speedPreviewIsPreparing = false
                speedPreviewBuildFailed = true
                speedPreviewCompositorContext = nil
                playbackState.setPlaying(false)
                speedPreviewItem = nil
                activeItemSource = nil
                showNotice("变速预览构建失败，已回退原速预览：\(error.localizedDescription)")
                seekPlayerInternally(to: CMTimeGetSeconds(currentTime))
            }
        }
    }

    private func makeSpeedPreviewItem(
        clips clipsSnap: [TimelineClip],
        map: TimelineSequenceMap
    ) async throws -> (item: AVPlayerItem, compositorContext: SpeedPreviewCompositorContext?) {
        let comp = AVMutableComposition()
        let primaryVideo = try await asset.loadTracks(withMediaType: .video).first
        let primaryTransform = try await primaryVideo?.load(.preferredTransform) ?? .identity
        let primaryNatural = try await primaryVideo?.load(.naturalSize) ?? naturalSize
        let nominalFPS = try await primaryVideo?.load(.nominalFrameRate) ?? 30
        let fps = max(10, min(120, Int(nominalFPS > 0 ? nominalFPS.rounded() : 30)))
        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))

        struct ClipTrackInfo {
            let track: AVAssetTrack
            let transform: CGAffineTransform
            let size: CGSize
        }
        var sourceInfo: [TimelineClip.Source: ClipTrackInfo] = [:]
        if let primaryVideo {
            sourceInfo[.primary] = ClipTrackInfo(track: primaryVideo, transform: primaryTransform, size: primaryNatural)
        }
        var orderedSources: [TimelineClip.Source] = []
        for clip in clipsSnap {
            try Task.checkCancellation()
            if !orderedSources.contains(clip.source) {
                orderedSources.append(clip.source)
            }
            if sourceInfo[clip.source] == nil {
                if let tr = try await clipAsset(for: clip).loadTracks(withMediaType: .video).first {
                    let tf = try await tr.load(.preferredTransform)
                    let sz = try await tr.load(.naturalSize)
                    sourceInfo[clip.source] = ClipTrackInfo(track: tr, transform: tf, size: sz)
                }
            }
        }

        let isHeterogeneous = orderedSources.count > 1 || sourceInfo.values.contains { info in
            abs(info.transform.a - primaryTransform.a) > 1e-3
                || abs(info.transform.b - primaryTransform.b) > 1e-3
                || abs(info.transform.c - primaryTransform.c) > 1e-3
                || abs(info.transform.d - primaryTransform.d) > 1e-3
                || abs(info.size.width - primaryNatural.width) > 1.0
                || abs(info.size.height - primaryNatural.height) > 1.0
        }

        var compVideoTracks: [AVMutableCompositionTrack] = []
        var trackTransforms: [CMPersistentTrackID: CGAffineTransform] = [:]
        var rawEntries: [(seqStart: Double, seqEnd: Double, trackID: CMPersistentTrackID, preferredTransform: CGAffineTransform)] = []

        if isHeterogeneous {
            var trackBySource: [TimelineClip.Source: AVMutableCompositionTrack] = [:]
            for src in orderedSources {
                guard let vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw VideoEditorExportError.exportSessionCreationFailed
                }
                vTrack.preferredTransform = .identity
                trackBySource[src] = vTrack
                compVideoTracks.append(vTrack)
                trackTransforms[vTrack.trackID] = sourceInfo[src]?.transform ?? primaryTransform
            }
            var cursor = CMTime.zero
            for clip in clipsSnap {
                try Task.checkCancellation()
                let dur = CMTime(seconds: clip.duration, preferredTimescale: 600)
                let range = CMTimeRange(start: CMTime(seconds: clip.sourceStart, preferredTimescale: 600), duration: dur)
                let seqStart = CMTimeGetSeconds(cursor)
                let seqEnd = seqStart + clip.duration
                for src in orderedSources {
                    guard let dst = trackBySource[src] else { continue }
                    if src == clip.source, let info = sourceInfo[src] {
                        try dst.insertTimeRange(range, of: info.track, at: cursor)
                        rawEntries.append((seqStart, seqEnd, dst.trackID, info.transform))
                    } else if CMTimeCompare(dur, .zero) > 0 {
                        dst.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: dur))
                    }
                }
                cursor = CMTimeAdd(cursor, dur)
            }
        } else {
            guard let vTrack = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw VideoEditorExportError.exportSessionCreationFailed
            }
            vTrack.preferredTransform = primaryTransform
            var cursor = CMTime.zero
            for clip in clipsSnap {
                try Task.checkCancellation()
                let dur = CMTime(seconds: clip.duration, preferredTimescale: 600)
                let range = CMTimeRange(start: CMTime(seconds: clip.sourceStart, preferredTimescale: 600), duration: dur)
                if let info = sourceInfo[clip.source] {
                    try vTrack.insertTimeRange(range, of: info.track, at: cursor)
                } else if CMTimeCompare(dur, .zero) > 0 {
                    vTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: dur))
                }
                cursor = CMTimeAdd(cursor, dur)
            }
            compVideoTracks.append(vTrack)
            trackTransforms[vTrack.trackID] = primaryTransform
        }

        for vTrack in compVideoTracks {
            for span in map.spans.reversed() where abs(span.rate - 1.0) > 0.001 {
                vTrack.scaleTimeRange(
                    CMTimeRange(start: CMTime(seconds: span.seqStart, preferredTimescale: 600), duration: CMTime(seconds: span.seqDuration, preferredTimescale: 600)),
                    toDuration: CMTime(seconds: span.scaledDuration, preferredTimescale: 600)
                )
            }
        }

        let primaryAudios = try await asset.loadTracks(withMediaType: .audio)
        for lane in 0 ..< max(1, primaryAudios.count) {
            try Task.checkCancellation()
            guard let aTrack = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            var aCursor = CMTime.zero
            var inserted = false
            for clip in clipsSnap {
                let dur = CMTime(seconds: clip.duration, preferredTimescale: 600)
                let range = CMTimeRange(start: CMTime(seconds: clip.sourceStart, preferredTimescale: 600), duration: dur)
                let src: AVAssetTrack? = if clip.isPrimary {
                    lane < primaryAudios.count ? primaryAudios[lane] : nil
                } else if lane == 0 {
                    try await clipAsset(for: clip).loadTracks(withMediaType: .audio).first
                } else {
                    nil
                }
                if let src {
                    try aTrack.insertTimeRange(range, of: src, at: aCursor)
                    inserted = true
                } else {
                    aTrack.insertEmptyTimeRange(CMTimeRange(start: aCursor, duration: dur))
                }
                aCursor = CMTimeAdd(aCursor, dur)
            }
            if inserted {
                for span in map.spans.reversed() where abs(span.rate - 1.0) > 0.001 {
                    aTrack.scaleTimeRange(
                        CMTimeRange(start: CMTime(seconds: span.seqStart, preferredTimescale: 600), duration: CMTime(seconds: span.seqDuration, preferredTimescale: 600)),
                        toDuration: CMTime(seconds: span.scaledDuration, preferredTimescale: 600)
                    )
                }
            } else {
                comp.removeTrack(aTrack)
            }
        }

        let playerItem = AVPlayerItem(asset: comp)
        var compositorContext: SpeedPreviewCompositorContext? = nil
        if isHeterogeneous {
            let safeRenderSize = (naturalSize.width > 1 && naturalSize.height > 1)
                ? ExportSettings.evenDimensions(naturalSize)
                : ExportSettings.evenDimensions(CGSize(width: abs(primaryNatural.applying(primaryTransform).width), height: abs(primaryNatural.applying(primaryTransform).height)))
            let clipSegments = rawEntries.map {
                CompositorClipSegment(
                    startTime: map.toOutput($0.seqStart),
                    endTime: map.toOutput($0.seqEnd),
                    trackID: $0.trackID,
                    preferredTransform: $0.preferredTransform
                )
            }
            let ctx = SpeedPreviewCompositorContext(
                composition: comp,
                primaryTransform: primaryTransform,
                clipSegments: clipSegments,
                trackTransforms: trackTransforms,
                frameDuration: frameDuration,
                renderSize: safeRenderSize
            )
            compositorContext = ctx
            let compositor = ZoomCompositor(
                zooms: [],
                transitions: [],
                autoFocusPaths: [:],
                renderSize: safeRenderSize,
                frameDuration: frameDuration,
                transitionDuration: ZoomCalculator.defaultTransitionDuration,
                backgroundStyle: .none,
                backgroundPadding: 0,
                cornerRadius: 0,
                shadowIntensity: 0,
                alignment: .center,
                colorAdjustments: isComparingOriginal ? ColorAdjustments() : colorAdjustments,
                filterSettings: isComparingOriginal ? FilterSettings() : filterSettings
            )
            playerItem.videoComposition = try await compositor.createVideoComposition(
                for: comp,
                timeRange: CMTimeRange(start: .zero, duration: comp.duration),
                sourcePreferredTransform: primaryTransform,
                clipSegments: clipSegments,
                trackTransforms: trackTransforms
            )
        }
        return (playerItem, compositorContext)
    }

    private func currentPreviewRate(at time: CMTime) -> Float {
        guard hasSpeedSegments else { return 1.0 }
        let t = CMTimeGetSeconds(time)
        guard let pt = playbackSequenceTime(atTimeline: t) else { return 1.0 }
        return Float(sequenceMap.rate(atSequence: pt))
    }

    private func applyPreviewRate(_ rate: Float, startPlayback: Bool) {
        let target = rate.isFinite && rate > 0 ? rate : 1.0
        player.defaultRate = target
        if startPlayback || player.rate == 0 {
            player.play()
            syncSecondaryAudioPlayers()
        } else if abs(player.rate - target) > 0.001 {
            player.rate = target
            if let proc = processedOrigPlayer, proc.rate > 0 {
                let activeRate = currentPreviewRate(at: currentTime)
                if abs(proc.rate - activeRate) > 0.01 {
                    proc.rate = activeRate
                }
            }
        }
    }

    @discardableResult
    private func refreshPreviewRateSchedule() -> Int? {
        guard let controller = previewRateController else { return nil }
        var spans: [VideoEditorPreviewRateController.Span] = []
        if speedPreviewItem !== player.currentItem,
           let activeClipId,
           let placement = playbackPlacements.first(where: { $0.clip.id == activeClipId }) {
            spans = sequenceMap.spans.compactMap { span in
                let s = max(span.seqStart, placement.start)
                let e = min(span.seqEnd, placement.end)
                guard e - s > 0.0001 else { return nil }
                return VideoEditorPreviewRateController.Span(
                    start: placement.sourceTime(at: s),
                    end: placement.sourceTime(at: e),
                    rate: Float(span.rate)
                )
            }
        }
        return controller.configure(
            spans: spans,
            item: player.currentItem,
            enabled: isPlaying && internalSeekToken == nil && !handoffSeekInFlight,
            wantsPlayback: isPlaying
        )
    }

    private func timelineTime(atPreviewOutput output: TimeInterval) -> CMTime? {
        guard output.isFinite,
              let playable = TimelineSequence.placement(at: sequenceMap.toSequence(output), in: playbackPlacements),
              let structural = placements.first(where: { $0.clip.id == playable.clip.id })
        else { return nil }
        let sourceTime = playable.sourceTime(at: sequenceMap.toSequence(output))
        return CMTime(seconds: structural.sequenceTime(atSource: sourceTime), preferredTimescale: 600)
    }

    private func previewOutputTime(atTimeline timeline: TimeInterval) -> TimeInterval? {
        guard let seq = playbackSequenceTime(atTimeline: timeline) else { return nil }
        return sequenceMap.toOutput(seq)
    }

    private func currentPlayerTimelineTime() -> CMTime? {
        if speedPreviewItem === player.currentItem {
            let t = player.currentTime()
            guard t.isNumeric else { return nil }
            return timelineTime(atPreviewOutput: CMTimeGetSeconds(t))
        }
        guard let placement = placementForClip(activeClipId) else { return nil }
        let t = player.currentTime()
        guard t.isNumeric else { return nil }
        let srcTime = CMTimeGetSeconds(t)
        guard srcTime >= placement.clip.sourceStart - 0.05, srcTime <= placement.clip.sourceEnd + 0.02 else { return nil }
        return CMTime(seconds: placement.sequenceTime(atSource: srcTime), preferredTimescale: 600)
    }

    private func seekPlayerInternally(to sequenceSeconds: TimeInterval) {
        previewRateController?.setEnabled(false)
        player.pause()
        handoffSeekToken = nil
        handoffSeekInFlight = false
        if speedPreviewIsPreparing {
            internalSeekToken = nil
            return
        }
        let token = UUID()
        internalSeekToken = token
        let targetItemTime: TimeInterval
        if speedPreviewItem === player.currentItem {
            guard let outputTime = previewOutputTime(atTimeline: sequenceSeconds) else {
                internalSeekToken = nil
                return
            }
            targetItemTime = outputTime
        } else if let ctx = sourceContext(atSequence: sequenceSeconds) {
            activeClipId = ctx.clip.id
            activateItemIfNeeded(for: ctx.clip)
            targetItemTime = ctx.sourceTime
        } else {
            internalSeekToken = nil
            setupTimeObserver()
            refreshPreviewRateSchedule()
            return
        }

        let rateGen = refreshPreviewRateSchedule()
        let rateController = previewRateController
        if let rateGen {
            rateController?.awaitSeekLanding(at: targetItemTime, ifGeneration: rateGen)
        }
        let tolBefore = abs(targetItemTime) <= 1.0 / 30.0 ? CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600) : .zero
        player.seek(
            to: CMTime(seconds: targetItemTime, preferredTimescale: 600),
            toleranceBefore: tolBefore,
            toleranceAfter: .zero
        ) { [weak self, weak rateController] finished in
            if finished, let rateGen {
                rateController?.resumeAfterSeek(ifGeneration: rateGen)
            }
            Task { @MainActor [weak self] in
                guard let self, internalSeekToken == token else { return }
                internalSeekToken = nil
                setupTimeObserver()
                refreshPreviewRateSchedule()
                guard finished else {
                    pause()
                    return
                }
                if isPlaying, player.rate == 0 {
                    applyPreviewRate(speedPreviewItem == nil ? currentPreviewRate(at: currentTime) : 1, startPlayback: true)
                }
            }
        }
    }

    private func activateItemIfNeeded(for clip: TimelineClip) {
        guard activeItemSource != clip.source else { return }
        let item = clip.isPrimary ? primaryPlayerItem : AVPlayerItem(asset: clipAsset(for: clip))
        if player.currentItem !== item {
            player.replaceCurrentItem(with: item)
        }
        activeItemSource = clip.source
        player.currentItem?.audioTimePitchAlgorithm = .spectral
        syncPlayerAudioWithExportSettings()
        refreshPreviewPictureFilterComposition()
    }

    private func clampTimelineTime(_ time: CMTime) -> CMTime {
        CMTimeClampToRange(time, range: CMTimeRange(start: .zero, end: timelineDuration))
    }

    private func normalizedTimelineTime(_ time: CMTime) -> CMTime {
        let clamped = CMTimeGetSeconds(clampTimelineTime(time))
        guard sourceContext(atSequence: clamped) == nil else {
            return activeTimelineTime(clamped)
        }
        var before: TimeInterval?
        var after: TimeInterval?
        for placement in placements where placement.activeEnd > placement.activeStart {
            if placement.activeEnd <= clamped {
                before = max(before ?? 0, placement.activeEnd - 0.0001)
            } else if placement.activeStart >= clamped {
                after = min(after ?? .greatestFiniteMagnitude, placement.activeStart)
            }
        }
        let resolved: TimeInterval
        switch (before, after) {
        case let (b?, a?): resolved = clamped - b <= a - clamped ? b : a
        case let (b?, nil): resolved = b
        case let (nil, a?): resolved = a
        default: resolved = clamped
        }
        return activeTimelineTime(resolved)
    }

    private func activeTimelineTime(_ seconds: TimeInterval) -> CMTime {
        let ticks = seconds * 600
        for candidate in [ticks.rounded(), ticks.rounded(.up), ticks.rounded(.down)] {
            let t = CMTime(value: CMTimeValue(candidate), timescale: 600)
            if sourceContext(atSequence: CMTimeGetSeconds(t)) != nil {
                return t
            }
        }
        return CMTime(seconds: seconds, preferredTimescale: 600)
    }

    private func setupTimeObserver() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        timeObserverGeneration += 1
        let gen = timeObserverGeneration
        lastTimeObserverUpdate = 0

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      self.timeObserverGeneration == gen,
                      !self.playbackState.isScrubbing,
                      !self.speedPreviewIsPreparing,
                      !self.handoffSeekInFlight,
                      self.internalSeekToken == nil
                else { return }
                let latest = self.player.currentTime()
                guard latest.isNumeric else { return }
                let now = ProcessInfo.processInfo.systemUptime
                guard now - self.lastTimeObserverUpdate >= 1.0 / 30.0 else { return }
                self.lastTimeObserverUpdate = now
                self.handlePlaybackTick(itemTime: CMTimeGetSeconds(latest))
            }
        }
    }

    private func handlePlaybackTick(itemTime: Double) {
        guard !speedPreviewIsPreparing else { return }
        if speedPreviewItem === player.currentItem {
            let outDur = sequenceMap.outputDuration
            guard outDur > 0.02 else {
                pauseAtPendingPosition()
                return
            }
            if itemTime >= outDur - 0.01 {
                if isLooping {
                    seek(to: .zero)
                    play()
                } else {
                    pauseAtPendingPosition()
                    seek(to: .zero)
                }
                return
            }
            if let time = timelineTime(atPreviewOutput: itemTime) {
                playbackState.setCurrentTime(time)
                if isPlaying, !isComparingOriginal, let proc = processedOrigPlayer, proc.rate > 0 {
                    let desiredRate = currentPreviewRate(at: time)
                    if abs(proc.rate - desiredRate) > 0.01 {
                        proc.defaultRate = desiredRate
                        proc.rate = desiredRate
                    }
                }
                updateClipActionAvailability()
            }
            return
        }

        guard let placement = placementForClip(activeClipId) else {
            seekPlayerInternally(to: CMTimeGetSeconds(currentTime))
            return
        }
        let clip = placement.clip
        guard itemTime >= clip.sourceStart - 0.05 else { return }
        if itemTime >= clip.sourceEnd - 0.01 {
            advanceToClip(after: placement)
            return
        }
        let nextTime = CMTime(seconds: placement.sequenceTime(atSource: itemTime), preferredTimescale: 600)
        playbackState.setCurrentTime(nextTime)
        if isPlaying, !isComparingOriginal, let proc = processedOrigPlayer, proc.rate > 0 {
            let desiredRate = currentPreviewRate(at: nextTime)
            if abs(proc.rate - desiredRate) > 0.01 {
                proc.defaultRate = desiredRate
                proc.rate = desiredRate
            }
        }
        updateClipActionAvailability()
    }

    private func advanceToClip(after placement: TimelineSequence.Placement) {
        previewRateController?.setEnabled(false)
        player.pause()
        let nextIdx = placement.index + 1
        guard nextIdx < clips.count else {
            if isLooping && CMTimeGetSeconds(timelineDuration) > 0.02 {
                seek(to: .zero)
                play()
            } else {
                pauseAtPendingPosition()
                seek(to: .zero)
            }
            return
        }

        let next = clips[nextIdx]
        let nextId = next.id
        let nextSeqTime = placementForClip(nextId)?.activeStart ?? CMTimeGetSeconds(currentTime)
        activeClipId = nextId
        activateItemIfNeeded(for: next)
        let token = UUID()
        handoffSeekToken = token
        handoffSeekInFlight = true
        let rateGen = refreshPreviewRateSchedule()
        let rateController = previewRateController
        if let rateGen {
            rateController?.awaitSeekLanding(at: next.sourceStart, ifGeneration: rateGen)
        }
        let tolBefore = abs(next.sourceStart) <= 1.0 / 30.0 ? CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600) : .zero
        player.seek(
            to: CMTime(seconds: next.sourceStart, preferredTimescale: 600),
            toleranceBefore: tolBefore,
            toleranceAfter: .zero
        ) { [weak self, weak rateController] finished in
            if finished, let rateGen {
                rateController?.resumeAfterSeek(ifGeneration: rateGen)
            }
            Task { @MainActor [weak self] in
                guard let self, handoffSeekToken == token else { return }
                handoffSeekToken = nil
                setupTimeObserver()
                handoffSeekInFlight = false
                refreshPreviewRateSchedule()
                guard activeClipId == nextId else { return }
                guard finished else { pause(); return }
                guard isPlaying else { return }
                if player.rate == 0 {
                    applyPreviewRate(currentPreviewRate(at: CMTime(seconds: nextSeqTime, preferredTimescale: 600)), startPlayback: true)
                }
            }
        }
    }

    private func setupEndObserver() {
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self,
                      !self.handoffSeekInFlight,
                      self.internalSeekToken == nil,
                      let item = notification.object as? AVPlayerItem,
                      item === self.player.currentItem else { return }
                if self.speedPreviewItem === item {
                    if self.isLooping && self.sequenceMap.outputDuration > 0.02 {
                        self.seek(to: .zero)
                        self.play()
                    } else {
                        self.pauseAtPendingPosition()
                        self.seek(to: .zero)
                    }
                    return
                }
                guard let placement = self.placementForClip(self.activeClipId) else { return }
                self.advanceToClip(after: placement)
            }
        }
    }

    // MARK: - 自动运镜路径构建

    private func rebuildAutoFocusPaths(for segments: [ZoomSegment]) {
        guard !isPerformanceWorkClosed else { return }
        autoFocusRequestRevision &+= 1
        let rev = autoFocusRequestRevision
        autoFocusBuildTask?.cancel()
        guard let metadata = recordingMetadata, !metadata.mouseSamples.isEmpty else { return }
        let worker = autoFocusWorker
        autoFocusBuildTask = Task { [weak self] in
            let paths = await worker.paths(for: segments, metadata: metadata)
            guard !Task.isCancelled, let self, self.autoFocusRequestRevision == rev else { return }
            self.autoFocusPaths = paths
            self.autoFocusPathRevision &+= 1
            self.scheduleMappedAutoFocusPaths()
        }
    }

    private func scheduleMappedAutoFocusPaths() {
        guard !isPerformanceWorkClosed else { return }
        mappedAutoFocusBuildTask?.cancel()
        guard !autoFocusPaths.isEmpty else {
            mappedAutoFocusPaths = [:]
            return
        }
        let rev = autoFocusPathRevision
        let layoutRev = timelineLayoutRevision
        let paths = autoFocusPaths
        let layout = placements
        let worker = autoFocusWorker
        mappedAutoFocusBuildTask = Task { [weak self] in
            let mapped = await worker.timelinePaths(paths, placements: layout)
            guard !Task.isCancelled, let self, self.autoFocusPathRevision == rev, self.timelineLayoutRevision == layoutRev else { return }
            self.mappedAutoFocusPaths = mapped
            self.autoFocusPathRevision &+= 1
        }
    }

    // MARK: - 背景壁纸缓存

    private func handleBackgroundStyleChange() {
        switch backgroundStyle {
        case .image(let url), .blurredImage(let url):
            loadingBackgroundURL = url
            let needsBlur: Bool = {
                if case .blurredImage = backgroundStyle { return true }
                return false
            }()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let img = NSImage(contentsOf: url) else { return }
                let blurred = needsBlur ? Self.gaussianBlur(img, radius: 22) : nil
                DispatchQueue.main.async {
                    guard let self, self.loadingBackgroundURL == url else { return }
                    self.cachedBackgroundImage = img
                    self.cachedBlurredImage = blurred
                }
            }
        default:
            loadingBackgroundURL = nil
            cachedBackgroundImage = nil
            cachedBlurredImage = nil
        }
    }

    private nonisolated static func gaussianBlur(_ image: NSImage, radius: CGFloat) -> NSImage? {
        guard let tiff = image.tiffRepresentation, let ci = CIImage(data: tiff) else { return nil }
        let blurred = ci.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: ci.extent)
        let rep = NSCIImageRep(ciImage: blurred)
        let out = NSImage(size: rep.size)
        out.addRepresentation(rep)
        return out
    }

    // MARK: - 体积预估

    func recalculateEstimatedFileSize(immediate: Bool = false) {
        guard !isPerformanceWorkClosed else { return }
        estimateRevision &+= 1
        let rev = estimateRevision
        estimateTask?.cancel()
        estimateTask = Task { [weak self] in
            if !immediate { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard !Task.isCancelled, let self else { return }
            let attrs = try? FileManager.default.attributesOfItem(atPath: self.sourceURL.path)
            let srcSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            guard srcSize > 0 else { return }
            let srcDur = max(0.1, CMTimeGetSeconds(self.duration))
            let outDur = max(0.1, self.sequenceMap.outputDuration)
            let durRatio = outDur / srcDur
            let exportSize = self.exportSettings.exportSize(from: self.naturalSize)
            let origPixels = max(1, self.naturalSize.width * self.naturalSize.height)
            let canvasSize = VideoEditorExportLayout.canvasSize(exportSize: exportSize, backgroundStyle: self.backgroundStyle, padding: self.backgroundPadding)
            let dimRatio = (canvasSize.width * canvasSize.height) / origPixels
            let qualityMult = Double(self.exportSettings.quality.bitrateMultiplier)
            let audioMult = self.exportSettings.audioMode == .mute ? 0.9 : 1.0
            let estimated = Int64(max(1024, Double(srcSize) * durRatio * dimRatio * qualityMult * audioMult))
            guard self.estimateRevision == rev else { return }
            self.estimatedFileSize = estimated
        }
    }

    // MARK: - 时间格式化

    static func formatShortTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(floor(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }

    static func formatPrecisionTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00.0" }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let tenths = Int((seconds - floor(seconds)) * 10)
        return String(format: "%02d:%02d.%d", mins, secs, tenths)
    }
}

extension VideoEditorState: PictureAdjustmentHost {
    var hostAdjustments: ColorAdjustments { colorAdjustments }
    var hostFilter: FilterSettings { filterSettings }
    var supportsCanvasSampling: Bool { false }

    func resetAllAdjustments() {
        colorAdjustments = ColorAdjustments()
    }

    func resetAdjustmentsSection(_ section: AdjustmentSectionKind) {
        switch section {
        case .light: colorAdjustments.resetLight()
        case .color: colorAdjustments.resetColor()
        case .blackAndWhite: colorAdjustments.resetBW()
        case .whiteBalance: colorAdjustments.resetWhiteBalance()
        case .curves: colorAdjustments.resetCurves()
        case .levels: colorAdjustments.resetLevels()
        case .definition: colorAdjustments.resetDefinition()
        case .selectiveColor: colorAdjustments.resetSelectiveColor()
        case .noiseReduction: colorAdjustments.resetNoiseReduction()
        case .sharpen: colorAdjustments.resetSharpen()
        case .vignette: colorAdjustments.resetVignette()
        }
    }

    func applyAutoForSection(_ section: AdjustmentSectionKind) {
        if let poster = posterCIImage {
            colorAdjustments = ImagePipelineRenderer.shared.computeAutoAdjustSection(
                section,
                from: poster,
                current: colorAdjustments
            )
            return
        }
        let srcAsset = asset
        let atTime = player.currentTime()
        Task.detached(priority: .userInitiated) { [weak self] in
            let gen = AVAssetImageGenerator(asset: srcAsset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 720, height: 720)
            let cg: CGImage? = await withCheckedContinuation { cont in
                gen.generateCGImagesAsynchronously(forTimes: [NSValue(time: atTime)]) { _, img, _, _, _ in
                    cont.resume(returning: img)
                }
            }
            guard let cg else { return }
            let ci = CIImage(cgImage: cg)
            await MainActor.run { [weak self] in
                guard let self, !self.isPerformanceWorkClosed else { return }
                self.posterCIImage = ci
                self.colorAdjustments = ImagePipelineRenderer.shared.computeAutoAdjustSection(
                    section,
                    from: ci,
                    current: self.colorAdjustments
                )
            }
        }
    }

    func applyAdjustmentMutation(_ mutate: (inout ColorAdjustments) -> Void, recordUndo: Bool) {
        var next = colorAdjustments
        mutate(&next)
        colorAdjustments = next
    }

    func handleContinuousEditChanged(isEditing: Bool) {
        if !isEditing {
            refreshPreviewPictureFilterComposition()
        }
    }

    func setFilterPreset(_ preset: PhotoFilterPreset) {
        var next = filterSettings
        next.preset = preset
        if preset != .none && next.intensity <= 0.05 {
            next.intensity = 1.0
        }
        filterSettings = next
    }

    func setFilterIntensity(_ intensity: Double) {
        var next = filterSettings
        next.intensity = min(max(intensity, 0.0), 1.0)
        filterSettings = next
    }
}
