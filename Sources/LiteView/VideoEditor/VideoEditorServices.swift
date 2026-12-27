import AVFoundation
import AppKit
import Combine
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - 1. 运镜插值与裁剪计算器

enum ZoomCalculator {
    static let transitionDurationRange: ClosedRange<TimeInterval> = 0.15 ... 0.80
    static let defaultTransitionDuration: TimeInterval = 0.40
    static let neutralCenter = CGPoint(x: 0.5, y: 0.5)

    static func clampTransitionDuration(_ value: TimeInterval) -> TimeInterval {
        min(max(value, transitionDurationRange.lowerBound), transitionDurationRange.upperBound)
    }

    static func easeInOutCubic(_ t: Double) -> Double {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    static func interpolateCenter(from start: CGPoint, to end: CGPoint, progress: Double) -> CGPoint {
        let t = CGFloat(min(max(progress, 0), 1))
        return CGPoint(
            x: start.x + (end.x - start.x) * t,
            y: start.y + (end.y - start.y) * t
        )
    }

    /// 计算在 CoreImage 坐标系（左下角为原点，Y 向上）的裁剪矩形
    static func calculateCropRect(
        center: CGPoint,
        zoomLevel: CGFloat,
        frameSize: CGSize
    ) -> CGRect {
        guard zoomLevel > 1.0, frameSize.width > 0, frameSize.height > 0 else {
            return CGRect(origin: .zero, size: frameSize)
        }
        let cropWidth = frameSize.width / zoomLevel
        let cropHeight = frameSize.height / zoomLevel
        let maxOriginX = max(0, frameSize.width - cropWidth)
        let maxOriginY = max(0, frameSize.height - cropHeight)

        // CoreImage 原点在左下，SwiftUI/UI 点坐标在左上，需要翻转 Y
        let flippedCenterY = 1.0 - center.y
        let originX = max(0, min(center.x * frameSize.width - cropWidth * 0.5, maxOriginX))
        let originY = max(0, min(flippedCenterY * frameSize.height - cropHeight * 0.5, maxOriginY))
        return CGRect(x: originX, y: originY, width: cropWidth, height: cropHeight)
    }

    static func interpolateZoom(
        segment: ZoomSegment,
        currentTime: TimeInterval,
        transitionDuration: TimeInterval = defaultTransitionDuration
    ) -> (level: CGFloat, center: CGPoint, progress: Double) {
        guard segment.isEnabled else {
            return (1.0, neutralCenter, 0)
        }
        let timeInSegment = currentTime - segment.startTime
        guard timeInSegment >= 0, timeInSegment < segment.duration else {
            return (1.0, segment.zoomCenter, 0)
        }

        let clampedTransition = clampTransitionDuration(transitionDuration)
        let effectiveTransition = min(clampedTransition, segment.duration * 0.45)
        let zoomInEnd = max(effectiveTransition, 0.0001)
        let zoomOutStart = min(max(segment.duration - effectiveTransition, 0), segment.duration)

        let progress: Double
        if timeInSegment < zoomInEnd {
            progress = easeInOutCubic(timeInSegment / zoomInEnd)
        } else if timeInSegment > zoomOutStart {
            let denom = max(segment.duration - zoomOutStart, 0.0001)
            progress = 1.0 - easeInOutCubic((timeInSegment - zoomOutStart) / denom)
        } else {
            progress = 1.0
        }

        let currentLevel = 1.0 + (segment.zoomLevel - 1.0) * CGFloat(progress)
        return (currentLevel, segment.zoomCenter, progress)
    }

    /// 计算用于左上角坐标预览层的缩放与平移（与导出裁剪逻辑保持数学一致，并钳制在可见边界内不露黑边）
    static func calculateTransform(
        zoomLevel: CGFloat,
        center: CGPoint,
        viewSize: CGSize
    ) -> (scale: CGFloat, offset: CGSize) {
        guard zoomLevel > 1.001, viewSize.width > 0, viewSize.height > 0 else {
            return (1.0, .zero)
        }
        let rawOffsetX = (center.x - 0.5) * viewSize.width * zoomLevel
        let rawOffsetY = (center.y - 0.5) * viewSize.height * zoomLevel
        let maxOffsetX = (viewSize.width * (zoomLevel - 1.0)) * 0.5
        let maxOffsetY = (viewSize.height * (zoomLevel - 1.0)) * 0.5
        let clampedX = max(-maxOffsetX, min(maxOffsetX, -rawOffsetX))
        let clampedY = max(-maxOffsetY, min(maxOffsetY, -rawOffsetY))
        return (zoomLevel, CGSize(width: clampedX, height: clampedY))
    }

    static func activeSegment(at time: TimeInterval, in segments: [ZoomSegment]) -> ZoomSegment? {
        segments
            .filter { $0.isEnabled && $0.contains(time: time) }
            .max { a, b in
                if abs(a.startTime - b.startTime) > 1e-6 {
                    return a.startTime < b.startTime
                }
                return a.id.uuidString < b.id.uuidString
            }
    }
}

// MARK: - 2. 智能运镜跟随引擎（含无鼠标轨迹回退与片段重排重映射）

enum VideoEditorAutoFocusEngine {
    static func resolvedCameraState(
        at time: TimeInterval,
        segments: [ZoomSegment],
        autoFocusPaths: [UUID: [AutoFocusCameraSample]],
        transitionDuration: TimeInterval
    ) -> VideoEditorCameraState {
        guard let active = ZoomCalculator.activeSegment(at: time, in: segments) else {
            return .identity
        }
        let interpolated = ZoomCalculator.interpolateZoom(
            segment: active,
            currentTime: time,
            transitionDuration: transitionDuration
        )
        var center = interpolated.center
        if active.isAutoMode, let path = autoFocusPaths[active.id], !path.isEmpty {
            center = sampledCenter(at: time, in: path)
            // 过渡进入/退出阶段从中心平滑插值
            if interpolated.progress < 0.999 {
                center = ZoomCalculator.interpolateCenter(
                    from: ZoomCalculator.neutralCenter,
                    to: center,
                    progress: interpolated.progress
                )
            }
        }
        return VideoEditorCameraState(
            zoomLevel: interpolated.level,
            center: center,
            activeSegmentID: active.id
        )
    }

    static func buildPath(from metadata: RecordingMetadataLite, segment: ZoomSegment) -> [AutoFocusCameraSample] {
        let samples = metadata.mouseSamples.sorted { $0.time < $1.time }
        guard samples.count >= 2 else { return [] }

        let halfCrop = 0.5 / max(1.0, segment.zoomLevel)
        let deadZone = max(halfCrop * segment.focusMargin, 0.02)
        var currentCenter = clampCenter(
            CGPoint(x: samples[0].normalizedX, y: samples[0].normalizedY),
            halfWidth: halfCrop,
            halfHeight: halfCrop
        )
        var path: [AutoFocusCameraSample] = [AutoFocusCameraSample(time: samples[0].time, center: currentCenter)]
        var prevTime = samples[0].time

        for sample in samples.dropFirst() {
            let dt = max(1.0 / 120.0, sample.time - prevTime)
            prevTime = sample.time
            let cursor = CGPoint(
                x: max(0, min(1, sample.normalizedX)),
                y: max(0, min(1, sample.normalizedY))
            )
            var targetX = currentCenter.x
            if cursor.x > currentCenter.x + deadZone {
                targetX = cursor.x - deadZone
            } else if cursor.x < currentCenter.x - deadZone {
                targetX = cursor.x + deadZone
            }
            var targetY = currentCenter.y
            if cursor.y > currentCenter.y + deadZone {
                targetY = cursor.y - deadZone
            } else if cursor.y < currentCenter.y - deadZone {
                targetY = cursor.y + deadZone
            }
            let target = clampCenter(CGPoint(x: targetX, y: targetY), halfWidth: halfCrop, halfHeight: halfCrop)
            let alpha = CGFloat(1.0 - exp(-segment.followSpeed * dt))
            currentCenter = CGPoint(
                x: currentCenter.x + (target.x - currentCenter.x) * alpha,
                y: currentCenter.y + (target.y - currentCenter.y) * alpha
            )
            path.append(AutoFocusCameraSample(time: sample.time, center: currentCenter))
        }
        return path
    }

    static func sampledCenter(at time: TimeInterval, in path: [AutoFocusCameraSample]) -> CGPoint {
        guard let first = path.first else { return ZoomCalculator.neutralCenter }
        if time <= first.time { return first.center }
        guard let last = path.last else { return ZoomCalculator.neutralCenter }
        if time >= last.time { return last.center }

        var low = 0
        var high = path.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if path[mid].time <= time {
                low = mid
            } else {
                high = mid
            }
        }
        let a = path[low]
        let b = path[high]
        let span = max(0.0001, b.time - a.time)
        let t = (time - a.time) / span
        return ZoomCalculator.interpolateCenter(from: a.center, to: b.center, progress: t)
    }

    static func timelinePath(
        from sourcePath: [AutoFocusCameraSample],
        placements: [TimelineSequence.Placement]
    ) -> [AutoFocusCameraSample] {
        guard !sourcePath.isEmpty else { return [] }
        var mapped: [AutoFocusCameraSample] = []
        for placement in placements where placement.clip.isPrimary && placement.activeDuration > 0 {
            let cStart = placement.clip.sourceStart
            let cEnd = placement.clip.sourceEnd
            for sample in sourcePath where sample.time >= cStart && sample.time <= cEnd {
                mapped.append(
                    AutoFocusCameraSample(
                        time: placement.sequenceTime(atSource: sample.time),
                        center: sample.center
                    )
                )
            }
        }
        return mapped.sorted { $0.time < $1.time }
    }

    static func scaledPath(
        _ sequencePath: [AutoFocusCameraSample],
        map: TimelineSequenceMap
    ) -> [AutoFocusCameraSample] {
        sequencePath.map {
            AutoFocusCameraSample(time: map.toOutput($0.time), center: $0.center)
        }
    }

    private static func clampCenter(_ point: CGPoint, halfWidth: CGFloat, halfHeight: CGFloat) -> CGPoint {
        let minX = min(0.5, halfWidth)
        let maxX = max(0.5, 1.0 - halfWidth)
        let minY = min(0.5, halfHeight)
        let maxY = max(0.5, 1.0 - halfHeight)
        return CGPoint(
            x: max(minX, min(maxX, point.x)),
            y: max(minY, min(maxY, point.y))
        )
    }
}

