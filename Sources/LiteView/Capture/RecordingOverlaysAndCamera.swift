//
//  RecordingOverlaysAndCamera.swift
//  LiteView
//
//  Complete Snapzy-ported recording overlays:
//  - RecordingRegionOverlayWindow (multi-display interactive region move/resize/reselect + live dim toggle)
//  - RecordingCameraDeviceProvider & RecordingCameraOverlayWindow (8-point magnetic snapping, 16:9/1:1/circle,
//    S/M/L presets, mirror, Continuity Camera support, disconnect/reconnect recovery, right-click menu)
//  - MouseClickHighlightWindow & MouseClickHighlightService (multi-ring CAShapeLayer ripples + drag hold circle)
//  - KeystrokeOverlayWindow & KeystrokeMonitorService (CGEvent tap + NSEvent fallback, animated keystroke badge)
//
//  Adapted from Snapzy (https://github.com/duongductrong/Snapzy, BSD 3-Clause License,
//  Copyright (c) 2026 Trong Duong Duc).
//

import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import QuartzCore

// MARK: - 1. Cross-Display Persistent Recording Region Overlay

enum RecordingResizeHandle {
    case topLeft, top, topRight
    case left, right
    case bottomLeft, bottom, bottomRight
}

@MainActor
protocol RecordingRegionOverlayDelegate: AnyObject {
    func overlay(_ overlay: RecordingRegionOverlayWindow, didMoveRegionTo rect: CGRect)
    func overlayDidFinishMoving(_ overlay: RecordingRegionOverlayWindow)
    func overlay(_ overlay: RecordingRegionOverlayWindow, didResizeRegionTo rect: CGRect)
    func overlayDidFinishResizing(_ overlay: RecordingRegionOverlayWindow)
    func overlay(_ overlay: RecordingRegionOverlayWindow, didReselectWithRect rect: CGRect)
}

@MainActor
final class RecordingRegionOverlayWindow: NSPanel {
    weak var interactionDelegate: RecordingRegionOverlayDelegate?
    private let overlayView: RecordingRegionOverlayView

    init(screen: NSScreen, highlightRect: CGRect) {
        self.overlayView = RecordingRegionOverlayView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            highlightRect: highlightRect,
            backingScale: screen.backingScaleFactor
        )

        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        level = .floating
        ignoresMouseEvents = true
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        animationBehavior = .none
        isMovable = false
        isMovableByWindowBackground = false
        minSize = screen.frame.size
        maxSize = screen.frame.size

        overlayView.overlayWindow = self
        contentView = overlayView
        setFrame(screen.frame, display: true)
    }

    var overlayWindowID: CGWindowID { CGWindowID(windowNumber) }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func updateHighlightRect(_ rect: CGRect) {
        let oldLocal = overlayView.localHighlightRect()
        overlayView.highlightRect = rect
        let newLocal = overlayView.localHighlightRect()
        let pad: CGFloat = 48
        let dirty = oldLocal.insetBy(dx: -pad, dy: -pad).union(newLocal.insetBy(dx: -pad, dy: -pad))
        overlayView.setNeedsDisplay(dirty)
    }

    func hideBorder() {
        overlayView.showBorder = false
        overlayView.needsDisplay = true
    }

    func showBorder() {
        overlayView.showBorder = true
        overlayView.needsDisplay = true
    }

    func setDimEnabled(_ enabled: Bool) {
        guard overlayView.showDim != enabled else { return }
        overlayView.showDim = enabled
        overlayView.needsDisplay = true
    }

    func setInteractionEnabled(_ enabled: Bool) {
        ignoresMouseEvents = !enabled
        overlayView.isInteractionEnabled = enabled
        overlayView.refreshCursor()
    }

    func setInteractionEnabledIfNeeded(_ enabled: Bool) {
        guard overlayView.isInteractionEnabled != enabled else { return }
        setInteractionEnabled(enabled)
    }

    override func close() {
        overlayView.cleanupMonitors()
        NSCursor.arrow.set()
        super.close()
    }
}

final class RecordingRegionOverlayView: NSView {
    var highlightRect: CGRect
    let backingScale: CGFloat
    var showBorder: Bool = true
    var showDim: Bool = true
    var isInteractionEnabled: Bool = false
    weak var overlayWindow: RecordingRegionOverlayWindow?

    private var isDragging = false
    private var dragOffset: CGPoint = .zero
    private var isResizing = false
    private var activeHandle: RecordingResizeHandle?
    private var resizeStartRect: CGRect = .zero
    private var resizeStartScreenPoint: CGPoint = .zero
    private var isNewSelecting = false
    private var newSelectionStart: CGPoint = .zero
    private var newSelectionEnd: CGPoint = .zero

    private var crossDisplayLocalMonitor: Any?
    private var crossDisplayGlobalMonitor: Any?
    private var trackingAreaRef: NSTrackingArea?

    private let dimColor = NSColor.black.withAlphaComponent(0.42)
    private let borderColor = NSColor.white
    private let borderWidth: CGFloat = 1.5
    private let handleHitSize: CGFloat = 11.0
    private let cornerHandleLength: CGFloat = 18.0
    private let edgeHandleLength: CGFloat = 22.0
    private let handleThickness: CGFloat = 3.0
    private let minimumSelectionSize: CGFloat = 64.0

    init(frame: CGRect, highlightRect: CGRect, backingScale: CGFloat) {
        self.highlightRect = highlightRect
        self.backingScale = max(1.0, backingScale)
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .cursorUpdate],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    func cleanupMonitors() {
        if let m = crossDisplayLocalMonitor { NSEvent.removeMonitor(m); crossDisplayLocalMonitor = nil }
        if let m = crossDisplayGlobalMonitor { NSEvent.removeMonitor(m); crossDisplayGlobalMonitor = nil }
        isDragging = false
        isResizing = false
        isNewSelecting = false
        activeHandle = nil
    }

    override func removeFromSuperview() {
        cleanupMonitors()
        super.removeFromSuperview()
    }

    func localHighlightRect() -> CGRect {
        guard let win = window else { return .zero }
        return CGRect(
            x: highlightRect.origin.x - win.frame.origin.x,
            y: highlightRect.origin.y - win.frame.origin.y,
            width: highlightRect.width,
            height: highlightRect.height
        )
    }

