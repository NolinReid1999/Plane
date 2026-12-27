//
//  ScreenToolsOverlay.swift
//  LiteView
//
//  High-DPI 2x Retina Screen Color Picker & Edge-Detecting Screen Ruler tools
//  adapted from Snapzy's ColorPicker and ScreenRuler interaction workflows,
//  powered by macOS 26/27 SCScreenshotManager full-resolution snapshots.
//

import AppKit
import CoreGraphics

@MainActor
final class ScreenToolsCoordinator {
    static let shared = ScreenToolsCoordinator()

    enum ToolMode {
        case colorPicker
        case screenRuler
    }

    private var panels: [ScreenToolOverlayPanel] = []
    private var isActive = false

    private init() {}

    func start(
        mode: ToolMode,
        onCopyString: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        cancel()
        isActive = true

        Task { @MainActor [weak self] in
            guard let self, self.isActive else { return }
            do {
                let prefs = CapturePreferences.shared
                let snapshots = try await NativeCaptureEngine.shared.captureAllDisplaySnapshots(
                    showsCursor: false,
                    includeOwnApp: prefs.includeOwnAppInCapture
                )
                guard self.isActive else { return }
                let mouseLoc = NSEvent.mouseLocation
                var focusedPanel: ScreenToolOverlayPanel?
                for screen in NSScreen.screens {
                    guard let did = screen.cgDisplayID, let snap = snapshots[did] else { continue }
                    let panel = ScreenToolOverlayPanel(
                        screen: screen,
                        snapshot: snap,
                        mode: mode,
                        onCopy: { [weak self] text in
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            self?.cancel()
                            onCopyString(text)
                        },
                        onCancel: { [weak self] in
                            self?.cancel()
                        }
                    )
                    self.panels.append(panel)
                    panel.orderFrontRegardless()
                    if screen.frame.contains(mouseLoc) {
                        focusedPanel = panel
                    }
                }
                NSApp.activate(ignoringOtherApps: true)
                (focusedPanel ?? self.panels.first)?.makeKeyAndOrderFront(nil)
            } catch {
                self.cancel()
                onError(error)
            }
        }
    }

    func cancel() {
        isActive = false
        for p in panels {
            if let v = p.contentView as? ScreenToolOverlayView {
                v.releaseResources()
            }
            p.contentView?.layer?.contents = nil
            p.contentView = nil
            p.setFrame(NSRect(x: 0, y: 0, width: 1, height: 1), display: false)
            p.orderOut(nil)
            p.close()
        }
        panels.removeAll()
        CATransaction.flush()
        LiteViewMemoryReclaimer.scheduleDeepReclaim()
    }
}

private final class ScreenToolOverlayPanel: NSPanel {
    init(
        screen: NSScreen,
        snapshot: FrozenDisplaySnapshot,
        mode: ScreenToolsCoordinator.ToolMode,
        onCopy: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        sharingType = .none
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = ScreenToolOverlayView(
            frame: NSRect(origin: .zero, size: screen.frame.size),
            snapshot: snapshot,
            mode: mode,
            onCopy: onCopy,
            onCancel: onCancel
        )
        contentView = view
        setFrame(screen.frame, display: true)
    }

    override var canBecomeKey: Bool { true }
}

private final class ScreenToolOverlayView: NSView {
    private let snapshot: FrozenDisplaySnapshot
    private let mode: ScreenToolsCoordinator.ToolMode
    private let scale: CGFloat
    private let onCopy: (String) -> Void
    private let onCancel: () -> Void

    private var bytes: [UInt8] = []
    private var pxWidth = 0
    private var pxHeight = 0

    func releaseResources() {
        if let ref = trackingRef {
            removeTrackingArea(ref)
            trackingRef = nil
        }
        bytes.removeAll(keepingCapacity: false)
        layer?.contents = nil
    }
    private var mousePt: CGPoint = .zero
    private var zoom: CGFloat = 8.0
    private var copyFormat: ColorPickerFormat
    private var unitInPoints: Bool
    private let edgeTolerance: Int
    private let reverseZoom: Bool
    private let loupePreviewSize: CGFloat
    private var trackingRef: NSTrackingArea?

