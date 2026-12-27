//
//  CaptureSelectionOverlay.swift
//  LiteView
//
//  Multi-display interactive selection overlay adapted from Snapzy's area/window/recording
//  interaction design: frozen or live backdrop, 2x Retina pixel loupe magnifier ('C' copies hex,
//  scroll zooms), Spacebar move-selection, Shift 1:1 aspect lock, Tab Region<->Window toggle,
//  and Snapzy-style editable recording frame + inline setup toolbar.
//

import AppKit
import CoreGraphics
import CoreImage
import SwiftUI

// MARK: - Selection Coordinator

@MainActor
final class CaptureSelectionCoordinator {
    static let shared = CaptureSelectionCoordinator()

    private var panels: [SelectionOverlayPanel] = []
    private var recordingToolbarPanel: NSPanel?
    private var sessionActive = false
    private var frozenSnapshots: [CGDirectDisplayID: FrozenDisplaySnapshot] = [:]
    private var windowTargets: [WindowCaptureTarget] = []
    private var currentPurpose: OverlaySelectionPurpose = .areaScreenshot
    private var includeWindowShadow: Bool = true
    private var isWindowMode: Bool = false
    private var pendingRecordingRect: CGRect?
    private var pendingRecordingDisplayID: CGDirectDisplayID?

    private var onComplete: ((OverlaySelectionOutcome, [CGDirectDisplayID: FrozenDisplaySnapshot]) -> Void)?
    private var onCancel: (() -> Void)?

    private init() {}

    var isPresenting: Bool { sessionActive }

    func start(
        purpose: OverlaySelectionPurpose,
        freezeScreen: Bool,
        showsCursorInSnapshot: Bool = false,
        includeWindowShadow: Bool = true,
        includeOwnApp: Bool = false,
        onComplete: @escaping (OverlaySelectionOutcome, [CGDirectDisplayID: FrozenDisplaySnapshot]) -> Void,
        onError: ((Error) -> Void)? = nil,
        onCancel: @escaping () -> Void
    ) {
        cancel(silent: true)

        self.currentPurpose = purpose
        self.includeWindowShadow = includeWindowShadow
        self.isWindowMode = (purpose == .windowScreenshot || purpose == .windowRecording)
        self.onComplete = onComplete
        self.onCancel = onCancel
        self.sessionActive = true
        self.pendingRecordingRect = nil
        self.pendingRecordingDisplayID = nil

        let shouldFreeze = freezeScreen && (purpose != .areaRecording && purpose != .windowRecording && purpose != .scrollingCapture)

        Task { @MainActor [weak self] in
            guard let self, self.sessionActive else { return }

            do {
                let windows = try await NativeCaptureEngine.shared.enumerateCapturableWindows(excludingOwnApp: !includeOwnApp)
                let snapshots: [CGDirectDisplayID: FrozenDisplaySnapshot]
                if shouldFreeze {
                    snapshots = try await NativeCaptureEngine.shared.captureAllDisplaySnapshots(
                        showsCursor: showsCursorInSnapshot,
                        includeOwnApp: includeOwnApp
                    )
                } else {
                    snapshots = [:]
                }

                guard self.sessionActive else { return }
                self.frozenSnapshots = snapshots
                self.windowTargets = windows
                self.presentPanels()
            } catch {
                self.cancel(silent: true)
                onError?(error)
            }
        }
    }

    func cancel(silent: Bool = false) {
        let wasActive = sessionActive
        sessionActive = false
        pendingRecordingRect = nil
        pendingRecordingDisplayID = nil

        if let recBar = recordingToolbarPanel {
            recBar.contentView?.layer?.contents = nil
            recBar.contentView = nil
            recBar.setFrame(NSRect(x: 0, y: 0, width: 1, height: 1), display: false)
            recBar.orderOut(nil)
            recBar.close()
        }
        recordingToolbarPanel = nil

        for panel in panels {
            panel.overlayView.releaseResources()
            panel.contentView?.layer?.contents = nil
            panel.contentView = nil
            panel.setFrame(NSRect(x: 0, y: 0, width: 1, height: 1), display: false)
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
        frozenSnapshots.removeAll()
        windowTargets.removeAll()

        if !silent && wasActive {
            let cancelCb = onCancel
            onComplete = nil
            onCancel = nil
            cancelCb?()
        } else {
            onComplete = nil
            onCancel = nil
        }

        CATransaction.flush()
        LiteViewMemoryReclaimer.scheduleDeepReclaim()
    }

    private func presentPanels() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            cancel()
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let mouseLocation = NSEvent.mouseLocation
        var keyPanel: SelectionOverlayPanel?

        for screen in screens {
            guard let displayID = screen.cgDisplayID else { continue }
            let snapshot = frozenSnapshots[displayID]
            let panel = SelectionOverlayPanel(
                screen: screen,
                displayID: displayID,
                snapshot: snapshot,
                purpose: currentPurpose,
                initialWindowMode: isWindowMode,
                includeWindowShadow: includeWindowShadow,
                windowTargets: windowTargets.filter { $0.frameAppKit.intersects(screen.frame) }
            )
            panel.overlayView.delegate = self
            panels.append(panel)
            panel.orderFrontRegardless()
            if screen.frame.contains(mouseLocation) {
                keyPanel = panel
            }
        }
        (keyPanel ?? panels.first)?.makeKey()
    }

    private func finishWithOutcome(_ outcome: OverlaySelectionOutcome) {
        let snapshots = frozenSnapshots
        let cb = onComplete
        onComplete = nil
        onCancel = nil
        // 先回调（截图标注会在 .screenSaver + 1 无动画无缝覆盖选区面板），再销毁选区面板，彻底消除交接跳动与闪白
        cb?(outcome, snapshots)
        cancel(silent: true)
        LiteViewMemoryReclaimer.scheduleDeepReclaim()
    }

    private func syncRecordingSelectionAcrossPanels(globalRect: CGRect?) {
        for panel in panels {
            panel.overlayView.setConfirmedRecordingRect(globalRect)
        }
        recordingToolbarPanel?.close()
        recordingToolbarPanel = nil
    }
}

extension CaptureSelectionCoordinator: SelectionOverlayDelegate {
    func overlayDidSelectRect(_ rect: CGRect, on displayID: CGDirectDisplayID) {
        // 录屏选区完成后立即交由 Snapzy 风格的 NativeRecordingCoordinator 接管（支持跨屏拖拽调整区域与完整预录工具栏）
        finishWithOutcome(.rect(rect, displayID: displayID, includeWindowShadow: nil))
    }

    func overlayDidSelectWindow(_ target: WindowCaptureTarget, includeShadow: Bool) {
        if currentPurpose == .areaRecording || currentPurpose == .windowRecording {
            finishWithOutcome(.window(target, includeWindowShadow: includeShadow))
            return
        }
        finishWithOutcome(.window(target, includeWindowShadow: includeShadow))
    }

    func overlayDidSelectFullDisplay(_ displayID: CGDirectDisplayID, frameAppKit: CGRect) {
        finishWithOutcome(.display(displayID, frameAppKit: frameAppKit))
    }

    func overlayDidToggleMode(isWindowMode: Bool) {
        self.isWindowMode = isWindowMode
        if !isWindowMode && (currentPurpose == .areaRecording || currentPurpose == .windowRecording) {
            pendingRecordingRect = nil
            syncRecordingSelectionAcrossPanels(globalRect: nil)
        }
        for panel in panels {
            panel.overlayView.setWindowMode(isWindowMode)
        }
    }

    func overlayDidToggleShadow(_ includeShadow: Bool) {
        self.includeWindowShadow = includeShadow
        CapturePreferences.shared.includeWindowShadow = includeShadow
        for panel in panels {
            panel.overlayView.setIncludeShadow(includeShadow)
        }
    }

    func overlayDidRequestCancel() {
        cancel()
    }

    func overlayDidUpdateRecordingRect(_ rect: CGRect, displayID: CGDirectDisplayID) {
        pendingRecordingRect = rect
        pendingRecordingDisplayID = displayID
        syncRecordingSelectionAcrossPanels(globalRect: rect)
    }

    func overlayDidConfirmPendingRecording() {
        if let rect = pendingRecordingRect, let did = pendingRecordingDisplayID {
            finishWithOutcome(.rect(rect, displayID: did, includeWindowShadow: nil))
        }
    }
}

// MARK: - Selection Overlay Delegate Protocol

@MainActor
protocol SelectionOverlayDelegate: AnyObject {
    func overlayDidSelectRect(_ rect: CGRect, on displayID: CGDirectDisplayID)
    func overlayDidSelectWindow(_ target: WindowCaptureTarget, includeShadow: Bool)
    func overlayDidSelectFullDisplay(_ displayID: CGDirectDisplayID, frameAppKit: CGRect)
    func overlayDidToggleMode(isWindowMode: Bool)
    func overlayDidToggleShadow(_ includeShadow: Bool)
    func overlayDidRequestCancel()
    func overlayDidUpdateRecordingRect(_ rect: CGRect, displayID: CGDirectDisplayID)
    func overlayDidConfirmPendingRecording()
}

// MARK: - Recording Pre-Start Floating Bar

private struct RecordingSelectionSetupBarView: View {
    @ObservedObject var prefs: CapturePreferences
    let pixelWidth: Int
    let pixelHeight: Int
    let onStartRecording: () -> Void
    let onStartFullscreen: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onStartRecording) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 9, height: 9)
                    Text("开始录制")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Capsule().fill(Color.accentColor))
            }
            .buttonStyle(.plain)

            Text("\(pixelWidth)×\(pixelHeight)")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.75))

            Divider()
                .frame(height: 18)
                .overlay(Color.white.opacity(0.2))

            togglePill(icon: "speaker.wave.2.fill", isOn: $prefs.recordingSystemAudio, tip: "系统音频")
            togglePill(icon: "mic.fill", isOn: $prefs.recordingMicrophone, tip: "麦克风")
            togglePill(icon: "video.fill", isOn: $prefs.recordingCameraOverlay, tip: "摄像头画中画")
            togglePill(icon: "cursorarrow.click", isOn: $prefs.recordingHighlightClicks, tip: "点击波纹")

            Button(action: onStartFullscreen) {
                Image(systemName: "display")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
            .help("直接录制全屏")

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .help("取消 (ESC)")
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .environment(\.colorScheme, .dark)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
    }

    private func togglePill(icon: String, isOn: Binding<Bool>, tip: String) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isOn.wrappedValue ? Color.white : Color.white.opacity(0.45))
                .frame(width: 28, height: 28)
                .background(
                    Circle().fill(isOn.wrappedValue ? Color.accentColor.opacity(0.82) : Color.white.opacity(0.10))
                )
        }
        .buttonStyle(.plain)
        .help(tip)
    }
}

// MARK: - Overlay Panel

final class SelectionOverlayPanel: NSPanel {
    let overlayView: SelectionOverlayView

    init(
        screen: NSScreen,
        displayID: CGDirectDisplayID,
        snapshot: FrozenDisplaySnapshot?,
        purpose: OverlaySelectionPurpose,
        initialWindowMode: Bool,
        includeWindowShadow: Bool,
        windowTargets: [WindowCaptureTarget]
    ) {
        self.overlayView = SelectionOverlayView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            screenFrame: screen.frame,
            displayID: displayID,
            backingScaleFactor: screen.backingScaleFactor,
            snapshot: snapshot,
            purpose: purpose,
            initialWindowMode: initialWindowMode,
            includeWindowShadow: includeWindowShadow,
            windowTargets: windowTargets
        )

        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        level = .screenSaver
        isOpaque = (snapshot != nil)
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        // Stay invisible to screen capture & live recording if unfrozen!
        sharingType = .none
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = overlayView
        setFrame(screen.frame, display: true)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - Compact Floating HUD Widget View (Avoids 59MB Full-Screen 5K CABackingStore)

private final class OverlayTranslatedWidgetNSView: NSView {
    var drawInParentCoords: ((CGContext) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: -frame.minX, y: -frame.minY)
        drawInParentCoords?(ctx)
        ctx.restoreGState()
    }
}

// MARK: - Overlay View (Crosshair + 2x Loupe + Window Highlight + Editable Recording Frame)

final class SelectionOverlayView: NSView {
    weak var delegate: SelectionOverlayDelegate?

    private let screenFrame: CGRect
    private let displayID: CGDirectDisplayID
    private let backingScale: CGFloat
    private var snapshot: FrozenDisplaySnapshot?
    private let purpose: OverlaySelectionPurpose
    private var windowTargets: [WindowCaptureTarget]

    private var isWindowMode: Bool
    private var includeShadow: Bool

    private var startPoint: CGPoint?
    private var currentPoint: CGPoint?
    private var lastMoveDragPoint: CGPoint?
    private var isDraggingSelection = false
    private var isMovingSelection = false

    // Recording confirmed rect edit state
    private enum EditDragMode { case none, move, resize(Int) }
    private var confirmedRecordingLocalRect: CGRect?
    private var editDragMode: EditDragMode = .none
    private var editStartPoint: CGPoint = .zero
    private var editStartRect: CGRect = .zero

    private var hoveredWindow: WindowCaptureTarget?
    private var trackingAreaRef: NSTrackingArea?