actor VideoEditorAutoFocusWorker {
    func paths(
        for segments: [ZoomSegment],
        metadata: RecordingMetadataLite?
    ) -> [UUID: [AutoFocusCameraSample]] {
        guard let metadata, !metadata.mouseSamples.isEmpty else { return [:] }
        var result: [UUID: [AutoFocusCameraSample]] = [:]
        for seg in segments where seg.isAutoMode {
            result[seg.id] = VideoEditorAutoFocusEngine.buildPath(from: metadata, segment: seg)
        }
        return result
    }

    func timelinePaths(
        _ paths: [UUID: [AutoFocusCameraSample]],
        placements: [TimelineSequence.Placement]
    ) -> [UUID: [AutoFocusCameraSample]] {
        var result: [UUID: [AutoFocusCameraSample]] = [:]
        for (id, sourcePath) in paths {
            result[id] = VideoEditorAutoFocusEngine.timelinePath(from: sourcePath, placements: placements)
        }
        return result
    }
}

// MARK: - 3. 音频混音工场

enum VideoEditorAudioMixFactory {
    static func makeAudioMix(
        for tracks: [AVAssetTrack],
        settings: ExportSettings,
        roles: [VideoEditorAudioTrackRole]
    ) -> AVMutableAudioMix? {
        guard !tracks.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        let resolvedRoles = roles.count == tracks.count
            ? roles
            : VideoEditorAudioTrackRole.roles(forAudioTrackCount: tracks.count)

        mix.inputParameters = zip(tracks, resolvedRoles).map { track, role in
            let params = AVMutableAudioMixInputParameters(track: track)
            params.setVolume(settings.effectiveVolume(for: role), at: .zero)
            return params
        }
        return mix
    }
}

/// 离线音频变调与音效处理器：利用 AVAudioEngine 离线手动渲染生成带变调/音色效果的 .m4a，用于实时同步试听与无损混音导出
enum VideoAudioEffectProcessor {
    nonisolated static func renderProcessedAudio(
        from sourceURL: URL,
        settings: VideoAudioTrackSettings
    ) async throws -> URL {
        let extractedM4A = try await extractAudioContainerIfNeeded(from: sourceURL)
        let shouldCleanupExtracted = extractedM4A.standardizedFileURL != sourceURL.standardizedFileURL
        defer {
            if shouldCleanupExtracted {
                try? FileManager.default.removeItem(at: extractedM4A)
            }
        }

        let audioFile = try AVAudioFile(forReading: extractedM4A)
        let sourceFormat = audioFile.processingFormat
        let totalFrames = audioFile.length
        guard let renderFormat = AVAudioFormat(
            standardFormatWithSampleRate: max(44100, sourceFormat.sampleRate),
            channels: 2
        ) else {
            throw VideoEditorExportError.exportFailed("无法初始化立体声渲染格式")
        }

        let engine = AVAudioEngine()
        let playerNode = AVAudioPlayerNode()
        // 通过前置混音器统一将单声道/多声道源音频转为标准 2ch Float32，防止 AVAudioUnitTimePitch / AVAudioUnitReverb 报 -10868
        let inputMixer = AVAudioMixerNode()
        let pitchNode = AVAudioUnitTimePitch()
        pitchNode.pitch = Float(min(max(settings.pitchSemitones, -12), 12) * 100.0)
        pitchNode.rate = 1.0

        engine.attach(playerNode)
        engine.attach(inputMixer)
        engine.attach(pitchNode)

        engine.connect(playerNode, to: inputMixer, format: sourceFormat)
        var lastNode: AVAudioNode = pitchNode
        engine.connect(inputMixer, to: pitchNode, format: renderFormat)

        if settings.voicePreset == .robotic {
            let reverb = AVAudioUnitReverb()
            reverb.loadFactoryPreset(.smallRoom)
            reverb.wetDryMix = settings.voicePreset.reverbWetMix
            engine.attach(reverb)
            engine.connect(lastNode, to: reverb, format: renderFormat)
            lastNode = reverb
        }
        engine.connect(lastNode, to: engine.mainMixerNode, format: renderFormat)

        guard totalFrames > 0 else {
            throw VideoEditorExportError.exportFailed("音频内容为空")
        }

        let maxFrames: AVAudioFrameCount = 4096
        try engine.enableManualRenderingMode(.offline, format: renderFormat, maximumFrameCount: maxFrames)
        try engine.start()

        let m4aURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("liteview-fx-\(UUID().uuidString).m4a")
        let m4aSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: renderFormat.sampleRate,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000
        ]

        let expectedOutputFrames = AVAudioFramePosition(
            ceil(Double(totalFrames) * renderFormat.sampleRate / max(1.0, sourceFormat.sampleRate))
        )
        let chunkFrames: AVAudioFrameCount = 32768
        var scheduledSourceFrames: AVAudioFramePosition = 0

        func pumpInputBuffersIfNeeded() throws {
            let consumedApprox = AVAudioFramePosition(
                Double(engine.manualRenderingSampleTime) * sourceFormat.sampleRate / renderFormat.sampleRate
            )
            while audioFile.framePosition < totalFrames,
                  scheduledSourceFrames - consumedApprox < AVAudioFramePosition(chunkFrames * 2) {
                let remaining = totalFrames - audioFile.framePosition
                let toRead = min(chunkFrames, AVAudioFrameCount(max(1, remaining)))
                guard let readBuf = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: toRead) else {
                    break
                }
                try audioFile.read(into: readBuf, frameCount: toRead)
                if readBuf.frameLength == 0 { break }
                scheduledSourceFrames += AVAudioFramePosition(readBuf.frameLength)
                playerNode.scheduleBuffer(readBuf, at: nil)
            }
        }

        do {
            // 同步分块写入内存缓冲，避免 scheduleFile 异步磁盘 IO 在离线渲染首帧时欠载归零
            try pumpInputBuffersIfNeeded()
            playerNode.play()

            let outFile = try AVAudioFile(
                forWriting: m4aURL,
                settings: m4aSettings,
                commonFormat: renderFormat.commonFormat,
                interleaved: renderFormat.isInterleaved
            )

            if let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: maxFrames) {
                while engine.manualRenderingSampleTime < expectedOutputFrames {
                    try Task.checkCancellation()
                    try pumpInputBuffersIfNeeded()
                    let remaining = expectedOutputFrames - engine.manualRenderingSampleTime
                    let framesToRender = min(maxFrames, AVAudioFrameCount(max(1, remaining)))
                    let status = try engine.renderOffline(framesToRender, to: buffer)
                    if status == .success, buffer.frameLength > 0 {
                        try outFile.write(from: buffer)
                    } else if status == .cannotDoInCurrentContext {
                        continue
                    } else {
                        break
                    }
                }
            }
        } catch {
            playerNode.stop()
            engine.stop()
            try? FileManager.default.removeItem(at: m4aURL)
            throw error
        }
        playerNode.stop()
        engine.stop()

        return m4aURL
    }

    private nonisolated static func extractAudioContainerIfNeeded(from url: URL) async throws -> URL {
        let ext = url.pathExtension.lowercased()
        if ["mp3", "m4a", "wav", "aiff", "aif", "caf", "aac", "flac"].contains(ext) {
            return url
        }
        let srcAsset = AVURLAsset(url: url)
        let audioTracks = try await srcAsset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw VideoEditorExportError.exportFailed("原视频不包含音频轨道")
        }
        let duration = try await srcAsset.load(.duration)
        let comp = AVMutableComposition()
        for track in audioTracks {
            if let dst = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try? dst.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
            }
        }
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("liteview-src-audio-\(UUID().uuidString).m4a")
        var succeeded = false
        defer {
            if !succeeded {
                try? FileManager.default.removeItem(at: outURL)
            }
        }
        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetAppleM4A) else {
            throw VideoEditorExportError.exportSessionCreationFailed
        }
        session.outputURL = outURL
        session.outputFileType = .m4a
        try Task.checkCancellation()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { cont.resume() }
            }
        } onCancel: {
            session.cancelExport()
        }
        if Task.isCancelled || session.status == .cancelled {
            throw CancellationError()
        }
        guard session.status == .completed else {
            throw VideoEditorExportError.exportFailed(session.error?.localizedDescription ?? "音频提取失败")
        }
        succeeded = true
        return outURL
    }
}

// MARK: - 4. AVVideoCompositing 运镜 + 转场 + 调色滤镜 + 画布背景 + 圆角 + 阴影合成器

struct CompositorClipSegment: Sendable {
    let startTime: TimeInterval
    let endTime: TimeInterval
    let trackID: CMPersistentTrackID
    let preferredTransform: CGAffineTransform
}

