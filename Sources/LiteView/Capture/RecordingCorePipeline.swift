//
//  RecordingCorePipeline.swift
//  LiteView
//
//  Complete Snapzy-grade screen recording media pipeline:
//  - RecordingVideoCompatibilityLimiter (H.264 Level 5.2 macroblock budget + even dimensions)
//  - RecordingAudioEncodingSettings (48 kHz stereo AAC with explicit channel layout + 48 kHz LPCM mic pinning)
//  - RecordingPauseTimeline & RecordingSession (thread-safe lazy AVAssetWriter with exact pause cut)
//  - MicrophoneAudioCapturer (independent AVCaptureSession mic capture with 48 kHz anti-imaging resampling)
//  - RecordingAudioCompatibilityExporter (lossless video passthrough + multitrack AAC-LC stereo mixdown)
//  - RecordingAudioLevelMeter (live voice-reactive RMS meter driving RecordingWaveformView)
//  - RecordingMouseTracker (60-120 Hz pause-excluded cursor tracking -> .snapzy-meta.json for Video Editor)
//  - GIFConverter & GIFFrameSequencer (pure AVFoundation + ImageIO streaming GIF encoder)
//
//  Adapted from Snapzy (https://github.com/duongductrong/Snapzy, BSD 3-Clause License,
//  Copyright (c) 2026 Trong Duong Duc).
//

import AppKit
@preconcurrency import AVFoundation
import Combine
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

// MARK: - 1. Video Compatibility Limiter & Encoding Settings

enum RecordingVideoCompatibilityLimiter {
    static func clampedOutputSize(
        width: Int,
        height: Int,
        resolution: RecordingMaxResolution,
        fps: Int
    ) -> (width: Int, height: Int) {
        let w = max(2, width)
        let h = max(2, height)

        if resolution == .auto {
            let maxMB = min(36_864, 2_073_600 / max(fps, 1))
            if macroblockCount(width: w, height: h) <= maxMB {
                return (evenFloor(Double(w)), evenFloor(Double(h)))
            }
            return clampedOutputSize(width: w, height: h, resolution: .uhd4k, fps: fps)
        }

        guard var box = resolution.box else {
            return (evenFloor(Double(w)), evenFloor(Double(h)))
        }

        if h > w {
            box = (box.height, box.width)
        }

        var scale = min(1.0, Double(box.width) / Double(w), Double(box.height) / Double(h))
        let maxMacroblocks = min(36_864, 2_073_600 / max(fps, 1))

        for _ in 0..<8 {
            let scaledW = Int(floor(Double(w) * scale))
            let scaledH = Int(floor(Double(h) * scale))
            let mb = macroblockCount(width: scaledW, height: scaledH)
            guard mb > maxMacroblocks else { break }
            scale *= sqrt(Double(maxMacroblocks) / Double(mb)) * 0.999
        }

        guard scale < 1.0 else {
            return (evenFloor(Double(w)), evenFloor(Double(h)))
        }
        return (evenFloor(Double(w) * scale), evenFloor(Double(h) * scale))
    }

    private static func macroblockCount(width: Int, height: Int) -> Int {
        ((width + 15) / 16) * ((height + 15) / 16)
    }

    private static func evenFloor(_ value: Double) -> Int {
        max(2, Int(floor(value)) / 2 * 2)
    }
}

enum RecordingVideoEncodingSettings {
    static func preferredCodec(format: RecordingContainerFormat, quality: RecordingQualityPreset) -> AVVideoCodecType {
        guard format == .mov && quality == .high else { return .h264 }
        #if arch(arm64)
        return .hevc
        #else
        return .h264
        #endif
    }

    static func calculatedBitrate(
        width: Int,
        height: Int,
        fps: Int,
        quality: RecordingQualityPreset,
        codec: AVVideoCodecType
    ) -> Int {
        let base = Double(width) * Double(height) * Double(fps) * quality.bitsPerPixelPerFrame
        let codecAdjusted = codec == .hevc ? base * 0.90 : base
        let clamped = min(max(codecAdjusted, Double(quality.minBitrate)), Double(quality.maxBitrate))
        return Int(clamped.rounded())
    }

    static func makeVideoSettings(
        width: Int,
        height: Int,
        fps: Int,
        quality: RecordingQualityPreset,
        codec: AVVideoCodecType,
        bitrate: Int
    ) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: fps
        ]
        if codec == .h264 {
            compression[AVVideoProfileLevelKey] = quality.h264ProfileLevel
        }

        let colorProperties: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
        ]

        return [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: colorProperties
        ]
    }
}

// MARK: - 2. Audio Encoding Settings (48 kHz Stereo AAC + 48 kHz LPCM Mic Resampling)

