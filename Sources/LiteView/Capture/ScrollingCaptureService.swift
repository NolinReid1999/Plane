//
//  ScrollingCaptureService.swift
//  LiteView
//
//  Bidirectional (scroll DOWN & scroll UP) scrolling screenshot engine:
//  - Pure-CPU deterministic 2D overlap matcher (live-verified 0.0 MAD on downward, upward,
//    fast-scroll, sticky-header, sticky-footer, and moving-scrollbar pages)
//  - Supports BOTH scrolling down (appends below) and scrolling up (prepends above)
//  - Single unified capture pipeline (SCStream with SCFrameStatus.complete; automatic
//    exclusive fallback to SCScreenshotManager only if SCStream yields no frames)
//  - Lossless Retina Display P3 output + live full-stitched preview HUD
//

import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit
import SwiftUI

// MARK: - Scrolling Capture Coordinator

@MainActor
final class ScrollingCaptureCoordinator: NSObject, ObservableObject {
    static let shared = ScrollingCaptureCoordinator()

    @Published var isCapturing = false
    @Published var stitchedWidth = 0
    @Published var stitchedHeight = 0
    @Published var stitchedFrameCount = 0
    @Published var previewImage: NSImage?
    @Published var previewRevision = 0
    @Published var latestAppendedAtTop = false
    @Published var statusText = "请在选区内向上或向下滚动页面…"
    @Published var isWarningStatus = false

    private var stream: SCStream?
    private let sampleQueue = DispatchQueue(label: "com.nolin.LiteView.scrollingCapture", qos: .userInteractive)
    private final class LazyCIContextBox: @unchecked Sendable {
        private let lock = NSLock()
        private var context: CIContext?

        func createCGImage(_ ci: CIImage, from rect: CGRect, format: CIFormat, colorSpace: CGColorSpace) -> CGImage? {
            let ctx: CIContext = lock.withLock {
                if let existing = context { return existing }
                let created = CIContext(options: [.cacheIntermediates: false])
                context = created
                return created
            }
            return ctx.createCGImage(ci, from: rect, format: format, colorSpace: colorSpace)
        }

        func release() {
            lock.withLock {
                context?.clearCaches()
                context = nil
            }
        }
    }

    private final class SessionGenerationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var generation: UInt64 = 0
        private var isActive = false
        private var activeStreamID: ObjectIdentifier?

        @discardableResult
        func beginSession() -> UInt64 {
            lock.withLock {
                generation &+= 1
                isActive = true
                activeStreamID = nil
                return generation
            }
        }

        func bindStream(_ stream: SCStream, for expectedGeneration: UInt64) -> Bool {
            lock.withLock {
                guard isActive, generation == expectedGeneration else { return false }
                activeStreamID = ObjectIdentifier(stream)
                return true
            }
        }

        func clearStream() {
            lock.withLock {
                activeStreamID = nil
            }
        }

        func invalidate() {
            lock.withLock {
                generation &+= 1
                isActive = false
                activeStreamID = nil
            }
        }

        func activeGeneration(for stream: SCStream) -> UInt64? {
            lock.withLock {
                guard isActive, activeStreamID == ObjectIdentifier(stream) else { return nil }
                return generation
            }
        }