final class ZoomVideoCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    var timeRange: CMTimeRange
    var enablePostProcessing: Bool = true
    var containsTweening: Bool = true
    var requiredSourceTrackIDs: [NSValue]?
    var passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    let zooms: [ZoomSegment]
    let transitions: [VideoTransitionSegment]
    let autoFocusPaths: [UUID: [AutoFocusCameraSample]]
    let trackID: CMPersistentTrackID
    let sourcePreferredTransform: CGAffineTransform
    let clipSegments: [CompositorClipSegment]
    let trackTransforms: [CMPersistentTrackID: CGAffineTransform]
    let renderSize: CGSize
    let paddedRenderSize: CGSize
    let transitionDuration: TimeInterval
    let backgroundStyle: VideoEditorBackgroundStyle
    let backgroundPadding: CGFloat
    let cornerRadius: CGFloat
    let shadowIntensity: CGFloat
    let alignment: VideoEditorImageAlignment
    let colorAdjustments: ColorAdjustments
    let filterSettings: FilterSettings

    var hasBackgroundOrStyling: Bool {
        backgroundStyle != .none || backgroundPadding > 0.5 || cornerRadius > 0.5 || shadowIntensity > 0.01
    }

    var hasPictureEdits: Bool {
        !colorAdjustments.isDefault || !filterSettings.isDefault
    }

    init(
        timeRange: CMTimeRange,
        zooms: [ZoomSegment],
        transitions: [VideoTransitionSegment] = [],
        autoFocusPaths: [UUID: [AutoFocusCameraSample]],
        trackID: CMPersistentTrackID,
        sourcePreferredTransform: CGAffineTransform,
        clipSegments: [CompositorClipSegment] = [],
        trackTransforms: [CMPersistentTrackID: CGAffineTransform] = [:],
        renderSize: CGSize,
        paddedRenderSize: CGSize,
        transitionDuration: TimeInterval,
        backgroundStyle: VideoEditorBackgroundStyle,
        backgroundPadding: CGFloat,
        cornerRadius: CGFloat,
        shadowIntensity: CGFloat,
        alignment: VideoEditorImageAlignment,
        colorAdjustments: ColorAdjustments = ColorAdjustments(),
        filterSettings: FilterSettings = FilterSettings()
    ) {
        self.timeRange = timeRange
        self.zooms = zooms
        self.transitions = transitions
        self.autoFocusPaths = autoFocusPaths
        self.trackID = trackID
        self.sourcePreferredTransform = sourcePreferredTransform
        self.clipSegments = clipSegments
        self.trackTransforms = trackTransforms.isEmpty ? [trackID: sourcePreferredTransform] : trackTransforms
        self.renderSize = renderSize
        self.paddedRenderSize = paddedRenderSize
        self.transitionDuration = transitionDuration
        self.backgroundStyle = backgroundStyle
        self.backgroundPadding = backgroundPadding
        self.cornerRadius = cornerRadius
        self.shadowIntensity = shadowIntensity
        self.alignment = alignment
        self.colorAdjustments = colorAdjustments
        self.filterSettings = filterSettings
        var uniqueIDs: [CMPersistentTrackID] = [trackID]
        for seg in clipSegments where !uniqueIDs.contains(seg.trackID) {
            uniqueIDs.append(seg.trackID)
        }
        for tid in trackTransforms.keys where !uniqueIDs.contains(tid) {
            uniqueIDs.append(tid)
        }
        self.requiredSourceTrackIDs = uniqueIDs.map { NSNumber(value: $0) }
        super.init()
    }
}

