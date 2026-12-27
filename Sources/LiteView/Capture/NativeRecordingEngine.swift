//
//  NativeRecordingEngine.swift
//  LiteView
//
//  Full Snapzy-grade Screen Recording Coordinator & UI adapted from Snapzy
//  (BSD 3-Clause, Copyright (c) 2026 Trong Duong Duc), enhanced with LiteView's
//  native live annotation engine and macOS 27.3 crash-proof NSHostingView containers.
//

import AppKit
import AVFoundation
import Combine
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import SwiftUI

enum RecordingSessionState: Equatable {
    case idle
    case preparing
    case countdown(Int)
    case recording
    case paused
    case finalizing
}

enum RecordingTarget {
    case region(appKitRect: CGRect, displayID: CGDirectDisplayID)
    case window(WindowCaptureTarget)
    case display(CGDirectDisplayID, frameAppKit: CGRect)

    var captureMode: RecordingCaptureMode {
        switch self {
        case .region: return .area
        case .display: return .fullscreen
        case .window: return .application
        }
    }

    var appKitRect: CGRect {
        switch self {
        case .region(let r, _): return r
        case .window(let w): return w.frameAppKit
        case .display(_, let frame): return frame
        }
    }

    var displayID: CGDirectDisplayID {
        switch self {
        case .region(_, let did): return did
        case .window(let w): return w.displayID
        case .display(let did, _): return did
        }
    }
}

@MainActor
final class NativeRecordingCoordinator: NSObject, ObservableObject {
    static let shared = NativeRecordingCoordinator()

    @Published private(set) var state: RecordingSessionState = .idle
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var usesNativeRecordingOutput: Bool = false
    @Published private(set) var captureMode: RecordingCaptureMode = .area
    @Published private(set) var isAnnotationToolbarVisible: Bool = false
    @Published private(set) var selectedTargetRect: CGRect = .zero
    @Published private(set) var selectedWindowTitle: String = ""

    let audioLevelMeter = RecordingAudioLevelMeter()
    let liveAnnotationState = RecordingLiveAnnotationState()

    var isActive: Bool {
        switch state {
        case .idle, .preparing: return false
        case .countdown, .recording, .paused, .finalizing: return true
        }
    }

    var isPreRecordActive: Bool {
        state == .preparing
    }

    var isBusyOrPreparing: Bool {
        state != .idle
    }

    var onRecordingCompleted: ((URL, CGFloat) -> Void)?
    var onRecordingError: ((String) -> Void)?
    var onQuickScreenshot: ((CGImage, CGFloat, CaptureContext) -> Void)?

    // Active session target & capture stream
    private var activeTarget: RecordingTarget?
    private var activeOutputURL: URL?
    private var activeFinalDestinationURL: URL?
    private var activeOutputMode: RecordingOutputMode = .video
    private var activeScaleFactor: CGFloat = 2.0
    private var activeOutputPixelSize: CGSize = .zero

    private var stream: SCStream?
    private var cachedShareableContent: SCShareableContent?
    private var exceptedWindowIDs: Set<CGWindowID> = []
    private var activeSystemAudio: Bool = false
    private var activeMicrophone: Bool = false

    // Media queues & pipeline (Snapzy architecture)
    private let videoProcessingQueue = DispatchQueue(label: "com.nolin.LiteView.rec.video", qos: .userInteractive)
    private let audioProcessingQueue = DispatchQueue(label: "com.nolin.LiteView.rec.audio", qos: .userInitiated)
    private nonisolated let recordingSession = RecordingSession()
    private var microphoneCapturer: MicrophoneAudioCapturer?
    private var mouseTracker: RecordingMouseTracker?

    // Elapsed clock (pauses accurately with RecordingPauseTimeline)
    private var timerTask: Task<Void, Never>?
    private var activeRecordingSeconds: TimeInterval = 0
    private var segmentStartDate: Date?

    // Floating UI Windows & Services (all NSHostingViews safely wrapped with sizingOptions = [])
    private var toolbarWindow: RecordingToolbarWindow?
    private var regionOverlays: [RecordingRegionOverlayWindow] = []
    private var countdownWindow: RecordingCountdownWindow?
    private var cameraOverlayWindow: RecordingCameraOverlayWindow?
    private var clickHighlightService: MouseClickHighlightService?
    private var clickHighlightWindow: MouseClickHighlightWindow?
    private var keystrokeService: KeystrokeMonitorService?
    private var keystrokeWindow: KeystrokeOverlayWindow?
    private var liveAnnotationOverlayWindow: RecordingLiveAnnotationOverlayWindow?
    private var liveAnnotationToolbarWindow: RecordingLiveAnnotationToolbarWindow?

    private var prefsCancellables = Set<AnyCancellable>()
    private var originSaveWorkItem: DispatchWorkItem?
    private var isShowingDiscardAlert = false
    private var preRecordCancelLocalEscMonitor: Any?
    private var preRecordCancelGlobalEscMonitor: Any?

    private override init() {
        super.init()
        observePreferences()
    }