nonisolated enum RecordingAudioEncodingSettings {
    static let sampleRate = 48_000
    static let channelCount = 2
    static let systemAudioBitrate = 128_000
    static let microphoneAudioBitrate = 128_000
    static let mixedAudioBitrate = 192_000

    static func makeSystemAudioSettings() -> [String: Any] {
        makeStereoAACSettings(bitrate: systemAudioBitrate)
    }

    static func makeMicrophoneAudioSettings() -> [String: Any] {
        makeStereoAACSettings(bitrate: microphoneAudioBitrate)
    }

    static func makeMixedAudioSettings() -> [String: Any] {
        makeStereoAACSettings(bitrate: mixedAudioBitrate)
    }

    /// Forces AVFoundation to resample any mic (including 16 kHz Bluetooth/HFP) to 48 kHz Float32 LPCM
    /// at capture source so appending to the 48 kHz AAC writer never creates aliasing or writer errors.
    static func makeMicrophoneCaptureLPCMSettings() -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
    }

    private static func makeStereoAACSettings(bitrate: Int) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channelCount,
            AVEncoderBitRateKey: bitrate,
            AVChannelLayoutKey: stereoChannelLayoutData()
        ]
    }

    private static func stereoChannelLayoutData() -> Data {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }
}

// MARK: - 3. Host-Clock Pause Timeline & Thread-Safe RecordingSession

nonisolated struct RecordingPauseTimeline: Sendable {
    private(set) var accumulatedOffset: CMTime = .zero
    private var pausedAt: CMTime?
    private var resumedAt: CMTime?
    private(set) var lastVideoTime: CMTime?

    var isPaused: Bool { pausedAt != nil }

    mutating func pause(at hostTime: CMTime) {
        guard pausedAt == nil, hostTime.isNumeric else { return }
        pausedAt = hostTime
    }

    mutating func resume(at hostTime: CMTime) {
        guard let pausedAt, hostTime.isNumeric else { return }
        let pausedDuration = CMTimeSubtract(hostTime, pausedAt)
        if pausedDuration > .zero {
            accumulatedOffset = CMTimeAdd(accumulatedOffset, pausedDuration)
        }
        self.pausedAt = nil
        resumedAt = CMTimeMaximum(hostTime, pausedAt)
    }

    func outputTime(for sourceTime: CMTime) -> CMTime? {
        guard sourceTime.isNumeric else { return nil }
        if let pausedAt, sourceTime >= pausedAt { return nil }
        if let resumedAt, sourceTime < resumedAt { return nil }
        return accumulatedOffset > .zero ? CMTimeSubtract(sourceTime, accumulatedOffset) : sourceTime
    }

    mutating func acceptVideoFrame(at sourceTime: CMTime) -> CMTime? {
        guard let output = outputTime(for: sourceTime) else { return nil }
        if let lastVideoTime, output <= lastVideoTime { return nil }
        lastVideoTime = output
        return output
    }
}

