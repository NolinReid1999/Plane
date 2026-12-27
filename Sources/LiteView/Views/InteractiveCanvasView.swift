import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

enum ImageCanvasContextAction: Int {
    case copyImage
    case toggleOCR
    case copyAllOCRText
    case enterAnnotation
    case enterAdvancedEdit
    case enterCollage
    case toggleAutoEnhance
    case rotateLeft90
    case rotateRight90
    case flipHorizontal
    case flipVertical
    case fitToWindow
    case actualSize
    case pinToScreen
    case toggleFavorite
    case saveAs
    case saveAsPDF
    case openAdvancedPDF
    case printImage
    case moveToFolder
    case revealInFinder
    case trashImage
    case openFilesOrFolder
    case loadDemoGallery
    case openImageSettings
}

struct InteractiveCanvasView: NSViewRepresentable {
    let entryID: String?
    var currentEntry: PhotoEntry? = nil
    let baseCGImage: CGImage?
    let scrollBehavior: CanvasScrollBehavior
    let defaultOpenZoomMode: ImageOpenZoomMode
    var actualSizeBasis: ActualSizeScaleBasis = .physicalPixel
    var isEditingSession: Bool = false
    let isLiveTextOCREnabled: Bool
    let liveTextAnalysis: ImageAnalysis?
    let ocrExtractedText: String
    var ocrTextBoxes: [CGRect] = []
    let isCurrentFavorite: Bool
    let hasFileURL: Bool
    let isAutoEnhanced: Bool
    let annotations: [AnnotationItem]
    let isAnnotationMode: Bool
    var isAdvancedEditMode: Bool = false
    var isCollageMode: Bool = false
    var collageItems: [CollageImageItem] = []
    var collageCanvasSize: CGSize = .zero
    var isCollageSnapEnabled: Bool = true
    let isEditingInlineText: Bool
    let editingTextExistingID: UUID?
    let activeTool: AnnotationTool
    let annotationColor: RGBAColor
    let annotationLineWidthRatio: CGFloat
    let annotationLineStyle: AnnotationLineStyle
    let annotationFillShape: Bool
    let annotationOpacity: CGFloat
    var rectangleCornerRadiusRatio: CGFloat = 0.0
    var watermarkText: String = "Plane"
    var watermarkStyle: WatermarkStyle = .tiled
    var watermarkFontName: String = "PingFang SC"
    var watermarkSizeRatio: CGFloat = 0.036
    var watermarkRotationDegrees: Double = -28.0
    var watermarkOpacity: CGFloat = 0.35
    var watermarkDensity: CGFloat = 1.0
    var spotlightDarkness: CGFloat = 0.58
    var spotlightCornerRadiusRatio: CGFloat = 0.08
    let mosaicStyle: MosaicStyle
    let mosaicPixelScaleRatio: CGFloat
    let isPenEraserActive: Bool
    let eraserMode: EraserMode
    let eraserWidthRatio: CGFloat
    let freeRotationDegrees: Double
    let cropAspectPreset: CropAspectPreset
    var isCropAspectPortrait: Bool = false
    let activeSamplerMode: CanvasSamplerMode?

    var zoomExplicitRequestToken: UInt64 = 0
    var isUserDraggingZoomSlider: Bool = false

    @Binding var zoomScale: CGFloat
    @Binding var fitRequestScale: CGFloat
    @Binding var fitRequestToken: Int
    @Binding var actualSizeRequestToken: Int
    @Binding var selectedAnnotationID: UUID?
    @Binding var selectedCollageImageID: UUID?
    @Binding var draftCropRect: CGRect
    @Binding var imageDisplayRectInView: CGRect

    let onPreviousImage: () -> Void
    let onNextImage: () -> Void
    let onDropURLs: ([URL]) -> Void
    var onUpdateCollageItemFrame: (UUID, CGRect, Bool) -> Void = { _, _, _ in }
    var onCommitCollageLayout: () -> Void = {}
    var onDropCollageURLs: ([URL]) -> Void = { _ in }
    let onCommitNewAnnotation: (AnnotationItem) -> Void
    let onUpdateAnnotation: (AnnotationItem, Bool) -> Void
    let onDeleteAnnotationByID: (UUID) -> Void
    let onDeleteSelectedAnnotation: () -> Void
    let onBeginTextEdit: (CGPoint, AnnotationItem?) -> Void
    let onPlaceStepNumber: (CGPoint) -> AnnotationItem
    let onCommitInlineText: () -> Void
    let onUpdateFreeRotation: (Double, Bool) -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onCopyImage: () -> Void
    let onSampleCanvasPixel: (CGPoint, RGBAColor) -> Void
    let onContextAction: (ImageCanvasContextAction) -> Void

    func makeNSView(context: Context) -> CanvasNSView {
        let view = CanvasNSView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: CanvasNSView, context: Context) {
        context.coordinator.parent = self
        let entryChanged = context.coordinator.lastEntryID != entryID
        context.coordinator.lastEntryID = entryID
        let modeChanged = nsView.isAnnotationMode != isAnnotationMode
        let advancedModeChanged = nsView.isAdvancedEditMode != isAdvancedEditMode
        let toolChanged = nsView.activeTool != activeTool
        let samplerChanged = nsView.activeSamplerMode != activeSamplerMode
        let openZoomSettingsChanged = nsView.defaultOpenZoomMode != defaultOpenZoomMode || nsView.actualSizeBasis != actualSizeBasis
        let parentZoomChanged = abs(zoomScale - context.coordinator.lastReceivedParentZoom) > 0.002
        context.coordinator.lastReceivedParentZoom = zoomScale

        let wasDraggingZoom = nsView.isUserDraggingZoomSlider
        nsView.isUserDraggingZoomSlider = isUserDraggingZoomSlider
        if isUserDraggingZoomSlider && !wasDraggingZoom {
            nsView.invalidatePendingZoomSyncs()
        }
        nsView.currentEntry = currentEntry
        nsView.baseCGImage = baseCGImage
        nsView.scrollBehavior = scrollBehavior
        nsView.defaultOpenZoomMode = defaultOpenZoomMode
        nsView.actualSizeBasis = actualSizeBasis
        nsView.isEditingSession = isEditingSession
        nsView.isLiveTextOCREnabled = isLiveTextOCREnabled
        nsView.liveTextAnalysis = liveTextAnalysis
        nsView.ocrExtractedText = ocrExtractedText
        nsView.ocrTextBoxes = ocrTextBoxes
        nsView.isCurrentFavorite = isCurrentFavorite
        nsView.hasFileURL = hasFileURL
        nsView.isAutoEnhanced = isAutoEnhanced
        nsView.annotations = annotations
        nsView.isAnnotationMode = isAnnotationMode
        nsView.isAdvancedEditMode = isAdvancedEditMode
        nsView.isCollageMode = isCollageMode
        if !nsView.isActivelyEditingCollageItem {
            nsView.collageItems = collageItems
        }
        nsView.collageCanvasSize = collageCanvasSize
        nsView.isCollageSnapEnabled = isCollageSnapEnabled
        nsView.selectedCollageImageID = selectedCollageImageID
        nsView.isEditingInlineText = isEditingInlineText
        nsView.editingTextExistingID = editingTextExistingID
        nsView.activeTool = activeTool
        nsView.annotationColor = annotationColor
        nsView.annotationLineWidthRatio = annotationLineWidthRatio
        nsView.annotationLineStyle = annotationLineStyle
        nsView.annotationFillShape = annotationFillShape
        nsView.annotationOpacity = annotationOpacity
        nsView.rectangleCornerRadiusRatio = rectangleCornerRadiusRatio
        nsView.watermarkText = watermarkText
        nsView.watermarkStyle = watermarkStyle
        nsView.watermarkFontName = watermarkFontName
        nsView.watermarkSizeRatio = watermarkSizeRatio
        nsView.watermarkRotationDegrees = watermarkRotationDegrees
        nsView.watermarkOpacity = watermarkOpacity
        nsView.watermarkDensity = watermarkDensity
        nsView.spotlightDarkness = spotlightDarkness
        nsView.spotlightCornerRadiusRatio = spotlightCornerRadiusRatio
        nsView.mosaicStyle = mosaicStyle
        nsView.mosaicPixelScaleRatio = mosaicPixelScaleRatio
        nsView.isPenEraserActive = isPenEraserActive
        nsView.eraserMode = eraserMode
        nsView.eraserWidthRatio = eraserWidthRatio
        nsView.freeRotationDegrees = freeRotationDegrees
        nsView.cropAspectPreset = cropAspectPreset
        nsView.isCropAspectPortrait = isCropAspectPortrait
        nsView.activeSamplerMode = activeSamplerMode
        nsView.selectedAnnotationID = selectedAnnotationID
        if !nsView.isActivelyDraggingCrop {
            nsView.draftCropRect = draftCropRect
        }

        if (modeChanged && !isAnnotationMode) || advancedModeChanged {
            nsView.clearHoverState()
        }
        if toolChanged || modeChanged || entryChanged || advancedModeChanged {
            nsView.cancelPendingCurveCreation()
        }

        let explicitZoomTriggered = context.coordinator.lastExplicitZoomToken != zoomExplicitRequestToken

        if context.coordinator.lastFitToken != fitRequestToken {
            context.coordinator.lastFitToken = fitRequestToken
            context.coordinator.lastActualSizeToken = actualSizeRequestToken
            context.coordinator.lastExplicitZoomToken = zoomExplicitRequestToken
            context.coordinator.pendingZoomEchoes.removeAll()
            nsView.fitToWindow()
        } else if context.coordinator.lastActualSizeToken != actualSizeRequestToken {
            context.coordinator.lastActualSizeToken = actualSizeRequestToken
            context.coordinator.lastExplicitZoomToken = zoomExplicitRequestToken
            context.coordinator.pendingZoomEchoes.removeAll()
            nsView.zoomToActualSize()
        } else if explicitZoomTriggered {
            // 用户点击放大/缩小按钮或拖拽滑块的显式操作，强制立即执行，清空手势回声队列，绝不吞掉！
            context.coordinator.lastExplicitZoomToken = zoomExplicitRequestToken
            context.coordinator.pendingZoomEchoes.removeAll()
            context.coordinator.lastReceivedParentZoom = zoomScale
            context.coordinator.lastPublishedZoom = zoomScale
            nsView.invalidatePendingZoomSyncs()
            nsView.setZoomScale(zoomScale, anchorInView: nil)
        } else if entryChanged || openZoomSettingsChanged {
            nsView.applyDefaultOpenZoomMode()
        } else if parentZoomChanged {
            if context.coordinator.consumeIfInFlightEcho(zoomScale) {
                // 忽略自己刚刚异步写回 SwiftUI 的旧缩放回声，防止覆盖更新的手势缩放
            } else if abs(zoomScale - context.coordinator.lastPublishedZoom) > 0.002,
                      abs(nsView.zoomScale - zoomScale) > 0.002 {
                nsView.setZoomScale(zoomScale, anchorInView: nil)
            }
        }

        nsView.needsDisplay = true
        if !isUserDraggingZoomSlider {
            nsView.syncDisplayRectBinding()
            nsView.syncLiveTextOverlay()
        } else if wasDraggingZoom != isUserDraggingZoomSlider {
            nsView.liveTextOverlayView?.frame = nsView.imageDisplayRect()
        }
        if wasDraggingZoom && !isUserDraggingZoomSlider {
            nsView.needsDisplay = true
        }
        if modeChanged || advancedModeChanged || toolChanged || samplerChanged {
            nsView.updateCursorAtCurrentMouse()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator {
        var parent: InteractiveCanvasView
        var lastEntryID: String?
        var lastFitToken: Int
        var lastActualSizeToken: Int
        var lastPublishedZoom: CGFloat
        var lastPublishedFitScale: CGFloat
        var lastReceivedParentZoom: CGFloat
        var lastExplicitZoomToken: UInt64 = 0
        var lastPublishedDisplayRect: CGRect = .zero
        var pendingZoomEchoes: [CGFloat] = []

        func consumeIfInFlightEcho(_ value: CGFloat) -> Bool {
            if let idx = pendingZoomEchoes.firstIndex(where: { abs($0 - value) <= 0.002 }) {
                pendingZoomEchoes.remove(at: idx)
                return true
            }
            return false
        }

        init(parent: InteractiveCanvasView) {
            self.parent = parent
            self.lastFitToken = parent.fitRequestToken
            self.lastActualSizeToken = parent.actualSizeRequestToken
            self.lastPublishedZoom = parent.zoomScale
            self.lastPublishedFitScale = parent.fitRequestScale
            self.lastReceivedParentZoom = parent.zoomScale
        }
    }
}

final class CanvasNSView: NSView {
    private enum CropHandle {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, inside
    }

    weak var coordinator: InteractiveCanvasView.Coordinator?

    private struct MosaicCacheKey: Hashable {
        let style: MosaicStyle
        let scaleBucket: Int
    }

    var baseCGImage: CGImage? {
        didSet {
            if baseCGImage !== oldValue {
                pixelatedCacheSource = nil
                mosaicCacheByKey.removeAll()
                if baseCGImage != nil && hasInitialFit {
                    recomputeFittedScaleOnly()
                }
            }
            if baseCGImage == nil {
                hasInitialFit = false
            }
        }
    }

    var currentEntry: PhotoEntry?
    var scrollBehavior: CanvasScrollBehavior = .zoom
    var defaultOpenZoomMode: ImageOpenZoomMode = .fitToWindow
    var actualSizeBasis: ActualSizeScaleBasis = .physicalPixel
    var isEditingSession: Bool = false
    var isUserDraggingZoomSlider: Bool = false
    var isLiveTextOCREnabled: Bool = false
    var liveTextAnalysis: ImageAnalysis?
    var ocrExtractedText: String = ""
    var ocrTextBoxes: [CGRect] = []
    var isCurrentFavorite: Bool = false
    var hasFileURL: Bool = false
    var isAutoEnhanced: Bool = false
    fileprivate var liveTextOverlayView: ImageAnalysisOverlayView?
    var annotations: [AnnotationItem] = []
    var isAnnotationMode: Bool = false
    var isAdvancedEditMode: Bool = false
    var isCollageMode: Bool = false
    var collageItems: [CollageImageItem] = []
    var collageCanvasSize: CGSize = .zero
    var isCollageSnapEnabled: Bool = true
    var selectedCollageImageID: UUID? = nil
    var isEditingInlineText: Bool = false
    var editingTextExistingID: UUID?
    var activeTool: AnnotationTool = .arrow
    var annotationColor: RGBAColor = RGBAColor.defaultBlue
    var annotationLineWidthRatio: CGFloat = 0.0055
    var annotationLineStyle: AnnotationLineStyle = .solid
    var annotationFillShape: Bool = false
    var annotationOpacity: CGFloat = 1.0
    var rectangleCornerRadiusRatio: CGFloat = 0.0
    var watermarkText: String = "Plane"
    var watermarkStyle: WatermarkStyle = .tiled
    var watermarkFontName: String = "PingFang SC"
    var watermarkSizeRatio: CGFloat = 0.036
    var watermarkRotationDegrees: Double = -28.0
    var watermarkOpacity: CGFloat = 0.35
    var watermarkDensity: CGFloat = 1.0
    var spotlightDarkness: CGFloat = 0.58
    var spotlightCornerRadiusRatio: CGFloat = 0.08
    var mosaicStyle: MosaicStyle = .pixellate
    var mosaicPixelScaleRatio: CGFloat = 0.024
    var isPenEraserActive: Bool = false
    var eraserMode: EraserMode = .pixel
    var eraserWidthRatio: CGFloat = 0.009
    var freeRotationDegrees: Double = 0.0
    var cropAspectPreset: CropAspectPreset = .free
    var isCropAspectPortrait: Bool = false
    var activeSamplerMode: CanvasSamplerMode?
    var selectedAnnotationID: UUID?
    var draftCropRect: CGRect = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84)
    var pendingFitOnNextLayout: Bool = false
    var isActivelyDraggingCrop: Bool { activeCropHandle != nil }

    private var pixelatedCacheSource: CGImage?
    private var mosaicCacheByKey: [MosaicCacheKey: CGImage] = [:]

    private var switchScrollAccumulator: CGFloat = 0
    private var lastSwitchTime: TimeInterval = 0

    private(set) var zoomScale: CGFloat = 1.0
    private(set) var fittedScale: CGFloat = 1.0
    private var zoomSyncGeneration: UInt64 = 0
    private var isFilledByDoubleClick: Bool = false
    private var panOffset: CGPoint = .zero
    private var hasInitialFit = false
    private var dragLastView: CGPoint?
    private var lastBoundsSize: CGSize = .zero

    // 悬停与交互临时状态
    private var trackingArea: NSTrackingArea?
    private var hoveredAnnotationID: UUID?
    private var isHoveringDeleteBadge: Bool = false

    // 预生成 8 个象限的高清 Retina 双箭头旋转光标（独立 CGContext @1x/@2x/@4x 绘制，杜绝 NSGraphicsContext 双重缩放与裁切丢失）
    private static let rotateCursors: [NSCursor] = (0..<8).map { octant in
        makeCurvedRotateCursor(angleRadians: CGFloat(octant) * (.pi / 4.0))
    }

    private static func makeCurvedRotateCursor(angleRadians: CGFloat) -> NSCursor {
        let ptSize: CGFloat = 24.0
        let image = NSImage(size: NSSize(width: ptSize, height: ptSize))
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        for scale in [1, 2, 4] {
            let pxSize = Int(ptSize) * scale
            guard let ctx = CGContext(
                data: nil,
                width: pxSize,
                height: pxSize,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { continue }

            ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            ctx.setShouldAntialias(true)
            ctx.setAllowsAntialiasing(true)

            // 中心置于 (12, 12)，围绕 8 个方位平稳旋转，整体完整落在 24×24pt 画布内
            ctx.translateBy(x: ptSize * 0.5, y: ptSize * 0.5)
            ctx.rotate(by: -angleRadians)

            let arcCenter = CGPoint(x: -4.2, y: 0)
            let radius: CGFloat = 7.4
            let halfSweep: CGFloat = 45.0 * .pi / 180.0

            let arcPath = CGMutablePath()
            arcPath.addArc(
                center: arcCenter,
                radius: radius,
                startAngle: -halfSweep,
                endAngle: halfSweep,
                clockwise: false
            )

            func arrowHeadPath(at phi: CGFloat, forwardSign: CGFloat) -> CGPath {
                let base = CGPoint(
                    x: arcCenter.x + radius * cos(phi),
                    y: arcCenter.y + radius * sin(phi)
                )
                let tangent = CGPoint(x: -sin(phi) * forwardSign, y: cos(phi) * forwardSign)
                let radial = CGPoint(x: cos(phi), y: sin(phi))
                let tip = CGPoint(x: base.x + tangent.x * 3.3, y: base.y + tangent.y * 3.3)
                let leftWing = CGPoint(
                    x: base.x - tangent.x * 0.2 + radial.x * 2.45,
                    y: base.y - tangent.y * 0.2 + radial.y * 2.45
                )
                let rightWing = CGPoint(
                    x: base.x - tangent.x * 0.2 - radial.x * 2.45,
                    y: base.y - tangent.y * 0.2 - radial.y * 2.45
                )
                let tri = CGMutablePath()
                tri.move(to: tip)
                tri.addLine(to: leftWing)
                tri.addLine(to: rightWing)
                tri.closeSubpath()
                return tri
            }

            let topHead = arrowHeadPath(at: halfSweep, forwardSign: 1.0)
            let bottomHead = arrowHeadPath(at: -halfSweep, forwardSign: -1.0)

            // Pass 1: macOS 光标标准投射阴影 + 纯白描边
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -0.9),
                blur: 1.2,
                color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
            )
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.setLineCap(.butt)
            ctx.setLineJoin(.round)

            ctx.setLineWidth(3.7)
            ctx.addPath(arcPath)
            ctx.strokePath()

            ctx.setLineWidth(2.2)
            for head in [topHead, bottomHead] {
                ctx.addPath(head)
                ctx.drawPath(using: .fillStroke)
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()

            // Pass 2: 锐利纯黑主体（弧线 + 双实心箭头）
            ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            ctx.setLineCap(.butt)
            ctx.setLineJoin(.miter)
            ctx.setLineWidth(1.5)
            ctx.addPath(arcPath)
            ctx.strokePath()

            for head in [topHead, bottomHead] {
                ctx.addPath(head)
                ctx.fillPath()
            }

            if let cgImg = ctx.makeImage() {
                let rep = NSBitmapImageRep(cgImage: cgImg)
                rep.size = NSSize(width: ptSize, height: ptSize)
                image.addRepresentation(rep)
            }
        }

        return NSCursor(image: image, hotSpot: NSPoint(x: ptSize * 0.5, y: ptSize * 0.5))
    }

    private static func rotateCursor(at local: CGPoint, center: CGPoint) -> NSCursor {
        let dx = local.x - center.x
        let dy = local.y - center.y
        if hypot(dx, dy) < 12 {
            return rotateCursors[1]
        }
        var angle = atan2(dy, dx)
        if angle < 0 { angle += 2.0 * .pi }
        let octant = Int((angle + .pi / 8.0) / (.pi / 4.0)) % 8
        return rotateCursors[octant]
    }

    private enum CurveCreationPhase {
        case draggingChord(start: CGPoint, currentEnd: CGPoint)
        case adjustingBend(start: CGPoint, end: CGPoint, bendPoint: CGPoint)
    }

    private enum EndpointEditHandle: Equatable {
        case start
        case bend
        case end
    }

    private enum ShapeResizeHandle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        var isCorner: Bool {
            switch self {
            case .topLeft, .topRight, .bottomRight, .bottomLeft: return true
            case .top, .right, .bottom, .left: return false
            }
        }

        /// Flipped view-coordinate outward normal angle in degrees (0=right, 90=down, 180=left, 270=up)
        var baseOutwardDegrees: Double {
            switch self {
            case .right: return 0
            case .bottomRight: return 45
            case .bottom: return 90
            case .bottomLeft: return 135
            case .left: return 180
            case .topLeft: return 225
            case .top: return 270
            case .topRight: return 315
            }
        }
    }

