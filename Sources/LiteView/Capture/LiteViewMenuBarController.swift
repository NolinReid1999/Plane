//
//  LiteViewMenuBarController.swift
//  LiteView
//
//  Menu bar status item & Snapzy-style workflow orchestrator connecting macOS 26/27
//  NativeCaptureEngine, CaptureSelectionCoordinator, ScrollingCaptureCoordinator,
//  ScreenToolsCoordinator, NativeRecordingCoordinator, and QuickAccessManager
//  back to LiteView's main image editor and video player.
//

import AppKit
import Combine
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import SwiftUI

// MARK: - Unified Capture Workflow Coordinator

@MainActor
final class CaptureWorkflowCoordinator: ObservableObject {
    static let shared = CaptureWorkflowCoordinator()

    weak var appViewModel: AppViewModel?
    var onOpenMainWindow: (() -> Void)?
    var onOpenCaptureSettings: (() -> Void)?

    @Published var isBusy = false

    private var delayTask: Task<Void, Never>?
    private var delayHUDPanel: NSPanel?

    private init() {
        wireDependencies()
    }

    private func wireDependencies() {
        QuickAccessManager.shared.onOpenRecordInLiteView = { [weak self] record in
            self?.openRecordInMainWindow(record, enterAnnotation: false)
        }
        QuickAccessManager.shared.onOpenRecordInAnnotationMode = { [weak self] record in
            self?.openRecordInMainWindow(record, enterAnnotation: true)
        }
        QuickAccessManager.shared.onToggleFavoriteRecord = { [weak self] record in
            guard let vm = self?.appViewModel else { return false }
            let key = record.url.standardizedFileURL.path
            if vm.favoriteIDs.contains(key) {
                vm.favoriteIDs.remove(key)
                return false
            } else {
                vm.favoriteIDs.insert(key)
                return true
            }
        }
        QuickAccessManager.shared.isRecordFavorited = { [weak self] record in
            guard let vm = self?.appViewModel else { return false }
            return vm.favoriteIDs.contains(record.url.standardizedFileURL.path)
        }
        QuickAccessManager.shared.onNotifyToast = { [weak self] msg in
            self?.appViewModel?.showToast(msg)
        }

        NativeRecordingCoordinator.shared.onRecordingCompleted = { [weak self] url, scale in
            let prefs = CapturePreferences.shared
            prefs.playShutterSoundIfEnabled()

            if prefs.isAfterCaptureEnabled(.copyFile, for: .recording) {
                let pb = NSPasteboard.general
                pb.clearContents()
                _ = pb.writeObjects([url as NSURL])
            }

            Task { @MainActor in
                let meta = await QuickAccessManager.generateVideoThumbnail(url: url)
                let record = CaptureRecord(
                    id: UUID(),
                    kind: .videoRecording,
                    url: url,
                    thumbnailCGImage: meta.cgImage,
                    fullCGImage: nil,
                    pixelWidth: meta.cgImage?.width ?? 1920,
                    pixelHeight: meta.cgImage?.height ?? 1080,
                    scaleFactor: scale,
                    durationSeconds: meta.duration,
                    colorSpaceName: "Display Color",
                    capturedAt: Date()
                )
                if prefs.isAfterCaptureEnabled(.showQuickAccess, for: .recording) {
                    QuickAccessManager.shared.presentCapture(record)
                } else {
                    QuickAccessManager.shared.recordHistoryOnly(record)
                }
                if prefs.isAfterCaptureEnabled(.openAnnotate, for: .recording) {
                    self?.openRecordInMainWindow(record)
                }
            }
        }
        NativeRecordingCoordinator.shared.onRecordingError = { [weak self] message in
            self?.appViewModel?.showToast(message)
        }
        NativeRecordingCoordinator.shared.onQuickScreenshot = { [weak self] image, scale, ctx in
            self?.finalizeScreenshot(image: image, scaleFactor: scale, kind: .screenshot, context: ctx)
        }

        GlobalCaptureHotkeyManager.shared.onTrigger = { [weak self] action in
            self?.handleHotkey(action)
        }
        GlobalCaptureHotkeyManager.shared.setEnabled(CapturePreferences.shared.globalHotkeysEnabled)
    }

    private func handleHotkey(_ action: GlobalCaptureHotkeyAction) {
        switch action {
        case .areaScreenshot: startAreaScreenshot()
        case .annotatedScreenshot: startAnnotatedScreenshot()
        case .activeWindowScreenshot: captureFrontmostWindow()
        case .fullscreenScreenshot: captureFullscreen(respectDelay: false)
        case .windowScreenshot: startWindowScreenshot()
        case .scrollingCapture: startScrollingCapture()
        case .areaRecording:
            let rec = NativeRecordingCoordinator.shared
            switch rec.state {
            case .recording, .paused:
                rec.stopRecording()
            case .countdown:
                rec.discardRecording()
            case .preparing:
                rec.cancelPreRecord()
            case .finalizing:
                break
            case .idle:
                startRecordingSelection(windowFirst: false)
            }
        case .fullscreenRecording:
            let rec = NativeRecordingCoordinator.shared
            switch rec.state {
            case .recording, .paused:
                rec.stopRecording()
            case .countdown:
                rec.discardRecording()
            case .preparing:
                rec.cancelPreRecord()
            case .finalizing:
                break
            case .idle:
                startFullscreenRecording()
            }
        case .ocrCapture: startOCRCapture()
        case .colorPicker: startColorPicker()
        case .repeatLastArea: repeatLastAreaScreenshot()
        case .screenRuler: startScreenRuler()
        }
    }

    private func reportError(_ error: Error, prefix: String) {
        CapturePermissionHelper.handleCaptureError(error, prefix: prefix) { [weak self] msg in
            self?.appViewModel?.showToast(msg)
        }
    }

