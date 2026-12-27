//
//  RecordingLiveAnnotationOverlay.swift
//  LiteView
//
//  Live screen-recording annotation overlay & floating toolbar powered by
//  LiteView's native AnnotationItem + AnnotationRenderer engine.
//  - Renders live vectors, arrows, curves, shapes, spotlight, step numbers,
//    freehand ink, and text directly into the recorded stream (sharingType = .readOnly)
//  - Floating toolbar uses sharingType = .none so it never leaks into video
//  - Uses NSVisualEffectView + NSHostingView(sizingOptions = []) for macOS 27.3 safety
//

import AppKit
import Combine
import CoreGraphics
import Foundation
import SwiftUI

enum RecordingAnnotationFadeMode: String, CaseIterable, Identifiable {
    case persist = "持久"
    case fade3s = "3秒淡出"
    case fade5s = "5秒淡出"

    var id: String { rawValue }

    var durationSeconds: TimeInterval? {
        switch self {
        case .persist: return nil
        case .fade3s: return 3.0
        case .fade5s: return 5.0
        }
    }
}

struct TimedRecordingAnnotation: Identifiable, Equatable {
    var id: UUID { item.id }
    var item: AnnotationItem
    let createdAt: Date
    let fadeAfterSeconds: TimeInterval?

    func alphaMultiplier(at now: Date) -> CGFloat {
        guard let duration = fadeAfterSeconds else { return 1.0 }
        let elapsed = now.timeIntervalSince(createdAt)
        let fadeWindow: TimeInterval = 0.55
        if elapsed < duration { return 1.0 }
        let remain = (duration + fadeWindow) - elapsed
        if remain <= 0 { return 0.0 }
        return CGFloat(max(0.0, min(1.0, remain / fadeWindow)))
    }

    func isExpired(at now: Date) -> Bool {
        guard let duration = fadeAfterSeconds else { return false }
        return now.timeIntervalSince(createdAt) >= (duration + 0.55)
    }
}

@MainActor
final class RecordingLiveAnnotationState: ObservableObject {
    @Published var isEnabled: Bool = false
    @Published var activeTool: AnnotationTool = .arrow
    @Published var isClearElementToolActive: Bool = false
    @Published var eraserMode: EraserMode = .pixel
    @Published var eraserWidthRatio: CGFloat = 0.012
    @Published var color: RGBAColor = RGBAColor(red: 1.0, green: 0.23, blue: 0.19)
    @Published var lineWidthRatio: CGFloat = 0.0065
    @Published var lineStyle: AnnotationLineStyle = .solid
    @Published var isShapeFilled: Bool = false
    @Published var opacity: CGFloat = 1.0
    @Published var stepNumberStyle: StepNumberStyle = .filledCircle
    @Published var nextStepNumber: Int = 1
    @Published var textFontName: String = "PingFang SC"
    @Published var textFontSize: CGFloat = 26.0
    @Published var textIsBold: Bool = true
    @Published var textIsItalic: Bool = false
    @Published var fadeMode: RecordingAnnotationFadeMode = .persist
    /// 根据标注栏相对于录屏控制条的位置动态决定所有弹窗展开方向（.top = 向上展开，.bottom = 向下展开），确保绝不被录屏控制条遮挡
    @Published var popoverExpandEdge: Edge = .top

    @Published private(set) var items: [TimedRecordingAnnotation] = []
    @Published private(set) var canUndo: Bool = false
    @Published private(set) var canRedo: Bool = false

    private var undoStack: [[TimedRecordingAnnotation]] = []
    private var redoStack: [[TimedRecordingAnnotation]] = []
    private let maxUndoDepth = 40

    static let supportedTools: [AnnotationTool] = [
        .select,
        .arrow,
        .doubleArrow,
        .line,
        .curve,
        .rectangle,
        .ellipse,
        .triangle,
        .star,
        .pen,
        .text,
        .stepNumber,
        .spotlight,
        .eraser
    ]

    var isDrawingInteractive: Bool {
        isEnabled && (isClearElementToolActive || activeTool != .select)
    }

    var hasExpiringItems: Bool {
        items.contains { $0.fadeAfterSeconds != nil }
    }

    var hasVisibleAnnotations: Bool {
        items.contains { !Self.isEraserPixel($0.item) }
    }

    var hasPenStrokes: Bool {
        items.contains { Self.isPenStroke($0.item) }
    }

    static func isPenStroke(_ item: AnnotationItem) -> Bool {
        switch item.kind {
        case .freehand, .pencil: return true
        default: return false
        }
    }

    static func isEraserPixel(_ item: AnnotationItem) -> Bool {
        if case .eraserPixel = item.kind { return true }
        return false
    }

    static func isPenLayerItem(_ item: AnnotationItem) -> Bool {
        isPenStroke(item) || isEraserPixel(item)
    }

    func selectTool(_ tool: AnnotationTool) {
        isClearElementToolActive = false
        activeTool = tool
    }

    func selectClearElementTool() {
        isClearElementToolActive = true
    }