    // Magnifier loupe state (reads 2x frozen snapshot pixels cleanly!)
    private var loupeZoom: CGFloat = 6.0
    private var userToggledMagnifier: Bool = CapturePreferences.shared.showMagnifierByDefault
    private var showAreaDimOverlay: Bool {
        if purpose == .areaRecording || purpose == .windowRecording {
            return CapturePreferences.shared.recordingDimNonSelectedArea
        }
        return CapturePreferences.shared.showSelectionAreaOverlay
    }
    private var autoDetectWindow: Bool {
        purpose != .scrollingCapture && CapturePreferences.shared.autoDetectWindowUnderCursor
    }
    private let magnifierPreviewSize: CGFloat = CapturePreferences.shared.magnifierSize.previewSize
    private let reverseMagnifierZoom: Bool = CapturePreferences.shared.reverseMagnifierZoomDirection
    private let showMagnifierColorPanel: Bool = CapturePreferences.shared.showMagnifierColorPanel
    private let colorFormat: ColorPickerFormat = CapturePreferences.shared.colorPickerFormat
    private var showMagnifier: Bool { userToggledMagnifier && snapshot != nil && !isWindowMode && confirmedRecordingLocalRect == nil }

    // Top control pill hit rect
    private var topModePillRect: CGRect = .zero
    private var topShadowPillRect: CGRect = .zero

    // Zero-CABackingStore GPU layers + compact HUD subviews
    private var isLayerTreeReady = false
    private let backdropLayer = CALayer()
    private let dimTopLayer = CALayer()
    private let dimBottomLayer = CALayer()
    private let dimLeftLayer = CALayer()
    private let dimRightLayer = CALayer()
    private let selectionBorderLayer = CALayer()
    private var handleLayers: [CALayer] = []
    private let crosshairHLayer = CALayer()
    private let crosshairVLayer = CALayer()
    private let topPillView = OverlayTranslatedWidgetNSView(frame: .zero)
    private let captionPillView = OverlayTranslatedWidgetNSView(frame: .zero)
    private let loupeView = OverlayTranslatedWidgetNSView(frame: .zero)
    private var currentCaptionText: String = ""
    private var currentCaptionCenter: CGPoint = .zero

    override var needsDisplay: Bool {
        get { false }
        set {
            if newValue && isLayerTreeReady {
                refreshOverlayPresentation()
            }
        }
    }

    init(
        frame: NSRect,
        screenFrame: CGRect,
        displayID: CGDirectDisplayID,
        backingScaleFactor: CGFloat,
        snapshot: FrozenDisplaySnapshot?,
        purpose: OverlaySelectionPurpose,
        initialWindowMode: Bool,
        includeWindowShadow: Bool,
        windowTargets: [WindowCaptureTarget]
    ) {
        self.screenFrame = screenFrame
        self.displayID = displayID
        self.backingScale = max(backingScaleFactor, 1.0)
        self.snapshot = snapshot
        self.purpose = purpose
        self.isWindowMode = initialWindowMode
        self.includeShadow = includeWindowShadow
        self.windowTargets = windowTargets
        super.init(frame: frame)

        wantsLayer = true
        setupZeroBackingStoreLayerHierarchy()
        isLayerTreeReady = true
        updateHoveredWindowAtCurrentMouse()
        refreshOverlayPresentation()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    private func setupZeroBackingStoreLayerHierarchy() {
        guard let rootLayer = self.layer else { return }

        backdropLayer.frame = bounds
        backdropLayer.contentsScale = backingScale
        backdropLayer.contentsGravity = .resize
        backdropLayer.magnificationFilter = .nearest
        backdropLayer.contents = snapshot?.image
        rootLayer.addSublayer(backdropLayer)

        for dim in [dimTopLayer, dimBottomLayer, dimLeftLayer, dimRightLayer] {
            dim.backgroundColor = NSColor.clear.cgColor
            rootLayer.addSublayer(dim)
        }

        selectionBorderLayer.backgroundColor = NSColor.clear.cgColor
        selectionBorderLayer.isHidden = true
        rootLayer.addSublayer(selectionBorderLayer)

        handleLayers = (0..<8).map { _ in
            let hl = CALayer()
            hl.frame = CGRect(x: 0, y: 0, width: 8, height: 8)
            hl.cornerRadius = 4
            hl.backgroundColor = NSColor.white.cgColor
            hl.borderColor = NSColor.black.withAlphaComponent(0.55).cgColor
            hl.borderWidth = 1
            hl.isHidden = true
            rootLayer.addSublayer(hl)
            return hl
        }

        let crossColor = NSColor.white.withAlphaComponent(0.42).cgColor
        crosshairHLayer.backgroundColor = crossColor
        crosshairVLayer.backgroundColor = crossColor
        crosshairHLayer.isHidden = true
        crosshairVLayer.isHidden = true
        rootLayer.addSublayer(crosshairHLayer)
        rootLayer.addSublayer(crosshairVLayer)

        topPillView.drawInParentCoords = { [weak self] ctx in
            self?.drawTopControlPills(in: ctx)
        }
        captionPillView.drawInParentCoords = { [weak self] ctx in
            guard let self, !self.currentCaptionText.isEmpty else { return }
            self.drawCaptionPill(self.currentCaptionText, centeredAt: self.currentCaptionCenter, in: ctx)
        }
        loupeView.drawInParentCoords = { [weak self] ctx in
            guard let self, let pt = self.currentPoint else { return }
            self.drawPixelLoupe(at: pt, in: ctx)
        }

        addSubview(topPillView)
        addSubview(captionPillView)
        addSubview(loupeView)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        discardCursorRects()
        if isWindowMode {
            addCursorRect(bounds, cursor: .pointingHand)
        } else {
            addCursorRect(bounds, cursor: .crosshair)
        }
    }

    func setWindowMode(_ enabled: Bool) {
        isWindowMode = enabled
        startPoint = nil
        currentPoint = nil
        isDraggingSelection = false
        window?.invalidateCursorRects(for: self)
        updateHoveredWindowAtCurrentMouse()
        needsDisplay = true
    }

    func setIncludeShadow(_ enabled: Bool) {
        includeShadow = enabled
        needsDisplay = true
    }

    func setConfirmedRecordingRect(_ globalAppKitRect: CGRect?) {
        guard let globalAppKitRect else {
            confirmedRecordingLocalRect = nil
            needsDisplay = true
            return
        }
        let local = CGRect(
            x: globalAppKitRect.minX - screenFrame.minX,
            y: globalAppKitRect.minY - screenFrame.minY,
            width: globalAppKitRect.width,
            height: globalAppKitRect.height
        ).intersection(bounds)
        confirmedRecordingLocalRect = local.isEmpty ? nil : local
        needsDisplay = true
    }

    // MARK: - Zero-Allocation 1x1 Pixel Sampling & Resource Cleanup

    func releaseResources() {
        isLayerTreeReady = false
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
            trackingAreaRef = nil
        }
        discardCursorRects()
        snapshot = nil
        windowTargets.removeAll()
        hoveredWindow = nil
        delegate = nil
        topPillView.drawInParentCoords = nil
        captionPillView.drawInParentCoords = nil
        loupeView.drawInParentCoords = nil
        topPillView.removeFromSuperview()
        captionPillView.removeFromSuperview()
        loupeView.removeFromSuperview()
        backdropLayer.contents = nil
        layer?.sublayers = nil
        layer?.contents = nil
        CATransaction.flush()
    }