nonisolated final class RecordingSession: @unchecked Sendable {
    private let lock = NSLock()

    private var _assetWriter: AVAssetWriter?
    private var _videoInput: AVAssetWriterInput?
    private var _pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var _audioInput: AVAssetWriterInput?
    private var _microphoneInput: AVAssetWriterInput?
    private var _sessionStarted = false
    private var _inputsFinished = false
    private var _isCapturing = false
    private var _firstTimestamp: CMTime?
    private var _pauseTimeline = RecordingPauseTimeline()
    private var _onFirstVideoFrame: (() -> Void)?
    private var _videoFramesAppended = 0
    private var _lastVideoPixelBuffer: CVPixelBuffer?
    private var _lastVideoPTS: CMTime?
    private var _lastSystemAudioPTS: CMTime?
    private var _lastMicAudioPTS: CMTime?
    private var _lastErrorDescription: String?

    var assetWriter: AVAssetWriter? {
        get { lock.withLock { _assetWriter } }
        set { lock.withLock { _assetWriter = newValue } }
    }

    var videoInput: AVAssetWriterInput? {
        get { lock.withLock { _videoInput } }
        set { lock.withLock { _videoInput = newValue } }
    }

    var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor? {
        get { lock.withLock { _pixelBufferAdaptor } }
        set { lock.withLock { _pixelBufferAdaptor = newValue } }
    }

    var audioInput: AVAssetWriterInput? {
        get { lock.withLock { _audioInput } }
        set { lock.withLock { _audioInput = newValue } }
    }

    var microphoneInput: AVAssetWriterInput? {
        get { lock.withLock { _microphoneInput } }
        set { lock.withLock { _microphoneInput = newValue } }
    }

    var isCapturing: Bool {
        get { lock.withLock { _isCapturing } }
        set { lock.withLock { _isCapturing = newValue } }
    }

    var hasAppendedFrames: Bool {
        lock.withLock { _sessionStarted && _videoFramesAppended > 0 }
    }

    var lastErrorDescription: String? {
        lock.withLock { _lastErrorDescription ?? _assetWriter?.error?.localizedDescription }
    }

    func setOnFirstVideoFrame(_ callback: (() -> Void)?) {
        lock.withLock { _onFirstVideoFrame = callback }
    }

    func pause(atHostTime hostTime: CMTime) {
        lock.withLock { _pauseTimeline.pause(at: hostTime) }
    }

    @discardableResult
    func resume(atHostTime hostTime: CMTime) -> CMTime {
        lock.withLock {
            _pauseTimeline.resume(at: hostTime)
            return _pauseTimeline.accumulatedOffset
        }
    }

    func appendVideoSample(_ sampleBuffer: CMSampleBuffer) {
        guard CMSampleBufferIsValid(sampleBuffer) else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw) {
            guard status == .complete || status == .started else { return }
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard timestamp.isValid, timestamp.isNumeric else { return }

        let state: (AVAssetWriter?, AVAssetWriterInput?, AVAssetWriterInputPixelBufferAdaptor?, Bool, (() -> Void)?, CMTime) = lock.withLock {
            guard _isCapturing,
                  !_inputsFinished,
                  let writer = _assetWriter,
                  writer.status == .writing,
                  let vIn = _videoInput,
                  (!_sessionStarted || vIn.isReadyForMoreMediaData),
                  let adjusted = _pauseTimeline.acceptVideoFrame(at: timestamp) else {
                return (nil, nil, nil, false, nil, .invalid)
            }
            var needsStart = false
            if !_sessionStarted {
                _sessionStarted = true
                needsStart = true
            }
            return (writer, vIn, _pixelBufferAdaptor, needsStart, _onFirstVideoFrame, adjusted)
        }

        guard let writer = state.0,
              let videoInput = state.1,
              let adaptor = state.2 else { return }

        if state.3 {
            writer.startSession(atSourceTime: state.5)
            lock.withLock { _firstTimestamp = state.5 }
            state.4?()
        }

        guard writer.status == .writing, videoInput.isReadyForMoreMediaData else { return }
        if adaptor.append(pixelBuffer, withPresentationTime: state.5) {
            lock.withLock {
                _videoFramesAppended += 1
                _lastVideoPixelBuffer = pixelBuffer
                _lastVideoPTS = state.5
            }
        } else if let err = writer.error {
            lock.withLock { _lastErrorDescription = err.localizedDescription }
        }
    }

    /// 停止前若画面处于静止状态，补写一帧当前时刻的尾帧，确保静止桌面录屏也具备完整时长与有效画面
    func appendClosingFrameIfNeeded(atHostTime hostTime: CMTime) {
        guard hostTime.isValid, hostTime.isNumeric else { return }
        let snap: (AVAssetWriter?, AVAssetWriterInput?, AVAssetWriterInputPixelBufferAdaptor?, CVPixelBuffer?, CMTime) = lock.withLock {
            guard _sessionStarted,
                  !_inputsFinished,
                  _videoFramesAppended > 0,
                  let writer = _assetWriter,
                  writer.status == .writing,
                  let vIn = _videoInput,
                  let adaptor = _pixelBufferAdaptor,
                  let pb = _lastVideoPixelBuffer,
                  let lastPTS = _lastVideoPTS,
                  let outTime = _pauseTimeline.outputTime(for: hostTime),
                  CMTimeCompare(outTime, CMTimeAdd(lastPTS, CMTime(value: 1, timescale: 30))) > 0 else {
                return (nil, nil, nil, nil, .invalid)
            }
            return (writer, vIn, adaptor, pb, outTime)
        }
        guard let writer = snap.0, writer.status == .writing,
              let vIn = snap.1, vIn.isReadyForMoreMediaData,
              let adaptor = snap.2,
              let pb = snap.3 else { return }
        if adaptor.append(pb, withPresentationTime: snap.4) {
            lock.withLock {
                _videoFramesAppended += 1
                _lastVideoPTS = snap.4
            }
        }
    }

    func appendAudioSample(_ sampleBuffer: CMSampleBuffer) {
        appendAudioTrackSample(sampleBuffer, isMic: false)
    }

    func appendMicrophoneSample(_ sampleBuffer: CMSampleBuffer) {
        appendAudioTrackSample(sampleBuffer, isMic: true)
    }

    private func appendAudioTrackSample(_ sampleBuffer: CMSampleBuffer, isMic: Bool) {
        guard CMSampleBufferIsValid(sampleBuffer),
              CMSampleBufferDataIsReady(sampleBuffer),
              CMSampleBufferGetNumSamples(sampleBuffer) > 0,
              CMSampleBufferGetFormatDescription(sampleBuffer) != nil else {
            return
        }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard timestamp.isValid, timestamp.isNumeric else { return }

        let state: (AVAssetWriter?, AVAssetWriterInput?, CMTime) = lock.withLock {
            guard _isCapturing,
                  !_inputsFinished,
                  _sessionStarted,
                  let writer = _assetWriter,
                  writer.status == .writing,
                  let firstTs = _firstTimestamp,
                  let input = isMic ? _microphoneInput : _audioInput,
                  input.isReadyForMoreMediaData,
                  let adjusted = _pauseTimeline.outputTime(for: timestamp),
                  CMTimeCompare(adjusted, firstTs) >= 0 else {
                return (nil, nil, .zero)
            }
            if isMic {
                if let lastMic = _lastMicAudioPTS, CMTimeCompare(adjusted, lastMic) <= 0 {
                    return (nil, nil, .zero)
                }
                _lastMicAudioPTS = adjusted
            } else {
                if let lastSys = _lastSystemAudioPTS, CMTimeCompare(adjusted, lastSys) <= 0 {
                    return (nil, nil, .zero)
                }
                _lastSystemAudioPTS = adjusted
            }
            return (writer, input, _pauseTimeline.accumulatedOffset)
        }

        guard let writer = state.0, writer.status == .writing,
              let input = state.1,
              input.isReadyForMoreMediaData else {
            return
        }

        guard let bufferToAppend = adjustedAudioSampleBuffer(sampleBuffer, offset: state.2) else { return }
        if !input.append(bufferToAppend), let err = writer.error {
            lock.withLock { _lastErrorDescription = err.localizedDescription }
        }
    }

    private func adjustedAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer, offset: CMTime) -> CMSampleBuffer? {
        guard offset.isNumeric, offset > .zero else { return sampleBuffer }
        var timingInfo = CMSampleTimingInfo()
        guard CMSampleBufferGetSampleTimingInfo(sampleBuffer, at: 0, timingInfoOut: &timingInfo) == noErr else {
            return nil
        }
        timingInfo.presentationTimeStamp = CMTimeSubtract(timingInfo.presentationTimeStamp, offset)
        if timingInfo.decodeTimeStamp.isValid {
            timingInfo.decodeTimeStamp = CMTimeSubtract(timingInfo.decodeTimeStamp, offset)
        }
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timingInfo,
            sampleBufferOut: &copy
        )
        return status == noErr ? copy : nil
    }

    func finishInputs() {
        lock.withLock {
            guard !_inputsFinished else { return }
            _inputsFinished = true
            _isCapturing = false
            _videoInput?.markAsFinished()
            _audioInput?.markAsFinished()
            _microphoneInput?.markAsFinished()
        }
    }

    func cancelWriting() {
        lock.withLock {
            _isCapturing = false
            _inputsFinished = true
            _assetWriter?.cancelWriting()
        }
    }

    func finishWriting() async -> Bool {
        finishInputs()
        let (writer, started) = lock.withLock { (_assetWriter, _sessionStarted) }
        guard let writer, started else {
            writer?.cancelWriting()
            return false
        }
        guard writer.status == .writing else {
            if let err = writer.error {
                lock.withLock { _lastErrorDescription = err.localizedDescription }
            }
            return writer.status == .completed
        }
        await writer.finishWriting()
        if writer.status != .completed, let err = writer.error {
            lock.withLock { _lastErrorDescription = err.localizedDescription }
        }
        return writer.status == .completed
    }

    func reset() {
        lock.withLock {
            _assetWriter = nil
            _videoInput = nil
            _pixelBufferAdaptor = nil
            _audioInput = nil
            _microphoneInput = nil
            _sessionStarted = false
            _inputsFinished = false
            _isCapturing = false
            _firstTimestamp = nil
            _pauseTimeline = RecordingPauseTimeline()
            _onFirstVideoFrame = nil
            _videoFramesAppended = 0
            _lastVideoPixelBuffer = nil
            _lastVideoPTS = nil
            _lastSystemAudioPTS = nil
            _lastMicAudioPTS = nil
            _lastErrorDescription = nil
        }
    }
}