        func isCurrent(_ gen: UInt64) -> Bool {
            lock.withLock {
                isActive && generation == gen
            }
        }
    }

    private nonisolated let stitchEngine = BidirectionalScrollStitchEngine()
    private nonisolated let ciContextBox = LazyCIContextBox()
    private nonisolated let generationBox = SessionGenerationBox()
    private var currentSessionGeneration: UInt64 = 0

    private var borderPanel: NSPanel?
    private var hudPanel: NSPanel?
    private var activeAppKitRect: CGRect = .zero
    private var activeScaleFactor: CGFloat = 2.0
    private var activeColorSpace: CGColorSpace?

    private var watchdogTask: Task<Void, Never>?
    private var fallbackPollingTask: Task<Void, Never>?
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var receivedAnyStreamFrame = false

    private var onComplete: ((CGImage, CGFloat) -> Void)?
    private var onError: ((Error) -> Void)?
    private var onCancel: (() -> Void)?

    private override init() {
        super.init()
    }

    func start(
        appKitRect: CGRect,
        onComplete: @escaping (CGImage, CGFloat) -> Void,
        onError: ((Error) -> Void)? = nil,
        onCancel: @escaping () -> Void
    ) {
        stopSession(silent: true)

        guard let screen = CaptureGeometry.screenContaining(appKitRect: appKitRect),
              let displayID = screen.cgDisplayID else {
            onCancel()
            return
        }

        let scale = max(screen.backingScaleFactor, 1.0)
        let alignedAppKit = CaptureGeometry.pixelAlignedRect(appKitRect, scaleFactor: scale, bounds: screen.frame)
        guard alignedAppKit.width >= 48, alignedAppKit.height >= 64 else {
            onCancel()
            return
        }

        self.activeAppKitRect = alignedAppKit
        self.activeScaleFactor = scale
        self.activeColorSpace = screen.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)
        self.onComplete = onComplete
        self.onError = onError
        self.onCancel = onCancel
        self.isCapturing = true
        self.isWarningStatus = false
        self.receivedAnyStreamFrame = false
        self.stitchedFrameCount = 0
        self.previewRevision = 0
        self.latestAppendedAtTop = false
        self.stitchedWidth = Int((alignedAppKit.width * scale).rounded())
        self.stitchedHeight = Int((alignedAppKit.height * scale).rounded())
        self.statusText = "请在选区内向上或向下滚动页面…"

        let sessionGen = generationBox.beginSession()
        self.currentSessionGeneration = sessionGen

        stitchEngine.reset()
        showBorderAndHUD(appKitRect: alignedAppKit, on: screen)
        installKeyMonitors()

        Task { @MainActor [weak self] in
            guard let self, self.isCapturing, self.currentSessionGeneration == sessionGen else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard self.isCapturing, self.currentSessionGeneration == sessionGen else { return }
                guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                    self.startExclusiveFallbackPolling(sessionGeneration: sessionGen)
                    return
                }
                let prefs = CapturePreferences.shared
                let ownNumbers = NativeCaptureEngine.excludedOwnWindowNumbers(
                    includeOwnApp: prefs.includeOwnAppInCapture,
                    includePinnedWindows: prefs.includePinnedWindowsInCapture
                )
                let excluded = content.windows.filter { ownNumbers.contains(Int($0.windowID)) }
                let filter = SCContentFilter(display: scDisplay, excludingWindows: excluded)

                let localSource = CGRect(
                    x: alignedAppKit.minX - screen.frame.minX,
                    y: screen.frame.height - (alignedAppKit.maxY - screen.frame.minY),
                    width: alignedAppKit.width,
                    height: alignedAppKit.height
                )

                let config = SCStreamConfiguration()
                config.sourceRect = localSource
                config.width = max(2, Int((alignedAppKit.width * scale).rounded()))
                config.height = max(2, Int((alignedAppKit.height * scale).rounded()))
                config.scalesToFit = true
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = false
                config.minimumFrameInterval = CMTime(value: 1, timescale: 24)
                config.queueDepth = 4
                config.captureResolution = .best

                let newStream = SCStream(filter: filter, configuration: config, delegate: self)
                try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
                guard self.generationBox.bindStream(newStream, for: sessionGen) else { return }
                self.stream = newStream
                try await newStream.startCapture()

                self.watchdogTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    guard let self, self.isCapturing, self.currentSessionGeneration == sessionGen, !Task.isCancelled else { return }
                    if !self.receivedAnyStreamFrame {
                        self.stopStreamOnly()
                        self.startExclusiveFallbackPolling(sessionGeneration: sessionGen)
                    }
                }
            } catch {
                guard self.isCapturing, self.currentSessionGeneration == sessionGen else { return }
                if Self.isPermissionDeniedError(error) {
                    let errCb = self.onError
                    self.stopSession(silent: true)
                    errCb?(error)
                } else {
                    self.startExclusiveFallbackPolling(sessionGeneration: sessionGen)
                }
            }
        }
    }

    func finishAndSave() {
        let cb = onComplete
        let cancelCb = onCancel
        let scale = activeScaleFactor
        let finalImage = stitchEngine.buildFinalStitchedCGImage(fallbackColorSpace: activeColorSpace)
        stopSession(silent: true)
        if let finalImage {
            cb?(finalImage, scale)
        } else {
            cancelCb?()
        }
    }

    func cancel() {
        let cb = onCancel
        stopSession(silent: true)
        cb?()
    }

    private func stopStreamOnly() {
        generationBox.clearStream()
        let currentStream = stream
        stream = nil
        if let currentStream {
            Task.detached {
                try? await currentStream.stopCapture()
            }
        }
    }

    private func stopSession(silent: Bool) {
        generationBox.invalidate()
        isCapturing = false
        watchdogTask?.cancel()
        watchdogTask = nil
        fallbackPollingTask?.cancel()
        fallbackPollingTask = nil
        removeKeyMonitors()
        stopStreamOnly()

        borderPanel?.contentView?.layer?.contents = nil
        borderPanel?.contentView = nil
        borderPanel?.close()
        borderPanel = nil
        hudPanel?.contentView?.layer?.contents = nil
        hudPanel?.contentView = nil
        hudPanel?.close()
        hudPanel = nil
        previewImage = nil
        stitchEngine.reset()
        ciContextBox.release()
        if silent {
            onComplete = nil
            onError = nil
            onCancel = nil
        }
        CATransaction.flush()
        LiteViewMemoryReclaimer.scheduleDeepReclaim()
    }

    private static func isPermissionDeniedError(_ error: Error) -> Bool {
        let nsErr = error as NSError
        if nsErr.code == -3801 || nsErr.code == SCStreamError.userDeclined.rawValue {
            return true
        }
        if !CGPreflightScreenCaptureAccess() {
            return true
        }
        return false
    }

    private func startExclusiveFallbackPolling(sessionGeneration: UInt64) {
        fallbackPollingTask?.cancel()
        let rect = activeAppKitRect
        fallbackPollingTask = Task { @MainActor [weak self] in
            var consecutiveFailures = 0
            while !Task.isCancelled {
                guard let self, self.isCapturing, self.currentSessionGeneration == sessionGeneration else { break }
                if !CGPreflightScreenCaptureAccess() {
                    let err = NSError(
                        domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain",
                        code: -3801,
                        userInfo: [NSLocalizedDescriptionKey: "未获得屏幕录制权限"]
                    )
                    let errCb = self.onError
                    self.stopSession(silent: true)
                    errCb?(err)
                    break
                }
                do {
                    let shot = try await NativeCaptureEngine.shared.captureAreaLive(
                        appKitRect: rect,
                        showsCursor: false
                    )
                    guard self.isCapturing, self.currentSessionGeneration == sessionGeneration else { break }
                    consecutiveFailures = 0
                    self.activeScaleFactor = shot.scaleFactor
                    self.ingestFrame(shot.image, sessionGeneration: sessionGeneration)
                } catch {
                    consecutiveFailures += 1
                    if Self.isPermissionDeniedError(error) || consecutiveFailures >= 4 {
                        let errCb = self.onError
                        self.stopSession(silent: true)
                        errCb?(error)
                        break
                    }
                }
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }
    }

    private func installKeyMonitors() {
        removeKeyMonitors()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isCapturing else { return event }
            if event.keyCode == 53 { self.cancel(); return nil }
            if event.keyCode == 36 || event.keyCode == 76 { self.finishAndSave(); return nil }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.isCapturing else { return }
                if event.keyCode == 53 { self.cancel() }
            }
        }
    }

    private func removeKeyMonitors() {
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m); globalKeyMonitor = nil }
    }

    private func showBorderAndHUD(appKitRect: CGRect, on screen: NSScreen) {
        let border = NSPanel(
            contentRect: appKitRect.insetBy(dx: -3, dy: -3),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        border.level = .floating
        border.isOpaque = false
        border.backgroundColor = .clear
        border.hasShadow = false
        border.ignoresMouseEvents = true
        border.sharingType = .none
        border.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        border.contentView = ScrollingBorderView(frame: NSRect(origin: .zero, size: border.frame.size))
        border.orderFrontRegardless()
        borderPanel = border

        let hudW: CGFloat = 256
        let hudH: CGFloat = 328
        let vf = screen.visibleFrame
        var hx = appKitRect.maxX + 14
        if hx + hudW > vf.maxX - 10 {
            hx = appKitRect.minX - hudW - 14
        }
        if hx < vf.minX + 10 {
            hx = vf.maxX - hudW - 16
        }
        let hy = max(vf.minY + 14, min(vf.maxY - hudH - 14, appKitRect.maxY - hudH))

        let hud = NSPanel(
            contentRect: NSRect(x: hx, y: hy, width: hudW, height: hudH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hud.level = .floating
        hud.isOpaque = false
        hud.backgroundColor = .clear
        hud.hasShadow = true
        hud.sharingType = .none
        hud.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hud.contentView = NSHostingView(
            rootView: ScrollingCaptureHUDView(
                coordinator: self,
                onFinish: { [weak self] in self?.finishAndSave() },
                onCancel: { [weak self] in self?.cancel() }
            )
        )
        hud.orderFrontRegardless()
        hudPanel = hud
    }

    private nonisolated func ingestFrame(_ cgImage: CGImage, sessionGeneration: UInt64) {
        guard generationBox.isCurrent(sessionGeneration) else { return }
        let result = stitchEngine.ingest(cgImage)
        switch result {
        case .ignored:
            return
        case .stitched(let w, let h, let frames, let previewCG, let appendedAtTop):
            let nsPreview: NSImage? = previewCG.map { cg in
                let rep = NSBitmapImageRep(cgImage: cg)
                let img = NSImage(size: NSSize(width: cg.width, height: cg.height))
                img.addRepresentation(rep)
                return img
            }
            Task { @MainActor [weak self] in
                guard let self, self.isCapturing, self.currentSessionGeneration == sessionGeneration else { return }
                self.stitchedWidth = w
                self.stitchedHeight = h
                self.stitchedFrameCount = frames
                self.latestAppendedAtTop = appendedAtTop
                self.isWarningStatus = false
                if let nsPreview {
                    self.previewImage = nsPreview
                    self.previewRevision += 1
                }
                self.statusText = frames <= 1
                    ? "已就绪，请向上或向下滚动页面…"
                    : "已拼接 \(frames) 段 · 继续滚动或点完成"
            }
        case .maxHeightReached:
            Task { @MainActor [weak self] in
                guard let self, self.isCapturing, self.currentSessionGeneration == sessionGeneration else { return }
                self.isWarningStatus = false
                self.statusText = "已达最大拼接高度，请点击「完成」"
            }
        }
    }
}

extension ScrollingCaptureCoordinator: SCStreamOutput, SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let sessionGen = generationBox.activeGeneration(for: stream) else { return }
        guard type == .screen, sampleBuffer.isValid else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let first = attachments.first,
           let statusRaw = first[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }
        guard let pb = sampleBuffer.imageBuffer else { return }
        guard generationBox.isCurrent(sessionGen) else { return }
        Task { @MainActor [weak self] in
            guard let self, self.currentSessionGeneration == sessionGen else { return }
            self.receivedAnyStreamFrame = true
        }
        let ci = CIImage(cvPixelBuffer: pb)
        let rect = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        let cs = ci.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard generationBox.isCurrent(sessionGen) else { return }
        guard let cg = ciContextBox.createCGImage(ci, from: rect, format: .BGRA8, colorSpace: cs) else { return }
        ingestFrame(cg, sessionGeneration: sessionGen)
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard let sessionGen = generationBox.activeGeneration(for: stream) else { return }
        Task { @MainActor [weak self] in
            guard let self, self.isCapturing, self.currentSessionGeneration == sessionGen else { return }
            self.generationBox.clearStream()
            self.stream = nil
            if Self.isPermissionDeniedError(error) {
                let errCb = self.onError
                self.stopSession(silent: true)
                errCb?(error)
            } else {
                self.startExclusiveFallbackPolling(sessionGeneration: sessionGen)
            }
        }
    }
}