final class ZoomVideoCompositorClass: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .highQualityDownsample: true
    ])
    private let renderQueue = DispatchQueue(label: "com.nolin.LiteView.video-compositor", qos: .userInitiated)
    private let requestLock = NSLock()
    private var pendingRequests: [AVAsynchronousVideoCompositionRequest] = []
    private var renderContext: AVVideoCompositionRenderContext?

    private var cachedBgKey: String?
    private var cachedBgImage: CIImage?
    private var cachedMaskKey: String?
    private var cachedMaskImage: CIImage?
    private var cachedShadowKey: String?
    private var cachedShadowImage: CIImage?

    var sourcePixelBufferAttributes: [String: Any]? {
        [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: Any] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        renderQueue.async { [weak self] in
            self?.renderContext = newRenderContext
        }
    }

    func startRequest(_ asyncVideoCompositionRequest: AVAsynchronousVideoCompositionRequest) {
        requestLock.lock()
        pendingRequests.append(asyncVideoCompositionRequest)
        requestLock.unlock()
        renderQueue.async { [weak self] in
            self?.drainNextRequest()
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        requestLock.lock()
        let cancelled = pendingRequests
        pendingRequests.removeAll()
        requestLock.unlock()
        for req in cancelled {
            req.finishCancelledRequest()
        }
    }

    private func drainNextRequest() {
        requestLock.lock()
        let next: AVAsynchronousVideoCompositionRequest? = pendingRequests.isEmpty ? nil : pendingRequests.removeFirst()
        requestLock.unlock()
        guard let request = next else { return }
        processRequest(request)
    }

    private func resolveSourceFrame(
        for request: AVAsynchronousVideoCompositionRequest,
        instruction: ZoomVideoCompositionInstruction,
        atTime currentTime: TimeInterval
    ) -> (buffer: CVPixelBuffer, transform: CGAffineTransform)? {
        if !instruction.clipSegments.isEmpty {
            if let seg = instruction.clipSegments.first(where: { currentTime >= $0.startTime - 0.0005 && currentTime < $0.endTime + 0.0005 })
                ?? instruction.clipSegments.min(by: { abs(currentTime - ($0.startTime + $0.endTime) * 0.5) < abs(currentTime - ($1.startTime + $1.endTime) * 0.5) }) {
                if let buf = request.sourceFrame(byTrackID: seg.trackID) {
                    return (buf, seg.preferredTransform)
                }
            }
        }
        if let buf = request.sourceFrame(byTrackID: instruction.trackID) {
            return (buf, instruction.trackTransforms[instruction.trackID] ?? instruction.sourcePreferredTransform)
        }
        for tidValue in request.sourceTrackIDs {
            let tid = tidValue.int32Value
            if let buf = request.sourceFrame(byTrackID: tid) {
                return (buf, instruction.trackTransforms[tid] ?? instruction.sourcePreferredTransform)
            }
        }
        return nil
    }

    private func processRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? ZoomVideoCompositionInstruction else {
            request.finish(with: NSError(domain: "LiteViewVideoCompositor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid composition instruction"]))
            return
        }

        let currentTime = CMTimeGetSeconds(request.compositionTime)
        guard let resolved = resolveSourceFrame(for: request, instruction: instruction, atTime: currentTime) else {
            request.finish(with: NSError(domain: "LiteViewVideoCompositor", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing source video frame"]))
            return
        }
        let buffer = resolved.buffer
        let activeTransform = resolved.transform

        let cameraState = VideoEditorAutoFocusEngine.resolvedCameraState(
            at: currentTime,
            segments: instruction.zooms,
            autoFocusPaths: instruction.autoFocusPaths,
            transitionDuration: instruction.transitionDuration
        )

        let rawSize = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let hasOrientation = !activeTransform.isIdentity
        let needsResize = abs(rawSize.width - instruction.renderSize.width) > 0.5
            || abs(rawSize.height - instruction.renderSize.height) > 0.5
            || abs(instruction.paddedRenderSize.width - instruction.renderSize.width) > 0.5
            || abs(instruction.paddedRenderSize.height - instruction.renderSize.height) > 0.5
        let hasActiveTransition = instruction.transitions.contains { $0.envelope(at: currentTime) > 0.001 }

        if cameraState.zoomLevel <= 1.001,
           !instruction.hasBackgroundOrStyling,
           !instruction.hasPictureEdits,
           !hasActiveTransition,
           !hasOrientation,
           !needsResize,
           instruction.trackTransforms.count <= 1 {
            request.finish(withComposedVideoFrame: buffer)
            return
        }

        guard let outputBuffer = renderOutput(
            from: buffer,
            preferredTransform: activeTransform,
            atTime: currentTime,
            zoomLevel: cameraState.zoomLevel,
            center: cameraState.center,
            instruction: instruction
        ) else {
            request.finish(withComposedVideoFrame: buffer)
            return
        }

        request.finish(withComposedVideoFrame: outputBuffer)
    }

    private func renderOutput(
        from sourceBuffer: CVPixelBuffer,
        preferredTransform: CGAffineTransform,
        atTime currentTime: TimeInterval,
        zoomLevel: CGFloat,
        center: CGPoint,
        instruction: ZoomVideoCompositionInstruction
    ) -> CVPixelBuffer? {
        guard let renderContext, let outputBuffer = renderContext.newPixelBuffer() else {
            return nil
        }

        var image = CIImage(cvPixelBuffer: sourceBuffer)
        image = orientImage(image, preferredTransform: preferredTransform)
        let orientedExtent = image.extent

        // 1. 运镜缩放裁剪
        if zoomLevel > 1.001 {
            let cropRect = ZoomCalculator.calculateCropRect(
                center: center,
                zoomLevel: zoomLevel,
                frameSize: orientedExtent.size
            )
            let cropped = image.cropped(to: cropRect)
            let scaleX = orientedExtent.width / max(1, cropRect.width)
            let scaleY = orientedExtent.height / max(1, cropRect.height)
            image = cropped
                .transformed(by: CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y))
                .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        }

        // 1b. 画面调整与滤镜（复用 ImagePipelineRenderer 统一渲染链路）
        if !instruction.colorAdjustments.isDefault {
            image = ImagePipelineRenderer.shared.applyColorAdjustments(instruction.colorAdjustments, to: image)
        }
        if !instruction.filterSettings.isDefault {
            image = ImagePipelineRenderer.shared.applyFilterPreset(
                instruction.filterSettings.preset,
                intensity: instruction.filterSettings.intensity,
                to: image
            )
        }

        // 1c. 转场动画合成（淡入淡出 / 叠化模糊 / 滑动推入 / 推进变焦）
        image = applyTransitions(to: image, atTime: currentTime, extent: orientedExtent, transitions: instruction.transitions)

        // 2. 匹配导出画布内框
        let canvasSize = instruction.paddedRenderSize
        let innerRect = CGRect(
            x: instruction.backgroundPadding,
            y: instruction.backgroundPadding,
            width: instruction.renderSize.width,
            height: instruction.renderSize.height
        )
        let fitted = aspectFitRect(
            sourceSize: image.extent.size,
            in: innerRect,
            alignment: instruction.alignment
        )

        var positionedVideo = placeImage(image, into: fitted, canvasSize: canvasSize)

        // 3. 圆角裁剪
        if instruction.cornerRadius > 0.5 {
            positionedVideo = applyCornerMask(
                to: positionedVideo,
                roundedRect: fitted,
                cornerRadius: instruction.cornerRadius,
                canvasSize: canvasSize
            )
        }

        // 4. 背景与阴影合成
        let canvasExtent = CGRect(origin: .zero, size: canvasSize)
        var finalComposite: CIImage
        let background = backgroundCIImage(style: instruction.backgroundStyle, size: canvasSize)

        if instruction.shadowIntensity > 0.01 {
            let shadow = shadowCIImage(
                roundedRect: fitted,
                cornerRadius: instruction.cornerRadius,
                intensity: instruction.shadowIntensity,
                canvasSize: canvasSize
            )
            finalComposite = positionedVideo
                .composited(over: shadow)
                .composited(over: background)
                .cropped(to: canvasExtent)
        } else {
            finalComposite = positionedVideo
                .composited(over: background)
                .cropped(to: canvasExtent)
        }

        ciContext.render(finalComposite, to: outputBuffer, bounds: canvasExtent, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return outputBuffer
    }

    private func applyTransitions(
        to input: CIImage,
        atTime t: TimeInterval,
        extent: CGRect,
        transitions: [VideoTransitionSegment]
    ) -> CIImage {
        var img = input
        for tr in transitions where tr.isEnabled {
            let env = tr.envelope(at: t)
            guard env > 0.001 else { continue }
            let clearBg = CIImage(color: .clear).cropped(to: extent)
            switch tr.style {
            case .fade:
                let alpha = CGFloat(max(0.08, 1.0 - env * 0.85))
                if let matrix = CIFilter(name: "CIColorMatrix") {
                    matrix.setValue(img, forKey: kCIInputImageKey)
                    matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: alpha), forKey: "inputAVector")
                    if let faded = matrix.outputImage {
                        img = faded.composited(over: clearBg).cropped(to: extent)
                    }
                }
            case .dissolve:
                let radius = CGFloat(env * 0.012) * max(1, extent.width)
                let blurred = img.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: extent)
                let alpha = CGFloat(max(0.25, 1.0 - env * 0.65))
                if let matrix = CIFilter(name: "CIColorMatrix") {
                    matrix.setValue(blurred, forKey: kCIInputImageKey)
                    matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: alpha), forKey: "inputAVector")
                    if let faded = matrix.outputImage {
                        img = faded.composited(over: clearBg).cropped(to: extent)
                    }
                } else {
                    img = blurred
                }
            case .slideLeft, .slideRight:
                let u = min(max((t - tr.startTime) / max(0.01, tr.duration), 0), 1)
                let dir: CGFloat = tr.style == .slideLeft ? -1.0 : 1.0
                let offset = u < 0.5
                    ? dir * CGFloat(u * 2.0) * extent.width * 0.35
                    : -dir * CGFloat((1.0 - u) * 2.0) * extent.width * 0.35
                var shifted = img.transformed(by: CGAffineTransform(translationX: offset, y: 0))
                let alpha = CGFloat(max(0.35, 1.0 - env * 0.5))
                if let matrix = CIFilter(name: "CIColorMatrix") {
                    matrix.setValue(shifted, forKey: kCIInputImageKey)
                    matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: alpha), forKey: "inputAVector")
                    if let faded = matrix.outputImage {
                        shifted = faded
                    }
                }
                img = shifted.composited(over: clearBg).cropped(to: extent)
            case .zoomPulse:
                let scale = 1.0 + CGFloat(env) * 0.16
                let cx = extent.midX
                let cy = extent.midY
                let tx = CGAffineTransform(translationX: -cx, y: -cy)
                    .scaledBy(x: scale, y: scale)
                    .translatedBy(x: cx, y: cy)
                img = img.transformed(by: tx).cropped(to: extent)
            }
        }
        return img
    }

    private func orientImage(_ image: CIImage, preferredTransform: CGAffineTransform) -> CIImage {
        guard !preferredTransform.isIdentity else {
            return image.transformed(by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y))
        }
        let h = image.extent.height
        let flipToTopLeft = CGAffineTransform(translationX: 0, y: -h)
            .concatenating(CGAffineTransform(scaleX: 1, y: -1))
        let flipBack = CGAffineTransform(scaleX: 1, y: -1)
        let combined = flipToTopLeft.concatenating(preferredTransform).concatenating(flipBack)
        let transformed = image.transformed(by: combined)
        return transformed.transformed(
            by: CGAffineTransform(translationX: -transformed.extent.origin.x, y: -transformed.extent.origin.y)
        )
    }

    private func aspectFitRect(
        sourceSize: CGSize,
        in container: CGRect,
        alignment: VideoEditorImageAlignment
    ) -> CGRect {
        let baseFit = VideoEditorExportLayout.aspectFitRect(sourceSize: sourceSize, in: container.size)
        let remainW = max(0, container.width - baseFit.width)
        let remainH = max(0, container.height - baseFit.height)

        let offsetX: CGFloat
        switch alignment {
        case .topLeft, .left, .bottomLeft: offsetX = 0
        case .top, .center, .bottom: offsetX = remainW * 0.5
        case .topRight, .right, .bottomRight: offsetX = remainW
        }

        // CoreImage 原点左下：top 位于大 Y，bottom 位于 Y=0
        let offsetY: CGFloat
        switch alignment {
        case .bottomLeft, .bottom, .bottomRight: offsetY = 0
        case .left, .center, .right: offsetY = remainH * 0.5
        case .topLeft, .top, .topRight: offsetY = remainH
        }

        return CGRect(
            x: container.minX + offsetX,
            y: container.minY + offsetY,
            width: baseFit.width,
            height: baseFit.height
        )
    }

    private func placeImage(_ image: CIImage, into rect: CGRect, canvasSize: CGSize) -> CIImage {
        let normalized = image.transformed(
            by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y)
        )
        let sx = rect.width / max(1, normalized.extent.width)
        let sy = rect.height / max(1, normalized.extent.height)
        return normalized
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
            .cropped(to: CGRect(origin: .zero, size: canvasSize))
    }

    private func applyCornerMask(
        to image: CIImage,
        roundedRect: CGRect,
        cornerRadius: CGFloat,
        canvasSize: CGSize
    ) -> CIImage {
        let key = "\(Int(canvasSize.width))x\(Int(canvasSize.height))-\(roundedRect.debugDescription)-\(Int(cornerRadius * 10))"
        let maskImage: CIImage
        if cachedMaskKey == key, let cached = cachedMaskImage {
            maskImage = cached
        } else if let built = renderRoundedMask(roundedRect: roundedRect, cornerRadius: cornerRadius, canvasSize: canvasSize) {
            cachedMaskKey = key
            cachedMaskImage = built
            maskImage = built
        } else {
            return image
        }

        guard let filter = CIFilter(name: "CIBlendWithAlphaMask") else { return image }
        let clear = CIImage(color: .clear).cropped(to: CGRect(origin: .zero, size: canvasSize))
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(clear, forKey: kCIInputBackgroundImageKey)
        filter.setValue(maskImage, forKey: kCIInputMaskImageKey)
        return filter.outputImage ?? image
    }

    private func renderRoundedMask(roundedRect: CGRect, cornerRadius: CGFloat, canvasSize: CGSize) -> CIImage? {
        let w = max(2, Int(canvasSize.width))
        let h = max(2, Int(canvasSize.height))
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let maxR = min(roundedRect.width, roundedRect.height) * 0.5
        let clampedR = min(cornerRadius, maxR)
        ctx.setFillColor(CGColor.white)
        let path = CGPath(roundedRect: roundedRect, cornerWidth: clampedR, cornerHeight: clampedR, transform: nil)
        ctx.addPath(path)
        ctx.fillPath()
        return ctx.makeImage().map { CIImage(cgImage: $0) }
    }

    private func shadowCIImage(
        roundedRect: CGRect,
        cornerRadius: CGFloat,
        intensity: CGFloat,
        canvasSize: CGSize
    ) -> CIImage {
        let key = "\(Int(canvasSize.width))x\(Int(canvasSize.height))-\(roundedRect.debugDescription)-\(Int(cornerRadius * 10))-\(Int(intensity * 100))"
        if cachedShadowKey == key, let cached = cachedShadowImage {
            return cached
        }
        let w = max(2, Int(canvasSize.width))
        let h = max(2, Int(canvasSize.height))
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return CIImage(color: .clear).cropped(to: CGRect(origin: .zero, size: canvasSize))
        }

        let blur = intensity * 26.0
        let yOffset = -intensity * 10.0
        let shadowColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: min(0.75, intensity * 0.58))
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: yOffset), blur: blur, color: shadowColor)
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        let maxR = min(roundedRect.width, roundedRect.height) * 0.5
        let clampedR = min(cornerRadius, maxR)
        let path = CGPath(roundedRect: roundedRect, cornerWidth: clampedR, cornerHeight: clampedR, transform: nil)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()

        let result = ctx.makeImage().map { CIImage(cgImage: $0) }
            ?? CIImage(color: .clear).cropped(to: CGRect(origin: .zero, size: canvasSize))
        cachedShadowKey = key
        cachedShadowImage = result
        return result
    }

    private func backgroundCIImage(style: VideoEditorBackgroundStyle, size: CGSize) -> CIImage {
        let rect = CGRect(origin: .zero, size: size)
        let key = "\(style.displayName)-\(style.hashValue)-\(Int(size.width))x\(Int(size.height))"
        if cachedBgKey == key, let cached = cachedBgImage {
            return cached
        }

        let built: CIImage
        switch style {
        case .none:
            built = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1)).cropped(to: rect)
        case .solidColor(let codable):
            built = CIImage(color: CIColor(cgColor: codable.cgColor)).cropped(to: rect)
        case .gradient(let preset):
            built = renderGradientCIImage(preset: preset, size: size) ?? CIImage(color: .black).cropped(to: rect)
        case .image(let url):
            if let src = CIImage(contentsOf: url) {
                built = scaleFillCI(src, targetSize: size)
            } else {
                built = CIImage(color: .black).cropped(to: rect)
            }
        case .blurredImage(let url):
            if let src = CIImage(contentsOf: url) {
                let scaled = scaleFillCI(src, targetSize: size)
                built = scaled.clampedToExtent().applyingGaussianBlur(sigma: 24).cropped(to: rect)
            } else {
                built = CIImage(color: .black).cropped(to: rect)
            }
        }

        cachedBgKey = key
        cachedBgImage = built
        return built
    }

    private func renderGradientCIImage(preset: VideoEditorGradientPreset, size: CGSize) -> CIImage? {
        let w = max(2, Int(size.width))
        let h = max(2, Int(size.height))
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let cgColors = preset.colors.map(\.cgColor) as CFArray
        let count = preset.colors.count
        var locations = (0 ..< count).map { CGFloat($0) / CGFloat(max(1, count - 1)) }
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cgColors, locations: &locations) else {
            return nil
        }
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: size.height),
            end: CGPoint(x: size.width, y: 0),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        return ctx.makeImage().map { CIImage(cgImage: $0) }
    }

    private func scaleFillCI(_ image: CIImage, targetSize: CGSize) -> CIImage {
        let normalized = image.transformed(
            by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y)
        )
        let sx = targetSize.width / max(1, normalized.extent.width)
        let sy = targetSize.height / max(1, normalized.extent.height)
        let scale = max(sx, sy)
        let scaled = normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = (scaled.extent.width - targetSize.width) * 0.5
        let dy = (scaled.extent.height - targetSize.height) * 0.5
        return scaled
            .cropped(to: CGRect(x: dx, y: dy, width: targetSize.width, height: targetSize.height))
            .transformed(by: CGAffineTransform(translationX: -dx, y: -dy))
    }
}