// MARK: - 4. Independent Microphone Audio Capturer (48 kHz Float32 LPCM)

nonisolated protocol MicrophoneAudioCapturerDelegate: AnyObject {
    func microphoneCapturer(_ capturer: MicrophoneAudioCapturer, didOutput sampleBuffer: CMSampleBuffer)
}

nonisolated final class MicrophoneAudioCapturer: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    weak var delegate: MicrophoneAudioCapturerDelegate?

    private let preferredDeviceID: String?
    private var captureSession: AVCaptureSession?
    private let sessionQueue = DispatchQueue(label: "com.nolin.LiteView.microphone.session", qos: .userInteractive)
    private let dataOutputQueue = DispatchQueue(label: "com.nolin.LiteView.microphone.data", qos: .userInteractive)
    private var isRunning = false

    init(preferredDeviceID: String? = nil) {
        self.preferredDeviceID = preferredDeviceID
        super.init()
    }

    func start() {
        sessionQueue.async { [weak self] in
            guard let self, !self.isRunning else { return }
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
            guard let device = RecordingMicrophoneDeviceProvider.captureDevice(matching: self.preferredDeviceID) else { return }

            let session = AVCaptureSession()
            do {
                let input = try AVCaptureDeviceInput(device: device)
                guard session.canAddInput(input) else { return }
                session.addInput(input)

                let output = AVCaptureAudioDataOutput()
                output.audioSettings = RecordingAudioEncodingSettings.makeMicrophoneCaptureLPCMSettings()
                output.setSampleBufferDelegate(self, queue: self.dataOutputQueue)
                guard session.canAddOutput(output) else { return }
                session.addOutput(output)

                self.captureSession = session
                self.isRunning = true
                session.startRunning()
            } catch {
                self.isRunning = false
                self.captureSession = nil
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self, self.isRunning else { return }
            self.isRunning = false
            self.captureSession?.stopRunning()
            self.captureSession = nil
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sampleBuffer.isValid else { return }
        delegate?.microphoneCapturer(self, didOutput: sampleBuffer)
    }
}

// MARK: - 5. Dual-Track Audio Mixdown Exporter (Lossless Video Passthrough)

enum RecordingAudioCompatibilityExporter {
    static func normalizeIfNeeded(at sourceURL: URL, fileType: AVFileType) async {
        let asset = AVURLAsset(url: sourceURL)
        guard let audioTracks = try? await asset.loadTracks(withMediaType: .audio),
              audioTracks.count > 1,
              let videoTrack = try? await asset.loadTracks(withMediaType: .video).first else {
            return
        }

        guard let duration = try? await asset.load(.duration),
              let preferredTransform = try? await videoTrack.load(.preferredTransform),
              let sourceFormatHint = try? await videoTrack.load(.formatDescriptions).first else {
            return
        }

        let dir = sourceURL.deletingLastPathComponent()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let ext = sourceURL.pathExtension
        let tempURL = dir.appendingPathComponent(".\(stem)-mixed-\(UUID().uuidString).\(ext)")
        let inputVolume: Float = 1.0 / Float(audioTracks.count)

        let box = MixdownInputsBox(asset: asset, videoTrack: videoTrack, audioTracks: audioTracks)
        let ok: Bool = await withCheckedContinuation { cont in
            let queue = DispatchQueue(label: "com.nolin.LiteView.recording.audioMixdown", qos: .utility)
            queue.async {
                let success = Self.writeMixedFileSync(
                    asset: box.asset,
                    videoTrack: box.videoTrack,
                    audioTracks: box.audioTracks,
                    duration: duration,
                    preferredTransform: preferredTransform,
                    sourceFormatHint: sourceFormatHint,
                    outputURL: tempURL,
                    fileType: fileType,
                    inputVolume: inputVolume
                )
                cont.resume(returning: success)
            }
        }

        if ok {
            _ = try? FileManager.default.replaceItemAt(sourceURL, withItemAt: tempURL, backupItemName: nil, options: [])
        } else {
            try? FileManager.default.removeItem(at: tempURL)
        }
    }

    private final class MixdownInputsBox: @unchecked Sendable {
        let asset: AVAsset
        let videoTrack: AVAssetTrack
        let audioTracks: [AVAssetTrack]
        init(asset: AVAsset, videoTrack: AVAssetTrack, audioTracks: [AVAssetTrack]) {
            self.asset = asset
            self.videoTrack = videoTrack
            self.audioTracks = audioTracks
        }
    }

    private static func writeMixedFileSync(
        asset: AVAsset,
        videoTrack: AVAssetTrack,
        audioTracks: [AVAssetTrack],
        duration: CMTime,
        preferredTransform: CGAffineTransform,
        sourceFormatHint: CMFormatDescription?,
        outputURL: URL,
        fileType: AVFileType,
        inputVolume: Float
    ) -> Bool {
        try? FileManager.default.removeItem(at: outputURL)
        guard let reader = try? AVAssetReader(asset: asset),
              let writer = try? AVAssetWriter(outputURL: outputURL, fileType: fileType) else {
            return false
        }
        reader.timeRange = CMTimeRange(start: .zero, duration: duration)
        writer.shouldOptimizeForNetworkUse = (fileType == .mp4)

        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else { return false }
        reader.add(videoOut)

        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: sourceFormatHint)
        videoIn.expectsMediaDataInRealTime = false
        videoIn.transform = preferredTransform
        guard writer.canAdd(videoIn) else { return false }
        writer.add(videoIn)

        let readerAudioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: RecordingAudioEncodingSettings.sampleRate,
            AVNumberOfChannelsKey: RecordingAudioEncodingSettings.channelCount,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let audioOut = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: readerAudioSettings)
        let mix = AVMutableAudioMix()
        mix.inputParameters = audioTracks.map { track in
            let p = AVMutableAudioMixInputParameters(track: track)
            p.setVolume(inputVolume, at: .zero)
            return p
        }
        audioOut.audioMix = mix
        guard reader.canAdd(audioOut) else { return false }
        reader.add(audioOut)

        let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingAudioEncodingSettings.makeMixedAudioSettings())
        audioIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(audioIn) else { return false }
        writer.add(audioIn)

        guard writer.startWriting(), reader.startReading() else {
            writer.cancelWriting()
            return false
        }
        writer.startSession(atSourceTime: .zero)

        let group = DispatchGroup()
        let lock = NSLock()
        var failed = false

        let pairs: [(String, AVAssetReaderOutput, AVAssetWriterInput)] = [
            ("video", videoOut, videoIn),
            ("audio", audioOut, audioIn)
        ]

        for (label, output, input) in pairs {
            group.enter()
            let q = DispatchQueue(label: "com.nolin.LiteView.mixdown.\(label)")
            var finished = false
            func done() {
                if !finished {
                    finished = true
                    input.markAsFinished()
                    group.leave()
                }
            }
            input.requestMediaDataWhenReady(on: q) {
                while input.isReadyForMoreMediaData {
                    if let buf = output.copyNextSampleBuffer() {
                        if !input.append(buf) {
                            lock.withLock { failed = true }
                            reader.cancelReading()
                            writer.cancelWriting()
                            done()
                            return
                        }
                    } else {
                        done()
                        return
                    }
                }
            }
        }

        group.wait()
        if failed || reader.status == .failed || reader.status == .cancelled {
            writer.cancelWriting()
            return false
        }

        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        return writer.status == .completed
    }
}