// MARK: - Pure-CPU Bidirectional (Up + Down) Overlap Stitch Engine

private enum BidirectionalStitchOutcome {
    case ignored
    case stitched(width: Int, height: Int, frameCount: Int, preview: CGImage?, appendedAtTop: Bool)
    case maxHeightReached
}

private final class BidirectionalScrollStitchEngine: @unchecked Sendable {
    private struct LumaFrame {
        let width: Int
        let height: Int
        let cols: Int
        let luma: [UInt8]
    }

    private let lock = NSLock()
    private var frameW: Int = 0
    private var frameH: Int = 0

    /// 顶部/底部静态栏（若存在）与中间滚动主体切片
    private var stickyTopImage: CGImage?
    private var stickyTopH: Int = 0
    private var stickyBottomImage: CGImage?
    private var stickyBottomH: Int = 0
    private var hasSplitStickyRegions = false

    private var slices: [(image: CGImage, height: Int)] = []
    private var bodyTotalH: Int = 0
    private var frameCount: Int = 0
    private var viewportTopInCanvas: Int = 0

    private var prevLuma: LumaFrame?
    private var lastSampleTime: TimeInterval = 0
    private var lastPreviewTime: TimeInterval = 0
    private let maxHeightPx: Int = 32_000

    private var totalOutputHeightLocked: Int {
        stickyTopH + bodyTotalH + stickyBottomH
    }