    func refreshCursor() {
        window?.invalidateCursorRects(for: self)
        guard isInteractionEnabled, let win = window else {
            NSCursor.arrow.set()
            return
        }
        let winPt = win.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = convert(winPt, from: nil)
        if bounds.contains(local) {
            updateCursor(at: local)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        guard isInteractionEnabled else { NSCursor.arrow.set(); return }
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        guard isInteractionEnabled else { return }
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        if !isDragging && !isResizing && !isNewSelecting {
            NSCursor.arrow.set()
        }
    }

    private func handleAt(point: CGPoint) -> RecordingResizeHandle? {
        let rect = localHighlightRect()
        let hs = handleHitSize
        if CGRect(x: rect.minX - hs, y: rect.maxY - hs, width: hs * 2, height: hs * 2).contains(point) { return .topLeft }
        if CGRect(x: rect.maxX - hs, y: rect.maxY - hs, width: hs * 2, height: hs * 2).contains(point) { return .topRight }
        if CGRect(x: rect.minX - hs, y: rect.minY - hs, width: hs * 2, height: hs * 2).contains(point) { return .bottomLeft }
        if CGRect(x: rect.maxX - hs, y: rect.minY - hs, width: hs * 2, height: hs * 2).contains(point) { return .bottomRight }
        if CGRect(x: rect.midX - hs, y: rect.maxY - hs, width: hs * 2, height: hs * 2).contains(point) { return .top }
        if CGRect(x: rect.midX - hs, y: rect.minY - hs, width: hs * 2, height: hs * 2).contains(point) { return .bottom }
        if CGRect(x: rect.minX - hs, y: rect.midY - hs, width: hs * 2, height: hs * 2).contains(point) { return .left }
        if CGRect(x: rect.maxX - hs, y: rect.midY - hs, width: hs * 2, height: hs * 2).contains(point) { return .right }
        return nil
    }

    private func cursorFor(handle: RecordingResizeHandle) -> NSCursor {
        switch handle {
        case .topLeft: return NSCursor.frameResize(position: .topLeft, directions: [.inward, .outward])
        case .topRight: return NSCursor.frameResize(position: .topRight, directions: [.inward, .outward])
        case .bottomLeft: return NSCursor.frameResize(position: .bottomLeft, directions: [.inward, .outward])
        case .bottomRight: return NSCursor.frameResize(position: .bottomRight, directions: [.inward, .outward])
        case .top: return NSCursor.frameResize(position: .top, directions: [.inward, .outward])
        case .bottom: return NSCursor.frameResize(position: .bottom, directions: [.inward, .outward])
        case .left: return NSCursor.frameResize(position: .left, directions: [.inward, .outward])
        case .right: return NSCursor.frameResize(position: .right, directions: [.inward, .outward])
        }
    }

    private func updateCursor(at localPoint: CGPoint) {
        if let handle = handleAt(point: localPoint) {
            cursorFor(handle: handle).set()
        } else if localHighlightRect().contains(localPoint) {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractionEnabled else { return }
        let local = convert(event.locationInWindow, from: nil)
        let screenPt = NSEvent.mouseLocation

        if let handle = handleAt(point: local) {
            isResizing = true
            activeHandle = handle
            resizeStartRect = highlightRect
            resizeStartScreenPoint = screenPt
            cursorFor(handle: handle).set()
            installCrossDisplayMonitors()
        } else if localHighlightRect().contains(local) {
            isDragging = true
            dragOffset = CGPoint(x: screenPt.x - highlightRect.origin.x, y: screenPt.y - highlightRect.origin.y)
            NSCursor.closedHand.set()
            installCrossDisplayMonitors()
        } else {
            isNewSelecting = true
            newSelectionStart = screenPt
            newSelectionEnd = screenPt
            NSCursor.crosshair.set()
            installCrossDisplayMonitors()
        }
    }

    private static var unifiedDesktopFrame: CGRect {
        NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
    }

    private func installCrossDisplayMonitors() {
        guard crossDisplayLocalMonitor == nil else { return }
        crossDisplayLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            let screenPt = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                switch event.type {
                case .leftMouseDragged: self.handleCrossDisplayDrag(screenPoint: screenPt)
                case .leftMouseUp: self.handleCrossDisplayMouseUp(screenPoint: screenPt)
                default: break
                }
            }
            return nil
        }

        crossDisplayGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            let type = event.type
            let screenPt = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .leftMouseDragged: self.handleCrossDisplayDrag(screenPoint: screenPt)
                case .leftMouseUp: self.handleCrossDisplayMouseUp(screenPoint: screenPt)
                default: break
                }
            }
        }
    }

    private func handleCrossDisplayDrag(screenPoint: CGPoint) {
        guard let overlayWindow else { return }
        if isResizing, let handle = activeHandle {
            let delta = CGPoint(x: screenPoint.x - resizeStartScreenPoint.x, y: screenPoint.y - resizeStartScreenPoint.y)
            let resized = clampResizedRect(calculateResizedRect(handle: handle, delta: delta))
            overlayWindow.interactionDelegate?.overlay(overlayWindow, didResizeRegionTo: resized)
        } else if isDragging {
            let proposed = CGRect(
                x: screenPoint.x - dragOffset.x,
                y: screenPoint.y - dragOffset.y,
                width: highlightRect.width,
                height: highlightRect.height
            )
            overlayWindow.interactionDelegate?.overlay(overlayWindow, didMoveRegionTo: clampMovedRect(proposed))
        } else if isNewSelecting {
            newSelectionEnd = screenPoint
            let rect = CGRect(
                x: min(newSelectionStart.x, newSelectionEnd.x),
                y: min(newSelectionStart.y, newSelectionEnd.y),
                width: abs(newSelectionEnd.x - newSelectionStart.x),
                height: abs(newSelectionEnd.y - newSelectionStart.y)
            )
            if rect.width >= 20 && rect.height >= 20 {
                overlayWindow.interactionDelegate?.overlay(overlayWindow, didResizeRegionTo: rect)
            }
        }
    }

    private func handleCrossDisplayMouseUp(screenPoint: CGPoint) {
        guard let overlayWindow else { cleanupMonitors(); return }
        let wasResizing = isResizing
        let wasDragging = isDragging
        let wasNewSelecting = isNewSelecting
        let newRect = CGRect(
            x: min(newSelectionStart.x, screenPoint.x),
            y: min(newSelectionStart.y, screenPoint.y),
            width: abs(screenPoint.x - newSelectionStart.x),
            height: abs(screenPoint.y - newSelectionStart.y)
        )
        cleanupMonitors()

        if wasResizing {
            overlayWindow.interactionDelegate?.overlayDidFinishResizing(overlayWindow)
        } else if wasDragging {
            overlayWindow.interactionDelegate?.overlayDidFinishMoving(overlayWindow)
        } else if wasNewSelecting, newRect.width >= minimumSelectionSize, newRect.height >= minimumSelectionSize {
            overlayWindow.interactionDelegate?.overlay(overlayWindow, didReselectWithRect: newRect)
        }
        refreshCursor()
    }

    private func calculateResizedRect(handle: RecordingResizeHandle, delta: CGPoint) -> CGRect {
        var r = resizeStartRect
        switch handle {
        case .topLeft:
            r.origin.x += delta.x; r.size.width -= delta.x; r.size.height += delta.y
        case .top:
            r.size.height += delta.y
        case .topRight:
            r.size.width += delta.x; r.size.height += delta.y
        case .left:
            r.origin.x += delta.x; r.size.width -= delta.x
        case .right:
            r.size.width += delta.x
        case .bottomLeft:
            r.origin.x += delta.x; r.origin.y += delta.y; r.size.width -= delta.x; r.size.height -= delta.y
        case .bottom:
            r.origin.y += delta.y; r.size.height -= delta.y
        case .bottomRight:
            r.origin.y += delta.y; r.size.width += delta.x; r.size.height -= delta.y
        }
        if r.width < minimumSelectionSize {
            if handle == .left || handle == .topLeft || handle == .bottomLeft {
                r.origin.x = resizeStartRect.maxX - minimumSelectionSize
            }
            r.size.width = minimumSelectionSize
        }
        if r.height < minimumSelectionSize {
            if handle == .bottom || handle == .bottomLeft || handle == .bottomRight {
                r.origin.y = resizeStartRect.maxY - minimumSelectionSize
            }
            r.size.height = minimumSelectionSize
        }
        return r
    }

    private func clampMovedRect(_ rect: CGRect) -> CGRect {
        let desktop = Self.unifiedDesktopFrame
        guard !desktop.isNull else { return rect }
        let x = max(desktop.minX, min(rect.origin.x, desktop.maxX - rect.width))
        let y = max(desktop.minY, min(rect.origin.y, desktop.maxY - rect.height))
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    private func clampResizedRect(_ rect: CGRect) -> CGRect {
        let desktop = Self.unifiedDesktopFrame
        guard !desktop.isNull else { return rect }
        var r = rect
        if r.minX < desktop.minX { r.size.width -= (desktop.minX - r.minX); r.origin.x = desktop.minX }
        if r.minY < desktop.minY { r.size.height -= (desktop.minY - r.minY); r.origin.y = desktop.minY }
        if r.maxX > desktop.maxX { r.size.width = desktop.maxX - r.origin.x }
        if r.maxY > desktop.maxY { r.size.height = desktop.maxY - r.origin.y }
        r.size.width = max(r.width, minimumSelectionSize)
        r.size.height = max(r.height, minimumSelectionSize)
        return r
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let localRect = localHighlightRect()

        if showDim {
            ctx.saveGState()
            let path = CGMutablePath()
            path.addRect(bounds)
            if !localRect.isEmpty && localRect.intersects(bounds) {
                path.addRect(localRect)
            }
            ctx.setFillColor(dimColor.cgColor)
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        }

        guard showBorder, !localRect.isEmpty, localRect.intersects(bounds) else { return }

        ctx.saveGState()
        // Crisp dashed/solid border
        ctx.setStrokeColor(borderColor.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(borderWidth)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.stroke(localRect.insetBy(dx: -borderWidth * 0.5, dy: -borderWidth * 0.5))
        ctx.setLineDash(phase: 0, lengths: [])

        // Draw Snapzy-style L-shaped corner handles & edge pill bars when interactive
        if isInteractionEnabled {
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(handleThickness)
            ctx.setLineCap(.round)
            ctx.setShadow(offset: .zero, blur: 3, color: NSColor.black.withAlphaComponent(0.55).cgColor)

            let cl = min(cornerHandleLength, min(localRect.width, localRect.height) * 0.35)
            // Top-Left
            ctx.move(to: CGPoint(x: localRect.minX, y: localRect.maxY - cl))
            ctx.addLine(to: CGPoint(x: localRect.minX, y: localRect.maxY))
            ctx.addLine(to: CGPoint(x: localRect.minX + cl, y: localRect.maxY))
            // Top-Right
            ctx.move(to: CGPoint(x: localRect.maxX - cl, y: localRect.maxY))
            ctx.addLine(to: CGPoint(x: localRect.maxX, y: localRect.maxY))
            ctx.addLine(to: CGPoint(x: localRect.maxX, y: localRect.maxY - cl))
            // Bottom-Left
            ctx.move(to: CGPoint(x: localRect.minX, y: localRect.minY + cl))
            ctx.addLine(to: CGPoint(x: localRect.minX, y: localRect.minY))
            ctx.addLine(to: CGPoint(x: localRect.minX + cl, y: localRect.minY))
            // Bottom-Right
            ctx.move(to: CGPoint(x: localRect.maxX - cl, y: localRect.minY))
            ctx.addLine(to: CGPoint(x: localRect.maxX, y: localRect.minY))
            ctx.addLine(to: CGPoint(x: localRect.maxX, y: localRect.minY + cl))

            // Edge mid bars
            let el = min(edgeHandleLength, min(localRect.width, localRect.height) * 0.25) * 0.5
            if localRect.width > 90 {
                ctx.move(to: CGPoint(x: localRect.midX - el, y: localRect.maxY))
                ctx.addLine(to: CGPoint(x: localRect.midX + el, y: localRect.maxY))
                ctx.move(to: CGPoint(x: localRect.midX - el, y: localRect.minY))
                ctx.addLine(to: CGPoint(x: localRect.midX + el, y: localRect.minY))
            }
            if localRect.height > 90 {
                ctx.move(to: CGPoint(x: localRect.minX, y: localRect.midY - el))
                ctx.addLine(to: CGPoint(x: localRect.minX, y: localRect.midY + el))
                ctx.move(to: CGPoint(x: localRect.maxX, y: localRect.midY - el))
                ctx.addLine(to: CGPoint(x: localRect.maxX, y: localRect.midY + el))
            }
            ctx.strokePath()

            // Dimension pill top-left of selection
            let pxW = Int((localRect.width * backingScale).rounded())
            let pxH = Int((localRect.height * backingScale).rounded())
            let label = "\(pxW) × \(pxH)"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let sz = (label as NSString).size(withAttributes: attrs)
            let pillW = sz.width + 14
            let pillH = sz.height + 6
            let pillX = max(bounds.minX + 8, min(localRect.minX, bounds.maxX - pillW - 8))
            var pillY = localRect.maxY + 8
            if pillY + pillH > bounds.maxY - 8 {
                pillY = localRect.maxY - pillH - 8
            }
            let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.76).cgColor)
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)
            ctx.addPath(pillPath)
            ctx.fillPath()
            (label as NSString).draw(at: CGPoint(x: pillRect.minX + 7, y: pillRect.minY + 3), withAttributes: attrs)
        }
        ctx.restoreGState()
    }
}