// MARK: - 6. Live Voice-Reactive Audio Level Meter

nonisolated enum AudioLevelSource {
    case system
    case microphone
}

nonisolated final class RecordingAudioLevelMeter: ObservableObject, @unchecked Sendable {
    @MainActor @Published private(set) var level: Float = 0

    private let queue = DispatchQueue(label: "com.nolin.LiteView.recording.audioLevel", qos: .userInteractive)
    private var systemRMS: Float = 0
    private var micRMS: Float = 0
    private var smoothed: Float = 0
    private var isFrozen = false
    private var lastPublish: CFAbsoluteTime = 0

    private let attack: Float = 0.5
    private let decay: Float = 0.08
    private let noiseFloorDB: Float = -50
    private let minDB: Float = -54
    private let maxDB: Float = -6
    private let silenceKnee: Float = 0.12
    private let publishInterval: CFAbsoluteTime = 1.0 / 60.0

    func ingest(_ sampleBuffer: CMSampleBuffer, source: AudioLevelSource) {
        guard let rms = Self.rms(from: sampleBuffer) else { return }
        queue.async { [weak self] in
            guard let self, !self.isFrozen else { return }
            switch source {
            case .system: self.systemRMS = rms
            case .microphone: self.micRMS = rms
            }
            self.recompute()
        }
    }

    func freeze() {
        queue.async { [weak self] in self?.isFrozen = true }
    }

    func unfreeze() {
        queue.async { [weak self] in self?.isFrozen = false }
    }

    func reset() {
        queue.async { [weak self] in
            guard let self else { return }
            self.systemRMS = 0
            self.micRMS = 0
            self.smoothed = 0
            self.isFrozen = false
            self.lastPublish = 0
            self.publish(0)
        }
    }

    private func recompute() {
        let combined = max(systemRMS, micRMS)
        let blend = combined > smoothed ? attack : decay
        smoothed = smoothed * (1 - blend) + combined * blend

        let db = 20 * log10(max(smoothed, 1e-7))
        let gated = db < noiseFloorDB ? minDB : db
        let mapped = max(0, min(1, (gated - minDB) / (maxDB - minDB)))
        let norm = mapped <= silenceKnee ? 0 : (mapped - silenceKnee) / (1 - silenceKnee)

        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastPublish >= publishInterval else { return }
        lastPublish = now
        publish(norm)
    }

    private func publish(_ value: Float) {
        DispatchQueue.main.async { [weak self] in
            self?.level = value
        }
    }

    private static func rms(from sampleBuffer: CMSampleBuffer) -> Float? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: formatDesc)
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            return nil
        }
        pcm.frameLength = AVAudioFrameCount(frames)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer,
            at: 0,
            frameCount: Int32(frames),
            into: pcm.mutableAudioBufferList
        ) == noErr else { return nil }

        let asbd = format.streamDescription.pointee
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let bits = asbd.mBitsPerChannel
        let buffers = UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList)

        var sumSquares: Double = 0
        var total = 0

        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            let byteCount = Int(buffer.mDataByteSize)
            if isFloat && bits == 32 {
                let count = byteCount / MemoryLayout<Float>.size
                let ptr = data.assumingMemoryBound(to: Float.self)
                for i in 0..<count {
                    let s = ptr[i]
                    sumSquares += Double(s * s)
                }
                total += count
            } else if !isFloat && bits == 16 {
                let count = byteCount / MemoryLayout<Int16>.size
                let ptr = data.assumingMemoryBound(to: Int16.self)
                let scale = Float(Int16.max)
                for i in 0..<count {
                    let s = Float(ptr[i]) / scale
                    sumSquares += Double(s * s)
                }
                total += count
            } else if !isFloat && bits == 32 {
                let count = byteCount / MemoryLayout<Int32>.size
                let ptr = data.assumingMemoryBound(to: Int32.self)
                let scale = Float(Int32.max)
                for i in 0..<count {
                    let s = Float(ptr[i]) / scale
                    sumSquares += Double(s * s)
                }
                total += count
            }
        }
        guard total > 0 else { return nil }
        return Float((sumSquares / Double(total)).squareRoot())
    }
}