    private func observePreferences() {
        let prefs = CapturePreferences.shared

        prefs.$recordingDimNonSelectedArea
            .receive(on: RunLoop.main)
            .sink { [weak self] dim in
                guard let self else { return }
                for overlay in self.regionOverlays {
                    overlay.setDimEnabled(dim)
                }
            }
            .store(in: &prefsCancellables)

        prefs.$recordingHoverBarVisible
            .receive(on: RunLoop.main)
            .sink { [weak self] visible in
                guard let self, self.state == .recording || self.state == .paused else { return }
                if visible {
                    self.toolbarWindow?.orderFrontRegardless()
                    if self.isAnnotationToolbarVisible {
                        self.liveAnnotationToolbarWindow?.orderFrontRegardless()
                    }
                } else {
                    self.toolbarWindow?.orderOut(nil)
                    self.liveAnnotationToolbarWindow?.orderOut(nil)
                }
            }
            .store(in: &prefsCancellables)

        prefs.$recordingCameraOverlay
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in
                guard let self, self.state == .preparing || self.state == .recording || self.state == .paused else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if enabled {
                        await self.ensureCameraOverlayShown()
                    } else {
                        self.closeCameraOverlay()
                    }
                }
            }
            .store(in: &prefsCancellables)

        prefs.$recordingCameraShape
            .combineLatest(prefs.$recordingCameraSize, prefs.$recordingCameraMirrored)
            .receive(on: RunLoop.main)
            .sink { [weak self] shape, size, mirrored in
                guard let self, let cam = self.cameraOverlayWindow else { return }
                cam.updateShape(shape)
                cam.updateSize(size)
                cam.setMirrored(mirrored)
            }
            .store(in: &prefsCancellables)

        prefs.$recordingCameraDeviceID
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.cameraOverlayWindow != nil else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.closeCameraOverlay()
                    if CapturePreferences.shared.recordingCameraOverlay {
                        await self.ensureCameraOverlayShown()
                    }
                }
            }
            .store(in: &prefsCancellables)
    }

    // MARK: - Pre-Record Setup Session (Snapzy Toolbar + Region Overlays)

    func showPreRecordSession(target: RecordingTarget) {
        if isActive { return }
        closePreRecordOverlaysOnly()

        activeTarget = target
        captureMode = target.captureMode
        selectedTargetRect = target.appKitRect
        if case .window(let w) = target {
            selectedWindowTitle = w.title.isEmpty ? w.ownerName : "\(w.ownerName) · \(w.title)"
        } else {
            selectedWindowTitle = ""
        }
        state = .preparing

        if case .region(let rect, _) = target, CapturePreferences.shared.recordingRememberLastArea {
            CapturePreferences.shared.saveLastRecordingAreaRect(rect)
        }

        presentRegionOverlays(for: target.appKitRect, interactive: target.captureMode == .area)
        presentOrUpdateToolbarWindow(near: target.appKitRect, isRecordingBar: false)
        installPreRecordOrCountdownEscMonitors()

        if CapturePreferences.shared.recordingCameraOverlay {
            Task { @MainActor [weak self] in
                await self?.ensureCameraOverlayShown()
            }
        }
    }

    func switchPreRecordMode(to mode: RecordingCaptureMode) {
        guard state == .preparing else { return }
        switch mode {
        case .fullscreen:
            let did = activeTarget?.displayID ?? CaptureGeometry.displayIDAtMouse()
            let screen = CaptureGeometry.screen(for: did) ?? NSScreen.main ?? NSScreen.screens.first
            let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
            showPreRecordSession(target: .display(did, frameAppKit: frame))

        case .area:
            let screen = CaptureGeometry.screen(for: activeTarget?.displayID ?? CaptureGeometry.displayIDAtMouse())
                ?? NSScreen.main ?? NSScreen.screens.first
            let vf = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
            let saved = CapturePreferences.shared.loadLastRecordingAreaRect()
            let rect: CGRect
            if let saved, saved.width >= 100, saved.height >= 100,
               NSScreen.screens.contains(where: { $0.frame.intersects(saved) }) {
                rect = saved
            } else {
                let w = min(960, vf.width * 0.65)
                let h = min(600, vf.height * 0.65)
                rect = CGRect(x: vf.midX - w * 0.5, y: vf.midY - h * 0.5, width: w, height: h)
            }
            let did = CaptureGeometry.screenContaining(appKitRect: rect)?.cgDisplayID ?? CaptureGeometry.displayIDAtMouse()
            showPreRecordSession(target: .region(appKitRect: rect, displayID: did))

        case .application:
            cancelPreRecord()
            CaptureWorkflowCoordinator.shared.startRecordingSelection(windowFirst: true, bypassRememberedArea: true)
        }
    }

    func cancelPreRecord() {
        guard state == .preparing else { return }
        removePreRecordOrCountdownEscMonitors()
        closeCameraOverlay()
        closePreRecordOverlaysOnly()
        toolbarWindow?.close()
        toolbarWindow = nil
        activeTarget = nil
        state = .idle
    }

    private func installPreRecordOrCountdownEscMonitors() {
        removePreRecordOrCountdownEscMonitors()
        preRecordCancelLocalEscMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                switch self.state {
                case .preparing:
                    self.cancelPreRecord()
                    return true
                case .countdown:
                    self.discardRecording()
                    return true
                default:
                    return false
                }
            }
            return handled ? nil : event
        }
        preRecordCancelGlobalEscMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch self.state {
                case .preparing:
                    self.cancelPreRecord()
                case .countdown:
                    self.discardRecording()
                default:
                    break
                }
            }
        }
    }

    private func removePreRecordOrCountdownEscMonitors() {
        if let m = preRecordCancelLocalEscMonitor {
            NSEvent.removeMonitor(m)
            preRecordCancelLocalEscMonitor = nil
        }
        if let m = preRecordCancelGlobalEscMonitor {
            NSEvent.removeMonitor(m)
            preRecordCancelGlobalEscMonitor = nil
        }
    }

    func performQuickScreenshotFromToolbar() {
        guard state == .preparing, let target = activeTarget else { return }
        let prefs = CapturePreferences.shared
        let capturedTarget = target
        cancelPreRecord()

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard let self else { return }
            do {
                switch capturedTarget {
                case .region(let appKitRect, _):
                    let res = try await NativeCaptureEngine.shared.captureAreaLive(
                        appKitRect: appKitRect,
                        showsCursor: prefs.showCursorInScreenshot
                    )
                    let ctx = CaptureContext.fromFrontmostApp(pixelWidth: res.image.width, pixelHeight: res.image.height)
                    self.onQuickScreenshot?(res.image, res.scaleFactor, ctx)

                case .window(let win):
                    let res = try await NativeCaptureEngine.shared.captureWindow(
                        target: win,
                        includeShadow: prefs.includeWindowShadow,
                        showsCursor: prefs.showCursorInScreenshot
                    )
                    let ctx = CaptureContext.fromTarget(win, pixelWidth: res.image.width, pixelHeight: res.image.height)
                    self.onQuickScreenshot?(res.image, res.scaleFactor, ctx)

                case .display(let did, _):
                    guard let screen = CaptureGeometry.screen(for: did) ?? NSScreen.main ?? NSScreen.screens.first else { return }
                    let res = try await NativeCaptureEngine.shared.captureDisplayImage(
                        screen: screen,
                        showsCursor: prefs.showCursorInScreenshot,
                        includeOwnApp: prefs.includeOwnAppInCapture
                    )
                    let ctx = CaptureContext.fromFrontmostApp(pixelWidth: res.image.width, pixelHeight: res.image.height)
                    self.onQuickScreenshot?(res.image, res.scaleFactor, ctx)
                }
            } catch {
                CapturePermissionHelper.handleCaptureError(error, prefix: "快捷截图失败", showToast: self.onRecordingError)
            }
        }
    }

    func startRecordingFromToolbar() {
        guard state == .preparing, let target = activeTarget else { return }
        startRecording(target: target)
    }

    // MARK: - Active Recording Lifecycle

    func startRecording(target: RecordingTarget) {
        if isActive { return }

        let prefs = CapturePreferences.shared
        if prefs.recordingRememberLastArea, case .region(let rect, _) = target {
            prefs.saveLastRecordingAreaRect(rect)
        }

        activeTarget = target
        captureMode = target.captureMode
        selectedTargetRect = target.appKitRect
        activeOutputMode = prefs.recordingOutputMode
        elapsedSeconds = 0
        activeRecordingSeconds = 0
        segmentStartDate = nil
        usesNativeRecordingOutput = false
        liveAnnotationState.resetSession()
        isAnnotationToolbarVisible = false
        audioLevelMeter.reset()

        // Lock region overlay to non-interactive border during recording
        presentRegionOverlays(for: target.appKitRect, interactive: false)

        let countdown = max(0, prefs.recordingCountdownSeconds)
        state = countdown > 0 ? .countdown(countdown) : .recording
        if countdown > 0 {
            installPreRecordOrCountdownEscMonitors()
        } else {
            removePreRecordOrCountdownEscMonitors()
        }

        Task { @MainActor [weak self] in
            guard let self else { return }

            let wantMic = prefs.recordingMicrophone && (self.activeOutputMode == .video)
            if wantMic {
                _ = await CapturePermissionHelper.ensureMicrophoneAccessIfNeeded()
            }
            if prefs.recordingShowKeystrokes && !CapturePermissionHelper.hasGlobalKeystrokeAccess {
                _ = CapturePermissionHelper.requestKeystrokeAccessIfNeeded(showGuideAlert: true)
            }
            if prefs.recordingCameraOverlay {
                await self.ensureCameraOverlayShown()
            } else {
                self.closeCameraOverlay()
            }

            if countdown > 0 {
                self.toolbarWindow?.orderOut(nil)
                for sec in stride(from: countdown, through: 1, by: -1) {
                    guard case .countdown = self.state else {
                        self.removePreRecordOrCountdownEscMonitors()
                        self.closeCountdownWindow()
                        return
                    }
                    self.state = .countdown(sec)
                    self.showCountdownNumber(sec, in: target.appKitRect)
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
                self.removePreRecordOrCountdownEscMonitors()
                self.closeCountdownWindow()
                guard case .countdown = self.state else { return }
            }

            await self.beginCaptureSession()
        }
    }

    func togglePauseResume() {
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
        if state == .recording {
            recordingSession.pause(atHostTime: hostNow)
            audioLevelMeter.freeze()
            mouseTracker?.pause()
            if let segStart = segmentStartDate {
                activeRecordingSeconds += Date().timeIntervalSince(segStart)
                segmentStartDate = nil
            }
            elapsedSeconds = activeRecordingSeconds
            state = .paused
        } else if state == .paused {
            _ = recordingSession.resume(atHostTime: hostNow)
            audioLevelMeter.unfreeze()
            mouseTracker?.resume()
            segmentStartDate = Date()
            state = .recording
        }
    }

    func toggleLiveAnnotation() {
        guard state == .recording || state == .paused else { return }
        if isAnnotationToolbarVisible {
            isAnnotationToolbarVisible = false
            liveAnnotationState.isEnabled = false
            liveAnnotationToolbarWindow?.orderOut(nil)
            liveAnnotationOverlayWindow?.syncInteractivity()
        } else {
            ensureLiveAnnotationWindows()
            isAnnotationToolbarVisible = true
            liveAnnotationState.isEnabled = true
            if liveAnnotationState.activeTool == .select {
                liveAnnotationState.activeTool = .arrow
            }
            if let barFrame = toolbarWindow?.frame {
                liveAnnotationToolbarWindow?.positionRelative(to: barFrame)
            }
            liveAnnotationOverlayWindow?.orderFrontRegardless()
            liveAnnotationOverlayWindow?.syncInteractivity()
            liveAnnotationToolbarWindow?.orderFrontRegardless()
            if let annWin = liveAnnotationOverlayWindow {
                let wid = CGWindowID(annWin.windowNumber)
                if !exceptedWindowIDs.contains(wid) {
                    exceptedWindowIDs.insert(wid)
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 40_000_000)
                        await self?.refreshActiveStreamFilterForNewOverlay()
                    }
                }
            }
        }
    }

    func restartRecording() {
        guard let target = activeTarget, state == .recording || state == .paused else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.abortAndCleanup(deleteOutput: true)
            self.startRecording(target: target)
        }
    }

    func discardRecording() {
        guard state == .recording || state == .paused else {
            if case .countdown = state {
                Task { @MainActor [weak self] in
                    await self?.abortAndCleanup(deleteOutput: true)
                }
            }
            return
        }

        // Snapzy safeguard: confirm discard if recording >= 3 seconds, auto-pausing during alert
        if elapsedSeconds >= 3.0, !isShowingDiscardAlert {
            isShowingDiscardAlert = true
            let wasRecording = (state == .recording)
            if wasRecording { togglePauseResume() }

            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "放弃当前录制？"
            alert.informativeText = "已录制 \(Self.formatDuration(elapsedSeconds))，放弃后视频不会被保存。"
            alert.addButton(withTitle: "继续录制")
            alert.addButton(withTitle: "放弃录制")
            NSApp.activate(ignoringOtherApps: true)
            let resp = alert.runModal()
            isShowingDiscardAlert = false

            if resp == .alertSecondButtonReturn {
                Task { @MainActor [weak self] in
                    await self?.abortAndCleanup(deleteOutput: true)
                }
            } else if wasRecording && state == .paused {
                togglePauseResume()
            }
            return
        }

        Task { @MainActor [weak self] in
            await self?.abortAndCleanup(deleteOutput: true)
        }
    }

    func stopRecording() {
        guard state == .recording || state == .paused else { return }
        state = .finalizing

        let outputMode = activeOutputMode
        let scale = activeScaleFactor
        let pixelSize = activeOutputPixelSize
        let tracker = mouseTracker
        mouseTracker = nil

        Task { @MainActor [weak self] in
            guard let self else { return }
            let completedURL = await self.finalizeSession()
            self.cleanupAllResourcesAndResetState()

            guard let videoURL = completedURL else { return }

            if outputMode == .gif {
                await self.convertAndDeliverGIF(from: videoURL, scale: scale)
            } else {
                if let tracker {
                    tracker.stopAndSaveSidecar(for: videoURL, outputPixelSize: pixelSize)
                }
                self.onRecordingCompleted?(videoURL, scale)
            }
        }
    }

    func stopFromStatusItem() {
        if state == .recording || state == .paused {
            stopRecording()
        } else if case .countdown = state {
            discardRecording()
        } else if state == .preparing {
            cancelPreRecord()
        }
    }

    // MARK: - App Termination Contract

    func finishRecordingForTermination(completion: @escaping @MainActor () -> Void) {
        switch state {
        case .recording, .paused:
            state = .finalizing
            let outputMode = activeOutputMode
            let scale = activeScaleFactor
            let pixelSize = activeOutputPixelSize
            let tracker = mouseTracker
            mouseTracker = nil

            Task { @MainActor [weak self] in
                guard let self else {
                    completion()
                    return
                }
                let completedURL = await self.finalizeSession()
                self.cleanupAllResourcesAndResetState()

                if let videoURL = completedURL {
                    if outputMode == .gif {
                        await self.convertAndDeliverGIF(from: videoURL, scale: scale)
                    } else {
                        if let tracker {
                            tracker.stopAndSaveSidecar(for: videoURL, outputPixelSize: pixelSize)
                        }
                        self.onRecordingCompleted?(videoURL, scale)
                    }
                }
                completion()
            }

        case .finalizing:
            Task { @MainActor [weak self] in
                let deadline = Date().addingTimeInterval(8.0)
                while let self, self.state == .finalizing, Date() < deadline {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                completion()
            }

        case .countdown, .preparing:
            discardActiveRecording()
            completion()

        case .idle:
            completion()
        }
    }

    func discardActiveRecording() {
        switch state {
        case .preparing:
            cancelPreRecord()
        case .countdown, .recording, .paused:
            removePreRecordOrCountdownEscMonitors()
            timerTask?.cancel()
            timerTask = nil
            recordingSession.isCapturing = false
            recordingSession.setOnFirstVideoFrame(nil)
            microphoneCapturer?.stop()
            microphoneCapturer = nil
            mouseTracker?.reset()
            mouseTracker = nil
            let currentStream = stream
            stream = nil
            if let currentStream {
                Task.detached { try? await currentStream.stopCapture() }
            }
            recordingSession.cancelWriting()
            if let url = activeOutputURL {
                try? FileManager.default.removeItem(at: url)
            }
            cleanupAllResourcesAndResetState()
        case .finalizing, .idle:
            break
        }
    }

    // MARK: - Stream, Writer & Overlays Setup

    private func beginCaptureSession() async {
        guard let target = activeTarget else {
            cleanupAllResourcesAndResetState()
            return
        }

        let prefs = CapturePreferences.shared
        let isGIF = (activeOutputMode == .gif)
        let format = isGIF ? RecordingContainerFormat.mp4 : prefs.recordingFormat
        let ext = format.fileExtension

        // 始终先写入本地临时 SSD 文件，结束并封装 moov 后再移入用户导出目录（避免 OneDrive / iCloud 云盘同步锁导致 AVAssetWriter 写入失败）
        let tempStagingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("liteview-rec-\(UUID().uuidString).\(ext)")
        activeOutputURL = tempStagingURL
        if isGIF {
            activeFinalDestinationURL = nil
        } else {
            activeFinalDestinationURL = prefs.makeOutputURL(
                kind: .recording,
                ext: ext,
                context: recordingContext(for: target)
            )
        }
        try? FileManager.default.removeItem(at: tempStagingURL)

        activeSystemAudio = !isGIF && prefs.recordingSystemAudio
        activeMicrophone = !isGIF && prefs.recordingMicrophone
            && (AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)

        do {
            // 先创建所有需要录入画面的覆盖层窗口，再抓取 SCShareableContent，确保其 windowID 存在于 content.windows 中
            exceptedWindowIDs.removeAll()
            if let cam = cameraOverlayWindow {
                exceptedWindowIDs.insert(cam.overlayWindowID)
            }

            if prefs.recordingHighlightClicks {
                installClickHighlight(recordingRect: target.appKitRect)
                if let wid = clickHighlightWindow?.overlayWindowID {
                    exceptedWindowIDs.insert(wid)
                }
            }
            if prefs.recordingShowKeystrokes {
                installKeystrokes(recordingRect: target.appKitRect)
                if let wid = keystrokeWindow?.overlayWindowID {
                    exceptedWindowIDs.insert(wid)
                }
            }

            // 仅在实时标注已开启时纳入其窗口，避免窗口录屏被提前强制降级为静态 sourceRect
            if let annWin = liveAnnotationOverlayWindow {
                exceptedWindowIDs.insert(CGWindowID(annWin.windowNumber))
            }

            // 等待 WindowServer 将新建覆盖层窗口提交上屏，再抓取 SCShareableContent，避免漏录标注/点击波纹/按键 HUD
            clickHighlightWindow?.displayIfNeeded()
            keystrokeWindow?.displayIfNeeded()
            liveAnnotationOverlayWindow?.displayIfNeeded()
            if !exceptedWindowIDs.isEmpty {
                try? await Task.sleep(nanoseconds: 60_000_000)
            }

            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            cachedShareableContent = content

            let setup = try buildStreamFilterAndConfig(
                target: target,
                content: content,
                prefs: prefs,
                captureSystemAudio: activeSystemAudio
            )
            activeScaleFactor = setup.scaleFactor
            activeOutputPixelSize = CGSize(width: setup.widthPx, height: setup.heightPx)

            try setupAssetWriterSession(
                outputURL: tempStagingURL,
                width: setup.widthPx,
                height: setup.heightPx,
                fps: isGIF ? min(prefs.recordingFPS, 30) : prefs.recordingFPS,
                format: format,
                quality: prefs.recordingQuality,
                systemAudio: activeSystemAudio,
                microphone: activeMicrophone
            )

            let newStream = SCStream(filter: setup.filter, configuration: setup.config, delegate: self)
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoProcessingQueue)
            if activeSystemAudio {
                try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioProcessingQueue)
            }

            stream = newStream
            recordingSession.isCapturing = true
            recordingSession.setOnFirstVideoFrame { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.segmentStartDate == nil, self.state == .recording else { return }
                    self.segmentStartDate = Date()
                }
            }

            try await newStream.startCapture()

            if activeMicrophone {
                let micID = RecordingMicrophoneDeviceProvider.preferredCaptureDeviceID(prefs.recordingMicrophoneDeviceID)
                let capturer = MicrophoneAudioCapturer(preferredDeviceID: micID)
                capturer.delegate = self
                capturer.start()
                microphoneCapturer = capturer
            }

            if prefs.recordingStudioMode && !isGIF {
                let tracker = RecordingMouseTracker(recordingRect: target.appKitRect, fps: prefs.recordingFPS)
                tracker.start()
                mouseTracker = tracker
            }

            // Show floating recording status bar (respecting recordingHoverBarVisible)
            presentOrUpdateToolbarWindow(near: target.appKitRect, isRecordingBar: true)
            if !prefs.recordingHoverBarVisible {
                toolbarWindow?.orderOut(nil)
            }

            // Keep crisp non-interactive dashed region outline if region mode
            if target.captureMode == .area {
                for ov in regionOverlays {
                    ov.setInteractionEnabled(false)
                    ov.showBorder()
                }
            } else {
                closePreRecordOverlaysOnly()
            }

            state = .recording
            segmentStartDate = Date()
            startElapsedTimer()
        } catch {
            let capturedErr = error
            await abortAndCleanup(deleteOutput: true)
            CapturePermissionHelper.handleCaptureError(
                capturedErr,
                prefix: "无法启动录屏",
                showToast: onRecordingError
            )
        }
    }

    private func buildStreamFilterAndConfig(
        target: RecordingTarget,
        content: SCShareableContent,
        prefs: CapturePreferences,
        captureSystemAudio: Bool
    ) throws -> (filter: SCContentFilter, config: SCStreamConfiguration, widthPx: Int, heightPx: Int, scaleFactor: CGFloat) {
        let config = SCStreamConfiguration()
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let effectiveFPS = (activeOutputMode == .gif) ? min(prefs.recordingFPS, 30) : prefs.recordingFPS
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(15, effectiveFPS)))
        config.queueDepth = effectiveFPS >= 60 ? 8 : 5
        config.showsCursor = prefs.recordingShowCursor
        config.captureResolution = .best
        config.capturesAudio = captureSystemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48000
        config.channelCount = 2
        // Microphone is captured independently via MicrophoneAudioCapturer (48 kHz LPCM) for reliable dual-track mixdown
        config.captureMicrophone = false

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let selfApps = content.applications.filter { $0.processID == ownPID }
        let excludedApps = prefs.includeOwnAppInRecording ? [] : selfApps
        let exceptedSCWindows = content.windows.filter { exceptedWindowIDs.contains($0.windowID) }
        let desktopHidden = NativeCaptureEngine.desktopDecorationWindows(in: content)

        switch target {
        case .display(let did, let frameAppKit):
            guard let scDisplay = content.displays.first(where: { $0.displayID == did }) ?? content.displays.first else {
                throw NSError(domain: "LiteView.Rec", code: -1, userInfo: [NSLocalizedDescriptionKey: "未找到显示器"])
            }
            let scale = max(CaptureGeometry.screen(for: did)?.backingScaleFactor ?? 2.0, 1.0)
            let nativeW = evenDim(Int((frameAppKit.width * scale).rounded()))
            let nativeH = evenDim(Int((frameAppKit.height * scale).rounded()))
            let compat = RecordingVideoCompatibilityLimiter.clampedOutputSize(
                width: nativeW, height: nativeH, resolution: prefs.recordingMaxResolution, fps: effectiveFPS
            )
            config.width = compat.width
            config.height = compat.height
            config.scalesToFit = (compat.width != nativeW || compat.height != nativeH)

            let filter = makeDisplayFilter(
                display: scDisplay,
                content: content,
                excludedApps: excludedApps,
                desktopHidden: desktopHidden,
                exceptedWindows: exceptedSCWindows
            )
            return (filter, config, compat.width, compat.height, scale)

        case .region(let appKitRect, let did):
            let resolvedScreen = CaptureGeometry.screen(for: did)
                ?? CaptureGeometry.screenContaining(appKitRect: appKitRect)
                ?? NSScreen.main
            let resolvedDid = resolvedScreen?.cgDisplayID ?? did
            guard let scDisplay = content.displays.first(where: { $0.displayID == resolvedDid }) ?? content.displays.first else {
                throw NSError(domain: "LiteView.Rec", code: -2, userInfo: [NSLocalizedDescriptionKey: "未找到选区所在显示器"])
            }
            let scale = max(resolvedScreen?.backingScaleFactor ?? 2.0, 1.0)
            let displayFrame = resolvedScreen?.frame ?? CGRect(x: 0, y: 0, width: CGFloat(scDisplay.width), height: CGFloat(scDisplay.height))
            let clipped = appKitRect.intersection(displayFrame)
            let targetRect = clipped.isNull ? appKitRect : clipped
            let sourceRect = CGRect(
                x: max(0, targetRect.minX - displayFrame.minX),
                y: max(0, displayFrame.maxY - targetRect.maxY),
                width: max(16, targetRect.width),
                height: max(16, targetRect.height)
            )
            config.sourceRect = sourceRect

            let nativeW = evenDim(Int((sourceRect.width * scale).rounded()))
            let nativeH = evenDim(Int((sourceRect.height * scale).rounded()))
            let compat = RecordingVideoCompatibilityLimiter.clampedOutputSize(
                width: nativeW, height: nativeH, resolution: prefs.recordingMaxResolution, fps: effectiveFPS
            )
            config.width = compat.width
            config.height = compat.height
            config.scalesToFit = true

            let filter = makeDisplayFilter(
                display: scDisplay,
                content: content,
                excludedApps: excludedApps,
                desktopHidden: desktopHidden,
                exceptedWindows: exceptedSCWindows
            )
            return (filter, config, compat.width, compat.height, scale)

        case .window(let winTarget):
            guard let scWin = content.windows.first(where: { $0.windowID == winTarget.windowID }) else {
                throw NSError(domain: "LiteView.Rec", code: -3, userInfo: [NSLocalizedDescriptionKey: "目标窗口已关闭或不可用"])
            }
            let screen = CaptureGeometry.screen(for: winTarget.displayID) ?? NSScreen.main
            let scale = max(screen?.backingScaleFactor ?? 2.0, 1.0)
            let nativeW = evenDim(Int((scWin.frame.width * scale).rounded()))
            let nativeH = evenDim(Int((scWin.frame.height * scale).rounded()))
            let compat = RecordingVideoCompatibilityLimiter.clampedOutputSize(
                width: nativeW, height: nativeH, resolution: prefs.recordingMaxResolution, fps: effectiveFPS
            )
            config.width = compat.width
            config.height = compat.height
            config.scalesToFit = true

            // Snapzy pattern: include target window + excepted overlay windows on its display if overlays exist
            let filter: SCContentFilter
            if !exceptedSCWindows.isEmpty,
               let scDisplay = content.displays.first(where: { $0.displayID == winTarget.displayID }) ?? content.displays.first {
                var included = [scWin]
                included.append(contentsOf: exceptedSCWindows)
                let displayFrame = screen?.frame ?? CGRect(x: 0, y: 0, width: CGFloat(scDisplay.width), height: CGFloat(scDisplay.height))
                let clampedWin = winTarget.frameAppKit.intersection(displayFrame)
                let rectToUse = clampedWin.isEmpty ? displayFrame : clampedWin
                let localX = max(0, rectToUse.minX - displayFrame.minX)
                let localY = max(0, displayFrame.maxY - rectToUse.maxY)
                let sourceRect = CGRect(
                    x: localX,
                    y: localY,
                    width: max(16, min(displayFrame.width - localX, rectToUse.width)),
                    height: max(16, min(displayFrame.height - localY, rectToUse.height))
                )
                config.sourceRect = sourceRect
                filter = SCContentFilter(display: scDisplay, including: included)
            } else {
                filter = SCContentFilter(desktopIndependentWindow: scWin)
            }
            return (filter, config, compat.width, compat.height, scale)
        }
    }

    private func makeDisplayFilter(
        display: SCDisplay,
        content: SCShareableContent,
        excludedApps: [SCRunningApplication],
        desktopHidden: [SCWindow],
        exceptedWindows: [SCWindow]
    ) -> SCContentFilter {
        // 使用「排除具体非录制窗口」白名单模式（而非整进程排除 LiteView），
        // 确保实时标注、鼠标点击波纹、键盘按键 HUD 和摄像头画中画永远能被 ScreenCaptureKit 正常录入！
        let excludedPIDs = Set(excludedApps.map(\.processID))
        let hiddenIDs = Set(desktopHidden.map(\.windowID))
        let exceptedIDs = exceptedWindowIDs.union(exceptedWindows.map(\.windowID))

        var nonCapturedChromeIDs = Set<CGWindowID>()
        if let tb = toolbarWindow { nonCapturedChromeIDs.insert(CGWindowID(tb.windowNumber)) }
        if let annTb = liveAnnotationToolbarWindow { nonCapturedChromeIDs.insert(CGWindowID(annTb.windowNumber)) }
        if let cd = countdownWindow { nonCapturedChromeIDs.insert(CGWindowID(cd.windowNumber)) }
        for ov in regionOverlays { nonCapturedChromeIDs.insert(ov.overlayWindowID) }

        let excludedWins = content.windows.filter { w in
            if exceptedIDs.contains(w.windowID) { return false }
            if nonCapturedChromeIDs.contains(w.windowID) { return true }
            if hiddenIDs.contains(w.windowID) { return true }
            if let pid = w.owningApplication?.processID, excludedPIDs.contains(pid) { return true }
            return false
        }
        return SCContentFilter(display: display, excludingWindows: excludedWins)
    }

    private func setupAssetWriterSession(
        outputURL: URL,
        width: Int,
        height: Int,
        fps: Int,
        format: RecordingContainerFormat,
        quality: RecordingQualityPreset,
        systemAudio: Bool,
        microphone: Bool
    ) throws {
        recordingSession.reset()
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: format.avFileType)

        let codec = RecordingVideoEncodingSettings.preferredCodec(format: format, quality: quality)
        let bitrate = RecordingVideoEncodingSettings.calculatedBitrate(
            width: width, height: height, fps: fps, quality: quality, codec: codec
        )
        let videoSettings = RecordingVideoEncodingSettings.makeVideoSettings(
            width: width,
            height: height,
            fps: fps,
            quality: quality,
            codec: codec,
            bitrate: bitrate
        )
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(vInput) else {
            throw NSError(domain: "LiteView.Rec", code: -10, userInfo: [NSLocalizedDescriptionKey: "无法配置视频编码轨道"])
        }
        writer.add(vInput)

        let pbAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: pbAttrs
        )

        var aInput: AVAssetWriterInput?
        if systemAudio {
            let sysIn = AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingAudioEncodingSettings.makeSystemAudioSettings())
            sysIn.expectsMediaDataInRealTime = true
            if writer.canAdd(sysIn) {
                writer.add(sysIn)
                aInput = sysIn
            }
        }

        var mInput: AVAssetWriterInput?
        if microphone {
            let micIn = AVAssetWriterInput(mediaType: .audio, outputSettings: RecordingAudioEncodingSettings.makeMicrophoneAudioSettings())
            micIn.expectsMediaDataInRealTime = true
            if writer.canAdd(micIn) {
                writer.add(micIn)
                mInput = micIn
            }
        }

        guard writer.startWriting() else {
            let reason = writer.error?.localizedDescription ?? "无法启动 AVAssetWriter 写入"
            throw NSError(domain: "LiteView.Rec", code: -11, userInfo: [NSLocalizedDescriptionKey: reason])
        }

        recordingSession.assetWriter = writer
        recordingSession.videoInput = vInput
        recordingSession.pixelBufferAdaptor = adaptor
        recordingSession.audioInput = aInput
        recordingSession.microphoneInput = mInput
    }

    private func refreshActiveStreamFilterForNewOverlay() async {
        guard let stream, let target = activeTarget else { return }
        let prefs = CapturePreferences.shared
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            cachedShareableContent = content
            let setup = try buildStreamFilterAndConfig(
                target: target,
                content: content,
                prefs: prefs,
                captureSystemAudio: activeSystemAudio
            )
            try await stream.updateContentFilter(setup.filter)
        } catch {
            // Non-fatal: continue recording seamlessly
        }
    }

    // MARK: - Finalize & Cleanup

    private func finalizeSession() async -> URL? {
        timerTask?.cancel()
        timerTask = nil
        recordingSession.setOnFirstVideoFrame(nil)

        microphoneCapturer?.stop()
        microphoneCapturer = nil

        if let s = stream {
            try? await s.stopCapture()
            stream = nil
        }

        // Wait for any in-flight sample callbacks to finish draining on serial queues
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            videoProcessingQueue.async {
                self.audioProcessingQueue.async {
                    cont.resume()
                }
            }
        }

        // 若录制期间画面静止，补写一帧当前时刻尾帧，再安全结束所有轨道并完成封装
        let stopHostTime = CMClockGetTime(CMClockGetHostTimeClock())
        recordingSession.appendClosingFrameIfNeeded(atHostTime: stopHostTime)
        recordingSession.finishInputs()

        let wroteAny = recordingSession.hasAppendedFrames
        let finished = await recordingSession.finishWriting()
        let writerErr = recordingSession.lastErrorDescription
        let stagingURL = activeOutputURL
        let finalDestURL = activeFinalDestinationURL

        guard wroteAny, finished, let stagingURL,
              FileManager.default.fileExists(atPath: stagingURL.path) else {
            if let stagingURL { try? FileManager.default.removeItem(at: stagingURL) }
            if let writerErr, !writerErr.isEmpty {
                onRecordingError?("录屏保存失败：\(writerErr)")
            } else {
                onRecordingError?("录制时间过短或未捕获到有效画面")
            }
            return nil
        }

        // Snapzy compatibility pass: mix dual audio tracks into single stereo AAC-LC (lossless video passthrough)
        if activeSystemAudio && activeMicrophone {
            let fmt = (activeOutputMode == .gif) ? RecordingContainerFormat.mp4 : CapturePreferences.shared.recordingFormat
            await RecordingAudioCompatibilityExporter.normalizeIfNeeded(at: stagingURL, fileType: fmt.avFileType)
        }

        // GIF 模式直接把本地临时源视频交给 GIFConverter 处理
        guard let destURL = finalDestURL else {
            return stagingURL
        }

        // 将本地完整封装好的视频原子搬运到目标目录（兼容 OneDrive / iCloud 云盘）
        do {
            try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            do {
                try FileManager.default.moveItem(at: stagingURL, to: destURL)
            } catch {
                try FileManager.default.copyItem(at: stagingURL, to: destURL)
                try? FileManager.default.removeItem(at: stagingURL)
            }
            CapturePreferences.shared.recordCaptureHistoryURL(destURL)
            return destURL
        } catch {
            // 若云盘目录临时不可写，回退保留本地临时文件，绝不丢失录屏成果
            CapturePreferences.shared.recordCaptureHistoryURL(stagingURL)
            onRecordingError?("无法写入目标文件夹（\(error.localizedDescription)），已保存在临时目录")
            return stagingURL
        }
    }

    private func abortAndCleanup(deleteOutput: Bool) async {
        timerTask?.cancel()
        timerTask = nil
        recordingSession.isCapturing = false
        recordingSession.setOnFirstVideoFrame(nil)
        microphoneCapturer?.stop()
        microphoneCapturer = nil
        mouseTracker?.reset()
        mouseTracker = nil

        if let s = stream {
            try? await s.stopCapture()
            stream = nil
        }

        recordingSession.cancelWriting()
        if deleteOutput, let url = activeOutputURL {
            try? FileManager.default.removeItem(at: url)
        }
        cleanupAllResourcesAndResetState()
    }

    private func cleanupAllResourcesAndResetState() {
        removePreRecordOrCountdownEscMonitors()
        timerTask?.cancel()
        timerTask = nil
        closeCountdownWindow()
        closePreRecordOverlaysOnly()
        closeCameraOverlay()
        closeClickHighlight()
        closeKeystrokes()
        closeLiveAnnotationWindows()

        toolbarWindow?.close()
        toolbarWindow = nil

        audioLevelMeter.reset()
        liveAnnotationState.resetSession()
        isAnnotationToolbarVisible = false
        recordingSession.reset()
        exceptedWindowIDs.removeAll()
        cachedShareableContent = nil
        activeTarget = nil
        activeOutputURL = nil
        activeFinalDestinationURL = nil
        activeRecordingSeconds = 0
        segmentStartDate = nil
        elapsedSeconds = 0
        state = .idle
    }

    // MARK: - GIF Conversion & QuickAccess Progress Delivery (Snapzy Pattern)

    private func convertAndDeliverGIF(from tempVideoURL: URL, scale: CGFloat) async {
        let prefs = CapturePreferences.shared
        let meta = await QuickAccessManager.generateVideoThumbnail(url: tempVideoURL)
        let placeholderRecord = CaptureRecord(
            id: UUID(),
            kind: .screenshot,
            url: tempVideoURL,
            thumbnailCGImage: meta.cgImage,
            fullCGImage: nil,
            pixelWidth: meta.cgImage?.width ?? 960,
            pixelHeight: meta.cgImage?.height ?? 600,
            scaleFactor: scale,
            durationSeconds: meta.duration,
            colorSpaceName: "sRGB",
            capturedAt: Date()
        )
        let cardID = QuickAccessManager.shared.presentCapture(placeholderRecord)
        QuickAccessManager.shared.updateProcessingState(id: cardID, state: .processing(progress: 0.02))

        do {
            let gifTempURL = try await GIFConverter.convert(
                videoURL: tempVideoURL,
                options: GIFConverter.Options(fps: 15, maxWidth: 960, loopCount: 0),
                onProgress: { progress in
                    QuickAccessManager.shared.updateProcessingState(id: cardID, state: .processing(progress: progress))
                }
            )
            let destURL = prefs.makeOutputURL(kind: .recording, ext: "gif")
            try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destURL)
            do {
                try FileManager.default.moveItem(at: gifTempURL, to: destURL)
            } catch {
                try FileManager.default.copyItem(at: gifTempURL, to: destURL)
                try? FileManager.default.removeItem(at: gifTempURL)
            }
            prefs.recordCaptureHistoryURL(destURL)
            try? FileManager.default.removeItem(at: tempVideoURL)

            prefs.playShutterSoundIfEnabled()
            if prefs.isAfterCaptureEnabled(.copyFile, for: .recording) {
                let pb = NSPasteboard.general
                pb.clearContents()
                _ = pb.writeObjects([destURL as NSURL])
            }

            QuickAccessManager.shared.updateItemURL(
                id: cardID,
                newURL: destURL,
                newThumbnail: meta.cgImage,
                newKind: .screenshot
            )
            QuickAccessManager.shared.updateProcessingState(id: cardID, state: .idle)
            if !prefs.isAfterCaptureEnabled(.showQuickAccess, for: .recording) {
                QuickAccessManager.shared.dismissCard(id: cardID)
            }
        } catch {
            // 转换失败绝不删除原视频：优先转存到导出目录，失败则保留原 tempVideoURL 完整可用
            var preservedURL = tempVideoURL
            let fallbackExt = tempVideoURL.pathExtension.isEmpty ? "mp4" : tempVideoURL.pathExtension
            let salvageURL = prefs.makeOutputURL(kind: .recording, ext: fallbackExt)
            do {
                try FileManager.default.createDirectory(at: salvageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                do {
                    try FileManager.default.moveItem(at: tempVideoURL, to: salvageURL)
                } catch {
                    try FileManager.default.copyItem(at: tempVideoURL, to: salvageURL)
                    try? FileManager.default.removeItem(at: tempVideoURL)
                }
                preservedURL = salvageURL
            } catch {
                preservedURL = tempVideoURL
            }
            prefs.recordCaptureHistoryURL(preservedURL)
            QuickAccessManager.shared.updateItemURL(
                id: cardID,
                newURL: preservedURL,
                newThumbnail: meta.cgImage,
                newKind: .videoRecording
            )
            QuickAccessManager.shared.updateProcessingState(id: cardID, state: .failed)
            onRecordingError?("GIF 转换失败，已保留原视频：\(error.localizedDescription)")
        }
    }

    // MARK: - Overlay Windows Management

    private func presentRegionOverlays(for highlightRect: CGRect, interactive: Bool) {
        let dim = CapturePreferences.shared.recordingDimNonSelectedArea
        if regionOverlays.count == NSScreen.screens.count && !regionOverlays.isEmpty {
            for ov in regionOverlays {
                ov.updateHighlightRect(highlightRect)
                ov.setDimEnabled(dim)
                ov.setInteractionEnabled(interactive)
                ov.showBorder()
                ov.orderFrontRegardless()
            }
            return
        }

        closePreRecordOverlaysOnly()
        for screen in NSScreen.screens {
            let ov = RecordingRegionOverlayWindow(screen: screen, highlightRect: highlightRect)
            ov.interactionDelegate = self
            ov.setDimEnabled(dim)
            ov.setInteractionEnabled(interactive)
            ov.orderFrontRegardless()
            regionOverlays.append(ov)
        }
    }

    private func closePreRecordOverlaysOnly() {
        for ov in regionOverlays {
            ov.close()
        }
        regionOverlays.removeAll()
    }

    private func presentOrUpdateToolbarWindow(near rect: CGRect, isRecordingBar: Bool) {
        let existingFrame: NSRect? = {
            guard let existing = toolbarWindow, existing.frame.width > 10, existing.frame.height > 10 else {
                return nil
            }
            return existing.frame
        }()

        if toolbarWindow == nil {
            let win = RecordingToolbarWindow(
                coordinator: self,
                onFrameMoved: { [weak self] newOrigin in
                    self?.scheduleSaveHoverBarOrigin(newOrigin)
                    if let barFrame = self?.toolbarWindow?.frame, self?.isAnnotationToolbarVisible == true {
                        self?.liveAnnotationToolbarWindow?.positionRelative(to: barFrame)
                    }
                }
            )
            toolbarWindow = win
        }

        guard let win = toolbarWindow else { return }
        let desiredSize = isRecordingBar
            ? RecordingToolbarWindow.activeBarSize
            : RecordingToolbarWindow.preRecordBarSize

        let origin: NSPoint
        if isRecordingBar, let prev = existingFrame {
            // 从录制前工具栏切换到录制中控制栏时，保持原地居中锚定，绝不自动跳动到旧位置
            let anchored = NSPoint(
                x: (prev.midX - desiredSize.width * 0.5).rounded(),
                y: (prev.midY - desiredSize.height * 0.5).rounded()
            )
            origin = clampToolbarOrigin(anchored, size: desiredSize)
        } else if isRecordingBar, !CapturePreferences.shared.recordingHoverBarFrameOrigin.isEmpty {
            let saved = NSPointFromString(CapturePreferences.shared.recordingHoverBarFrameOrigin)
            origin = clampToolbarOrigin(saved, size: desiredSize)
        } else {
            origin = defaultToolbarOrigin(near: rect, size: desiredSize)
        }
        win.resizeAndPosition(frame: NSRect(origin: origin, size: desiredSize))
        win.orderFrontRegardless()
    }

    private func defaultToolbarOrigin(near rect: CGRect, size: NSSize) -> NSPoint {
        let screen = CaptureGeometry.screenContaining(appKitRect: rect) ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        var x = rect.midX - size.width * 0.5
        x = max(vf.minX + 12, min(vf.maxX - size.width - 12, x))
        var y = rect.minY - size.height - 14
        if y < vf.minY + 12 {
            y = min(vf.maxY - size.height - 12, rect.maxY + 14)
        }
        if y + size.height > vf.maxY - 8 || y < vf.minY + 8 {
            y = vf.minY + 24
        }
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    private func clampToolbarOrigin(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let testRect = NSRect(origin: origin, size: size)
        let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(testRect) })
            ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let x = max(vf.minX + 8, min(vf.maxX - size.width - 8, origin.x))
        let y = max(vf.minY + 8, min(vf.maxY - size.height - 8, origin.y))
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    private func scheduleSaveHoverBarOrigin(_ origin: NSPoint) {
        guard state == .recording || state == .paused else { return }
        originSaveWorkItem?.cancel()
        let encoded = NSStringFromPoint(origin)
        let work = DispatchWorkItem {
            CapturePreferences.shared.recordingHoverBarFrameOrigin = encoded
        }
        originSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func showCountdownNumber(_ sec: Int, in rect: CGRect) {
        if countdownWindow == nil {
            countdownWindow = RecordingCountdownWindow(centerIn: rect)
        }
        countdownWindow?.update(seconds: sec, centerIn: rect)
        countdownWindow?.orderFrontRegardless()
    }

    private func closeCountdownWindow() {
        countdownWindow?.close()
        countdownWindow = nil
    }

    private func ensureCameraOverlayShown() async {
        guard cameraOverlayWindow == nil else { return }
        guard await CapturePermissionHelper.ensureCameraAccessIfNeeded() else {
            CapturePreferences.shared.recordingCameraOverlay = false
            return
        }
        let rect = activeTarget?.appKitRect ?? (NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1280, height: 800))
        let prefs = CapturePreferences.shared
        do {
            let win = try RecordingCameraOverlayWindow(
                recordingRect: rect,
                deviceID: prefs.recordingCameraDeviceID,
                shape: prefs.recordingCameraShape,
                sizePreset: prefs.recordingCameraSize,
                isMirrored: prefs.recordingCameraMirrored
            )
            win.onConfigurationChanged = { shape, size, mirrored in
                let p = CapturePreferences.shared
                if p.recordingCameraShape != shape { p.recordingCameraShape = shape }
                if p.recordingCameraSize != size { p.recordingCameraSize = size }
                if p.recordingCameraMirrored != mirrored { p.recordingCameraMirrored = mirrored }
            }
            win.onCloseRequested = { [weak self] in
                CapturePreferences.shared.recordingCameraOverlay = false
                self?.closeCameraOverlay()
            }
            cameraOverlayWindow = win
            win.orderFrontRegardless()
            win.startPreview()

            if state == .recording || state == .paused {
                exceptedWindowIDs.insert(win.overlayWindowID)
                await refreshActiveStreamFilterForNewOverlay()
            }
        } catch {
            CapturePreferences.shared.recordingCameraOverlay = false
            onRecordingError?(error.localizedDescription)
        }
    }

    private func closeCameraOverlay() {
        if let cam = cameraOverlayWindow {
            exceptedWindowIDs.remove(cam.overlayWindowID)
            cam.close()
            cameraOverlayWindow = nil
            if state == .recording || state == .paused {
                Task { @MainActor [weak self] in
                    await self?.refreshActiveStreamFilterForNewOverlay()
                }
            }
        }
    }

    private func installClickHighlight(recordingRect: CGRect) {
        closeClickHighlight()
        let win = MouseClickHighlightWindow(recordingRect: recordingRect)
        win.orderFrontRegardless()
        let svc = MouseClickHighlightService()
        svc.onMouseDown = { [weak win] pt, isRight in
            win?.showClickEffect(at: pt, isRightClick: isRight)
        }
        svc.onMouseDragged = { [weak win] pt in
            win?.moveClickEffect(to: pt)
        }
        svc.onMouseUp = { [weak win] in
            win?.dismissClickEffect()
        }
        svc.start(recordingRect: recordingRect)
        clickHighlightWindow = win
        clickHighlightService = svc
    }

    private func closeClickHighlight() {
        clickHighlightService?.stop()
        clickHighlightService = nil
        if let win = clickHighlightWindow {
            exceptedWindowIDs.remove(win.overlayWindowID)
            win.close()
            clickHighlightWindow = nil
        }
    }

    private func installKeystrokes(recordingRect: CGRect) {
        closeKeystrokes()
        let win = KeystrokeOverlayWindow(recordingRect: recordingRect)
        win.orderFrontRegardless()
        let svc = KeystrokeMonitorService()
        svc.onKeystroke = { [weak win] text in
            win?.showKeystroke(text)
        }
        svc.onPermissionMissing = { [weak self] in
            self?.onRecordingError?("未授予「输入监控 / 辅助功能」权限，其他应用的按键需在系统设置中勾选 Plane 后显示")
        }
        svc.start()
        keystrokeWindow = win
        keystrokeService = svc
    }

    private func closeKeystrokes() {
        keystrokeService?.stop()
        keystrokeService = nil
        if let win = keystrokeWindow {
            exceptedWindowIDs.remove(win.overlayWindowID)
            win.close()
            keystrokeWindow = nil
        }
    }

    private func ensureLiveAnnotationWindows() {
        let rect = activeTarget?.appKitRect ?? (NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1280, height: 800))
        if liveAnnotationOverlayWindow == nil {
            let overlay = RecordingLiveAnnotationOverlayWindow(recordingRect: rect, state: liveAnnotationState)
            overlay.orderFrontRegardless()
            liveAnnotationOverlayWindow = overlay
        } else {
            liveAnnotationOverlayWindow?.updateRecordingRect(rect)
        }
        if liveAnnotationToolbarWindow == nil {
            let panel = RecordingLiveAnnotationToolbarWindow(state: liveAnnotationState) { [weak self] in
                self?.toggleLiveAnnotation()
            }
            liveAnnotationToolbarWindow = panel
        }
    }

    private func closeLiveAnnotationWindows() {
        if let ov = liveAnnotationOverlayWindow {
            exceptedWindowIDs.remove(CGWindowID(ov.windowNumber))
            ov.close()
            liveAnnotationOverlayWindow = nil
        }
        liveAnnotationToolbarWindow?.close()
        liveAnnotationToolbarWindow = nil
    }

    private func startElapsedTimer() {
        timerTask?.cancel()
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self else { break }
                if self.state == .recording, let seg = self.segmentStartDate {
                    self.elapsedSeconds = self.activeRecordingSeconds + Date().timeIntervalSince(seg)
                }
            }
        }
    }

    private func recordingContext(for target: RecordingTarget) -> CaptureContext {
        switch target {
        case .window(let win):
            return CaptureContext.fromTarget(win, pixelWidth: Int(win.frameAppKit.width), pixelHeight: Int(win.frameAppKit.height))
        default:
            return CaptureContext.fromFrontmostApp(pixelWidth: Int(target.appKitRect.width), pixelHeight: Int(target.appKitRect.height))
        }
    }

    private func evenDim(_ v: Int) -> Int {
        max(16, v - (v % 2))
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    // MARK: - macOS 27 Native Recording Editor Integration

    @available(macOS 27.0, *)
    static func presentNativeEditor(for url: URL, from window: NSWindow?) async {
        let editor = SCRecordingEditor(url: url)
        let hostWindow = window ?? NSApp.keyWindow ?? NSApp.windows.first(where: { !($0 is NSPanel) })
        if let hostWindow {
            try? await editor.present(from: hostWindow)
        }
    }
}