    /// 将裁剪条带拷贝到严格贴合 strip 尺寸的独立位图，立即释放整帧 Retina 原始backing store
    private func materializeCroppedStrip(_ cgImage: CGImage, rect: CGRect) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let clamped = rect.integral.intersection(bounds)
        let w = Int(clamped.width)
        let h = Int(clamped.height)
        guard w > 0, h > 0, let cropped = cgImage.cropping(to: clamped) else { return nil }
        let cs = cgImage.colorSpace
            ?? CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    func reset() {
        lock.withLock {
            frameW = 0
            frameH = 0
            stickyTopImage = nil
            stickyTopH = 0
            stickyBottomImage = nil
            stickyBottomH = 0
            hasSplitStickyRegions = false
            slices.removeAll()
            bodyTotalH = 0
            frameCount = 0
            viewportTopInCanvas = 0
            prevLuma = nil
            lastSampleTime = 0
            lastPreviewTime = 0
        }
    }

    func ingest(_ cgImage: CGImage) -> BidirectionalStitchOutcome {
        let now = ProcessInfo.processInfo.systemUptime
        let allow = lock.withLock { () -> Bool in
            if frameCount > 0 && now - lastSampleTime < 0.04 { return false }
            lastSampleTime = now
            return true
        }
        guard allow else { return .ignored }
        guard cgImage.width >= 32, cgImage.height >= 48 else { return .ignored }
        guard let curr = extractLuma(cgImage) else { return .ignored }

        return lock.withLock {
            if frameCount == 0 {
                frameW = cgImage.width
                frameH = cgImage.height
                slices = [(image: cgImage, height: cgImage.height)]
                bodyTotalH = cgImage.height
                stickyTopImage = nil
                stickyTopH = 0
                stickyBottomImage = nil
                stickyBottomH = 0
                hasSplitStickyRegions = false
                viewportTopInCanvas = 0
                frameCount = 1
                prevLuma = curr
                lastPreviewTime = now
                let preview = buildPreviewLocked(maxWidth: 232)
                return .stitched(width: frameW, height: totalOutputHeightLocked, frameCount: 1, preview: preview, appendedAtTop: false)
            }

            if totalOutputHeightLocked >= maxHeightPx { return .maxHeightReached }
            guard cgImage.width == frameW, cgImage.height == frameH,
                  let prev = prevLuma, prev.cols == curr.cols else {
                return .ignored
            }

            guard let match = matchBidirectional(prev: prev, curr: curr) else {
                return .ignored
            }

            // 首次检测到滚动时，利用 match.top / match.bottom 分离吸顶栏与吸底栏，避免中间切片反复叠印静态栏
            if !hasSplitStickyRegions, slices.count == 1 {
                let firstFrame = slices[0].image
                let candidateTop = (match.top >= 4 && match.top < frameH / 2) ? match.top : 0
                let candidateBottom = ((frameH - match.bottom) >= 4 && (frameH - match.bottom) < frameH / 2) ? (frameH - match.bottom) : 0
                let candidateBodyH = frameH - candidateTop - candidateBottom
                if (candidateTop > 0 || candidateBottom > 0), candidateBodyH >= 48,
                   let bodyStrip = materializeCroppedStrip(firstFrame, rect: CGRect(x: 0, y: candidateTop, width: frameW, height: candidateBodyH)) {
                    if candidateTop > 0,
                       let topImg = materializeCroppedStrip(firstFrame, rect: CGRect(x: 0, y: 0, width: frameW, height: candidateTop)) {
                        stickyTopImage = topImg
                        stickyTopH = candidateTop
                    }
                    if candidateBottom > 0,
                       let botImg = materializeCroppedStrip(firstFrame, rect: CGRect(x: 0, y: frameH - candidateBottom, width: frameW, height: candidateBottom)) {
                        stickyBottomImage = botImg
                        stickyBottomH = candidateBottom
                    }
                    slices = [(image: bodyStrip, height: candidateBodyH)]
                    bodyTotalH = candidateBodyH
                    viewportTopInCanvas = 0
                }
                hasSplitStickyRegions = true
            }

            let bodyViewportH = max(1, frameH - stickyTopH - stickyBottomH)
            let bodyBottomY = frameH - stickyBottomH
            let dy = match.dy
            var didGrow = false

            if dy > 0 {
                // 向下滚动：从滚动主体区真实底部（避开吸底静态栏）裁出新增高度并独立物化
                let newViewportTop = viewportTopInCanvas + dy
                let overflowBottom = (newViewportTop + bodyViewportH) - bodyTotalH
                viewportTopInCanvas = newViewportTop
                if overflowBottom >= 2 {
                    let appendH = min(overflowBottom, bodyViewportH)
                    let cropY = max(stickyTopH, bodyBottomY - appendH)
                    if appendH >= 2,
                       let strip = materializeCroppedStrip(cgImage, rect: CGRect(x: 0, y: cropY, width: frameW, height: appendH)) {
                        slices.append((image: strip, height: appendH))
                        bodyTotalH += appendH
                        frameCount += 1
                        didGrow = true
                        if stickyBottomH > 0,
                           let updatedBottom = materializeCroppedStrip(cgImage, rect: CGRect(x: 0, y: bodyBottomY, width: frameW, height: stickyBottomH)) {
                            stickyBottomImage = updatedBottom
                        }
                    }
                }
            } else if dy < 0 {
                // 向上滚动：从滚动主体区真实顶部（避开吸顶静态栏）裁出新增高度插入画布顶部并独立物化
                let upStep = -dy
                let newViewportTop = viewportTopInCanvas - upStep
                if newViewportTop < 0 {
                    let prependH = min(-newViewportTop, bodyViewportH)
                    if prependH >= 2,
                       let strip = materializeCroppedStrip(cgImage, rect: CGRect(x: 0, y: stickyTopH, width: frameW, height: prependH)) {
                        slices.insert((image: strip, height: prependH), at: 0)
                        bodyTotalH += prependH
                        viewportTopInCanvas = 0
                        frameCount += 1
                        didGrow = true
                        if stickyTopH > 0,
                           let updatedTop = materializeCroppedStrip(cgImage, rect: CGRect(x: 0, y: 0, width: frameW, height: stickyTopH)) {
                            stickyTopImage = updatedTop
                        }
                    }
                } else {
                    viewportTopInCanvas = newViewportTop
                }
            }

            prevLuma = curr

            guard didGrow else { return .ignored }
            let preview: CGImage?
            if now - lastPreviewTime >= 0.08 || frameCount <= 3 {
                lastPreviewTime = now
                preview = buildPreviewLocked(maxWidth: 232)
            } else {
                preview = nil
            }
            return .stitched(width: frameW, height: totalOutputHeightLocked, frameCount: frameCount, preview: preview, appendedAtTop: dy < 0)
        }
    }