    func addAnnotation(_ item: AnnotationItem) {
        pushUndoSnapshot()
        let entry = TimedRecordingAnnotation(
            item: item,
            createdAt: Date(),
            fadeAfterSeconds: Self.isEraserPixel(item) ? nil : fadeMode.durationSeconds
        )
        items.append(entry)
    }

    func removeAnnotation(id: UUID) {
        guard items.contains(where: { $0.id == id }) else { return }
        pushUndoSnapshot()
        items.removeAll { $0.id == id }
        if !hasPenStrokes {
            items.removeAll { Self.isEraserPixel($0.item) }
        }
        syncNextStepNumber()
    }

    func clearAll() {
        guard !items.isEmpty else { return }
        pushUndoSnapshot()
        items.removeAll()
        nextStepNumber = 1
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(items)
        items = prev
        syncNextStepNumber()
        syncUndoFlags()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(items)
        items = next
        syncNextStepNumber()
        syncUndoFlags()
    }

    private func syncNextStepNumber() {
        let maxNum = items.compactMap { $0.item.stepNumberAttributes?.number }.max() ?? 0
        nextStepNumber = maxNum + 1
    }

    @discardableResult
    func pruneExpired(at now: Date = Date()) -> Bool {
        let before = items.count
        items.removeAll { $0.isExpired(at: now) }
        if !hasPenStrokes {
            items.removeAll { Self.isEraserPixel($0.item) }
        }
        return items.count != before
    }

    func resetSession() {
        isEnabled = false
        activeTool = .arrow
        isClearElementToolActive = false
        items.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        nextStepNumber = 1
        syncUndoFlags()
    }

    private func pushUndoSnapshot() {
        undoStack.append(items)
        if undoStack.count > maxUndoDepth {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
        syncUndoFlags()
    }

    private func syncUndoFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }
}

// MARK: - Live Recording Annotation Canvas NSView (Uses LiteView's AnnotationRenderer)

@MainActor
final class RecordingLiveAnnotationCanvasNSView: NSView, NSTextFieldDelegate {
    let state: RecordingLiveAnnotationState
    var onRequestCursorMode: (() -> Void)?

    private var cancellables = Set<AnyCancellable>()
    private var fadeTimer: Timer?

    private var dragStartNorm: CGPoint?
    private var draftItem: AnnotationItem?
    private var curveDraftStart: CGPoint?
    private var curveDraftEnd: CGPoint?
    private var isAwaitingCurveBend: Bool = false
    private var currentMouseNorm: CGPoint = .zero