// MARK: - RecordingRegionOverlayDelegate (Pre-Record Live Region Manipulation)

extension NativeRecordingCoordinator: RecordingRegionOverlayDelegate {
    func overlay(_ overlay: RecordingRegionOverlayWindow, didMoveRegionTo rect: CGRect) {
        updatePreRecordRegionRect(rect)
    }

    func overlayDidFinishMoving(_ overlay: RecordingRegionOverlayWindow) {
        if case .region(let rect, _) = activeTarget, CapturePreferences.shared.recordingRememberLastArea {
            CapturePreferences.shared.saveLastRecordingAreaRect(rect)
        }
    }

    func overlay(_ overlay: RecordingRegionOverlayWindow, didResizeRegionTo rect: CGRect) {
        updatePreRecordRegionRect(rect)
    }

    func overlayDidFinishResizing(_ overlay: RecordingRegionOverlayWindow) {
        if case .region(let rect, _) = activeTarget, CapturePreferences.shared.recordingRememberLastArea {
            CapturePreferences.shared.saveLastRecordingAreaRect(rect)
        }
    }

    func overlay(_ overlay: RecordingRegionOverlayWindow, didReselectWithRect rect: CGRect) {
        updatePreRecordRegionRect(rect)
        if CapturePreferences.shared.recordingRememberLastArea {
            CapturePreferences.shared.saveLastRecordingAreaRect(rect)
        }
    }