    func openFullCaptureSettings() {
        SettingsNavigationState.shared.selectedTab = .capture
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if let onOpenCaptureSettings {
            onOpenCaptureSettings()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            _ = NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }

    // MARK: - Screenshot Triggers

    func startAreaScreenshot(forceAnnotate: Bool = false) {
        let prefs = CapturePreferences.shared
        let shouldFreeze = forceAnnotate ? true : prefs.freezeScreenOnArea
        CaptureSelectionCoordinator.shared.start(
            purpose: .areaScreenshot,
            freezeScreen: shouldFreeze,
            showsCursorInSnapshot: prefs.showCursorInScreenshot,
            includeWindowShadow: prefs.includeWindowShadow,
            includeOwnApp: prefs.includeOwnAppInCapture,
            onComplete: { [weak self] outcome, snapshots in
                self?.handleScreenshotSelection(outcome, snapshots: snapshots, forceAnnotate: forceAnnotate)
            },
            onError: { [weak self] err in
                self?.reportError(err, prefix: "无法启动区域截图")
            },
            onCancel: {}
        )
    }

    func startAnnotatedScreenshot() {
        startAreaScreenshot(forceAnnotate: true)
    }

    func startWindowScreenshot(forceAnnotate: Bool = false) {
        let prefs = CapturePreferences.shared
        CaptureSelectionCoordinator.shared.start(
            purpose: .windowScreenshot,
            freezeScreen: forceAnnotate,
            showsCursorInSnapshot: prefs.showCursorInScreenshot,
            includeWindowShadow: prefs.includeWindowShadow,
            includeOwnApp: prefs.includeOwnAppInCapture,
            onComplete: { [weak self] outcome, snapshots in
                self?.handleScreenshotSelection(outcome, snapshots: snapshots, forceAnnotate: forceAnnotate)
            },
            onError: { [weak self] err in
                self?.reportError(err, prefix: "无法获取桌面窗口")
            },
            onCancel: {}
        )
    }

    /// 直接截取当前前台活动窗口（无需手动点选）
    func captureFrontmostWindow() {
        let prefs = CapturePreferences.shared
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let windows = try await NativeCaptureEngine.shared.enumerateCapturableWindows(excludingOwnApp: !prefs.includeOwnAppInCapture)
                let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                let target = windows.first(where: { $0.ownerPID == frontPID }) ?? windows.first
                guard let target else {
                    self.appViewModel?.showToast("未检测到可截取的活动窗口")
                    return
                }
                let res = try await NativeCaptureEngine.shared.captureWindow(
                    target: target,
                    includeShadow: prefs.includeWindowShadow,
                    showsCursor: prefs.showCursorInScreenshot
                )
                self.finalizeScreenshot(
                    image: res.image,
                    scaleFactor: res.scaleFactor,
                    kind: .screenshot,
                    context: CaptureContext.fromTarget(target, pixelWidth: res.image.width, pixelHeight: res.image.height)
                )
            } catch {
                self.reportError(error, prefix: "截取当前窗口失败")
            }
        }
    }

    func captureAreaWithDelay(seconds: Int) {
        delayTask?.cancel()
        closeDelayHUD()
        let delay = max(1, seconds)
        installDelayCancelEscMonitor()
        delayTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for sec in stride(from: delay, through: 1, by: -1) {
                guard !Task.isCancelled else { self.closeDelayHUD(); return }
                self.showDelayHUD(secondsRemaining: sec)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            self.closeDelayHUD()
            guard !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            self.startAreaScreenshot()
        }
    }

    func captureFullscreen(respectDelay: Bool = false, explicitDelaySeconds: Int? = nil) {
        delayTask?.cancel()
        closeDelayHUD()

        let delay = explicitDelaySeconds ?? (respectDelay ? CapturePreferences.shared.delaySeconds : 0)
        if delay <= 0 {
            performFullscreenCaptureNow()
            return
        }

        installDelayCancelEscMonitor()
        delayTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for sec in stride(from: delay, through: 1, by: -1) {
                guard !Task.isCancelled else { self.closeDelayHUD(); return }
                self.showDelayHUD(secondsRemaining: sec)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            self.closeDelayHUD()
            guard !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            self.performFullscreenCaptureNow()
        }
    }

    func openCaptureHistoryInMainWindow() {
        onOpenMainWindow?()
        appViewModel?.openCaptureHistory()
    }

    func repeatLastAreaScreenshot() {
        guard let lastRect = CapturePreferences.shared.loadLastAreaRect() else {
            appViewModel?.showToast("尚无上次区域记录，请先使用区域截图框选一次")
            return
        }
        let prefs = CapturePreferences.shared
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let res = try await NativeCaptureEngine.shared.captureAreaLive(
                    appKitRect: lastRect,
                    showsCursor: prefs.showCursorInScreenshot
                )
                self.finalizeScreenshot(image: res.image, scaleFactor: res.scaleFactor, kind: .screenshot)
            } catch {
                self.reportError(error, prefix: "重复区域截图失败")
            }
        }
    }

    func startScrollingCapture() {
        let prefs = CapturePreferences.shared
        CaptureSelectionCoordinator.shared.start(
            purpose: .scrollingCapture,
            freezeScreen: false,
            showsCursorInSnapshot: false,
            includeOwnApp: prefs.includeOwnAppInCapture,
            onComplete: { [weak self] outcome, _ in
                guard let self else { return }
                let targetRect: CGRect
                switch outcome {
                case .rect(let r, _, _): targetRect = r
                case .window(let w, _): targetRect = w.frameAppKit
                case .display(_, let frame): targetRect = frame
                }
                ScrollingCaptureCoordinator.shared.start(
                    appKitRect: targetRect,
                    onComplete: { [weak self] stitchedCG, scale in
                        self?.finalizeScreenshot(image: stitchedCG, scaleFactor: scale, kind: .scrollingScreenshot)
                    },
                    onError: { [weak self] err in
                        self?.reportError(err, prefix: "滚动长截图启动失败")
                    },
                    onCancel: {}
                )
            },
            onError: { [weak self] err in
                self?.reportError(err, prefix: "滚动长截图启动失败")
            },
            onCancel: {}
        )
    }

    func startOCRCapture() {
        let prefs = CapturePreferences.shared
        CaptureSelectionCoordinator.shared.start(
            purpose: .ocrCapture,
            freezeScreen: prefs.freezeScreenOnArea,
            showsCursorInSnapshot: false,
            includeOwnApp: prefs.includeOwnAppInCapture,
            onComplete: { [weak self] outcome, snapshots in
                self?.performOCR(outcome, snapshots: snapshots)
            },
            onError: { [weak self] err in
                self?.reportError(err, prefix: "OCR 识字启动失败")
            },
            onCancel: {}
        )
    }

    func startColorPicker() {
        ScreenToolsCoordinator.shared.start(
            mode: .colorPicker,
            onCopyString: { [weak self] hex in
                self?.appViewModel?.showToast("已复制颜色值：\(hex)")
            },
            onError: { [weak self] err in
                self?.reportError(err, prefix: "取色失败")
            }
        )
    }

    func startScreenRuler() {
        ScreenToolsCoordinator.shared.start(
            mode: .screenRuler,
            onCopyString: { [weak self] measure in
                self?.appViewModel?.showToast("已复制尺寸测量：\(measure)")
            },
            onError: { [weak self] err in
                self?.reportError(err, prefix: "屏幕标尺启动失败")
            }
        )
    }

    // MARK: - Recording Triggers

    func startRecordingSelection(windowFirst: Bool, bypassRememberedArea: Bool = false) {
        let rec = NativeRecordingCoordinator.shared
        if rec.isActive {
            appViewModel?.showToast("当前已有正在进行的录屏会话")
            return
        }
        if rec.isPreRecordActive {
            rec.cancelPreRecord()
        }
        let prefs = CapturePreferences.shared

        // Snapzy 记忆上次录制区域：非窗口模式且上次区域仍在当前屏幕内时直接进入预录编辑态
        if !windowFirst && !bypassRememberedArea && prefs.recordingRememberLastArea,
           let lastRect = prefs.loadLastRecordingAreaRect(),
           lastRect.width >= 60, lastRect.height >= 60,
           NSScreen.screens.contains(where: { $0.frame.intersects(lastRect) }) {
            let did = CaptureGeometry.screenContaining(appKitRect: lastRect)?.cgDisplayID ?? CaptureGeometry.displayIDAtMouse()
            rec.showPreRecordSession(target: .region(appKitRect: lastRect, displayID: did))
            return
        }

        CaptureSelectionCoordinator.shared.start(
            purpose: windowFirst ? .windowRecording : .areaRecording,
            freezeScreen: false,
            showsCursorInSnapshot: prefs.recordingShowCursor,
            includeWindowShadow: prefs.includeWindowShadow,
            includeOwnApp: prefs.includeOwnAppInRecording,
            onComplete: { outcome, _ in
                switch outcome {
                case .rect(let r, let did, _):
                    NativeRecordingCoordinator.shared.showPreRecordSession(target: .region(appKitRect: r, displayID: did))
                case .window(let win, _):
                    NativeRecordingCoordinator.shared.showPreRecordSession(target: .window(win))
                case .display(let did, let frame):
                    NativeRecordingCoordinator.shared.showPreRecordSession(target: .display(did, frameAppKit: frame))
                }
            },
            onError: { [weak self] err in
                self?.reportError(err, prefix: "无法启动录屏选区")
            },
            onCancel: {}
        )
    }

    func repeatLastRecordingArea() {
        let rec = NativeRecordingCoordinator.shared
        if rec.isActive {
            appViewModel?.showToast("当前已有正在进行的录屏会话")
            return
        }
        guard let rect = CapturePreferences.shared.loadLastRecordingAreaRect() else {
            startRecordingSelection(windowFirst: false, bypassRememberedArea: true)
            return
        }
        let did = CaptureGeometry.screenContaining(appKitRect: rect)?.cgDisplayID ?? CaptureGeometry.displayIDAtMouse()
        rec.showPreRecordSession(target: .region(appKitRect: rect, displayID: did))
    }

    func startFullscreenRecording() {
        let rec = NativeRecordingCoordinator.shared
        if rec.isActive { return }
        if rec.isPreRecordActive { rec.cancelPreRecord() }
        let did = CaptureGeometry.displayIDAtMouse()
        let frame = CaptureGeometry.screen(for: did)?.frame ?? (NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1280, height: 800))
        rec.showPreRecordSession(target: .display(did, frameAppKit: frame))
    }

    // MARK: - Internal Resolution & Export

    private func performFullscreenCaptureNow() {
        let did = CaptureGeometry.displayIDAtMouse()
        guard let screen = CaptureGeometry.screen(for: did) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let prefs = CapturePreferences.shared

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let res = try await NativeCaptureEngine.shared.captureDisplayImage(
                    screen: screen,
                    showsCursor: prefs.showCursorInScreenshot,
                    includeOwnApp: prefs.includeOwnAppInCapture
                )
                self.finalizeScreenshot(
                    image: res.image,
                    scaleFactor: res.scaleFactor,
                    kind: .screenshot,
                    context: CaptureContext.fromFrontmostApp(pixelWidth: res.image.width, pixelHeight: res.image.height)
                )
            } catch {
                self.reportError(error, prefix: "全屏截图失败")
            }
        }
    }

    private func handleScreenshotSelection(
        _ outcome: OverlaySelectionOutcome,
        snapshots: [CGDirectDisplayID: FrozenDisplaySnapshot],
        forceAnnotate: Bool = false
    ) {
        let prefs = CapturePreferences.shared
        let useInPlaceAnnotate = forceAnnotate
        switch outcome {
        case .rect(let appKitRect, let displayID, _):
            prefs.saveLastAreaRect(appKitRect)
            if !snapshots.isEmpty,
               let cropped = NativeCaptureEngine.cropFrozenSnapshots(
                   snapshots,
                   appKitRect: appKitRect,
                   primaryDisplayID: displayID
               ) {
                if useInPlaceAnnotate {
                    presentInPlaceQuickAnnotation(
                        selectionRect: appKitRect,
                        image: cropped.image,
                        scaleFactor: cropped.scaleFactor,
                        snapshots: snapshots,
                        displayID: displayID
                    )
                } else {
                    finalizeScreenshot(
                        image: cropped.image,
                        scaleFactor: cropped.scaleFactor,
                        kind: .screenshot,
                        context: CaptureContext.fromFrontmostApp(pixelWidth: cropped.image.width, pixelHeight: cropped.image.height)
                    )
                }
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    do {
                        let res = try await NativeCaptureEngine.shared.captureAreaLive(
                            appKitRect: appKitRect,
                            showsCursor: prefs.showCursorInScreenshot
                        )
                        if useInPlaceAnnotate {
                            self.presentInPlaceQuickAnnotation(
                                selectionRect: appKitRect,
                                image: res.image,
                                scaleFactor: res.scaleFactor,
                                snapshots: snapshots,
                                displayID: displayID
                            )
                        } else {
                            self.finalizeScreenshot(
                                image: res.image,
                                scaleFactor: res.scaleFactor,
                                kind: .screenshot,
                                context: CaptureContext.fromFrontmostApp(pixelWidth: res.image.width, pixelHeight: res.image.height)
                            )
                        }
                    } catch {
                        self.reportError(error, prefix: "区域截图失败")
                    }
                }
            }

        case .window(let target, let includeShadow):
            // 截图标注选窗口时：统一抓取紧贴窗口实体的无阴影图像，确保 1:1 对齐零坐标偏移、零闪白、钉图无灰线透明边
            if useInPlaceAnnotate {
                if !snapshots.isEmpty,
                   let cropped = NativeCaptureEngine.cropFrozenSnapshots(
                       snapshots,
                       appKitRect: target.frameAppKit,
                       primaryDisplayID: target.displayID
                   ) {
                    presentInPlaceQuickAnnotation(
                        selectionRect: target.frameAppKit,
                        image: cropped.image,
                        scaleFactor: cropped.scaleFactor,
                        snapshots: snapshots,
                        displayID: target.displayID
                    )
                } else {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        try? await Task.sleep(nanoseconds: 50_000_000)
                        do {
                            let res = try await NativeCaptureEngine.shared.captureWindow(
                                target: target,
                                includeShadow: false,
                                showsCursor: prefs.showCursorInScreenshot
                            )
                            self.presentInPlaceQuickAnnotation(
                                selectionRect: target.frameAppKit,
                                image: res.image,
                                scaleFactor: res.scaleFactor,
                                snapshots: snapshots,
                                displayID: target.displayID
                            )
                        } catch {
                            self.reportError(error, prefix: "窗口截图失败")
                        }
                    }
                }
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    do {
                        let res = try await NativeCaptureEngine.shared.captureWindow(
                            target: target,
                            includeShadow: includeShadow,
                            showsCursor: prefs.showCursorInScreenshot
                        )
                        self.finalizeScreenshot(
                            image: res.image,
                            scaleFactor: res.scaleFactor,
                            kind: .screenshot,
                            context: CaptureContext.fromTarget(target, pixelWidth: res.image.width, pixelHeight: res.image.height)
                        )
                    } catch {
                        self.reportError(error, prefix: "窗口截图失败")
                    }
                }
            }

        case .display(let did, let frameAppKit):
            if let snap = snapshots[did] {
                if useInPlaceAnnotate {
                    presentInPlaceQuickAnnotation(
                        selectionRect: frameAppKit,
                        image: snap.image,
                        scaleFactor: snap.actualScaleFactor,
                        snapshots: snapshots,
                        displayID: did
                    )
                } else {
                    finalizeScreenshot(
                        image: snap.image,
                        scaleFactor: snap.actualScaleFactor,
                        kind: .screenshot,
                        context: CaptureContext.fromFrontmostApp(pixelWidth: snap.image.width, pixelHeight: snap.image.height)
                    )
                }
            } else if let screen = CaptureGeometry.screen(for: did) {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    do {
                        let res = try await NativeCaptureEngine.shared.captureDisplayImage(
                            screen: screen,
                            showsCursor: prefs.showCursorInScreenshot,
                            includeOwnApp: prefs.includeOwnAppInCapture
                        )
                        if useInPlaceAnnotate {
                            self.presentInPlaceQuickAnnotation(
                                selectionRect: frameAppKit,
                                image: res.image,
                                scaleFactor: res.scaleFactor,
                                snapshots: snapshots,
                                displayID: did
                            )
                        } else {
                            self.finalizeScreenshot(
                                image: res.image,
                                scaleFactor: res.scaleFactor,
                                kind: .screenshot,
                                context: CaptureContext.fromFrontmostApp(pixelWidth: res.image.width, pixelHeight: res.image.height)
                            )
                        }
                    } catch {
                        self.reportError(error, prefix: "全屏截图失败")
                    }
                }
            }
        }
    }

    private func presentInPlaceQuickAnnotation(
        selectionRect: CGRect,
        image: CGImage,
        scaleFactor: CGFloat,
        snapshots: [CGDirectDisplayID: FrozenDisplaySnapshot],
        displayID: CGDirectDisplayID
    ) {
        ScreenshotQuickAnnotationCoordinator.shared.present(
            selectionAppKitRect: selectionRect,
            baseCGImage: image,
            scaleFactor: scaleFactor,
            snapshots: snapshots,
            displayID: displayID
        ) { [weak self] action in
            guard let self else { return }
            let prefs = CapturePreferences.shared
            switch action {
            case .cancel:
                break
            case .pin(let finalCG, let scale, let finalRect):
                prefs.saveLastAreaRect(finalRect)
                prefs.playShutterSoundIfEnabled()
                let fmt = prefs.imageFormat
                let shouldSave = prefs.isAfterCaptureEnabled(.save, for: .screenshot)
                if shouldSave {
                    let fileURL = prefs.makeOutputURL(
                        kind: .screenshot,
                        ext: fmt.fileExtension,
                        context: CaptureContext.fromFrontmostApp(pixelWidth: finalCG.width, pixelHeight: finalCG.height)
                    )
                    let q = prefs.jpegQuality
                    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                        let ok = NativeCaptureEngine.writeImageFile(finalCG, to: fileURL, format: fmt, scaleFactor: scale, lossyQuality: q)
                        DispatchQueue.main.async {
                            guard let self else { return }
                            if ok {
                                prefs.recordCaptureHistoryURL(fileURL)
                            } else {
                                self.appViewModel?.showToast("保存失败：目标目录无写入权限或磁盘空间不足")
                            }
                            QuickAccessManager.shared.pinImageToScreen(
                                cgImage: finalCG,
                                fileURL: ok ? fileURL : nil,
                                scaleFactor: scale,
                                sourceEntryID: nil,
                                preferredRect: finalRect
                            )
                            QuickAccessManager.shared.ensurePinnedWindowsOnTopAndCursorsReady()
                        }
                    }
                } else {
                    QuickAccessManager.shared.pinImageToScreen(
                        cgImage: finalCG,
                        fileURL: nil,
                        scaleFactor: scale,
                        sourceEntryID: nil,
                        preferredRect: finalRect
                    )
                    DispatchQueue.main.async {
                        QuickAccessManager.shared.ensurePinnedWindowsOnTopAndCursorsReady()
                    }
                }
            case .copy(let finalCG, let scale, let finalRect):
                prefs.saveLastAreaRect(finalRect)
                prefs.playShutterSoundIfEnabled()
                let dummyURL = FileManager.default.temporaryDirectory.appendingPathComponent("PlaneCopy.\(prefs.imageFormat.fileExtension)")
                NativeCaptureEngine.copyScreenshotToPasteboard(
                    cgImage: finalCG,
                    fileURL: dummyURL,
                    format: prefs.imageFormat,
                    scaleFactor: scale,
                    policy: .imageOnly,
                    lossyQuality: prefs.jpegQuality
                )
                self.appViewModel?.showToast("已复制到剪贴板")
            case .saveAs(let finalCG, let scale, let finalRect):
                prefs.saveLastAreaRect(finalRect)
                let panel = NSSavePanel()
                let fmt = prefs.imageFormat
                panel.allowedContentTypes = [fmt.utType, .png, .jpeg, .heic]
                panel.directoryURL = prefs.exportDirectoryURL
                panel.nameFieldStringValue = CaptureOutputNaming.resolveBaseName(template: prefs.screenshotFileNameTemplate, kind: .screenshot) + "." + fmt.fileExtension
                panel.canCreateDirectories = true
                let prevPolicy = NSApp.activationPolicy()
                if prevPolicy != .regular {
                    NSApp.setActivationPolicy(.regular)
                }
                NSApp.activate(ignoringOtherApps: true)
                let resp = panel.runModal()
                if prevPolicy != .regular {
                    LiquidGlassWindowConfigurator.hideDockIfNoVisibleStandardWindows()
                }
                if resp == .OK, let dest = panel.url {
                    let ext = dest.pathExtension.lowercased()
                    let chosenFmt: CaptureImageFormat = (ext == "jpg" || ext == "jpeg") ? .jpeg : ((ext == "heic" || ext == "heif") ? .heic : ((ext == "png") ? .png : fmt))
                    let ok = NativeCaptureEngine.writeImageFile(
                        finalCG,
                        to: dest,
                        format: chosenFmt,
                        scaleFactor: scale,
                        lossyQuality: prefs.jpegQuality
                    )
                    if ok {
                        prefs.playShutterSoundIfEnabled()
                        prefs.recordCaptureHistoryURL(dest)
                        self.appViewModel?.showToast("已另存至「\(dest.lastPathComponent)」")
                        if prefs.quickAccessOpenInFinderAfterSave {
                            NSWorkspace.shared.activateFileViewerSelecting([dest])
                        }
                    } else {
                        self.appViewModel?.showToast("保存失败")
                    }
                }
            case .done(let finalCG, let scale, let finalRect):
                prefs.saveLastAreaRect(finalRect)
                let fmt = prefs.imageFormat
                let fileURL = prefs.makeOutputURL(
                    kind: .screenshot,
                    ext: fmt.fileExtension,
                    context: CaptureContext.fromFrontmostApp(pixelWidth: finalCG.width, pixelHeight: finalCG.height)
                )
                prefs.playShutterSoundIfEnabled()

                let shouldCopy = prefs.screenshotAnnotateCopyOnDone
                let copyPolicy = prefs.clipboardPolicy
                let showQuickAccess = prefs.screenshotAnnotateShowQuickAccessOnDone
                let q = prefs.jpegQuality
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let ok = NativeCaptureEngine.writeImageFile(finalCG, to: fileURL, format: fmt, scaleFactor: scale, lossyQuality: q)
                    DispatchQueue.main.async {
                        guard let self else { return }
                        if ok {
                            if shouldCopy {
                                NativeCaptureEngine.copyScreenshotToPasteboard(
                                    cgImage: finalCG,
                                    fileURL: fileURL,
                                    format: fmt,
                                    scaleFactor: scale,
                                    policy: copyPolicy,
                                    lossyQuality: q
                                )
                            }
                            prefs.recordCaptureHistoryURL(fileURL)
                            let colorSpaceLabel = (finalCG.colorSpace?.name as String?) ?? "Display P3"
                            let record = CaptureRecord(
                                id: UUID(),
                                kind: .screenshot,
                                url: fileURL,
                                thumbnailCGImage: finalCG,
                                fullCGImage: finalCG,
                                pixelWidth: finalCG.width,
                                pixelHeight: finalCG.height,
                                scaleFactor: scale,
                                durationSeconds: nil,
                                colorSpaceName: colorSpaceLabel,
                                capturedAt: Date()
                            )
                            if showQuickAccess {
                                QuickAccessManager.shared.presentCapture(record)
                            } else {
                                QuickAccessManager.shared.recordHistoryOnly(record)
                            }
                            self.appViewModel?.showToast(
                                shouldCopy
                                    ? "已保存并复制「\(fileURL.lastPathComponent)」"
                                    : "已保存「\(fileURL.lastPathComponent)」"
                            )
                        } else {
                            if shouldCopy {
                                // 落盘失败时退化为仅复制图像，绝不向剪贴板写入损坏的文件 URL
                                NativeCaptureEngine.copyScreenshotToPasteboard(
                                    cgImage: finalCG,
                                    fileURL: fileURL,
                                    format: fmt,
                                    scaleFactor: scale,
                                    policy: .imageOnly,
                                    lossyQuality: q
                                )
                            }
                            self.appViewModel?.showToast("保存失败：目标目录无写入权限或磁盘空间不足")
                        }
                    }
                }
            }
        }
    }

    private func performOCR(
        _ outcome: OverlaySelectionOutcome,
        snapshots: [CGDirectDisplayID: FrozenDisplaySnapshot]
    ) {
        let prefs = CapturePreferences.shared
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let targetCG: CGImage
                switch outcome {
                case .rect(let rect, let did, _):
                    if !snapshots.isEmpty,
                       let cropped = NativeCaptureEngine.cropFrozenSnapshots(snapshots, appKitRect: rect, primaryDisplayID: did) {
                        targetCG = cropped.image
                    } else {
                        try? await Task.sleep(nanoseconds: 50_000_000)
                        targetCG = try await NativeCaptureEngine.shared.captureAreaLive(appKitRect: rect, showsCursor: false).image
                    }
                case .window(let target, let shadow):
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    targetCG = try await NativeCaptureEngine.shared.captureWindow(target: target, includeShadow: shadow, showsCursor: false).image
                case .display(let did, _):
                    if let snap = snapshots[did] {
                        targetCG = snap.image
                    } else if let screen = CaptureGeometry.screen(for: did) {
                        targetCG = try await NativeCaptureEngine.shared.captureDisplayImage(
                            screen: screen,
                            showsCursor: false,
                            includeOwnApp: prefs.includeOwnAppInCapture
                        ).image
                    } else {
                        return
                    }
                }

                let text = try await NativeCaptureEngine.recognizeText(in: targetCG)
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    self.appViewModel?.showToast("未识别到文字内容")
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(trimmed, forType: .string)
                    prefs.playShutterSoundIfEnabled()
                    self.appViewModel?.showToast("已识别并复制 \(trimmed.count) 个字符")
                }
            } catch {
                self.reportError(error, prefix: "OCR 识别失败")
            }
        }
    }

    private func finalizeScreenshot(
        image: CGImage,
        scaleFactor: CGFloat,
        kind: CapturedMediaKind,
        context: CaptureContext = .empty
    ) {
        let prefs = CapturePreferences.shared
        let format = prefs.imageFormat
        let resolvedCtx = context == .empty
            ? CaptureContext.fromFrontmostApp(pixelWidth: image.width, pixelHeight: image.height)
            : context
        let fileURL = prefs.makeOutputURL(kind: .screenshot, ext: format.fileExtension, context: resolvedCtx)
        let colorSpaceLabel = (image.colorSpace?.name as String?) ?? "Display P3"

        prefs.playShutterSoundIfEnabled()

        let shouldCopy = prefs.isAfterCaptureEnabled(.copyFile, for: .screenshot)
        let copyPolicy = prefs.clipboardPolicy
        let shouldShowQuickAccess = prefs.isAfterCaptureEnabled(.showQuickAccess, for: .screenshot)
        let shouldOpenAnnotate = prefs.isAfterCaptureEnabled(.openAnnotate, for: .screenshot)
        let jpegQual = prefs.jpegQuality
        let compactPreview = QuickAccessManager.downsampleCGImage(image, maxPixelSize: 480)

        // 先确保落盘完成再写入 .fileAndImage 剪贴板并弹出快览，彻底避免快览点击打开/钉图/OCR/复制读到空文件
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ok: Bool = autoreleasepool {
                NativeCaptureEngine.writeImageFile(
                    image,
                    to: fileURL,
                    format: format,
                    scaleFactor: scaleFactor,
                    lossyQuality: jpegQual
                )
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if ok {
                    prefs.recordCaptureHistoryURL(fileURL)
                    if shouldCopy {
                        NativeCaptureEngine.copyScreenshotToPasteboard(
                            cgImage: image,
                            fileURL: fileURL,
                            format: format,
                            scaleFactor: scaleFactor,
                            policy: copyPolicy,
                            lossyQuality: jpegQual
                        )
                    }
                    let record = CaptureRecord(
                        id: UUID(),
                        kind: kind,
                        url: fileURL,
                        thumbnailCGImage: compactPreview,
                        fullCGImage: shouldOpenAnnotate ? image : nil,
                        pixelWidth: image.width,
                        pixelHeight: image.height,
                        scaleFactor: scaleFactor,
                        durationSeconds: nil,
                        colorSpaceName: colorSpaceLabel,
                        capturedAt: Date()
                    )
                    if shouldShowQuickAccess {
                        QuickAccessManager.shared.presentCapture(record)
                    } else {
                        QuickAccessManager.shared.recordHistoryOnly(record)
                    }
                    if shouldOpenAnnotate {
                        self.openRecordInMainWindow(record)
                    }
                } else {
                    if shouldCopy {
                        NativeCaptureEngine.copyScreenshotToPasteboard(
                            cgImage: image,
                            fileURL: fileURL,
                            format: format,
                            scaleFactor: scaleFactor,
                            policy: .imageOnly,
                            lossyQuality: jpegQual
                        )
                    }
                    self.appViewModel?.showToast("保存失败：目标目录无写入权限或磁盘空间不足")
                    if shouldOpenAnnotate {
                        self.appViewModel?.collapseSidebarForFloatingOpen()
                        self.onOpenMainWindow?()
                        self.appViewModel?.openCapturedScreenshot(cgImage: image, url: nil)
                        self.appViewModel?.enterAnnotationMode()
                        self.appViewModel?.collapseSidebarForFloatingOpen()
                    }
                }
                LiteViewMemoryReclaimer.reclaimNow()
            }
        }
    }

    nonisolated private static func loadOrientedCGImage(from url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let raw = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
        guard orientation != 1 else { return raw }
        let orientedCI = CIImage(cgImage: raw).oriented(forExifOrientation: orientation)
        let ctx = CIContext(options: [.cacheIntermediates: false])
        let cs = raw.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return ctx.createCGImage(orientedCI, from: orientedCI.extent, format: .RGBA8, colorSpace: cs) ?? raw
    }

    func openRecordInMainWindow(_ record: CaptureRecord, enterAnnotation: Bool = false) {
        if record.fullCGImage == nil && !FileManager.default.fileExists(atPath: record.url.path) {
            appViewModel?.showToast("文件不存在或已被移动：\(record.url.lastPathComponent)")
            return
        }
        appViewModel?.collapseSidebarForFloatingOpen()
        onOpenMainWindow?()
        if record.isVideo {
            appViewModel?.open(url: record.url)
            appViewModel?.collapseSidebarForFloatingOpen()
            if enterAnnotation {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    self?.appViewModel?.enterVideoEditMode()
                    self?.appViewModel?.collapseSidebarForFloatingOpen()
                }
            }
        } else if let cg = record.fullCGImage {
            appViewModel?.openCapturedScreenshot(cgImage: cg, url: record.url)
            appViewModel?.collapseSidebarForFloatingOpen()
            if enterAnnotation {
                appViewModel?.enterAnnotationMode()
                appViewModel?.collapseSidebarForFloatingOpen()
            }
        } else if enterAnnotation {
            // 异步解码并按 EXIF 方向校正完整 CGImage 后再精确进入标注模式，彻底取代脆弱的 120ms 硬编码延时
            let targetURL = record.url
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                let loadedCG = Self.loadOrientedCGImage(from: targetURL)
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let cg = loadedCG {
                        self.appViewModel?.openCapturedScreenshot(cgImage: cg, url: targetURL)
                        self.appViewModel?.enterAnnotationMode()
                    } else {
                        self.appViewModel?.showToast("无法打开图片：文件已损坏或不可读")
                    }
                    self.appViewModel?.collapseSidebarForFloatingOpen()
                }
            }
        } else {
            appViewModel?.open(url: record.url)
            appViewModel?.collapseSidebarForFloatingOpen()
        }
    }

    func startCollageFromMenuBar() {
        let panel = NSOpenPanel()
        panel.title = "选择要拼图的图片"
        panel.prompt = "开始拼图"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.directoryURL = CapturePreferences.shared.activeSaveDirectoryURL

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            appViewModel?.collapseSidebarForFloatingOpen()
            onOpenMainWindow?()
            appViewModel?.enterCollageMode(withURLs: panel.urls)
        } else {
            LiquidGlassWindowConfigurator.hideDockIfNoVisibleStandardWindows()
        }
    }

    // MARK: - Delay HUD

    private var delayCancelGlobalEscMonitor: Any?
    private var delayCancelLocalEscMonitor: Any?

    private func installDelayCancelEscMonitor() {
        removeDelayCancelEscMonitor()
        delayCancelGlobalEscMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            Task { @MainActor [weak self] in
                self?.delayTask?.cancel()
                self?.closeDelayHUD()
            }
        }
        delayCancelLocalEscMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let cancelled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.delayTask != nil || self.delayHUDPanel != nil else { return false }
                self.delayTask?.cancel()
                self.closeDelayHUD()
                return true
            }
            return cancelled ? nil : event
        }
    }

    private func removeDelayCancelEscMonitor() {
        if let m = delayCancelGlobalEscMonitor {
            NSEvent.removeMonitor(m)
            delayCancelGlobalEscMonitor = nil
        }
        if let m = delayCancelLocalEscMonitor {
            NSEvent.removeMonitor(m)
            delayCancelLocalEscMonitor = nil
        }
    }

    private func showDelayHUD(secondsRemaining: Int) {
        if delayHUDPanel == nil {
            let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            let p = NSPanel(
                contentRect: NSRect(x: vf.midX - 60, y: vf.midY - 60, width: 120, height: 120),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.sharingType = .none
            p.collectionBehavior = [.canJoinAllSpaces, .transient]
            delayHUDPanel = p
        }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 120))
        let hosting = NSHostingView(
            rootView: VStack(spacing: 4) {
                Text("\(secondsRemaining)")
                    .font(.system(size: 46, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("准备截屏")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .frame(width: 120, height: 120)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.black.opacity(0.76)))
        )
        hosting.sizingOptions = []
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        delayHUDPanel?.contentView = container
        delayHUDPanel?.orderFrontRegardless()
    }

    private func closeDelayHUD() {
        removeDelayCancelEscMonitor()
        delayHUDPanel?.close()
        delayHUDPanel = nil
    }
}