// MARK: - 7. Smart Camera Mouse Tracker (Writes .snapzy-meta.json for LiteView Video Editor)

@MainActor
final class RecordingMouseTracker {
    private let recordingRect: CGRect
    private let samplesPerSecond: Int
    private let sampleInterval: TimeInterval

    private var timer: Timer?
    private var globalMouseMonitor: Any?
    private var samples: [RecordingMouseSampleLite] = []
    private var startUptime: TimeInterval?
    private var pausedAtUptime: TimeInterval?
    private var accumulatedPausedDuration: TimeInterval = 0

    init(recordingRect: CGRect, fps: Int) {
        self.recordingRect = recordingRect
        self.samplesPerSecond = min(max(fps * 2, 60), 120)
        self.sampleInterval = 1.0 / Double(self.samplesPerSecond)
    }

    func start() {
        reset()
        startUptime = ProcessInfo.processInfo.systemUptime
        appendSample(force: true)

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appendSample(force: false)
            }
        }

        let t = Timer(timeInterval: sampleInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.appendSample(force: false)
            }
        }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    func pause() {
        guard startUptime != nil, pausedAtUptime == nil else { return }
        appendSample(force: true)
        pausedAtUptime = ProcessInfo.processInfo.systemUptime
    }

    func resume() {
        guard let paused = pausedAtUptime else { return }
        accumulatedPausedDuration += ProcessInfo.processInfo.systemUptime - paused
        pausedAtUptime = nil
        appendSample(force: true)
    }

    func stopAndSaveSidecar(for videoURL: URL, outputPixelSize: CGSize) {
        appendSample(force: true)
        let captured = samples
        reset()
        guard captured.count >= 2 else { return }

        let meta = RecordingMetadataLite(mouseSamples: captured, sourceSize: outputPixelSize)
        let sidecarURL = videoURL.deletingPathExtension().appendingPathExtension("snapzy-meta.json")
        if let data = try? JSONEncoder().encode(meta) {
            try? data.write(to: sidecarURL, options: .atomic)
        }
    }

    func reset() {
        timer?.invalidate()
        timer = nil
        if let m = globalMouseMonitor {
            NSEvent.removeMonitor(m)
            globalMouseMonitor = nil
        }
        samples.removeAll(keepingCapacity: true)
        startUptime = nil
        pausedAtUptime = nil
        accumulatedPausedDuration = 0
    }

    private func appendSample(force: Bool) {
        if pausedAtUptime != nil && !force { return }
        guard let startUptime, recordingRect.width > 1, recordingRect.height > 1 else { return }
        let ref = pausedAtUptime ?? ProcessInfo.processInfo.systemUptime
        let elapsed = max(0, ref - startUptime - accumulatedPausedDuration)

        let pt = NSEvent.mouseLocation
        let nx = max(0, min(1, Double((pt.x - recordingRect.minX) / recordingRect.width)))
        let nyBottom = (pt.y - recordingRect.minY) / recordingRect.height
        let nyTopLeft = max(0, min(1, Double(1.0 - nyBottom)))
        let down = (NSEvent.pressedMouseButtons & 0x1) != 0

        if !force, let last = samples.last {
            if elapsed - last.time < min(sampleInterval * 0.5, 1.0 / 240.0),
               abs(nx - last.normalizedX) < 0.0005,
               abs(nyTopLeft - last.normalizedY) < 0.0005,
               last.isMouseDown == down {
                return
            }
        }
        samples.append(RecordingMouseSampleLite(time: elapsed, normalizedX: nx, normalizedY: nyTopLeft, isMouseDown: down))
    }
}