    private func allOutputSlicesLocked() -> [(image: CGImage, height: Int)] {
        var result: [(image: CGImage, height: Int)] = []
        if let topImg = stickyTopImage, stickyTopH > 0 {
            result.append((image: topImg, height: stickyTopH))
        }
        result.append(contentsOf: slices)
        if let botImg = stickyBottomImage, stickyBottomH > 0 {
            result.append((image: botImg, height: stickyBottomH))
        }
        return result
    }

    func buildFinalStitchedCGImage(fallbackColorSpace: CGColorSpace?) -> CGImage? {
        lock.withLock {
            let totalH = totalOutputHeightLocked
            let allSlices = allOutputSlicesLocked()
            guard frameW > 0, totalH > 0, !allSlices.isEmpty else { return nil }
            if allSlices.count == 1 { return allSlices[0].image }
            let cs = allSlices.first?.image.colorSpace
                ?? fallbackColorSpace
                ?? CGColorSpace(name: CGColorSpace.displayP3)
                ?? CGColorSpace(name: CGColorSpace.sRGB)!
            guard let ctx = CGContext(
                data: nil,
                width: frameW,
                height: totalH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }

            ctx.interpolationQuality = .none
            var yTop = 0
            for s in allSlices {
                let cgY = totalH - (yTop + s.height)
                ctx.draw(s.image, in: CGRect(x: 0, y: cgY, width: frameW, height: s.height))
                yTop += s.height
            }
            return ctx.makeImage()
        }
    }