// MARK: - 2. Snapzy Camera Device Discovery, 8-Point Magnetic Snapping & Camera PiP Overlay

struct RecordingCameraDevice: Identifiable, Equatable, Sendable {
    static let systemDefaultID = "system-default"

    let id: String
    let name: String
    let isSystemDefault: Bool
    let isUnavailable: Bool
    let isContinuityCamera: Bool

    var displayName: String {
        if isSystemDefault { return "跟随系统默认摄像头" }
        if isUnavailable { return "\(name)（未连接）" }
        if isContinuityCamera { return "\(name)（连续互通相机）" }
        return name
    }

    static var systemDefault: RecordingCameraDevice {
        RecordingCameraDevice(id: systemDefaultID, name: "系统默认", isSystemDefault: true, isUnavailable: false, isContinuityCamera: false)
    }
}

enum RecordingCameraDeviceProvider {
    static func availableDevices(selectedDeviceID: String? = nil) -> [RecordingCameraDevice] {
        var devices = [RecordingCameraDevice.systemDefault]
        let discovered = discoverCaptureDevices().map {
            RecordingCameraDevice(
                id: $0.uniqueID,
                name: $0.localizedName,
                isSystemDefault: false,
                isUnavailable: false,
                isContinuityCamera: $0.deviceType == .continuityCamera
            )
        }
        var seen = Set(devices.map(\.id))
        for d in discovered where seen.insert(d.id).inserted {
            devices.append(d)
        }
        if let selectedDeviceID, !selectedDeviceID.isEmpty,
           selectedDeviceID != RecordingCameraDevice.systemDefaultID,
           !seen.contains(selectedDeviceID) {
            devices.append(RecordingCameraDevice(id: selectedDeviceID, name: "已选摄像头", isSystemDefault: false, isUnavailable: true, isContinuityCamera: false))
        }
        return devices
    }