    private enum ShapeEditAction {
        case resize(ShapeResizeHandle)
        case rotate(centerView: CGPoint, startMouseAngle: Double, initialDegrees: Double)

        var isRotate: Bool {
            if case .rotate = self { return true }
            return false
        }
    }

    private var curvePhase: CurveCreationPhase?
    private var hoveredEndpointHandle: EndpointEditHandle?
    private var hoveredShapeHandle: ShapeResizeHandle?
    private var isHoveringShapeRotateZone: Bool = false
    private var activeEndpointEdit: (itemID: UUID, handle: EndpointEditHandle, original: AnnotationItem, pushedUndo: Bool)?
    private var activeShapeEdit: (itemID: UUID, action: ShapeEditAction, original: AnnotationItem, pushedUndo: Bool)?
    private var lastHoverViewPoint: CGPoint = .zero

    private var interactiveOverlayItems: [AnnotationItem] {
        var result: [AnnotationItem] = []
        if let selID = selectedAnnotationID,
           selID != editingTextExistingID,
           let item = annotations.first(where: { $0.id == selID && $0.supportsHoverBoxAndDelete }) {
            result.append(item)
        }
        if let hovID = hoveredAnnotationID,
           hovID != selectedAnnotationID,
           hovID != editingTextExistingID,
           let item = annotations.first(where: { $0.id == hovID && $0.supportsHoverBoxAndDelete }) {
            result.append(item)
        }
        return result
    }

    private var isFreehandDrawingOrErasingTool: Bool {
        activeTool == .pen || activeTool == .pencil || activeTool == .mosaic || activeTool == .eraser
    }

    private func isFullCanvasWatermark(_ item: AnnotationItem) -> Bool {
        if case .watermark(_, _, let style, _, _, _, _) = item.kind {
            return style != .single
        }
        return false
    }

    private func itemMatchesHoverPoint(_ item: AnnotationItem, local: CGPoint, norm: CGPoint, drawRect: CGRect) -> Bool {
        guard item.id != editingTextExistingID, item.supportsHoverBoxAndDelete else { return false }
        if isFullCanvasWatermark(item) {
            return activeTool == .select || activeTool == .watermark
        }
        if case .text = item.kind {
            return AnnotationRenderer.annotationViewBox(for: item, in: drawRect).contains(local)
        }
        if hitTestEndpointHandle(at: local, for: item, in: drawRect) != nil {
            return true
        }
        if item.isResizableRotatableShape {
            let box = AnnotationRenderer.annotationViewBox(for: item, in: drawRect)
            if isPointInsideShapeOrBorder(local, item: item, box: box) {
                return true
            }
        }
        let imageAspect = drawRect.width / max(1.0, drawRect.height)
        return item.hitTest(normalizedPoint: norm, tolerance: 0.028, imageAspect: imageAspect)
    }

    private var isDraggingImagePan: Bool = false
    private var activeCollageDrag: (itemID: UUID, originalFrame: CGRect, startMouseView: CGPoint, pushedUndo: Bool)?
    private var activeCollageResize: (itemID: UUID, corner: ShapeResizeHandle, originalFrame: CGRect, pushedUndo: Bool)?
    private var activeCollageSnapGuides: [CollageSnapGuide] = []
    var isActivelyEditingCollageItem: Bool { activeCollageDrag != nil || activeCollageResize != nil }

    private var activeDraftAnnotation: AnnotationItem?
    private var dragStartNormalized: CGPoint?
    private var movingAnnotationOriginal: AnnotationItem?
    private var hasPushedMoveUndo: Bool = false
    private var isDraggingStrokeEraser: Bool = false
    private var activeCropHandle: CropHandle?
    private var cropDragInitialRect: CGRect = .zero
    private var isDraggingFreeRotate: Bool = false
    private var rotateDragStartAngle: Double = 0
    private var rotateDragStartDegrees: Double = 0
    private var hasPushedRotateUndo: Bool = false
    private var pendingExternalPhotoDragEvent: NSEvent?
    private var pendingExternalPhotoDragStart: CGPoint?
    private var activeFilePromiseDelegate: PlanePhotoFilePromiseDelegate?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool {
        if isAnnotationMode || isEditingSession || activeSamplerMode != nil { return false }
        return !isFilledByDoubleClick && zoomScale <= fittedScale * 1.01
    }