final class ZoomCompositor {
    let zooms: [ZoomSegment]
    let transitions: [VideoTransitionSegment]
    let autoFocusPaths: [UUID: [AutoFocusCameraSample]]
    let renderSize: CGSize
    let frameDuration: CMTime
    let transitionDuration: TimeInterval
    let backgroundStyle: VideoEditorBackgroundStyle
    let backgroundPadding: CGFloat
    let cornerRadius: CGFloat
    let shadowIntensity: CGFloat
    let alignment: VideoEditorImageAlignment
    let colorAdjustments: ColorAdjustments
    let filterSettings: FilterSettings
    let paddedRenderSize: CGSize

    init(
        zooms: [ZoomSegment],
        transitions: [VideoTransitionSegment] = [],
        autoFocusPaths: [UUID: [AutoFocusCameraSample]],
        renderSize: CGSize,
        frameDuration: CMTime,
        transitionDuration: TimeInterval,
        backgroundStyle: VideoEditorBackgroundStyle,
        backgroundPadding: CGFloat,
        cornerRadius: CGFloat,
        shadowIntensity: CGFloat,
        alignment: VideoEditorImageAlignment,
        colorAdjustments: ColorAdjustments = ColorAdjustments(),
        filterSettings: FilterSettings = FilterSettings()
    ) {
        self.zooms = zooms.filter(\.isEnabled)
        self.transitions = transitions.filter(\.isEnabled)
        self.autoFocusPaths = autoFocusPaths
        self.renderSize = renderSize
        self.frameDuration = frameDuration
        self.transitionDuration = ZoomCalculator.clampTransitionDuration(transitionDuration)
        self.backgroundStyle = backgroundStyle
        self.backgroundPadding = backgroundPadding
        self.cornerRadius = cornerRadius
        self.shadowIntensity = shadowIntensity
        self.alignment = alignment
        self.colorAdjustments = colorAdjustments
        self.filterSettings = filterSettings
        self.paddedRenderSize = VideoEditorExportLayout.canvasSize(
            exportSize: renderSize,
            backgroundStyle: backgroundStyle,
            padding: backgroundPadding
        )
    }

    func createVideoComposition(
        for asset: AVAsset,
        timeRange: CMTimeRange,
        sourcePreferredTransform: CGAffineTransform,
        clipSegments: [CompositorClipSegment] = [],
        trackTransforms: [CMPersistentTrackID: CGAffineTransform] = [:]
    ) async throws -> AVMutableVideoComposition {
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoEditorExportError.missingVideoTrack
        }

        let composition = AVMutableVideoComposition()
        composition.renderSize = paddedRenderSize
        composition.frameDuration = frameDuration
        composition.customVideoCompositorClass = ZoomVideoCompositorClass.self

        if !clipSegments.isEmpty {
            let sorted = clipSegments.sorted { $0.startTime < $1.startTime }
            var instructions: [AVVideoCompositionInstructionProtocol] = []
            let totalStart = timeRange.start
            let totalEnd = CMTimeRangeGetEnd(timeRange)
            var cursor = totalStart
            for (idx, seg) in sorted.enumerated() {
                let isLast = (idx == sorted.count - 1)
                let segEnd: CMTime
                if isLast {
                    segEnd = totalEnd
                } else {
                    let rawEnd = CMTime(seconds: seg.endTime, preferredTimescale: totalStart.timescale > 0 ? totalStart.timescale : 600)
                    segEnd = min(totalEnd, max(cursor, rawEnd))
                }
                let segDuration = CMTimeSubtract(segEnd, cursor)
                guard CMTimeCompare(segDuration, .zero) > 0 else { continue }
                let segRange = CMTimeRange(start: cursor, duration: segDuration)
                let inst = ZoomVideoCompositionInstruction(
                    timeRange: segRange,
                    zooms: zooms,
                    transitions: transitions,
                    autoFocusPaths: autoFocusPaths,
                    trackID: seg.trackID,
                    sourcePreferredTransform: seg.preferredTransform,
                    clipSegments: [seg],
                    trackTransforms: [seg.trackID: seg.preferredTransform],
                    renderSize: renderSize,
                    paddedRenderSize: paddedRenderSize,
                    transitionDuration: transitionDuration,
                    backgroundStyle: backgroundStyle,
                    backgroundPadding: backgroundPadding,
                    cornerRadius: cornerRadius,
                    shadowIntensity: shadowIntensity,
                    alignment: alignment,
                    colorAdjustments: colorAdjustments,
                    filterSettings: filterSettings
                )
                instructions.append(inst)
                cursor = segEnd
            }
            if !instructions.isEmpty {
                composition.instructions = instructions
                return composition
            }
        }

        let instruction = ZoomVideoCompositionInstruction(
            timeRange: timeRange,
            zooms: zooms,
            transitions: transitions,
            autoFocusPaths: autoFocusPaths,
            trackID: videoTrack.trackID,
            sourcePreferredTransform: sourcePreferredTransform,
            clipSegments: clipSegments,
            trackTransforms: trackTransforms,
            renderSize: renderSize,
            paddedRenderSize: paddedRenderSize,
            transitionDuration: transitionDuration,
            backgroundStyle: backgroundStyle,
            backgroundPadding: backgroundPadding,
            cornerRadius: cornerRadius,
            shadowIntensity: shadowIntensity,
            alignment: alignment,
            colorAdjustments: colorAdjustments,
            filterSettings: filterSettings
        )
        composition.instructions = [instruction]
        return composition
    }
}

// MARK: - 5. 导出管线与错误定义

enum VideoEditorExportError: LocalizedError {
    case missingVideoTrack
    case exportSessionCreationFailed
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingVideoTrack: return "源视频缺少有效的视频轨道。"
        case .exportSessionCreationFailed: return "无法创建视频导出会话。"
        case .exportFailed(let reason): return "视频导出失败：\(reason)"
        }
    }
}