    static func captureDevice(matching deviceID: String?) -> AVCaptureDevice? {
        let all = discoverCaptureDevices()
        if let deviceID, !deviceID.isEmpty, deviceID != RecordingCameraDevice.systemDefaultID {
            if let exact = all.first(where: { $0.uniqueID == deviceID }) {
                return exact
            }
        }
        return AVCaptureDevice.default(for: .video) ?? all.first
    }

    private static func discoverCaptureDevices() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .continuityCamera, .external, .deskViewCamera]
        let session = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
        return session.devices.sorted { lhs, rhs in
            let lc = lhs.deviceType == .continuityCamera
            let rc = rhs.deviceType == .continuityCamera
            if lc != rc { return lc }
            return lhs.localizedName.localizedCaseInsensitiveCompare(rhs.localizedName) == .orderedAscending
        }
    }
}

enum RecordingCameraOverlaySnapPoint: CaseIterable, Equatable {
    case topLeft, topCenter, topRight, rightCenter
    case bottomRight, bottomCenter, bottomLeft, leftCenter
}

enum RecordingCameraOverlayPlacement {
    static let defaultEdgeInset: CGFloat = 24
    static let snapThreshold: CGFloat = 32

    static func resolvedOrigin(
        for proposedOrigin: CGPoint,
        recordingRect: CGRect,
        overlaySize: CGSize,
        edgeInset: CGFloat = defaultEdgeInset,
        threshold: CGFloat = snapThreshold
    ) -> CGPoint {
        let bounds = originBounds(in: recordingRect, overlaySize: overlaySize, edgeInset: edgeInset)
        let clamped = CGPoint(
            x: min(max(proposedOrigin.x, bounds.minX), bounds.maxX),
            y: min(max(proposedOrigin.y, bounds.minY), bounds.maxY)
        )
        guard let snap = snapPoint(for: clamped, in: bounds, threshold: threshold) else {
            return clamped
        }
        return targetOrigin(for: snap, in: bounds)
    }

    static func resizedOrigin(
        currentFrame: CGRect,
        newSize: CGSize,
        recordingRect: CGRect,
        edgeInset: CGFloat = defaultEdgeInset
    ) -> CGPoint {
        let oldBounds = originBounds(in: recordingRect, overlaySize: currentFrame.size, edgeInset: edgeInset)
        if let snap = snapPoint(for: currentFrame.origin, in: oldBounds, threshold: snapThreshold) {
            let newBounds = originBounds(in: recordingRect, overlaySize: newSize, edgeInset: edgeInset)
            return targetOrigin(for: snap, in: newBounds)
        }
        let centered = CGPoint(x: currentFrame.midX - newSize.width * 0.5, y: currentFrame.midY - newSize.height * 0.5)
        return resolvedOrigin(for: centered, recordingRect: recordingRect, overlaySize: newSize, edgeInset: edgeInset)
    }

    private static func originBounds(in recordingRect: CGRect, overlaySize: CGSize, edgeInset: CGFloat) -> CGRect {
        let hInset = min(max(0, edgeInset), max(0, (recordingRect.width - overlaySize.width) * 0.5))
        let vInset = min(max(0, edgeInset), max(0, (recordingRect.height - overlaySize.height) * 0.5))
        let minX = recordingRect.minX + hInset
        let minY = recordingRect.minY + vInset
        let maxX = max(minX, recordingRect.maxX - hInset - overlaySize.width)
        let maxY = max(minY, recordingRect.maxY - vInset - overlaySize.height)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func snapPoint(for origin: CGPoint, in bounds: CGRect, threshold: CGFloat) -> RecordingCameraOverlaySnapPoint? {
        var best: RecordingCameraOverlaySnapPoint?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for pt in RecordingCameraOverlaySnapPoint.allCases {
            let target = targetOrigin(for: pt, in: bounds)
            let d = max(abs(origin.x - target.x), abs(origin.y - target.y))
            if d <= threshold && d < bestDist {
                bestDist = d
                best = pt
            }
        }
        return best
    }

    private static func targetOrigin(for snap: RecordingCameraOverlaySnapPoint, in bounds: CGRect) -> CGPoint {
        switch snap {
        case .topLeft: return CGPoint(x: bounds.minX, y: bounds.maxY)
        case .topCenter: return CGPoint(x: bounds.midX, y: bounds.maxY)
        case .topRight: return CGPoint(x: bounds.maxX, y: bounds.maxY)
        case .rightCenter: return CGPoint(x: bounds.maxX, y: bounds.midY)
        case .bottomRight: return CGPoint(x: bounds.maxX, y: bounds.minY)
        case .bottomCenter: return CGPoint(x: bounds.midX, y: bounds.minY)
        case .bottomLeft: return CGPoint(x: bounds.minX, y: bounds.minY)
        case .leftCenter: return CGPoint(x: bounds.minX, y: bounds.midY)
        }
    }
}

private nonisolated final class RecordingCameraCaptureRunner: @unchecked Sendable {
    let session = AVCaptureSession()
    private let deviceID: String
    private let availabilityHandler: @MainActor @Sendable (Bool) -> Void
    private let queue = DispatchQueue(label: "com.nolin.LiteView.camera.session", qos: .userInitiated)
    private var tokens: [NSObjectProtocol] = []
    private var isStopped = true

    init(device: AVCaptureDevice, availabilityHandler: @escaping @MainActor @Sendable (Bool) -> Void) throws {
        self.deviceID = device.uniqueID
        self.availabilityHandler = availabilityHandler

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else {
            throw NSError(domain: "LiteView.Camera", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法连接摄像头输入"])
        }
        session.beginConfiguration()
        session.sessionPreset = .high
        session.addInput(input)
        session.commitConfiguration()
        observeState()
    }

    deinit {
        for t in tokens { NotificationCenter.default.removeObserver(t) }
    }

    func start() {
        queue.async { [self] in
            isStopped = false
            if !session.isRunning {
                session.startRunning()
            }
            publish(session.isRunning)
        }
    }

    func stop() {
        queue.async { [self] in
            isStopped = true
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    private func observeState() {
        let nc = NotificationCenter.default
        tokens = [
            nc.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self] n in
                guard let self, let dev = n.object as? AVCaptureDevice, dev.uniqueID == self.deviceID else { return }
                self.publish(false)
            },
            nc.addObserver(forName: AVCaptureDevice.wasConnectedNotification, object: nil, queue: nil) { [weak self] n in
                guard let self, let dev = n.object as? AVCaptureDevice, dev.uniqueID == self.deviceID else { return }
                self.reconnect(to: dev)
            },
            nc.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] _ in
                self?.publish(false)
            },
            nc.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
                self?.restartIfNeeded()
            }
        ]
    }

    private func reconnect(to device: AVCaptureDevice) {
        queue.async { [self] in
            guard !isStopped else { return }
            session.beginConfiguration()
            for input in session.inputs { session.removeInput(input) }
            if let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
                session.commitConfiguration()
                if !session.isRunning { session.startRunning() }
                publish(session.isRunning)
            } else {
                session.commitConfiguration()
                publish(false)
            }
        }
    }

    private func restartIfNeeded() {
        queue.async { [self] in
            guard !isStopped else { return }
            if !session.isRunning { session.startRunning() }
            publish(session.isRunning)
        }
    }

    private func publish(_ available: Bool) {
        Task { @MainActor [availabilityHandler] in
            availabilityHandler(available)
        }
    }
}