    /// 与系统「照片」App 一致：点击图片主体区域时禁止拖窗，允许将照片直接拖出到桌面/访达/其他 App；点击图片外空白区域及顶部标题栏仍可拖动主窗口
    func shouldBlockWindowDrag(atWindowPoint winPt: NSPoint) -> Bool {
        if isAnnotationMode || isEditingSession || activeSamplerMode != nil { return true }
        if isFilledByDoubleClick || zoomScale > fittedScale * 1.01 { return true }
        let local = convert(winPt, from: nil)
        if local.y < 56 { return false }
        let drawRect = imageDisplayRect()
        if baseCGImage != nil && drawRect.contains(local) {
            return true
        }
        return false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let win = window else { return }
        DispatchQueue.main.async { [weak self, weak win] in
            guard let self, let win, self.window === win else { return }
            if !(win.firstResponder is NSText) {
                win.makeFirstResponder(self)
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func clearHoverState() {
        hoveredAnnotationID = nil
        hoveredEndpointHandle = nil
        hoveredShapeHandle = nil
        isHoveringShapeRotateZone = false
        isHoveringDeleteBadge = false
        NSCursor.arrow.set()
        needsDisplay = true
    }

    func cancelPendingCurveCreation() {
        if curvePhase != nil || activeEndpointEdit != nil {
            curvePhase = nil
            activeEndpointEdit = nil
            hoveredEndpointHandle = nil
            needsDisplay = true
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        desiredCursor(at: local).set()
    }

    func updateCursorAtCurrentMouse() {
        guard let win = window else { return }
        let local = convert(win.mouseLocationOutsideOfEventStream, from: nil)
        if bounds.contains(local) {
            desiredCursor(at: local).set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func isPointNearOCRText(_ local: CGPoint, drawRect: CGRect, padding: CGFloat) -> Bool {
        guard drawRect.width > 1, drawRect.height > 1 else { return false }
        for box in ocrTextBoxes {
            let rect = CGRect(
                x: drawRect.minX + box.minX * drawRect.width,
                y: drawRect.minY + box.minY * drawRect.height,
                width: box.width * drawRect.width,
                height: box.height * drawRect.height
            ).insetBy(dx: -padding, dy: -padding)
            if rect.contains(local) {
                return true
            }
        }
        return false
    }

    private func isHoveringOCRTextArea(_ local: CGPoint, drawRect: CGRect, padding: CGFloat = 6) -> Bool {
        guard isLiveTextOCREnabled, !isAnnotationMode else { return false }
        if isPointNearOCRText(local, drawRect: drawRect, padding: padding) {
            return true
        }
        if let overlay = liveTextOverlayView, !overlay.isHidden, overlay.frame.contains(local) {
            let ptInOverlay = overlay.convert(local, from: self)
            return overlay.hasInteractiveItem(at: ptInOverlay)
        }
        return false
    }

    private func desiredCursor(at local: CGPoint) -> NSCursor {
        let drawRect = imageDisplayRect()
        if activeSamplerMode != nil {
            return drawRect.contains(local) ? .crosshair : .arrow
        }
        guard isAnnotationMode else {
            if isAdvancedEditMode && drawRect.contains(local) {
                return isDraggingImagePan ? .closedHand : .openHand
            }
            if isHoveringOCRTextArea(local, drawRect: drawRect, padding: 6) {
                return .iBeam
            }
            return .arrow
        }

        if isDraggingImagePan || activeCollageDrag != nil {
            return .closedHand
        }
        if let resize = activeCollageResize {
            return resizeCursor(for: resize.corner, degrees: 0)
        }

        if activeTool == .crop {
            func cursorForCropHandle(_ handle: CropHandle) -> NSCursor {
                switch handle {
                case .topLeft:
                    return NSCursor.frameResize(position: .topLeft, directions: .all)
                case .topRight:
                    return NSCursor.frameResize(position: .topRight, directions: .all)
                case .bottomLeft:
                    return NSCursor.frameResize(position: .bottomLeft, directions: .all)
                case .bottomRight:
                    return NSCursor.frameResize(position: .bottomRight, directions: .all)
                case .left, .right:
                    return .resizeLeftRight
                case .top, .bottom:
                    return .resizeUpDown
                case .inside:
                    return .openHand
                }
            }
            if let handle = activeCropHandle {
                return cursorForCropHandle(handle)
            }
            if isDraggingFreeRotate {
                return Self.rotateCursor(at: local, center: CGPoint(x: drawRect.midX, y: drawRect.midY))
            }
            // 仅在图片显示区域内显示裁剪/旋转光标，避免在图片外空白区域及全屏触发
            guard drawRect.contains(local) else {
                return .arrow
            }
            if let handle = hitTestCropCornerOrLine(atViewPoint: local, drawRect: drawRect) {
                return cursorForCropHandle(handle)
            }
            return Self.rotateCursor(at: local, center: CGPoint(x: drawRect.midX, y: drawRect.midY))
        }

        if let edit = activeShapeEdit {
            switch edit.action {
            case .resize(let handle):
                return resizeCursor(for: handle, degrees: edit.original.effectiveShapeRotationDegrees)
            case .rotate(let centerView, _, _):
                return Self.rotateCursor(at: local, center: centerView)
            }
        }

        if movingAnnotationOriginal != nil || activeEndpointEdit != nil {
            return .closedHand
        }

        if curvePhase != nil {
            return .crosshair
        }

        if hoveredEndpointHandle != nil {
            return .openHand
        }

        for item in interactiveOverlayItems {
            let isSelected = (item.id == selectedAnnotationID)
            let box = AnnotationRenderer.annotationViewBox(for: item, in: drawRect)
            if hitTestEndpointHandle(at: local, for: item, in: drawRect) != nil {
                return .openHand
            }
            let badge = deleteBadgeRect(for: item, box: box)
            if badge.insetBy(dx: -5, dy: -5).contains(local) {
                return .pointingHand
            }
            if let shapeAction = hitTestShapeAction(at: local, for: item, in: drawRect, isSelected: isSelected) {
                switch shapeAction {
                case .resize(let handle):
                    return resizeCursor(for: handle, degrees: item.effectiveShapeRotationDegrees)
                case .rotate(let centerView, _, _):
                    return Self.rotateCursor(at: local, center: centerView)
                }
            }
            if case .text = item.kind {
                if textInnerEditRect(for: box).contains(local) {
                    return .iBeam
                }
                if isPointOnTextDragBorder(local, box: box) {
                    return .openHand
                }
            } else if isPointNearShapeBorder(local, item: item, box: box) ||
                ((item.isImageOverlay || item.isStepNumber || (isSelected && item.isResizableRotatableShape)) &&
                 isPointInsideUnrotatedBox(local, item: item, box: box)) {
                return .openHand
            }
        }

        switch activeTool {
        case .text:
            return drawRect.contains(local) ? .iBeam : .arrow
        case .select:
            if isCollageMode {
                if let corner = hitTestSelectedCollageCorner(at: local, in: drawRect) {
                    return resizeCursor(for: corner, degrees: 0)
                }
                if hitTestCollageItem(at: local, in: drawRect) != nil {
                    return .openHand
                }
            }
            if isAdvancedEditMode && drawRect.contains(local) {
                return .openHand
            }
            return .arrow
        default:
            return drawRect.contains(local) ? .crosshair : .arrow
        }
    }

    // MARK: - Collage Mode Coordinate & Hit-Test Helpers

    private func collageViewRect(for itemFrame: CGRect, drawRect: CGRect) -> CGRect {
        guard collageCanvasSize.width > 0.5, collageCanvasSize.height > 0.5 else { return .zero }
        let sx = drawRect.width / collageCanvasSize.width
        let sy = drawRect.height / collageCanvasSize.height
        return CGRect(
            x: drawRect.minX + itemFrame.minX * sx,
            y: drawRect.minY + itemFrame.minY * sy,
            width: itemFrame.width * sx,
            height: itemFrame.height * sy
        )
    }

    private func collageCanvasPoint(fromView local: CGPoint, drawRect: CGRect) -> CGPoint {
        guard drawRect.width > 0.5, drawRect.height > 0.5 else { return .zero }
        let sx = collageCanvasSize.width / drawRect.width
        let sy = collageCanvasSize.height / drawRect.height
        return CGPoint(
            x: (local.x - drawRect.minX) * sx,
            y: (local.y - drawRect.minY) * sy
        )
    }

    private func hitTestSelectedCollageCorner(at local: CGPoint, in drawRect: CGRect) -> ShapeResizeHandle? {
        guard isCollageMode,
              let selID = selectedCollageImageID,
              let item = collageItems.first(where: { $0.id == selID }) else { return nil }
        let vr = collageViewRect(for: item.frame, drawRect: drawRect)
        let corners: [(ShapeResizeHandle, CGPoint)] = [
            (.topLeft, CGPoint(x: vr.minX, y: vr.minY)),
            (.topRight, CGPoint(x: vr.maxX, y: vr.minY)),
            (.bottomRight, CGPoint(x: vr.maxX, y: vr.maxY)),
            (.bottomLeft, CGPoint(x: vr.minX, y: vr.maxY))
        ]
        for (handle, pt) in corners {
            if hypot(local.x - pt.x, local.y - pt.y) <= 10.0 {
                return handle
            }
        }
        return nil
    }

    private func hitTestCollageItem(at local: CGPoint, in drawRect: CGRect) -> CollageImageItem? {
        guard isCollageMode else { return nil }
        return collageItems.last { item in
            collageViewRect(for: item.frame, drawRect: drawRect).contains(local)
        }
    }

    override func layout() {
        super.layout()
        guard baseCGImage != nil, bounds.width > 20, bounds.height > 20 else { return }

        if !hasInitialFit {
            hasInitialFit = true
            pendingFitOnNextLayout = false
            lastBoundsSize = bounds.size
            applyDefaultOpenZoomMode()
            return
        }

        if bounds.size != lastBoundsSize || pendingFitOnNextLayout {
            let wasAtFit = !isFilledByDoubleClick && abs(zoomScale - fittedScale) < 0.01
            let forceFit = pendingFitOnNextLayout
            pendingFitOnNextLayout = false
            lastBoundsSize = bounds.size
            if forceFit || wasAtFit {
                fitToWindow()
            } else if isFilledByDoubleClick {
                reapplyFilledAreaOnResize()
            } else {
                recomputeFittedScaleOnly()
                syncZoomBinding()
                syncDisplayRectBinding()
                needsDisplay = true
            }
        }
    }

    private var imagePixelSize: CGSize {
        guard let img = baseCGImage else { return .zero }
        return CGSize(width: img.width, height: img.height)
    }

    private func actualPixelScale() -> CGFloat {
        switch actualSizeBasis {
        case .physicalPixel:
            let backing = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            return 1.0 / max(1.0, backing)
        case .logicalPoint:
            return 1.0
        }
    }

    private func computeDefaultOpenScale(for size: CGSize) -> CGFloat {
        if !isEditingSession && defaultOpenZoomMode == .actualSize {
            return actualPixelScale()
        }
        return computeFitScale(for: size)
    }

    private func computeFitScale(for size: CGSize) -> CGFloat {
        let actualScale = actualPixelScale()
        guard size.width > 0, size.height > 0, bounds.width > 20, bounds.height > 20 else {
            return actualScale
        }
        let realW = size.width * actualScale
        let realH = size.height * actualScale

        if defaultOpenZoomMode == .fitFillSmallToo {
            let padX: CGFloat = bounds.width > 96 ? 48 : 0
            let padY: CGFloat = bounds.height > 96 ? 48 : 0
            let availW = max(20, bounds.width - padX)
            let availH = max(20, bounds.height - padY)
            let fillFit = min(availW / size.width, availH / size.height)
            return min(fillFit, max(actualScale * 4.0, 2.0))
        }

        // 默认（适应窗口，小图保持原尺寸不强制放大）：
        // 若图片真实尺寸宽高均 <= 当前内容区 bounds，直接以真实尺寸居中显示，不因安全边距强行压小
        if realW <= bounds.width && realH <= bounds.height {
            return actualScale
        }

        // 任一边大于窗口尺寸：以超出比例最多的一边等比缩放到带 24pt 安全边距的区域内，另一边按比例缩放
        let padX: CGFloat = bounds.width > 96 ? 48 : 0
        let padY: CGFloat = bounds.height > 96 ? 48 : 0
        let availW = max(20, bounds.width - padX)
        let availH = max(20, bounds.height - padY)
        let shrinkScale = min(availW / size.width, availH / size.height)
        return min(shrinkScale, actualScale)
    }

    private func computeAspectFillScale(for size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0, bounds.width > 20, bounds.height > 20 else { return 1.0 }
        return max(bounds.width / size.width, bounds.height / size.height)
    }

    private func recomputeFittedScaleOnly() {
        let size = imagePixelSize
        guard size.width > 0, size.height > 0 else { return }
        fittedScale = computeFitScale(for: size)
    }

    func imageDisplayRect() -> CGRect {
        let size = imagePixelSize
        guard size.width > 0, size.height > 0 else { return .zero }
        let drawW = size.width * zoomScale
        let drawH = size.height * zoomScale
        let originX = (bounds.width - drawW) / 2.0 + panOffset.x
        let originY = (bounds.height - drawH) / 2.0 + panOffset.y
        return CGRect(x: originX, y: originY, width: drawW, height: drawH)
    }

    func applyDefaultOpenZoomMode() {
        if !isEditingSession && defaultOpenZoomMode == .actualSize {
            zoomToActualSize()
        } else {
            fitToWindow()
        }
    }

    func fitToWindow() {
        let size = imagePixelSize
        guard size.width > 0, size.height > 0, bounds.width > 20, bounds.height > 20 else {
            pendingFitOnNextLayout = true
            return
        }
        hasInitialFit = true
        lastBoundsSize = bounds.size
        pendingFitOnNextLayout = false
        let scale = computeFitScale(for: size)
        fittedScale = scale
        zoomScale = scale
        isFilledByDoubleClick = false
        panOffset = .zero
        syncZoomBinding()
        syncDisplayRectBinding()
        needsDisplay = true
    }

    func zoomToFillArea() {
        let size = imagePixelSize
        guard size.width > 0, size.height > 0, bounds.width > 20, bounds.height > 20 else { return }
        recomputeFittedScaleOnly()
        let maxAllowed: CGFloat = 6.0
        let fillScale = min(maxAllowed, computeAspectFillScale(for: size))
        let targetScale = abs(fillScale - zoomScale) > 0.01 ? fillScale : min(maxAllowed, zoomScale * 1.8)
        zoomScale = targetScale
        isFilledByDoubleClick = true
        panOffset = .zero
        syncZoomBinding()
        syncDisplayRectBinding()
        needsDisplay = true
    }

    private func reapplyFilledAreaOnResize() {
        let size = imagePixelSize
        guard size.width > 0, size.height > 0, bounds.width > 20, bounds.height > 20 else { return }
        recomputeFittedScaleOnly()
        let maxAllowed: CGFloat = 6.0
        zoomScale = min(maxAllowed, computeAspectFillScale(for: size))
        panOffset = .zero
        syncZoomBinding()
        syncDisplayRectBinding()
        needsDisplay = true
    }

    func zoomToActualSize() {
        let size = imagePixelSize
        let actualScale = actualPixelScale()
        if size.width > 0, size.height > 0, bounds.width > 20, bounds.height > 20 {
            hasInitialFit = true
            lastBoundsSize = bounds.size
            pendingFitOnNextLayout = false
            fittedScale = computeFitScale(for: size)
        }
        zoomScale = actualScale
        isFilledByDoubleClick = false
        panOffset = .zero
        syncZoomBinding()
        syncDisplayRectBinding()
        needsDisplay = true
    }

    func setZoomScale(_ newScale: CGFloat, anchorInView: CGPoint?) {
        let minAllowed = max(0.005, min(fittedScale, max(0.04, min(fittedScale * 0.4, 0.2))))
        let maxAllowed: CGFloat = 6.0
        let clamped = min(max(newScale, minAllowed), maxAllowed)
        isFilledByDoubleClick = false

        let oldRect = imageDisplayRect()
        if clamped <= fittedScale * 1.01 {
            zoomScale = clamped
            panOffset = .zero
        } else if let anchor = anchorInView, oldRect.width > 0, oldRect.height > 0 {
            let relX = (anchor.x - oldRect.midX) / zoomScale
            let relY = (anchor.y - oldRect.midY) / zoomScale
            zoomScale = clamped
            let newMidX = anchor.x - relX * zoomScale
            let newMidY = anchor.y - relY * zoomScale
            panOffset = CGPoint(x: newMidX - bounds.width / 2.0, y: newMidY - bounds.height / 2.0)
        } else {
            zoomScale = clamped
        }
        if !isUserDraggingZoomSlider {
            syncZoomBinding()
            syncDisplayRectBinding()
        } else if let overlay = liveTextOverlayView, !overlay.isHidden {
            overlay.frame = imageDisplayRect()
        }
        needsDisplay = true
    }

    func invalidatePendingZoomSyncs() {
        zoomSyncGeneration &+= 1
    }

    private func syncZoomBinding() {
        let current = zoomScale
        let fit = fittedScale
        guard let coord = coordinator else { return }
        // 用户正在拖拽缩放滑块时，不要反向写入冲刷 SwiftUI 绑定的滑块值，保障极速丝滑
        if isUserDraggingZoomSlider || coord.parent.isUserDraggingZoomSlider { return }
        let changed = abs(current - coord.lastPublishedZoom) > 0.001 || abs(fit - coord.lastPublishedFitScale) > 0.001
        guard changed else { return }
        coord.lastPublishedZoom = current
        coord.lastPublishedFitScale = fit
        coord.pendingZoomEchoes.append(current)
        if coord.pendingZoomEchoes.count > 16 {
            coord.pendingZoomEchoes.removeFirst()
        }
        zoomSyncGeneration &+= 1
        let expectedGen = zoomSyncGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  !self.isUserDraggingZoomSlider,
                  self.zoomSyncGeneration == expectedGen else { return }
            self.coordinator?.parent.fitRequestScale = fit
            self.coordinator?.parent.zoomScale = current
        }
    }

    func syncDisplayRectBinding() {
        let rect = imageDisplayRect()
        liveTextOverlayView?.frame = rect
        liveTextOverlayView?.setContentsRectNeedsUpdate()
        guard let coord = coordinator else { return }
        if abs(rect.origin.x - coord.lastPublishedDisplayRect.origin.x) > 0.5 ||
            abs(rect.origin.y - coord.lastPublishedDisplayRect.origin.y) > 0.5 ||
            abs(rect.width - coord.lastPublishedDisplayRect.width) > 0.5 ||
            abs(rect.height - coord.lastPublishedDisplayRect.height) > 0.5 {
            coord.lastPublishedDisplayRect = rect
            DispatchQueue.main.async { [weak self] in
                self?.coordinator?.parent.imageDisplayRectInView = rect
            }
        }
    }

    private func ensureMosaicImage(for cgImage: CGImage, scaleRatio: CGFloat, style: MosaicStyle) -> CGImage? {
        if pixelatedCacheSource !== cgImage {
            pixelatedCacheSource = cgImage
            mosaicCacheByKey.removeAll()
        }
        let key = MosaicCacheKey(style: style, scaleBucket: Int((scaleRatio * 1000).rounded()))
        if let cached = mosaicCacheByKey[key] {
            return cached
        }
        if let generated = ImagePipelineRenderer.shared.createMosaicCGImage(
            from: cgImage,
            pixelScaleRatio: scaleRatio,
            style: style
        ) {
            mosaicCacheByKey[key] = generated
            return generated
        }
        return nil
    }

    private func normalizedPoint(fromView point: CGPoint, clamped: Bool = true) -> CGPoint? {
        let rect = imageDisplayRect()
        guard rect.width > 1, rect.height > 1 else { return nil }
        var nx = (point.x - rect.origin.x) / rect.width
        var ny = (point.y - rect.origin.y) / rect.height
        if clamped {
            nx = max(0, min(1, nx))
            ny = max(0, min(1, ny))
        }
        return CGPoint(x: nx, y: ny)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cgImage = baseCGImage, let ctx = NSGraphicsContext.current?.cgContext else {
            return
        }

        ctx.saveGState()
        ctx.clip(to: bounds)

        let drawRect = imageDisplayRect()

        let corner: CGFloat = isFilledByDoubleClick ? 0 : 6
        let clipPath = CGPath(roundedRect: drawRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

        // 柔和悬浮阴影（拖拽缩放滑块时跳过重度模糊阴影以保证 120fps 极速跟手，松手立即恢复高清阴影）
        if !isUserDraggingZoomSlider {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -8),
                blur: 28,
                color: NSColor.black.withAlphaComponent(0.38).cgColor
            )
            ctx.addPath(clipPath)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.01).cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }

        // 拼图拖拽/缩放时：清空底图区域并实时绘制所有拼图图层（在非裁切区可拖出原画布边界自动扩展，避免旧合成图残影并保持标注在拼图上方）
        if isCollageMode && isActivelyEditingCollageItem {
            ctx.saveGState()
            ctx.addPath(clipPath)
            ctx.clip()
            ctx.clear(drawRect)
            ctx.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(0.28).cgColor)
            ctx.fill(drawRect)
            ctx.restoreGState()

            for item in collageItems {
                let vr = collageViewRect(for: item.frame, drawRect: drawRect)
                ctx.saveGState()
                ctx.translateBy(x: vr.origin.x, y: vr.origin.y + vr.height)
                ctx.scaleBy(x: 1, y: -1)
                ctx.interpolationQuality = .medium
                ctx.draw(item.cgImage, in: CGRect(origin: .zero, size: vr.size))
                ctx.restoreGState()
            }
        }

        // 绘制图像本体 + 独立透明层标注（保证像素橡皮擦不会挖空底图）
        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()

        if !(isCollageMode && isActivelyEditingCollageItem) {
            ctx.saveGState()
            ctx.translateBy(x: drawRect.origin.x, y: drawRect.origin.y + drawRect.height)
            ctx.scaleBy(x: 1, y: -1)
            if isUserDraggingZoomSlider {
                ctx.interpolationQuality = zoomScale > 2.5 ? .none : .low
            } else {
                ctx.interpolationQuality = zoomScale > 2.5 ? .none : .high
            }
            ctx.draw(cgImage, in: CGRect(origin: .zero, size: drawRect.size))
            ctx.restoreGState()
        }

        // 底层图像遮罩层：先绘制马赛克（使像素橡皮擦不会误擦马赛克，马赛克仅支持撤销）
        for item in annotations {
            if case .mosaic(_, _, let scaleRatio, let style) = item.kind {
                let pixImage = ensureMosaicImage(for: cgImage, scaleRatio: scaleRatio, style: style)
                AnnotationRenderer.draw(
                    item: item,
                    in: ctx,
                    imageDrawRect: drawRect,
                    pixelatedCGImage: pixImage,
                    isSelected: false
                )
            }
        }
        if let draft = activeDraftAnnotation, case .mosaic(_, _, let scaleRatio, let style) = draft.kind {
            let pixImage = ensureMosaicImage(for: cgImage, scaleRatio: scaleRatio, style: style)
            AnnotationRenderer.draw(
                item: draft,
                in: ctx,
                imageDrawRect: drawRect,
                pixelatedCGImage: pixImage,
                isSelected: false
            )
        }

        // 2. 独立笔迹透明层：仅在存在画笔/像素橡皮擦笔迹时才开启离屏透明层，避免普通看图缩放产生多余离屏合成开销
        let hasInkLayerItems = annotations.contains(where: { $0.participatesInInkLayer }) || (activeDraftAnnotation?.participatesInInkLayer == true)
        if hasInkLayerItems {
            ctx.beginTransparencyLayer(in: drawRect, auxiliaryInfo: nil)
            for item in annotations where item.participatesInInkLayer {
                AnnotationRenderer.draw(
                    item: item,
                    in: ctx,
                    imageDrawRect: drawRect,
                    pixelatedCGImage: nil,
                    isSelected: false
                )
            }
            if let draft = activeDraftAnnotation, draft.participatesInInkLayer {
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

        // 2.5 聚光灯统一暗幕层（多个聚光区均保持原图高亮，不叠加变暗）
        var spotlightItems = annotations.filter { $0.isSpotlight }
        if let draft = activeDraftAnnotation, draft.isSpotlight {
            spotlightItems.append(draft)
        }
        AnnotationRenderer.drawSpotlightVeil(
            items: spotlightItems,
            in: ctx,
            imageDrawRect: drawRect
        )

        // 3. 矢量线条、图形、水印与文本层（正在内联二次编辑的原文本框在此隐藏，避免透过液态玻璃看到背后原字）
        for item in annotations {
            if case .mosaic = item.kind { continue }
            if case .spotlight = item.kind { continue }
            if item.participatesInInkLayer { continue }
            if item.id == editingTextExistingID { continue }
            AnnotationRenderer.draw(
                item: item,
                in: ctx,
                imageDrawRect: drawRect,
                pixelatedCGImage: nil,
                isSelected: false
            )
        }
        if let draft = activeDraftAnnotation {
            if case .mosaic = draft.kind {
                // 已在底层马赛克阶段绘制
            } else if case .spotlight = draft.kind {
                // 已在聚光灯暗幕层绘制
            } else if !draft.participatesInInkLayer {
                AnnotationRenderer.draw(
                    item: draft,
                    in: ctx,
                    imageDrawRect: drawRect,
                    pixelatedCGImage: nil,
                    isSelected: false
                )
            }
        }

        if isAnnotationMode && activeTool == .crop {
            drawCropOverlay(in: ctx, drawRect: drawRect)
        }

        // Apple 原生实况文本风格高亮：背景柔和压暗，已识别文字区域保持 100% 原始亮度并辅以细微高光描边
        if isLiveTextOCREnabled, !isAnnotationMode, !ocrTextBoxes.isEmpty {
            drawLiveTextHighlightMask(in: ctx, drawRect: drawRect)
        }

        ctx.restoreGState()

        // 拼图模式：选中框 + 角点手柄 + 吸附参考线（实时图层已在标注层之前清空底图后绘制）
        if isCollageMode {
            if isAnnotationMode && activeTool == .select,
               let selID = selectedCollageImageID,
               let selItem = collageItems.first(where: { $0.id == selID }) {
                let vr = collageViewRect(for: selItem.frame, drawRect: drawRect)
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                ctx.setLineWidth(2.2)
                ctx.stroke(vr)
                ctx.restoreGState()

                let corners = [
                    CGPoint(x: vr.minX, y: vr.minY),
                    CGPoint(x: vr.maxX, y: vr.minY),
                    CGPoint(x: vr.maxX, y: vr.maxY),
                    CGPoint(x: vr.minX, y: vr.maxY)
                ]
                for pt in corners {
                    drawHandleDot(in: ctx, at: pt, borderColor: .controlAccentColor, radius: 5.0)
                }
            }

            // 磁吸对齐参考线（拖拽触发边缘吸附时亮起）
            if !activeCollageSnapGuides.isEmpty && collageCanvasSize.width > 1 && collageCanvasSize.height > 1 {
                let sx = drawRect.width / collageCanvasSize.width
                let sy = drawRect.height / collageCanvasSize.height
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.systemCyan.cgColor)
                ctx.setLineWidth(1.6)
                ctx.setLineDash(phase: 0, lengths: [5, 3])
                for guide in activeCollageSnapGuides {
                    let p1 = CGPoint(x: drawRect.minX + guide.start.x * sx, y: drawRect.minY + guide.start.y * sy)
                    let p2 = CGPoint(x: drawRect.minX + guide.end.x * sx, y: drawRect.minY + guide.end.y * sy)
                    ctx.move(to: p1)
                    ctx.addLine(to: p2)
                }
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        // 曲线两步交互草稿（先确定起终点，再移动弯曲弧度并点击确认）
        if isAnnotationMode, activeTool == .curve, let phase = curvePhase {
            drawCurveCreationPreview(in: ctx, phase: phase, drawRect: drawRect)
        }

        // 仅当悬停或已选中支持范围框的标注（不含画笔笔迹、马赛克与正在二次编辑的原文本框）时，显示虚线边框与删除按钮
        if isAnnotationMode && activeTool != .crop && activeDraftAnnotation == nil && curvePhase == nil {
            let itemsToRender: [AnnotationItem] = {
                var list: [AnnotationItem] = []
                if let hovID = hoveredAnnotationID,
                   hovID != selectedAnnotationID,
                   hovID != editingTextExistingID,
                   let hov = annotations.first(where: { $0.id == hovID && $0.supportsHoverBoxAndDelete }) {
                    list.append(hov)
                }
                if let selID = selectedAnnotationID,
                   selID != editingTextExistingID,
                   let sel = annotations.first(where: { $0.id == selID && $0.supportsHoverBoxAndDelete }) {
                    list.append(sel)
                }
                return list
            }()

            for item in itemsToRender {
                let isSelected = item.id == selectedAnnotationID
                let box = AnnotationRenderer.annotationViewBox(for: item, in: drawRect)
                let rotDeg = item.isResizableRotatableShape ? item.effectiveShapeRotationDegrees : 0.0
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(isSelected ? 1.0 : 0.85).cgColor)
                ctx.setLineWidth(isSelected ? 1.8 : 1.4)
                ctx.setLineDash(phase: 0, lengths: [5, 4])
                if abs(rotDeg) > 0.01 {
                    let center = CGPoint(x: box.midX, y: box.midY)
                    ctx.translateBy(x: center.x, y: center.y)
                    ctx.rotate(by: CGFloat(rotDeg * .pi / 180.0))
                    ctx.stroke(CGRect(x: -box.width * 0.5, y: -box.height * 0.5, width: box.width, height: box.height))
                } else {
                    ctx.stroke(box)
                }
                ctx.restoreGState()

                if let pts = lineEndpointsInView(for: item, in: drawRect) {
                    drawLineEndpointHandles(in: ctx, pts: pts, hoveredHandle: (hoveredAnnotationID == item.id || isSelected) ? hoveredEndpointHandle : nil)
                } else if isSelected && item.isResizableRotatableShape {
                    drawShapeResizeHandles(in: ctx, box: box, degrees: rotDeg)
                } else if item.isImageOverlay {
                    drawImageResizeHandles(in: ctx, box: box, degrees: rotDeg)
                }

                let badgeRect = deleteBadgeRect(for: item, box: box)
                let badgeHovered = isHoveringDeleteBadge && badgeRect.insetBy(dx: -5, dy: -5).contains(lastHoverViewPoint)
                AnnotationRenderer.drawDeleteBadge(in: ctx, badgeRect: badgeRect, isHovered: badgeHovered)
            }
        }

        // 裁剪或标注图形拖动旋转时显示实时角度气泡
        if isAnnotationMode, activeTool == .crop, isDraggingFreeRotate {
            drawRotationAnglePill(in: ctx, drawRect: drawRect, degrees: freeRotationDegrees)
        } else if isAnnotationMode,
                  let edit = activeShapeEdit,
                  edit.action.isRotate,
                  let liveItem = annotations.first(where: { $0.id == edit.itemID }) {
            drawRotationAnglePill(in: ctx, drawRect: drawRect, degrees: liveItem.effectiveShapeRotationDegrees)
        }

        ctx.restoreGState()
    }

    private func lineEndpointsInView(for item: AnnotationItem, in drawRect: CGRect) -> (start: CGPoint, bend: CGPoint?, end: CGPoint)? {
        func toView(_ norm: CGPoint) -> CGPoint {
            CGPoint(x: drawRect.origin.x + norm.x * drawRect.width, y: drawRect.origin.y + norm.y * drawRect.height)
        }
        switch item.kind {
        case .curve:
            if let pts = curveHandlesInView(for: item, in: drawRect) {
                return (pts.start, pts.bend, pts.end)
            }
            return nil
        case .arrow(let s, let e), .doubleArrow(let s, let e), .line(let s, let e):
            return (toView(s), nil, toView(e))
        default:
            return nil
        }
    }

    private func curveHandlesInView(for item: AnnotationItem, in drawRect: CGRect) -> (start: CGPoint, bend: CGPoint, end: CGPoint)? {
        guard case .curve(let start, let control, let end) = item.kind else { return nil }
        let bend = CGPoint(
            x: 0.25 * start.x + 0.5 * control.x + 0.25 * end.x,
            y: 0.25 * start.y + 0.5 * control.y + 0.25 * end.y
        )
        func toView(_ norm: CGPoint) -> CGPoint {
            CGPoint(x: drawRect.origin.x + norm.x * drawRect.width, y: drawRect.origin.y + norm.y * drawRect.height)
        }
        return (toView(start), toView(bend), toView(end))
    }

    private func hitTestEndpointHandle(at local: CGPoint, for item: AnnotationItem, in drawRect: CGRect) -> EndpointEditHandle? {
        guard let pts = lineEndpointsInView(for: item, in: drawRect) else { return nil }
        let hitRadius: CGFloat = 11.0
        if let bend = pts.bend, hypot(local.x - bend.x, local.y - bend.y) <= hitRadius { return .bend }
        if hypot(local.x - pts.start.x, local.y - pts.start.y) <= hitRadius { return .start }
        if hypot(local.x - pts.end.x, local.y - pts.end.y) <= hitRadius { return .end }
        return nil
    }

    private func drawHandleDot(in ctx: CGContext, at center: CGPoint, borderColor: NSColor, radius: CGFloat = 5.0) {
        let r = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 2.5, color: NSColor.black.withAlphaComponent(0.32).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: r)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: r)
        ctx.restoreGState()
    }

    private func drawLineEndpointHandles(
        in ctx: CGContext,
        pts: (start: CGPoint, bend: CGPoint?, end: CGPoint),
        hoveredHandle: EndpointEditHandle?
    ) {
        drawHandleDot(in: ctx, at: pts.start, borderColor: .controlAccentColor, radius: hoveredHandle == .start ? 6.0 : 4.8)
        drawHandleDot(in: ctx, at: pts.end, borderColor: .controlAccentColor, radius: hoveredHandle == .end ? 6.0 : 4.8)
        if let bend = pts.bend {
            drawHandleDot(in: ctx, at: bend, borderColor: .systemGreen, radius: hoveredHandle == .bend ? 6.5 : 5.5)
        }
    }

    private func rotatedPoint(_ pt: CGPoint, around center: CGPoint, degrees: Double) -> CGPoint {
        guard abs(degrees) > 0.001 else { return pt }
        let rad = CGFloat(degrees * .pi / 180.0)
        let cosT = cos(rad)
        let sinT = sin(rad)
        let dx = pt.x - center.x
        let dy = pt.y - center.y
        return CGPoint(
            x: center.x + dx * cosT - dy * sinT,
            y: center.y + dx * sinT + dy * cosT
        )
    }

    private func unrotatedPoint(_ pt: CGPoint, around center: CGPoint, degrees: Double) -> CGPoint {
        rotatedPoint(pt, around: center, degrees: -degrees)
    }

    private func deleteBadgeRect(for item: AnnotationItem, box: CGRect) -> CGRect {
        let base = AnnotationRenderer.deleteBadgeRect(forViewBox: box)
        let effDeg = item.effectiveShapeRotationDegrees
        let rawRect: CGRect
        if item.isResizableRotatableShape, abs(effDeg) > 0.01 {
            let center = CGPoint(x: box.midX, y: box.midY)
            let corners = [
                CGPoint(x: box.minX, y: box.minY),
                CGPoint(x: box.maxX, y: box.minY),
                CGPoint(x: box.maxX, y: box.maxY),
                CGPoint(x: box.minX, y: box.maxY)
            ].map { rotatedPoint($0, around: center, degrees: effDeg) }
            let upperRightMost = corners.max(by: { ($0.x - $0.y) < ($1.x - $1.y) }) ?? CGPoint(x: box.maxX, y: box.minY)
            rawRect = CGRect(
                x: upperRightMost.x + 4,
                y: upperRightMost.y - base.height - 4,
                width: base.width,
                height: base.height
            )
        } else {
            rawRect = base
        }
        let safeArea = bounds.insetBy(dx: 4, dy: 4)
        guard safeArea.width >= rawRect.width, safeArea.height >= rawRect.height else {
            return rawRect
        }
        let clampedX = min(max(safeArea.minX, rawRect.minX), safeArea.maxX - rawRect.width)
        let clampedY = min(max(safeArea.minY, rawRect.minY), safeArea.maxY - rawRect.height)
        return CGRect(x: clampedX, y: clampedY, width: rawRect.width, height: rawRect.height)
    }

    private func shapeHandlePoints(for box: CGRect, degrees: Double, handles: [ShapeResizeHandle]) -> [(ShapeResizeHandle, CGPoint)] {
        let center = CGPoint(x: box.midX, y: box.midY)
        return handles.map { handle in
            let unrot: CGPoint
            switch handle {
            case .topLeft:     unrot = CGPoint(x: box.minX, y: box.minY)
            case .top:         unrot = CGPoint(x: box.midX, y: box.minY)
            case .topRight:    unrot = CGPoint(x: box.maxX, y: box.minY)
            case .right:       unrot = CGPoint(x: box.maxX, y: box.midY)
            case .bottomRight: unrot = CGPoint(x: box.maxX, y: box.maxY)
            case .bottom:      unrot = CGPoint(x: box.midX, y: box.maxY)
            case .bottomLeft:  unrot = CGPoint(x: box.minX, y: box.maxY)
            case .left:        unrot = CGPoint(x: box.minX, y: box.midY)
            }
            return (handle, rotatedPoint(unrot, around: center, degrees: degrees))
        }
    }

    private func drawShapeResizeHandles(in ctx: CGContext, box: CGRect, degrees: Double) {
        for (_, pt) in shapeHandlePoints(for: box, degrees: degrees, handles: ShapeResizeHandle.allCases) {
            drawHandleDot(in: ctx, at: pt, borderColor: .controlAccentColor, radius: 4.5)
        }
    }

    private func drawImageResizeHandles(in ctx: CGContext, box: CGRect, degrees: Double = 0) {
        let corners: [ShapeResizeHandle] = [.topLeft, .topRight, .bottomRight, .bottomLeft]
        for (_, pt) in shapeHandlePoints(for: box, degrees: degrees, handles: corners) {
            drawHandleDot(in: ctx, at: pt, borderColor: .controlAccentColor, radius: 4.5)
        }
    }

    private func hitTestShapeAction(at local: CGPoint, for item: AnnotationItem, in drawRect: CGRect, isSelected: Bool) -> ShapeEditAction? {
        let box = AnnotationRenderer.annotationViewBox(for: item, in: drawRect)
        let effDeg = item.effectiveShapeRotationDegrees
        if isSelected && item.isResizableRotatableShape {
            let center = CGPoint(x: box.midX, y: box.midY)
            // 1. 优先命中 8 个缩放手柄圆点
            for (handle, pt) in shapeHandlePoints(for: box, degrees: effDeg, handles: ShapeResizeHandle.allCases) {
                if hypot(local.x - pt.x, local.y - pt.y) <= 9.5 {
                    return .resize(handle)
                }
            }
            let uPt = unrotatedPoint(local, around: center, degrees: effDeg)
            // 2. 四条边线上直接拖拽亦可调整对应边尺寸
            let edgeTol: CGFloat = 5.5
            if abs(uPt.y - box.minY) <= edgeTol, uPt.x >= box.minX + 6, uPt.x <= box.maxX - 6 { return .resize(.top) }
            if abs(uPt.y - box.maxY) <= edgeTol, uPt.x >= box.minX + 6, uPt.x <= box.maxX - 6 { return .resize(.bottom) }
            if abs(uPt.x - box.minX) <= edgeTol, uPt.y >= box.minY + 6, uPt.y <= box.maxY - 6 { return .resize(.left) }
            if abs(uPt.x - box.maxX) <= edgeTol, uPt.y >= box.minY + 6, uPt.y <= box.maxY - 6 { return .resize(.right) }

            // 3. 边框外周旋转感应区（排除右上角删除徽标）
            let badge = deleteBadgeRect(for: item, box: box)
            if badge.insetBy(dx: -5, dy: -5).contains(local) {
                return nil
            }
            let rotateOuter = box.insetBy(dx: -32, dy: -32)
            let rotateInner = box.insetBy(dx: -5.5, dy: -5.5)
            if rotateOuter.contains(uPt) && !rotateInner.contains(uPt) {
                let startAngle = Double(atan2(local.y - center.y, local.x - center.x))
                return .rotate(centerView: center, startMouseAngle: startAngle, initialDegrees: effDeg)
            }
            return nil
        } else if item.isImageOverlay {
            let corners: [ShapeResizeHandle] = [.topLeft, .topRight, .bottomRight, .bottomLeft]
            for (corner, pt) in shapeHandlePoints(for: box, degrees: effDeg, handles: corners) {
                if hypot(local.x - pt.x, local.y - pt.y) <= 10.0 {
                    return .resize(corner)
                }
            }
            return nil
        }
        return nil
    }

    private func resizeCursor(for handle: ShapeResizeHandle, degrees: Double) -> NSCursor {
        var normDeg = (handle.baseOutwardDegrees + degrees).truncatingRemainder(dividingBy: 360.0)
        if normDeg < 0 { normDeg += 360.0 }
        let octant = Int((normDeg + 22.5) / 45.0) % 8
        switch octant {
        case 0, 4:
            return .resizeLeftRight
        case 2, 6:
            return .resizeUpDown
        case 1:
            return NSCursor.frameResize(position: .bottomRight, directions: .all)
        case 5:
            return NSCursor.frameResize(position: .topLeft, directions: .all)
        case 3:
            return NSCursor.frameResize(position: .bottomLeft, directions: .all)
        default: // 7
            return NSCursor.frameResize(position: .topRight, directions: .all)
        }
    }

    private func isPointNearShapeBorder(_ pt: CGPoint, item: AnnotationItem, box: CGRect, thickness: CGFloat = 9) -> Bool {
        let deg = item.isResizableRotatableShape ? item.effectiveShapeRotationDegrees : 0.0
        let testPt = abs(deg) > 0.001 ? unrotatedPoint(pt, around: CGPoint(x: box.midX, y: box.midY), degrees: deg) : pt
        return isPointNearBoxBorder(testPt, box: box, thickness: thickness)
    }

    private func isPointInsideUnrotatedBox(_ pt: CGPoint, item: AnnotationItem, box: CGRect) -> Bool {
        let deg = item.isResizableRotatableShape ? item.effectiveShapeRotationDegrees : 0.0
        let testPt = abs(deg) > 0.001 ? unrotatedPoint(pt, around: CGPoint(x: box.midX, y: box.midY), degrees: deg) : pt
        return box.contains(testPt)
    }

    private func isPointInsideShapeOrBorder(_ pt: CGPoint, item: AnnotationItem, box: CGRect) -> Bool {
        if isPointNearShapeBorder(pt, item: item, box: box) { return true }
        let isSelected = (item.id == selectedAnnotationID)
        if isSelected && item.isResizableRotatableShape {
            let deg = item.effectiveShapeRotationDegrees
            let uPt = abs(deg) > 0.001 ? unrotatedPoint(pt, around: CGPoint(x: box.midX, y: box.midY), degrees: deg) : pt
            return box.insetBy(dx: -30, dy: -30).contains(uPt)
        }
        return false
    }

    private func drawCurveCreationPreview(in ctx: CGContext, phase: CurveCreationPhase, drawRect: CGRect) {
        func toView(_ norm: CGPoint) -> CGPoint {
            CGPoint(x: drawRect.origin.x + norm.x * drawRect.width, y: drawRect.origin.y + norm.y * drawRect.height)
        }

        let draftItem: AnnotationItem
        let hintText: String
        switch phase {
        case .draggingChord(let start, let currentEnd):
            let mid = CGPoint(x: (start.x + currentEnd.x) * 0.5, y: (start.y + currentEnd.y) * 0.5)
            draftItem = AnnotationItem(
                kind: .curve(start: start, control: mid, end: currentEnd),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: 1.0
            )
            hintText = "拖动或点击确定曲线终点（ESC 取消）"
        case .adjustingBend(let start, let end, let bendPoint):
            let control = AnnotationItem.curveControlPoint(start: start, end: end, desiredMidpoint: bendPoint)
            draftItem = AnnotationItem(
                kind: .curve(start: start, control: control, end: end),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: 1.0
            )
            let pStart = toView(start)
            let pEnd = toView(end)
            let pBend = toView(bendPoint)
            let chordMid = CGPoint(x: (pStart.x + pEnd.x) * 0.5, y: (pStart.y + pEnd.y) * 0.5)
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.65).cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [4, 4])
            ctx.move(to: chordMid)
            ctx.addLine(to: pBend)
            ctx.strokePath()
            ctx.restoreGState()
            hintText = "移动鼠标调整弯曲弧度，点击确认（ESC 取消）"
        }

        AnnotationRenderer.draw(
            item: draftItem,
            in: ctx,
            imageDrawRect: drawRect,
            pixelatedCGImage: nil,
            isSelected: false
        )

        if let pts = curveHandlesInView(for: draftItem, in: drawRect) {
            drawHandleDot(in: ctx, at: pts.start, borderColor: .controlAccentColor, radius: 4.5)
            drawHandleDot(in: ctx, at: pts.end, borderColor: .controlAccentColor, radius: 4.5)
            if case .adjustingBend = phase {
                drawHandleDot(in: ctx, at: pts.bend, borderColor: .systemGreen, radius: 5.5)
            }
        }

        drawHUDHintPill(in: ctx, drawRect: drawRect, text: hintText)
    }