    private func samplePixelColor(atLocalPoint pt: CGPoint) -> (r: UInt8, g: UInt8, b: UInt8, hex: String)? {
        guard let cg = snapshot?.image, cg.width > 0, cg.height > 0 else { return nil }
        let px = Int((pt.x * backingScale).rounded(.down)).clamped(to: 0...(cg.width - 1))
        let topDownY = Int(((bounds.height - pt.y) * backingScale).rounded(.down)).clamped(to: 0...(cg.height - 1))
        guard let pixelCG = cg.cropping(to: CGRect(x: px, y: topDownY, width: 1, height: 1)) else { return nil }
        var rgba: [UInt8] = [0, 0, 0, 0]
        // 统一转换至 sRGB 色彩空间，确保取色 HEX/RGB 与展示色块一致
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ptr = buf.baseAddress,
                  let ctx = CGContext(data: ptr, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: cs, bitmapInfo: info) else {
                return false
            }
            ctx.draw(pixelCG, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard ok else { return nil }
        let r = rgba[0]
        let g = rgba[1]
        let b = rgba[2]
        let hex = String(format: "#%02X%02X%02X", r, g, b)
        return (r, g, b, hex)
    }

    // MARK: - Mouse & Keyboard Events

    private func postPassthroughClick(atLocalPoint pt: CGPoint) {
        let globalAppKit = CGPoint(x: screenFrame.minX + pt.x, y: screenFrame.minY + pt.y)
        let quartzPoint = CGPoint(x: globalAppKit.x, y: CaptureGeometry.primaryScreenHeight - globalAppKit.y)
        if let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: quartzPoint, mouseButton: .left),
           let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: quartzPoint, mouseButton: .left) {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private func forwardPassthroughMouseMove(atLocalPoint pt: CGPoint) {
        let globalAppKit = CGPoint(x: screenFrame.minX + pt.x, y: screenFrame.minY + pt.y)
        let quartzPoint = CGPoint(x: globalAppKit.x, y: CaptureGeometry.primaryScreenHeight - globalAppKit.y)
        if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: quartzPoint, mouseButton: .left) {
            move.post(tap: .cghidEventTap)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        currentPoint = local
        if isWindowMode || autoDetectWindow {
            updateHoveredWindow(atLocalPoint: local)
        }
        if CapturePreferences.shared.livePassthrough {
            forwardPassthroughMouseMove(atLocalPoint: local)
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        currentPoint = local

        if topModePillRect.contains(local) {
            delegate?.overlayDidToggleMode(isWindowMode: !isWindowMode)
            return
        }
        if !topShadowPillRect.isEmpty && topShadowPillRect.contains(local) {
            delegate?.overlayDidToggleShadow(!includeShadow)
            return
        }

        if isWindowMode {
            if let win = hoveredWindow {
                delegate?.overlayDidSelectWindow(win, includeShadow: includeShadow)
            }
            return
        }

        // Recording editable rect interaction
        if let recRect = confirmedRecordingLocalRect {
            if let handleIdx = hitHandleIndex(at: local, in: recRect) {
                editDragMode = .resize(handleIdx)
                editStartPoint = local
                editStartRect = recRect
                return
            } else if recRect.contains(local) {
                editDragMode = .move
                editStartPoint = local
                editStartRect = recRect
                return
            }
        }

        startPoint = local
        currentPoint = local
        isDraggingSelection = true
        confirmedRecordingLocalRect = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)

        if confirmedRecordingLocalRect != nil {
            switch editDragMode {
            case .move:
                let dx = local.x - editStartPoint.x
                let dy = local.y - editStartPoint.y
                var moved = editStartRect.offsetBy(dx: dx, dy: dy)
                moved.origin.x = max(0, min(bounds.width - moved.width, moved.origin.x))
                moved.origin.y = max(0, min(bounds.height - moved.height, moved.origin.y))
                confirmedRecordingLocalRect = moved
                needsDisplay = true
            case .resize(let idx):
                let resized = resizedRect(editStartRect, handleIndex: idx, to: local, in: bounds)
                confirmedRecordingLocalRect = resized
                needsDisplay = true
            case .none:
                break
            }
            return
        }

        guard isDraggingSelection else { return }

        if isMovingSelection, let anchor = lastMoveDragPoint, let s = startPoint {
            let dx = local.x - anchor.x
            let dy = local.y - anchor.y
            startPoint = CGPoint(x: s.x + dx, y: s.y + dy)
            currentPoint = CGPoint(x: (currentPoint?.x ?? local.x) + dx, y: (currentPoint?.y ?? local.y) + dy)
            lastMoveDragPoint = local
        } else if event.modifierFlags.contains(.shift), let s = startPoint {
            let dx = local.x - s.x
            let dy = local.y - s.y
            let side = max(abs(dx), abs(dy))
            currentPoint = CGPoint(
                x: s.x + (dx >= 0 ? side : -side),
                y: s.y + (dy >= 0 ? side : -side)
            )
        } else {
            currentPoint = local
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if confirmedRecordingLocalRect != nil, case .none = editDragMode {
            return
        }
        if confirmedRecordingLocalRect != nil, let recRect = confirmedRecordingLocalRect {
            editDragMode = .none
            let global = CGRect(
                x: screenFrame.minX + recRect.minX,
                y: screenFrame.minY + recRect.minY,
                width: recRect.width,
                height: recRect.height
            )
            delegate?.overlayDidUpdateRecordingRect(global, displayID: displayID)
            return
        }

        guard isDraggingSelection else { return }
        isDraggingSelection = false
        isMovingSelection = false
        lastMoveDragPoint = nil

        guard let rawLocal = currentSelectionLocalRect() else {
            startPoint = nil
            currentPoint = nil
            needsDisplay = true
            return
        }

        if rawLocal.width < 10 || rawLocal.height < 10 {
            if autoDetectWindow, let win = hoveredWindow {
                startPoint = nil
                currentPoint = nil
                delegate?.overlayDidSelectWindow(win, includeShadow: includeShadow)
                return
            }
            if CapturePreferences.shared.livePassthrough {
                postPassthroughClick(atLocalPoint: rawLocal.origin)
            }
            startPoint = nil
            currentPoint = nil
            needsDisplay = true
            return
        }

        let aligned = CaptureGeometry.pixelAlignedRect(rawLocal, scaleFactor: backingScale, bounds: bounds)
        let global = CGRect(
            x: screenFrame.minX + aligned.minX,
            y: screenFrame.minY + aligned.minY,
            width: aligned.width,
            height: aligned.height
        )
        delegate?.overlayDidSelectRect(global, on: displayID)
    }

    override func rightMouseDown(with event: NSEvent) {
        delegate?.overlayDidRequestCancel()
    }

    override func scrollWheel(with event: NSEvent) {
        let wantsMagnifier = showMagnifier || (event.modifierFlags.contains(.command) && snapshot != nil && !isWindowMode)
        guard wantsMagnifier else { return }
        if !userToggledMagnifier && event.modifierFlags.contains(.command) {
            userToggledMagnifier = true
        }
        let rawDelta = event.scrollingDeltaY
        if abs(rawDelta) > 0.1 {
            let signedDelta = reverseMagnifierZoom ? -rawDelta : rawDelta
            loupeZoom = max(3.0, min(14.0, loupeZoom + (signedDelta > 0 ? 0.5 : -0.5)))
            needsDisplay = true
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // ESC
            delegate?.overlayDidRequestCancel()
        case 48: // Tab -> toggle Region <-> Window
            delegate?.overlayDidToggleMode(isWindowMode: !isWindowMode)
        case 36, 76: // Return / Enter
            if confirmedRecordingLocalRect != nil {
                delegate?.overlayDidConfirmPendingRecording()
            } else {
                delegate?.overlayDidSelectFullDisplay(displayID, frameAppKit: screenFrame)
            }
        case 49: // Spacebar -> move active drag selection
            if isDraggingSelection && !isMovingSelection {
                isMovingSelection = true
                lastMoveDragPoint = currentPoint
            }
        case 6: // 'Z' -> toggle magnifier
            userToggledMagnifier.toggle()
            needsDisplay = true
        case 8: // 'C' -> copy pixel color under loupe
            if showMagnifier, let pt = currentPoint, let sample = samplePixelColor(atLocalPoint: pt) {
                let text = colorFormat.formattedString(r: sample.r, g: sample.g, b: sample.b)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        case 1 where event.modifierFlags.contains(.command): // Cmd+S shadow toggle in window mode
            if isWindowMode {
                delegate?.overlayDidToggleShadow(!includeShadow)
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { // Space released
            isMovingSelection = false
            lastMoveDragPoint = nil
        } else {
            super.keyUp(with: event)
        }
    }

    // MARK: - Helpers

    private func currentSelectionLocalRect() -> CGRect? {
        if let rec = confirmedRecordingLocalRect { return rec }
        guard let s = startPoint, let c = currentPoint else { return nil }
        return CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(c.x - s.x), height: abs(c.y - s.y))
    }

    private func updateHoveredWindowAtCurrentMouse() {
        let mouseGlobal = NSEvent.mouseLocation
        let local = CGPoint(x: mouseGlobal.x - screenFrame.minX, y: mouseGlobal.y - screenFrame.minY)
        currentPoint = local
        updateHoveredWindow(atLocalPoint: local)
    }

    private func updateHoveredWindow(atLocalPoint local: CGPoint) {
        let globalPt = CGPoint(x: screenFrame.minX + local.x, y: screenFrame.minY + local.y)
        hoveredWindow = windowTargets.first { $0.frameAppKit.contains(globalPt) }
    }

    private func handlePoints(for rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.midY), CGPoint(x: rect.maxX, y: rect.midY),
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)
        ]
    }

    private func hitHandleIndex(at pt: CGPoint, in rect: CGRect) -> Int? {
        for (i, h) in handlePoints(for: rect).enumerated() {
            if hypot(pt.x - h.x, pt.y - h.y) <= 10 { return i }
        }
        return nil
    }

    private func resizedRect(_ base: CGRect, handleIndex: Int, to pt: CGPoint, in bounds: CGRect) -> CGRect {
        var minX = base.minX, maxX = base.maxX, minY = base.minY, maxY = base.maxY
        switch handleIndex {
        case 0: minX = pt.x; maxY = pt.y
        case 1: maxY = pt.y
        case 2: maxX = pt.x; maxY = pt.y
        case 3: minX = pt.x
        case 4: maxX = pt.x
        case 5: minX = pt.x; minY = pt.y
        case 6: minY = pt.y
        case 7: maxX = pt.x; minY = pt.y
        default: break
        }
        if minX > maxX { swap(&minX, &maxX) }
        if minY > maxY { swap(&minY, &maxY) }
        let clamped = CGRect(x: minX, y: minY, width: max(40, maxX - minX), height: max(40, maxY - minY))
        return clamped.intersection(bounds)
    }

    // MARK: - Zero-CABackingStore Layer Presentation & Compact HUD Layout

    private func computeTopModePillRect() -> CGRect {
        let modeTitle = isWindowMode ? "窗口模式" : "区域模式"
        let switchHint = isWindowMode ? "（tab区域模式  ⏎全屏模式）" : "（tab窗口模式  ⏎全屏模式）"
        let pillStr = NSMutableAttributedString(
            string: modeTitle,
            attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .semibold)]
        )
        pillStr.append(
            NSAttributedString(
                string: "   " + switchHint,
                attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium)]
            )
        )
        let pillSize = pillStr.size()
        let barW = pillSize.width + 26
        let barH: CGFloat = 30
        let barY = bounds.height - barH - 22
        return CGRect(x: bounds.midX - barW * 0.5, y: barY, width: barW, height: barH)
    }

    private func computeCaptionPillRect(_ text: String, centeredAt center: CGPoint) -> CGRect {
        let attr = NSAttributedString(
            string: text,
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)]
        )
        let sz = attr.size()
        let pillW = sz.width + 18
        let pillH: CGFloat = 24
        let x = max(10, min(bounds.width - pillW - 10, center.x - pillW * 0.5))
        let y = max(10, min(bounds.height - pillH - 10, center.y - pillH * 0.5))
        return CGRect(x: x, y: y, width: pillW, height: pillH)
    }

    private func computeLoupeCardRect(at pt: CGPoint) -> CGRect {
        let loupeSize: CGFloat = magnifierPreviewSize
        let infoHeight: CGFloat = showMagnifierColorPanel ? 36 : 0
        let totalH = loupeSize + infoHeight
        var lx = pt.x + 22
        var ly = pt.y - totalH - 18
        if lx + loupeSize > bounds.width - 12 { lx = pt.x - loupeSize - 22 }
        if ly < 12 { ly = pt.y + 22 }
        return CGRect(x: lx, y: ly, width: loupeSize, height: totalH)
    }

    private func refreshOverlayPresentation() {
        guard isLayerTreeReady else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // 1. Frozen 2x Retina display backdrop on GPU CALayer (0 bytes CABackingStore)
        if backdropLayer.frame != bounds {
            backdropLayer.frame = bounds
        }
        if backdropLayer.contents == nil, let cg = snapshot?.image {
            backdropLayer.contents = cg
        }

        // 2. Dim overlay with punch-out cutout using 4 solid-color CALayers (0 bytes CABackingStore)
        var highlightRect: CGRect?
        var dimCutoutRect: CGRect?
        let autoWindowHover = !isWindowMode && autoDetectWindow && startPoint == nil
            && !isDraggingSelection && confirmedRecordingLocalRect == nil && hoveredWindow != nil
        let areaWindowFullBright = CapturePreferences.shared.areaWindowHighlightStyle == .fullWindow
        if (isWindowMode || autoWindowHover), let win = hoveredWindow {
            let localWin = CGRect(
                x: win.frameAppKit.minX - screenFrame.minX,
                y: win.frameAppKit.minY - screenFrame.minY,
                width: win.frameAppKit.width,
                height: win.frameAppKit.height
            ).intersection(bounds)
            if !localWin.isEmpty {
                highlightRect = localWin
                if isWindowMode || areaWindowFullBright {
                    dimCutoutRect = localWin
                }
            }
        } else if let sel = currentSelectionLocalRect(), sel.width > 1, sel.height > 1 {
            let clamped = sel.intersection(bounds)
            highlightRect = clamped
            dimCutoutRect = clamped
        }

        let needsFullWindowDimFallback = isWindowMode || (autoWindowHover && areaWindowFullBright)
        let dimAlpha: CGFloat = (showAreaDimOverlay || needsFullWindowDimFallback || dimCutoutRect != nil)
            ? (showAreaDimOverlay ? 0.38 : (needsFullWindowDimFallback ? 0.24 : 0.0))
            : 0.0
        let dimColor = dimAlpha > 0 ? NSColor.black.withAlphaComponent(dimAlpha).cgColor : NSColor.clear.cgColor
        for dim in [dimTopLayer, dimBottomLayer, dimLeftLayer, dimRightLayer] {
            dim.backgroundColor = dimColor
        }
        if let cut = dimCutoutRect, !cut.isEmpty {
            dimTopLayer.frame = CGRect(x: 0, y: cut.maxY, width: bounds.width, height: max(0, bounds.height - cut.maxY))
            dimBottomLayer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, cut.minY))
            dimLeftLayer.frame = CGRect(x: 0, y: cut.minY, width: max(0, cut.minX), height: cut.height)
            dimRightLayer.frame = CGRect(x: cut.maxX, y: cut.minY, width: max(0, bounds.width - cut.maxX), height: cut.height)
        } else {
            dimTopLayer.frame = bounds
            dimBottomLayer.frame = .zero
            dimLeftLayer.frame = .zero
            dimRightLayer.frame = .zero
        }

        // 3. Window highlight OR selection border + pixel size pill
        var newCaptionText = ""
        var newCaptionCenter: CGPoint = .zero
        if (isWindowMode || autoWindowHover), let cut = highlightRect, let win = hoveredWindow {
            selectionBorderLayer.isHidden = false
            selectionBorderLayer.frame = cut
            selectionBorderLayer.borderColor = NSColor.controlAccentColor.cgColor
            selectionBorderLayer.borderWidth = 3.0
            for hl in handleLayers { hl.isHidden = true }
            newCaptionText = win.displayLabel
            newCaptionCenter = CGPoint(x: cut.midX, y: max(56, cut.minY + 18))
        } else if let sel = highlightRect {
            selectionBorderLayer.isHidden = false
            selectionBorderLayer.frame = sel
            selectionBorderLayer.borderColor = NSColor.white.cgColor
            selectionBorderLayer.borderWidth = 1.5

            if confirmedRecordingLocalRect != nil {
                let pts = handlePoints(for: sel)
                for (i, hl) in handleLayers.enumerated() where i < pts.count {
                    let hp = pts[i]
                    hl.frame = CGRect(x: hp.x - 4, y: hp.y - 4, width: 8, height: 8)
                    hl.isHidden = false
                }
            } else {
                for hl in handleLayers { hl.isHidden = true }
                let pxW = Int((sel.width * backingScale).rounded())
                let pxH = Int((sel.height * backingScale).rounded())
                newCaptionText = "\(pxW) × \(pxH) px"
                newCaptionCenter = CGPoint(x: sel.midX, y: sel.maxY + 18)
            }
        } else {
            selectionBorderLayer.isHidden = true
            for hl in handleLayers { hl.isHidden = true }
        }

        if newCaptionText.isEmpty {
            captionPillView.isHidden = true
            currentCaptionText = ""
        } else {
            let textChanged = (newCaptionText != currentCaptionText)
            currentCaptionText = newCaptionText
            currentCaptionCenter = newCaptionCenter
            let cRect = computeCaptionPillRect(newCaptionText, centeredAt: newCaptionCenter).insetBy(dx: -3, dy: -3).integral
            captionPillView.isHidden = false
            let sizeChanged = (captionPillView.frame.size != cRect.size)
            if captionPillView.frame != cRect {
                captionPillView.frame = cRect
            }
            if textChanged || sizeChanged || captionPillView.frame != cRect {
                captionPillView.needsDisplay = true
            }
        }

        // 4. Crosshair guides + 2x Loupe Magnifier
        if !isWindowMode, confirmedRecordingLocalRect == nil, let pt = currentPoint {
            let lineThickness = 1.0 / backingScale
            crosshairVLayer.isHidden = false
            crosshairHLayer.isHidden = false
            crosshairVLayer.frame = CGRect(x: pt.x, y: 0, width: lineThickness, height: bounds.height)
            crosshairHLayer.frame = CGRect(x: 0, y: pt.y, width: bounds.width, height: lineThickness)

            if showMagnifier && !isDraggingSelection {
                let lRect = computeLoupeCardRect(at: pt).insetBy(dx: -3, dy: -3).integral
                loupeView.isHidden = false
                if loupeView.frame != lRect {
                    loupeView.frame = lRect
                }
                loupeView.needsDisplay = true
            } else {
                loupeView.isHidden = true
            }
        } else {
            crosshairVLayer.isHidden = true
            crosshairHLayer.isHidden = true
            loupeView.isHidden = true
        }

        // 5. Top floating helper pill (Mode Toggle + Esc/Return hints)
        if confirmedRecordingLocalRect == nil {
            let mRect = computeTopModePillRect()
            topModePillRect = mRect
            topShadowPillRect = .zero
            let widgetRect = mRect.insetBy(dx: -3, dy: -3).integral
            topPillView.isHidden = false
            if topPillView.frame != widgetRect {
                topPillView.frame = widgetRect
                topPillView.needsDisplay = true
            }
        } else {
            topPillView.isHidden = true
            topModePillRect = .zero
        }

        CATransaction.commit()
    }

    private func drawPixelLoupe(at pt: CGPoint, in ctx: CGContext) {
        guard let snap = snapshot else { return }
        let loupeSize: CGFloat = magnifierPreviewSize
        let infoHeight: CGFloat = showMagnifierColorPanel ? 36 : 0
        let totalH = loupeSize + infoHeight
        var lx = pt.x + 22
        var ly = pt.y - totalH - 18
        if lx + loupeSize > bounds.width - 12 { lx = pt.x - loupeSize - 22 }
        if ly < 12 { ly = pt.y + 22 }

        let loupeRect = CGRect(x: lx, y: ly + infoHeight, width: loupeSize, height: loupeSize)
        let cardRect = CGRect(x: lx, y: ly, width: loupeSize, height: totalH)

        ctx.saveGState()
        let clip = CGPath(roundedRect: cardRect, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.addPath(clip)
        ctx.clip()

        // Crop magnified 2x Retina source pixels around cursor with edge padding so reticle never drifts near screen edges
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(loupeRect)

        let radiusInt = max(4, Int(((loupeSize * 0.5) / loupeZoom).rounded()))
        let gridSpan = CGFloat(radiusInt * 2 + 1)
        let px = Int((pt.x * backingScale).rounded(.down)).clamped(to: 0...max(0, snap.image.width - 1))
        let py = Int(((bounds.height - pt.y) * backingScale).rounded(.down)).clamped(to: 0...max(0, snap.image.height - 1))
        let wantedCrop = CGRect(
            x: CGFloat(px - radiusInt),
            y: CGFloat(py - radiusInt),
            width: gridSpan,
            height: gridSpan
        )
        let imageBounds = CGRect(x: 0, y: 0, width: snap.image.width, height: snap.image.height)
        let validCrop = wantedCrop.intersection(imageBounds)
        if !validCrop.isEmpty, let zoomed = snap.image.cropping(to: validCrop) {
            let scaleX = loupeRect.width / gridSpan
            let scaleY = loupeRect.height / gridSpan
            let destX = loupeRect.minX + (validCrop.minX - wantedCrop.minX) * scaleX
            let destW = validCrop.width * scaleX
            let offsetFromTop = (validCrop.minY - wantedCrop.minY) * scaleY
            let destH = validCrop.height * scaleY
            let destY = loupeRect.maxY - offsetFromTop - destH
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.draw(zoomed, in: CGRect(x: destX, y: destY, width: destW, height: destH))
            ctx.restoreGState()
        }

        // Center pixel reticle
        let cellSize = loupeSize / gridSpan
        let centerRect = CGRect(
            x: loupeRect.midX - cellSize * 0.5,
            y: loupeRect.midY - cellSize * 0.5,
            width: cellSize,
            height: cellSize
        )
        ctx.setStrokeColor(NSColor.systemYellow.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(centerRect)

        // Bottom color swatch & Hex info bar
        if showMagnifierColorPanel {
            let infoBar = CGRect(x: lx, y: ly, width: loupeSize, height: infoHeight)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.84).cgColor)
            ctx.fill(infoBar)

            if let sample = samplePixelColor(atLocalPoint: pt) {
                let swatch = CGRect(x: lx + 8, y: ly + 10, width: 16, height: 16)
                ctx.setFillColor(NSColor(srgbRed: CGFloat(sample.r) / 255.0, green: CGFloat(sample.g) / 255.0, blue: CGFloat(sample.b) / 255.0, alpha: 1).cgColor)
                ctx.addPath(CGPath(roundedRect: swatch, cornerWidth: 4, cornerHeight: 4, transform: nil))
                ctx.fillPath()

                let formatted = colorFormat == .hex ? sample.hex : colorFormat.formattedString(r: sample.r, g: sample.g, b: sample.b)
                let hintLabel = colorFormat == .hex ? "\(formatted) · C复制" : formatted
                let text = NSAttributedString(
                    string: hintLabel,
                    attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white]
                )
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
                text.draw(at: NSPoint(x: lx + 29, y: ly + 11))
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        ctx.restoreGState()

        // Outer border
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(1.2)
        ctx.addPath(CGPath(roundedRect: cardRect, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawTopControlPills(in ctx: CGContext) {
        let modeTitle = isWindowMode ? "窗口模式" : "区域模式"
        let switchHint = isWindowMode ? "（tab区域模式  ⏎全屏模式）" : "（tab窗口模式  ⏎全屏模式）"

        let pillStr = NSMutableAttributedString(
            string: modeTitle,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
        )
        pillStr.append(
            NSAttributedString(
                string: "   " + switchHint,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: NSColor.white.withAlphaComponent(0.92)
                ]
            )
        )

        let pillSize = pillStr.size()
        let barW = pillSize.width + 26
        let barH: CGFloat = 30
        let barY = bounds.height - barH - 22
        let modeRect = CGRect(x: bounds.midX - barW * 0.5, y: barY, width: barW, height: barH)
        topModePillRect = modeRect
        topShadowPillRect = .zero

        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.76).cgColor)
        ctx.addPath(CGPath(roundedRect: modeRect, cornerWidth: 15, cornerHeight: 15, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: modeRect, cornerWidth: 15, cornerHeight: 15, transform: nil))
        ctx.strokePath()

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        pillStr.draw(at: NSPoint(x: modeRect.minX + 13, y: modeRect.minY + (barH - pillSize.height) * 0.5))
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    private func drawCaptionPill(_ text: String, centeredAt center: CGPoint, in ctx: CGContext) {
        let attr = NSAttributedString(
            string: text,
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold), .foregroundColor: NSColor.white]
        )
        let sz = attr.size()
        let pillW = sz.width + 18
        let pillH: CGFloat = 24
        let x = max(10, min(bounds.width - pillW - 10, center.x - pillW * 0.5))
        let y = max(10, min(bounds.height - pillH - 10, center.y - pillH * 0.5))
        let pill = CGRect(x: x, y: y, width: pillW, height: pillH)

        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.78).cgColor)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        attr.draw(at: NSPoint(x: x + 9, y: y + (pillH - sz.height) * 0.5))
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int {
        Swift.min(range.upperBound, Swift.max(range.lowerBound, self))
    }
}
//
//  ScreenshotQuickAnnotationOverlay.swift
//  LiteView
//
//  In-place screenshot quick annotation overlay: keeps the dimmed selection backdrop open,
//  displays an interactive annotation canvas directly on the selected region, and floats
//  two right-aligned Liquid Glass bars (top: tools + undo/redo/move + saveAs/copy/done/close;
//  bottom: contextual adjustment bar) with automatic edge-aware positioning.
//



