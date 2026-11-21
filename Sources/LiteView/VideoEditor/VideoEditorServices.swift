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
        segments.filter { $0.isEnabled && $0.contains(time: time) }.last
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
        guard let session = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetAppleM4A) else {
            throw VideoEditorExportError.exportSessionCreationFailed
        }
        session.outputURL = outURL
        session.outputFileType = .m4a
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { cont.resume() }
        }
        guard session.status == .completed else {
            throw VideoEditorExportError.exportFailed(session.error?.localizedDescription ?? "音频提取失败")
        }
        return outURL
    }
}

// MARK: - 4. AVVideoCompositing 运镜 + 转场 + 调色滤镜 + 画布背景 + 圆角 + 阴影合成器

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
        self.requiredSourceTrackIDs = [NSNumber(value: trackID)]
        super.init()
    }
}

final class ZoomVideoCompositorClass: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .highQualityDownsample: true
    ])
    private let renderQueue = DispatchQueue(label: "com.nolin.LiteView.video-compositor", qos: .userInitiated)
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
        renderQueue.async { [weak self] in
            self?.processRequest(asyncVideoCompositionRequest)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
    }

    private func processRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? ZoomVideoCompositionInstruction else {
            request.finish(with: NSError(domain: "LiteViewVideoCompositor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid composition instruction"]))
            return
        }

        let sourceBuffer = request.sourceFrame(byTrackID: instruction.trackID)
            ?? request.sourceTrackIDs.first.flatMap { request.sourceFrame(byTrackID: $0.int32Value) }

        guard let buffer = sourceBuffer else {
            request.finish(with: NSError(domain: "LiteViewVideoCompositor", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing source video frame"]))
            return
        }

        let currentTime = CMTimeGetSeconds(request.compositionTime)
        let cameraState = VideoEditorAutoFocusEngine.resolvedCameraState(
            at: currentTime,
            segments: instruction.zooms,
            autoFocusPaths: instruction.autoFocusPaths,
            transitionDuration: instruction.transitionDuration
        )

        let rawSize = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let hasOrientation = !instruction.sourcePreferredTransform.isIdentity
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
           !needsResize {
            request.finish(withComposedVideoFrame: buffer)
            return
        }

        guard let outputBuffer = renderOutput(
            from: buffer,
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
        atTime currentTime: TimeInterval,
        zoomLevel: CGFloat,
        center: CGPoint,
        instruction: ZoomVideoCompositionInstruction
    ) -> CVPixelBuffer? {
        guard let renderContext, let outputBuffer = renderContext.newPixelBuffer() else {
            return nil
        }

        var image = CIImage(cvPixelBuffer: sourceBuffer)
        image = orientImage(image, preferredTransform: instruction.sourcePreferredTransform)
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
            let blackBg = CIImage(color: .black).cropped(to: extent)
            switch tr.style {
            case .fade:
                let alpha = CGFloat(max(0.08, 1.0 - env * 0.85))
                if let matrix = CIFilter(name: "CIColorMatrix") {
                    matrix.setValue(img, forKey: kCIInputImageKey)
                    matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: alpha), forKey: "inputAVector")
                    if let faded = matrix.outputImage {
                        img = faded.composited(over: blackBg).cropped(to: extent)
                    }
                }
            case .dissolve:
                let radius = CGFloat(env * 20.0)
                let blurred = img.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: extent)
                let alpha = CGFloat(max(0.25, 1.0 - env * 0.65))
                if let matrix = CIFilter(name: "CIColorMatrix") {
                    matrix.setValue(blurred, forKey: kCIInputImageKey)
                    matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: alpha), forKey: "inputAVector")
                    if let faded = matrix.outputImage {
                        img = faded.composited(over: blackBg).cropped(to: extent)
                    }
                } else {
                    img = blurred
                }
            case .slideLeft, .slideRight:
                let u = min(max((t - tr.startTime) / max(0.01, tr.duration), 0), 1)
                let dir: CGFloat = tr.style == .slideLeft ? -1.0 : 1.0
                let offset = u < 0.5
                    ? dir * CGFloat(u * 2.0) * extent.width
                    : -dir * CGFloat((1.0 - u) * 2.0) * extent.width
                let shifted = img.transformed(by: CGAffineTransform(translationX: offset, y: 0))
                img = shifted.composited(over: blackBg).cropped(to: extent)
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
        sourcePreferredTransform: CGAffineTransform
    ) async throws -> AVMutableVideoComposition {
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoEditorExportError.missingVideoTrack
        }

        let composition = AVMutableVideoComposition()
        composition.renderSize = paddedRenderSize
        composition.frameDuration = frameDuration
        composition.customVideoCompositorClass = ZoomVideoCompositorClass.self

        let instruction = ZoomVideoCompositionInstruction(
            timeRange: timeRange,
            zooms: zooms,
            transitions: transitions,
            autoFocusPaths: autoFocusPaths,
            trackID: videoTrack.trackID,
            sourcePreferredTransform: sourcePreferredTransform,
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
        let nominalFPS = try await primaryVideoTrack.load(.nominalFrameRate)
        let fps = max(24, min(60, Int(nominalFPS > 0 ? nominalFPS.rounded() : 30)))
        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))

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

        let needsVideoComposition = hasActiveZoom || hasActiveTransitions || hasPictureEdits || hasBackgroundStyling || hasCustomResize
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

        // 1. 构建合成轨道
        let composition = AVMutableComposition()
        guard let compVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw VideoEditorExportError.exportSessionCreationFailed
        }

        var cursor = CMTime.zero
        for clip in snapshot.clips {
            let clipDuration = CMTime(seconds: clip.duration, preferredTimescale: 600)
            let range = CMTimeRange(
                start: CMTime(seconds: clip.sourceStart, preferredTimescale: 600),
                duration: clipDuration
            )
            let track: AVAssetTrack?
            if clip.isPrimary {
                track = primaryVideoTrack
            } else if let url = clip.url {
                track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first
            } else {
                track = nil
            }
            if let track {
                try compVideoTrack.insertTimeRange(range, of: track, at: cursor)
            } else {
                compVideoTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: clipDuration))
            }
            cursor = CMTimeAdd(cursor, clipDuration)
        }
        compVideoTrack.preferredTransform = sourceTransform

        let sequenceMap = snapshot.sequenceMap
        let speedMap: TimelineSequenceMap? = snapshot.hasSpeedSegments ? sequenceMap : nil
        if let speedMap {
            for span in speedMap.spans.reversed() where abs(span.rate - 1.0) > 0.001 {
                compVideoTrack.scaleTimeRange(
                    CMTimeRange(
                        start: CMTime(seconds: span.seqStart, preferredTimescale: 600),
                        duration: CMTime(seconds: span.seqDuration, preferredTimescale: 600)
                    ),
                    toDuration: CMTime(seconds: span.scaledDuration, preferredTimescale: 600)
                )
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
                              let extAudio = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first {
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

            if !compAudioTracks.isEmpty && snapshot.originalAudioSettings.hasPitchOrEffect {
                // 先导出剪切拼接后的原始音频，再做离线变调/变声并回插，确保口型/画面严格对齐
                let audioOnlyComp = AVMutableComposition()
                for tr in compAudioTracks {
                    if let copyTr = audioOnlyComp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                        try? copyTr.insertTimeRange(CMTimeRange(start: .zero, duration: composition.duration), of: tr, at: .zero)
                    }
                    composition.removeTrack(tr)
                }
                compAudioTracks.removeAll()
                let rawJoinedURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("liteview-joined-orig-\(UUID().uuidString).m4a")
                if let audioExp = AVAssetExportSession(asset: audioOnlyComp, presetName: AVAssetExportPresetAppleM4A) {
                    audioExp.outputURL = rawJoinedURL
                    audioExp.outputFileType = .m4a
                    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                        audioExp.exportAsynchronously { cont.resume() }
                    }
                    if audioExp.status == .completed {
                        tempAudioFilesToCleanup.append(rawJoinedURL)
                        if let fxURL = try? await VideoAudioEffectProcessor.renderProcessedAudio(
                            from: rawJoinedURL,
                            settings: snapshot.originalAudioSettings
                        ) {
                            tempAudioFilesToCleanup.append(fxURL)
                            let fxAsset = AVURLAsset(url: fxURL)
                            if let fxTrack = try await fxAsset.loadTracks(withMediaType: .audio).first,
                               let compFX = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                                let fxDur = min(composition.duration, try await fxAsset.load(.duration))
                                try compFX.insertTimeRange(CMTimeRange(start: .zero, duration: fxDur), of: fxTrack, at: .zero)
                                compAudioTracks.append(compFX)
                            }
                        }
                    }
                }
            }

            if !compAudioTracks.isEmpty {
                let resolvedRoles = snapshot.audioTrackRoles.count == compAudioTracks.count
                    ? snapshot.audioTrackRoles
                    : VideoEditorAudioTrackRole.roles(forAudioTrackCount: compAudioTracks.count)
                for (track, role) in zip(compAudioTracks, resolvedRoles) {
                    let param = AVMutableAudioMixInputParameters(track: track)
                    let baseVol: Float = snapshot.exportSettings.audioMode == .custom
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

        if let bgm = snapshot.backgroundMusic,
           !bgm.settings.isMuted,
           bgm.settings.volume > 0.005 {
            var bgmSourceURL = bgm.url
            if bgm.settings.hasPitchOrEffect,
               let fxBGM = try? await VideoAudioEffectProcessor.renderProcessedAudio(from: bgm.url, settings: bgm.settings) {
                bgmSourceURL = fxBGM
                tempAudioFilesToCleanup.append(fxBGM)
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

        // 3. 若需要自定义像素合成，构建 ZoomCompositor（映射运镜/转场/调色/滤镜至输出轴）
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
                sourcePreferredTransform: sourceTransform
            )
        }

        // 4. 启动 AVAssetExportSession（先写入同目录临时文件，完成后再原子替换目标文件，防止同名覆盖丢失源文件）
        let chosenPreset = needsVideoComposition ? AVAssetExportPresetHighestQuality : snapshot.exportSettings.quality.exportPreset
        guard let session = AVAssetExportSession(asset: composition, presetName: chosenPreset)
            ?? AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw VideoEditorExportError.exportSessionCreationFailed
        }

        let desiredType = snapshot.exportSettings.format.avFileType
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
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously {
                    continuation.resume()
                }
            }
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
                try? FileManager.default.removeItem(at: snapshot.sourceURL)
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
        let cleanBase = baseName.isEmpty ? "LiteViewVideo" : baseName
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
        try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
                throw GIFError.cannotReadSource
            }
            let frameCount = CGImageSourceGetCount(source)
            guard frameCount > 0 else { throw GIFError.noFrames }

            let srcProps = CGImageSourceCopyProperties(source, nil) as? [String: Any]
            let gifProps = srcProps?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            let loopCount = gifProps?[kCGImagePropertyGIFLoopCount as String] as? Int ?? 0

            try? FileManager.default.removeItem(at: outputURL)
            try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            guard let destination = CGImageDestinationCreateWithURL(
                outputURL as CFURL,
                UTType.gif.identifier as CFString,
                frameCount,
                nil
            ) else {
                throw GIFError.cannotCreateDestination
            }

            CGImageDestinationSetProperties(destination, [
                kCGImagePropertyGIFDictionary as String: [
                    kCGImagePropertyGIFLoopCount as String: loopCount,
                    kCGImagePropertyGIFHasGlobalColorMap as String: true
                ]
            ] as CFDictionary)

            let targetW = max(2, Int(targetSize.width))
            let targetH = max(2, Int(targetSize.height))

            for i in 0 ..< frameCount {
                autoreleasepool {
                    guard let srcFrame = CGImageSourceCreateImageAtIndex(source, i, nil) else { return }
                    let fProps = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [String: Any]
                    let fGifProps = fProps?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
                    let delay = fGifProps?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double
                        ?? fGifProps?[kCGImagePropertyGIFDelayTime as String] as? Double
                        ?? 0.1

                    let space = srcFrame.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
                    guard let ctx = CGContext(
                        data: nil,
                        width: targetW,
                        height: targetH,
                        bitsPerComponent: 8,
                        bytesPerRow: 0,
                        space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ) else { return }

                    ctx.interpolationQuality = .high
                    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: targetW, height: targetH))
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
                    }
                }
                onProgress(Double(i + 1) / Double(frameCount) * 0.95)
            }

            guard CGImageDestinationFinalize(destination) else {
                throw GIFError.finalizationFailed
            }
            onProgress(1.0)
        }.value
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