// MARK: - 8. Pure Apple-Framework Animated GIF Converter (AVFoundation + ImageIO)

enum GIFConversionError: Error, LocalizedError {
    case invalidVideo
    case noFrames
    case destinationCreationFailed
    case finalizationFailed

    var errorDescription: String? {
        switch self {
        case .invalidVideo: return "视频时长无效，无法转换为 GIF"
        case .noFrames: return "未能从录屏中提取有效画面帧"
        case .destinationCreationFailed: return "无法创建目标 GIF 文件"
        case .finalizationFailed: return "GIF 编码收尾失败"
        }
    }
}

nonisolated struct GIFFrameSequencer<Frame> {
    struct Output {
        let frame: Frame
        let delay: Double
    }

    let frameDelay: Double
    private var nextIndex = 0
    private var pendingResults: [Int: Frame?] = [:]
    private var held: Output?
    private var leadingMissingDelay = 0.0

    init(frameDelay: Double) {
        self.frameDelay = frameDelay
    }

    mutating func resolve(index: Int, frame: Frame?) -> [Output] {
        guard index >= nextIndex, pendingResults[index] == nil else { return [] }
        pendingResults[index] = .some(frame)

        var ready: [Output] = []
        while let result = pendingResults.removeValue(forKey: nextIndex) {
            nextIndex += 1
            guard let frame = result else {
                if let current = held {
                    held = Output(frame: current.frame, delay: current.delay + frameDelay)
                } else {
                    leadingMissingDelay += frameDelay
                }
                continue
            }
            if let current = held {
                ready.append(current)
            }
            held = Output(frame: frame, delay: frameDelay + leadingMissingDelay)
            leadingMissingDelay = 0
        }
        return ready
    }

    mutating func finish(frameCount: Int) -> [Output] {
        var ready: [Output] = []
        while nextIndex < frameCount {
            ready += resolve(index: nextIndex, frame: nil)
        }
        pendingResults.removeAll()
        if let current = held {
            ready.append(current)
            held = nil
        }
        return ready
    }
}