// MARK: - Native AppKit NSStatusItem + NSMenu Controller（零桌面穿透 / 点其他菜单栏无缝切换 / 常驻秒开）

@MainActor
final class MenuBarPanelUIState: ObservableObject {
    enum TimedTileMode: Equatable {
        case collapsed
        case chooseCaptureKind
        case chooseDelaySeconds
    }

    @Published var timedTileMode: TimedTileMode = .collapsed
    @Published var menuSessionID: Int = 0
}

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    static let shared = MenuBarController()

    private var statusItem: NSStatusItem?
    private let statusMenu: NSMenu = {
        let menu = NSMenu()
        menu.autoenablesItems = false
        return menu
    }()
    private let contentMenuItem = NSMenuItem()
    private var hostingView: NSHostingView<MenuBarControlPopoverView>?
    private let panelUIState = MenuBarPanelUIState()

    private var onOpenMainWindow: (() -> Void)?
    private var onOpenSettings: (() -> Void)?
    private var cancellables = Set<AnyCancellable>()
    private var isInitialized = false
    private var isMenuOpen = false
    private var idleTeardownWorkItem: DispatchWorkItem?

    private override init() {
        super.init()
        statusMenu.delegate = self
    }

    func setup(
        viewModel: AppViewModel,
        openMainWindow: @escaping () -> Void,
        openSettings: @escaping () -> Void
    ) {
        CaptureWorkflowCoordinator.shared.appViewModel = viewModel
        CaptureWorkflowCoordinator.shared.onOpenMainWindow = openMainWindow
        CaptureWorkflowCoordinator.shared.onOpenCaptureSettings = openSettings
        self.onOpenMainWindow = openMainWindow
        self.onOpenSettings = openSettings

        guard !isInitialized else {
            setStatusItemVisible(CapturePreferences.shared.showMenuBarIcon)
            refreshStatusItemIcon()
            return
        }
        isInitialized = true

        installObservers()
        setStatusItemVisible(CapturePreferences.shared.showMenuBarIcon)
        refreshStatusItemIcon()
    }

    private func ensureMenuContent() {
        idleTeardownWorkItem?.cancel()
        idleTeardownWorkItem = nil
        if hostingView == nil {
            let rootView = MenuBarControlPopoverView(
                coordinator: CaptureWorkflowCoordinator.shared,
                prefs: CapturePreferences.shared,
                quickAccess: QuickAccessManager.shared,
                recording: NativeRecordingCoordinator.shared,
                uiState: panelUIState,
                onCloseMenu: { [weak self] in
                    self?.closeMenu()
                },
                onOpenMain: { [weak self] in
                    self?.onOpenMainWindow?()
                },
                onOpenSettings: { [weak self] in
                    self?.onOpenSettings?()
                }
            )
            let hv = NSHostingView(rootView: rootView)
            hv.sizingOptions = .intrinsicContentSize
            hv.translatesAutoresizingMaskIntoConstraints = true
            self.hostingView = hv
            contentMenuItem.view = hv
        }
        if statusMenu.items.first !== contentMenuItem {
            statusMenu.items = [contentMenuItem]
        }
        updateHostingViewSize()
    }

    /// 空闲常驻后台时卸载菜单栏 SwiftUI 宿主视图树与历史缩略图，释放约 6.5 MB 常驻内存；下次点击菜单栏时按需瞬间重建
    func releaseMenuContentIfClosed() {
        guard !isMenuOpen else { return }
        idleTeardownWorkItem?.cancel()
        idleTeardownWorkItem = nil
        contentMenuItem.view = nil
        hostingView?.removeFromSuperview()
        hostingView = nil
        statusMenu.removeAllItems()
        QuickAccessManager.shared.releaseRecentHistoryThumbnailsForIdle()
        CATransaction.flush()
        LiteViewMemoryReclaimer.scheduleDeepReclaim()
    }

    private func installObservers() {
        cancellables.removeAll()
        let prefs = CapturePreferences.shared
        let recording = NativeRecordingCoordinator.shared
        let quickAccess = QuickAccessManager.shared

        // 统一在 DispatchQueue.main 接收更新，确保 NSMenu 处于 NSEventTrackingRunLoopMode 期间录屏计时与状态依然实时刷新
        recording.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshStatusItemIcon()
                self?.scheduleHostingResize()
            }
            .store(in: &cancellables)

        recording.$elapsedSeconds
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                if NativeRecordingCoordinator.shared.isActive {
                    self?.refreshStatusItemIcon()
                }
            }
            .store(in: &cancellables)

        prefs.$recordingShowTimeOnMenuBar
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshStatusItemIcon()
            }
            .store(in: &cancellables)

        prefs.$menuBarIconSymbol
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshStatusItemIcon()
            }
            .store(in: &cancellables)

        prefs.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleHostingResize()
            }
            .store(in: &cancellables)

        quickAccess.$recentHistory
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleHostingResize()
            }
            .store(in: &cancellables)
    }

    func setStatusItemVisible(_ visible: Bool) {
        if visible {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                item.menu = statusMenu
                statusItem = item
            }
            refreshStatusItemIcon()
        } else if let existing = statusItem {
            NSStatusBar.system.removeStatusItem(existing)
            statusItem = nil
            releaseMenuContentIfClosed()
        }
    }

    func refreshStatusItemIcon() {
        guard let button = statusItem?.button else { return }
        let prefs = CapturePreferences.shared
        let recording = NativeRecordingCoordinator.shared

        switch recording.state {
        case .recording, .paused:
            let symbolName = recording.state == .paused ? "pause.circle.fill" : "record.circle.fill"
            let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
            let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Plane 正在录屏")?
                .withSymbolConfiguration(cfg)
            img?.isTemplate = true
            button.image = img
            button.imagePosition = prefs.recordingShowTimeOnMenuBar ? .imageLeading : .imageOnly
            if prefs.recordingShowTimeOnMenuBar {
                let text = " " + NativeRecordingCoordinator.formatDuration(recording.elapsedSeconds)
                let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                button.attributedTitle = NSAttributedString(string: text, attributes: [.font: font])
            } else {
                button.title = ""
            }
        default:
            let img: NSImage?
            if prefs.menuBarIconSymbol == LiteViewBrandIcon.customMenuBarIconID,
               let brandImg = LiteViewBrandIcon.menuBarTemplateImage(pointSize: 18) {
                img = brandImg
            } else {
                let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
                let symImg = (
                    NSImage(systemSymbolName: prefs.menuBarIconSymbol, accessibilityDescription: "Plane")
                    ?? NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Plane")
                )?.withSymbolConfiguration(cfg)
                symImg?.isTemplate = true
                img = symImg
            }
            button.image = img
            button.imagePosition = .imageOnly
            button.title = ""
        }
    }

    func closeMenu() {
        panelUIState.timedTileMode = .collapsed
        statusMenu.cancelTracking()
    }

    private func scheduleHostingResize() {
        guard isMenuOpen, hostingView != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isMenuOpen else { return }
            self.updateHostingViewSize()
        }
    }

    private func updateHostingViewSize() {
        guard let hv = hostingView else { return }
        hv.layoutSubtreeIfNeeded()
        let fit = hv.fittingSize
        let width: CGFloat = 332
        let height = max(72, ceil(fit.height))
        if abs(hv.frame.width - width) > 0.5 || abs(hv.frame.height - height) > 0.5 {
            hv.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
        }
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        idleTeardownWorkItem?.cancel()
        idleTeardownWorkItem = nil
        ensureMenuContent()
    }

    func menuWillOpen(_ menu: NSMenu) {
        idleTeardownWorkItem?.cancel()
        idleTeardownWorkItem = nil
        isMenuOpen = true
        QuickAccessManager.shared.isMenuBarPopoverVisible = true
        panelUIState.timedTileMode = .collapsed
        panelUIState.menuSessionID &+= 1
        ensureMenuContent()
        if CapturePreferences.shared.menuBarShowRecentHistory
            && !CapturePreferences.shared.menuBarCompactHistoryInBottomBar {
            QuickAccessManager.shared.hydrateRecentHistoryOnDemand()
        }
        updateHostingViewSize()
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        QuickAccessManager.shared.isMenuBarPopoverVisible = false
        panelUIState.timedTileMode = .collapsed
        panelUIState.menuSessionID &+= 1
        // 3 秒内连续点击菜单栏保持 0ms 热态；闲置 3 秒后自动卸载 SwiftUI 宿主与历史缩略图，将后台内存压至最低
        idleTeardownWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.releaseMenuContentIfClosed()
        }
        idleTeardownWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }
}