private final class RecordingCameraPreviewNSView: NSView {
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private let placeholderView = NSVisualEffectView()
    private let placeholderLabel = NSTextField(labelWithString: "等待摄像头恢复连接…")
    private var shape: RecordingCameraShape
    private var isMirrored: Bool

    weak var ownerWindow: RecordingCameraOverlayWindow?

    init(shape: RecordingCameraShape, isMirrored: Bool) {
        self.shape = shape
        self.isMirrored = isMirrored
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.borderColor = NSColor.white.withAlphaComponent(0.32).cgColor
        layer?.borderWidth = 1.0

        placeholderView.material = .hudWindow
        placeholderView.state = .active
        placeholderView.blendingMode = .withinWindow
        placeholderView.isHidden = true
        placeholderView.autoresizingMask = [.width, .height]
        addSubview(placeholderView)

        placeholderLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        placeholderLabel.textColor = .secondaryLabelColor
        placeholderLabel.alignment = .center
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderView.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.centerXAnchor.constraint(equalTo: placeholderView.centerXAnchor),
            placeholderLabel.centerYAnchor.constraint(equalTo: placeholderView.centerYAnchor),
            placeholderLabel.leadingAnchor.constraint(greaterThanOrEqualTo: placeholderView.leadingAnchor, constant: 8),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: placeholderView.trailingAnchor, constant: -8)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func attach(session: AVCaptureSession) {
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = bounds
        if isMirrored {
            preview.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        }
        layer?.insertSublayer(preview, at: 0)
        previewLayer = preview
        updateCornerRadius()
    }

    func setCameraAvailable(_ available: Bool) {
        placeholderView.isHidden = available
    }

    func updateAppearance(shape: RecordingCameraShape, size: CGSize) {
        self.shape = shape
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = shape.cornerRadius(for: size)
        layer?.cornerCurve = .continuous
        previewLayer?.frame = CGRect(origin: .zero, size: size)
        placeholderView.frame = CGRect(origin: .zero, size: size)
        CATransaction.commit()
    }

    func setMirrored(_ mirrored: Bool) {
        isMirrored = mirrored
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer?.setAffineTransform(mirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer?.frame = bounds
        placeholderView.frame = bounds
        updateCornerRadius()
        CATransaction.commit()
    }

    private func updateCornerRadius() {
        layer?.cornerRadius = shape.cornerRadius(for: bounds.size)
        layer?.cornerCurve = .continuous
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        ownerWindow?.makeContextMenu()
    }
}

@MainActor
final class RecordingCameraOverlayWindow: NSPanel {
    private let runner: RecordingCameraCaptureRunner
    private let recordingRect: CGRect
    private let previewView: RecordingCameraPreviewNSView
    private var isDragging = false
    private var dragOffset: CGPoint = .zero

    private(set) var shape: RecordingCameraShape
    private(set) var sizePreset: RecordingCameraSize
    private(set) var isMirrored: Bool

    var onConfigurationChanged: (@MainActor (RecordingCameraShape, RecordingCameraSize, Bool) -> Void)?
    var onCloseRequested: (@MainActor () -> Void)?

    init(
        recordingRect: CGRect,
        deviceID: String?,
        shape: RecordingCameraShape,
        sizePreset: RecordingCameraSize,
        isMirrored: Bool
    ) throws {
        guard let device = RecordingCameraDeviceProvider.captureDevice(matching: deviceID) else {
            throw NSError(domain: "LiteView.Camera", code: -2, userInfo: [NSLocalizedDescriptionKey: "未检测到可用摄像头"])
        }
        self.recordingRect = recordingRect
        self.shape = shape
        self.sizePreset = sizePreset
        self.isMirrored = isMirrored

        let pv = RecordingCameraPreviewNSView(shape: shape, isMirrored: isMirrored)
        let capRunner = try RecordingCameraCaptureRunner(device: device) { [weak pv] ok in
            pv?.setCameraAvailable(ok)
        }
        self.previewView = pv
        self.runner = capRunner

        let sz = sizePreset.clampedSize(for: shape, in: recordingRect)
        let hInset = min(RecordingCameraOverlayPlacement.defaultEdgeInset, max(0, (recordingRect.width - sz.width) * 0.5))
        let vInset = min(RecordingCameraOverlayPlacement.defaultEdgeInset, max(0, (recordingRect.height - sz.height) * 0.5))
        let initialFrame = CGRect(
            x: recordingRect.maxX - hInset - sz.width,
            y: recordingRect.minY + vInset,
            width: sz.width,
            height: sz.height
        )

        super.init(
            contentRect: initialFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isMovable = false
        isMovableByWindowBackground = false
        ignoresMouseEvents = false
        sharingType = .readOnly

        pv.ownerWindow = self
        pv.attach(session: capRunner.session)
        pv.updateAppearance(shape: shape, size: sz)
        contentView = pv
    }

    var overlayWindowID: CGWindowID { CGWindowID(windowNumber) }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func startPreview() {
        orderFrontRegardless()
        runner.start()
    }

    override func close() {
        isDragging = false
        runner.stop()
        super.close()
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            let mouse = convertPoint(toScreen: event.locationInWindow)
            dragOffset = CGPoint(x: mouse.x - frame.minX, y: mouse.y - frame.minY)
            isDragging = true
            NSCursor.closedHand.set()
        case .leftMouseDragged where isDragging:
            let mouse = convertPoint(toScreen: event.locationInWindow)
            let proposed = CGPoint(x: mouse.x - dragOffset.x, y: mouse.y - dragOffset.y)
            let snapped = RecordingCameraOverlayPlacement.resolvedOrigin(
                for: proposed,
                recordingRect: recordingRect,
                overlaySize: frame.size
            )
            setFrameOrigin(snapped)
        case .leftMouseUp where isDragging:
            isDragging = false
            NSCursor.openHand.set()
        case .rightMouseDown:
            if let menu = makeContextMenu() {
                NSMenu.popUpContextMenu(menu, with: event, for: previewView)
                return
            }
            super.sendEvent(event)
        default:
            super.sendEvent(event)
        }
    }