    private func drawHUDHintPill(in ctx: CGContext, drawRect: CGRect, text: String) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let attr = NSAttributedString(string: text, attributes: attrs)
        let textSize = attr.size()
        let pillW = textSize.width + 20
        let pillH: CGFloat = 24
        let pillRect = CGRect(
            x: bounds.midX - pillW * 0.5,
            y: max(14, drawRect.minY + 12),
            width: pillW,
            height: pillH
        )
        ctx.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.66).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        attr.draw(at: CGPoint(x: pillRect.minX + 10, y: pillRect.midY - textSize.height * 0.5))
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    private func drawRotationAnglePill(in ctx: CGContext, drawRect: CGRect, degrees: Double) {
        let text = String(format: "%.1f°", degrees)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let attr = NSAttributedString(string: text, attributes: attrs)
        let textSize = attr.size()
        let pillW = textSize.width + 20
        let pillH: CGFloat = 26
        let pillRect = CGRect(
            x: bounds.midX - pillW * 0.5,
            y: max(16, drawRect.minY + 14),
            width: pillW,
            height: pillH
        )
        ctx.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.68).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        attr.draw(at: CGPoint(x: pillRect.minX + 10, y: pillRect.midY - textSize.height * 0.5))
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    private func drawCropOverlay(in ctx: CGContext, drawRect: CGRect) {
        let cropViewRect = CGRect(
            x: drawRect.origin.x + draftCropRect.minX * drawRect.width,
            y: drawRect.origin.y + draftCropRect.minY * drawRect.height,
            width: draftCropRect.width * drawRect.width,
            height: draftCropRect.height * drawRect.height
        )

        let maskPath = CGMutablePath()
        maskPath.addRect(drawRect)
        maskPath.addRect(cropViewRect)
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.54).cgColor)
        ctx.addPath(maskPath)
        ctx.fillPath(using: .evenOdd)

        // 网格线：旋转时显示 9×9 细校直网格，普通裁剪显示三分线
        let divisions = isDraggingFreeRotate ? 9 : 3
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(isDraggingFreeRotate ? 0.35 : 0.45).cgColor)
        ctx.setLineWidth(0.75)
        for i in 1..<divisions {
            let frac = CGFloat(i) / CGFloat(divisions)
            let vx = cropViewRect.minX + cropViewRect.width * frac
            ctx.move(to: CGPoint(x: vx, y: cropViewRect.minY))
            ctx.addLine(to: CGPoint(x: vx, y: cropViewRect.maxY))

            let hy = cropViewRect.minY + cropViewRect.height * frac
            ctx.move(to: CGPoint(x: cropViewRect.minX, y: hy))
            ctx.addLine(to: CGPoint(x: cropViewRect.maxX, y: hy))
        }
        ctx.strokePath()

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.6)
        ctx.stroke(cropViewRect)

        // 四个角自动出现的圆形裁剪手柄按钮
        let corners = [
            CGPoint(x: cropViewRect.minX, y: cropViewRect.minY),
            CGPoint(x: cropViewRect.maxX, y: cropViewRect.minY),
            CGPoint(x: cropViewRect.maxX, y: cropViewRect.maxY),
            CGPoint(x: cropViewRect.minX, y: cropViewRect.maxY)
        ]
        let btnSize: CGFloat = 14
        for cornerPt in corners {
            let r = CGRect(x: cornerPt.x - btnSize * 0.5, y: cornerPt.y - btnSize * 0.5, width: btnSize, height: btnSize)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: r)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(2.0)
            ctx.strokeEllipse(in: r)
        }
        ctx.restoreGState()
    }

    // MARK: - Mouse Hover

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        lastHoverViewPoint = local
        if activeSamplerMode != nil {
            desiredCursor(at: local).set()
            return
        }
        guard isAnnotationMode else {
            if hoveredAnnotationID != nil {
                clearHoverState()
            } else {
                desiredCursor(at: local).set()
            }
            return
        }
        let drawRect = imageDisplayRect()

        if activeTool == .crop {
            hoveredAnnotationID = nil
            hoveredEndpointHandle = nil
            hoveredShapeHandle = nil
            isHoveringShapeRotateZone = false
            isHoveringDeleteBadge = false
            desiredCursor(at: local).set()
            return
        }

        if activeTool == .curve, let phase = curvePhase, let norm = normalizedPoint(fromView: local) {
            hoveredAnnotationID = nil
            hoveredEndpointHandle = nil
            hoveredShapeHandle = nil
            isHoveringShapeRotateZone = false
            isHoveringDeleteBadge = false
            switch phase {
            case .draggingChord(let start, _):
                curvePhase = .draggingChord(start: start, currentEnd: norm)
            case .adjustingBend(let start, let end, _):
                curvePhase = .adjustingBend(start: start, end: end, bendPoint: norm)
            }
            needsDisplay = true
            desiredCursor(at: local).set()
            return
        }

        // 画笔/马赛克/橡皮擦模式不拦截已有图形的悬停选中框，确保自由涂抹与擦除丝滑无阻
        if isFreehandDrawingOrErasingTool {
            if hoveredAnnotationID != nil || hoveredEndpointHandle != nil || hoveredShapeHandle != nil || isHoveringShapeRotateZone || isHoveringDeleteBadge {
                hoveredAnnotationID = nil
                hoveredEndpointHandle = nil
                hoveredShapeHandle = nil
                isHoveringShapeRotateZone = false
                isHoveringDeleteBadge = false
                needsDisplay = true
            }
            desiredCursor(at: local).set()
            return
        }

        // 先检测是否正悬停在当前已选中/悬停标注的首尾控制点、右上角删除按钮、缩放/旋转手柄或边框内
        for item in interactiveOverlayItems {
            let isSelected = (item.id == selectedAnnotationID)
            if let endpointHandle = hitTestEndpointHandle(at: local, for: item, in: drawRect) {
                if hoveredEndpointHandle != endpointHandle || hoveredShapeHandle != nil || isHoveringShapeRotateZone || isHoveringDeleteBadge {
                    hoveredEndpointHandle = endpointHandle
                    hoveredShapeHandle = nil
                    isHoveringShapeRotateZone = false
                    isHoveringDeleteBadge = false
                    needsDisplay = true
                }
                desiredCursor(at: local).set()
                return
            }

            let box = AnnotationRenderer.annotationViewBox(for: item, in: drawRect)
            let badge = deleteBadgeRect(for: item, box: box)
            if badge.insetBy(dx: -5, dy: -5).contains(local) {
                if !isHoveringDeleteBadge || hoveredEndpointHandle != nil || hoveredShapeHandle != nil || isHoveringShapeRotateZone {
                    isHoveringDeleteBadge = true
                    hoveredEndpointHandle = nil
                    hoveredShapeHandle = nil
                    isHoveringShapeRotateZone = false
                    needsDisplay = true
                }
                desiredCursor(at: local).set()
                return
            }
            if let shapeAction = hitTestShapeAction(at: local, for: item, in: drawRect, isSelected: isSelected) {
                let nextHandle: ShapeResizeHandle? = {
                    if case .resize(let h) = shapeAction { return h }
                    return nil
                }()
                let nextRotate = shapeAction.isRotate
                if hoveredShapeHandle != nextHandle || isHoveringShapeRotateZone != nextRotate || isHoveringDeleteBadge || hoveredEndpointHandle != nil {
                    hoveredShapeHandle = nextHandle
                    isHoveringShapeRotateZone = nextRotate
                    isHoveringDeleteBadge = false
                    hoveredEndpointHandle = nil
                    needsDisplay = true
                }
                desiredCursor(at: local).set()
                return
            }
            let isHoveringTextBox: Bool = {
                if case .text = item.kind {
                    return textInnerEditRect(for: box).contains(local) || isPointOnTextDragBorder(local, box: box)
                }
                return false
            }()
            if isHoveringTextBox || isPointNearShapeBorder(local, item: item, box: box) ||
                ((item.isImageOverlay || item.isStepNumber || (isSelected && item.isResizableRotatableShape)) &&
                 isPointInsideUnrotatedBox(local, item: item, box: box)) {
                if isHoveringDeleteBadge || hoveredEndpointHandle != nil || hoveredShapeHandle != nil || isHoveringShapeRotateZone {
                    isHoveringDeleteBadge = false
                    hoveredEndpointHandle = nil
                    hoveredShapeHandle = nil
                    isHoveringShapeRotateZone = false
                    needsDisplay = true
                }
                desiredCursor(at: local).set()
                return
            }
        }

        hoveredEndpointHandle = nil
        hoveredShapeHandle = nil
        isHoveringShapeRotateZone = false
        if isHoveringDeleteBadge {
            isHoveringDeleteBadge = false
            needsDisplay = true
        }
        if let norm = normalizedPoint(fromView: local, clamped: false),
           let hit = annotations.last(where: {
               itemMatchesHoverPoint($0, local: local, norm: norm, drawRect: drawRect)
           }) {
            if hoveredAnnotationID != hit.id {
                hoveredAnnotationID = hit.id
                needsDisplay = true
            }
            hoveredEndpointHandle = hitTestEndpointHandle(at: local, for: hit, in: drawRect)
        } else if hoveredAnnotationID != nil {
            hoveredAnnotationID = nil
            needsDisplay = true
        }
        desiredCursor(at: local).set()
    }

    override func mouseExited(with event: NSEvent) {
        clearHoverState()
    }

    private func isPointNearBoxBorder(_ pt: CGPoint, box: CGRect, thickness: CGFloat = 9) -> Bool {
        let outer = box.insetBy(dx: -thickness, dy: -thickness)
        let inner = box.insetBy(dx: min(thickness, box.width * 0.22), dy: min(thickness, box.height * 0.22))
        return outer.contains(pt) && !inner.contains(pt)
    }

    private func textInnerEditRect(for box: CGRect) -> CGRect {
        let insetX = min(7.0, box.width * 0.22)
        let insetY = min(7.0, box.height * 0.22)
        return box.insetBy(dx: insetX, dy: insetY)
    }

    private func isPointOnTextDragBorder(_ pt: CGPoint, box: CGRect) -> Bool {
        let outer = box.insetBy(dx: -9.0, dy: -9.0)
        let inner = textInnerEditRect(for: box)
        return outer.contains(pt) && !inner.contains(pt)
    }

    // MARK: - Gestures & Keyboard

    override func magnify(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        setZoomScale(zoomScale * (1.0 + event.magnification), anchorInView: local)
    }

    override func scrollWheel(with event: NSEvent) {
        let effectiveBehavior: CanvasScrollBehavior = (isAnnotationMode || isEditingSession) ? .zoom : scrollBehavior
        if event.momentumPhase != [] && effectiveBehavior == .switchImage {
            return
        }

        switch effectiveBehavior {
        case .zoom:
            let delta = event.scrollingDeltaY
            if abs(delta) > 0.01 {
                let local = convert(event.locationInWindow, from: nil)
                let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.04
                let factor = max(0.5, min(1.8, 1.0 + delta * sensitivity))
                setZoomScale(zoomScale * factor, anchorInView: local)
            }
        case .switchImage:
            let primaryDelta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                ? event.scrollingDeltaX
                : event.scrollingDeltaY
            guard abs(primaryDelta) > 0.01 else { return }

            let now = ProcessInfo.processInfo.systemUptime
            if event.hasPreciseScrollingDeltas {
                switchScrollAccumulator += primaryDelta
                let threshold: CGFloat = 42.0
                if abs(switchScrollAccumulator) >= threshold && (now - lastSwitchTime) > 0.20 {
                    if switchScrollAccumulator < 0 {
                        coordinator?.parent.onNextImage()
                    } else {
                        coordinator?.parent.onPreviousImage()
                    }
                    switchScrollAccumulator = 0
                    lastSwitchTime = now
                }
            } else if (now - lastSwitchTime) > 0.12 {
                if primaryDelta < 0 {
                    coordinator?.parent.onNextImage()
                } else {
                    coordinator?.parent.onPreviousImage()
                }
                lastSwitchTime = now
            }
        }
    }

    private func commitCurve(start: CGPoint, end: CGPoint, bendPoint: CGPoint) {
        let control = AnnotationItem.curveControlPoint(start: start, end: end, desiredMidpoint: bendPoint)
        let committed = AnnotationItem(
            kind: .curve(start: start, control: control, end: end),
            color: annotationColor,
            lineWidthRatio: annotationLineWidthRatio,
            lineStyle: annotationLineStyle,
            opacity: 1.0
        )
        curvePhase = nil
        if isDraftMeaningful(committed) {
            coordinator?.parent.onCommitNewAnnotation(committed)
        }
        needsDisplay = true
    }

    private func samplePixelColor(at norm: CGPoint, in cgImage: CGImage) -> RGBAColor {
        let w = max(1, cgImage.width)
        let h = max(1, cgImage.height)
        let px = max(0, min(w - 1, Int(floor(norm.x * CGFloat(w)))))
        let py = max(0, min(h - 1, Int(floor(norm.y * CGFloat(h)))))
        guard let cropped = cgImage.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else {
            return RGBAColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0)
        }
        var pixel: [UInt8] = [0, 0, 0, 255]
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return RGBAColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0)
        }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let aVal = CGFloat(pixel[3]) / 255.0
        if aVal > 0.001 {
            let rVal = min(1.0, (CGFloat(pixel[0]) / 255.0) / aVal)
            let gVal = min(1.0, (CGFloat(pixel[1]) / 255.0) / aVal)
            let bVal = min(1.0, (CGFloat(pixel[2]) / 255.0) / aVal)
            return RGBAColor(red: rVal, green: gVal, blue: bVal, alpha: aVal)
        }
        return RGBAColor(red: 0, green: 0, blue: 0, alpha: 0)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let local = convert(event.locationInWindow, from: nil)
        dragLastView = local

        if activeSamplerMode != nil {
            if let cg = baseCGImage,
               let norm = normalizedPoint(fromView: local, clamped: false),
               norm.x >= 0, norm.x <= 1, norm.y >= 0, norm.y <= 1 {
                let sampled = samplePixelColor(at: norm, in: cg)
                coordinator?.parent.onSampleCanvasPixel(norm, sampled)
            }
            return
        }

        if !isAnnotationMode {
            liveTextOverlayView?.resetSelection()
            pendingExternalPhotoDragEvent = nil
            pendingExternalPhotoDragStart = nil
            if event.clickCount == 2 {
                let defaultScale = computeDefaultOpenScale(for: imagePixelSize)
                let hasAdjustedZoom = isFilledByDoubleClick
                    || abs(zoomScale - defaultScale) > 0.005
                    || abs(panOffset.x) > 1.0
                    || abs(panOffset.y) > 1.0

                if hasAdjustedZoom {
                    applyDefaultOpenZoomMode()
                } else {
                    zoomToFillArea()
                }
            } else if isAdvancedEditMode {
                isDraggingImagePan = true
                desiredCursor(at: local).set()
            } else if !isEditingSession,
                      !isFilledByDoubleClick,
                      zoomScale <= fittedScale * 1.01,
                      baseCGImage != nil,
                      local.y >= 56 {
                let drawRect = imageDisplayRect()
                if drawRect.contains(local) && !isHoveringOCRTextArea(local, drawRect: drawRect, padding: 6) {
                    pendingExternalPhotoDragEvent = event
                    pendingExternalPhotoDragStart = local
                }
            }
            return
        }

        // 若当前正在内联编辑文本，点击画布其它区域先完成该次文本编辑
        if isEditingInlineText {
            coordinator?.parent.onCommitInlineText()
            return
        }

        // 按住 Option 拖拽画布时直接平移，不触发创建或编辑动作
        if event.modifierFlags.contains(.option), zoomScale > fittedScale * 1.01 {
            dragLastView = local
            return
        }

        let drawRect = imageDisplayRect()

        // 1. 若处于曲线两步创建流程中，先响应确定终点 / 确认弯折提交
        if activeTool == .curve, let phase = curvePhase, let norm = normalizedPoint(fromView: local) {
            switch phase {
            case .draggingChord(let start, _):
                if hypot(norm.x - start.x, norm.y - start.y) > 0.008 {
                    let mid = CGPoint(x: (start.x + norm.x) * 0.5, y: (start.y + norm.y) * 0.5)
                    curvePhase = .adjustingBend(start: start, end: norm, bendPoint: mid)
                    needsDisplay = true
                    desiredCursor(at: local).set()
                    return
                }
            case .adjustingBend(let start, let end, _):
                commitCurve(start: start, end: end, bendPoint: norm)
                desiredCursor(at: local).set()
                return
            }
        }

        // 2. 优先响应已选中/悬停标注的线条首尾控制点、右上角红色删除按钮、图形缩放旋转手柄、边界框限选中与拖动
        // 画笔/马赛克/橡皮擦工具优先直接绘制与擦除，不被已有图形的选框拦截
        if activeTool != .crop && !isFreehandDrawingOrErasingTool {
            for item in interactiveOverlayItems {
                let isSelected = (item.id == selectedAnnotationID)
                if let handle = hitTestEndpointHandle(at: local, for: item, in: drawRect) {
                    selectedAnnotationID = item.id
                    coordinator?.parent.selectedAnnotationID = item.id
                    activeEndpointEdit = (itemID: item.id, handle: handle, original: item, pushedUndo: false)
                    desiredCursor(at: local).set()
                    needsDisplay = true
                    return
                }

                let box = AnnotationRenderer.annotationViewBox(for: item, in: drawRect)
                let badge = deleteBadgeRect(for: item, box: box)
                if badge.insetBy(dx: -5, dy: -5).contains(local) {
                    if hoveredAnnotationID == item.id { hoveredAnnotationID = nil }
                    if selectedAnnotationID == item.id {
                        selectedAnnotationID = nil
                        coordinator?.parent.selectedAnnotationID = nil
                    }
                    hoveredEndpointHandle = nil
                    hoveredShapeHandle = nil
                    isHoveringShapeRotateZone = false
                    isHoveringDeleteBadge = false
                    coordinator?.parent.onDeleteAnnotationByID(item.id)
                    needsDisplay = true
                    return
                }

                if let action = hitTestShapeAction(at: local, for: item, in: drawRect, isSelected: isSelected) {
                    selectedAnnotationID = item.id
                    coordinator?.parent.selectedAnnotationID = item.id
                    activeShapeEdit = (itemID: item.id, action: action, original: item, pushedUndo: false)
                    desiredCursor(at: local).set()
                    needsDisplay = true
                    return
                }

                // 文本框：内部区域与 desiredCursor(.iBeam) 完全一致地进入二次编辑，边框区域与 desiredCursor(.openHand) 完全一致地拖动位置
                if case .text = item.kind, let norm = normalizedPoint(fromView: local) {
                    if textInnerEditRect(for: box).contains(local) {
                        selectedAnnotationID = nil
                        coordinator?.parent.selectedAnnotationID = nil
                        coordinator?.parent.onBeginTextEdit(norm, item)
                        return
                    }
                    if isPointOnTextDragBorder(local, box: box) {
                        selectedAnnotationID = item.id
                        coordinator?.parent.selectedAnnotationID = item.id
                        movingAnnotationOriginal = item
                        dragStartNormalized = norm
                        hasPushedMoveUndo = false
                        needsDisplay = true
                        desiredCursor(at: local).set()
                        return
                    }
                }

                // 点击边界框限（或插入图片/序号内部，或已选中图形的内部）进行选中并拖动
                let insideMovableBody = (item.isImageOverlay || item.isStepNumber || (isSelected && item.isResizableRotatableShape))
                    && isPointInsideUnrotatedBox(local, item: item, box: box)
                if (isPointNearShapeBorder(local, item: item, box: box) || insideMovableBody),
                   !isFullCanvasWatermark(item),
                   let norm = normalizedPoint(fromView: local) {
                    selectedAnnotationID = item.id
                    coordinator?.parent.selectedAnnotationID = item.id
                    movingAnnotationOriginal = item
                    dragStartNormalized = norm
                    hasPushedMoveUndo = false
                    needsDisplay = true
                    desiredCursor(at: local).set()
                    return
                }
            }

            // 如果当前已有选中对象，先检查点击处是否命中另一个嵌套或重叠的可选标注（排除全画布平铺水印避免锁死画布），否则取消选中
            if selectedAnnotationID != nil && activeTool != .stepNumber && activeTool != .text {
                if let norm = normalizedPoint(fromView: local, clamped: false),
                   let nextHit = annotations.last(where: {
                       !isFullCanvasWatermark($0) && itemMatchesHoverPoint($0, local: local, norm: norm, drawRect: drawRect)
                   }) {
                    selectedAnnotationID = nextHit.id
                    coordinator?.parent.selectedAnnotationID = nextHit.id
                    hoveredAnnotationID = nextHit.id
                    movingAnnotationOriginal = nextHit
                    dragStartNormalized = norm
                    hasPushedMoveUndo = false
                    needsDisplay = true
                    desiredCursor(at: local).set()
                    return
                }
                selectedAnnotationID = nil
                coordinator?.parent.selectedAnnotationID = nil
                needsDisplay = true
                return
            }
        }

        // 2. 旋转与裁剪模式：仅在图片显示区域内生效；命中裁剪线/四角执行裁剪，图片其余区域执行旋转
        if activeTool == .crop {
            guard drawRect.contains(local) else { return }
            if let handle = hitTestCropCornerOrLine(atViewPoint: local, drawRect: drawRect) {
                activeCropHandle = handle
                dragStartNormalized = normalizedPoint(fromView: local)
                cropDragInitialRect = draftCropRect
                desiredCursor(at: local).set()
                return
            }
            isDraggingFreeRotate = true
            let center = CGPoint(x: drawRect.midX, y: drawRect.midY)
            rotateDragStartAngle = Double(atan2(local.y - center.y, local.x - center.x))
            rotateDragStartDegrees = freeRotationDegrees
            hasPushedRotateUndo = false
            desiredCursor(at: local).set()
            needsDisplay = true
            return
        }

        // 2.5 拼图模式四角缩放手柄紧贴 drawRect 外边缘，必须在 drawRect.contains(local) 之前优先命中
        if activeTool == .select, isCollageMode,
           let selID = selectedCollageImageID,
           let corner = hitTestSelectedCollageCorner(at: local, in: drawRect),
           let selItem = collageItems.first(where: { $0.id == selID }) {
            selectedAnnotationID = nil
            coordinator?.parent.selectedAnnotationID = nil
            activeCollageResize = (itemID: selItem.id, corner: corner, originalFrame: selItem.frame, pushedUndo: false)
            desiredCursor(at: local).set()
            needsDisplay = true
            return
        }

        guard drawRect.contains(local), let norm = normalizedPoint(fromView: local) else {
            selectedAnnotationID = nil
            coordinator?.parent.selectedAnnotationID = nil
            needsDisplay = true
            return
        }

        // 3. 橡皮擦模式（画笔组选中橡皮，或画笔橡皮开关开启）
        if activeTool == .eraser || (activeTool == .pen && isPenEraserActive) {
            if eraserMode == .stroke {
                isDraggingStrokeEraser = true
                eraseStrokeIfHit(at: norm)
                return
            } else {
                dragStartNormalized = norm
                activeDraftAnnotation = AnnotationItem(
                    kind: .eraserPixel(points: [norm]),
                    color: annotationColor,
                    lineWidthRatio: eraserWidthRatio
                )
                needsDisplay = true
                return
            }
        }

        // 4. 文字标注模式
        if activeTool == .text {
            if let hit = annotations.last(where: {
                if case .text = $0.kind, $0.id != editingTextExistingID {
                    return AnnotationRenderer.annotationViewBox(for: $0, in: drawRect).contains(local)
                }
                return false
            }) {
                coordinator?.parent.onBeginTextEdit(norm, hit)
            } else {
                coordinator?.parent.onBeginTextEdit(norm, nil)
            }
            return
        }

        // 4.5 序号标注模式（单点递增或指定数字放置，按下后可直接拖拽微调位置；已记录创建 Undo，拖动微调不重复压第二条 Undo）
        if activeTool == .stepNumber {
            if let placed = coordinator?.parent.onPlaceStepNumber(norm) {
                selectedAnnotationID = placed.id
                movingAnnotationOriginal = placed
                dragStartNormalized = norm
                hasPushedMoveUndo = true
            }
            return
        }

        // 5. 选择模式（优先命中画布标注；拼图模式下选中并拖拽/缩放单张图片且支持边缘吸附；高级编辑下空白图面直接拖拽图片位置）
        if activeTool == .select {
            let imageAspect = drawRect.width / max(1.0, drawRect.height)
            if let hit = annotations.last(where: { item in
                guard item.supportsHoverBoxAndDelete, !isFullCanvasWatermark(item) else { return false }
                if case .text = item.kind {
                    return AnnotationRenderer.annotationViewBox(for: item, in: drawRect).contains(local)
                }
                return item.hitTest(normalizedPoint: norm, tolerance: 0.025, imageAspect: imageAspect)
            }) {
                selectedAnnotationID = hit.id
                coordinator?.parent.selectedAnnotationID = hit.id
                if event.clickCount == 2, case .text = hit.kind {
                    coordinator?.parent.onBeginTextEdit(norm, hit)
                    return
                }
                movingAnnotationOriginal = hit
                dragStartNormalized = norm
                hasPushedMoveUndo = false
                needsDisplay = true
                return
            }

            selectedAnnotationID = nil
            coordinator?.parent.selectedAnnotationID = nil

            // 拼图模式：点击四角缩放手柄或点击任意拼图图片即可选中并实时拖拽（支持边缘吸附）
            if isCollageMode {
                if let selID = selectedCollageImageID,
                   let corner = hitTestSelectedCollageCorner(at: local, in: drawRect),
                   let selItem = collageItems.first(where: { $0.id == selID }) {
                    activeCollageResize = (itemID: selItem.id, corner: corner, originalFrame: selItem.frame, pushedUndo: false)
                    desiredCursor(at: local).set()
                    needsDisplay = true
                    return
                }
                if let hitImg = hitTestCollageItem(at: local, in: drawRect) {
                    selectedCollageImageID = hitImg.id
                    coordinator?.parent.selectedCollageImageID = hitImg.id
                    activeCollageDrag = (itemID: hitImg.id, originalFrame: hitImg.frame, startMouseView: local, pushedUndo: false)
                    activeCollageSnapGuides = []
                    desiredCursor(at: local).set()
                    needsDisplay = true
                    return
                }
                selectedCollageImageID = nil
                coordinator?.parent.selectedCollageImageID = nil
            }

            // 高级编辑（含拼图模式背景）使用选择工具点击图片可直接拖拽图片位置；双击复位居中
            if isAdvancedEditMode {
                if event.clickCount == 2 {
                    panOffset = .zero
                    syncDisplayRectBinding()
                    needsDisplay = true
                    return
                }
                isDraggingImagePan = true
                dragLastView = local
                desiredCursor(at: local).set()
            }
            needsDisplay = true
            return
        }

        // 6. 新建线条/图形/文字/画笔/马赛克标注
        dragStartNormalized = norm
        switch activeTool {
        case .pen:
            activeDraftAnnotation = AnnotationItem(
                kind: .freehand(points: [norm]),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: 1.0
            )
        case .pencil:
            activeDraftAnnotation = AnnotationItem(
                kind: .pencil(points: [norm]),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: 1.0
            )
        case .arrow:
            activeDraftAnnotation = AnnotationItem(
                kind: .arrow(start: norm, end: norm),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: 1.0
            )
        case .doubleArrow:
            activeDraftAnnotation = AnnotationItem(
                kind: .doubleArrow(start: norm, end: norm),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: 1.0
            )
        case .line:
            activeDraftAnnotation = AnnotationItem(
                kind: .line(start: norm, end: norm),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: 1.0
            )
        case .curve:
            curvePhase = .draggingChord(start: norm, currentEnd: norm)
            desiredCursor(at: local).set()
            needsDisplay = true
            return
        case .triangle:
            activeDraftAnnotation = AnnotationItem(
                kind: .triangle(rect: CGRect(origin: norm, size: .zero), filled: annotationFillShape),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: annotationFillShape ? annotationOpacity : 1.0
            )
        case .rectangle:
            activeDraftAnnotation = AnnotationItem(
                kind: .rectangle(rect: CGRect(origin: norm, size: .zero), filled: annotationFillShape),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: annotationFillShape ? annotationOpacity : 1.0,
                cornerRadiusRatio: rectangleCornerRadiusRatio
            )
        case .circle, .ellipse:
            activeDraftAnnotation = AnnotationItem(
                kind: .ellipse(rect: CGRect(origin: norm, size: .zero), filled: annotationFillShape),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: annotationFillShape ? annotationOpacity : 1.0
            )
        case .star:
            activeDraftAnnotation = AnnotationItem(
                kind: .star(rect: CGRect(origin: norm, size: .zero), filled: annotationFillShape),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: annotationFillShape ? annotationOpacity : 1.0
            )
        case .watermark:
            let fullRect = watermarkStyle == .single
                ? CGRect(origin: norm, size: .zero)
                : CGRect(x: 0, y: 0, width: 1, height: 1)
            activeDraftAnnotation = AnnotationItem(
                kind: .watermark(
                    rect: fullRect,
                    text: watermarkText,
                    style: watermarkStyle,
                    fontName: watermarkFontName,
                    sizeRatio: watermarkSizeRatio,
                    rotationDegrees: watermarkStyle == .single ? 0.0 : watermarkRotationDegrees,
                    density: watermarkDensity
                ),
                color: annotationColor,
                opacity: watermarkOpacity,
                rotationDegrees: watermarkStyle == .single ? watermarkRotationDegrees : 0.0
            )
        case .spotlight:
            activeDraftAnnotation = AnnotationItem(
                kind: .spotlight(
                    rect: CGRect(origin: norm, size: .zero),
                    darkness: spotlightDarkness,
                    cornerRadiusRatio: spotlightCornerRadiusRatio
                ),
                color: annotationColor
            )
        case .mosaic:
            if event.modifierFlags.contains(.shift) {
                activeDraftAnnotation = AnnotationItem(
                    kind: .mosaic(points: [], rect: CGRect(origin: norm, size: .zero), pixelScaleRatio: mosaicPixelScaleRatio, style: mosaicStyle),
                    color: annotationColor,
                    lineWidthRatio: annotationLineWidthRatio
                )
            } else {
                activeDraftAnnotation = AnnotationItem(
                    kind: .mosaic(points: [norm], rect: nil, pixelScaleRatio: mosaicPixelScaleRatio, style: mosaicStyle),
                    color: annotationColor,
                    lineWidthRatio: annotationLineWidthRatio
                )
            }
        case .select, .text, .stepNumber, .insertImage, .eraser, .crop:
            break
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)

        if !isAnnotationMode {
            if let downEvent = pendingExternalPhotoDragEvent,
               let startPt = pendingExternalPhotoDragStart,
               !isAdvancedEditMode,
               !isFilledByDoubleClick,
               zoomScale <= fittedScale * 1.01 {
                if hypot(local.x - startPt.x, local.y - startPt.y) >= 5.0 {
                    pendingExternalPhotoDragEvent = nil
                    pendingExternalPhotoDragStart = nil
                    beginExternalPhotoDragSession(with: downEvent, atViewPoint: startPt)
                }
                return
            }
            guard isAdvancedEditMode || isFilledByDoubleClick || zoomScale > fittedScale * 1.01 else {
                super.mouseDragged(with: event)
                return
            }
            if let last = dragLastView {
                panOffset.x += local.x - last.x
                panOffset.y += local.y - last.y
                syncDisplayRectBinding()
                needsDisplay = true
            }
            dragLastView = local
            return
        }

        if isDraggingImagePan {
            if let last = dragLastView {
                panOffset.x += local.x - last.x
                panOffset.y += local.y - last.y
                syncDisplayRectBinding()
                needsDisplay = true
            }
            dragLastView = local
            desiredCursor(at: local).set()
            return
        }

        if let drag = activeCollageDrag, collageCanvasSize.width > 1, collageCanvasSize.height > 1 {
            let drawRect = imageDisplayRect()
            guard drawRect.width > 1, drawRect.height > 1 else { return }
            let sx = collageCanvasSize.width / drawRect.width
            let sy = collageCanvasSize.height / drawRect.height
            let dxCanvas = (local.x - drag.startMouseView.x) * sx
            let dyCanvas = (local.y - drag.startMouseView.y) * sy

            var candidate = drag.originalFrame.offsetBy(dx: dxCanvas, dy: dyCanvas)
            if isCollageSnapEnabled && !event.modifierFlags.contains(.command) {
                let others = collageItems.filter { $0.id != drag.itemID }.map(\.frame)
                let snapTol = max(10.0, 12.0 * sx)
                let snapRes = CollageSnappingEngine.resolveSnap(
                    draggedFrame: candidate,
                    otherFrames: others,
                    gap: 0,
                    tolerance: snapTol
                )
                candidate = snapRes.frame
                activeCollageSnapGuides = snapRes.guides
            } else {
                activeCollageSnapGuides = []
            }

            if let idx = collageItems.firstIndex(where: { $0.id == drag.itemID }) {
                collageItems[idx].frame = candidate
            }
            let recordUndo = !drag.pushedUndo
            activeCollageDrag?.pushedUndo = true
            coordinator?.parent.onUpdateCollageItemFrame(drag.itemID, candidate, recordUndo)
            desiredCursor(at: local).set()
            needsDisplay = true
            return
        }

        if let resize = activeCollageResize, collageCanvasSize.width > 1, collageCanvasSize.height > 1 {
            let drawRect = imageDisplayRect()
            guard drawRect.width > 1, drawRect.height > 1 else { return }
            let ptCanvas = collageCanvasPoint(fromView: local, drawRect: drawRect)
            let orig = resize.originalFrame
            let aspect = max(1e-4, orig.width / max(1, orig.height))
            let minSide: CGFloat = 16.0
            let minW = max(minSide, max(min(48.0, orig.width), minSide * aspect))

            var nextFrame = orig
            switch resize.corner {
            case .bottomRight:
                let candW = max(ptCanvas.x - orig.minX, (ptCanvas.y - orig.minY) * aspect)
                let w = max(minW, candW)
                nextFrame = CGRect(x: orig.minX, y: orig.minY, width: w, height: w / aspect)
            case .topRight:
                let candW = max(ptCanvas.x - orig.minX, (orig.maxY - ptCanvas.y) * aspect)
                let w = max(minW, candW)
                let h = w / aspect
                nextFrame = CGRect(x: orig.minX, y: orig.maxY - h, width: w, height: h)
            case .bottomLeft:
                let candW = max(orig.maxX - ptCanvas.x, (ptCanvas.y - orig.minY) * aspect)
                let w = max(minW, candW)
                let h = w / aspect
                nextFrame = CGRect(x: orig.maxX - w, y: orig.minY, width: w, height: h)
            case .topLeft:
                let candW = max(orig.maxX - ptCanvas.x, (orig.maxY - ptCanvas.y) * aspect)
                let w = max(minW, candW)
                let h = w / aspect
                nextFrame = CGRect(x: orig.maxX - w, y: orig.maxY - h, width: w, height: h)
            default:
                break
            }

            if let idx = collageItems.firstIndex(where: { $0.id == resize.itemID }) {
                collageItems[idx].frame = nextFrame
            }
            let recordUndo = !resize.pushedUndo
            activeCollageResize?.pushedUndo = true
            coordinator?.parent.onUpdateCollageItemFrame(resize.itemID, nextFrame, recordUndo)
            desiredCursor(at: local).set()
            needsDisplay = true
            return
        }

        if event.modifierFlags.contains(.option), zoomScale > fittedScale * 1.01 {
            if let last = dragLastView {
                panOffset.x += local.x - last.x
                panOffset.y += local.y - last.y
                syncDisplayRectBinding()
                needsDisplay = true
            }
            dragLastView = local
            return
        }

        let drawRect = imageDisplayRect()

        if isDraggingFreeRotate {
            let center = CGPoint(x: drawRect.midX, y: drawRect.midY)
            let curAngle = Double(atan2(local.y - center.y, local.x - center.x))
            var deltaAngle = curAngle - rotateDragStartAngle
            while deltaAngle > .pi { deltaAngle -= 2.0 * .pi }
            while deltaAngle < -.pi { deltaAngle += 2.0 * .pi }
            var newDeg = rotateDragStartDegrees + deltaAngle * 180.0 / .pi
            while newDeg > 180.0 { newDeg -= 360.0 }
            while newDeg <= -180.0 { newDeg += 360.0 }
            let recordUndo = !hasPushedRotateUndo
            hasPushedRotateUndo = true
            desiredCursor(at: local).set()
            coordinator?.parent.onUpdateFreeRotation(newDeg, recordUndo)
            needsDisplay = true
            return
        }

        guard let norm = normalizedPoint(fromView: local) else { return }

        if isDraggingStrokeEraser {
            eraseStrokeIfHit(at: norm)
            return
        }

        if activeTool == .crop, let handle = activeCropHandle, let start = dragStartNormalized {
            updateDraftCropRect(handle: handle, currentNorm: norm, startNorm: start)
            needsDisplay = true
            return
        }

        if let orig = movingAnnotationOriginal, let start = dragStartNormalized {
            let delta = CGSize(width: norm.x - start.x, height: norm.y - start.y)
            let moved = orig.translated(by: delta)
            let recordUndo = !hasPushedMoveUndo
            hasPushedMoveUndo = true
            coordinator?.parent.onUpdateAnnotation(moved, recordUndo)
            needsDisplay = true
            return
        }

        if let edit = activeEndpointEdit {
            var updated = edit.original
            switch edit.original.kind {
            case .curve(let origStart, let origControl, let origEnd):
                let origMid = CGPoint(
                    x: 0.25 * origStart.x + 0.5 * origControl.x + 0.25 * origEnd.x,
                    y: 0.25 * origStart.y + 0.5 * origControl.y + 0.25 * origEnd.y
                )
                switch edit.handle {
                case .bend:
                    let control = AnnotationItem.curveControlPoint(start: origStart, end: origEnd, desiredMidpoint: norm)
                    updated.kind = .curve(start: origStart, control: control, end: origEnd)
                case .start:
                    let control = AnnotationItem.curveControlPoint(start: norm, end: origEnd, desiredMidpoint: origMid)
                    updated.kind = .curve(start: norm, control: control, end: origEnd)
                case .end:
                    let control = AnnotationItem.curveControlPoint(start: origStart, end: norm, desiredMidpoint: origMid)
                    updated.kind = .curve(start: origStart, control: control, end: norm)
                }
            case .arrow(let origStart, let origEnd):
                switch edit.handle {
                case .start: updated.kind = .arrow(start: norm, end: origEnd)
                case .end: updated.kind = .arrow(start: origStart, end: norm)
                case .bend: break
                }
            case .doubleArrow(let origStart, let origEnd):
                switch edit.handle {
                case .start: updated.kind = .doubleArrow(start: norm, end: origEnd)
                case .end: updated.kind = .doubleArrow(start: origStart, end: norm)
                case .bend: break
                }
            case .line(let origStart, let origEnd):
                switch edit.handle {
                case .start: updated.kind = .line(start: norm, end: origEnd)
                case .end: updated.kind = .line(start: origStart, end: norm)
                case .bend: break
                }
            default:
                break
            }
            let recordUndo = !edit.pushedUndo
            activeEndpointEdit?.pushedUndo = true
            desiredCursor(at: local).set()
            coordinator?.parent.onUpdateAnnotation(updated, recordUndo)
            needsDisplay = true
            return
        }

        if let edit = activeShapeEdit,
           let origRect = shapeNormRect(of: edit.original) {
            let recordUndo = !edit.pushedUndo
            activeShapeEdit?.pushedUndo = true
            switch edit.action {
            case .rotate(let centerView, let startMouseAngle, let initialDegrees):
                let curAngle = Double(atan2(local.y - centerView.y, local.x - centerView.x))
                var deltaAngle = curAngle - startMouseAngle
                while deltaAngle > .pi { deltaAngle -= 2.0 * .pi }
                while deltaAngle < -.pi { deltaAngle += 2.0 * .pi }
                var deg = initialDegrees + deltaAngle * 180.0 / .pi
                while deg > 180.0 { deg -= 360.0 }
                while deg <= -180.0 { deg += 360.0 }
                if event.modifierFlags.contains(.shift) {
                    deg = (deg / 15.0).rounded() * 15.0
                }
                var updated = edit.original
                updated.rotationDegrees = deg
                if case .watermark(let r, let text, .single, let fontName, let sizeRatio, let wmRot, let density) = updated.kind,
                   abs(wmRot) > 0.0001 {
                    updated.kind = .watermark(
                        rect: r,
                        text: text,
                        style: .single,
                        fontName: fontName,
                        sizeRatio: sizeRatio,
                        rotationDegrees: 0.0,
                        density: density
                    )
                }
                desiredCursor(at: local).set()
                coordinator?.parent.onUpdateAnnotation(updated, recordUndo)
                needsDisplay = true
                return

            case .resize(let handle):
                guard drawRect.width > 1, drawRect.height > 1 else { return }
                let deg = edit.original.isResizableRotatableShape ? edit.original.effectiveShapeRotationDegrees : 0.0
                let theta = CGFloat(deg * .pi / 180.0)
                let cosT = cos(theta)
                let sinT = sin(theta)

                let w0 = origRect.width * drawRect.width
                let h0 = origRect.height * drawRect.height
                let c0 = CGPoint(
                    x: drawRect.minX + origRect.midX * drawRect.width,
                    y: drawRect.minY + origRect.midY * drawRect.height
                )
                let dxV = local.x - c0.x
                let dyV = local.y - c0.y
                let lx = dxV * cosT + dyV * sinT
                let ly = -dxV * sinT + dyV * cosT

                let minSidePx: CGFloat = 14.0
                var minX = -w0 * 0.5
                var maxX = w0 * 0.5
                var minY = -h0 * 0.5
                var maxY = h0 * 0.5

                switch handle {
                case .right, .topRight, .bottomRight:
                    maxX = max(minX + minSidePx, lx)
                case .left, .topLeft, .bottomLeft:
                    minX = min(maxX - minSidePx, lx)
                case .top, .bottom:
                    break
                }
                switch handle {
                case .bottom, .bottomLeft, .bottomRight:
                    maxY = max(minY + minSidePx, ly)
                case .top, .topLeft, .topRight:
                    minY = min(maxY - minSidePx, ly)
                case .left, .right:
                    break
                }

                // 插入图片按角点拖拽时默认等比缩放（按 Shift 可自由拉伸）
                if case .imageOverlay = edit.original.kind, handle.isCorner, !event.modifierFlags.contains(.shift) {
                    let aspect = w0 / max(1e-4, h0)
                    let curW = maxX - minX
                    let curH = max(minSidePx, curW / aspect)
                    let adjW = curH * aspect
                    switch handle {
                    case .bottomRight:
                        maxX = minX + adjW; maxY = minY + curH
                    case .topRight:
                        maxX = minX + adjW; minY = maxY - curH
                    case .bottomLeft:
                        minX = maxX - adjW; maxY = minY + curH
                    case .topLeft:
                        minX = maxX - adjW; minY = maxY - curH
                    default:
                        break
                    }
                }

                let newLocalCx = (minX + maxX) * 0.5
                let newLocalCy = (minY + maxY) * 0.5
                let newCx = c0.x + (newLocalCx * cosT - newLocalCy * sinT)
                let newCy = c0.y + (newLocalCx * sinT + newLocalCy * cosT)
                let normW = (maxX - minX) / drawRect.width
                let normH = (maxY - minY) / drawRect.height
                let normCx = (newCx - drawRect.minX) / drawRect.width
                let normCy = (newCy - drawRect.minY) / drawRect.height
                let nextRect = CGRect(
                    x: normCx - normW * 0.5,
                    y: normCy - normH * 0.5,
                    width: normW,
                    height: normH
                )

                let updated = replacingShapeRect(of: edit.original, with: nextRect)
                desiredCursor(at: local).set()
                coordinator?.parent.onUpdateAnnotation(updated, recordUndo)
                needsDisplay = true
                return
            }
        }

        if activeTool == .curve, case .draggingChord(let start, _) = curvePhase {
            curvePhase = .draggingChord(start: start, currentEnd: norm)
            desiredCursor(at: local).set()
            needsDisplay = true
            return
        }

        guard var draft = activeDraftAnnotation, let start = dragStartNormalized else { return }
        switch draft.kind {
        case .freehand(var points):
            if let last = points.last, hypot(norm.x - last.x, norm.y - last.y) > 0.0025 {
                points.append(norm)
                draft.kind = .freehand(points: points)
            }
        case .pencil(var points):
            if let last = points.last, hypot(norm.x - last.x, norm.y - last.y) > 0.002 {
                points.append(norm)
                draft.kind = .pencil(points: points)
            }
        case .eraserPixel(var points):
            if let last = points.last, hypot(norm.x - last.x, norm.y - last.y) > 0.0025 {
                points.append(norm)
                draft.kind = .eraserPixel(points: points)
            }
        case .arrow:
            draft.kind = .arrow(start: start, end: norm)
        case .doubleArrow:
            draft.kind = .doubleArrow(start: start, end: norm)
        case .line:
            draft.kind = .line(start: start, end: norm)
        case .curve:
            break
        case .triangle(_, let filled):
            let r = normalizedRect(from: start, to: norm, keepAspectSquare: event.modifierFlags.contains(.shift), drawRect: drawRect)
            draft.kind = .triangle(rect: r, filled: filled)
        case .rectangle(_, let filled):
            let r = normalizedRect(from: start, to: norm, keepAspectSquare: event.modifierFlags.contains(.shift), drawRect: drawRect)
            draft.kind = .rectangle(rect: r, filled: filled)
        case .ellipse(_, let filled):
            let forceCircle = (activeTool == .circle) || event.modifierFlags.contains(.shift)
            let r = normalizedRect(from: start, to: norm, keepAspectSquare: forceCircle, drawRect: drawRect)
            draft.kind = .ellipse(rect: r, filled: filled)
        case .star(_, let filled):
            let r = normalizedRect(from: start, to: norm, keepAspectSquare: event.modifierFlags.contains(.shift), drawRect: drawRect)
            draft.kind = .star(rect: r, filled: filled)
        case .watermark(_, let text, let style, let fontName, let sizeRatio, let rot, let density):
            if style == .single {
                let r = normalizedRect(from: start, to: norm, keepAspectSquare: false, drawRect: drawRect)
                draft.kind = .watermark(rect: r, text: text, style: style, fontName: fontName, sizeRatio: sizeRatio, rotationDegrees: rot, density: density)
            }
        case .spotlight(_, let darkness, let cornerRadiusRatio):
            let r = normalizedRect(from: start, to: norm, keepAspectSquare: event.modifierFlags.contains(.shift), drawRect: drawRect)
            draft.kind = .spotlight(rect: r, darkness: darkness, cornerRadiusRatio: cornerRadiusRatio)
        case .mosaic(var points, let rect, let scale, let style):
            if rect != nil {
                let r = normalizedRect(from: start, to: norm, keepAspectSquare: false, drawRect: drawRect)
                draft.kind = .mosaic(points: [], rect: r, pixelScaleRatio: scale, style: style)
            } else {
                if let last = points.last, hypot(norm.x - last.x, norm.y - last.y) > 0.003 {
                    points.append(norm)
                    draft.kind = .mosaic(points: points, rect: nil, pixelScaleRatio: scale, style: style)
                }
            }
        case .text, .stepNumber, .imageOverlay:
            break
        }
        activeDraftAnnotation = draft
        needsDisplay = true
    }

    private func shapeNormRect(of item: AnnotationItem) -> CGRect? {
        switch item.kind {
        case .triangle(let r, _), .rectangle(let r, _), .ellipse(let r, _), .star(let r, _), .spotlight(let r, _, _), .imageOverlay(let r, _):
            return r
        case .watermark(let r, _, let style, _, _, _, _):
            return style == .single ? r : nil
        default:
            return nil
        }
    }

    private func replacingShapeRect(of item: AnnotationItem, with newRect: CGRect) -> AnnotationItem {
        var copy = item
        switch item.kind {
        case .triangle(_, let filled): copy.kind = .triangle(rect: newRect, filled: filled)
        case .rectangle(_, let filled): copy.kind = .rectangle(rect: newRect, filled: filled)
        case .ellipse(_, let filled): copy.kind = .ellipse(rect: newRect, filled: filled)
        case .star(_, let filled): copy.kind = .star(rect: newRect, filled: filled)
        case .watermark(_, let text, let style, let fontName, let sizeRatio, let rot, let density):
            copy.kind = .watermark(rect: newRect, text: text, style: style, fontName: fontName, sizeRatio: sizeRatio, rotationDegrees: rot, density: density)
        case .spotlight(_, let darkness, let cornerRadiusRatio):
            copy.kind = .spotlight(rect: newRect, darkness: darkness, cornerRadiusRatio: cornerRadiusRatio)
        case .imageOverlay(_, let wrapper): copy.kind = .imageOverlay(rect: newRect, image: wrapper)
        default: break
        }
        return copy
    }

    override func mouseUp(with event: NSEvent) {
        let shouldCommitCollage = (activeCollageDrag?.pushedUndo == true) || (activeCollageResize?.pushedUndo == true)
        let wasEditingCollage = isActivelyEditingCollageItem
        pendingExternalPhotoDragEvent = nil
        pendingExternalPhotoDragStart = nil
        isDraggingImagePan = false
        activeCollageDrag = nil
        activeCollageResize = nil
        activeCollageSnapGuides = []
        dragLastView = nil
        activeCropHandle = nil
        movingAnnotationOriginal = nil
        activeEndpointEdit = nil
        activeShapeEdit = nil
        hasPushedMoveUndo = false
        isDraggingStrokeEraser = false
        isDraggingFreeRotate = false
        hasPushedRotateUndo = false

        if shouldCommitCollage {
            coordinator?.parent.onCommitCollageLayout()
        } else if wasEditingCollage {
            needsDisplay = true
        }

        if activeTool == .curve, case .draggingChord(let start, let currentEnd) = curvePhase {
            if hypot(currentEnd.x - start.x, currentEnd.y - start.y) > 0.008 {
                let mid = CGPoint(x: (start.x + currentEnd.x) * 0.5, y: (start.y + currentEnd.y) * 0.5)
                curvePhase = .adjustingBend(start: start, end: currentEnd, bendPoint: mid)
            }
            needsDisplay = true
        }

        if var draft = activeDraftAnnotation {
            activeDraftAnnotation = nil
            // 单个水印单击直接落点生成默认尺寸框；平铺/对角线水印单击直接覆盖全图
            if case .watermark(let r, let text, let style, let fontName, let sizeRatio, let rot, let density) = draft.kind,
               style == .single,
               (r.width <= 0.015 || r.height <= 0.015),
               let start = dragStartNormalized {
                let defaultRect = CGRect(
                    x: max(0.02, min(0.68, start.x - 0.16)),
                    y: max(0.02, min(0.86, start.y - 0.05)),
                    width: 0.32,
                    height: 0.10
                )
                draft.kind = .watermark(
                    rect: defaultRect,
                    text: text,
                    style: style,
                    fontName: fontName,
                    sizeRatio: sizeRatio,
                    rotationDegrees: rot,
                    density: density
                )
            }
            if isDraftMeaningful(draft) {
                coordinator?.parent.onCommitNewAnnotation(draft)
            }
            needsDisplay = true
        }
        dragStartNormalized = nil
        if isAnnotationMode {
            let local = convert(event.locationInWindow, from: nil)
            desiredCursor(at: local).set()
        }
    }

    private func eraseStrokeIfHit(at norm: CGPoint) {
        let drawRect = imageDisplayRect()
        let imageAspect = drawRect.width / max(1.0, drawRect.height)
        let tol = max(0.015, eraserWidthRatio * 2.2)
        if let hit = annotations.last(where: {
            $0.isErasableBrushStroke && $0.hitTest(normalizedPoint: norm, tolerance: tol, imageAspect: imageAspect)
        }) {
            coordinator?.parent.onDeleteAnnotationByID(hit.id)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let fr = window?.firstResponder {
            if fr is NSTextView {
                return super.performKeyEquivalent(with: event)
            }
            if let overlay = liveTextOverlayView,
               let responderView = fr as? NSView,
               responderView.isDescendant(of: overlay) {
                return super.performKeyEquivalent(with: event)
            }
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "z" {
            if isAnnotationMode || isEditingSession {
                coordinator?.parent.onUndo()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
            if isAnnotationMode || isEditingSession {
                coordinator?.parent.onRedo()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c" {
            coordinator?.parent.onCopyImage()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if isAnnotationMode {
            if event.keyCode == 53 {
                if curvePhase != nil { // ESC 取消正在绘制的曲线
                    curvePhase = nil
                    needsDisplay = true
                    return
                }
                if selectedAnnotationID != nil {
                    selectedAnnotationID = nil
                    coordinator?.parent.selectedAnnotationID = nil
                    needsDisplay = true
                    return
                }
            }
            if (event.keyCode == 36 || event.keyCode == 76),
               case .adjustingBend(let start, let end, let bendPoint) = curvePhase {
                commitCurve(start: start, end: end, bendPoint: bendPoint)
                updateCursorAtCurrentMouse()
                return
            }
            if event.keyCode == 51 || event.keyCode == 117 {
                coordinator?.parent.onDeleteSelectedAnnotation()
                return
            }
        }

        if !isAnnotationMode && !isEditingSession {
            if event.charactersIgnoringModifiers == "0" {
                fitToWindow()
                return
            }
            if event.charactersIgnoringModifiers == "1" {
                zoomToActualSize()
                return
            }
        }

        switch event.keyCode {
        case 123:
            if !isAnnotationMode && !isEditingSession {
                coordinator?.parent.onPreviousImage()
            }
        case 124:
            if !isAnnotationMode && !isEditingSession {
                coordinator?.parent.onNextImage()
            }
        default:
            super.keyDown(with: event)
        }
    }

    private func normalizedRect(from p1: CGPoint, to p2: CGPoint, keepAspectSquare: Bool, drawRect: CGRect) -> CGRect {
        var dx = p2.x - p1.x
        var dy = p2.y - p1.y
        if keepAspectSquare, drawRect.width > 1, drawRect.height > 1 {
            let pxW = abs(dx * drawRect.width)
            let pxH = abs(dy * drawRect.height)
            let sidePx = max(pxW, pxH)
            dx = (dx >= 0 ? 1 : -1) * (sidePx / drawRect.width)
            dy = (dy >= 0 ? 1 : -1) * (sidePx / drawRect.height)
        }
        let end = CGPoint(x: max(0, min(1, p1.x + dx)), y: max(0, min(1, p1.y + dy)))
        return CGRect(
            x: min(p1.x, end.x),
            y: min(p1.y, end.y),
            width: abs(end.x - p1.x),
            height: abs(end.y - p1.y)
        )
    }

    private func isDraftMeaningful(_ item: AnnotationItem) -> Bool {
        switch item.kind {
        case .freehand(let points), .pencil(let points):
            return points.count >= 2
        case .eraserPixel(let points):
            return !points.isEmpty && annotations.contains(where: { $0.isErasableBrushStroke })
        case .arrow(let a, let b), .doubleArrow(let a, let b), .line(let a, let b), .curve(let a, _, let b):
            return hypot(b.x - a.x, b.y - a.y) > 0.008
        case .triangle(let r, _), .rectangle(let r, _), .ellipse(let r, _), .star(let r, _), .spotlight(let r, _, _):
            return r.width > 0.008 && r.height > 0.008
        case .watermark(let r, let text, let style, _, _, _, _):
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return false }
            return style == .single ? (r.width > 0.008 && r.height > 0.008) : true
        case .mosaic(let points, let r, _, _):
            if let rect = r { return rect.width > 0.008 && rect.height > 0.008 }
            return !points.isEmpty
        case .text(_, let t, _, _, _, _, _):
            return !t.isEmpty
        case .stepNumber:
            return true
        case .imageOverlay(let r, _):
            return r.width > 0.01 && r.height > 0.01
        }
    }

    /// 仅命中四个角裁剪按钮或四条裁剪边线时执行裁剪，其余区域执行旋转（Mac 原生照片风格）
    private func hitTestCropCornerOrLine(atViewPoint pt: CGPoint, drawRect: CGRect) -> CropHandle? {
        let cr = CGRect(
            x: drawRect.origin.x + draftCropRect.minX * drawRect.width,
            y: drawRect.origin.y + draftCropRect.minY * drawRect.height,
            width: draftCropRect.width * drawRect.width,
            height: draftCropRect.height * drawRect.height
        )
        let cornerTol: CGFloat = 16
        let lineTol: CGFloat = 10
        let nearLeft = abs(pt.x - cr.minX) <= cornerTol
        let nearRight = abs(pt.x - cr.maxX) <= cornerTol
        let nearTop = abs(pt.y - cr.minY) <= cornerTol
        let nearBottom = abs(pt.y - cr.maxY) <= cornerTol

        if nearLeft && nearTop { return .topLeft }
        if nearRight && nearTop { return .topRight }
        if nearRight && nearBottom { return .bottomRight }
        if nearLeft && nearBottom { return .bottomLeft }

        if abs(pt.y - cr.minY) <= lineTol && pt.x >= cr.minX + cornerTol && pt.x <= cr.maxX - cornerTol { return .top }
        if abs(pt.y - cr.maxY) <= lineTol && pt.x >= cr.minX + cornerTol && pt.x <= cr.maxX - cornerTol { return .bottom }
        if abs(pt.x - cr.minX) <= lineTol && pt.y >= cr.minY + cornerTol && pt.y <= cr.maxY - cornerTol { return .left }
        if abs(pt.x - cr.maxX) <= lineTol && pt.y >= cr.minY + cornerTol && pt.y <= cr.maxY - cornerTol { return .right }
        return nil
    }

    private func updateDraftCropRect(handle: CropHandle, currentNorm: CGPoint, startNorm: CGPoint) {
        let minSize: CGFloat = 0.06
        let initRect = cropDragInitialRect
        var rect = initRect
        let dx = currentNorm.x - startNorm.x
        let dy = currentNorm.y - startNorm.y

        switch handle {
        case .inside:
            let nx = max(0, min(1.0 - rect.width, rect.minX + dx))
            let ny = max(0, min(1.0 - rect.height, rect.minY + dy))
            rect.origin = CGPoint(x: nx, y: ny)
        case .topLeft:
            let newMinX = min(rect.maxX - minSize, max(0, rect.minX + dx))
            let newMinY = min(rect.maxY - minSize, max(0, rect.minY + dy))
            rect = CGRect(x: newMinX, y: newMinY, width: rect.maxX - newMinX, height: rect.maxY - newMinY)
        case .topRight:
            let newMaxX = max(rect.minX + minSize, min(1, rect.maxX + dx))
            let newMinY = min(rect.maxY - minSize, max(0, rect.minY + dy))
            rect = CGRect(x: rect.minX, y: newMinY, width: newMaxX - rect.minX, height: rect.maxY - newMinY)
        case .bottomRight:
            let newMaxX = max(rect.minX + minSize, min(1, rect.maxX + dx))
            let newMaxY = max(rect.minY + minSize, min(1, rect.maxY + dy))
            rect = CGRect(x: rect.minX, y: rect.minY, width: newMaxX - rect.minX, height: newMaxY - rect.minY)
        case .bottomLeft:
            let newMinX = min(rect.maxX - minSize, max(0, rect.minX + dx))
            let newMaxY = max(rect.minY + minSize, min(1, rect.maxY + dy))
            rect = CGRect(x: newMinX, y: rect.minY, width: rect.maxX - newMinX, height: newMaxY - rect.minY)
        case .top:
            let newMinY = min(rect.maxY - minSize, max(0, rect.minY + dy))
            rect = CGRect(x: rect.minX, y: newMinY, width: rect.width, height: rect.maxY - newMinY)
        case .bottom:
            let newMaxY = max(rect.minY + minSize, min(1, rect.maxY + dy))
            rect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: newMaxY - rect.minY)
        case .left:
            let newMinX = min(rect.maxX - minSize, max(0, rect.minX + dx))
            rect = CGRect(x: newMinX, y: rect.minY, width: rect.maxX - newMinX, height: rect.height)
        case .right:
            let newMaxX = max(rect.minX + minSize, min(1, rect.maxX + dx))
            rect = CGRect(x: rect.minX, y: rect.minY, width: newMaxX - rect.minX, height: rect.height)
        }

        if handle != .inside, let rawRatio = cropAspectPreset.ratio, let cg = baseCGImage, cg.width > 0, cg.height > 0 {
            let targetRatio = isCropAspectPortrait ? (1.0 / rawRatio) : rawRatio
            let imgAspect = CGFloat(cg.width) / CGFloat(cg.height)
            let normRatio = targetRatio / imgAspect

            let minW = max(minSize, minSize * normRatio)
            let minH = max(minSize, minSize / normRatio)

            func clampWidthAndHeight(wCand: CGFloat, maxW: CGFloat, maxH: CGFloat) -> (CGFloat, CGFloat) {
                var w = min(maxW, max(minW, wCand))
                var h = w / normRatio
                if h > maxH {
                    h = maxH
                    w = h * normRatio
                }
                if w > maxW {
                    w = maxW
                    h = w / normRatio
                }
                if h < minH {
                    h = min(maxH, minH)
                    w = h * normRatio
                }
                return (w, h)
            }

            switch handle {
            case .left, .right:
                let anchorX = (handle == .left) ? initRect.maxX : initRect.minX
                let availW = (handle == .left) ? anchorX : (1.0 - anchorX)
                let (w, h) = clampWidthAndHeight(wCand: rect.width, maxW: availW, maxH: 1.0)
                let y = max(0, min(1.0 - h, initRect.midY - h * 0.5))
                let x = (handle == .left) ? (anchorX - w) : anchorX
                rect = CGRect(x: x, y: y, width: w, height: h)

            case .top, .bottom:
                let anchorY = (handle == .top) ? initRect.maxY : initRect.minY
                let availH = (handle == .top) ? anchorY : (1.0 - anchorY)
                let (w, h) = clampWidthAndHeight(wCand: rect.height * normRatio, maxW: 1.0, maxH: availH)
                let x = max(0, min(1.0 - w, initRect.midX - w * 0.5))
                let y = (handle == .top) ? (anchorY - h) : anchorY
                rect = CGRect(x: x, y: y, width: w, height: h)

            case .topLeft:
                let anchorX = initRect.maxX, anchorY = initRect.maxY
                let (w, h) = clampWidthAndHeight(wCand: max(rect.width, rect.height * normRatio), maxW: anchorX, maxH: anchorY)
                rect = CGRect(x: anchorX - w, y: anchorY - h, width: w, height: h)

            case .topRight:
                let anchorX = initRect.minX, anchorY = initRect.maxY
                let (w, h) = clampWidthAndHeight(wCand: max(rect.width, rect.height * normRatio), maxW: 1.0 - anchorX, maxH: anchorY)
                rect = CGRect(x: anchorX, y: anchorY - h, width: w, height: h)

            case .bottomRight:
                let anchorX = initRect.minX, anchorY = initRect.minY
                let (w, h) = clampWidthAndHeight(wCand: max(rect.width, rect.height * normRatio), maxW: 1.0 - anchorX, maxH: 1.0 - anchorY)
                rect = CGRect(x: anchorX, y: anchorY, width: w, height: h)

            case .bottomLeft:
                let anchorX = initRect.maxX, anchorY = initRect.minY
                let (w, h) = clampWidthAndHeight(wCand: max(rect.width, rect.height * normRatio), maxW: anchorX, maxH: 1.0 - anchorY)
                rect = CGRect(x: anchorX - w, y: anchorY, width: w, height: h)

            case .inside:
                break
            }
        }

        draftCropRect = rect
        DispatchQueue.main.async { [weak self] in
            self?.coordinator?.parent.draftCropRect = rect
        }
    }

    // MARK: - Drag & Drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: nil) {
            return .copy
        }
        return []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty else {
            return false
        }
        if isCollageMode {
            coordinator?.parent.onDropCollageURLs(urls)
        } else {
            coordinator?.parent.onDropURLs(urls)
        }
        return true
    }

    // MARK: - Apple Native VisionKit Live Text Overlay & Right-Click Context Menu

    private func drawLiveTextHighlightMask(in ctx: CGContext, drawRect: CGRect) {
        let cutoutRects: [CGRect] = ocrTextBoxes.compactMap { box in
            let raw = CGRect(
                x: drawRect.minX + box.minX * drawRect.width,
                y: drawRect.minY + box.minY * drawRect.height,
                width: box.width * drawRect.width,
                height: box.height * drawRect.height
            )
            let padded = raw.insetBy(dx: -5, dy: -3).intersection(drawRect)
            return (padded.width > 1 && padded.height > 1) ? padded : nil
        }
        guard !cutoutRects.isEmpty else { return }

        ctx.saveGState()
        ctx.beginTransparencyLayer(in: drawRect, auxiliaryInfo: nil)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.50).cgColor)
        ctx.fill(drawRect)

        ctx.setBlendMode(.clear)
        for rect in cutoutRects {
            let corner = min(6.0, min(rect.width, rect.height) * 0.35)
            let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
        }
        ctx.setBlendMode(.normal)
        ctx.endTransparencyLayer()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.28).cgColor)
        ctx.setLineWidth(0.9)
        for rect in cutoutRects {
            let corner = min(6.0, min(rect.width, rect.height) * 0.35)
            let path = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)
            ctx.addPath(path)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    func syncLiveTextOverlay() {
        let shouldShow = isLiveTextOCREnabled && !isAnnotationMode && liveTextAnalysis != nil
        if shouldShow {
            let overlay: ImageAnalysisOverlayView
            if let existing = liveTextOverlayView {
                overlay = existing
            } else {
                let v = ImageAnalysisOverlayView()
                v.delegate = self
                v.preferredInteractionTypes = [.textSelection, .dataDetectors]
                v.selectableItemsHighlighted = false
                v.isSupplementaryInterfaceHidden = false
                addSubview(v)
                liveTextOverlayView = v
                overlay = v
            }
            if overlay.analysis !== liveTextAnalysis {
                overlay.analysis = liveTextAnalysis
            }
            overlay.isHidden = false
            overlay.frame = imageDisplayRect()
            overlay.setContentsRectNeedsUpdate()
        } else {
            liveTextOverlayView?.analysis = nil
            liveTextOverlayView?.isHidden = true
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(convert(point, from: superview)) else { return nil }
        if let overlay = liveTextOverlayView, !overlay.isHidden, isLiveTextOCREnabled, !isAnnotationMode, !ocrTextBoxes.isEmpty {
            let local = convert(point, from: superview)
            let ptInOverlay = overlay.convert(local, from: self)
            if overlay.frame.contains(local),
               overlay.hasActiveTextSelection
                || overlay.hasInteractiveItem(at: ptInOverlay)
                || isPointNearOCRText(local, drawRect: overlay.frame, padding: 14) {
                if let sub = super.hitTest(point), sub !== self {
                    return sub
                }
                return overlay
            }
        }
        return self
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard baseCGImage != nil else { return super.menu(for: event) }
        return buildImageContextMenu()
    }

    private func buildImageContextMenu() -> NSMenu {
        let menu = NSMenu(title: "图片操作")
        menu.autoenablesItems = false

        func addItem(_ title: String, icon: String, action: ImageCanvasContextAction, enabled: Bool = true, key: String = "", state: NSControl.StateValue = .off) {
            let item = NSMenuItem(title: title, action: #selector(handleContextMenuItem(_:)), keyEquivalent: key)
            item.target = self
            item.tag = action.rawValue
            item.isEnabled = enabled
            item.state = state
            if let img = NSImage(systemSymbolName: icon, accessibilityDescription: title) {
                item.image = img
            }
            menu.addItem(item)
        }

        addItem("复制图像", icon: "doc.on.doc", action: .copyImage)
        addItem(
            isLiveTextOCREnabled ? "关闭实况文本 (OCR)" : "识别图中文字 (Apple OCR)",
            icon: "text.viewfinder",
            action: .toggleOCR,
            enabled: !isAnnotationMode,
            state: isLiveTextOCREnabled ? .on : .off
        )
        if !ocrExtractedText.isEmpty {
            addItem("复制全部识别文字", icon: "doc.on.clipboard", action: .copyAllOCRText)
        }

        menu.addItem(.separator())

        addItem("快速标注", icon: "pencil.tip.crop.circle", action: .enterAnnotation, enabled: !isAnnotationMode && !isEditingSession)
        addItem("高级编辑", icon: "slider.horizontal.3", action: .enterAdvancedEdit, enabled: !isAnnotationMode && !isEditingSession)
        addItem("拼图", icon: "rectangle.split.2x2", action: .enterCollage, enabled: !isAnnotationMode && !isEditingSession)
        addItem(isAutoEnhanced ? "取消自动增强" : "自动增强", icon: "wand.and.stars", action: .toggleAutoEnhance, enabled: !isAnnotationMode, state: isAutoEnhanced ? .on : .off)

        let transformItem = NSMenuItem(title: "旋转与翻转", action: nil, keyEquivalent: "")
        if let img = NSImage(systemSymbolName: "rotate.right", accessibilityDescription: "旋转与翻转") {
            transformItem.image = img
        }
        let sub = NSMenu(title: "旋转与翻转")
        let addSub: (String, String, ImageCanvasContextAction) -> Void = { t, ic, act in
            let it = NSMenuItem(title: t, action: #selector(self.handleContextMenuItem(_:)), keyEquivalent: "")
            it.target = self
            it.tag = act.rawValue
            it.image = NSImage(systemSymbolName: ic, accessibilityDescription: t)
            sub.addItem(it)
        }
        addSub("逆时针旋转 90°", "rotate.left", .rotateLeft90)
        addSub("顺时针旋转 90°", "rotate.right", .rotateRight90)
        sub.addItem(.separator())
        addSub("水平翻转", "arrow.left.and.right.righttriangle.left.righttriangle.right", .flipHorizontal)
        addSub("垂直翻转", "arrow.up.and.down.righttriangle.up.righttriangle.down", .flipVertical)
        transformItem.submenu = sub
        menu.addItem(transformItem)

        menu.addItem(.separator())

        addItem("适应窗口大小", icon: "arrow.up.left.and.arrow.down.right", action: .fitToWindow)
        addItem("实际像素大小 (1:1)", icon: "1.magnifyingglass", action: .actualSize)
        addItem("钉在屏幕上 (置顶贴图)", icon: "pin", action: .pinToScreen)

        menu.addItem(.separator())

        addItem(isCurrentFavorite ? "取消收藏" : "收藏此照片", icon: isCurrentFavorite ? "heart.fill" : "heart", action: .toggleFavorite, state: isCurrentFavorite ? .on : .off)
        addItem("另存为...", icon: "square.and.arrow.down.on.square", action: .saveAs)
        addItem("另存为 PDF...", icon: "doc.richtext", action: .saveAsPDF)
        addItem("高级 PDF...", icon: "doc.on.doc", action: .openAdvancedPDF)
        addItem("打印...", icon: "printer", action: .printImage)
        addItem("移动到...", icon: "folder.badge.arrow.right", action: .moveToFolder, enabled: hasFileURL && !isAnnotationMode && !isEditingSession)
        addItem("在访达中显示", icon: "folder", action: .revealInFinder, enabled: hasFileURL)
        addItem("删除（移入废纸篓）", icon: "trash", action: .trashImage, enabled: !isAnnotationMode && !isEditingSession)

        menu.addItem(.separator())

        addItem("打开图片或文件夹...", icon: "folder.badge.plus", action: .openFilesOrFolder, enabled: !isAnnotationMode && !isEditingSession)
        addItem("加载内置演示相册", icon: "photo.stack", action: .loadDemoGallery, enabled: !isAnnotationMode && !isEditingSession)
        addItem("图片设置...", icon: "gearshape", action: .openImageSettings)

        return menu
    }

    @objc private func handleContextMenuItem(_ sender: NSMenuItem) {
        guard let act = ImageCanvasContextAction(rawValue: sender.tag) else { return }
        if isEditingInlineText {
            switch act {
            case .rotateLeft90, .rotateRight90, .flipHorizontal, .flipVertical:
                coordinator?.parent.onCommitInlineText()
            default:
                break
            }
        }
        coordinator?.parent.onContextAction(act)
    }
}

extension CanvasNSView: ImageAnalysisOverlayViewDelegate {
    func contentsRect(for overlayView: ImageAnalysisOverlayView) -> CGRect {
        CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    func overlayView(
        _ overlayView: ImageAnalysisOverlayView,
        shouldBeginAt point: CGPoint,
        forAnalysisType analysisType: ImageAnalysisOverlayView.InteractionTypes
    ) -> Bool {
        if analysisType.contains(.textSelection) {
            return true
        }
        return overlayView.hasInteractiveItem(at: point)
    }

    func overlayView(
        _ overlayView: ImageAnalysisOverlayView,
        updatedMenuFor menu: NSMenu,
        for event: NSEvent,
        at point: CGPoint
    ) -> NSMenu {
        if overlayView.hasActiveTextSelection || overlayView.hasInteractiveItem(at: point) {
            if !ocrExtractedText.isEmpty {
                menu.addItem(.separator())
                let copyAll = NSMenuItem(title: "复制全部识别文字", action: #selector(handleContextMenuItem(_:)), keyEquivalent: "")
                copyAll.target = self
                copyAll.tag = ImageCanvasContextAction.copyAllOCRText.rawValue
                menu.addItem(copyAll)
            }
            return menu
        }
        return buildImageContextMenu()
    }
}

// MARK: - 原生拖拽单张照片到桌面 / 访达 / 第三方 App（与系统「照片」App 一致）

extension CanvasNSView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        activeFilePromiseDelegate = nil
        window?.isMovable = true
        NotificationCenter.default.post(name: MainWindowInteractionGuard.externalDragDidEndNotification, object: nil)
    }

    private func beginExternalPhotoDragSession(with downEvent: NSEvent, atViewPoint localPt: CGPoint) {
        guard let cg = baseCGImage else { return }

        let writer: NSPasteboardWriting
        if let entry = currentEntry,
           let url = entry.url,
           FileManager.default.fileExists(atPath: url.path) {
            writer = url as NSURL
            activeFilePromiseDelegate = nil
        } else if let entry = currentEntry {
            let delegate = PlanePhotoFilePromiseDelegate(entry: entry, fallbackCGImage: cg)
            delegate.retainUntilDelivery()
            activeFilePromiseDelegate = delegate
            writer = NSFilePromiseProvider(fileType: delegate.preferredFileTypeIdentifier, delegate: delegate)
        } else {
            let fallbackEntry = PhotoEntry(
                id: "drag_fallback",
                url: nil,
                phAssetLocalIdentifier: nil,
                title: "Plane_Image.png",
                dateString: "",
                captureDate: Date(),
                fileSizeBytes: 0,
                formatBadge: "PNG",
                dimensionsString: "",
                fileSizeString: "",
                cameraModelString: "",
                lensAndExposureString: "",
                colorSpaceString: "",
                locationOrPathString: "",
                aspectRatio: CGFloat(cg.width) / max(1, CGFloat(cg.height)),
                demoPalette: nil
            )
            let delegate = PlanePhotoFilePromiseDelegate(entry: fallbackEntry, fallbackCGImage: cg)
            delegate.retainUntilDelivery()
            activeFilePromiseDelegate = delegate
            writer = NSFilePromiseProvider(fileType: delegate.preferredFileTypeIdentifier, delegate: delegate)
        }

        let dragItem = NSDraggingItem(pasteboardWriter: writer)
        let maxPreviewSide: CGFloat = 180
        let imgW = max(1, CGFloat(cg.width))
        let imgH = max(1, CGFloat(cg.height))
        let scale = min(maxPreviewSide / imgW, maxPreviewSide / imgH)
        let previewSize = NSSize(width: max(48, (imgW * scale).rounded()), height: max(48, (imgH * scale).rounded()))
        let previewImage = makeDragPreviewNSImage(from: cg, size: previewSize)
        let dragFrame = NSRect(
            x: localPt.x - previewSize.width * 0.5,
            y: localPt.y - previewSize.height * 0.5,
            width: previewSize.width,
            height: previewSize.height
        )
        dragItem.setDraggingFrame(dragFrame, contents: previewImage)
        beginDraggingSession(with: [dragItem], event: downEvent, source: self)
    }

    private func makeDragPreviewNSImage(from cg: CGImage, size: NSSize) -> NSImage {
        let img = NSImage(size: size)
        img.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        path.addClip()
        NSImage(cgImage: cg, size: size).draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.94)
        NSColor.white.withAlphaComponent(0.35).setStroke()
        path.lineWidth = 1.2
        path.stroke()
        img.unlockFocus()
        return img
    }
}