enum VideoEditorExporter {
    @MainActor
    static func export(
        snapshot: VideoEditorExportSnapshot,
        to outputURL: URL,
        progress: @escaping @Sendable (Float) -> Void
    ) async throws {
        if snapshot.isGIF {
            let targetSize = snapshot.exportSettings.exportSize(from: snapshot.naturalSize)
            try await GIFResizer.resize(
                sourceURL: snapshot.sourceURL,
                targetSize: targetSize,
                outputURL: outputURL
            ) { p in
                progress(Float(p))
            }
            return
        }

        let sourceAsset = AVURLAsset(url: snapshot.assetURL)
        guard let primaryVideoTrack = try await sourceAsset.loadTracks(withMediaType: .video).first else {
            throw VideoEditorExportError.missingVideoTrack
        }

        let sourceTransform = try await primaryVideoTrack.load(.preferredTransform)
        let primaryNaturalSize = try await primaryVideoTrack.load(.naturalSize)
        let nominalFPS = try await primaryVideoTrack.load(.nominalFrameRate)
        let fps = max(10, min(120, Int(nominalFPS > 0 ? nominalFPS.rounded() : 30)))
        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))

        // 预加载每个不重复素材源的视频轨信息（同时强持有 AVURLAsset 避免 ARC 提前释放导致 insertTimeRange 报 -12780）
        struct SourceVideoInfo {
            let asset: AVURLAsset
            let track: AVAssetTrack
            let transform: CGAffineTransform
            let naturalSize: CGSize
        }
        var sourceVideoMap: [TimelineClip.Source: SourceVideoInfo] = [
            .primary: SourceVideoInfo(
                asset: sourceAsset,
                track: primaryVideoTrack,
                transform: sourceTransform,
                naturalSize: primaryNaturalSize
            )
        ]
        var orderedSources: [TimelineClip.Source] = []
        for clip in snapshot.clips {
            if !orderedSources.contains(clip.source) {
                orderedSources.append(clip.source)
            }
            if sourceVideoMap[clip.source] == nil, let url = clip.url {
                let extAsset = AVURLAsset(url: url)
                if let extTrack = try await extAsset.loadTracks(withMediaType: .video).first {
                    let extTransform = try await extTrack.load(.preferredTransform)
                    let extSize = try await extTrack.load(.naturalSize)
                    sourceVideoMap[clip.source] = SourceVideoInfo(
                        asset: extAsset,
                        track: extTrack,
                        transform: extTransform,
                        naturalSize: extSize
                    )
                }
            }
        }

        let hasHeterogeneousClips = orderedSources.count > 1 || sourceVideoMap.values.contains { info in
            !transformsApproximatelyEqual(info.transform, sourceTransform)
                || abs(info.naturalSize.width - primaryNaturalSize.width) > 1.0
                || abs(info.naturalSize.height - primaryNaturalSize.height) > 1.0
        }

        let hasActiveZoom = snapshot.zoomSegments.contains { $0.isEnabled }
        let hasActiveTransitions = snapshot.transitions.contains { $0.isEnabled }
        let hasPictureEdits = !snapshot.colorAdjustments.isDefault || !snapshot.filterSettings.isDefault
        let hasBackgroundStyling = snapshot.backgroundStyle != .none
            || snapshot.backgroundPadding > 0.5
            || snapshot.backgroundCornerRadius > 0.5
            || snapshot.backgroundShadowIntensity > 0.01
        let hasCustomResize = snapshot.exportSettings.dimensionPreset != .original
        let hasAudioEdits = !snapshot.originalAudioSettings.isDefault || snapshot.backgroundMusic != nil
        let hasSequenceEdits = snapshot.hasSequenceEdits || snapshot.hasSpeedSegments
        let isSingleTrimmed = !hasSequenceEdits && (
            CMTimeGetSeconds(snapshot.trimStart) > 0.02
            || CMTimeGetSeconds(snapshot.trimEnd) < CMTimeGetSeconds(snapshot.duration) - 0.02
        )

        let needsVideoComposition = hasActiveZoom || hasActiveTransitions || hasPictureEdits || hasBackgroundStyling || hasCustomResize || hasHeterogeneousClips
        let needsComposition = needsVideoComposition || hasSequenceEdits || hasAudioEdits || snapshot.exportSettings.audioMode != .keep || isSingleTrimmed

        if !needsComposition {
            let stdSrc = snapshot.sourceURL.standardizedFileURL
            let stdOut = outputURL.standardizedFileURL
            if stdSrc.pathExtension.lowercased() == snapshot.exportSettings.format.fileExtension.lowercased() {
                if stdSrc == stdOut {
                    progress(1.0)
                    return
                }
                let outDir = stdOut.deletingLastPathComponent()
                let stageExt = stdOut.pathExtension.isEmpty ? snapshot.exportSettings.format.fileExtension : stdOut.pathExtension
                let stageURL = outDir.appendingPathComponent(".\(stdOut.deletingPathExtension().lastPathComponent)-copy-tmp-\(UUID().uuidString).\(stageExt)")
                do {
                    try FileManager.default.copyItem(at: stdSrc, to: stageURL)
                    if FileManager.default.fileExists(atPath: stdOut.path) {
                        _ = try FileManager.default.replaceItemAt(stdOut, withItemAt: stageURL, backupItemName: nil, options: [])
                    } else {
                        try FileManager.default.moveItem(at: stageURL, to: stdOut)
                    }
                    progress(1.0)
                    return
                } catch {
                    try? FileManager.default.removeItem(at: stageURL)
                    throw error
                }
            }
        }

        try Task.checkCancellation()

        // 1. 构建合成轨道（多源/混向片段分轨插入，彻底规避单轨格式/方向冲突 -11800 / -12780）
        let composition = AVMutableComposition()
        var compVideoTracks: [AVMutableCompositionTrack] = []
        var compositorTrackTransforms: [CMPersistentTrackID: CGAffineTransform] = [:]
        var rawClipTrackEntries: [(seqStart: Double, seqEnd: Double, trackID: CMPersistentTrackID, preferredTransform: CGAffineTransform)] = []

        if hasHeterogeneousClips {
            var trackBySource: [TimelineClip.Source: AVMutableCompositionTrack] = [:]
            for src in orderedSources {
                guard let vTrack = composition.addMutableTrack(
                    withMediaType: .video,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                ) else {
                    throw VideoEditorExportError.exportSessionCreationFailed
                }
                vTrack.preferredTransform = .identity
                trackBySource[src] = vTrack
                compVideoTracks.append(vTrack)
                compositorTrackTransforms[vTrack.trackID] = sourceVideoMap[src]?.transform ?? sourceTransform
            }

            var cursor = CMTime.zero
            for clip in snapshot.clips {
                try Task.checkCancellation()
                let clipDuration = CMTime(seconds: clip.duration, preferredTimescale: 600)
                let range = CMTimeRange(
                    start: CMTime(seconds: clip.sourceStart, preferredTimescale: 600),
                    duration: clipDuration
                )
                let seqStart = CMTimeGetSeconds(cursor)
                let seqEnd = seqStart + clip.duration
                for src in orderedSources {
                    guard let dstTrack = trackBySource[src] else { continue }
                    if src == clip.source, let info = sourceVideoMap[src] {
                        try dstTrack.insertTimeRange(range, of: info.track, at: cursor)
                        rawClipTrackEntries.append((seqStart, seqEnd, dstTrack.trackID, info.transform))
                    } else if CMTimeCompare(clipDuration, .zero) > 0 {
                        dstTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: clipDuration))
                    }
                }
                cursor = CMTimeAdd(cursor, clipDuration)
            }
        } else {
            guard let compVideoTrack = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else {
                throw VideoEditorExportError.exportSessionCreationFailed
            }
            var cursor = CMTime.zero
            for clip in snapshot.clips {
                try Task.checkCancellation()
                let clipDuration = CMTime(seconds: clip.duration, preferredTimescale: 600)
                let range = CMTimeRange(
                    start: CMTime(seconds: clip.sourceStart, preferredTimescale: 600),
                    duration: clipDuration
                )
                if let info = sourceVideoMap[clip.source] {
                    try compVideoTrack.insertTimeRange(range, of: info.track, at: cursor)
                } else if CMTimeCompare(clipDuration, .zero) > 0 {
                    compVideoTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: clipDuration))
                }
                cursor = CMTimeAdd(cursor, clipDuration)
            }
            compVideoTrack.preferredTransform = sourceTransform
            compVideoTracks.append(compVideoTrack)
            compositorTrackTransforms[compVideoTrack.trackID] = sourceTransform
        }

        let sequenceMap = snapshot.sequenceMap
        let speedMap: TimelineSequenceMap? = snapshot.hasSpeedSegments ? sequenceMap : nil
        if let speedMap {
            for vTrack in compVideoTracks {
                for span in speedMap.spans.reversed() where abs(span.rate - 1.0) > 0.001 {
                    vTrack.scaleTimeRange(
                        CMTimeRange(
                            start: CMTime(seconds: span.seqStart, preferredTimescale: 600),
                            duration: CMTime(seconds: span.seqDuration, preferredTimescale: 600)
                        ),
                        toDuration: CMTime(seconds: span.scaledDuration, preferredTimescale: 600)
                    )
                }
            }
        }

        // 2. 音频轨插入与变速变调保护（含原声音量/变调变声 + 外置背景音乐混音）
        var tempAudioFilesToCleanup: [URL] = []
        defer {
            for tmp in tempAudioFilesToCleanup {
                try? FileManager.default.removeItem(at: tmp)
            }
        }

        var audioMixParams: [AVMutableAudioMixInputParameters] = []
        let includeOriginalAudio = snapshot.exportSettings.shouldIncludeAudio && !snapshot.originalAudioSettings.isMuted
        if includeOriginalAudio {
            let sourceAudioTracks = try await sourceAsset.loadTracks(withMediaType: .audio)
            let laneCount = max(sourceAudioTracks.count, snapshot.clips.contains(where: { !$0.isPrimary }) ? 1 : 0)
            var compAudioTracks: [AVMutableCompositionTrack] = []

            for lane in 0 ..< laneCount {
                try Task.checkCancellation()
                guard let compAudio = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                ) else { continue }

                var audioCursor = CMTime.zero
                var insertedAny = false
                for clip in snapshot.clips {
                    let clipDuration = CMTime(seconds: clip.duration, preferredTimescale: 600)
                    let range = CMTimeRange(
                        start: CMTime(seconds: clip.sourceStart, preferredTimescale: 600),
                        duration: clipDuration
                    )
                    if clip.isPrimary, lane < sourceAudioTracks.count {
                        try compAudio.insertTimeRange(range, of: sourceAudioTracks[lane], at: audioCursor)
                        insertedAny = true
                    } else if lane == 0, let url = clip.url,
                              let extAsset = sourceVideoMap[clip.source]?.asset ?? Optional(AVURLAsset(url: url)),
                              let extAudio = try await extAsset.loadTracks(withMediaType: .audio).first {
                        try compAudio.insertTimeRange(range, of: extAudio, at: audioCursor)
                        insertedAny = true
                    } else {
                        compAudio.insertEmptyTimeRange(CMTimeRange(start: audioCursor, duration: clipDuration))
                    }
                    audioCursor = CMTimeAdd(audioCursor, clipDuration)
                }

                if insertedAny {
                    if let speedMap {
                        for span in speedMap.spans.reversed() where abs(span.rate - 1.0) > 0.001 {
                            compAudio.scaleTimeRange(
                                CMTimeRange(
                                    start: CMTime(seconds: span.seqStart, preferredTimescale: 600),
                                    duration: CMTime(seconds: span.seqDuration, preferredTimescale: 600)
                                ),
                                toDuration: CMTime(seconds: span.scaledDuration, preferredTimescale: 600)
                            )
                        }
                    }
                    compAudioTracks.append(compAudio)
                } else {
                    composition.removeTrack(compAudio)
                }
            }

            var appliedCustomMixInFX = false
            if !compAudioTracks.isEmpty && snapshot.originalAudioSettings.hasPitchOrEffect {
                // 先在独立合成中导出原音并做离线变调/变声；仅在成功获取有效音轨后才替换原音轨，绝不静默丢弃原声
                let audioOnlyComp = AVMutableComposition()
                var audioOnlyTracks: [AVMutableCompositionTrack] = []
                for tr in compAudioTracks {
                    let dur = min(composition.duration, tr.timeRange.duration)
                    guard CMTimeCompare(dur, .zero) > 0,
                          let copyTr = audioOnlyComp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                        continue
                    }
                    try? copyTr.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: tr, at: .zero)
                    audioOnlyTracks.append(copyTr)
                }

                let rawJoinedURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("liteview-joined-orig-\(UUID().uuidString).m4a")
                tempAudioFilesToCleanup.append(rawJoinedURL)

                var fxFailureReason: String? = nil
                do {
                    guard !audioOnlyTracks.isEmpty,
                          let audioExp = AVAssetExportSession(asset: audioOnlyComp, presetName: AVAssetExportPresetAppleM4A) else {
                        throw VideoEditorExportError.exportSessionCreationFailed
                    }
                    audioExp.outputURL = rawJoinedURL
                    audioExp.outputFileType = .m4a
                    if snapshot.exportSettings.audioMode == .custom {
                        let preRoles = snapshot.audioTrackRoles.count == audioOnlyTracks.count
                            ? snapshot.audioTrackRoles
                            : VideoEditorAudioTrackRole.roles(forAudioTrackCount: audioOnlyTracks.count)
                        if let preMix = VideoEditorAudioMixFactory.makeAudioMix(
                            for: audioOnlyTracks,
                            settings: snapshot.exportSettings,
                            roles: preRoles
                        ) {
                            audioExp.audioMix = preMix
                        }
                    }
                    try await runExportSession(audioExp)
                    guard audioExp.status == .completed else {
                        throw VideoEditorExportError.exportFailed(audioExp.error?.localizedDescription ?? "原声合并导出失败")
                    }

                    let fxURL = try await VideoAudioEffectProcessor.renderProcessedAudio(
                        from: rawJoinedURL,
                        settings: snapshot.originalAudioSettings
                    )
                    tempAudioFilesToCleanup.append(fxURL)

                    let fxAsset = AVURLAsset(url: fxURL)
                    let fxDuration = try await fxAsset.load(.duration)
                    guard let fxTrack = try await fxAsset.loadTracks(withMediaType: .audio).first,
                          CMTimeGetSeconds(fxDuration) > 0.01,
                          let compFX = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                        throw VideoEditorExportError.exportFailed("变声渲染结果缺少有效音轨")
                    }
                    let insertDur = min(composition.duration, fxDuration)
                    try compFX.insertTimeRange(CMTimeRange(start: .zero, duration: insertDur), of: fxTrack, at: .zero)

                    // 确认新音轨插入成功后再移除原始音轨
                    for oldTrack in compAudioTracks {
                        composition.removeTrack(oldTrack)
                    }
                    compAudioTracks = [compFX]
                    appliedCustomMixInFX = (snapshot.exportSettings.audioMode == .custom)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    fxFailureReason = error.localizedDescription
                }

                if let reason = fxFailureReason {
                    // 仅当音调为 0 时保留原声作为回退；若用户明确调整了变调/变声，抛出清晰错误提示
                    if abs(snapshot.originalAudioSettings.pitchSemitones) > 0.05 {
                        throw VideoEditorExportError.exportFailed("原声变调/音效处理失败：\(reason)")
                    }
                }
            }

            if !compAudioTracks.isEmpty {
                let resolvedRoles = snapshot.audioTrackRoles.count == compAudioTracks.count
                    ? snapshot.audioTrackRoles
                    : VideoEditorAudioTrackRole.roles(forAudioTrackCount: compAudioTracks.count)
                for (track, role) in zip(compAudioTracks, resolvedRoles) {
                    let param = AVMutableAudioMixInputParameters(track: track)
                    let baseVol: Float = (!appliedCustomMixInFX && snapshot.exportSettings.audioMode == .custom)
                        ? snapshot.exportSettings.effectiveVolume(for: role)
                        : 1.0
                    let combinedVol = min(2.0, baseVol * Float(snapshot.originalAudioSettings.volume))
                    param.setVolume(combinedVol, at: .zero)
                    if speedMap != nil && !snapshot.originalAudioSettings.hasPitchOrEffect {
                        param.audioTimePitchAlgorithm = .spectral
                    }
                    audioMixParams.append(param)
                }
            }
        }

        if snapshot.exportSettings.shouldIncludeAudio,
           let bgm = snapshot.backgroundMusic,
           !bgm.settings.isMuted,
           bgm.settings.volume > 0.005 {
            try Task.checkCancellation()
            var bgmSourceURL = bgm.url
            if bgm.settings.hasPitchOrEffect {
                do {
                    let fxBGM = try await VideoAudioEffectProcessor.renderProcessedAudio(from: bgm.url, settings: bgm.settings)
                    bgmSourceURL = fxBGM
                    tempAudioFilesToCleanup.append(fxBGM)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if abs(bgm.settings.pitchSemitones) > 0.05 {
                        throw VideoEditorExportError.exportFailed("背景音乐变调/音效处理失败：\(error.localizedDescription)")
                    }
                }
            }
            let bgmAsset = AVURLAsset(url: bgmSourceURL)
            if let bgmTrack = try await bgmAsset.loadTracks(withMediaType: .audio).first,
               let compBGM = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let bgmDur = CMTimeGetSeconds(try await bgmAsset.load(.duration))
                let outDur = CMTimeGetSeconds(composition.duration)
                if bgmDur > 0.05 && outDur > 0.05 {
                    var cursorSec: TimeInterval = 0
                    while cursorSec < outDur - 0.01 {
                        let chunk = min(bgmDur, outDur - cursorSec)
                        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: chunk, preferredTimescale: 600))
                        try compBGM.insertTimeRange(range, of: bgmTrack, at: CMTime(seconds: cursorSec, preferredTimescale: 600))
                        cursorSec += chunk
                        if !bgm.loop { break }
                    }
                    let param = AVMutableAudioMixInputParameters(track: compBGM)
                    param.setVolume(Float(min(2.0, bgm.settings.volume)), at: .zero)
                    audioMixParams.append(param)
                } else {
                    composition.removeTrack(compBGM)
                }
            }
        }

        var audioMix: AVMutableAudioMix? = nil
        if !audioMixParams.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = audioMixParams
            audioMix = mix
        }

        // 3. 若需要自定义像素合成，构建 ZoomCompositor（映射运镜/转场/调色/滤镜/分轨方向至输出轴）
        var videoComposition: AVMutableVideoComposition? = nil
        if needsVideoComposition {
            let outputSeconds = max(0.05, CMTimeGetSeconds(composition.duration))
            let adjustedZooms: [ZoomSegment] = snapshot.zoomSegments.compactMap { seg in
                let pieces = snapshot.projectToPlaybackSequence(timelineRange: seg.startTime ... seg.endTime)
                guard let firstPiece = pieces.first, let lastPiece = pieces.last else { return nil }
                var copy = seg
                copy.startTime = sequenceMap.toOutput(firstPiece.lowerBound)
                copy.duration = max(0.05, sequenceMap.toOutput(lastPiece.upperBound) - copy.startTime)
                return copy
            }.filter { $0.startTime < outputSeconds && $0.endTime > 0 }

            let adjustedTransitions: [VideoTransitionSegment] = snapshot.transitions.compactMap { tr in
                let pieces = snapshot.projectToPlaybackSequence(timelineRange: tr.startTime ... tr.endTime)
                guard let firstPiece = pieces.first, let lastPiece = pieces.last else { return nil }
                var copy = tr
                copy.startTime = sequenceMap.toOutput(firstPiece.lowerBound)
                copy.duration = max(0.1, sequenceMap.toOutput(lastPiece.upperBound) - copy.startTime)
                return copy
            }.filter { $0.startTime < outputSeconds && $0.endTime > 0 }

            let adjustedPaths: [UUID: [AutoFocusCameraSample]] = Dictionary(
                uniqueKeysWithValues: adjustedZooms.filter(\.isAutoMode).compactMap { seg in
                    guard let srcPath = snapshot.autoFocusPaths[seg.id] else { return nil }
                    var seqPath = VideoEditorAutoFocusEngine.timelinePath(from: srcPath, placements: snapshot.playbackPlacements)
                    if let speedMap {
                        seqPath = VideoEditorAutoFocusEngine.scaledPath(seqPath, map: speedMap)
                    }
                    return (seg.id, seqPath.filter { $0.time >= seg.startTime && $0.time <= seg.endTime })
                }
            )

            let compositorClipSegments: [CompositorClipSegment] = rawClipTrackEntries.map { entry in
                CompositorClipSegment(
                    startTime: sequenceMap.toOutput(entry.seqStart),
                    endTime: sequenceMap.toOutput(entry.seqEnd),
                    trackID: entry.trackID,
                    preferredTransform: entry.preferredTransform
                )
            }

            let baseRenderSize = snapshot.exportSettings.exportSize(from: snapshot.naturalSize)
            let compositor = ZoomCompositor(
                zooms: adjustedZooms,
                transitions: adjustedTransitions,
                autoFocusPaths: adjustedPaths,
                renderSize: baseRenderSize,
                frameDuration: frameDuration,
                transitionDuration: snapshot.zoomTransitionDuration,
                backgroundStyle: snapshot.backgroundStyle,
                backgroundPadding: snapshot.backgroundPadding,
                cornerRadius: snapshot.backgroundCornerRadius,
                shadowIntensity: snapshot.backgroundShadowIntensity,
                alignment: snapshot.backgroundAlignment,
                colorAdjustments: snapshot.colorAdjustments,
                filterSettings: snapshot.filterSettings
            )
            videoComposition = try await compositor.createVideoComposition(
                for: composition,
                timeRange: CMTimeRange(start: .zero, duration: composition.duration),
                sourcePreferredTransform: sourceTransform,
                clipSegments: compositorClipSegments,
                trackTransforms: compositorTrackTransforms
            )
        }

        // 4. 启动 AVAssetExportSession（尊重画质预设，并支持真实任务取消与原子落盘）
        let desiredType = snapshot.exportSettings.format.avFileType
        let session = try makeCompatibleExportSession(
            for: composition,
            quality: snapshot.exportSettings.quality,
            needsVideoComposition: needsVideoComposition,
            desiredFileType: desiredType
        )

        let resolvedType: AVFileType? = session.supportedFileTypes.contains(desiredType) ? desiredType : session.supportedFileTypes.first
        let outDir = outputURL.deletingLastPathComponent()
        let stageExt = outputURL.pathExtension.isEmpty ? snapshot.exportSettings.format.fileExtension : outputURL.pathExtension
        let stageURL = outDir.appendingPathComponent(".\(outputURL.deletingPathExtension().lastPathComponent)-stage-\(UUID().uuidString).\(stageExt)")

        session.outputURL = stageURL
        if let resolvedType {
            session.outputFileType = resolvedType
        }
        session.shouldOptimizeForNetworkUse = (session.outputFileType == .mp4)
        session.videoComposition = videoComposition
        session.audioMix = audioMix

        let monitorTask = Task.detached {
            while !Task.isCancelled {
                progress(session.progress)
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
        }

        do {
            try await runExportSession(session)
            monitorTask.cancel()

            guard session.status == .completed else {
                let errMsg = session.error?.localizedDescription ?? "状态码 \(session.status.rawValue)"
                throw VideoEditorExportError.exportFailed(errMsg)
            }
            if FileManager.default.fileExists(atPath: outputURL.path) {
                _ = try FileManager.default.replaceItemAt(outputURL, withItemAt: stageURL, backupItemName: nil, options: [])
            } else {
                try FileManager.default.moveItem(at: stageURL, to: outputURL)
            }
            progress(1.0)
        } catch {
            monitorTask.cancel()
            try? FileManager.default.removeItem(at: stageURL)
            throw error
        }
    }

    private static func transformsApproximatelyEqual(_ lhs: CGAffineTransform, _ rhs: CGAffineTransform) -> Bool {
        abs(lhs.a - rhs.a) < 1e-3
            && abs(lhs.b - rhs.b) < 1e-3
            && abs(lhs.c - rhs.c) < 1e-3
            && abs(lhs.d - rhs.d) < 1e-3
    }

    private static func runExportSession(_ session: AVAssetExportSession) async throws {
        try Task.checkCancellation()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously {
                    continuation.resume()
                }
            }
        } onCancel: {
            session.cancelExport()
        }
        if Task.isCancelled || session.status == .cancelled {
            throw CancellationError()
        }
    }

    private static func makeCompatibleExportSession(
        for composition: AVAsset,
        quality: ExportQuality,
        needsVideoComposition: Bool,
        desiredFileType: AVFileType
    ) throws -> AVAssetExportSession {
        let candidates: [String]
        if needsVideoComposition {
            switch quality {
            case .high:
                candidates = [AVAssetExportPresetHighestQuality]
            case .balanced:
                candidates = [
                    AVAssetExportPresetHEVCHighestQuality,
                    AVAssetExportPreset1920x1080,
                    AVAssetExportPresetHighestQuality
                ]
            case .compact:
                candidates = [
                    AVAssetExportPresetMediumQuality,
                    AVAssetExportPreset1280x720,
                    AVAssetExportPresetHighestQuality
                ]
            }
        } else {
            candidates = [quality.exportPreset, AVAssetExportPresetHighestQuality]
        }

        let compatible = Set(AVAssetExportSession.exportPresets(compatibleWith: composition))
        for preset in candidates where compatible.isEmpty || compatible.contains(preset) {
            if let s = AVAssetExportSession(asset: composition, presetName: preset),
               s.supportedFileTypes.contains(desiredFileType) || preset == candidates.last {
                return s
            }
        }
        if let fallback = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) {
            return fallback
        }
        throw VideoEditorExportError.exportSessionCreationFailed
    }

    static func replaceOriginal(
        snapshot: VideoEditorExportSnapshot,
        progress: @escaping @Sendable (Float) -> Void
    ) async throws -> URL {
        let ext = snapshot.isGIF ? "gif" : snapshot.exportSettings.format.fileExtension
        let dir = snapshot.sourceURL.deletingLastPathComponent()
        let base = snapshot.sourceURL.deletingPathExtension().lastPathComponent
        let tempURL = dir.appendingPathComponent(".\(base)-export-tmp-\(UUID().uuidString).\(ext)")

        do {
            try await export(snapshot: snapshot, to: tempURL, progress: progress)
            if snapshot.sourceURL.pathExtension.lowercased() == ext.lowercased() {
                _ = try FileManager.default.replaceItemAt(
                    snapshot.sourceURL,
                    withItemAt: tempURL,
                    backupItemName: nil,
                    options: []
                )
                return snapshot.sourceURL
            } else {
                let targetURL = uniqueAvailableURL(in: dir, baseName: base, extension: ext)
                try FileManager.default.moveItem(at: tempURL, to: targetURL)
                try? FileManager.default.trashItem(at: snapshot.sourceURL, resultingItemURL: nil)
                return targetURL
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }

    static func saveAsCopy(
        snapshot: VideoEditorExportSnapshot,
        progress: @escaping @Sendable (Float) -> Void
    ) async throws -> URL {
        let dir = snapshot.sourceURL.deletingLastPathComponent()
        let base = snapshot.sourceURL.deletingPathExtension().lastPathComponent
        let ext = snapshot.isGIF ? "gif" : snapshot.exportSettings.format.fileExtension
        let copyURL = uniqueAvailableURL(in: dir, baseName: "\(base)-编辑", extension: ext)
        try await export(snapshot: snapshot, to: copyURL, progress: progress)
        return copyURL
    }

    static func uniqueAvailableURL(in directory: URL, baseName: String, extension ext: String) -> URL {
        let cleanBase = baseName.isEmpty ? "PlaneVideo" : baseName
        var candidate = directory.appendingPathComponent("\(cleanBase).\(ext)")
        var index = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(cleanBase)_\(index).\(ext)")
            index += 1
        }
        return candidate
    }
}