    func updateShape(_ newShape: RecordingCameraShape) {
        guard newShape != shape else { return }
        shape = newShape
        CapturePreferences.shared.recordingCameraShape = newShape
        applyLayout(animate: true)
    }

    func updateSize(_ newSize: RecordingCameraSize) {
        guard newSize != sizePreset else { return }
        sizePreset = newSize
        CapturePreferences.shared.recordingCameraSize = newSize
        applyLayout(animate: true)
    }

    func setMirrored(_ mirrored: Bool) {
        guard mirrored != isMirrored else { return }
        isMirrored = mirrored
        CapturePreferences.shared.recordingCameraMirrored = mirrored
        previewView.setMirrored(mirrored)
        onConfigurationChanged?(shape, sizePreset, isMirrored)
    }

    private func applyLayout(animate: Bool) {
        let newSize = sizePreset.clampedSize(for: shape, in: recordingRect)
        let newOrigin = RecordingCameraOverlayPlacement.resizedOrigin(
            currentFrame: frame,
            newSize: newSize,
            recordingRect: recordingRect
        )
        let newFrame = CGRect(origin: newOrigin, size: newSize)
        previewView.updateAppearance(shape: shape, size: newSize)
        if animate {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.20
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animator().setFrame(newFrame, display: true)
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in self?.invalidateShadow() }
            })
        } else {
            setFrame(newFrame, display: true)
            invalidateShadow()
        }
        onConfigurationChanged?(shape, sizePreset, isMirrored)
    }

    func makeContextMenu() -> NSMenu? {
        let menu = NSMenu()

        let shapeSub = NSMenu()
        for s in RecordingCameraShape.allCases {
            let item = NSMenuItem(title: s.displayName, action: #selector(menuSelectShape(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = s.rawValue
            item.state = (s == shape) ? .on : .off
            shapeSub.addItem(item)
        }
        let shapeRoot = NSMenuItem(title: "画面形状", action: nil, keyEquivalent: "")
        shapeRoot.submenu = shapeSub
        menu.addItem(shapeRoot)

        let sizeSub = NSMenu()
        for sz in RecordingCameraSize.allCases {
            let item = NSMenuItem(title: sz.displayName, action: #selector(menuSelectSize(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = sz.rawValue
            item.state = (sz == sizePreset) ? .on : .off
            sizeSub.addItem(item)
        }
        let sizeRoot = NSMenuItem(title: "窗口大小", action: nil, keyEquivalent: "")
        sizeRoot.submenu = sizeSub
        menu.addItem(sizeRoot)

        menu.addItem(.separator())
        let mirrorItem = NSMenuItem(title: "镜像翻转画面", action: #selector(menuToggleMirror), keyEquivalent: "")
        mirrorItem.target = self
        mirrorItem.state = isMirrored ? .on : .off
        menu.addItem(mirrorItem)

        menu.addItem(.separator())
        let closeItem = NSMenuItem(title: "关闭摄像头浮窗", action: #selector(menuCloseCamera), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)
        return menu
    }

    @objc private func menuSelectShape(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let s = RecordingCameraShape(rawValue: raw) {
            updateShape(s)
        }
    }

    @objc private func menuSelectSize(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let sz = RecordingCameraSize(rawValue: raw) {
            updateSize(sz)
        }
    }

    @objc private func menuToggleMirror() {
        setMirrored(!isMirrored)
    }

    @objc private func menuCloseCamera() {
        onCloseRequested?()
    }
}

// MARK: - 3. Snapzy Mouse Click Highlight Overlay (Ripples + Persistent Drag Hold Circle)

@MainActor
final class MouseClickHighlightService {
    private var monitors: [Any] = []
    private var recordingRect: CGRect = .zero
    private var isRunning = false
    private var isMouseDown = false
    private var lastDragTime: CFTimeInterval = 0

    var onMouseDown: ((NSPoint, Bool) -> Void)?
    var onMouseUp: (() -> Void)?
    var onMouseDragged: ((NSPoint) -> Void)?

    func start(recordingRect: CGRect) {
        guard !isRunning else { return }
        isRunning = true
        self.recordingRect = recordingRect

        let gDown = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            let isRight = e.type == .rightMouseDown
            Task { @MainActor [weak self] in self?.handleDown(isRight: isRight) }
        }
        let lDown = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            let isRight = e.type == .rightMouseDown
            MainActor.assumeIsolated { self?.handleDown(isRight: isRight) }
            return e
        }
        let gUp = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleUp() }
        }
        let lUp = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { [weak self] e in
            MainActor.assumeIsolated { self?.handleUp() }
            return e
        }
        let gDrag = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleDrag() }
        }
        let lDrag = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .rightMouseDragged]) { [weak self] e in
            MainActor.assumeIsolated { self?.handleDrag() }
            return e
        }
        monitors = [gDown, lDown, gUp, lUp, gDrag, lDrag].compactMap { $0 }
    }

    func stop() {
        isRunning = false
        isMouseDown = false
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        onMouseDown = nil
        onMouseUp = nil
        onMouseDragged = nil
    }

    private func handleDown(isRight: Bool) {
        let loc = NSEvent.mouseLocation
        guard recordingRect.contains(loc) else { return }
        isMouseDown = true
        onMouseDown?(loc, isRight)
    }

    private func handleUp() {
        guard isMouseDown else { return }
        isMouseDown = false
        onMouseUp?()
    }

    private func handleDrag() {
        guard isMouseDown else { return }
        let now = CACurrentMediaTime()
        guard now - lastDragTime >= 0.008 else { return }
        lastDragTime = now
        onMouseDragged?(NSEvent.mouseLocation)
    }
}

@MainActor
final class MouseClickHighlightWindow: NSPanel {
    private let canvasView: MouseClickHighlightCanvasNSView