    private func updatePreRecordRegionRect(_ rect: CGRect) {
        guard state == .preparing else { return }
        let did = CaptureGeometry.screenContaining(appKitRect: rect)?.cgDisplayID ?? CaptureGeometry.displayIDAtMouse()
        activeTarget = .region(appKitRect: rect, displayID: did)
        selectedTargetRect = rect
        for ov in regionOverlays {
            ov.updateHighlightRect(rect)
        }
        if let win = toolbarWindow {
            let origin = defaultToolbarOrigin(near: rect, size: win.frame.size)
            win.setFrameOrigin(origin)
        }
    }
}

// MARK: - SCStreamOutput, SCStreamDelegate & MicrophoneAudioCapturerDelegate

extension NativeRecordingCoordinator: SCStreamOutput, SCStreamDelegate, MicrophoneAudioCapturerDelegate {
    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            recordingSession.appendVideoSample(sampleBuffer)
        case .audio:
            audioLevelMeter.ingest(sampleBuffer, source: .system)
            recordingSession.appendAudioSample(sampleBuffer)
        case .microphone:
            audioLevelMeter.ingest(sampleBuffer, source: .microphone)
            recordingSession.appendMicrophoneSample(sampleBuffer)
        @unknown default:
            break
        }
    }

    nonisolated func microphoneCapturer(_ capturer: MicrophoneAudioCapturer, didOutput sampleBuffer: CMSampleBuffer) {
        audioLevelMeter.ingest(sampleBuffer, source: .microphone)
        recordingSession.appendMicrophoneSample(sampleBuffer)
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        let msg = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self, self.state == .recording || self.state == .paused else { return }
            self.stream = nil
            if self.recordingSession.hasAppendedFrames && self.elapsedSeconds >= 0.3 {
                self.state = .finalizing
                let outputMode = self.activeOutputMode
                let scale = self.activeScaleFactor
                let pixelSize = self.activeOutputPixelSize
                let tracker = self.mouseTracker
                self.mouseTracker = nil

                let completedURL = await self.finalizeSession()
                self.cleanupAllResourcesAndResetState()

                if let videoURL = completedURL {
                    if outputMode == .gif {
                        await self.convertAndDeliverGIF(from: videoURL, scale: scale)
                    } else {
                        if let tracker {
                            tracker.stopAndSaveSidecar(for: videoURL, outputPixelSize: pixelSize)
                        }
                        self.onRecordingCompleted?(videoURL, scale)
                    }
                    self.onRecordingError?("录屏意外中断（\(msg)），已自动保存已录制内容")
                } else {
                    self.onRecordingError?("录屏意外中断：\(msg)")
                }
            } else {
                await self.abortAndCleanup(deleteOutput: true)
                self.onRecordingError?("录屏意外中断：\(msg)")
            }
        }
    }
}