// MARK: - In-Place Quick Annotation State

@MainActor
final class QuickAnnotationSessionState: ObservableObject {
    @Published var selectionAppKitRect: CGRect
    @Published var baseCGImage: CGImage
    let scaleFactor: CGFloat
    let snapshots: [CGDirectDisplayID: FrozenDisplaySnapshot]
    let displayID: CGDirectDisplayID

    @Published var annotations: [AnnotationItem] = []
    @Published var activeTool: AnnotationTool = .arrow
    @Published var activeLineGroupTool: AnnotationTool = .arrow
    @Published var activeShapeGroupTool: AnnotationTool = .rectangle
    @Published var isMoveSelectionMode: Bool = false

    @Published var color: RGBAColor = .defaultBlue
    @Published var lineWidthRatio: CGFloat = 0.0055
    @Published var lineStyle: AnnotationLineStyle = .solid
    @Published var fillShape: Bool = false
    @Published var opacity: CGFloat = 1.0
    @Published var textFontName: String = "PingFang SC"
    @Published var textFontSize: CGFloat = 24
    @Published var textIsBold: Bool = false
    @Published var textIsItalic: Bool = false
    @Published var stepStyle: StepNumberStyle = .outlinedCircle
    @Published var stepSizeRatio: CGFloat = 0.026
    @Published var nextStepNumber: Int = 1
    @Published var pendingManualStepNumber: Int? = nil
    @Published var mosaicStyle: MosaicStyle = .pixellate
    @Published var eraserMode: EraserMode = .pixel
    @Published var eraserWidthRatio: CGFloat = 0.012

    fileprivate var colorPanelBridge: QuickAnnotationColorPanelBridge?

    // Inline text input state (normalized [0, 1] in selection)
    @Published var editingTextOrigin: CGPoint? = nil
    @Published var editingTextContent: String = ""

    @Published private(set) var undoStack: [[AnnotationItem]] = []
    @Published private(set) var redoStack: [[AnnotationItem]] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var canMoveSelection: Bool { true }

    init(
        selectionAppKitRect: CGRect,
        baseCGImage: CGImage,
        scaleFactor: CGFloat,
        snapshots: [CGDirectDisplayID: FrozenDisplaySnapshot],
        displayID: CGDirectDisplayID
    ) {
        self.selectionAppKitRect = selectionAppKitRect
        self.baseCGImage = baseCGImage
        self.scaleFactor = scaleFactor
        self.snapshots = snapshots
        self.displayID = displayID
    }

    func selectTool(_ tool: AnnotationTool) {
        commitInlineTextIfNeeded()
        isMoveSelectionMode = false
        if tool != .stepNumber {
            pendingManualStepNumber = nil
        }
        if tool.isLineGroupTool { activeLineGroupTool = tool }
        if tool.isShapeGroupTool { activeShapeGroupTool = tool }
        activeTool = tool
    }

    func selectStepNumber(style: StepNumberStyle, specificNumber: Int? = nil) {
        commitInlineTextIfNeeded()
        isMoveSelectionMode = false
        stepStyle = style
        pendingManualStepNumber = specificNumber
        activeTool = .stepNumber
    }