    private var activeTextField: NSTextField?
    private var activeTextOriginNorm: CGPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        if state.isDrawingInteractive {
            addCursorRect(bounds, cursor: .crosshair)
        }
    }

    init(frame: NSRect, state: RecordingLiveAnnotationState) {
        self.state = state
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        state.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateFadeTimer()
                self.needsDisplay = true
            }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        fadeTimer?.invalidate()
    }

    func cancelPendingInteractions(commitActiveText: Bool = true) {
        commitActiveTextFieldIfNeeded(save: commitActiveText)
        draftItem = nil
        dragStartNorm = nil
        curveDraftStart = nil
        curveDraftEnd = nil
        isAwaitingCurveBend = false
        needsDisplay = true
    }

    private func updateFadeTimer() {
        if state.hasExpiringItems {
            if fadeTimer == nil {
                fadeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        _ = self.state.pruneExpired(at: Date())
                        self.needsDisplay = true
                        if !self.state.hasExpiringItems {
                            self.fadeTimer?.invalidate()
                            self.fadeTimer = nil
                        }
                    }
                }
            }
        } else {
            fadeTimer?.invalidate()
            fadeTimer = nil
        }
    }

    private func normPoint(from local: CGPoint) -> CGPoint {
        guard bounds.width > 1, bounds.height > 1 else { return .zero }
        return CGPoint(
            x: max(0, min(1, local.x / bounds.width)),
            y: max(0, min(1, local.y / bounds.height))
        )
    }

    private func normalizedRect(from p1: CGPoint, to p2: CGPoint, keepSquare: Bool) -> CGRect {
        var dx = p2.x - p1.x
        var dy = p2.y - p1.y
        if keepSquare, bounds.width > 1, bounds.height > 1 {
            let sidePx = max(abs(dx * bounds.width), abs(dy * bounds.height))
            dx = (dx >= 0 ? 1 : -1) * (sidePx / bounds.width)
            dy = (dy >= 0 ? 1 : -1) * (sidePx / bounds.height)
        }
        let end = CGPoint(x: max(0, min(1, p1.x + dx)), y: max(0, min(1, p1.y + dy)))
        return CGRect(
            x: min(p1.x, end.x),
            y: min(p1.y, end.y),
            width: abs(end.x - p1.x),
            height: abs(end.y - p1.y)
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let drawRect = bounds
        guard drawRect.width > 2, drawRect.height > 2 else { return }

        let now = Date()
        ctx.saveGState()

        // 1. Spotlight veil (reusing LiteView's AnnotationRenderer.drawSpotlightVeil)
        var spotlightItems: [AnnotationItem] = state.items.compactMap { entry in
            guard entry.item.isSpotlight else { return nil }
            let alpha = entry.alphaMultiplier(at: now)
            guard alpha > 0.01 else { return nil }
            var copy = entry.item
            if case .spotlight(let r, let darkness, let cr) = copy.kind {
                copy.kind = .spotlight(rect: r, darkness: darkness * alpha, cornerRadiusRatio: cr)
            }
            return copy
        }
        if let draft = draftItem, draft.isSpotlight {
            spotlightItems.append(draft)
        }
        if !spotlightItems.isEmpty {
            AnnotationRenderer.drawSpotlightVeil(items: spotlightItems, in: ctx, imageDrawRect: drawRect)
        }

        // 2. 非画笔、非聚光灯的矢量与文字标注（不受像素橡皮擦影响）
        for entry in state.items {
            if entry.item.isSpotlight || RecordingLiveAnnotationState.isPenLayerItem(entry.item) { continue }
            let mult = entry.alphaMultiplier(at: now)
            guard mult > 0.01 else { continue }
            var rendered = entry.item
            rendered.opacity *= mult
            AnnotationRenderer.draw(
                item: rendered,
                in: ctx,
                imageDrawRect: drawRect,
                pixelatedCGImage: nil,
                isSelected: false
            )
        }

        // 3. 画笔笔迹与像素橡皮擦独立透明层：像素橡皮擦（.clear）仅擦除画笔像素，绝不伤及其他标注元素
        let hasPenLayerContent = state.items.contains { RecordingLiveAnnotationState.isPenLayerItem($0.item) }
            || (draftItem.map { RecordingLiveAnnotationState.isPenLayerItem($0) } ?? false)
        if hasPenLayerContent {
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            for entry in state.items where RecordingLiveAnnotationState.isPenLayerItem(entry.item) {
                let mult = entry.alphaMultiplier(at: now)
                guard mult > 0.01 else { continue }
                var rendered = entry.item
                rendered.opacity *= mult
                AnnotationRenderer.draw(
                    item: rendered,
                    in: ctx,
                    imageDrawRect: drawRect,
                    pixelatedCGImage: nil,
                    isSelected: false
                )
            }
            if let draft = draftItem, RecordingLiveAnnotationState.isPenLayerItem(draft) {
                AnnotationRenderer.draw(
                    item: draft,
                    in: ctx,
                    imageDrawRect: drawRect,
                    pixelatedCGImage: nil,
                    isSelected: false
                )
            }
            ctx.endTransparencyLayer()
        }

        // 4. 非画笔、非聚光灯的实时绘制草稿
        if let draft = draftItem, !draft.isSpotlight, !RecordingLiveAnnotationState.isPenLayerItem(draft) {
            AnnotationRenderer.draw(
                item: draft,
                in: ctx,
                imageDrawRect: drawRect,
                pixelatedCGImage: nil,
                isSelected: false
            )
        }

        // 4. Two-step curve bend preview
        if isAwaitingCurveBend, let s = curveDraftStart, let e = curveDraftEnd {
            let control = AnnotationItem.curveControlPoint(start: s, end: e, desiredMidpoint: currentMouseNorm)
            let previewCurve = AnnotationItem(
                kind: .curve(start: s, control: control, end: e),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: state.lineStyle,
                opacity: state.opacity
            )
            AnnotationRenderer.draw(
                item: previewCurve,
                in: ctx,
                imageDrawRect: drawRect,
                pixelatedCGImage: nil,
                isSelected: false
            )
        }

        ctx.restoreGState()
    }

    // MARK: - Mouse & Keyboard Events

    override func mouseDown(with event: NSEvent) {
        guard state.isDrawingInteractive else { return }
        window?.makeFirstResponder(self)
        let local = convert(event.locationInWindow, from: nil)
        let norm = normPoint(from: local)
        currentMouseNorm = norm

        if activeTextField != nil {
            commitActiveTextFieldIfNeeded(save: true)
            return
        }

        // 清除工具：点选或划过即整条/整个移除命中的任意标注元素（含图形/箭头/文字/序号/聚光灯及画笔笔迹）
        if state.isClearElementToolActive {
            clearWholeElementAt(norm: norm)
            return
        }

        // Two-step curve finish
        if state.activeTool == .curve && isAwaitingCurveBend,
           let s = curveDraftStart, let e = curveDraftEnd {
            let control = AnnotationItem.curveControlPoint(start: s, end: e, desiredMidpoint: norm)
            let curve = AnnotationItem(
                kind: .curve(start: s, control: control, end: e),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: state.lineStyle,
                opacity: state.opacity
            )
            curveDraftStart = nil
            curveDraftEnd = nil
            isAwaitingCurveBend = false
            state.addAnnotation(curve)
            needsDisplay = true
            return
        }

        switch state.activeTool {
        case .eraser:
            // 橡皮擦仅对画笔笔迹生效（按笔迹整条擦除，或按像素擦除）
            if state.eraserMode == .stroke {
                erasePenStrokeOnlyAt(norm: norm)
            } else if state.hasPenStrokes {
                dragStartNorm = norm
                draftItem = AnnotationItem(
                    kind: .eraserPixel(points: [norm]),
                    color: state.color,
                    lineWidthRatio: state.eraserWidthRatio,
                    lineStyle: .solid,
                    opacity: 1.0
                )
                needsDisplay = true
            }
            return

        case .stepNumber:
            let item = AnnotationItem(
                kind: .stepNumber(
                    center: norm,
                    number: state.nextStepNumber,
                    style: state.stepNumberStyle,
                    fontName: state.textFontName,
                    sizeRatio: 0.026
                ),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: .solid,
                opacity: 1.0
            )
            state.nextStepNumber += 1
            state.addAnnotation(item)
            needsDisplay = true
            return

        case .text:
            beginInlineTextField(atLocal: local, norm: norm)
            return

        case .curve:
            dragStartNorm = norm
            curveDraftStart = norm
            curveDraftEnd = norm
            draftItem = AnnotationItem(
                kind: .line(start: norm, end: norm),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: state.lineStyle,
                opacity: state.opacity
            )
            needsDisplay = true
            return

        case .pen, .pencil:
            dragStartNorm = norm
            draftItem = AnnotationItem(
                kind: .freehand(points: [norm]),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: state.lineStyle,
                opacity: state.opacity
            )

        case .arrow:
            dragStartNorm = norm
            draftItem = AnnotationItem(
                kind: .arrow(start: norm, end: norm),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: state.lineStyle,
                opacity: state.opacity
            )

        case .doubleArrow:
            dragStartNorm = norm
            draftItem = AnnotationItem(
                kind: .doubleArrow(start: norm, end: norm),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: state.lineStyle,
                opacity: state.opacity
            )

        case .line:
            dragStartNorm = norm
            draftItem = AnnotationItem(
                kind: .line(start: norm, end: norm),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: state.lineStyle,
                opacity: state.opacity
            )

        case .rectangle:
            dragStartNorm = norm
            draftItem = AnnotationItem(
                kind: .rectangle(rect: CGRect(origin: norm, size: .zero), filled: state.isShapeFilled),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: state.lineStyle,
                opacity: state.opacity,
                cornerRadiusRatio: 0.08
            )

        case .ellipse, .circle:
            dragStartNorm = norm
            draftItem = AnnotationItem(
                kind: .ellipse(rect: CGRect(origin: norm, size: .zero), filled: state.isShapeFilled),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: state.lineStyle,
                opacity: state.opacity
            )

        case .triangle:
            dragStartNorm = norm
            draftItem = AnnotationItem(
                kind: .triangle(rect: CGRect(origin: norm, size: .zero), filled: state.isShapeFilled),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: state.lineStyle,
                opacity: state.opacity
            )

        case .star:
            dragStartNorm = norm
            draftItem = AnnotationItem(
                kind: .star(rect: CGRect(origin: norm, size: .zero), filled: state.isShapeFilled),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: state.lineStyle,
                opacity: state.opacity
            )

        case .spotlight:
            dragStartNorm = norm
            draftItem = AnnotationItem(
                kind: .spotlight(rect: CGRect(origin: norm, size: .zero), darkness: 0.56, cornerRadiusRatio: 0.12),
                color: state.color
            )

        default:
            return
        }
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        guard isAwaitingCurveBend else { return }
        let local = convert(event.locationInWindow, from: nil)
        currentMouseNorm = normPoint(from: local)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard state.isDrawingInteractive else { return }
        let local = convert(event.locationInWindow, from: nil)
        let norm = normPoint(from: local)
        currentMouseNorm = norm

        if state.isClearElementToolActive {
            clearWholeElementAt(norm: norm)
            return
        }

        if state.activeTool == .eraser && state.eraserMode == .stroke {
            erasePenStrokeOnlyAt(norm: norm)
            return
        }

        guard var draft = draftItem, let start = dragStartNorm else { return }
        let shiftHeld = event.modifierFlags.contains(.shift)

        switch draft.kind {
        case .freehand(var pts):
            if let last = pts.last, hypot(norm.x - last.x, norm.y - last.y) > 0.0022 {
                pts.append(norm)
                draft.kind = .freehand(points: pts)
            }
        case .eraserPixel(var pts):
            if let last = pts.last, hypot(norm.x - last.x, norm.y - last.y) > 0.002 {
                pts.append(norm)
                draft.kind = .eraserPixel(points: pts)
            }
        case .arrow:
            draft.kind = .arrow(start: start, end: norm)
        case .doubleArrow:
            draft.kind = .doubleArrow(start: start, end: norm)
        case .line:
            draft.kind = .line(start: start, end: norm)
            if state.activeTool == .curve {
                curveDraftEnd = norm
            }
        case .rectangle(_, let filled):
            draft.kind = .rectangle(rect: normalizedRect(from: start, to: norm, keepSquare: shiftHeld), filled: filled)
        case .ellipse(_, let filled):
            draft.kind = .ellipse(rect: normalizedRect(from: start, to: norm, keepSquare: shiftHeld || state.activeTool == .circle), filled: filled)
        case .triangle(_, let filled):
            draft.kind = .triangle(rect: normalizedRect(from: start, to: norm, keepSquare: shiftHeld), filled: filled)
        case .star(_, let filled):
            draft.kind = .star(rect: normalizedRect(from: start, to: norm, keepSquare: shiftHeld), filled: filled)
        case .spotlight(_, let darkness, let cr):
            draft.kind = .spotlight(rect: normalizedRect(from: start, to: norm, keepSquare: shiftHeld), darkness: darkness, cornerRadiusRatio: cr)
        default:
            break
        }
        draftItem = draft
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let draft = draftItem else { return }
        draftItem = nil
        dragStartNorm = nil

        if state.activeTool == .curve, let s = curveDraftStart, let e = curveDraftEnd {
            if hypot(e.x - s.x, e.y - s.y) > 0.01 {
                isAwaitingCurveBend = true
                currentMouseNorm = CGPoint(x: (s.x + e.x) * 0.5, y: (s.y + e.y) * 0.5)
                needsDisplay = true
                return
            } else {
                curveDraftStart = nil
                curveDraftEnd = nil
                isAwaitingCurveBend = false
                needsDisplay = true
                return
            }
        }

        if isMeaningful(draft) {
            state.addAnnotation(draft)
        }
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            if activeTextField != nil {
                commitActiveTextFieldIfNeeded(save: false)
                return
            }
            if isAwaitingCurveBend {
                curveDraftStart = nil
                curveDraftEnd = nil
                isAwaitingCurveBend = false
                needsDisplay = true
                return
            }
            onRequestCursorMode?()
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "z" {
            state.undo()
            return
        }
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
            state.redo()
            return
        }
        super.keyDown(with: event)
    }

    // MARK: - Inline Text Entry

    private func beginInlineTextField(atLocal local: CGPoint, norm: CGPoint) {
        commitActiveTextFieldIfNeeded(save: true)
        let fieldW = min(320, max(150, bounds.width - local.x - 16))
        let font = AnnotationRenderer.resolvedTextFont(
            familyName: state.textFontName,
            fontSize: state.textFontSize,
            isBold: state.textIsBold,
            isItalic: state.textIsItalic,
            in: bounds
        )
        let fieldH = max(32, font.pointSize + 14)
        let clampedX = max(8, min(bounds.width - fieldW - 8, local.x))
        let clampedY = max(8, min(bounds.height - fieldH - 8, local.y - fieldH * 0.5))

        let tf = NSTextField(frame: NSRect(x: clampedX, y: clampedY, width: fieldW, height: fieldH))
        tf.font = font
        tf.textColor = state.color.nsColor
        tf.backgroundColor = NSColor.black.withAlphaComponent(0.55)
        tf.drawsBackground = true
        tf.isBordered = true
        tf.isBezeled = true
        tf.focusRingType = .none
        tf.placeholderString = "输入文字，回车确认…"
        tf.delegate = self
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 6
        addSubview(tf)
        activeTextField = tf
        activeTextOriginNorm = norm
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(tf)
    }

    func commitActiveTextFieldIfNeeded(save: Bool) {
        guard let tf = activeTextField else { return }
        let text = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = activeTextOriginNorm ?? CGPoint(x: 0.5, y: 0.5)
        activeTextField = nil
        activeTextOriginNorm = nil
        tf.removeFromSuperview()

        if save, !text.isEmpty {
            let item = AnnotationItem(
                kind: .text(
                    origin: origin,
                    text: text,
                    fontName: state.textFontName,
                    fontSize: state.textFontSize,
                    isBold: state.textIsBold,
                    isItalic: state.textIsItalic,
                    spans: []
                ),
                color: state.color,
                lineWidthRatio: state.lineWidthRatio,
                lineStyle: .solid,
                opacity: 1.0
            )
            state.addAnnotation(item)
            needsDisplay = true
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitActiveTextFieldIfNeeded(save: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            commitActiveTextFieldIfNeeded(save: false)
            return true
        }
        return false
    }

    /// 橡皮擦（按笔迹模式）：仅清除命中的画笔笔迹，绝不删除方框/箭头/文字等其他标注
    private func erasePenStrokeOnlyAt(norm: CGPoint) {
        let aspect = bounds.width / max(1.0, bounds.height)
        if let hit = state.items.last(where: {
            RecordingLiveAnnotationState.isPenStroke($0.item)
                && $0.item.hitTest(normalizedPoint: norm, tolerance: 0.025, imageAspect: aspect)
        }) {
            state.removeAnnotation(id: hit.id)
            needsDisplay = true
        }
    }

    /// 清除工具：清除命中的整个标注元素（包括方框/箭头/曲线/文字/序号/聚光灯及画笔笔迹）
    private func clearWholeElementAt(norm: CGPoint) {
        let aspect = bounds.width / max(1.0, bounds.height)
        if let hit = state.items.last(where: { entry in
            guard !RecordingLiveAnnotationState.isEraserPixel(entry.item) else { return false }
            return entry.item.hitTest(normalizedPoint: norm, tolerance: 0.028, imageAspect: aspect)
        }) {
            state.removeAnnotation(id: hit.id)
            needsDisplay = true
        }
    }

    private func isMeaningful(_ item: AnnotationItem) -> Bool {
        switch item.kind {
        case .freehand(let pts), .pencil(let pts): return pts.count >= 2
        case .eraserPixel(let pts): return !pts.isEmpty
        case .arrow(let a, let b), .doubleArrow(let a, let b), .line(let a, let b), .curve(let a, _, let b):
            return hypot(b.x - a.x, b.y - a.y) > 0.008
        case .rectangle(let r, _), .ellipse(let r, _), .triangle(let r, _), .star(let r, _), .spotlight(let r, _, _):
            return r.width > 0.008 && r.height > 0.008
        default:
            return true
        }
    }
}