    init(recordingRect: CGRect) {
        self.canvasView = MouseClickHighlightCanvasNSView(frame: NSRect(origin: .zero, size: recordingRect.size))
        super.init(
            contentRect: recordingRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        // 高于所有常规窗口与浮窗，低于控制栏(1002)，确保屏幕与录屏画面均清晰可见
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        ignoresMouseEvents = true
        sharingType = .readOnly

        canvasView.autoresizingMask = [.width, .height]
        contentView = canvasView
    }

    var overlayWindowID: CGWindowID { CGWindowID(windowNumber) }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func showClickEffect(at screenPoint: NSPoint, isRightClick: Bool) {
        let localPt = NSPoint(x: screenPoint.x - frame.origin.x, y: screenPoint.y - frame.origin.y)
        canvasView.triggerClick(at: localPt, isRightClick: isRightClick)
        orderFrontRegardless()
    }

    func moveClickEffect(to screenPoint: NSPoint) {
        let localPt = NSPoint(x: screenPoint.x - frame.origin.x, y: screenPoint.y - frame.origin.y)
        canvasView.updateHoldPosition(localPt)
    }

    func dismissClickEffect() {
        canvasView.releaseHold()
    }

    override func close() {
        canvasView.stopTimer()
        super.close()
    }
}

/// 60fps CoreGraphics 鼠标点击波纹与按住光环画布（彻底规避 CALayer beginTime 与透明窗口合成失效问题）
@MainActor
private final class MouseClickHighlightCanvasNSView: NSView {
    private struct Ripple {
        let center: CGPoint
        let startTime: CFTimeInterval
        let duration: CFTimeInterval
        let maxDiameter: CGFloat
        let opacity: CGFloat
        let color: NSColor
    }

    private struct HoldRing {
        var center: CGPoint
        let diameter: CGFloat
        let opacity: CGFloat
        let color: NSColor
        let startTime: CFTimeInterval
        var releaseTime: CFTimeInterval?
    }

    private var ripples: [Ripple] = []
    private var holdRing: HoldRing?
    private var renderTimer: Timer?

    override var isFlipped: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        renderTimer?.invalidate()
    }

    func stopTimer() {
        renderTimer?.invalidate()
        renderTimer = nil
    }

    func triggerClick(at point: NSPoint, isRightClick: Bool) {
        let cfg = CapturePreferences.shared.mouseHighlight
        let color = isRightClick ? NSColor.systemOrange : cfg.nsColor
        let now = CACurrentMediaTime()
        let count = max(1, min(4, cfg.rippleCount))
        let dur = max(0.25, cfg.animationDuration)
        let delayStep = min(0.11, (dur / Double(count)) * 0.45)
        let maxDiameter = CGFloat(max(28, cfg.size))
        let alpha = CGFloat(max(0.25, min(1.0, cfg.opacity)))

        for i in 0..<count {
            ripples.append(Ripple(
                center: point,
                startTime: now + CFTimeInterval(i) * delayStep,
                duration: dur,
                maxDiameter: maxDiameter,
                opacity: alpha,
                color: color
            ))
        }
        holdRing = HoldRing(
            center: point,
            diameter: max(24, maxDiameter * 0.54),
            opacity: alpha,
            color: color,
            startTime: now,
            releaseTime: nil
        )
        ensureTimerRunning()
        needsDisplay = true
    }

    func updateHoldPosition(_ point: NSPoint) {
        guard holdRing != nil else { return }
        holdRing?.center = point
        needsDisplay = true
    }

    func releaseHold() {
        guard holdRing != nil, holdRing?.releaseTime == nil else { return }
        holdRing?.releaseTime = CACurrentMediaTime()
        ensureTimerRunning()
        needsDisplay = true
    }

    private func ensureTimerRunning() {
        guard renderTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        renderTimer = t
    }

    private func tick() {
        let now = CACurrentMediaTime()
        ripples.removeAll { now >= $0.startTime + $0.duration }
        if let hold = holdRing, let rel = hold.releaseTime, now >= rel + 0.24 {
            holdRing = nil
        }
        needsDisplay = true
        if ripples.isEmpty && holdRing == nil {
            stopTimer()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let now = CACurrentMediaTime()

        for r in ripples {
            let elapsed = now - r.startTime
            guard elapsed >= 0, elapsed <= r.duration else { continue }
            let t = CGFloat(elapsed / r.duration)
            let eased = 1.0 - pow(1.0 - t, 2.2)
            let diameter = r.maxDiameter * (0.20 + 0.80 * eased)
            let fade: CGFloat = t < 0.2 ? (t / 0.2) : max(0, 1.0 - (t - 0.2) / 0.8)
            let alpha = r.opacity * fade
            guard alpha > 0.01 else { continue }

            let rect = CGRect(x: r.center.x - diameter * 0.5, y: r.center.y - diameter * 0.5, width: diameter, height: diameter)
            ctx.saveGState()
            ctx.setStrokeColor(r.color.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(3.0)
            ctx.strokeEllipse(in: rect)
            ctx.restoreGState()
        }

        if let hold = holdRing {
            let inT = min(1.0, CGFloat((now - hold.startTime) / 0.12))
            let outT: CGFloat
            if let rel = hold.releaseTime {
                outT = max(0.0, 1.0 - CGFloat((now - rel) / 0.24))
            } else {
                outT = 1.0
            }
            let scale = 0.65 + 0.35 * inT
            let alpha = hold.opacity * inT * outT
            if alpha > 0.01 {
                let d = hold.diameter * scale
                let rect = CGRect(x: hold.center.x - d * 0.5, y: hold.center.y - d * 0.5, width: d, height: d)
                ctx.saveGState()
                ctx.setFillColor(hold.color.withAlphaComponent(alpha * 0.24).cgColor)
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(hold.color.withAlphaComponent(alpha).cgColor)
                ctx.setLineWidth(2.6)
                ctx.strokeEllipse(in: rect)
                ctx.restoreGState()
            }
        }
    }
}

// MARK: - 4. Snapzy Keystroke Monitor & Animated Keystroke Badge Window

@MainActor
final class KeystrokeMonitorService {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var fallbackGlobalKeyMonitor: Any?
    private var fallbackLocalKeyMonitor: Any?
    private var flagsMonitors: [Any] = []
    private var observedFlags: NSEvent.ModifierFlags = []
    private var isRunning = false

    var onKeystroke: ((String) -> Void)?
    var onPermissionMissing: (() -> Void)?

    func start() {
        guard !isRunning else { return }
        isRunning = true

        let gFlags = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            let f = e.modifierFlags
            Task { @MainActor [weak self] in self?.observedFlags = f.intersection(.deviceIndependentFlagsMask) }
        }
        let lFlags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            MainActor.assumeIsolated { self?.observedFlags = e.modifierFlags.intersection(.deviceIndependentFlagsMask) }
            return e
        }
        flagsMonitors = [gFlags, lFlags].compactMap { $0 }

        // 使用 .listenOnly（支持「输入监控」或「辅助功能」任一权限即可全局监听键盘）
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: Self.tapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let src = CFMachPortCreateRunLoopSource(nil, tap, 0) {
            eventTap = tap
            runLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            return
        }

        // 无输入监控/辅助功能权限时：主动触发系统权限申请并启用 NSEvent 兜底（本应用内立即可用，授权后全局可用）
        if !AXIsProcessTrusted() && !CGPreflightListenEventAccess() {
            CGRequestListenEventAccess()
            onPermissionMissing?()
        }

        fallbackGlobalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            Task { @MainActor [weak self] in self?.handleKeyDown(e) }
        }
        fallbackLocalKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.handleKeyDown(e) }
            return e
        }
    }

    func stop() {
        if let src = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            CFRunLoopSourceInvalidate(src)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        if let m = fallbackGlobalKeyMonitor { NSEvent.removeMonitor(m); fallbackGlobalKeyMonitor = nil }
        if let m = fallbackLocalKeyMonitor { NSEvent.removeMonitor(m); fallbackLocalKeyMonitor = nil }
        for m in flagsMonitors { NSEvent.removeMonitor(m) }
        flagsMonitors.removeAll()
        observedFlags = []
        isRunning = false
        onKeystroke = nil
        onPermissionMissing = nil
    }

    private static let tapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let service = Unmanaged<KeystrokeMonitorService>.fromOpaque(userInfo).takeUnretainedValue()
        return MainActor.assumeIsolated {
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                service.observedFlags = []
                if let tap = service.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            } else if type == .flagsChanged {
                service.observedFlags = []
            } else if type == .keyDown, let nsEvent = NSEvent(cgEvent: event) {
                service.handleKeyDown(nsEvent)
            }
            return Unmanaged.passUnretained(event)
        }
    }

    private func handleKeyDown(_ event: NSEvent) {
        guard !event.isARepeat else { return }
        let flags = event.modifierFlags.union(observedFlags).intersection(.deviceIndependentFlagsMask)
        let special = Self.specialKeyName(for: event.keyCode)

        var parts: [String] = []
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option) { parts.append("⌥") }
        if flags.contains(.shift) { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }

        let keyLabel: String? = {
            if let special { return special }
            let mapped = ShortcutConfig.keyCodeDisplayString(UInt32(event.keyCode))
            if mapped != "?" { return mapped }
            if let chars = event.charactersIgnoringModifiers?.trimmingCharacters(in: .controlCharacters), !chars.isEmpty {
                return chars.uppercased()
            }
            return nil
        }()
        if let keyLabel { parts.append(keyLabel) }
        guard !parts.isEmpty else { return }
        onKeystroke?(parts.joined(separator: " "))
    }

    private static func specialKeyName(for keyCode: UInt16) -> String? {
        switch keyCode {
        case 36: return "⏎"
        case 48: return "⇥"
        case 49: return "␣"
        case 51: return "⌫"
        case 53: return "⎋"
        case 76: return "⌤"
        case 117: return "⌦"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        case 115: return "Home"
        case 119: return "End"
        case 116: return "PgUp"
        case 121: return "PgDn"
        default: return nil
        }
    }
}