    func openSystemColorPanel() {
        let bridge = colorPanelBridge ?? QuickAnnotationColorPanelBridge(session: self)
        colorPanelBridge = bridge
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        panel.color = color.nsColor
        panel.setTarget(bridge)
        panel.setAction(#selector(QuickAnnotationColorPanelBridge.colorPanelChanged(_:)))
        panel.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    func toggleMoveSelectionMode() {
        commitInlineTextIfNeeded()
        isMoveSelectionMode.toggle()
    }

    func pushUndo() {
        undoStack.append(annotations)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func addAnnotation(_ item: AnnotationItem) {
        pushUndo()
        annotations.append(item)
        syncNextStepNumber()
    }

    private var hasPushedUndoForEraseStroke = false

    func beginEraseStroke() {
        hasPushedUndoForEraseStroke = false
    }

    func endEraseStroke() {
        hasPushedUndoForEraseStroke = false
    }

    func eraseStroke(at normPoint: CGPoint, imageAspect: CGFloat = 1.0) {
        for idx in stride(from: annotations.count - 1, through: 0, by: -1) {
            let item = annotations[idx]
            if item.hitTest(normalizedPoint: normPoint, tolerance: 0.025, imageAspect: imageAspect) {
                if !hasPushedUndoForEraseStroke {
                    pushUndo()
                    hasPushedUndoForEraseStroke = true
                }
                annotations.remove(at: idx)
                syncNextStepNumber()
                return
            }
        }
    }

    func undo() {
        commitInlineTextIfNeeded()
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(annotations)
        annotations = prev
        syncNextStepNumber()
    }

    func redo() {
        commitInlineTextIfNeeded()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        annotations = next
        syncNextStepNumber()
    }

    func beginInlineText(at normPoint: CGPoint) {
        commitInlineTextIfNeeded()
        editingTextOrigin = normPoint
        editingTextContent = ""
    }

    func commitInlineTextIfNeeded() {
        guard let origin = editingTextOrigin else { return }
        let content = editingTextContent.trimmingCharacters(in: .whitespacesAndNewlines)
        editingTextOrigin = nil
        editingTextContent = ""
        guard !content.isEmpty else { return }
        let item = AnnotationItem(
            kind: .text(
                origin: origin,
                text: content,
                fontName: textFontName,
                fontSize: textFontSize,
                isBold: textIsBold,
                isItalic: textIsItalic,
                spans: []
            ),
            color: color,
            lineWidthRatio: lineWidthRatio,
            lineStyle: lineStyle,
            opacity: 1.0
        )
        addAnnotation(item)
    }

    func cancelInlineText() {
        editingTextOrigin = nil
        editingTextContent = ""
    }

    func moveSelection(to newGlobalRect: CGRect) {
        selectionAppKitRect = newGlobalRect
        if !snapshots.isEmpty,
           let recropped = NativeCaptureEngine.cropFrozenSnapshots(
               snapshots,
               appKitRect: newGlobalRect,
               primaryDisplayID: displayID
           ) {
            baseCGImage = recropped.image
        }
    }

    func syncNextStepNumber() {
        let maxNum = annotations.compactMap { $0.stepNumberAttributes?.number }.max() ?? 0
        nextStepNumber = maxNum + 1
    }

    /// 合成最终包含全部标注的高清 CGImage（保留 Display P3 / 原生色彩空间）
    func renderCompositedCGImage() -> CGImage {
        commitInlineTextIfNeeded()
        guard !annotations.isEmpty else { return baseCGImage }
        var state = ImageEditState()
        state.annotations = annotations
        let sourceCI = CIImage(cgImage: baseCGImage)
        return ImagePipelineRenderer.shared.renderFinalCGImage(source: sourceCI, state: state) ?? baseCGImage
    }
}

@MainActor
private final class QuickAnnotationColorPanelBridge: NSObject {
    weak var session: QuickAnnotationSessionState?

    init(session: QuickAnnotationSessionState) {
        self.session = session
    }

    @objc func colorPanelChanged(_ sender: NSColorPanel) {
        guard let session else { return }
        session.color = RGBAColor(nsColor: sender.color)
    }
}

// MARK: - In-Place Quick Annotation Coordinator

@MainActor
final class ScreenshotQuickAnnotationCoordinator {
    static let shared = ScreenshotQuickAnnotationCoordinator()

    enum FinishAction {
        case done(CGImage, CGFloat, CGRect)
        case pin(CGImage, CGFloat, CGRect)
        case saveAs(CGImage, CGFloat, CGRect)
        case copy(CGImage, CGFloat, CGRect)
        case cancel
    }

    private var backdropPanels: [NSPanel] = []
    private var canvasPanel: QuickAnnotationCanvasPanel?
    private var toolbarPanel: QuickAnnotationToolbarPanel?
    private var actionsPanel: QuickAnnotationActionsPanel?
    private var session: QuickAnnotationSessionState?
    private var activeScreen: NSScreen?
    private var keyMonitor: Any?
    private var onFinish: ((FinishAction) -> Void)?

    private init() {}

    var isActive: Bool { session != nil }

    func present(
        selectionAppKitRect: CGRect,
        baseCGImage: CGImage,
        scaleFactor: CGFloat,
        snapshots: [CGDirectDisplayID: FrozenDisplaySnapshot],
        displayID: CGDirectDisplayID,
        onFinish: @escaping (FinishAction) -> Void
    ) {
        dismiss(silent: true)

        guard let screen = CaptureGeometry.screen(for: displayID)
                ?? CaptureGeometry.screenContaining(appKitRect: selectionAppKitRect)
                ?? NSScreen.main
                ?? NSScreen.screens.first else {
            onFinish(.cancel)
            return
        }

        let state = QuickAnnotationSessionState(
            selectionAppKitRect: selectionAppKitRect,
            baseCGImage: baseCGImage,
            scaleFactor: scaleFactor,
            snapshots: snapshots,
            displayID: displayID
        )
        self.session = state
        self.activeScreen = screen
        self.onFinish = onFinish

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // 1. 在所有屏幕上保持暗色遮罩与选区镂空背景（置于 .screenSaver + 1，无缝接管选区面板）
        for scr in NSScreen.screens {
            guard let did = scr.cgDisplayID else { continue }
            let snap = snapshots[did]
            let panel = QuickAnnotationBackdropPanel(
                screen: scr,
                snapshot: snap,
                selectionGlobalRect: selectionAppKitRect
            )
            panel.orderFrontRegardless()
            backdropPanels.append(panel)
        }

        // 2. 在选区正上方创建可交互标注画布面板
        let cPanel = QuickAnnotationCanvasPanel(
            screen: screen,
            session: state,
            onSelectionMoved: { [weak self] newRect in
                self?.syncSelectionRectChange(newRect)
            },
            onSelectionMoveFinished: { [weak self] newRect in
                self?.refreshMovedSelectionImageIfNeeded(newRect)
            }
        )
        cPanel.orderFrontRegardless()
        cPanel.makeKey()
        canvasPanel = cPanel

        // 3. 创建双行右对齐工具与调整栏（优先放选区上侧，空间不足自动切下侧）
        let tPanel = QuickAnnotationToolbarPanel(
            screenFrame: screen.frame,
            session: state,
            onSelectionMoved: { [weak self] newRect in
                self?.syncSelectionRectChange(newRect)
            },
            onSelectionMoveFinished: { [weak self] newRect in
                self?.refreshMovedSelectionImageIfNeeded(newRect)
            }
        )
        toolbarPanel = tPanel

        // 4. 创建完成/关闭/钉图/另存/复制五按钮竖向操作栏（优先放选区右侧，空间不足自动切左侧）
        let aPanel = QuickAnnotationActionsPanel(
            onDone: { [weak self] in self?.performAction(.done) },
            onClose: { [weak self] in self?.performAction(.close) },
            onPin: { [weak self] in self?.performAction(.pin) },
            onSaveAs: { [weak self] in self?.performAction(.saveAs) },
            onCopy: { [weak self] in self?.performAction(.copy) }
        )
        actionsPanel = aPanel

        repositionToolbar(for: selectionAppKitRect, on: screen)
        tPanel.orderFrontRegardless()
        aPanel.orderFrontRegardless()

        installKeyboardShortcuts()
    }

    func dismiss(silent: Bool = false) {
        removeKeyboardShortcuts()
        let cb = onFinish
        onFinish = nil
        session = nil
        activeScreen = nil

        let allPanels: [NSPanel] = [toolbarPanel, actionsPanel, canvasPanel].compactMap { $0 } + backdropPanels
        toolbarPanel = nil
        actionsPanel = nil
        canvasPanel = nil
        backdropPanels.removeAll()

        for p in allPanels {
            if let bp = p as? QuickAnnotationBackdropPanel {
                bp.releaseResources()
            }
            p.contentView?.layer?.contents = nil
            p.contentView = nil
            p.setFrame(NSRect(x: 0, y: 0, width: 1, height: 1), display: false)
            p.orderOut(nil)
            p.close()
        }

        if !silent {
            cb?(.cancel)
        }

        CATransaction.flush()
        LiteViewMemoryReclaimer.scheduleDeepReclaim()
    }

    private enum InternalAction { case copy, pin, saveAs, done, close }

    private func performAction(_ action: InternalAction) {
        guard let state = session else {
            dismiss(silent: false)
            return
        }
        let cb = onFinish
        let rect = state.selectionAppKitRect
        let scale = state.scaleFactor

        switch action {
        case .close:
            dismiss(silent: true)
            cb?(.cancel)
        case .copy:
            let finalCG = state.renderCompositedCGImage()
            dismiss(silent: true)
            cb?(.copy(finalCG, scale, rect))
        case .pin:
            let finalCG = state.renderCompositedCGImage()
            dismiss(silent: true)
            cb?(.pin(finalCG, scale, rect))
        case .saveAs:
            let finalCG = state.renderCompositedCGImage()
            dismiss(silent: true)
            cb?(.saveAs(finalCG, scale, rect))
        case .done:
            let finalCG = state.renderCompositedCGImage()
            dismiss(silent: true)
            cb?(.done(finalCG, scale, rect))
        }
    }

    private func syncSelectionRectChange(_ newGlobalRect: CGRect) {
        for p in backdropPanels {
            if let bp = p as? QuickAnnotationBackdropPanel {
                bp.updateSelectionGlobalRect(newGlobalRect)
            }
        }
        if let screen = activeScreen {
            repositionToolbar(for: newGlobalRect, on: screen)
        }
    }

    private func refreshMovedSelectionImageIfNeeded(_ newGlobalRect: CGRect) {
        guard let state = session, state.snapshots.isEmpty else { return }
        Task { @MainActor [weak state] in
            guard let state else { return }
            if let res = try? await NativeCaptureEngine.shared.captureAreaLive(
                appKitRect: newGlobalRect,
                showsCursor: CapturePreferences.shared.showCursorInScreenshot
            ) {
                state.baseCGImage = res.image
            }
        }
    }

    /// 工具与调整栏优先放在截图区上侧（空间不足切下侧）；完成/关闭/另存/复制优先放在截图区右侧（空间不足切左侧）
    private func repositionToolbar(for selRect: CGRect, on screen: NSScreen) {
        let vf = screen.visibleFrame
        let gap: CGFloat = 10

        // A. 工具与调整栏：固定面板容器尺寸与右边界锚点，防止切换工具或点击「填充」变宽时触发窗口右移
        if let tPanel = toolbarPanel {
            let barW: CGFloat = 540
            let barH: CGFloat = 92
            let maxContentWidth: CGFloat = 504

            let minAllowedMaxX = min(vf.maxX - 10, vf.minX + 10 + maxContentWidth)
            let targetMaxX = max(minAllowedMaxX, min(vf.maxX - 10, selRect.maxX))
            let originX = targetMaxX - barW

            let aboveY = selRect.maxY + gap
            let belowY = selRect.minY - barH - gap
            let topPopoverHeadroom: CGFloat = 84
            let bottomPopoverHeadroom: CGFloat = 84
            let originY: CGFloat
            if aboveY + barH <= vf.maxY - topPopoverHeadroom {
                originY = aboveY
            } else if belowY >= vf.minY + bottomPopoverHeadroom {
                originY = belowY
            } else if aboveY + barH <= vf.maxY - 12 {
                originY = aboveY
            } else if belowY >= vf.minY + 12 {
                originY = belowY
            } else {
                originY = max(vf.minY + bottomPopoverHeadroom, min(vf.maxY - barH - topPopoverHeadroom, selRect.maxY - barH - 12))
            }
            tPanel.setFrame(NSRect(x: originX, y: originY, width: barW, height: barH), display: true)
        }

        // B. 完成/关闭/另存/复制四按钮：优先右侧，不足切左侧（精确按内部 NSHostingView 实测高度分配窗口，确保上下胶囊边框 100% 完整）
        if let aPanel = actionsPanel {
            let sideSize = aPanel.preferredPanelSize
            let sideW = sideSize.width
            let sideH = sideSize.height

            let rightX = selRect.maxX + gap
            let leftX = selRect.minX - sideW - gap
            let originX: CGFloat
            if rightX + sideW <= vf.maxX - 10 {
                originX = rightX
            } else if leftX >= vf.minX + 10 {
                originX = leftX
            } else {
                originX = max(vf.minX + 10, min(vf.maxX - sideW - 10, selRect.maxX - sideW - 10))
            }

            let preferredY = selRect.maxY - sideH
            let originY = max(vf.minY + 10, min(vf.maxY - sideH - 10, preferredY))
            aPanel.setFrame(NSRect(x: originX, y: originY, width: sideW, height: sideH), display: true)
        }
    }

    private func installKeyboardShortcuts() {
        removeKeyboardShortcuts()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let state = self.session else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

            // 正在输入内联文字时仅处理 ESC
            if state.editingTextOrigin != nil {
                if event.keyCode == 53 {
                    state.cancelInlineText()
                    return nil
                }
                return event
            }

            if event.keyCode == 53 { // ESC
                self.performAction(.close)
                return nil
            }
            if event.keyCode == 36 || event.keyCode == 76 { // Return
                self.performAction(.done)
                return nil
            }
            if mods.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "z" {
                if mods.contains(.shift) {
                    state.redo()
                } else {
                    state.undo()
                }
                return nil
            }
            if mods.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "c" {
                self.performAction(.copy)
                return nil
            }
            return event
        }
    }

    private func removeKeyboardShortcuts() {
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
    }
}

// MARK: - Backdrop Panel (Dimmed Overlay with Cutout)

private final class QuickAnnotationBackdropPanel: NSPanel {
    private let backdropView: QuickAnnotationBackdropNSView

    init(screen: NSScreen, snapshot: FrozenDisplaySnapshot?, selectionGlobalRect: CGRect) {
        self.backdropView = QuickAnnotationBackdropNSView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            screenFrame: screen.frame,
            snapshot: snapshot,
            selectionGlobalRect: selectionGlobalRect
        )
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        isOpaque = (snapshot != nil)
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        sharingType = .none
        ignoresMouseEvents = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = backdropView
        setFrame(screen.frame, display: true)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    func updateSelectionGlobalRect(_ rect: CGRect) {
        backdropView.selectionGlobalRect = rect
        backdropView.refreshBackdropLayers()
    }

    func releaseResources() {
        backdropView.releaseResources()
    }
}

private final class QuickAnnotationBackdropNSView: NSView {
    private let screenFrame: CGRect
    private var snapshot: FrozenDisplaySnapshot?
    var selectionGlobalRect: CGRect

    private let backdropLayer = CALayer()
    private let dimTopLayer = CALayer()
    private let dimBottomLayer = CALayer()
    private let dimLeftLayer = CALayer()
    private let dimRightLayer = CALayer()
    private let selectionBorderLayer = CALayer()

    init(frame: NSRect, screenFrame: CGRect, snapshot: FrozenDisplaySnapshot?, selectionGlobalRect: CGRect) {
        self.screenFrame = screenFrame
        self.snapshot = snapshot
        self.selectionGlobalRect = selectionGlobalRect
        super.init(frame: frame)
        wantsLayer = true
        setupLayers()
        refreshBackdropLayers()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupLayers() {
        guard let root = self.layer else { return }
        backdropLayer.frame = bounds
        backdropLayer.contentsScale = snapshot?.scaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        backdropLayer.contentsGravity = .resize
        backdropLayer.magnificationFilter = .nearest
        backdropLayer.contents = snapshot?.image
        root.addSublayer(backdropLayer)

        let dimColor = NSColor.black.withAlphaComponent(0.42).cgColor
        for dim in [dimTopLayer, dimBottomLayer, dimLeftLayer, dimRightLayer] {
            dim.backgroundColor = dimColor
            root.addSublayer(dim)
        }

        selectionBorderLayer.backgroundColor = NSColor.clear.cgColor
        selectionBorderLayer.borderColor = NSColor.white.withAlphaComponent(0.92).cgColor
        selectionBorderLayer.borderWidth = 1.5
        root.addSublayer(selectionBorderLayer)
    }

    func refreshBackdropLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let localSel = CGRect(
            x: selectionGlobalRect.minX - screenFrame.minX,
            y: selectionGlobalRect.minY - screenFrame.minY,
            width: selectionGlobalRect.width,
            height: selectionGlobalRect.height
        ).intersection(bounds)

        if !localSel.isEmpty {
            dimTopLayer.frame = CGRect(x: 0, y: localSel.maxY, width: bounds.width, height: max(0, bounds.height - localSel.maxY))
            dimBottomLayer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, localSel.minY))
            dimLeftLayer.frame = CGRect(x: 0, y: localSel.minY, width: max(0, localSel.minX), height: localSel.height)
            dimRightLayer.frame = CGRect(x: localSel.maxX, y: localSel.minY, width: max(0, bounds.width - localSel.maxX), height: localSel.height)
            selectionBorderLayer.isHidden = false
            selectionBorderLayer.frame = localSel
        } else {
            dimTopLayer.frame = bounds
            dimBottomLayer.frame = .zero
            dimLeftLayer.frame = .zero
            dimRightLayer.frame = .zero
            selectionBorderLayer.isHidden = true
        }

        CATransaction.commit()
    }