    init(
        frame: NSRect,
        snapshot: FrozenDisplaySnapshot,
        mode: ScreenToolsCoordinator.ToolMode,
        onCopy: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        let prefs = CapturePreferences.shared
        self.snapshot = snapshot
        self.mode = mode
        self.scale = snapshot.actualScaleFactor
        self.copyFormat = prefs.colorPickerFormat
        self.unitInPoints = (prefs.screenRulerUnit == .points)
        self.edgeTolerance = prefs.screenRulerEdgeTolerance
        self.reverseZoom = prefs.reverseMagnifierZoomDirection
        self.loupePreviewSize = prefs.magnifierSize.previewSize
        self.onCopy = onCopy
        self.onCancel = onCancel
        super.init(frame: frame)
        wantsLayer = true
        let mouseScreen = NSEvent.mouseLocation
        let localMouse = CGPoint(
            x: max(0, min(frame.width, mouseScreen.x - snapshot.screenFrameAppKit.minX)),
            y: max(0, min(frame.height, mouseScreen.y - snapshot.screenFrameAppKit.minY))
        )
        self.mousePt = localMouse
        rasterizePixels()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingRef { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingRef = area
    }

    override func resetCursorRects() {
        discardCursorRects()
        addCursorRect(bounds, cursor: .crosshair)
    }

    private func rasterizePixels() {
        let cg = snapshot.image
        pxWidth = cg.width
        pxHeight = cg.height
        guard pxWidth > 0, pxHeight > 0 else { return }
        bytes = [UInt8](repeating: 0, count: pxWidth * pxHeight * 4)
        // 统一转换至 sRGB 色彩空间，保证 HEX / RGB / HSL 取色读数与色块展示完全一致
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        bytes.withUnsafeMutableBytes { buf in
            guard let ptr = buf.baseAddress,
                  let ctx = CGContext(data: ptr, width: pxWidth, height: pxHeight, bitsPerComponent: 8, bytesPerRow: pxWidth * 4, space: cs, bitmapInfo: info) else {
                return
            }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: pxWidth, height: pxHeight))
        }
    }

    private func pixelCoords(forLocalPoint pt: CGPoint) -> (x: Int, topY: Int) {
        let px = max(0, min(pxWidth - 1, Int((pt.x * scale).rounded(.down))))
        let py = max(0, min(pxHeight - 1, Int(((bounds.height - pt.y) * scale).rounded(.down))))
        return (px, py)
    }

    private func colorAt(x: Int, topY: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        guard !bytes.isEmpty, pxWidth > 0, pxHeight > 0 else { return (0, 0, 0) }
        let cx = max(0, min(pxWidth - 1, x))
        let cy = max(0, min(pxHeight - 1, topY))
        let off = (cy * pxWidth + cx) * 4
        return (bytes[off], bytes[off + 1], bytes[off + 2])
    }

    private func edgeDistanceSpan(x: Int, topY: Int) -> (left: Int, right: Int, up: Int, down: Int) {
        let origin = colorAt(x: x, topY: topY)
        let tolerance = edgeTolerance

        func isSimilar(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool {
            abs(Int(r) - Int(origin.r)) <= tolerance
                && abs(Int(g) - Int(origin.g)) <= tolerance
                && abs(Int(b) - Int(origin.b)) <= tolerance
        }

        var left = x
        while left > 0 {
            let c = colorAt(x: left - 1, topY: topY)
            if !isSimilar(c.r, c.g, c.b) { break }
            left -= 1
        }
        var right = x
        while right < pxWidth - 1 {
            let c = colorAt(x: right + 1, topY: topY)
            if !isSimilar(c.r, c.g, c.b) { break }
            right += 1
        }
        var up = topY
        while up > 0 {
            let c = colorAt(x: x, topY: up - 1)
            if !isSimilar(c.r, c.g, c.b) { break }
            up -= 1
        }
        var down = topY
        while down < pxHeight - 1 {
            let c = colorAt(x: x, topY: down + 1)
            if !isSimilar(c.r, c.g, c.b) { break }
            down += 1
        }
        return (left, right, up, down)
    }

    override func mouseMoved(with event: NSEvent) {
        mousePt = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        mousePt = convert(event.locationInWindow, from: nil)
        commitCurrentSample()
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel()
    }

    override func scrollWheel(with event: NSEvent) {
        if mode == .colorPicker {
            let d = reverseZoom ? -event.scrollingDeltaY : event.scrollingDeltaY
            if abs(d) > 0.1 {
                zoom = max(4.0, min(16.0, zoom + (d > 0 ? 1.0 : -1.0)))
                needsDisplay = true
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onCancel()
        case 36, 76: commitCurrentSample()
        case 48: // Tab toggles format/units
            if mode == .colorPicker {
                let all = ColorPickerFormat.allCases
                if let idx = all.firstIndex(of: copyFormat) {
                    copyFormat = all[(idx + 1) % all.count]
                    CapturePreferences.shared.colorPickerFormat = copyFormat
                }
            } else {
                unitInPoints.toggle()
                CapturePreferences.shared.screenRulerUnit = unitInPoints ? .points : .pixels
            }
            needsDisplay = true
        default: super.keyDown(with: event)
        }
    }

    private func commitCurrentSample() {
        let (px, py) = pixelCoords(forLocalPoint: mousePt)
        if mode == .colorPicker {
            let c = colorAt(x: px, topY: py)
            onCopy(copyFormat.formattedString(r: c.r, g: c.g, b: c.b))
        } else {
            let span = edgeDistanceSpan(x: px, topY: py)
            let wPx = span.right - span.left + 1
            let hPx = span.down - span.up + 1
            let wPt = Int((CGFloat(wPx) / scale).rounded())
            let hPt = Int((CGFloat(hPx) / scale).rounded())
            let str = unitInPoints ? "\(wPt) × \(hPt) pt (\(wPx) × \(hPx) px)" : "\(wPx) × \(hPx) px"
            onCopy(str)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.draw(snapshot.image, in: bounds)
        ctx.restoreGState()

        let (px, py) = pixelCoords(forLocalPoint: mousePt)

        if mode == .colorPicker {
            drawColorPickerLoupe(px: px, py: py, in: ctx)
        } else {
            drawScreenRulerOverlay(px: px, py: py, in: ctx)
        }
    }

    private func drawColorPickerLoupe(px: Int, py: Int, in ctx: CGContext) {
        let size: CGFloat = max(136, loupePreviewSize)
        let infoH: CGFloat = 46
        var lx = mousePt.x + 24
        var ly = mousePt.y - size - infoH - 20
        if lx + size > bounds.width - 12 { lx = mousePt.x - size - 24 }
        if ly < 12 { ly = mousePt.y + 24 }

        let card = CGRect(x: lx, y: ly, width: size, height: size + infoH)
        let previewRect = CGRect(x: lx, y: ly + infoH, width: size, height: size)

        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: card, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.clip()

        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(previewRect)

        let radiusInt = max(4, Int(((size * 0.5) / zoom).rounded()))
        let gridSpan = CGFloat(radiusInt * 2 + 1)
        let wantedCrop = CGRect(
            x: CGFloat(px - radiusInt),
            y: CGFloat(py - radiusInt),
            width: gridSpan,
            height: gridSpan
        )
        let imageBounds = CGRect(x: 0, y: 0, width: snapshot.image.width, height: snapshot.image.height)
        let validCrop = wantedCrop.intersection(imageBounds)
        if !validCrop.isEmpty, let zoomed = snapshot.image.cropping(to: validCrop) {
            let scaleX = previewRect.width / gridSpan
            let scaleY = previewRect.height / gridSpan
            let destX = previewRect.minX + (validCrop.minX - wantedCrop.minX) * scaleX
            let destW = validCrop.width * scaleX
            let offsetFromTop = (validCrop.minY - wantedCrop.minY) * scaleY
            let destH = validCrop.height * scaleY
            let destY = previewRect.maxY - offsetFromTop - destH
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.draw(zoomed, in: CGRect(x: destX, y: destY, width: destW, height: destH))
            ctx.restoreGState()
        }

        let cell = size / gridSpan
        let reticle = CGRect(
            x: previewRect.midX - cell * 0.5,
            y: previewRect.midY - cell * 0.5,
            width: cell,
            height: cell
        )
        ctx.setStrokeColor(NSColor.systemYellow.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(reticle)

        let c = colorAt(x: px, topY: py)
        let formatted = copyFormat.formattedString(r: c.r, g: c.g, b: c.b)

        ctx.setFillColor(NSColor.black.withAlphaComponent(0.86).cgColor)
        ctx.fill(CGRect(x: lx, y: ly, width: size, height: infoH))

        let swatch = CGRect(x: lx + 10, y: ly + 15, width: 16, height: 16)
        ctx.setFillColor(NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1).cgColor)
        ctx.addPath(CGPath(roundedRect: swatch, cornerWidth: 4, cornerHeight: 4, transform: nil))
        ctx.fillPath()

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let line1 = NSAttributedString(
            string: formatted,
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold), .foregroundColor: NSColor.white]
        )
        let line2 = NSAttributedString(
            string: "\(copyFormat.title) · Tab切换 · 点击复制",
            attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(0.65)]
        )
        line1.draw(at: NSPoint(x: lx + 32, y: ly + 22))
        line2.draw(at: NSPoint(x: lx + 32, y: ly + 8))
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(1.2)
        ctx.addPath(CGPath(roundedRect: card, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawScreenRulerOverlay(px: Int, py: Int, in ctx: CGContext) {
        let span = edgeDistanceSpan(x: px, topY: py)
        let minX = CGFloat(span.left) / scale
        let maxX = CGFloat(span.right + 1) / scale
        let topPtY = bounds.height - CGFloat(span.up) / scale
        let botPtY = bounds.height - CGFloat(span.down + 1) / scale

        ctx.saveGState()
        ctx.setStrokeColor(NSColor.systemCyan.cgColor)
        ctx.setLineWidth(1.5)
        // Horizontal span line
        ctx.move(to: CGPoint(x: minX, y: mousePt.y))
        ctx.addLine(to: CGPoint(x: maxX, y: mousePt.y))
        // End ticks
        ctx.move(to: CGPoint(x: minX, y: mousePt.y - 6))
        ctx.addLine(to: CGPoint(x: minX, y: mousePt.y + 6))
        ctx.move(to: CGPoint(x: maxX, y: mousePt.y - 6))
        ctx.addLine(to: CGPoint(x: maxX, y: mousePt.y + 6))
        // Vertical span line
        ctx.move(to: CGPoint(x: mousePt.x, y: botPtY))
        ctx.addLine(to: CGPoint(x: mousePt.x, y: topPtY))
        ctx.move(to: CGPoint(x: mousePt.x - 6, y: topPtY))
        ctx.addLine(to: CGPoint(x: mousePt.x + 6, y: topPtY))
        ctx.move(to: CGPoint(x: mousePt.x - 6, y: botPtY))
        ctx.addLine(to: CGPoint(x: mousePt.x + 6, y: botPtY))
        ctx.strokePath()
        ctx.restoreGState()

        let wPx = span.right - span.left + 1
        let hPx = span.down - span.up + 1
        let wVal = unitInPoints ? "\(Int((CGFloat(wPx) / scale).rounded()))pt" : "\(wPx)px"
        let hVal = unitInPoints ? "\(Int((CGFloat(hPx) / scale).rounded()))pt" : "\(hPx)px"
        let text = "W \(wVal) × H \(hVal)  (Tab 切换 pt/px · 点击复制)"
        let attr = NSAttributedString(
            string: text,
            attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold), .foregroundColor: NSColor.white]
        )
        let sz = attr.size()
        let pw = sz.width + 20
        let ph: CGFloat = 26
        let bx = max(12, min(bounds.width - pw - 12, mousePt.x + 16))
        let by = max(12, min(bounds.height - ph - 12, mousePt.y + 18))
        let pill = CGRect(x: bx, y: by, width: pw, height: ph)

        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.82).cgColor)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        attr.draw(at: NSPoint(x: bx + 10, y: by + (ph - sz.height) * 0.5))
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }
}