private nonisolated final class GIFFrameWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let destination: CGImageDestination
    private var sequencer: GIFFrameSequencer<CGImage>
    private var completedCount = 0
    private var _writtenFrames = 0

    init(destination: CGImageDestination, sequencer: GIFFrameSequencer<CGImage>) {
        self.destination = destination
        self.sequencer = sequencer
    }

    var writtenFrames: Int { lock.withLock { _writtenFrames } }

    func resolve(index: Int, image: CGImage?) -> Int {
        lock.withLock {
            completedCount += 1
            write(sequencer.resolve(index: index, frame: image))
            return completedCount
        }
    }

    func finish(frameCount: Int) {
        lock.withLock {
            write(sequencer.finish(frameCount: frameCount))
        }
    }

    private func write(_ outputs: [GIFFrameSequencer<CGImage>.Output]) {
        for output in outputs {
            let props: [String: Any] = [
                kCGImagePropertyGIFDictionary as String: [
                    kCGImagePropertyGIFDelayTime as String: output.delay,
                    kCGImagePropertyGIFUnclampedDelayTime as String: output.delay
                ]
            ]
            CGImageDestinationAddImage(destination, output.frame, props as CFDictionary)
            _writtenFrames += 1
        }
    }
}

@MainActor
final class GIFConverter {
    nonisolated struct Options {
        var fps: Int = 15
        var maxWidth: CGFloat = 960
        var loopCount: Int = 0
        static let `default` = Options()
    }

    static func convert(
        videoURL: URL,
        options: Options = .default,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws -> URL {
        let asset = AVURLAsset(url: videoURL)
        let duration = try await asset.load(.duration)
        let durationSeconds = CMTimeGetSeconds(duration)
        guard durationSeconds > 0, durationSeconds.isFinite else {
            throw GIFConversionError.invalidVideo
        }

        let videoTrack = try? await asset.loadTracks(withMediaType: .video).first
        let naturalSize: CGSize
        if let track = videoTrack {
            naturalSize = (try? await track.load(.naturalSize)) ?? CGSize(width: 640, height: 480)
        } else {
            naturalSize = CGSize(width: 640, height: 480)
        }

        let scale = min(1.0, options.maxWidth / max(1, naturalSize.width))
        let outW = max(2, Int((naturalSize.width * scale).rounded()))
        let outH = max(2, Int((naturalSize.height * scale).rounded()))
        let totalFrames = max(1, Int(ceil(durationSeconds * Double(options.fps))))

        var frameTimes: [NSValue] = []
        frameTimes.reserveCapacity(totalFrames)
        for i in 0..<totalFrames {
            let t = CMTime(seconds: Double(i) / Double(options.fps), preferredTimescale: 9600)
            frameTimes.append(NSValue(time: t))
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: outW, height: outH)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.02, preferredTimescale: 9600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.02, preferredTimescale: 9600)

        let gifURL = videoURL.deletingPathExtension().appendingPathExtension("gif")
        try? FileManager.default.removeItem(at: gifURL)

        guard let destination = CGImageDestinationCreateWithURL(
            gifURL as CFURL,
            UTType.gif.identifier as CFString,
            totalFrames,
            nil
        ) else {
            throw GIFConversionError.destinationCreationFailed
        }

        let gifProperties: [String: Any] = [
            kCGImagePropertyGIFDictionary as String: [
                kCGImagePropertyGIFLoopCount as String: options.loopCount,
                kCGImagePropertyGIFHasGlobalColorMap as String: true
            ]
        ]
        CGImageDestinationSetProperties(destination, gifProperties as CFDictionary)

        let writer = GIFFrameWriter(
            destination: destination,
            sequencer: GIFFrameSequencer(frameDelay: 1.0 / Double(options.fps))
        )
        let expectedCount = frameTimes.count
        let targetFPS = Double(options.fps)

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            generator.generateCGImagesAsynchronously(forTimes: frameTimes) { requestedTime, image, _, result, _ in
                let idx = Int(round(CMTimeGetSeconds(requestedTime) * targetFPS))
                let done = writer.resolve(index: idx, image: result == .succeeded ? image : nil)
                let progress = Double(done) / Double(expectedCount)
                Task { @MainActor in
                    onProgress(progress * 0.98)
                }
                if done == expectedCount {
                    writer.finish(frameCount: expectedCount)
                    cont.resume()
                }
            }
        }

        guard writer.writtenFrames > 0 else {
            try? FileManager.default.removeItem(at: gifURL)
            throw GIFConversionError.noFrames
        }
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: gifURL)
            throw GIFConversionError.finalizationFailed
        }
        onProgress(1.0)
        return gifURL
    }
}