    func releaseResources() {
        snapshot = nil
        backdropLayer.contents = nil
        layer?.sublayers = nil
        layer?.contents = nil
    }
}

// MARK: - Interactive Annotation Canvas Panel (Positioned Over Selection Rect)

private final class QuickAnnotationCanvasPanel: NSPanel {
    init(
        screen: NSScreen,
        session: QuickAnnotationSessionState,
        onSelectionMoved: @escaping (CGRect) -> Void,
        onSelectionMoveFinished: @escaping (CGRect) -> Void
    ) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        let hosting = NSHostingView(
            rootView: QuickAnnotationCanvasOverlayRoot(
                screenFrame: screen.frame,
                session: session,
                onSelectionMoved: onSelectionMoved,
                onSelectionMoveFinished: onSelectionMoveFinished
            )
        )
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.sizingOptions = []
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        contentView = container
        setFrame(screen.frame, display: false)
        hosting.layoutSubtreeIfNeeded()
        displayIfNeeded()
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private struct QuickAnnotationCanvasOverlayRoot: View {
    let screenFrame: CGRect
    @ObservedObject var session: QuickAnnotationSessionState
    let onSelectionMoved: (CGRect) -> Void
    let onSelectionMoveFinished: (CGRect) -> Void

    var body: some View {
        let localRect = CGRect(
            x: session.selectionAppKitRect.minX - screenFrame.minX,
            y: screenFrame.height - (session.selectionAppKitRect.maxY - screenFrame.minY),
            width: session.selectionAppKitRect.width,
            height: session.selectionAppKitRect.height
        )

        ZStack(alignment: .topLeading) {
            Color.clear

            QuickAnnotationDrawableView(
                screenFrame: screenFrame,
                session: session,
                onSelectionMoved: onSelectionMoved,
                onSelectionMoveFinished: onSelectionMoveFinished
            )
            .frame(width: max(1, localRect.width), height: max(1, localRect.height))
            .overlay(
                Rectangle()
                    .strokeBorder(session.isMoveSelectionMode ? Color.accentColor : Color.clear, lineWidth: 2)
                    .allowsHitTesting(false)
            )
            .offset(x: localRect.minX, y: localRect.minY)

            // 内联文本输入浮框
            if let textOrigin = session.editingTextOrigin {
                let px = localRect.minX + textOrigin.x * localRect.width
                let py = localRect.minY + textOrigin.y * localRect.height
                QuickAnnotationInlineTextField(session: session)
                    .position(
                        x: max(110, min(screenFrame.width - 110, px + 80)),
                        y: max(28, min(screenFrame.height - 28, py + 16))
                    )
            }
        }
        .frame(width: screenFrame.width, height: screenFrame.height)
    }
}

private struct QuickAnnotationInlineTextField: View {
    @ObservedObject var session: QuickAnnotationSessionState
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("输入标注文字...", text: $session.editingTextContent)
                .textFieldStyle(.plain)
                .font(
                    Font(
                        AnnotationRenderer.resolvedFont(
                            familyName: session.textFontName,
                            size: min(22, max(13, session.textFontSize * 0.72)),
                            isBold: session.textIsBold,
                            isItalic: session.textIsItalic
                        )
                    )
                )
                .foregroundStyle(Color(nsColor: session.color.nsColor))
                .frame(minWidth: 110, maxWidth: 260)
                .focused($isFocused)
                .onSubmit {
                    session.commitInlineTextIfNeeded()
                }

            Button {
                session.commitInlineTextIfNeeded()
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.green)
            }
            .buttonStyle(.plain)

            Button {
                session.cancelInlineText()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 10))
        .onAppear {
            DispatchQueue.main.async { isFocused = true }
        }
    }
}

private struct QuickAnnotationDrawableView: NSViewRepresentable {
    let screenFrame: CGRect
    @ObservedObject var session: QuickAnnotationSessionState
    let onSelectionMoved: (CGRect) -> Void
    let onSelectionMoveFinished: (CGRect) -> Void

    func makeNSView(context: Context) -> QuickAnnotationCanvasNSView {
        QuickAnnotationCanvasNSView(
            screenFrame: screenFrame,
            session: session,
            onSelectionMoved: onSelectionMoved,
            onSelectionMoveFinished: onSelectionMoveFinished
        )
    }

    func updateNSView(_ nsView: QuickAnnotationCanvasNSView, context: Context) {
        nsView.session = session
        nsView.onSelectionMoved = onSelectionMoved
        nsView.onSelectionMoveFinished = onSelectionMoveFinished
        nsView.refreshCursorAndDisplay()
    }
}

private final class QuickAnnotationCanvasNSView: NSView {
    let screenFrame: CGRect
    var session: QuickAnnotationSessionState
    var onSelectionMoved: (CGRect) -> Void
    var onSelectionMoveFinished: (CGRect) -> Void

    private var draftItem: AnnotationItem?
    private var dragStartNorm: CGPoint = .zero
    private var freehandPoints: [CGPoint] = []
    private var mosaicCache: [MosaicStyle: CGImage] = [:]
    private var cachedMosaicBaseID: ObjectIdentifier?

    // 移动选区拖拽状态
    private var moveDragStartScreenPoint: CGPoint = .zero
    private var moveDragStartRect: CGRect = .zero
    private var isDraggingSelectionMove = false

    init(
        screenFrame: CGRect,
        session: QuickAnnotationSessionState,
        onSelectionMoved: @escaping (CGRect) -> Void,
        onSelectionMoveFinished: @escaping (CGRect) -> Void
    ) {
        self.screenFrame = screenFrame
        self.session = session
        self.onSelectionMoved = onSelectionMoved
        self.onSelectionMoveFinished = onSelectionMoveFinished
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func refreshCursorAndDisplay() {
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func resetCursorRects() {
        discardCursorRects()
        if session.isMoveSelectionMode {
            addCursorRect(bounds, cursor: .openHand)
        } else if session.activeTool == .text {
            addCursorRect(bounds, cursor: .iBeam)
        } else {
            addCursorRect(bounds, cursor: .crosshair)
        }
    }

    private func normalizedPoint(from event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let w = max(1, bounds.width)
        let h = max(1, bounds.height)
        return CGPoint(
            x: max(0, min(1, p.x / w)),
            y: max(0, min(1, p.y / h))
        )
    }

    override func mouseDown(with event: NSEvent) {
        if session.isMoveSelectionMode {
            guard session.canMoveSelection else { return }
            isDraggingSelectionMove = true
            moveDragStartScreenPoint = NSEvent.mouseLocation
            moveDragStartRect = session.selectionAppKitRect
            NSCursor.closedHand.set()
            return
        }

        let norm = normalizedPoint(from: event)
        dragStartNorm = norm

        switch session.activeTool {
        case .text:
            session.beginInlineText(at: norm)
        case .stepNumber:
            let assignedNumber: Int
            if let manual = session.pendingManualStepNumber {
                assignedNumber = manual
                session.pendingManualStepNumber = nil
            } else {
                assignedNumber = session.nextStepNumber
            }
            let item = AnnotationItem(
                kind: .stepNumber(
                    center: norm,
                    number: assignedNumber,
                    style: session.stepStyle,
                    fontName: session.textFontName,
                    sizeRatio: session.stepSizeRatio
                ),
                color: session.color,
                lineWidthRatio: session.lineWidthRatio,
                lineStyle: session.lineStyle,
                opacity: 1.0
            )
            session.addAnnotation(item)
            needsDisplay = true
        case .eraser:
            if session.eraserMode == .stroke {
                let aspect = bounds.width / max(1.0, bounds.height)
                session.beginEraseStroke()
                session.eraseStroke(at: norm, imageAspect: aspect)
                needsDisplay = true
            } else {
                freehandPoints = [norm]
                draftItem = AnnotationItem(
                    kind: .eraserPixel(points: freehandPoints),
                    color: session.color,
                    lineWidthRatio: session.eraserWidthRatio,
                    lineStyle: .solid,
                    opacity: 1.0
                )
            }
        case .pen, .pencil:
            freehandPoints = [norm]
            draftItem = AnnotationItem(
                kind: .freehand(points: freehandPoints),
                color: session.color,
                lineWidthRatio: session.lineWidthRatio,
                lineStyle: session.lineStyle,
                opacity: 1.0
            )
        case .mosaic:
            freehandPoints = [norm]
            draftItem = AnnotationItem(
                kind: .mosaic(points: freehandPoints, rect: nil, pixelScaleRatio: 0.024, style: session.mosaicStyle),
                color: session.color,
                lineWidthRatio: session.lineWidthRatio,
                lineStyle: .solid,
                opacity: 1.0
            )
        case .arrow, .doubleArrow, .line, .rectangle, .ellipse, .triangle:
            draftItem = makeDraftGeometryItem(from: norm, to: norm)
        default:
            break
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if isDraggingSelectionMove {
            let cur = NSEvent.mouseLocation
            let dx = cur.x - moveDragStartScreenPoint.x
            let dy = cur.y - moveDragStartScreenPoint.y
            var moved = moveDragStartRect.offsetBy(dx: dx, dy: dy)
            moved.origin.x = max(screenFrame.minX, min(screenFrame.maxX - moved.width, moved.origin.x))
            moved.origin.y = max(screenFrame.minY, min(screenFrame.maxY - moved.height, moved.origin.y))
            session.moveSelection(to: moved)
            onSelectionMoved(moved)
            needsDisplay = true
            return
        }

        let norm = normalizedPoint(from: event)
        switch session.activeTool {
        case .eraser:
            if session.eraserMode == .stroke {
                let aspect = bounds.width / max(1.0, bounds.height)
                session.eraseStroke(at: norm, imageAspect: aspect)
            } else {
                freehandPoints.append(norm)
                draftItem?.kind = .eraserPixel(points: freehandPoints)
            }
        case .pen, .pencil:
            freehandPoints.append(norm)
            draftItem?.kind = .freehand(points: freehandPoints)
        case .mosaic:
            freehandPoints.append(norm)
            draftItem?.kind = .mosaic(points: freehandPoints, rect: nil, pixelScaleRatio: 0.024, style: session.mosaicStyle)
        case .arrow, .doubleArrow, .line, .rectangle, .ellipse, .triangle:
            draftItem = makeDraftGeometryItem(from: dragStartNorm, to: norm)
        default:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingSelectionMove {
            isDraggingSelectionMove = false
            NSCursor.openHand.set()
            onSelectionMoveFinished(session.selectionAppKitRect)
            return
        }
        session.endEraseStroke()
        if let finished = draftItem {
            draftItem = nil
            freehandPoints = []
            session.addAnnotation(finished)
            needsDisplay = true
        }
    }

    private func makeDraftGeometryItem(from start: CGPoint, to end: CGPoint) -> AnnotationItem {
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: max(0.002, abs(end.x - start.x)),
            height: max(0.002, abs(end.y - start.y))
        )
        let kind: AnnotationKind
        switch session.activeTool {
        case .arrow: kind = .arrow(start: start, end: end)
        case .doubleArrow: kind = .doubleArrow(start: start, end: end)
        case .line: kind = .line(start: start, end: end)
        case .rectangle: kind = .rectangle(rect: rect, filled: session.fillShape)
        case .ellipse: kind = .ellipse(rect: rect, filled: session.fillShape)
        case .triangle: kind = .triangle(rect: rect, filled: session.fillShape)
        default: kind = .arrow(start: start, end: end)
        }
        let alpha: CGFloat = session.activeTool.isShapeGroupTool && session.fillShape ? session.opacity : 1.0
        return AnnotationItem(
            kind: kind,
            color: session.color,
            lineWidthRatio: session.lineWidthRatio,
            lineStyle: session.lineStyle,
            opacity: alpha
        )
    }

    private func mosaicImage(for style: MosaicStyle) -> CGImage? {
        let curID = ObjectIdentifier(session.baseCGImage)
        if cachedMosaicBaseID != curID {
            mosaicCache.removeAll()
            cachedMosaicBaseID = curID
        }
        if let cached = mosaicCache[style] { return cached }
        if let generated = ImagePipelineRenderer.shared.createMosaicCGImage(
            from: session.baseCGImage,
            pixelScaleRatio: 0.024,
            style: style
        ) {
            mosaicCache[style] = generated
            return generated
        }
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let drawRect = bounds

        // 绘制当前选区高清底图
        ctx.saveGState()
        ctx.translateBy(x: 0, y: drawRect.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .none
        ctx.draw(session.baseCGImage, in: drawRect)
        ctx.restoreGState()

        var allItems = session.annotations
        if let d = draftItem { allItems.append(d) }

        // 1. 马赛克层
        for item in allItems {
            if case .mosaic(_, _, _, let style) = item.kind {
                AnnotationRenderer.draw(
                    item: item,
                    in: ctx,
                    imageDrawRect: drawRect,
                    pixelatedCGImage: mosaicImage(for: style),
                    isSelected: false
                )
            }
        }

        // 2. 笔迹与像素橡皮擦独立透明层
        ctx.beginTransparencyLayer(in: drawRect, auxiliaryInfo: nil)
        for item in allItems where item.participatesInInkLayer {
            AnnotationRenderer.draw(item: item, in: ctx, imageDrawRect: drawRect, pixelatedCGImage: nil, isSelected: false)
        }
        ctx.endTransparencyLayer()

        // 3. 矢量图形、线条、文字、序号层
        for item in allItems {
            if case .mosaic = item.kind { continue }
            if item.participatesInInkLayer { continue }
            AnnotationRenderer.draw(item: item, in: ctx, imageDrawRect: drawRect, pixelatedCGImage: nil, isSelected: false)
        }
    }
}

// MARK: - Dual-Row Right-Aligned Liquid Glass Floating Bar Panel

private final class QuickAnnotationToolbarPanel: NSPanel {
    init(
        screenFrame: CGRect,
        session: QuickAnnotationSessionState,
        onSelectionMoved: @escaping (CGRect) -> Void,
        onSelectionMoveFinished: @escaping (CGRect) -> Void
    ) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 92),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 3)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let hosting = NSHostingView(
            rootView: QuickAnnotationFloatingBarsView(
                screenFrame: screenFrame,
                session: session,
                onSelectionMoved: onSelectionMoved,
                onSelectionMoveFinished: onSelectionMoveFinished
            )
        )
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        // 禁止 NSHostingView 在内部子视图（如「填充 100% ▾」）变宽时反向撑大 NSPanel 导致右边缘右移
        hosting.sizingOptions = []
        contentView = hosting
        hosting.layoutSubtreeIfNeeded()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 完成、关闭、钉图、另存、复制五个竖向操作按钮面板（优先位于截图区右侧，空间不足自动切至左侧）
private final class QuickAnnotationActionsPanel: NSPanel {
    private let hostingView: NSHostingView<QuickAnnotationSideActionsView>

    var preferredPanelSize: NSSize {
        hostingView.layoutSubtreeIfNeeded()
        let fit = hostingView.fittingSize
        return NSSize(
            width: max(56, ceil(fit.width) + 4),
            height: max(236, ceil(fit.height) + 4)
        )
    }

    init(
        onDone: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onPin: @escaping () -> Void,
        onSaveAs: @escaping () -> Void,
        onCopy: @escaping () -> Void
    ) {
        let hosting = NSHostingView(
            rootView: QuickAnnotationSideActionsView(
                onDone: onDone,
                onClose: onClose,
                onPin: onPin,
                onSaveAs: onSaveAs,
                onCopy: onCopy
            )
        )
        self.hostingView = hosting
        let initialFit = hosting.fittingSize
        let initW = max(56, ceil(initialFit.width) + 4)
        let initH = max(236, ceil(initialFit.height) + 4)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: initW, height: initH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 3)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let container = NSView(frame: NSRect(x: 0, y: 0, width: initW, height: initH))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.sizingOptions = .intrinsicContentSize
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        contentView = container
        hosting.layoutSubtreeIfNeeded()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 原生 AppKit 拖拽手柄按钮：鼠标按下此按钮不松手，直接拖着整个截屏区域实时移动
private struct QuickAnnotationDragHandleView: NSViewRepresentable {
    let screenFrame: CGRect
    let session: QuickAnnotationSessionState
    let onSelectionMoved: (CGRect) -> Void
    let onSelectionMoveFinished: (CGRect) -> Void

    func makeNSView(context: Context) -> DragHandleNSView {
        let view = DragHandleNSView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        view.screenFrame = screenFrame
        view.session = session
        view.onSelectionMoved = onSelectionMoved
        view.onSelectionMoveFinished = onSelectionMoveFinished
        return view
    }

    func updateNSView(_ nsView: DragHandleNSView, context: Context) {
        nsView.screenFrame = screenFrame
        nsView.session = session
        nsView.onSelectionMoved = onSelectionMoved
        nsView.onSelectionMoveFinished = onSelectionMoveFinished
        nsView.needsDisplay = true
    }

    final class DragHandleNSView: NSView {
        var screenFrame: CGRect = .zero
        weak var session: QuickAnnotationSessionState?
        var onSelectionMoved: ((CGRect) -> Void)?
        var onSelectionMoveFinished: ((CGRect) -> Void)?

        private var isDragging = false
        private var dragStartMouse: CGPoint = .zero
        private var dragStartRect: CGRect = .zero

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            discardCursorRects()
            addCursorRect(bounds, cursor: isDragging ? .closedHand : .openHand)
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            if isDragging {
                ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.20).cgColor)
                ctx.fillEllipse(in: bounds)
            }
            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
            if let img = NSImage(systemSymbolName: "arrow.up.and.down.and.arrow.left.and.right", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let tint: NSColor = isDragging ? .controlAccentColor : .labelColor
                let tinted = NSImage(size: img.size, flipped: false) { rect in
                    img.draw(in: rect)
                    tint.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                let sz = tinted.size
                let drawRect = NSRect(
                    x: (bounds.width - sz.width) * 0.5,
                    y: (bounds.height - sz.height) * 0.5,
                    width: sz.width,
                    height: sz.height
                )
                tinted.draw(in: drawRect)
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard let session else { return }
            session.commitInlineTextIfNeeded()
            isDragging = true
            session.isMoveSelectionMode = true
            dragStartMouse = NSEvent.mouseLocation
            dragStartRect = session.selectionAppKitRect
            NSCursor.closedHand.set()
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard isDragging, let session else { return }
            let cur = NSEvent.mouseLocation
            let dx = cur.x - dragStartMouse.x
            let dy = cur.y - dragStartMouse.y
            var moved = dragStartRect.offsetBy(dx: dx, dy: dy)
            moved.origin.x = max(screenFrame.minX, min(screenFrame.maxX - moved.width, moved.origin.x))
            moved.origin.y = max(screenFrame.minY, min(screenFrame.maxY - moved.height, moved.origin.y))
            session.moveSelection(to: moved)
            onSelectionMoved?(moved)
        }

        override func mouseUp(with event: NSEvent) {
            guard isDragging else { return }
            isDragging = false
            session?.isMoveSelectionMode = false
            NSCursor.openHand.set()
            needsDisplay = true
            if let rect = session?.selectionAppKitRect {
                onSelectionMoveFinished?(rect)
            }
        }
    }
}

private struct QuickAnnotationSideActionsView: View {
    let onDone: () -> Void
    let onClose: () -> Void
    let onPin: () -> Void
    let onSaveAs: () -> Void
    let onCopy: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Button(action: onDone) {
                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .heavy))
                    .foregroundStyle(Color(nsColor: .systemGreen))
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("完成并保存 (⏎)")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .heavy))
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("放弃并关闭 (ESC)")