// MARK: - Live Annotation Canvas Overlay Window (Captured by ScreenCaptureKit)

@MainActor
final class RecordingLiveAnnotationOverlayWindow: NSPanel {
    let annotationState: RecordingLiveAnnotationState
    let canvasView: RecordingLiveAnnotationCanvasNSView
    private var cancellable: AnyCancellable?

    init(recordingRect: CGRect, state: RecordingLiveAnnotationState) {
        self.annotationState = state
        self.canvasView = RecordingLiveAnnotationCanvasNSView(
            frame: NSRect(origin: .zero, size: recordingRect.size),
            state: state
        )

        super.init(
            contentRect: recordingRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // 高于所有常规/浮窗（确保绘制可见且可点击），同时低于录屏控制栏(1002)与标注工具栏(1003)
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        isReleasedWhenClosed = false
        sharingType = .readOnly // Recorded into ScreenCaptureKit stream!
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        canvasView.autoresizingMask = [.width, .height]
        canvasView.onRequestCursorMode = { [weak state] in
            state?.selectTool(.select)
        }
        contentView = canvasView

        syncInteractivity()

        cancellable = state.$isEnabled
            .combineLatest(state.$activeTool, state.$isClearElementToolActive)
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled, tool, isClear in
                guard let self else { return }
                if !enabled || isClear || tool != .text {
                    self.canvasView.commitActiveTextFieldIfNeeded(save: true)
                }
                self.syncInteractivity()
            }
    }