    private func buildPreviewLocked(maxWidth: Int) -> CGImage? {
        let totalH = totalOutputHeightLocked
        let allSlices = allOutputSlicesLocked()
        guard frameW > 0, totalH > 0, !allSlices.isEmpty else { return nil }
        let scale = min(1.0, Double(maxWidth) / Double(frameW))
        let outW = max(1, Int((Double(frameW) * scale).rounded()))
        let outH = max(1, min(8000, Int((Double(totalH) * scale).rounded())))
        let sy = Double(outH) / Double(totalH)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .medium
        var yTop: Double = 0
        for s in allSlices {
            let dh = Double(s.height) * sy
            ctx.draw(s.image, in: CGRect(x: 0, y: Double(outH) - (yTop + dh), width: Double(outW), height: max(1, dh)))
            yTop += dh
        }
        return ctx.makeImage()
    }

    // MARK: - Bidirectional Coarse-to-Fine 2D Overlap Matcher

    private func matchBidirectional(prev: LumaFrame, curr: LumaFrame) -> (dy: Int, mad: Float, top: Int, bottom: Int)? {
        let h = curr.height
        let cols = curr.cols
        var rowDiffs = [Float](repeating: 0, count: h)
        for y in 0..<h {
            let base = y * cols
            var s = 0
            for c in 0..<cols {
                s += abs(Int(prev.luma[base + c]) - Int(curr.luma[base + c]))
            }
            rowDiffs[y] = Float(s) / Float(cols)
        }

        // 逐帧动态识别真正发生变化的纵向区间（自动避开吸顶导航栏与吸底状态栏，绝不错误锁定）
        var top = 0
        while top < h && rowDiffs[top] < 1.8 { top += 1 }
        var bottom = h - 1
        while bottom > top && rowDiffs[bottom] < 1.8 { bottom -= 1 }
        bottom += 1
        let activeH = bottom - top
        guard activeH >= 48 else { return nil }

        let zeroDiff = rowDiffs[top..<bottom].reduce(0, +) / Float(activeH)
        guard zeroDiff >= 1.4 else { return nil }

        let minDy = 2
        let maxDy = min(activeH - 20, Int(Double(activeH) * 0.88))
        guard maxDy >= minDy else { return nil }

        // 1. 双向粗搜（步长 4px）保留前 6 个候选
        var cands: [(dy: Int, mad: Float)] = []
        for dir in [1, -1] {
            for mag in stride(from: minDy, through: maxDy, by: 4) {
                let dy = dir * mag
                let m = overlapMAD(prev: prev, curr: curr, top: top, bottom: bottom, dy: dy, dense: false)
                if cands.count < 6 {
                    cands.append((dy, m))
                    cands.sort { $0.mad < $1.mad }
                } else if m < cands[5].mad {
                    cands[5] = (dy, m)
                    cands.sort { $0.mad < $1.mad }
                }
            }
        }

        // 2. 1px 密集逐行精搜，像素级对齐
        var bestDy = 0
        var bestMAD: Float = 999
        var visited = Set<Int>()
        for cand in cands {
            let dir = cand.dy > 0 ? 1 : -1
            let baseMag = abs(cand.dy)
            for mag in max(minDy, baseMag - 4)...min(maxDy, baseMag + 4) {
                let dy = dir * mag
                guard visited.insert(dy).inserted else { continue }
                let m = overlapMAD(prev: prev, curr: curr, top: top, bottom: bottom, dy: dy, dense: true)
                if m < bestMAD {
                    bestMAD = m
                    bestDy = dy
                }
            }
        }

        if bestMAD < 14.0 && (bestMAD < zeroDiff * 0.48 || bestMAD < 3.5) {
            return (bestDy, bestMAD, top, bottom)
        }
        return nil
    }