            Divider().frame(width: 20).opacity(0.38)

            Button(action: onPin) {
                Image(systemName: "pin")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("置顶固定在屏幕上")

            Button(action: onSaveAs) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("另存为…")

            Button(action: onCopy) {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("复制到剪贴板 (⌘C)")
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(4)
    }
}

private struct QuickAnnotationFloatingBarsView: View {
    let screenFrame: CGRect
    @ObservedObject var session: QuickAnnotationSessionState
    let onSelectionMoved: (CGRect) -> Void
    let onSelectionMoveFinished: (CGRect) -> Void

    @State private var showLinePopover = false
    @State private var showShapePopover = false
    @State private var showLineStylePopover = false
    @State private var showFillOpacityPopover = false
    @State private var showFontFamilyPopover = false
    @State private var showFontSizePopover = false
    @State private var showStepSizePopover = false
    @State private var showColorPopover = false
    @State private var expandedStepStylePopover: StepNumberStyle? = nil

    private let lineTools: [AnnotationTool] = [.arrow, .doubleArrow, .line]
    private let shapeTools: [AnnotationTool] = [.rectangle, .ellipse, .triangle]

    private func closeAllPopovers() {
        showLinePopover = false
        showShapePopover = false
        showLineStylePopover = false
        showFillOpacityPopover = false
        showFontFamilyPopover = false
        showFontSizePopover = false
        showStepSizePopover = false
        showColorPopover = false
        expandedStepStylePopover = nil
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            // 第一行：工具栏（左：撤销/前进 + 按住直接拖拽选区；右：全部标注工具）
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    toolbarIconBtn(icon: "arrow.uturn.backward", active: false, disabled: !session.canUndo, help: "撤销 (⌘Z)") {
                        closeAllPopovers()
                        session.undo()
                    }
                    toolbarIconBtn(icon: "arrow.uturn.forward", active: false, disabled: !session.canRedo, help: "前进 (⇧⌘Z)") {
                        closeAllPopovers()
                        session.redo()
                    }
                }

                QuickAnnotationDragHandleView(
                    screenFrame: screenFrame,
                    session: session,
                    onSelectionMoved: onSelectionMoved,
                    onSelectionMoveFinished: onSelectionMoveFinished
                )
                .frame(width: 28, height: 28)
                .help("按住不松手直接拖动整个截图区域")

                barDivider