    override var canBecomeKey: Bool { annotationState.isDrawingInteractive }
    override var canBecomeMain: Bool { false }

    func updateRecordingRect(_ rect: CGRect) {
        setFrame(rect, display: true)
        canvasView.frame = NSRect(origin: .zero, size: rect.size)
        canvasView.needsDisplay = true
    }

    func syncInteractivity() {
        let interactive = annotationState.isDrawingInteractive
        ignoresMouseEvents = !interactive
        // 关键：macOS WindowServer 会将 alpha == 0 的纯透明窗口视为点击穿透！
        // 交互绘制态使用肉眼不可见的 0.002 极微透明底色，确保鼠标按下/拖拽 100% 命中画布。
        backgroundColor = interactive ? NSColor.black.withAlphaComponent(0.002) : .clear
        invalidateCursorRects(for: canvasView)
        if interactive {
            orderFrontRegardless()
            makeKey()
            makeFirstResponder(canvasView)
            NSCursor.crosshair.set()
        } else {
            canvasView.cancelPendingInteractions(commitActiveText: true)
            if NSApp.keyWindow === self {
                resignKey()
            }
        }
        canvasView.needsDisplay = true
    }
}

// MARK: - Floating Live Recording Annotation Toolbar Panel (Excluded from Recording)

@MainActor
final class RecordingLiveAnnotationToolbarWindow: NSPanel {
    private let state: RecordingLiveAnnotationState
    private let panelSize = NSSize(width: 672, height: 44)