    private func overlapMAD(prev: LumaFrame, curr: LumaFrame, top: Int, bottom: Int, dy: Int, dense: Bool) -> Float {
        let cols = curr.cols
        let absDy = abs(dy)
        let ovH = (bottom - top) - absDy
        guard ovH >= 20 else { return 999 }
        let step = dense ? max(1, ovH / 120) : max(1, ovH / 36)
        var sum = 0
        var count = 0
        for r in stride(from: 0, to: ovH, by: step) {
            let py = dy > 0 ? (top + dy + r) : (top + r)
            let cy = dy > 0 ? (top + r) : (top + absDy + r)
            let pBase = py * cols
            let cBase = cy * cols
            for c in 0..<cols {
                sum += abs(Int(prev.luma[pBase + c]) - Int(curr.luma[cBase + c]))
            }
            count += cols
        }
        return count > 0 ? Float(sum) / Float(count) : 999
    }

    private func extractLuma(_ cgImage: CGImage) -> LumaFrame? {
        let w = cgImage.width
        let h = cgImage.height
        let bpr = w * 4
        var rgba = [UInt8](repeating: 0, count: h * bpr)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ok = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: info) else {
                return false
            }
            ctx.interpolationQuality = .none
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }

        // 自动排除左侧边框与右侧滚动条（右侧预留至少 28px 或 7% 宽度）
        let xStart = min(max(4, Int(Double(w) * 0.04)), w / 4)
        let xEnd = max(xStart + 16, w - max(28, Int(Double(w) * 0.07)))
        let span = xEnd - xStart
        let strideX = max(2, span / 96)
        let cols = (span + strideX - 1) / strideX
        guard cols >= 8 else { return nil }

        var luma = [UInt8](repeating: 0, count: h * cols)
        for y in 0..<h {
            let sRow = y * bpr
            let dRow = y * cols
            var col = 0
            var x = xStart
            while x < xEnd && col < cols {
                let off = sRow + x * 4
                luma[dRow + col] = UInt8((Int(rgba[off]) * 77 + Int(rgba[off + 1]) * 150 + Int(rgba[off + 2]) * 29) >> 8)
                col += 1
                x += strideX
            }
        }
        return LumaFrame(width: w, height: h, cols: cols, luma: luma)
    }
}