@MainActor
final class KeystrokeOverlayWindow: NSPanel {
    private let canvasView: KeystrokeCanvasNSView

    init(recordingRect: CGRect) {
        self.canvasView = KeystrokeCanvasNSView(frame: NSRect(origin: .zero, size: recordingRect.size))
        super.init(
            contentRect: recordingRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        ignoresMouseEvents = true
        sharingType = .readOnly

        canvasView.autoresizingMask = [.width, .height]
        contentView = canvasView
    }

    var overlayWindowID: CGWindowID { CGWindowID(windowNumber) }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func showKeystroke(_ text: String) {
        canvasView.showKeystroke(text)
        orderFrontRegardless()
    }

    override func close() {
        canvasView.stopTimer()
        super.close()
    }
}

/// 60fps CoreGraphics 键盘按键 HUD 渲染画布（零 CATextLayer / AutoLayout 透明窗口失效风险）
@MainActor
private final class KeystrokeCanvasNSView: NSView {
    private var currentText: String = ""
    private var showStartTime: CFTimeInterval = 0
    private var holdUntilTime: CFTimeInterval = 0
    private var currentAlpha: CGFloat = 0
    private var animTimer: Timer?

    override var isFlipped: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        animTimer?.invalidate()
    }

    func stopTimer() {
        animTimer?.invalidate()
        animTimer = nil
    }

    func showKeystroke(_ text: String) {
        let now = CACurrentMediaTime()
        currentText = text
        if currentAlpha < 0.05 {
            showStartTime = now
        }
        holdUntilTime = now + max(0.6, CapturePreferences.shared.keystrokeDisplayDuration)
        currentAlpha = max(currentAlpha, 0.25)
        ensureTimer()
        needsDisplay = true
    }

    private func ensureTimer() {
        guard animTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        animTimer = t
    }

    private func tick() {
        let now = CACurrentMediaTime()
        if now <= holdUntilTime {
            let fadeIn = min(1.0, CGFloat((now - showStartTime) / 0.12))
            currentAlpha = max(currentAlpha, fadeIn)
        } else {
            let fadeOutElapsed = now - holdUntilTime
            let fadeOutDur = 0.30
            if fadeOutElapsed >= fadeOutDur {
                currentAlpha = 0
                currentText = ""
                stopTimer()
            } else {
                currentAlpha = CGFloat(max(0.0, 1.0 - fadeOutElapsed / fadeOutDur))
            }
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        guard !currentText.isEmpty, currentAlpha > 0.01 else { return }

        let prefs = CapturePreferences.shared
        let fontSize = CGFloat(max(12, min(36, prefs.keystrokeFontSize)))
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white.withAlphaComponent(currentAlpha)
        ]
        let nsText = currentText as NSString
        let textSize = nsText.size(withAttributes: attrs)
        let padX: CGFloat = 16
        let padY: CGFloat = 8
        let pillW = textSize.width + padX * 2
        let pillH = textSize.height + padY * 2
        let offset: CGFloat = 28

        let pillX: CGFloat
        let pillY: CGFloat
        switch prefs.keystrokePosition {
        case .bottomCenter:
            pillX = (bounds.width - pillW) * 0.5
            pillY = offset
        case .bottomLeft:
            pillX = offset
            pillY = offset
        case .bottomRight:
            pillX = max(offset, bounds.width - pillW - offset)
            pillY = offset
        case .topCenter:
            pillX = (bounds.width - pillW) * 0.5
            pillY = max(offset, bounds.height - pillH - offset)
        case .topLeft:
            pillX = offset
            pillY = max(offset, bounds.height - pillH - offset)
        case .topRight:
            pillX = max(offset, bounds.width - pillW - offset)
            pillY = max(offset, bounds.height - pillH - offset)
        }

        let pillRect = CGRect(x: pillX.rounded(), y: pillY.rounded(), width: pillW.rounded(), height: pillH.rounded())
        let path = CGPath(roundedRect: pillRect, cornerWidth: 11, cornerHeight: 11, transform: nil)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 10, color: NSColor.black.withAlphaComponent(0.35 * currentAlpha).cgColor)
        ctx.setFillColor(NSColor(white: 0.08, alpha: 0.84 * currentAlpha).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.24 * currentAlpha).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()

        let textPt = CGPoint(
            x: pillRect.minX + padX,
            y: pillRect.minY + (pillRect.height - textSize.height) * 0.5
        )
        nsText.draw(at: textPt, withAttributes: attrs)
    }
}