// MARK: - Native NSMenu Embedded Panel Content

struct MenuBarControlPopoverView: View {
    @ObservedObject var coordinator: CaptureWorkflowCoordinator
    @ObservedObject var prefs: CapturePreferences
    @ObservedObject var quickAccess: QuickAccessManager
    @ObservedObject var recording: NativeRecordingCoordinator
    @ObservedObject var uiState: MenuBarPanelUIState

    let onCloseMenu: () -> Void
    let onOpenMain: () -> Void
    let onOpenSettings: () -> Void

    private func closeMenuBarWindow() {
        uiState.timedTileMode = .collapsed
        onCloseMenu()
    }

    private var hasAnyScreenshotTool: Bool {
        prefs.menuBarShowScreenshotGroup && (
            prefs.menuBarToolAreaScreenshot ||
            prefs.menuBarToolAnnotatedScreenshot ||
            prefs.menuBarToolActiveWindowScreenshot ||
            prefs.menuBarToolWindowScreenshot ||
            prefs.menuBarToolFullscreenScreenshot ||
            prefs.menuBarToolTimedScreenshot ||
            prefs.menuBarToolScrollingCapture ||
            prefs.menuBarToolRepeatAreaScreenshot
        )
    }

    private var hasAnyScreenTool: Bool {
        prefs.menuBarShowToolsRow && (
            prefs.menuBarToolOCR ||
            prefs.menuBarToolColorPicker ||
            prefs.menuBarToolScreenRuler
        )
    }