    init(state: RecordingLiveAnnotationState, onClose: @escaping () -> Void) {
        self.state = state
        super.init(
            contentRect: NSRect(origin: .zero, size: panelSize),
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
        sharingType = .none // Never appears in the recorded video!
        // 层级高于录屏控制栏（screenSaver + 2），确保标注工具栏及其所有颜色/粗细/留存弹窗永远不会被录屏控制栏遮挡
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bgView = NSVisualEffectView(frame: NSRect(origin: .zero, size: panelSize))
        bgView.material = .hudWindow
        bgView.blendingMode = .behindWindow
        bgView.state = .active
        bgView.wantsLayer = true
        bgView.layer?.cornerRadius = panelSize.height * 0.5
        bgView.layer?.cornerCurve = .continuous
        bgView.layer?.masksToBounds = true
        bgView.layer?.borderWidth = 0.8
        bgView.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        bgView.maskImage = RecordingToolbarWindow.makePillMaskImage(size: panelSize)

        let hosting = NSHostingView(
            rootView: RecordingLiveAnnotationToolbarView(state: state, onClose: onClose)
                .frame(width: panelSize.width, height: panelSize.height)
        )
        hosting.sizingOptions = []
        hosting.frame = bgView.bounds
        hosting.autoresizingMask = [.width, .height]
        bgView.addSubview(hosting)
        contentView = bgView
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func positionRelative(to statusBarFrame: NSRect) {
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(statusBarFrame) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        let gap: CGFloat = 10
        let popoverClearance: CGFloat = 260
        let requiredForBarAndPopover = panelSize.height + gap + popoverClearance

        var x = statusBarFrame.midX - panelSize.width * 0.5
        x = max(vf.minX + 12, min(vf.maxX - panelSize.width - 12, x))

        let spaceAbove = vf.maxY - statusBarFrame.maxY
        let spaceBelow = statusBarFrame.minY - vf.minY

        let y: CGFloat
        if spaceAbove >= requiredForBarAndPopover || (spaceAbove >= spaceBelow && spaceAbove >= panelSize.height + gap + 12) {
            // 标注栏位于控制条上方 -> 所有弹窗统一向上展开（远离下方控制条）
            y = min(vf.maxY - panelSize.height - 8, statusBarFrame.maxY + gap)
            state.popoverExpandEdge = .top
        } else {
            // 标注栏位于控制条下方 -> 所有弹窗统一向下展开（远离上方控制条）
            y = max(vf.minY + 12, statusBarFrame.minY - panelSize.height - gap)
            state.popoverExpandEdge = .bottom
        }
        setFrame(NSRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: panelSize), display: true)
    }
}

private struct RecordingLiveAnnotationToolbarView: View {
    @ObservedObject var state: RecordingLiveAnnotationState
    let onClose: () -> Void