// MARK: - 6. GIF 元数据读取与缩放导出

struct GIFMetadata {
    let width: Int
    let height: Int
    let frameCount: Int
    let duration: Double

    var size: CGSize { CGSize(width: width, height: height) }
}

enum GIFResizer {
    enum GIFError: LocalizedError {
        case cannotReadSource
        case noFrames
        case cannotCreateDestination
        case finalizationFailed

        var errorDescription: String? {
            switch self {
            case .cannotReadSource: return "无法读取 GIF 源文件。"
            case .noFrames: return "GIF 文件不含有效动画帧。"
            case .cannotCreateDestination: return "无法创建目标 GIF 文件。"
            case .finalizationFailed: return "写入 GIF 文件失败。"
            }
        }
    }

    static func metadata(for url: URL) -> GIFMetadata? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0, let first = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }

        var totalDuration = 0.0
        for i in 0 ..< frameCount {
            let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [String: Any]
            let gifProps = props?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let delay = gifProps?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double
                ?? gifProps?[kCGImagePropertyGIFDelayTime as String] as? Double
                ?? 0.1
            totalDuration += delay
        }
        return GIFMetadata(width: first.width, height: first.height, frameCount: frameCount, duration: totalDuration)
    }

    static func resize(
        sourceURL: URL,
        targetSize: CGSize,
        outputURL: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let workTask = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
                throw GIFError.cannotReadSource
            }
            let frameCount = CGImageSourceGetCount(source)
            guard frameCount > 0 else { throw GIFError.noFrames }

            let srcProps = CGImageSourceCopyProperties(source, nil) as? [String: Any]
            let gifProps = srcProps?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let loopCount = gifProps?[kCGImagePropertyGIFLoopCount as String] as? Int ?? 0

            let outDir = outputURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            let baseName = outputURL.deletingPathExtension().lastPathComponent
            let tempURL = outDir.appendingPathComponent(".\(baseName)-gif-tmp-\(UUID().uuidString).gif")
            var movedToOutput = false
            defer {
                if !movedToOutput {
                    try? FileManager.default.removeItem(at: tempURL)
                }
            }

            guard let destination = CGImageDestinationCreateWithURL(
                tempURL as CFURL,
                UTType.gif.identifier as CFString,
                frameCount,
                nil
            ) else {
                throw GIFError.cannotCreateDestination
            }

            CGImageDestinationSetProperties(destination, [
                kCGImagePropertyGIFDictionary as String: [
                    kCGImagePropertyGIFLoopCount as String: loopCount
                ]
            ] as CFDictionary)

            let targetW = max(2, Int(targetSize.width.rounded()))
            let targetH = max(2, Int(targetSize.height.rounded()))
            let fullRect = CGRect(x: 0, y: 0, width: targetW, height: targetH)
            let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            var addedFrames = 0

            for i in 0 ..< frameCount {
                try Task.checkCancellation()
                autoreleasepool {
                    guard let srcFrame = CGImageSourceCreateImageAtIndex(source, i, nil) else { return }
                    let fProps = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [String: Any]
                    let fGifProps = fProps?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
                    let delay = fGifProps?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double
                        ?? fGifProps?[kCGImagePropertyGIFDelayTime as String] as? Double
                        ?? 0.1

                    guard let ctx = CGContext(
                        data: nil,
                        width: targetW,
                        height: targetH,
                        bitsPerComponent: 8,
                        bytesPerRow: 0,
                        space: srgbSpace,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ) else { return }

                    ctx.interpolationQuality = .high
                    let alphaInfo = srcFrame.alphaInfo
                    let hasAlpha = alphaInfo != .none
                        && alphaInfo != .noneSkipFirst
                        && alphaInfo != .noneSkipLast
                    if hasAlpha {
                        ctx.clear(fullRect)
                    } else {
                        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
                        ctx.fill(fullRect)
                    }

                    let fitRect = VideoEditorExportLayout.aspectFitRect(
                        sourceSize: CGSize(width: srcFrame.width, height: srcFrame.height),
                        in: CGSize(width: targetW, height: targetH)
                    )
                    ctx.draw(srcFrame, in: fitRect)
                    if let resized = ctx.makeImage() {
                        CGImageDestinationAddImage(destination, resized, [
                            kCGImagePropertyGIFDictionary as String: [
                                kCGImagePropertyGIFDelayTime as String: delay,
                                kCGImagePropertyGIFUnclampedDelayTime as String: delay
                            ]
                        ] as CFDictionary)
                        addedFrames += 1
                    }
                }
                onProgress(Double(i + 1) / Double(frameCount) * 0.95)
            }

            try Task.checkCancellation()
            guard addedFrames > 0 else {
                throw GIFError.noFrames
            }
            guard CGImageDestinationFinalize(destination) else {
                throw GIFError.finalizationFailed
            }
            try Task.checkCancellation()

            if FileManager.default.fileExists(atPath: outputURL.path) {
                _ = try FileManager.default.replaceItemAt(outputURL, withItemAt: tempURL, backupItemName: nil, options: [])
            } else {
                try FileManager.default.moveItem(at: tempURL, to: outputURL)
            }
            movedToOutput = true
            onProgress(1.0)
        }
        try await withTaskCancellationHandler {
            try await workTask.value
        } onCancel: {
            workTask.cancel()
        }
    }
}