    private var hasAnyRecordingTool: Bool {
        prefs.menuBarShowRecordingGroup && (
            prefs.menuBarToolAreaRecording ||
            prefs.menuBarToolWindowRecording ||
            prefs.menuBarToolFullscreenRecording
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 正在录屏状态横幅（区分 countdown / finalizing / recording / paused）
            if recording.isActive {
                let isCountdown: Bool = {
                    if case .countdown = recording.state { return true }
                    return false
                }()
                let isFinalizing = (recording.state == .finalizing)
                let controlsDisabled = isCountdown || isFinalizing
                let bannerDotColor: Color = {
                    if isCountdown { return Color.orange }
                    if isFinalizing { return Color.accentColor }
                    return recording.state == .paused ? Color.orange : Color(nsColor: .systemGreen)
                }()
                let bannerTitle: String = {
                    if isCountdown { return "准备录屏…" }
                    if isFinalizing { return "正在保存录屏…" }
                    return recording.state == .paused ? "已暂停录屏" : "正在录屏"
                }()

                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(bannerDotColor)
                            .frame(width: 8, height: 8)
                        Text(bannerTitle)
                            .font(.system(size: 12.5, weight: .semibold))
                        if !isCountdown && !isFinalizing {
                            Text(NativeRecordingCoordinator.formatDuration(recording.elapsedSeconds))
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            closeMenuBarWindow()
                            recording.stopRecording()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11.5, weight: .bold))
                                Text("完成")
                                    .font(.system(size: 12.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .frame(height: 28)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color(nsColor: .systemGreen).opacity(controlsDisabled ? 0.42 : 1.0))
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(controlsDisabled)
                    }

                    HStack(spacing: 6) {
                        menuBarRecordingActionButton(
                            title: recording.state == .paused ? "继续" : "暂停",
                            icon: recording.state == .paused ? "play.fill" : "pause.fill",
                            foreground: recording.state == .paused ? Color.orange : Color.primary,
                            isDisabled: controlsDisabled
                        ) {
                            recording.togglePauseResume()
                        }

                        menuBarRecordingActionButton(
                            title: "重录",
                            icon: "arrow.counterclockwise",
                            foreground: Color.primary,
                            isDisabled: controlsDisabled
                        ) {
                            closeMenuBarWindow()
                            recording.restartRecording()
                        }

                        menuBarRecordingActionButton(
                            title: "标注",
                            icon: "pencil.tip.crop.circle",
                            foreground: recording.isAnnotationToolbarVisible ? Color.accentColor : Color.primary,
                            isDisabled: controlsDisabled
                        ) {
                            closeMenuBarWindow()
                            recording.toggleLiveAnnotation()
                        }

                        menuBarRecordingActionButton(
                            title: isCountdown ? "取消" : "删除",
                            icon: isCountdown ? "xmark" : "trash",
                            foreground: Color.red,
                            isDisabled: isFinalizing
                        ) {
                            closeMenuBarWindow()
                            recording.discardRecording()
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .systemGreen).opacity(0.11))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color(nsColor: .systemGreen).opacity(0.24), lineWidth: 0.7)
                        )
                )
            }

            // 1. 截屏按钮区（取消顶栏，直接从截屏按钮开始排布；名称与快捷键单行对齐）
            if hasAnyScreenshotTool {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)],
                    spacing: 7
                ) {
                    let activeDelay = prefs.delaySeconds > 0 ? prefs.delaySeconds : 3
                    if prefs.menuBarToolAreaScreenshot {
                        actionTile(
                            title: "区域截图",
                            shortcut: GlobalCaptureHotkeyAction.areaScreenshot.shortcutLabel,
                            icon: "viewfinder"
                        ) {
                            runAfterDismiss { coordinator.startAreaScreenshot() }
                        }
                    }
                    if prefs.menuBarToolAnnotatedScreenshot {
                        actionTile(
                            title: "截图标注",
                            shortcut: GlobalCaptureHotkeyAction.annotatedScreenshot.shortcutLabel,
                            icon: "pencil.and.outline"
                        ) {
                            runAfterDismiss { coordinator.startAnnotatedScreenshot() }
                        }
                    }
                    if prefs.menuBarToolActiveWindowScreenshot {
                        actionTile(
                            title: "当前窗口",
                            shortcut: GlobalCaptureHotkeyAction.activeWindowScreenshot.shortcutLabel,
                            icon: "macwindow.on.rectangle"
                        ) {
                            runAfterDismiss(delayMs: 160) { coordinator.captureFrontmostWindow() }
                        }
                    }
                    if prefs.menuBarToolWindowScreenshot {
                        actionTile(
                            title: "窗口截图",
                            shortcut: GlobalCaptureHotkeyAction.windowScreenshot.shortcutLabel,
                            icon: "macwindow"
                        ) {
                            runAfterDismiss { coordinator.startWindowScreenshot() }
                        }
                    }
                    if prefs.menuBarToolFullscreenScreenshot {
                        actionTile(
                            title: "全屏截图",
                            shortcut: GlobalCaptureHotkeyAction.fullscreenScreenshot.shortcutLabel,
                            icon: "display"
                        ) {
                            runAfterDismiss(delayMs: 180) { coordinator.captureFullscreen(respectDelay: false) }
                        }
                    }
                    if prefs.menuBarToolTimedScreenshot {
                        timedScreenshotTile(activeDelay: activeDelay)
                    }
                    if prefs.menuBarToolScrollingCapture {
                        actionTile(
                            title: "长截图",
                            shortcut: GlobalCaptureHotkeyAction.scrollingCapture.shortcutLabel,
                            icon: "arrow.down.doc"
                        ) {
                            runAfterDismiss { coordinator.startScrollingCapture() }
                        }
                    }
                    if prefs.menuBarToolRepeatAreaScreenshot {
                        actionTile(
                            title: "重复区域",
                            shortcut: GlobalCaptureHotkeyAction.repeatLastArea.shortcutLabel,
                            icon: "arrow.uturn.backward.square"
                        ) {
                            runAfterDismiss(delayMs: 180) { coordinator.repeatLastAreaScreenshot() }
                        }
                    }
                }
            }

            // 2. 屏幕辅助工具（图标与文字同行）
            if hasAnyScreenTool {
                HStack(spacing: 7) {
                    if prefs.menuBarToolOCR {
                        horizontalToolTile(title: "OCR", icon: "text.viewfinder") {
                            runAfterDismiss { coordinator.startOCRCapture() }
                        }
                    }
                    if prefs.menuBarToolColorPicker {
                        horizontalToolTile(title: "取色", icon: "eyedropper") {
                            runAfterDismiss { coordinator.startColorPicker() }
                        }
                    }
                    if prefs.menuBarToolScreenRuler {
                        horizontalToolTile(title: "标尺", icon: "ruler") {
                            runAfterDismiss { coordinator.startScreenRuler() }
                        }
                    }
                }
            }

            // 3. 屏幕录制区
            if prefs.menuBarShowRecordingGroup {
                if hasAnyScreenshotTool || hasAnyScreenTool {
                    Divider().opacity(0.32)
                }

                VStack(spacing: 8) {
                    if hasAnyRecordingTool {
                        HStack(spacing: 7) {
                            if prefs.menuBarToolAreaRecording {
                                compactToolTile(title: "选区录屏", icon: "record.circle") {
                                    runAfterDismiss { coordinator.startRecordingSelection(windowFirst: false) }
                                }
                            }
                            if prefs.menuBarToolWindowRecording {
                                compactToolTile(title: "窗口录屏", icon: "macwindow.badge.plus") {
                                    runAfterDismiss { coordinator.startRecordingSelection(windowFirst: true) }
                                }
                            }
                            if prefs.menuBarToolFullscreenRecording {
                                compactToolTile(title: "全屏录屏", icon: "display.and.arrow.down") {
                                    runAfterDismiss(delayMs: 180) { coordinator.startFullscreenRecording() }
                                }
                            }
                        }
                    }

                    // 录屏下方快捷开关行：与上方一排录屏按钮左右齐平，波纹与麦克风互换位置（录屏进行中置灰禁用防止无效切换）
                    HStack(spacing: 7) {
                        recordingTogglePill(title: "系统声", icon: "speaker.wave.2.fill", isOn: $prefs.recordingSystemAudio)
                        recordingTogglePill(title: "波纹", icon: "cursorarrow.click.2", isOn: $prefs.recordingHighlightClicks)
                        recordingTogglePill(title: "摄像头", icon: "video.fill", isOn: $prefs.recordingCameraOverlay)
                        recordingTogglePill(title: "麦克风", icon: "mic.fill", isOn: $prefs.recordingMicrophone)
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(recording.isActive)
                    .opacity(recording.isActive ? 0.48 : 1.0)
                }
            }

            // 4. 捕获历史记录（展开态显示最左侧历史入口 + 右侧横向滚轮缩略图流；开启收起模式后隐藏此区并将历史按钮移入下方按钮栏）
            if prefs.menuBarShowRecentHistory && !prefs.menuBarCompactHistoryInBottomBar {
                Divider().opacity(0.32)

                let recentItems = Array(quickAccess.recentHistory.prefix(10))
                HStack(spacing: 7) {
                    if prefs.menuBarShowHistoryEntryButton {
                        Button {
                            closeMenuBarWindow()
                            coordinator.openCaptureHistoryInMainWindow()
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                Text("历史")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Color.primary)
                            }
                            .frame(width: 46, height: 50)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(0.065))
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    if recentItems.isEmpty {
                        HStack(spacing: 6) {
                            Spacer()
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 13))
                                .foregroundStyle(.tertiary)
                            Text("暂无捕获记录")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.04)))
                    } else {
                        RecentHistoryWheelScrollView(items: recentItems) { rec in
                            closeMenuBarWindow()
                            coordinator.openRecordInMainWindow(rec)
                        }
                        .frame(height: 54)
                    }
                }
            }

            // 5. 底部独立功能图标栏（按用户在设置中配置的开关与排序顺序显示）
            let enabledBottomActions = prefs.orderedEnabledMenuBarIndependentActions
            if !enabledBottomActions.isEmpty {
                Divider().opacity(0.32)
                HStack(spacing: 10) {
                    ForEach(Array(enabledBottomActions.enumerated()), id: \.element.id) { idx, action in
                        bottomIconButton(
                            icon: action.iconName,
                            isDestructive: action.isDestructive
                        ) {
                            performIndependentBottomAction(action)
                        }
                        if idx < enabledBottomActions.count - 1 {
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: 332)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func performIndependentBottomAction(_ action: MenuBarIndependentActionKind) {
        switch action {
        case .captureHistory:
            closeMenuBarWindow()
            coordinator.openCaptureHistoryInMainWindow()
        case .openMain:
            closeMenuBarWindow()
            coordinator.openCaptureHistoryInMainWindow()
        case .openSettings:
            closeMenuBarWindow()
            openAboutSettingsTabWithoutFlash(subTab: 0, autoCheckUpdates: false)
        case .openCollage:
            runAfterDismiss {
                coordinator.startCollageFromMenuBar()
            }
        case .checkUpdates:
            closeMenuBarWindow()
            openAboutSettingsTabWithoutFlash(subTab: 1, autoCheckUpdates: true)
        case .quitApp:
            NSApp.terminate(nil)
        }
    }

    private func openAboutSettingsTabWithoutFlash(subTab: Int, autoCheckUpdates: Bool) {
        let nav = SettingsNavigationState.shared
        nav.aboutSubTab = subTab
        nav.shouldAutoTriggerUpdateCheck = autoCheckUpdates
        nav.selectedTab = .about

        if let existing = NSApp.windows.first(where: { $0.identifier?.rawValue == "LiteViewSettingsWindow" }) {
            nav.isSettingsWindowVisible = true
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            onOpenSettings()
            nav.selectedTab = .about
        }
    }

    private func runAfterDismiss(delayMs: Int = 150, _ work: @escaping () -> Void) {
        closeMenuBarWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) {
            work()
        }
    }

    private func actionTile(
        title: String,
        shortcut: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        MenuBarInteractiveTile(resetToken: uiState.menuSessionID, action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)

                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if !shortcut.isEmpty {
                    Text(shortcut)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
        }
    }

    /// 延时截图按钮：点击本体原地展开「区域 | 全屏」；点击右侧箭头原地展开「3s | 5s | 10s」选时长；点击其他任意区域自动收起
    @ViewBuilder
    private func timedScreenshotTile(activeDelay: Int) -> some View {
        switch uiState.timedTileMode {
        case .chooseCaptureKind:
            HStack(spacing: 4) {
                Button {
                    uiState.timedTileMode = .collapsed
                    runAfterDismiss(delayMs: 120) {
                        coordinator.captureAreaWithDelay(seconds: activeDelay)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "viewfinder")
                            .font(.system(size: 11, weight: .semibold))
                        Text("区域")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    uiState.timedTileMode = .collapsed
                    runAfterDismiss(delayMs: 120) {
                        coordinator.captureFullscreen(respectDelay: false, explicitDelaySeconds: activeDelay)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "display")
                            .font(.system(size: 11, weight: .semibold))
                        Text("全屏")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(Color.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.11)))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .background(
                TimedCaptureOutsideClickCollapseProbe {
                    uiState.timedTileMode = .collapsed
                }
            )

        case .chooseDelaySeconds:
            HStack(spacing: 4) {
                ForEach([3, 5, 10], id: \.self) { sec in
                    let isSelected = activeDelay == sec
                    Button {
                        prefs.delaySeconds = sec
                        uiState.timedTileMode = .collapsed
                    } label: {
                        Text("\(sec)s")
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium).monospacedDigit())
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.08))
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(
                TimedCaptureOutsideClickCollapseProbe {
                    uiState.timedTileMode = .collapsed
                }
            )

        case .collapsed:
            HStack(spacing: 0) {
                Button {
                    uiState.timedTileMode = .chooseCaptureKind
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "timer")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 18)
                        Text("延时 \(activeDelay)s")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().frame(height: 16).opacity(0.28)

                Button {
                    uiState.timedTileMode = .chooseDelaySeconds
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
    }

    private func horizontalToolTile(title: String, icon: String, action: @escaping () -> Void) -> some View {
        MenuBarInteractiveTile(resetToken: uiState.menuSessionID, action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 34)
        }
    }

    private func compactToolTile(title: String, icon: String, action: @escaping () -> Void) -> some View {
        MenuBarInteractiveTile(resetToken: uiState.menuSessionID, action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 48)
        }
    }

    private func recordingTogglePill(title: String, icon: String, isOn: Binding<Bool>) -> some View {
        let active = isOn.wrappedValue
        return Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(active ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func menuBarRecordingActionButton(
        title: String,
        icon: String,
        foreground: Color,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.075))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .opacity(isDisabled ? 0.42 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private func bottomIconButton(
        icon: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        MenuBarBottomIconButton(
            icon: icon,
            isDestructive: isDestructive,
            resetToken: uiState.menuSessionID,
            action: action
        )
    }
}

/// NSMenu 模态追踪下原生不残留的 AppKit 悬停追踪视图（使用 .activeAlways 确保菜单内悬停丝滑响应且移出必复位）
private struct MenuBarHoverTracker: NSViewRepresentable {
    let onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingNSView {
        let v = TrackingNSView()
        v.onHoverChanged = onHoverChanged
        return v
    }

    func updateNSView(_ nsView: TrackingNSView, context: Context) {
        nsView.onHoverChanged = onHoverChanged
    }

    final class TrackingNSView: NSView {
        var onHoverChanged: ((Bool) -> Void)?
        private var trackingAreaRef: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let old = trackingAreaRef {
                removeTrackingArea(old)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingAreaRef = area
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                onHoverChanged?(false)
            }
        }

        override func mouseEntered(with event: NSEvent) {
            onHoverChanged?(true)
        }

        override func mouseExited(with event: NSEvent) {
            onHoverChanged?(false)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

/// 监听延时截图展开态下对菜单内其他区域的点击：一旦点击位置不在该格内，立即收起恢复为延迟按钮
private struct TimedCaptureOutsideClickCollapseProbe: NSViewRepresentable {
    let onOutsideClick: () -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onOutsideClick = onOutsideClick
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.onOutsideClick = onOutsideClick
    }

    final class ProbeView: NSView {
        var onOutsideClick: (() -> Void)?
        private var localMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installMonitorIfNeeded()
            } else {
                removeMonitor()
            }
        }

        deinit {
            if let m = localMonitor {
                NSEvent.removeMonitor(m)
            }
        }

        private func installMonitorIfNeeded() {
            guard localMonitor == nil else { return }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let win = self.window, event.window === win else { return event }
                let ptInSelf = self.convert(event.locationInWindow, from: nil)
                if !self.bounds.insetBy(dx: -2, dy: -2).contains(ptInSelf) {
                    DispatchQueue.main.async { [weak self] in
                        self?.onOutsideClick?()
                    }
                }
                return event
            }
        }

        private func removeMonitor() {
            if let m = localMonitor {
                NSEvent.removeMonitor(m)
                localMonitor = nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

private struct MenuBarInteractiveTile<Content: View>: View {
    let resetToken: Int
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            content()
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(isHovered ? 0.11 : 0.06))
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .background(MenuBarHoverTracker { isHovered = $0 })
        .onChange(of: resetToken) { _, _ in
            isHovered = false
        }
    }
}

private struct MenuBarBottomIconButton: View {
    let icon: String
    var isDestructive: Bool = false
    let resetToken: Int
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(
                    isHovered
                        ? (isDestructive ? Color.red : Color.primary)
                        : Color.secondary
                )
                .frame(width: 34, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(
                            isHovered
                                ? (isDestructive ? Color.red.opacity(0.12) : Color.primary.opacity(0.09))
                                : Color.primary.opacity(0.04)
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .background(MenuBarHoverTracker { isHovered = $0 })
        .onChange(of: resetToken) { _, _ in
            isHovered = false
        }
    }
}

// MARK: - Recent History Horizontal Wheel Scroller (Mouse Wheel → Horizontal Scroll)

private struct RecentHistoryWheelScrollView: NSViewRepresentable {
    let items: [CaptureRecord]
    let onSelect: (CaptureRecord) -> Void

    func makeNSView(context: Context) -> HorizontalWheelNSScrollView {
        let scrollView = HorizontalWheelNSScrollView()
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .allowed

        let hosting = NSHostingView(rootView: makeContentView())
        hosting.translatesAutoresizingMaskIntoConstraints = true
        let fit = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: fit)
        scrollView.documentView = hosting
        context.coordinator.hostingView = hosting
        context.coordinator.lastSignature = currentSignature
        return scrollView
    }

    func updateNSView(_ nsView: HorizontalWheelNSScrollView, context: Context) {
        let sig = currentSignature
        guard context.coordinator.lastSignature != sig else { return }
        context.coordinator.lastSignature = sig
        if let hosting = context.coordinator.hostingView {
            hosting.rootView = makeContentView()
            let fit = hosting.fittingSize
            if abs(hosting.frame.width - fit.width) > 0.5 || abs(hosting.frame.height - fit.height) > 0.5 {
                hosting.frame = NSRect(origin: .zero, size: fit)
            }
        }
    }

    private var currentSignature: String {
        items.map { "\($0.id.uuidString):\($0.url.path):\($0.thumbnailCGImage != nil ? 1 : 0)" }.joined(separator: "|")
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var hostingView: NSHostingView<AnyView>?
        var lastSignature: String = ""
    }

    private func makeContentView() -> AnyView {
        AnyView(
            HStack(spacing: 7) {
                ForEach(items) { rec in
                    Button {
                        onSelect(rec)
                    } label: {
                        recentThumbView(rec)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        )
    }

    @ViewBuilder
    private func recentThumbView(_ rec: CaptureRecord) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if let cg = rec.thumbnailCGImage {
                let rep = NSBitmapImageRep(cgImage: cg)
                let ptSz = NSSize(
                    width: CGFloat(cg.width) / max(rec.scaleFactor, 1),
                    height: CGFloat(cg.height) / max(rec.scaleFactor, 1)
                )
                let img: NSImage = {
                    rep.size = ptSz
                    let ns = NSImage(size: ptSz)
                    ns.addRepresentation(rep)
                    return ns
                }()
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 76, height: 50)
                    .clipped()
            } else {
                Color.black.opacity(0.3)
                    .frame(width: 76, height: 50)
            }
            if rec.isVideo {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .padding(3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.8)
        )
    }
}

private final class HorizontalWheelNSScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let deltaX = event.scrollingDeltaX
        let deltaY = event.scrollingDeltaY
        // 鼠标滚轮（deltaY）和触控板横滑（deltaX）均转换为平滑的水平滚动，且不向外冒泡
        let effectiveDelta = abs(deltaX) > abs(deltaY) ? deltaX : deltaY
        guard abs(effectiveDelta) > 0.01, let docView = documentView else { return }

        let maxOffsetX = max(0, docView.bounds.width - contentView.bounds.width)
        guard maxOffsetX > 0 else { return }

        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 14.0
        let currentX = contentView.bounds.origin.x
        let nextX = max(0, min(maxOffsetX, currentX - effectiveDelta * multiplier))
        contentView.scroll(to: NSPoint(x: nextX, y: 0))
        reflectScrolledClipView(contentView)
    }
}