    @State private var showEraserPopover = false
    @State private var showClearPopover = false
    @State private var showColorPopover = false
    @State private var showStylePopover = false
    @State private var showFadePopover = false

    private let mainTools: [AnnotationTool] = [
        .select, .arrow, .line, .curve, .rectangle, .ellipse, .pen, .text, .stepNumber, .spotlight
    ]

    private func closeAllPopovers() {
        showEraserPopover = false
        showClearPopover = false
        showColorPopover = false
        showStylePopover = false
        showFadePopover = false
    }

    var body: some View {
        HStack(spacing: 4) {
            // 常规标注工具
            ForEach(mainTools) { tool in
                let isSelected = !state.isClearElementToolActive && state.activeTool == tool
                Button {
                    closeAllPopovers()
                    state.selectTool(tool)
                } label: {
                    Image(systemName: tool.iconName)
                        .font(.system(size: 13, weight: isSelected ? .bold : .medium))
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Color.accentColor : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tool == .select ? "鼠标穿透交互 (ESC)" : tool.title)
            }

            // 橡皮擦（仅对画笔笔迹生效；带二级菜单切换「擦除像素 / 擦除笔画」与橡皮擦大小）
            let isEraserSelected = !state.isClearElementToolActive && state.activeTool == .eraser
            Button {
                let willTogglePopover = isEraserSelected ? !showEraserPopover : true
                closeAllPopovers()
                state.selectTool(.eraser)
                showEraserPopover = willTogglePopover
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: state.eraserMode.iconName)
                        .font(.system(size: 13, weight: isEraserSelected ? .bold : .medium))
                        .foregroundStyle(isEraserSelected ? Color.white : Color.primary)
                        .frame(width: 28, height: 28)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6.5, weight: .bold))
                        .foregroundStyle(isEraserSelected ? Color.white.opacity(0.85) : Color.secondary)
                        .padding(.trailing, 2)
                        .padding(.bottom, 2)
                }
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isEraserSelected ? Color.accentColor : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("画笔橡皮擦（仅擦除画笔笔迹：\(state.eraserMode.rawValue)）")
            .popover(isPresented: $showEraserPopover, arrowEdge: state.popoverExpandEdge) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("橡皮擦（仅对画笔生效）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    VStack(spacing: 4) {
                        ForEach(EraserMode.allCases) { mode in
                            let active = state.eraserMode == mode
                            Button {
                                state.eraserMode = mode
                                state.selectTool(.eraser)
                                if mode == .stroke {
                                    showEraserPopover = false
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: mode.iconName)
                                        .font(.system(size: 12, weight: .medium))
                                        .frame(width: 16)
                                    Text(mode.rawValue)
                                        .font(.system(size: 12, weight: active ? .semibold : .regular))
                                    Spacer()
                                    if active {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10.5, weight: .bold))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(active ? Color.accentColor.opacity(0.14) : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if state.eraserMode == .pixel {
                        Divider().opacity(0.3)
                        HStack(spacing: 8) {
                            Text("大小")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            NativeInlineSlider(
                                value: Binding(
                                    get: { Double(state.eraserWidthRatio) },
                                    set: { state.eraserWidthRatio = CGFloat($0) }
                                ),
                                range: 0.004...0.030
                            )
                            .frame(width: 110, height: 22)
                        }
                    }
                }
                .padding(10)
                .frame(width: 186)
            }

            // 清除工具（位于橡皮擦右侧：清除任意完整标注元素，对画笔笔迹也生效；同时支持一键清空全部）
            let isClearSelected = state.isClearElementToolActive
            Button {
                let willTogglePopover = isClearSelected ? !showClearPopover : false
                closeAllPopovers()
                state.selectClearElementTool()
                showClearPopover = willTogglePopover
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: "clear")
                        .font(.system(size: 13, weight: isClearSelected ? .bold : .medium))
                        .foregroundStyle(isClearSelected ? Color.white : Color.primary)
                        .frame(width: 28, height: 28)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6.5, weight: .bold))
                        .foregroundStyle(isClearSelected ? Color.white.opacity(0.85) : Color.secondary)
                        .padding(.trailing, 2)
                        .padding(.bottom, 2)
                }
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isClearSelected ? Color.accentColor : Color.clear)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("清除标注（点选/划过清除整个标注元素，再次点击可一键清空全部）")
            .popover(isPresented: $showClearPopover, arrowEdge: state.popoverExpandEdge) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("点选或划过可清除整个标注元素（含画笔笔迹）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button(role: .destructive) {
                        state.clearAll()
                        showClearPopover = false
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "xmark.bin")
                                .font(.system(size: 12, weight: .semibold))
                            Text("清空全部已添加标注")
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                        }
                        .foregroundStyle(state.hasVisibleAnnotations ? Color.red : Color.secondary.opacity(0.5))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(state.hasVisibleAnnotations ? Color.red.opacity(0.12) : Color.primary.opacity(0.04))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.hasVisibleAnnotations)
                }
                .padding(10)
                .frame(width: 210)
            }

            Divider()
                .frame(height: 18)
                .padding(.horizontal, 2)

            // Color swatch opening LiteView's MacNativeColorPopoverContent
            Button {
                let next = !showColorPopover
                closeAllPopovers()
                showColorPopover = next
            } label: {
                ZStack {
                    Circle()
                        .fill(Color(nsColor: state.color.nsColor))
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.0))
                }
                .frame(width: 28, height: 28)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("标注颜色")
            .popover(isPresented: $showColorPopover, arrowEdge: state.popoverExpandEdge) {
                MacNativeColorPopoverContent(
                    activeColor: state.color,
                    onSelectColor: { picked in
                        state.color = picked
                    },
                    onOpenSystemColorPanel: {
                        NSColorPanel.shared.orderFront(nil)
                    }
                )
            }

            // Stroke width & line style popover (reusing LiteView's NativeInlineSlider + LineSamplePreview)
            Button {
                let next = !showStylePopover
                closeAllPopovers()
                showStylePopover = next
            } label: {
                Image(systemName: "lineweight")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("线宽与样式")
            .popover(isPresented: $showStylePopover, arrowEdge: state.popoverExpandEdge) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text("粗细")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        NativeInlineSlider(
                            value: Binding(
                                get: { Double(state.lineWidthRatio) },
                                set: { state.lineWidthRatio = CGFloat($0) }
                            ),
                            range: 0.0025...0.018
                        )
                        .frame(width: 110, height: 22)
                    }

                    HStack(spacing: 6) {
                        ForEach(AnnotationLineStyle.allCases) { st in
                            let active = state.lineStyle == st
                            Button {
                                state.lineStyle = st
                            } label: {
                                LineSamplePreview(style: st, width: 32)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(active ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(st.title)
                        }
                    }

                    Toggle("填充图形", isOn: $state.isShapeFilled)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 11.5))
                }
                .padding(12)
                .frame(width: 220)
            }

            // Fade duration popover (自动遵循 popoverExpandEdge 远离录屏控制栏展开)
            Button {
                let next = !showFadePopover
                closeAllPopovers()
                showFadePopover = next
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: state.fadeMode == .persist ? "pin.fill" : "timer")
                        .font(.system(size: 11, weight: .semibold))
                    Text(state.fadeMode.rawValue)
                        .font(.system(size: 10.5, weight: .medium))
                }
                .padding(.horizontal, 7)
                .frame(height: 26)
                .background(
                    Capsule().fill(Color.primary.opacity(0.09))
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("标注留存方式（持久保留或自动淡出）")
            .popover(isPresented: $showFadePopover, arrowEdge: state.popoverExpandEdge) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(RecordingAnnotationFadeMode.allCases) { mode in
                        let active = state.fadeMode == mode
                        Button {
                            state.fadeMode = mode
                            showFadePopover = false
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: mode == .persist ? "pin.fill" : "timer")
                                    .font(.system(size: 11, weight: .medium))
                                    .frame(width: 14)
                                Text(mode.rawValue)
                                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                                Spacer()
                                if active {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(active ? Color.accentColor.opacity(0.14) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .frame(width: 132)
            }

            Divider()
                .frame(height: 18)
                .padding(.horizontal, 2)

            // Undo / Redo / Close（已去掉单独删除按钮，统一由橡皮擦右侧的「清除」工具负责清除元素或清空全部）
            Button { state.undo() } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(state.canUndo ? Color.primary : Color.secondary.opacity(0.4))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .disabled(!state.canUndo)
            .help("撤销 (⌘Z)")

            Button { state.redo() } label: {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(state.canRedo ? Color.primary : Color.secondary.opacity(0.4))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .disabled(!state.canRedo)
            .help("重做 (⇧⌘Z)")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
            }
            .buttonStyle(.plain)
            .help("收起标注工具栏")
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