                lineGroupMenu
                shapeGroupMenu
                toolbarIconBtn(icon: AnnotationTool.text.iconName, active: session.activeTool == .text, help: "文字") {
                    closeAllPopovers()
                    session.selectTool(.text)
                }
                toolbarIconBtn(icon: AnnotationTool.stepNumber.iconName, active: session.activeTool == .stepNumber, help: "添加序号") {
                    closeAllPopovers()
                    session.selectTool(.stepNumber)
                }
                toolbarIconBtn(icon: AnnotationTool.mosaic.iconName, active: session.activeTool == .mosaic, help: "马赛克") {
                    closeAllPopovers()
                    session.selectTool(.mosaic)
                }
                toolbarIconBtn(icon: AnnotationTool.pen.iconName, active: session.activeTool == .pen, help: "画笔") {
                    closeAllPopovers()
                    session.selectTool(.pen)
                }
                toolbarIconBtn(icon: AnnotationTool.eraser.iconName, active: session.activeTool == .eraser, help: "橡皮擦") {
                    closeAllPopovers()
                    session.selectTool(.eraser)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .fixedSize(horizontal: true, vertical: false)
            .glassEffect(.regular.interactive(), in: .capsule)

            // 第二行：调整栏（右对齐，随工具切换）
            HStack(spacing: 7) {
                adjustmentControls
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .fixedSize(horizontal: true, vertical: false)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .onChange(of: session.activeTool) { _, _ in
            closeAllPopovers()
        }
    }

    private var barDivider: some View {
        Divider().frame(height: 16).opacity(0.42)
    }

    /// 点击向上展开线条子菜单（与下方工具调整栏向下展开方向相反，防止互相遮挡）
    private var lineGroupMenu: some View {
        let active = session.activeTool.isLineGroupTool
        return Button {
            let willOpen = !showLinePopover
            closeAllPopovers()
            session.selectTool(session.activeLineGroupTool)
            showLinePopover = willOpen
        } label: {
            Image(systemName: session.activeLineGroupTool.iconName)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(active ? Color.accentColor.opacity(0.16) : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(session.activeLineGroupTool.title)
        .popover(isPresented: $showLinePopover, arrowEdge: .top) {
            HStack(spacing: 2) {
                ForEach(lineTools) { tool in
                    let picked = session.activeTool == tool
                    Button {
                        let didSwitch = (session.activeTool != tool)
                        session.selectTool(tool)
                        if didSwitch { showLinePopover = false }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(picked ? Color.accentColor.opacity(0.16) : Color.clear)
                                .frame(width: 28, height: 28)
                            Image(systemName: tool.iconName)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(picked ? Color.accentColor : Color.primary)
                        }
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(tool.title)
                }
            }
            .padding(4)
        }
    }

    /// 点击向上展开图形子菜单（与下方工具调整栏向下展开方向相反，防止互相遮挡）
    private var shapeGroupMenu: some View {
        let active = session.activeTool.isShapeGroupTool
        return Button {
            let willOpen = !showShapePopover
            closeAllPopovers()
            session.selectTool(session.activeShapeGroupTool)
            showShapePopover = willOpen
        } label: {
            Image(systemName: session.activeShapeGroupTool.iconName)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(active ? Color.accentColor.opacity(0.16) : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(session.activeShapeGroupTool.title)
        .popover(isPresented: $showShapePopover, arrowEdge: .top) {
            HStack(spacing: 2) {
                ForEach(shapeTools) { tool in
                    let picked = session.activeTool == tool
                    Button {
                        let didSwitch = (session.activeTool != tool)
                        session.selectTool(tool)
                        if didSwitch { showShapePopover = false }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(picked ? Color.accentColor.opacity(0.16) : Color.clear)
                                .frame(width: 28, height: 28)
                            Image(systemName: tool.iconName)
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(picked ? Color.accentColor : Color.primary)
                        }
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(tool.title)
                }
            }
            .padding(4)
        }
    }

    private func toolbarIconBtn(
        icon: String,
        active: Bool,
        disabled: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14.5, weight: .medium))
                .foregroundStyle(
                    disabled ? Color.secondary.opacity(0.4) : (active ? Color.accentColor : Color.primary)
                )
                .frame(width: 28, height: 28)
                .background(Circle().fill(active ? Color.accentColor.opacity(0.16) : Color.clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    private func actionTextBtn(icon: String, title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: Contextual Adjustment Controls

    @ViewBuilder
    private var adjustmentControls: some View {
        switch session.activeTool {
        case .arrow, .doubleArrow, .line, .pen, .pencil:
            quickLineStyleGroup
            barDivider
            quickStrokeWidthGroup
            barDivider
            quickColorPickerGroup

        case .rectangle, .ellipse, .triangle:
            quickFillOpacityButton
            barDivider
            quickLineStyleGroup
            barDivider
            quickStrokeWidthGroup
            barDivider
            quickColorPickerGroup

        case .text:
            quickBoldItalicGroup
            barDivider
            quickFontFamilyGroup
            quickFontSizeGroup
            barDivider
            quickColorPickerGroup

        case .stepNumber:
            quickStepStyleGroup
            barDivider
            quickStepSizeGroup
            barDivider
            quickColorPickerGroup

        case .mosaic:
            quickStrokeWidthGroup
            barDivider
            quickMosaicTypeGroup

        case .eraser:
            quickEraserControls

        default:
            quickColorPickerGroup
        }
    }

    private var quickColorPickerGroup: some View {
        let activeColor = session.color
        let matchesQuickFive = RGBAColor.commonFivePresets.contains { activeColor.isApproximatelyEqual(to: $0.color) }
        return HStack(spacing: 4) {
            ForEach(RGBAColor.commonFivePresets, id: \.name) { preset in
                let selected = activeColor.isApproximatelyEqual(to: preset.color)
                Button {
                    closeAllPopovers()
                    session.color = preset.color
                } label: {
                    ZStack {
                        if selected {
                            Circle()
                                .stroke(Color.accentColor, lineWidth: 1.5)
                                .frame(width: 18, height: 18)
                        }
                        Circle()
                            .fill(Color(nsColor: preset.color.nsColor))
                            .frame(width: 14, height: 14)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5)
                            )
                    }
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(preset.name)
            }

            Button {
                let willOpen = !showColorPopover
                closeAllPopovers()
                showColorPopover = willOpen
            } label: {
                HStack(spacing: 3) {
                    ZStack {
                        Circle()
                            .strokeBorder(
                                AngularGradient(
                                    colors: [.red, .orange, .yellow, .green, .blue, .purple, .red],
                                    center: .center
                                ),
                                lineWidth: 2.2
                            )
                            .frame(width: 15, height: 15)

                        Circle()
                            .fill(matchesQuickFive ? Color.clear : Color(nsColor: activeColor.nsColor))
                            .frame(width: 9, height: 9)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 5)
                .frame(height: 24)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("更多颜色")
            .popover(isPresented: $showColorPopover, arrowEdge: .bottom) {
                MacNativeColorPopoverContent(
                    activeColor: activeColor,
                    onSelectColor: { color in
                        session.color = color
                        showColorPopover = false
                    },
                    onOpenSystemColorPanel: {
                        showColorPopover = false
                        DispatchQueue.main.async {
                            session.openSystemColorPanel()
                        }
                    }
                )
            }
        }
    }

    private var quickStrokeWidthGroup: some View {
        HStack(spacing: 3) {
            HoverHighlightDotButton(dotSize: 4.5, helpText: "减小粗细") {
                session.lineWidthRatio = max(0.002, session.lineWidthRatio - 0.0015)
            }
            NativeInlineSlider(
                value: Binding(
                    get: { Double(session.lineWidthRatio) },
                    set: { session.lineWidthRatio = CGFloat($0) }
                ),
                range: 0.002...0.018
            )
            .frame(width: 58, height: 22)
            HoverHighlightDotButton(dotSize: 10, helpText: "增大粗细") {
                session.lineWidthRatio = min(0.018, session.lineWidthRatio + 0.0015)
            }
        }
    }

    private var quickLineStyleGroup: some View {
        Button {
            let willOpen = !showLineStylePopover
            closeAllPopovers()
            showLineStylePopover = willOpen
        } label: {
            HStack(spacing: 4) {
                LineSamplePreview(style: session.lineStyle, width: 22)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("点击切换线条样式")
        .popover(isPresented: $showLineStylePopover, arrowEdge: .bottom) {
            VStack(spacing: 4) {
                ForEach(AnnotationLineStyle.allCases) { style in
                    Button {
                        session.lineStyle = style
                        showLineStylePopover = false
                    } label: {
                        HStack(spacing: 8) {
                            LineSamplePreview(style: style, width: 54)
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                                .opacity(session.lineStyle == style ? 1 : 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
    }

    private var quickFillOpacityButton: some View {
        let isFilled = session.fillShape
        let pct = Int(round(session.opacity * 100))
        return HStack(spacing: 0) {
            Button {
                session.fillShape.toggle()
                if !session.fillShape { showFillOpacityPopover = false }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isFilled ? "square.fill" : "square")
                        .font(.system(size: 11, weight: .semibold))
                    Text("填充")
                        .font(.system(size: 11, weight: isFilled ? .semibold : .medium))
                    if isFilled {
                        Text("\(pct)%")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .frame(width: 34, alignment: .trailing)
                    }
                }
                .foregroundStyle(isFilled ? Color.accentColor : Color.primary)
                .padding(.leading, 8)
                .padding(.trailing, isFilled ? 5 : 8)
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isFilled ? "点击关闭图形填充" : "点击开启图形填充")

            if isFilled {
                Divider()
                    .frame(height: 12)
                    .opacity(0.32)

                Button {
                    let willOpen = !showFillOpacityPopover
                    closeAllPopovers()
                    showFillOpacityPopover = willOpen
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("点击调节填充透明度")
                .popover(isPresented: $showFillOpacityPopover, arrowEdge: .bottom) {
                    IsolatedFillOpacityPopover(
                        opacity: Double(session.opacity),
                        onChange: { session.opacity = CGFloat($0) },
                        onEditingChanged: { _ in }
                    )
                }
            }
        }
        .background(Capsule().fill(isFilled ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06)))
    }

    private var quickBoldItalicGroup: some View {
        HStack(spacing: 4) {
            Button { session.textIsBold.toggle() } label: {
                Image(systemName: "bold")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(session.textIsBold ? Color.accentColor : Color.primary)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6).fill(session.textIsBold ? Color.accentColor.opacity(0.16) : .clear))
            }
            .buttonStyle(.plain)
            Button { session.textIsItalic.toggle() } label: {
                Image(systemName: "italic")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(session.textIsItalic ? Color.accentColor : Color.primary)
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 6).fill(session.textIsItalic ? Color.accentColor.opacity(0.16) : .clear))
            }
            .buttonStyle(.plain)
        }
    }

    private var quickFontFamilyGroup: some View {
        Button {
            let willOpen = !showFontFamilyPopover
            closeAllPopovers()
            showFontFamilyPopover = willOpen
        } label: {
            HStack(spacing: 4) {
                Text(session.textFontName)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .frame(maxWidth: 88, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("点击选择字体")
        .popover(isPresented: $showFontFamilyPopover, arrowEdge: .bottom) {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(AppViewModel.availableSystemFonts, id: \.self) { family in
                        Button {
                            session.textFontName = family
                            showFontFamilyPopover = false
                        } label: {
                            HStack {
                                Text(family).font(.custom(family, size: 12))
                                Spacer()
                                if session.textFontName == family {
                                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
            }
            .frame(width: 190, height: 220)
        }
    }

    private var quickFontSizeGroup: some View {
        let currentFontSize = session.textFontSize
        return HStack(spacing: 4) {
            Button {
                let willOpen = !showFontSizePopover
                closeAllPopovers()
                showFontSizePopover = willOpen
            } label: {
                HStack(spacing: 4) {
                    Text("\(Int(round(currentFontSize)))")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .frame(minWidth: 22, alignment: .center)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 7)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
                        )
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("字体大小")
            .popover(isPresented: $showFontSizePopover, arrowEdge: .bottom) {
                VStack(spacing: 2) {
                    ForEach(AppViewModel.commonFontSizes, id: \.self) { sz in
                        let selected = Int(round(currentFontSize)) == Int(sz)
                        Button {
                            session.textFontSize = sz
                            showFontSizePopover = false
                        } label: {
                            HStack {
                                Text("\(Int(sz))")
                                    .font(.system(size: 12, design: .monospaced))
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .frame(width: 96)
            }

            Button {
                session.textFontSize = min(96, session.textFontSize + 2)
            } label: {
                Text("A+")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 24, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("增大字号")

            Button {
                session.textFontSize = max(10, session.textFontSize - 2)
            } label: {
                Text("A-")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 24, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("减小字号")
        }
    }

    private var quickStepStyleGroup: some View {
        let activeStyle = session.stepStyle
        let activeColor = session.color
        let activeFont = session.textFontName
        let displayNum = session.pendingManualStepNumber ?? session.nextStepNumber

        return HStack(spacing: 4) {
            ForEach(StepNumberStyle.allCases, id: \.rawValue) { style in
                let isSelected = activeStyle == style
                let isPopoverPresented = Binding<Bool>(
                    get: { expandedStepStylePopover == style },
                    set: { expanded in
                        expandedStepStylePopover = expanded ? style : (expandedStepStylePopover == style ? nil : expandedStepStylePopover)
                    }
                )

                HStack(spacing: 1) {
                    Button {
                        closeAllPopovers()
                        session.selectStepNumber(style: style, specificNumber: nil)
                    } label: {
                        StepNumberBadgePreview(
                            number: isSelected ? displayNum : 1,
                            style: style,
                            rgbaColor: activeColor,
                            fontName: activeFont,
                            size: 19
                        )
                        .frame(height: 24)
                        .frame(minWidth: 24)
                        .padding(.horizontal, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("\(style.title)（点击后连续点击图片递增添加序号）")

                    Button {
                        let willOpen = (expandedStepStylePopover != style)
                        closeAllPopovers()
                        expandedStepStylePopover = willOpen ? style : nil
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("展开 0–10 单独添加\(style.title)")
                    .popover(isPresented: isPopoverPresented, arrowEdge: .bottom) {
                        StepNumberExpandGridPopover(
                            style: style,
                            rgbaColor: activeColor,
                            fontName: activeFont,
                            selectedManualNumber: (isSelected ? session.pendingManualStepNumber : nil),
                            onSelectNumber: { num in
                                session.selectStepNumber(style: style, specificNumber: num)
                                expandedStepStylePopover = nil
                            }
                        )
                    }
                }
                .padding(.horizontal, 3)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.12), lineWidth: 0.9)
                        )
                )
            }
        }
    }

    private var quickStepSizeGroup: some View {
        let currentDisplaySize = session.stepSizeRatio * 1000.0
        let presets = AppViewModel.commonFontSizes.filter { $0 >= 14 && $0 <= 80 }
        return HStack(spacing: 4) {
            Button {
                let willOpen = !showStepSizePopover
                closeAllPopovers()
                showStepSizePopover = willOpen
            } label: {
                HStack(spacing: 4) {
                    Text("\(Int(round(currentDisplaySize)))")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .frame(minWidth: 22, alignment: .center)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 7)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
                        )
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("序号大小")
            .popover(isPresented: $showStepSizePopover, arrowEdge: .bottom) {
                VStack(spacing: 2) {
                    ForEach(presets, id: \.self) { sz in
                        let selected = Int(round(currentDisplaySize)) == Int(sz)
                        Button {
                            session.stepSizeRatio = sz / 1000.0
                            showStepSizePopover = false
                        } label: {
                            HStack {
                                Text("\(Int(sz))")
                                    .font(.system(size: 12, design: .monospaced))
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .frame(width: 96)
            }

            Button {
                session.stepSizeRatio = min(0.08, session.stepSizeRatio + 0.002)
            } label: {
                Text("A+")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 24, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("增大序号大小")

            Button {
                session.stepSizeRatio = max(0.014, session.stepSizeRatio - 0.002)
            } label: {
                Text("A-")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 24, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("减小序号大小")
        }
    }

    private var quickMosaicTypeGroup: some View {
        HStack(spacing: 4) {
            ForEach(MosaicStyle.allCases) { style in
                let active = session.mosaicStyle == style
                Button { session.mosaicStyle = style } label: {
                    Image(systemName: style.iconName)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(active ? Color.accentColor : Color.primary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(active ? Color.accentColor.opacity(0.16) : .clear))
                }
                .buttonStyle(.plain)
                .help(style.title)
            }
        }
    }

    private var quickEraserControls: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                HoverHighlightDotButton(dotSize: 4.5, helpText: "减小橡皮擦") {
                    session.eraserWidthRatio = max(0.003, session.eraserWidthRatio - 0.002)
                }

                NativeInlineSlider(
                    value: Binding(
                        get: { Double(session.eraserWidthRatio) },
                        set: { session.eraserWidthRatio = CGFloat($0) }
                    ),
                    range: 0.003...0.030
                )
                .frame(width: 68, height: 22)

                HoverHighlightDotButton(dotSize: 10, helpText: "增大橡皮擦") {
                    session.eraserWidthRatio = min(0.030, session.eraserWidthRatio + 0.002)
                }
            }

            barDivider

            HStack(spacing: 3) {
                ForEach(EraserMode.allCases) { mode in
                    let active = session.eraserMode == mode
                    Button { session.eraserMode = mode } label: {
                        HStack(spacing: 3) {
                            Image(systemName: mode.iconName)
                                .font(.system(size: 12, weight: .medium))
                            Text(mode.rawValue)
                                .font(.system(size: 11, weight: active ? .semibold : .medium))
                        }
                        .foregroundStyle(active ? Color.accentColor : Color.primary)
                        .padding(.horizontal, 7)
                        .frame(height: 25)
                        .background(Capsule().fill(active ? Color.accentColor.opacity(0.16) : .clear))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