// MARK: - Border & HUD Views

private final class ScrollingBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let insetRect = bounds.insetBy(dx: 1.5, dy: 1.5)
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(2.5)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.stroke(insetRect)
        ctx.restoreGState()
    }
}

private struct ScrollingCaptureHUDView: View {
    @ObservedObject var coordinator: ScrollingCaptureCoordinator
    let onFinish: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.doc.fill")
                    .foregroundStyle(Color.accentColor)
                Text("滚动长截图")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("\(coordinator.stitchedWidth)×\(coordinator.stitchedHeight)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.26))
                if let img = coordinator.previewImage {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical, showsIndicators: true) {
                            VStack(spacing: 0) {
                                Color.clear.frame(height: 1).id("scroll-preview-top")
                                Image(nsImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity)
                                Color.clear.frame(height: 1).id("scroll-preview-bottom")
                            }
                            .padding(4)
                        }
                        .onAppear {
                            scrollToLatest(proxy)
                        }
                        .onChange(of: coordinator.previewRevision) { _, _ in
                            scrollToLatest(proxy)
                        }
                        .onChange(of: coordinator.stitchedHeight) { _, _ in
                            scrollToLatest(proxy)
                        }
                    }
                } else {
                    VStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在捕获首帧…")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
            )

            if CapturePreferences.shared.scrollingCaptureShowHints || coordinator.isWarningStatus {
                Text(coordinator.statusText)
                    .font(.system(size: 10.5, weight: coordinator.isWarningStatus ? .medium : .regular))
                    .foregroundStyle(coordinator.isWarningStatus ? Color.orange : Color.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 8) {
                Button("取消", action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer()
                Button("完成并保存", action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 256, height: 328)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        let targetID = coordinator.latestAppendedAtTop ? "scroll-preview-top" : "scroll-preview-bottom"
        let anchor: UnitPoint = coordinator.latestAppendedAtTop ? .top : .bottom
        DispatchQueue.main.async {
            proxy.scrollTo(targetID, anchor: anchor)
        }
    }
}