// MARK: - Safe Crash-Proof Floating Toolbar Window (NSVisualEffectView + NSHostingView sizingOptions = [])

/// 精确标记录制工具栏中拖拽图标的物理坐标热区（使拖拽触发区域与 `line.3.horizontal` 图标 100% 重合）
final class RecordingToolbarDragHandleNSView: NSView {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct RecordingToolbarDragHandleMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> RecordingToolbarDragHandleNSView {
        RecordingToolbarDragHandleNSView(frame: .zero)
    }
    func updateNSView(_ nsView: RecordingToolbarDragHandleNSView, context: Context) {}
}

@MainActor
final class RecordingToolbarWindow: NSPanel {
    static let preRecordBarSize = NSSize(width: 590, height: 48)
    static let activeBarSize = NSSize(width: 360, height: 48)

    private let onFrameMoved: (NSPoint) -> Void
    private let visualEffectView: NSVisualEffectView
    private var dragStartMouseScreen: NSPoint?
    private var dragStartOrigin: NSPoint?

    init(coordinator: NativeRecordingCoordinator, onFrameMoved: @escaping (NSPoint) -> Void) {
        self.onFrameMoved = onFrameMoved
        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.preRecordBarSize))
        self.visualEffectView = bg

        super.init(
            contentRect: NSRect(origin: .zero, size: Self.preRecordBarSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = true
        isMovableByWindowBackground = false
        sharingType = .none // Never captured into recorded video
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = Self.preRecordBarSize.height * 0.5
        bg.layer?.cornerCurve = .continuous
        bg.layer?.masksToBounds = true
        bg.layer?.borderWidth = 0.8
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        bg.maskImage = Self.makePillMaskImage(size: Self.preRecordBarSize)

        let hosting = NSHostingView(rootView: RecordingToolbarHostView(coordinator: coordinator))
        hosting.sizingOptions = []
        hosting.frame = bg.bounds
        hosting.autoresizingMask = [.width, .height]
        bg.addSubview(hosting)
        contentView = bg
        invalidateShadow()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static func makePillMaskImage(size: NSSize) -> NSImage {
        let w = max(2, ceil(size.width))
        let h = max(2, ceil(size.height))
        let radius = h * 0.5
        return NSImage(size: NSSize(width: w, height: h), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
    }

    func resizeAndPosition(frame newFrame: NSRect) {
        let sizeChanged = abs(frame.size.width - newFrame.size.width) > 0.5 || abs(frame.size.height - newFrame.size.height) > 0.5
        setFrame(newFrame, display: true)
        visualEffectView.frame = NSRect(origin: .zero, size: newFrame.size)
        if sizeChanged {
            visualEffectView.layer?.cornerRadius = newFrame.size.height * 0.5
            visualEffectView.maskImage = Self.makePillMaskImage(size: newFrame.size)
        }
        invalidateShadow()
    }

    private func isPointInDragHandle(_ windowPoint: NSPoint) -> Bool {
        guard let root = contentView else { return false }
        var stack: [NSView] = [root]
        while let v = stack.popLast() {
            if !v.isHidden && v.alphaValue > 0.01 {
                if v is RecordingToolbarDragHandleNSView {
                    let rectInWin = v.convert(v.bounds, to: nil).insetBy(dx: -4, dy: -6)
                    if rectInWin.contains(windowPoint) {
                        return true
                    }
                }
                stack.append(contentsOf: v.subviews)
            }
        }
        return false
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            let pt = event.locationInWindow
            // 仅当精准点击到拖拽手柄图标实际所在矩形时启动拖拽，绝不与关闭按钮错位或误触
            if isPointInDragHandle(pt) {
                dragStartMouseScreen = NSEvent.mouseLocation
                dragStartOrigin = frame.origin
                NSCursor.closedHand.set()
                return
            }
            super.sendEvent(event)

        case .leftMouseDragged:
            if let startM = dragStartMouseScreen, let startO = dragStartOrigin {
                let cur = NSEvent.mouseLocation
                let nextOrigin = NSPoint(
                    x: (startO.x + (cur.x - startM.x)).rounded(),
                    y: (startO.y + (cur.y - startM.y)).rounded()
                )
                setFrameOrigin(nextOrigin)
                onFrameMoved(nextOrigin)
                NSCursor.closedHand.set()
                return
            }
            super.sendEvent(event)

        case .leftMouseUp:
            if dragStartMouseScreen != nil {
                dragStartMouseScreen = nil
                dragStartOrigin = nil
                NSCursor.arrow.set()
                onFrameMoved(frame.origin)
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }
}

// MARK: - Safe Countdown HUD Window (Single Persistent NSHostingView)

@MainActor
private final class CountdownState: ObservableObject {
    @Published var seconds: Int = 3
}

@MainActor
private final class RecordingCountdownWindow: NSPanel {
    private let model = CountdownState()

    init(centerIn rect: CGRect) {
        let sz = NSSize(width: 132, height: 132)
        let origin = NSPoint(x: rect.midX - sz.width * 0.5, y: rect.midY - sz.height * 0.5)
        super.init(
            contentRect: NSRect(origin: origin, size: sz),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        sharingType = .none
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(origin: .zero, size: sz))
        let hosting = NSHostingView(rootView: RecordingCountdownContentView(state: model))
        hosting.sizingOptions = []
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func update(seconds: Int, centerIn rect: CGRect) {
        model.seconds = seconds
        let sz = frame.size
        setFrameOrigin(NSPoint(x: (rect.midX - sz.width * 0.5).rounded(), y: (rect.midY - sz.height * 0.5).rounded()))
    }
}

private struct RecordingCountdownContentView: View {
    @ObservedObject var state: CountdownState

    var body: some View {
        VStack(spacing: 4) {
            Text("\(state.seconds)")
                .font(.system(size: 54, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .monospacedDigit()
            Text("即将开始录屏")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.84))
        }
        .frame(width: 132, height: 132)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.black.opacity(0.78))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
        )
    }
}

// MARK: - Snapzy Toolbar Host View (Switches Smoothly Between Pre-Record Toolbar & Active Status Bar)

private struct RecordingToolbarHostView: View {
    @ObservedObject var coordinator: NativeRecordingCoordinator
    @ObservedObject private var prefs = CapturePreferences.shared

    var body: some View {
        Group {
            if coordinator.state == .preparing {
                SnapzyPreRecordToolbarView(coordinator: coordinator, prefs: prefs)
            } else {
                SnapzyRecordingStatusBarView(
                    coordinator: coordinator,
                    prefs: prefs,
                    meter: coordinator.audioLevelMeter
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Snapzy Pre-Record Toolbar View

private struct SnapzyPreRecordToolbarView: View {
    @ObservedObject var coordinator: NativeRecordingCoordinator
    @ObservedObject var prefs: CapturePreferences

    @State private var cameraDevices: [RecordingCameraDevice] = []
    @State private var micDevices: [RecordingMicrophoneDevice] = []

    private var isGIF: Bool { prefs.recordingOutputMode == .gif }

    var body: some View {
        HStack(spacing: 6) {
            // Drag grip
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 32)
                .background(RecordingToolbarDragHandleMarker())
                .help("拖拽移动工具栏")

            // 1. Close
            toolbarIconButton(icon: "xmark", help: "取消 (ESC)") {
                coordinator.cancelPreRecord()
            }

            // 2. Quick Screenshot
            toolbarIconButton(icon: "camera.fill", help: "直接截取当前区域") {
                coordinator.performQuickScreenshotFromToolbar()
            }

            toolbarDivider

            // 3. Mode Switcher (Area / Fullscreen / Window)
            HStack(spacing: 2) {
                modeButton(mode: .area, icon: "rectangle.dashed", title: "区域")
                modeButton(mode: .fullscreen, icon: "display", title: "全屏")
                modeButton(mode: .application, icon: "macwindow", title: "窗口")
            }
            .padding(2)
            .background(Capsule().fill(Color.primary.opacity(0.08)))

            toolbarDivider

            // 4. Camera Menu (with Continuity Camera + Shape/Size/Mirror)
            Menu {
                Toggle("开启摄像头画中画", isOn: $prefs.recordingCameraOverlay)
                Divider()
                Section("摄像头设备") {
                    ForEach(cameraDevices) { dev in
                        let isSelected = prefs.recordingCameraDeviceID == dev.id || (prefs.recordingCameraDeviceID.isEmpty && dev.isSystemDefault)
                        Button {
                            prefs.recordingCameraDeviceID = dev.id
                            prefs.recordingCameraOverlay = true
                        } label: {
                            if isSelected {
                                Label(dev.displayName, systemImage: "checkmark")
                            } else {
                                Text(dev.displayName)
                            }
                        }
                    }
                }
                Divider()
                Section("形状") {
                    ForEach(RecordingCameraShape.allCases) { sh in
                        Button {
                            prefs.recordingCameraShape = sh
                        } label: {
                            if prefs.recordingCameraShape == sh {
                                Label(sh.displayName, systemImage: "checkmark")
                            } else {
                                Text(sh.displayName)
                            }
                        }
                    }
                }
                Section("尺寸") {
                    ForEach(RecordingCameraSize.allCases) { sz in
                        Button {
                            prefs.recordingCameraSize = sz
                        } label: {
                            if prefs.recordingCameraSize == sz {
                                Label(sz.displayName, systemImage: "checkmark")
                            } else {
                                Text(sz.displayName)
                            }
                        }
                    }
                }
                Toggle("水平镜像", isOn: $prefs.recordingCameraMirrored)
            } label: {
                Image(systemName: prefs.recordingCameraOverlay ? "video.fill" : "video.slash")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(prefs.recordingCameraOverlay ? Color.accentColor : Color.secondary)
                    .frame(width: 30, height: 30)
                    .background(
                        Circle().fill(prefs.recordingCameraOverlay ? Color.accentColor.opacity(0.16) : Color.clear)
                    )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("摄像头画中画与设备选择")

            // 5. Microphone Menu
            Menu {
                Toggle("录制麦克风", isOn: $prefs.recordingMicrophone)
                Divider()
                ForEach(micDevices) { dev in
                    Button {
                        prefs.recordingMicrophoneDeviceID = dev.id
                        prefs.recordingMicrophone = true
                    } label: {
                        if prefs.recordingMicrophoneDeviceID == dev.id {
                            Label(dev.displayName, systemImage: "checkmark")
                        } else {
                            Text(dev.displayName)
                        }
                    }
                }
            } label: {
                Image(systemName: (prefs.recordingMicrophone && !isGIF) ? "mic.fill" : "mic.slash")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle((prefs.recordingMicrophone && !isGIF) ? Color.accentColor : Color.secondary)
                    .frame(width: 30, height: 30)
                    .background(
                        Circle().fill((prefs.recordingMicrophone && !isGIF) ? Color.accentColor.opacity(0.16) : Color.clear)
                    )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(isGIF)
            .opacity(isGIF ? 0.45 : 1.0)
            .help(isGIF ? "GIF 模式不包含音频" : "麦克风设备")

            // 6. System Audio Toggle
            Button {
                prefs.recordingSystemAudio.toggle()
            } label: {
                Image(systemName: (prefs.recordingSystemAudio && !isGIF) ? "speaker.wave.2.fill" : "speaker.slash")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle((prefs.recordingSystemAudio && !isGIF) ? Color.accentColor : Color.secondary)
                    .frame(width: 30, height: 30)
                    .background(
                        Circle().fill((prefs.recordingSystemAudio && !isGIF) ? Color.accentColor.opacity(0.16) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .disabled(isGIF)
            .opacity(isGIF ? 0.45 : 1.0)
            .help(isGIF ? "GIF 模式不包含系统声音" : (prefs.recordingSystemAudio ? "关闭系统声音" : "开启系统声音"))

            toolbarDivider

            // 7. Options Menu (All Snapzy Options!)
            Menu {
                Section("倒计时") {
                    ForEach([0, 3, 5], id: \.self) { sec in
                        Button {
                            prefs.recordingCountdownSeconds = sec
                        } label: {
                            let label = sec == 0 ? "无倒计时" : "\(sec) 秒"
                            if prefs.recordingCountdownSeconds == sec {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                }
                Section("视频参数") {
                    Menu("格式：\(prefs.recordingFormat.displayName)") {
                        ForEach(RecordingContainerFormat.allCases) { f in
                            Button { prefs.recordingFormat = f } label: {
                                if prefs.recordingFormat == f { Label(f.displayName, systemImage: "checkmark") }
                                else { Text(f.displayName) }
                            }
                        }
                    }
                    Menu("帧率：\(prefs.recordingFPS) FPS") {
                        ForEach([30, 60], id: \.self) { fps in
                            Button { prefs.recordingFPS = fps } label: {
                                if prefs.recordingFPS == fps { Label("\(fps) FPS", systemImage: "checkmark") }
                                else { Text("\(fps) FPS") }
                            }
                        }
                    }
                    Menu("画质：\(prefs.recordingQuality.displayName)") {
                        ForEach(RecordingQualityPreset.allCases) { q in
                            Button { prefs.recordingQuality = q } label: {
                                if prefs.recordingQuality == q { Label(q.displayName, systemImage: "checkmark") }
                                else { Text(q.displayName) }
                            }
                        }
                    }
                    Menu("分辨率：\(prefs.recordingMaxResolution.displayName)") {
                        ForEach(RecordingMaxResolution.allCases) { r in
                            Button { prefs.recordingMaxResolution = r } label: {
                                if prefs.recordingMaxResolution == r { Label(r.displayName, systemImage: "checkmark") }
                                else { Text(r.displayName) }
                            }
                        }
                    }
                }
                Divider()
                Toggle("显示鼠标光标", isOn: $prefs.recordingShowCursor)
                Toggle("点击波纹高亮", isOn: $prefs.recordingHighlightClicks)
                Toggle("按键显示 HUD", isOn: $prefs.recordingShowKeystrokes)
                Toggle("智能运镜追踪 (鼠标轨迹)", isOn: $prefs.recordingStudioMode)
                Divider()
                Toggle("压暗非录制区域", isOn: $prefs.recordingDimNonSelectedArea)
                Toggle("录制时显示悬浮条", isOn: $prefs.recordingHoverBarVisible)
                Toggle("记住上次录制区域", isOn: $prefs.recordingRememberLastArea)
            } label: {
                HStack(spacing: 3) {
                    Text("选项")
                        .font(.system(size: 12, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("录制选项")

            // 8. Split Record Button (Video / GIF) — 紧邻选项按钮，无多余留白
            HStack(spacing: 0) {
                Button {
                    coordinator.startRecordingFromToolbar()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 8, height: 8)
                        Text(isGIF ? "录 GIF" : "录制")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 8)
                    .frame(height: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 1, height: 16)

                Menu {
                    ForEach(RecordingOutputMode.allCases) { mode in
                        Button {
                            prefs.recordingOutputMode = mode
                        } label: {
                            if prefs.recordingOutputMode == mode {
                                Label(mode.displayName, systemImage: "checkmark")
                            } else {
                                Text(mode.displayName)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 32)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("切换输出格式（视频 / 动图 GIF）")
            }
            .background(
                Capsule().fill(Color(nsColor: .systemBlue))
            )
            .clipShape(Capsule())
        }
        .padding(.horizontal, 10)
        .onAppear {
            cameraDevices = RecordingCameraDeviceProvider.availableDevices(selectedDeviceID: prefs.recordingCameraDeviceID)
            micDevices = RecordingMicrophoneDeviceProvider.availableDevices(selectedDeviceID: prefs.recordingMicrophoneDeviceID)
        }
    }

    private var toolbarDivider: some View {
        Divider()
            .frame(height: 18)
            .opacity(0.35)
    }

    private func toolbarIconButton(icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.primary.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func modeButton(mode: RecordingCaptureMode, icon: String, title: String) -> some View {
        let active = coordinator.captureMode == mode
        return Button {
            coordinator.switchPreRecordMode(to: mode)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(active ? Color.white : Color.primary.opacity(0.8))
            .padding(.horizontal, 7)
            .frame(height: 26)
            .fixedSize(horizontal: true, vertical: false)
            .background(Capsule().fill(active ? Color.accentColor : Color.clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Snapzy Active Recording Status Bar + Live RMS Waveform

private struct SnapzyRecordingStatusBarView: View {
    @ObservedObject var coordinator: NativeRecordingCoordinator
    @ObservedObject var prefs: CapturePreferences
    @ObservedObject var meter: RecordingAudioLevelMeter

    private var isPaused: Bool { coordinator.state == .paused }
    private var isFinalizing: Bool { coordinator.state == .finalizing }

    var body: some View {
        ZStack {
            // Live RMS Waveform rendered seamlessly behind status bar (Snapzy feature)
            if prefs.recordingMicrophone && prefs.recordingOutputMode == .video {
                RecordingWaveformView(level: meter.level, isPaused: isPaused)
                    .allowsHitTesting(false)
            }

            HStack(spacing: 6) {
                // Drag grip
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 32)
                    .background(RecordingToolbarDragHandleMarker())
                    .help("拖拽移动录屏控制条")

                // Pulsing live indicator + timer
                HStack(spacing: 6) {
                    Circle()
                        .fill(isFinalizing ? Color.blue : (isPaused ? Color.orange : Color.red))
                        .frame(width: 9, height: 9)
                    Text(isFinalizing ? "处理中…" : NativeRecordingCoordinator.formatDuration(coordinator.elapsedSeconds))
                        .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .frame(minWidth: 50, alignment: .leading)
                }

                Divider()
                    .frame(height: 18)
                    .opacity(0.35)

                // Pause / Resume
                Button {
                    coordinator.togglePauseResume()
                } label: {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isPaused ? Color.orange : Color.primary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .disabled(isFinalizing)
                .help(isPaused ? "继续录制" : "暂停录制")

                // Restart
                Button {
                    coordinator.restartRecording()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .disabled(isFinalizing)
                .help("重新开始录制")

                // Live Annotation (LiteView Annotation Engine!)
                Button {
                    coordinator.toggleLiveAnnotation()
                } label: {
                    Image(systemName: "pencil.tip.crop.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(coordinator.isAnnotationToolbarVisible ? Color.white : Color.primary)
                        .frame(width: 30, height: 30)
                        .background(
                            Circle().fill(coordinator.isAnnotationToolbarVisible ? Color.accentColor : Color.primary.opacity(0.08))
                        )
                }
                .buttonStyle(.plain)
                .disabled(isFinalizing)
                .help("实时录屏标注（Plane 标注工具）")

                // Discard (with confirmation for >= 3s recordings)
                Button {
                    coordinator.discardRecording()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.red)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.red.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .disabled(isFinalizing)
                .help("放弃录制")

                // Done button (Green)
                Button {
                    coordinator.stopRecording()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                        Text("完成")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.horizontal, 13)
                    .frame(height: 32)
                    .background(Capsule().fill(Color(nsColor: .systemGreen)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isFinalizing)
                .help("完成录制并保存")
            }
            .padding(.horizontal, 10)
        }
    }
}

private struct RecordingWaveformView: View {
    let level: Float
    let isPaused: Bool

    @State private var samples: [CGFloat] = Array(repeating: 0.08, count: 28)

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array(samples.enumerated()), id: \.offset) { _, val in
                Capsule()
                    .fill((isPaused ? Color.orange : Color.accentColor).opacity(0.22))
                    .frame(width: 3, height: max(4, val * 34))
            }
        }
        .padding(.horizontal, 18)
        .onChange(of: level) { _, next in
            guard !isPaused else { return }
            let boosted = CGFloat(min(1.0, max(0.08, pow(Double(next), 0.6) * 1.15)))
            var copy = samples
            if !copy.isEmpty { copy.removeFirst() }
            copy.append(boosted)
            samples = copy
        }
    }
}