// MARK: - 7. 插入片段帧缩略图缓存

@MainActor
final class VideoEditorClipThumbnailCache: ObservableObject {
    @Published private(set) var strips: [URL: [NSImage]] = [:]
    private var inFlight: Set<URL> = []

    func strip(for url: URL) -> [NSImage] {
        strips[url] ?? []
    }

    func ensureLoaded(for url: URL) {
        guard strips[url] == nil, !inFlight.contains(url) else { return }
        inFlight.insert(url)

        Task { [weak self] in
            let images = await Self.generate(url: url, count: 12)
            guard let self else { return }
            strips[url] = images
            inFlight.remove(url)
        }
    }

    private nonisolated static func generate(url: URL, count: Int) async -> [NSImage] {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return [] }
        let seconds = CMTimeGetSeconds(duration)
        guard seconds > 0 else { return [] }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                autoreleasepool {
                    let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                    gen.appliesPreferredTrackTransform = true
                    gen.maximumSize = CGSize(width: 120, height: 68)
                    gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
                    gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
                    var result: [NSImage] = []
                    for idx in 0 ..< max(1, count) {
                        let progress = (Double(idx) + 0.5) / Double(max(1, count))
                        let time = CMTime(seconds: seconds * progress, preferredTimescale: 600)
                        if let cg = try? gen.copyCGImage(at: time, actualTime: nil) {
                            result.append(NSImage(cgImage: cg, size: NSSize(width: 120, height: 68)))
                        }
                    }
                    continuation.resume(returning: result)
                }
            }
        }
    }
}
