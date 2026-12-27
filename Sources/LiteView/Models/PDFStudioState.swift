import AppKit
import CoreGraphics
import CoreImage
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import Vision

// MARK: - PDF 页面规格、压缩与选项卡枚举

enum PDFPageSizePreset: String, CaseIterable, Identifiable, Equatable {
    case a4 = "A4"
    case a3 = "A3"
    case a5 = "A5"
    case b5 = "B5"
    case letter = "Letter"
    case legal = "Legal"
    case slide16x9 = "16:9 演示"
    case fitImage = "自适应图片"

    var id: String { rawValue }

    /// 纵向默认尺寸（72 pt / inch）
    var portraitPoints: CGSize {
        switch self {
        case .a4: return CGSize(width: 595.28, height: 841.89)
        case .a3: return CGSize(width: 841.89, height: 1190.55)
        case .a5: return CGSize(width: 419.53, height: 595.28)
        case .b5: return CGSize(width: 498.90, height: 708.66)
        case .letter: return CGSize(width: 612.0, height: 792.0)
        case .legal: return CGSize(width: 612.0, height: 1008.0)
        case .slide16x9: return CGSize(width: 960.0, height: 540.0)
        case .fitImage: return CGSize(width: 595.28, height: 841.89)
        }
    }

    var subtitle: String {
        switch self {
        case .a4: return "210 × 297 mm"
        case .a3: return "297 × 420 mm"
        case .a5: return "148 × 210 mm"
        case .b5: return "176 × 250 mm"
        case .letter: return "8.5 × 11 in"
        case .legal: return "8.5 × 14 in"
        case .slide16x9: return "宽屏 16:9"
        case .fitImage: return "按首图比例"
        }
    }

    var supportsOrientationToggle: Bool {
        self != .slide16x9 && self != .fitImage
    }
}

enum PDFPageOrientation: String, CaseIterable, Identifiable, Equatable {
    case portrait = "纵向"
    case landscape = "横向"

    var id: String { rawValue }
}

/// 与 Plane 高级编辑面板完全一致的 5 标签结构（原「规格」改为「页面」）
enum PDFStudioTab: String, CaseIterable, Identifiable {
    case markup = "标注"
    case adjust = "调整"
    case filter = "滤镜"
    case crop = "裁剪"
    case page = "页面"

    var id: String { rawValue }
}

enum PDFImageResolutionOption: String, CaseIterable, Identifiable, Equatable {
    case original = "原始"
    case dpi300 = "300 DPI"
    case dpi150 = "150 DPI"
    case dpi96 = "96 DPI"

    var id: String { rawValue }

    var maxDPI: CGFloat? {
        switch self {
        case .original: return nil
        case .dpi300: return 300
        case .dpi150: return 150
        case .dpi96: return 96
        }
    }
}

struct PDFExportCompressionSpec: Equatable {
    var compressionMode: ImageCompressionMode = .quality
    /// 画质（0.15...1.0，1.0 表示无损/最高画质）
    var quality: Double = 0.90
    var hasCustomQuality: Bool = false
    /// 目标整份 PDF 体积上限（KB）
    var targetMaxKilobytes: Int = 2048
    /// 嵌入图像 DPI 上限
    var resolution: PDFImageResolutionOption = .original
    /// 导出时移除位置与相机元数据
    var stripMetadata: Bool = false

    var isDefault: Bool {
        compressionMode == .quality
            && !hasCustomQuality
            && resolution == .original
            && !stripMetadata
    }
}

enum PDFImageAlignAction {
    case alignLeft
    case alignCenterHorizontal
    case alignRight
    case alignTop
    case alignCenterVertical
    case alignBottom
    case centerOnPage
    case fitToMargins
}

// MARK: - PDF 页面放置图片项

struct PDFPlacedImageItem: Identifiable, Equatable {
    let id: UUID
    var title: String
    var sourceURL: URL?
    var originalCGImage: CGImage
    var sourceCIImage: CIImage
    var editState: ImageEditState
    /// 在页面坐标系中的归一化矩形 [0, 1] × [0, 1]（左上角原点）
    var normalizedFrame: CGRect
    var renderedCGImage: CGImage
    var renderVersion: Int = 0
    /// 抠图缓存（恢复背景时免重算）
    var removedBGCGImage: CGImage? = nil

    static func == (lhs: PDFPlacedImageItem, rhs: PDFPlacedImageItem) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.editState == rhs.editState
            && lhs.normalizedFrame == rhs.normalizedFrame
            && lhs.renderVersion == rhs.renderVersion
    }

    var effectiveAspectRatio: CGFloat {
        let w = CGFloat(max(1, renderedCGImage.width))
        let h = CGFloat(max(1, renderedCGImage.height))
        return w / h
    }

    init(
        id: UUID = UUID(),
        title: String,
        sourceURL: URL? = nil,
        originalCGImage: CGImage,
        removedBGCGImage: CGImage? = nil,
        editState: ImageEditState = ImageEditState(),
        normalizedFrame: CGRect = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84)
    ) {
        self.id = id
        self.title = title
        self.sourceURL = sourceURL
        self.originalCGImage = originalCGImage
        self.removedBGCGImage = removedBGCGImage
        let ci = CIImage(cgImage: originalCGImage)
        self.sourceCIImage = ci
        self.editState = editState
        self.normalizedFrame = normalizedFrame
        let baseCI: CIImage = (editState.isBackgroundRemoved ? removedBGCGImage.map(CIImage.init(cgImage:)) : nil) ?? ci
        if editState.isClean {
            self.renderedCGImage = originalCGImage
        } else {
            self.renderedCGImage = ImagePipelineRenderer.shared.renderFinalCGImage(source: baseCI, state: editState) ?? originalCGImage
        }
    }

    mutating func rerender() {
        let baseCI: CIImage
        if editState.isBackgroundRemoved, let removed = removedBGCGImage {
            baseCI = CIImage(cgImage: removed)
        } else {
            baseCI = sourceCIImage
        }
        if editState.isClean {
            renderedCGImage = originalCGImage
        } else if let rendered = ImagePipelineRenderer.shared.renderFinalCGImage(source: baseCI, state: editState) {
            renderedCGImage = rendered
        }
        renderVersion &+= 1
    }
}

// MARK: - PDF 页面模型（含多图图层 + 全页矢量/画笔/文本/水印/马赛克标注层）

struct PDFStudioPage: Identifiable, Equatable {
    let id: UUID
    var sizePreset: PDFPageSizePreset
    var orientation: PDFPageOrientation
    /// 页边距（pt，0...72）
    var marginPt: CGFloat
    /// 页面背景色（默认纯白）
    var backgroundColor: RGBAColor
    var items: [PDFPlacedImageItem]
    /// 全页标注层（坐标系为整页 [0, 1] × [0, 1]，左上角原点）
    var annotations: [AnnotationItem]

    init(
        id: UUID = UUID(),
        sizePreset: PDFPageSizePreset = .a4,
        orientation: PDFPageOrientation = .portrait,
        marginPt: CGFloat = 28,
        backgroundColor: RGBAColor = RGBAColor(red: 1, green: 1, blue: 1, alpha: 1),
        items: [PDFPlacedImageItem] = [],
        annotations: [AnnotationItem] = []
    ) {
        self.id = id
        self.sizePreset = sizePreset
        self.orientation = orientation
        self.marginPt = marginPt
        self.backgroundColor = backgroundColor
        self.items = items
        self.annotations = annotations
    }

    var pageSizePoints: CGSize {
        if sizePreset == .fitImage, let first = items.first {
            let imgW = CGFloat(max(1, first.renderedCGImage.width))
            let imgH = CGFloat(max(1, first.renderedCGImage.height))
            let maxEdge: CGFloat = 841.89
            if imgW >= imgH {
                return CGSize(width: maxEdge, height: max(200, (maxEdge * imgH / imgW).rounded()))
            } else {
                return CGSize(width: max(200, (maxEdge * imgW / imgH).rounded()), height: maxEdge)
            }
        }
        let base = sizePreset.portraitPoints
        if sizePreset.supportsOrientationToggle && orientation == .landscape {
            return CGSize(width: base.height, height: base.width)
        }
        return base
    }

    var pageAspectRatio: CGFloat {
        let s = pageSizePoints
        return max(0.2, s.width / max(1, s.height))
    }

    var sizeSummaryText: String {
        if sizePreset == .fitImage {
            let s = pageSizePoints
            return "自适应 (\(Int(s.width)) × \(Int(s.height)) pt)"
        }
        if sizePreset == .slide16x9 {
            return "16:9 演示"
        }
        return "\(sizePreset.rawValue) \(orientation.rawValue)"
    }
}

// MARK: - PDF 高级排版编辑器状态

@MainActor
final class PDFStudioState: ObservableObject, PictureAdjustmentHost {
    @Published var pages: [PDFStudioPage] = []
    @Published var selectedPageID: UUID
    @Published var selectedImageID: UUID? {
        didSet {
            if selectedImageID != oldValue {
                cropAspectPreset = .free
                isCropAspectPortrait = false
                syncDraftCropToSelectedImage()
                refreshSelectedImageEditorAssets()
            }
        }
    }
    @Published var activeTab: PDFStudioTab = .page {
        didSet {
            if oldValue == .markup && activeTab != .markup {
                commitInlineTextIfNeeded()
                selectedAnnotationID = nil
            }
            if activeTab == .crop {
                syncDraftCropToSelectedImage()
            } else if activeTab == .page {
                refreshEstimatedPDFSize(debounced: false)
            }
        }
    }

    /// 画布缩放倍率
    @Published var canvasZoom: CGFloat = 1.0

    /// 三项独立磁吸开关（居中吸附 / 图片之间吸附 / 边距吸附）
    @Published var snapToCenter: Bool = true
    @Published var snapBetweenImages: Bool = true
    @Published var snapToMargins: Bool = true

    var isAnySnapEnabled: Bool {
        snapToCenter || snapBetweenImages || snapToMargins
    }

    var isAllSnapEnabled: Bool {
        snapToCenter && snapBetweenImages && snapToMargins
    }

    func toggleAllSnap() {
        if isAnySnapEnabled {
            snapToCenter = false
            snapBetweenImages = false
            snapToMargins = false
            showToast("已关闭全部吸附")
        } else {
            snapToCenter = true
            snapBetweenImages = true
            snapToMargins = true
            showToast("已启用全部吸附")
        }
    }

    // MARK: - 全页标注工具状态（与高级编辑标注栏 100% 对齐）

    @Published var activeAnnotationTool: AnnotationTool = .select
    @Published var selectedAnnotationID: UUID? = nil
    @Published var annotationColor: RGBAColor = RGBAColor.defaultBlue
    @Published var annotationLineWidthRatio: CGFloat = 0.0055
    @Published var annotationLineStyle: AnnotationLineStyle = .solid
    @Published var annotationFillShape: Bool = false
    @Published var annotationOpacity: CGFloat = 1.0
    @Published var rectangleCornerRadiusRatio: CGFloat = 0.0
    @Published var watermarkText: String = "Plane"
    @Published var watermarkStyle: WatermarkStyle = .tiled
    @Published var watermarkFontName: String = "PingFang SC"
    @Published var watermarkSizeRatio: CGFloat = 0.036
    @Published var watermarkRotationDegrees: Double = -28.0
    @Published var watermarkOpacity: CGFloat = 0.35
    @Published var watermarkDensity: CGFloat = 1.0
    @Published var spotlightDarkness: CGFloat = 0.58
    @Published var spotlightCornerRadiusRatio: CGFloat = 0.08
    @Published var mosaicStyle: MosaicStyle = .pixellate
    @Published var mosaicPixelScaleRatio: CGFloat = 0.024
    @Published var eraserMode: EraserMode = .pixel
    @Published var eraserWidthRatio: CGFloat = 0.009
    @Published var textFontName: String = "PingFang SC"
    /// 与高级编辑完全一致的字号点值（默认 24pt，配合 AnnotationRenderer.resolvedTextFont 保持预览与提交 100% 一致）
    @Published var textFontSize: CGFloat = 24.0
    @Published var textIsBold: Bool = false
    @Published var textIsItalic: Bool = false
    @Published var stepNumberStyle: StepNumberStyle = .outlinedCircle
    @Published var stepNumberFontName: String = "PingFang SC"
    @Published var stepNumberSizeRatio: CGFloat = 0.024
    @Published var nextStepNumber: Int = 1
    @Published var pendingManualStepNumber: Int? = nil

    /// 内联富文本标注编辑态（与高级编辑 InlineAnnotationTextEditor & RichSyncTextEditor 完全一致）
    @Published var editingTextNormalizedOrigin: CGPoint? = nil
    @Published var editingTextExistingID: UUID? = nil
    @Published var editingTextContent: String = ""
    @Published var editingTextSpans: [TextStyleSpan] = []
    @Published var activeTextSelectionRange: NSRange = NSRange(location: 0, length: 0)

    /// 裁剪状态（作用于选中图片）
    @Published var draftCropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @Published var cropAspectPreset: CropAspectPreset = .free
    @Published var isCropAspectPortrait: Bool = false
    @Published var isRemovingBackground: Bool = false

    /// 页面导出压缩与体积估算（来自原「规格」标签）
    @Published var compressionSpec: PDFExportCompressionSpec = PDFExportCompressionSpec()
    @Published var estimatedPDFByteCount: Int? = nil
    @Published var isEstimatingPDFSize: Bool = false

    /// 供 PictureAdjustmentHost 使用的实时资源
    @Published var filterThumbnails: [PhotoFilterPreset: CGImage] = [:]
    @Published var lightScrubStrip: [CGImage] = []
    @Published var colorScrubStrip: [CGImage] = []
    @Published var bwScrubStrip: [CGImage] = []
    @Published var histogramData: HistogramData? = nil
    @Published var activeSamplerMode: CanvasSamplerMode? = nil
    @Published var selectedCurveChannel: AdjustChannel = .rgb
    @Published var selectedLevelsChannel: AdjustChannel = .rgb
    @Published var selectedSelectiveColorTarget: SelectiveColorTarget = .red

    /// 来源文件夹与本 App 全部侧栏固定文件夹信息（供「插入图片」多文件夹选择器实时浏览）
    let currentFolderURL: URL?
    let folderImageEntries: [PhotoEntry]
    let pinnedFolderURLs: [URL]
    let favoriteImageURLs: [URL]
    let captureHistoryRootURL: URL
    let captureHistorySubfolders: [URL]
    let isPhotosSidebarVisible: Bool
    @Published var suggestedDocumentName: String = "Plane-文档"
    @Published var lastSavedPDFURL: URL? = nil
    @Published var statusToast: String? = nil
    @Published var isExporting: Bool = false

    private struct Snapshot {
        let pages: [PDFStudioPage]
        let selectedPageID: UUID
        let selectedImageID: UUID?
        let selectedAnnotationID: UUID?
    }

    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var hasSavedCurrentState: Bool = false
    private var isDraggingContinuousEdit: Bool = false
    private var continuousEditPreSnapshot: Snapshot? = nil
    private var assetRefreshTask: Task<Void, Never>? = nil
    private var sizeEstimateTask: Task<Void, Never>? = nil
    private var toastTask: Task<Void, Never>? = nil

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var supportsCanvasSampling: Bool { false }

    var isEditingInlineText: Bool {
        editingTextNormalizedOrigin != nil
    }

    var isDraftingCrop: Bool {
        guard activeTab == .crop, let item = selectedImage else { return false }
        let committed = item.editState.cropRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        return abs(draftCropRect.minX - committed.minX) > 0.002
            || abs(draftCropRect.minY - committed.minY) > 0.002
            || abs(draftCropRect.width - committed.width) > 0.002
            || abs(draftCropRect.height - committed.height) > 0.002
    }

    var hasUnsavedChanges: Bool {
        (!undoStack.isEmpty && !hasSavedCurrentState) || isEditingInlineText || isDraftingCrop
    }

    var isCurrentSelectedOrPageDirty: Bool {
        if let sel = selectedImage, !sel.editState.isClean { return true }
        if let page = currentPage, !page.annotations.isEmpty { return true }
        return false
    }

    init(
        initialImage: CGImage,
        title: String,
        sourceURL: URL?,
        currentFolderURL: URL?,
        folderImageEntries: [PhotoEntry],
        pinnedFolderURLs: [URL] = [],
        favoriteImageURLs: [URL] = [],
        captureHistoryRootURL: URL? = nil,
        captureHistorySubfolders: [URL] = [],
        isPhotosSidebarVisible: Bool = true,
        initialEditState: ImageEditState = ImageEditState(),
        defaultPreset: PDFPageSizePreset = .a4
    ) {
        let baseName = URL(fileURLWithPath: title).deletingPathExtension().lastPathComponent
        self.suggestedDocumentName = baseName.isEmpty ? "Plane-文档" : baseName
        self.currentFolderURL = currentFolderURL ?? sourceURL?.deletingLastPathComponent()
        self.folderImageEntries = folderImageEntries.filter { $0.mediaKind == .image && $0.url != nil }
        self.pinnedFolderURLs = pinnedFolderURLs
        self.favoriteImageURLs = favoriteImageURLs
        self.captureHistoryRootURL = captureHistoryRootURL ?? CapturePreferences.shared.saveDirectoryURL(for: .screenshot)
        self.captureHistorySubfolders = captureHistorySubfolders
        self.isPhotosSidebarVisible = isPhotosSidebarVisible

        let pageID = UUID()
        let initialMargin: CGFloat = (defaultPreset == .fitImage) ? 0 : 28
        let item = PDFPlacedImageItem(
            title: title,
            sourceURL: sourceURL,
            originalCGImage: initialImage,
            editState: initialEditState
        )
        var page = PDFStudioPage(
            id: pageID,
            sizePreset: defaultPreset,
            orientation: .portrait,
            marginPt: initialMargin,
            items: [item],
            annotations: []
        )
        page.items[0].normalizedFrame = Self.fittedSingleItemFrame(for: page.items[0], on: page)

        self.pages = [page]
        self.selectedPageID = pageID
        self.selectedImageID = nil

        syncDraftCropToSelectedImage()
        refreshSelectedImageEditorAssets()
        refreshEstimatedPDFSize(debounced: false)
    }

    /// 批量多图初始化（默认每张图独立占一页，供网格多选进入高级 PDF 使用）
    init(
        initialImages: [(image: CGImage, title: String, sourceURL: URL?)],
        currentFolderURL: URL?,
        folderImageEntries: [PhotoEntry],
        pinnedFolderURLs: [URL] = [],
        favoriteImageURLs: [URL] = [],
        captureHistoryRootURL: URL? = nil,
        captureHistorySubfolders: [URL] = [],
        isPhotosSidebarVisible: Bool = true,
        defaultPreset: PDFPageSizePreset = .a4
    ) {
        let firstTitle = initialImages.first?.title ?? "Plane-文档"
        let baseName = URL(fileURLWithPath: firstTitle).deletingPathExtension().lastPathComponent
        self.suggestedDocumentName = baseName.isEmpty ? "Plane-文档" : baseName
        self.currentFolderURL = currentFolderURL ?? initialImages.first?.sourceURL?.deletingLastPathComponent()
        self.folderImageEntries = folderImageEntries.filter { $0.mediaKind == .image && $0.url != nil }
        self.pinnedFolderURLs = pinnedFolderURLs
        self.favoriteImageURLs = favoriteImageURLs
        self.captureHistoryRootURL = captureHistoryRootURL ?? CapturePreferences.shared.saveDirectoryURL(for: .screenshot)
        self.captureHistorySubfolders = captureHistorySubfolders
        self.isPhotosSidebarVisible = isPhotosSidebarVisible

        let initialMargin: CGFloat = (defaultPreset == .fitImage) ? 0 : 28
        var builtPages: [PDFStudioPage] = []
        for entry in initialImages {
            let item = PDFPlacedImageItem(
                title: entry.title,
                sourceURL: entry.sourceURL,
                originalCGImage: entry.image
            )
            var page = PDFStudioPage(
                id: UUID(),
                sizePreset: defaultPreset,
                orientation: .portrait,
                marginPt: initialMargin,
                items: [item],
                annotations: []
            )
            page.items[0].normalizedFrame = Self.fittedSingleItemFrame(for: page.items[0], on: page)
            builtPages.append(page)
        }
        if builtPages.isEmpty {
            builtPages.append(PDFStudioPage(sizePreset: defaultPreset, orientation: .portrait, marginPt: initialMargin))
        }

        self.pages = builtPages
        self.selectedPageID = builtPages[0].id
        self.selectedImageID = nil

        syncDraftCropToSelectedImage()
        refreshSelectedImageEditorAssets()
        refreshEstimatedPDFSize(debounced: false)
    }

    func makeImagePickerContext() -> InAppImagePickerContext {
        InAppImagePickerContext(
            currentFolderURL: currentFolderURL,
            folderImageEntries: folderImageEntries,
            pinnedFolderURLs: pinnedFolderURLs,
            favoriteImageURLs: favoriteImageURLs,
            captureHistoryRootURL: captureHistoryRootURL,
            captureHistorySubfolders: captureHistorySubfolders,
            isPhotosSidebarVisible: isPhotosSidebarVisible
        )
    }

    deinit {
        assetRefreshTask?.cancel()
        sizeEstimateTask?.cancel()
        toastTask?.cancel()
    }

    // MARK: - Toast

    func showToast(_ message: String) {
        toastTask?.cancel()
        statusToast = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            self?.statusToast = nil
        }
    }

    // MARK: - 当前页、图片与标注访问器

    var selectedPageIndex: Int {
        pages.firstIndex(where: { $0.id == selectedPageID }) ?? 0
    }

    var currentPage: PDFStudioPage? {
        guard pages.indices.contains(selectedPageIndex) else { return nil }
        return pages[selectedPageIndex]
    }

    var selectedImageIndex: Int? {
        guard let page = currentPage, let imgID = selectedImageID else { return nil }
        return page.items.firstIndex(where: { $0.id == imgID })
    }

    var selectedImage: PDFPlacedImageItem? {
        guard let page = currentPage, let idx = selectedImageIndex else { return nil }
        return page.items[idx]
    }

    var hasSelectedImage: Bool {
        selectedImage != nil
    }

    var selectedAnnotation: AnnotationItem? {
        guard let page = currentPage, let id = selectedAnnotationID else { return nil }
        return page.annotations.first(where: { $0.id == id })
    }

    var canBringSelectedForward: Bool {
        guard let page = currentPage, let idx = selectedImageIndex else { return false }
        return idx + 1 < page.items.count
    }

    var canSendSelectedBackward: Bool {
        guard let idx = selectedImageIndex else { return false }
        return idx > 0
    }

    // MARK: - PictureAdjustmentHost 一致性实现（作用于当前选中图片）

    var hostAdjustments: ColorAdjustments {
        selectedImage?.editState.adjustments ?? ColorAdjustments()
    }

    var hostFilter: FilterSettings {
        selectedImage?.editState.filter ?? FilterSettings()
    }

    func resetAllAdjustments() {
        mutateSelectedImage(recordUndo: true) { item in
            item.editState.adjustments = ColorAdjustments()
        }
        showToast("已还原选中图片的全部色彩调整")
    }

    func resetAdjustmentsSection(_ section: AdjustmentSectionKind) {
        mutateSelectedImage(recordUndo: true) { item in
            switch section {
            case .light: item.editState.adjustments.resetLight()
            case .color: item.editState.adjustments.resetColor()
            case .blackAndWhite: item.editState.adjustments.resetBW()
            case .whiteBalance: item.editState.adjustments.resetWhiteBalance()
            case .curves: item.editState.adjustments.resetCurves()
            case .levels: item.editState.adjustments.resetLevels()
            case .definition: item.editState.adjustments.resetDefinition()
            case .sharpen: item.editState.adjustments.resetSharpen()
            case .vignette: item.editState.adjustments.resetVignette()
            case .noiseReduction: item.editState.adjustments.resetNoiseReduction()
            case .selectiveColor: item.editState.adjustments.resetSelectiveColor()
            }
        }
    }

    func applyAutoForSection(_ section: AdjustmentSectionKind) {
        guard let item = selectedImage else { return }
        let updated = ImagePipelineRenderer.shared.computeAutoAdjustSection(
            section,
            from: item.sourceCIImage,
            current: item.editState.adjustments
        )
        mutateSelectedImage(recordUndo: true) { target in
            target.editState.adjustments = updated
        }
    }

    func applyAutoEnhanceSelectedImage() {
        guard let item = selectedImage else {
            showToast("请先选中页面中的一张图片")
            return
        }
        if item.editState.adjustments.isAutoEnhanced {
            mutateSelectedImage(recordUndo: true) { target in
                target.editState.adjustments.resetLight()
                target.editState.adjustments.resetColor()
                target.editState.adjustments.isAutoEnhanced = false
            }
            showToast("已取消自动增强")
        } else {
            let enhanced = ImagePipelineRenderer.shared.computeAutoEnhanceAdjustments(
                from: item.sourceCIImage,
                preserving: item.editState.adjustments
            )
            mutateSelectedImage(recordUndo: true) { target in
                target.editState.adjustments = enhanced
            }
            showToast("已自动增强选中图片")
        }
    }

    func resetSelectedImageAllEdits() {
        guard isCurrentSelectedOrPageDirty else { return }
        commitInlineTextIfNeeded()
        recordUndoPoint()
        if let idx = selectedImageIndex, pages.indices.contains(selectedPageIndex) {
            let oldFrame = pages[selectedPageIndex].items[idx].normalizedFrame
            let pageSize = pages[selectedPageIndex].pageSizePoints
            pages[selectedPageIndex].items[idx].editState = ImageEditState()
            pages[selectedPageIndex].items[idx].rerender()
            let origAspect = max(0.05, pages[selectedPageIndex].items[idx].effectiveAspectRatio)
            let pageW = max(1, pageSize.width)
            let pageH = max(1, pageSize.height)
            var newNormW = max(0.05, min(1.0, oldFrame.width))
            var newNormH = (newNormW * pageW) / origAspect / pageH
            if newNormH > 1.0 {
                let s = 1.0 / newNormH
                newNormH = 1.0
                newNormW *= s
            }
            if newNormH < 0.05 {
                let s = 0.05 / max(0.0001, newNormH)
                newNormH = 0.05
                newNormW *= s
            }
            if newNormW > 1.0 {
                let s = 1.0 / newNormW
                newNormW = 1.0
                newNormH *= s
            }
            newNormW = max(0.05, min(1.0, newNormW))
            newNormH = max(0.05, min(1.0, newNormH))
            let originX = max(0, min(max(0, 1.0 - newNormW), oldFrame.midX - newNormW * 0.5))
            let originY = max(0, min(max(0, 1.0 - newNormH), oldFrame.midY - newNormH * 0.5))
            pages[selectedPageIndex].items[idx].normalizedFrame = CGRect(
                x: originX,
                y: originY,
                width: newNormW,
                height: newNormH
            )
            cropAspectPreset = .free
            isCropAspectPortrait = false
            syncDraftCropToSelectedImage()
            refreshHistogramOnly()
        }
        if pages.indices.contains(selectedPageIndex), !pages[selectedPageIndex].annotations.isEmpty {
            pages[selectedPageIndex].annotations.removeAll()
            selectedAnnotationID = nil
        }
        refreshEstimatedPDFSize(debounced: true)
        showToast("已还原编辑与当前页标注")
    }

    func applyAdjustmentMutation(_ mutate: (inout ColorAdjustments) -> Void, recordUndo: Bool) {
        mutateSelectedImage(recordUndo: recordUndo) { item in
            mutate(&item.editState.adjustments)
        }
    }

    func handleContinuousEditChanged(isEditing: Bool) {
        if isEditing {
            if !isDraggingContinuousEdit {
                isDraggingContinuousEdit = true
                continuousEditPreSnapshot = captureSnapshot()
            }
        } else {
            if isDraggingContinuousEdit, let pre = continuousEditPreSnapshot {
                if pre.pages != pages {
                    pushUndoSnapshot(pre)
                }
            }
            isDraggingContinuousEdit = false
            continuousEditPreSnapshot = nil
            refreshHistogramOnly()
            refreshEstimatedPDFSize(debounced: true)
        }
    }

    func setFilterPreset(_ preset: PhotoFilterPreset) {
        mutateSelectedImage(recordUndo: true) { item in
            item.editState.filter.preset = preset
            if preset == .none {
                item.editState.filter.intensity = 1.0
            }
        }
    }

    func setFilterIntensity(_ intensity: Double) {
        mutateSelectedImage(recordUndo: false) { item in
            item.editState.filter.intensity = max(0, min(1, intensity))
        }
    }

    // MARK: - 全页标注管理（与高级编辑标注功能保持一致）

    func selectAnnotationTool(_ tool: AnnotationTool) {
        if tool == .insertImage {
            activeAnnotationTool = .select
            promptInsertImagesFromDisk(asSeparatePages: false)
            return
        }
        activeAnnotationTool = tool
        if tool != .select {
            selectedAnnotationID = nil
        }
    }

    func addPageAnnotation(_ item: AnnotationItem) {
        guard pages.indices.contains(selectedPageIndex) else { return }
        recordUndoPoint()
        pages[selectedPageIndex].annotations.append(item)
        if case .stepNumber(_, let num, _, _, _) = item.kind {
            nextStepNumber = max(nextStepNumber, num + 1)
        }
        refreshEstimatedPDFSize(debounced: true)
    }

    func updateSelectedAnnotation(_ mutate: (inout AnnotationItem) -> Void, recordUndo: Bool = true) {
        guard pages.indices.contains(selectedPageIndex),
              let annID = selectedAnnotationID,
              let idx = pages[selectedPageIndex].annotations.firstIndex(where: { $0.id == annID }) else { return }
        if recordUndo { recordUndoPoint() }
        mutate(&pages[selectedPageIndex].annotations[idx])
    }

    func replaceAnnotation(_ updated: AnnotationItem, recordUndo: Bool = false) {
        guard pages.indices.contains(selectedPageIndex),
              let idx = pages[selectedPageIndex].annotations.firstIndex(where: { $0.id == updated.id }) else { return }
        if recordUndo { recordUndoPoint() }
        pages[selectedPageIndex].annotations[idx] = updated
    }

    func deleteAnnotation(id: UUID) {
        guard pages.indices.contains(selectedPageIndex) else { return }
        recordUndoPoint()
        pages[selectedPageIndex].annotations.removeAll { $0.id == id }
        if selectedAnnotationID == id {
            selectedAnnotationID = nil
        }
        refreshEstimatedPDFSize(debounced: true)
    }

    func deleteSelectedAnnotationOrImage() {
        if let annID = selectedAnnotationID {
            deleteAnnotation(id: annID)
            showToast("已删除标注")
        } else if hasSelectedImage {
            deleteSelectedImage()
        }
    }

    func placeStepNumberAnnotation(at normPoint: CGPoint) {
        let num = pendingManualStepNumber ?? nextStepNumber
        let item = AnnotationItem(
            kind: .stepNumber(
                center: normPoint,
                number: num,
                style: stepNumberStyle,
                fontName: stepNumberFontName,
                sizeRatio: stepNumberSizeRatio
            ),
            color: annotationColor,
            lineWidthRatio: annotationLineWidthRatio,
            lineStyle: .solid,
            opacity: annotationOpacity
        )
        addPageAnnotation(item)
        if pendingManualStepNumber != nil {
            pendingManualStepNumber = nil
        } else {
            nextStepNumber = num + 1
        }
    }

    func selectStepNumberTool(style: StepNumberStyle, specificNumber: Int? = nil) {
        activeAnnotationTool = .stepNumber
        stepNumberStyle = style
        pendingManualStepNumber = specificNumber
        if let ann = selectedAnnotation, case .stepNumber(let c, let n, _, let f, let sz) = ann.kind {
            updateSelectedAnnotation { item in
                item.kind = .stepNumber(center: c, number: specificNumber ?? n, style: style, fontName: f, sizeRatio: sz)
            }
        }
    }

    func setStepNumberFontName(_ family: String) {
        stepNumberFontName = family
        if let ann = selectedAnnotation, case .stepNumber(let c, let n, let st, _, let sz) = ann.kind {
            updateSelectedAnnotation { item in
                item.kind = .stepNumber(center: c, number: n, style: st, fontName: family, sizeRatio: sz)
            }
        }
    }

    func setStepNumberSizeRatio(_ ratio: CGFloat) {
        let clamped = max(0.014, min(0.080, ratio))
        stepNumberSizeRatio = clamped
        if let ann = selectedAnnotation, case .stepNumber(let c, let n, let st, let f, _) = ann.kind {
            updateSelectedAnnotation { item in
                item.kind = .stepNumber(center: c, number: n, style: st, fontName: f, sizeRatio: clamped)
            }
        }
    }

    func stepStepNumberSizeRatio(delta: CGFloat) {
        let cur = selectedAnnotation?.stepNumberAttributes?.sizeRatio ?? stepNumberSizeRatio
        setStepNumberSizeRatio(cur + delta)
    }

    func setAnnotationColor(_ color: RGBAColor, recordUndo: Bool = true) {
        annotationColor = color
        if selectedAnnotationID != nil {
            updateSelectedAnnotation({ $0.color = color }, recordUndo: recordUndo)
        }
    }

    func setAnnotationLineWidth(_ ratio: CGFloat) {
        let clamped = max(0.002, min(0.018, ratio))
        annotationLineWidthRatio = clamped
        if selectedAnnotationID != nil {
            updateSelectedAnnotation({ $0.lineWidthRatio = clamped }, recordUndo: false)
        }
    }

    func stepAnnotationLineWidth(delta: CGFloat) {
        let cur = selectedAnnotation?.lineWidthRatio ?? annotationLineWidthRatio
        let clamped = max(0.002, min(0.018, cur + delta))
        annotationLineWidthRatio = clamped
        if selectedAnnotationID != nil {
            updateSelectedAnnotation { $0.lineWidthRatio = clamped }
        }
    }

    func setAnnotationLineStyle(_ style: AnnotationLineStyle) {
        annotationLineStyle = style
        if selectedAnnotationID != nil {
            updateSelectedAnnotation { $0.lineStyle = style }
        }
    }

    func setAnnotationFillShape(_ filled: Bool) {
        annotationFillShape = filled
        guard let ann = selectedAnnotation else { return }
        updateSelectedAnnotation { item in
            switch item.kind {
            case .rectangle(let r, _): item.kind = .rectangle(rect: r, filled: filled)
            case .triangle(let r, _): item.kind = .triangle(rect: r, filled: filled)
            case .ellipse(let r, _): item.kind = .ellipse(rect: r, filled: filled)
            case .star(let r, _): item.kind = .star(rect: r, filled: filled)
            default: break
            }
        }
    }

    func setAnnotationOpacity(_ opacity: CGFloat) {
        let clamped = max(0.05, min(1.0, opacity))
        annotationOpacity = clamped
        if selectedAnnotationID != nil {
            updateSelectedAnnotation({ $0.opacity = clamped }, recordUndo: false)
        }
    }

    func setRectangleCornerRadiusRatio(_ ratio: CGFloat, recordUndo: Bool = false) {
        let clamped = max(0.0, min(0.5, ratio))
        rectangleCornerRadiusRatio = clamped
        if selectedAnnotationID != nil {
            updateSelectedAnnotation({ $0.cornerRadiusRatio = clamped }, recordUndo: recordUndo)
        }
    }

    func setWatermarkStyle(_ style: WatermarkStyle) {
        watermarkStyle = style
        if let attrs = selectedAnnotation?.watermarkAttributes {
            let nextRect = style == .single
                ? (attrs.rect.width > 0.85 ? CGRect(x: 0.34, y: 0.45, width: 0.32, height: 0.10) : attrs.rect)
                : CGRect(x: 0, y: 0, width: 1, height: 1)
            updateSelectedAnnotation { item in
                item.kind = .watermark(rect: nextRect, text: attrs.text, style: style, fontName: attrs.fontName, sizeRatio: attrs.sizeRatio, rotationDegrees: attrs.rotationDegrees, density: attrs.density)
            }
        }
    }

    func setWatermarkText(_ text: String, recordUndo: Bool = false) {
        watermarkText = text
        if let attrs = selectedAnnotation?.watermarkAttributes {
            updateSelectedAnnotation({ item in
                item.kind = .watermark(rect: attrs.rect, text: text, style: attrs.style, fontName: attrs.fontName, sizeRatio: attrs.sizeRatio, rotationDegrees: attrs.rotationDegrees, density: attrs.density)
            }, recordUndo: recordUndo)
        }
    }

    func setWatermarkSizeRatio(_ ratio: CGFloat, recordUndo: Bool = false) {
        let clamped = max(0.016, min(0.10, ratio))
        watermarkSizeRatio = clamped
        if let attrs = selectedAnnotation?.watermarkAttributes {
            updateSelectedAnnotation({ item in
                item.kind = .watermark(rect: attrs.rect, text: attrs.text, style: attrs.style, fontName: attrs.fontName, sizeRatio: clamped, rotationDegrees: attrs.rotationDegrees, density: attrs.density)
            }, recordUndo: recordUndo)
        }
    }

    func setWatermarkRotationDegrees(_ deg: Double, recordUndo: Bool = false) {
        let clamped = max(-90.0, min(90.0, deg))
        watermarkRotationDegrees = clamped
        if let attrs = selectedAnnotation?.watermarkAttributes {
            updateSelectedAnnotation({ item in
                item.kind = .watermark(rect: attrs.rect, text: attrs.text, style: attrs.style, fontName: attrs.fontName, sizeRatio: attrs.sizeRatio, rotationDegrees: clamped, density: attrs.density)
            }, recordUndo: recordUndo)
        }
    }

    func setWatermarkOpacity(_ opacity: CGFloat, recordUndo: Bool = false) {
        let clamped = max(0.05, min(1.0, opacity))
        watermarkOpacity = clamped
        if selectedAnnotation?.watermarkAttributes != nil {
            updateSelectedAnnotation({ $0.opacity = clamped }, recordUndo: recordUndo)
        }
    }

    func setWatermarkDensity(_ density: CGFloat, recordUndo: Bool = false) {
        let clamped = max(0.4, min(2.2, density))
        watermarkDensity = clamped
        if let attrs = selectedAnnotation?.watermarkAttributes {
            updateSelectedAnnotation({ item in
                item.kind = .watermark(rect: attrs.rect, text: attrs.text, style: attrs.style, fontName: attrs.fontName, sizeRatio: attrs.sizeRatio, rotationDegrees: attrs.rotationDegrees, density: clamped)
            }, recordUndo: recordUndo)
        }
    }

    func setSpotlightDarkness(_ darkness: CGFloat, recordUndo: Bool = false) {
        let clamped = max(0.15, min(0.90, darkness))
        spotlightDarkness = clamped
        if let attrs = selectedAnnotation?.spotlightAttributes {
            updateSelectedAnnotation({ item in
                item.kind = .spotlight(rect: attrs.rect, darkness: clamped, cornerRadiusRatio: attrs.cornerRadiusRatio)
            }, recordUndo: recordUndo)
        }
    }

    func setSpotlightCornerRadiusRatio(_ ratio: CGFloat, recordUndo: Bool = false) {
        let clamped = max(0.0, min(0.50, ratio))
        spotlightCornerRadiusRatio = clamped
        if let attrs = selectedAnnotation?.spotlightAttributes {
            updateSelectedAnnotation({ item in
                item.kind = .spotlight(rect: attrs.rect, darkness: attrs.darkness, cornerRadiusRatio: clamped)
            }, recordUndo: recordUndo)
        }
    }

    func setEraserWidth(_ ratio: CGFloat) {
        eraserWidthRatio = max(0.003, min(0.030, ratio))
    }

    func stepEraserWidth(delta: CGFloat) {
        setEraserWidth(eraserWidthRatio + delta)
    }

    func placeWatermarkOnCurrentPage() {
        let trimmed = watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("请先输入水印文字")
            return
        }
        let rect = watermarkStyle == .single
            ? CGRect(x: 0.34, y: 0.45, width: 0.32, height: 0.10)
            : CGRect(x: 0, y: 0, width: 1, height: 1)
        let item = AnnotationItem(
            kind: .watermark(
                rect: rect,
                text: watermarkText,
                style: watermarkStyle,
                fontName: watermarkFontName,
                sizeRatio: watermarkSizeRatio,
                rotationDegrees: watermarkRotationDegrees,
                density: watermarkDensity
            ),
            color: annotationColor,
            lineWidthRatio: 0.004,
            lineStyle: .solid,
            opacity: watermarkOpacity
        )
        addPageAnnotation(item)
        selectedAnnotationID = item.id
        showToast("已添加水印到画布")
    }

    // MARK: - 文本标注内联编辑与富文本排版（与高级编辑 100% 一致）

    func beginInlineTextEditing(at normOrigin: CGPoint, existingItem: AnnotationItem? = nil) {
        commitInlineTextIfNeeded()
        if let existing = existingItem, let attrs = existing.textAttributes {
            editingTextNormalizedOrigin = attrs.origin
            editingTextExistingID = existing.id
            editingTextContent = attrs.text
            editingTextSpans = attrs.spans
            textFontName = attrs.fontName
            textFontSize = attrs.fontSize
            textIsBold = attrs.isBold
            textIsItalic = attrs.isItalic
            annotationColor = existing.color
            selectedAnnotationID = existing.id
        } else {
            editingTextNormalizedOrigin = normOrigin
            editingTextExistingID = nil
            editingTextContent = ""
            editingTextSpans = []
        }
        activeTextSelectionRange = NSRange(location: (editingTextContent as NSString).length, length: 0)
    }

    func commitInlineTextIfNeeded() {
        guard let origin = editingTextNormalizedOrigin else { return }
        let content = editingTextContent.trimmingCharacters(in: .whitespacesAndNewlines)
        let spans = editingTextSpans
        let existingID = editingTextExistingID
        editingTextNormalizedOrigin = nil
        editingTextExistingID = nil
        editingTextContent = ""
        editingTextSpans = []

        if content.isEmpty {
            if let existingID {
                deleteAnnotation(id: existingID)
            }
            return
        }

        if let existingID, pages.indices.contains(selectedPageIndex),
           let idx = pages[selectedPageIndex].annotations.firstIndex(where: { $0.id == existingID }) {
            let newKind: AnnotationKind = .text(
                origin: origin,
                text: content,
                fontName: textFontName,
                fontSize: textFontSize,
                isBold: textIsBold,
                isItalic: textIsItalic,
                spans: spans
            )
            let cur = pages[selectedPageIndex].annotations[idx]
            if cur.kind == newKind && cur.color == annotationColor && cur.opacity == annotationOpacity {
                return
            }
            recordUndoPoint()
            pages[selectedPageIndex].annotations[idx].kind = newKind
            pages[selectedPageIndex].annotations[idx].color = annotationColor
            pages[selectedPageIndex].annotations[idx].opacity = annotationOpacity
            refreshEstimatedPDFSize(debounced: true)
        } else {
            let item = AnnotationItem(
                kind: .text(
                    origin: origin,
                    text: content,
                    fontName: textFontName,
                    fontSize: textFontSize,
                    isBold: textIsBold,
                    isItalic: textIsItalic,
                    spans: spans
                ),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: .solid,
                opacity: annotationOpacity
            )
            addPageAnnotation(item)
            selectedAnnotationID = item.id
        }
    }

    func cancelInlineTextEditing() {
        editingTextNormalizedOrigin = nil
        editingTextExistingID = nil
        editingTextContent = ""
        editingTextSpans = []
    }

    func setTextFontName(_ family: String) {
        textFontName = family
        if let ann = selectedAnnotation, let attrs = ann.textAttributes {
            updateSelectedAnnotation { item in
                item.kind = .text(origin: attrs.origin, text: attrs.text, fontName: family, fontSize: attrs.fontSize, isBold: attrs.isBold, isItalic: attrs.isItalic, spans: attrs.spans)
            }
        }
    }

    func setTextFontSize(_ size: CGFloat) {
        let clamped = max(8, min(144, size))
        textFontSize = clamped
        if let ann = selectedAnnotation, let attrs = ann.textAttributes {
            updateSelectedAnnotation { item in
                item.kind = .text(origin: attrs.origin, text: attrs.text, fontName: attrs.fontName, fontSize: clamped, isBold: attrs.isBold, isItalic: attrs.isItalic, spans: attrs.spans)
            }
        }
    }

    func stepTextFontSize(delta: CGFloat) {
        let cur = selectedAnnotation?.textAttributes?.fontSize ?? textFontSize
        setTextFontSize(cur + delta)
    }

    var hasActiveSyncedText: Bool {
        editingTextNormalizedOrigin != nil || (selectedAnnotation?.textAttributes != nil)
    }

    var syncedTextContent: String {
        if editingTextNormalizedOrigin != nil { return editingTextContent }
        return selectedAnnotation?.textAttributes?.text ?? ""
    }

    var syncedTextSpans: [TextStyleSpan] {
        if editingTextNormalizedOrigin != nil { return editingTextSpans }
        return selectedAnnotation?.textAttributes?.spans ?? []
    }

    func updateSyncedText(content: String, spans: [TextStyleSpan], recordUndo: Bool = false) {
        if editingTextNormalizedOrigin != nil {
            editingTextContent = content
            editingTextSpans = spans
            return
        }
        if let ann = selectedAnnotation, let attrs = ann.textAttributes {
            updateSelectedAnnotation({ item in
                item.kind = .text(origin: attrs.origin, text: content, fontName: attrs.fontName, fontSize: attrs.fontSize, isBold: attrs.isBold, isItalic: attrs.isItalic, spans: spans)
            }, recordUndo: recordUndo)
        }
    }

    func activeRichStyleFlags() -> (bold: Bool, italic: Bool, underline: Bool, strikethrough: Bool, script: TextScriptStyle) {
        if hasActiveSyncedText {
            let text = syncedTextContent
            let utf16Len = (text as NSString).length
            let spans = syncedTextSpans
            let baseBold = selectedAnnotation?.textAttributes?.isBold ?? textIsBold
            let baseItalic = selectedAnnotation?.textAttributes?.isItalic ?? textIsItalic
            if utf16Len > 0 {
                let probeIdx = activeTextSelectionRange.location < utf16Len
                    ? max(0, activeTextSelectionRange.location)
                    : max(0, utf16Len - 1)
                if let span = spans.first(where: { probeIdx >= $0.location && probeIdx < ($0.location + $0.length) }) {
                    return (span.isBold, span.isItalic, span.isUnderline, span.isStrikethrough, span.script)
                }
            }
            return (baseBold, baseItalic, false, false, .normal)
        }
        return (textIsBold, textIsItalic, false, false, .normal)
    }

    func applyRichTextFormatAction(_ action: AppViewModel.RichTextFormatAction) {
        guard hasActiveSyncedText else {
            if action == .bold { textIsBold.toggle() }
            if action == .italic { textIsItalic.toggle() }
            return
        }
        let currentText = syncedTextContent
        let currentSpans = syncedTextSpans
        let baseFontName = selectedAnnotation?.textAttributes?.fontName ?? textFontName
        let baseFontSize = selectedAnnotation?.textAttributes?.fontSize ?? textFontSize
        let baseBold = selectedAnnotation?.textAttributes?.isBold ?? textIsBold
        let baseItalic = selectedAnnotation?.textAttributes?.isItalic ?? textIsItalic

        let attr = AnnotationRenderer.buildAttributedString(
            text: currentText,
            familyName: baseFontName,
            pointSize: baseFontSize,
            baseBold: baseBold,
            baseItalic: baseItalic,
            spans: currentSpans,
            color: annotationColor.nsColor,
            shadow: nil
        )
        let fullLen = attr.length
        guard fullLen > 0 else {
            if action == .bold { textIsBold.toggle() }
            if action == .italic { textIsItalic.toggle() }
            return
        }

        let sel = activeTextSelectionRange
        let targetRange: NSRange = (sel.length > 0 && sel.location + sel.length <= fullLen)
            ? sel
            : NSRange(location: 0, length: fullLen)

        let existingAttrs = attr.attributes(at: targetRange.location, effectiveRange: nil)
        let curBold = (existingAttrs[AnnotationRenderer.richBoldKey] as? Bool) ?? baseBold
        let curItalic = (existingAttrs[AnnotationRenderer.richItalicKey] as? Bool) ?? baseItalic
        let curUnderline = ((existingAttrs[.underlineStyle] as? Int) ?? 0) != 0
        let curStrike = ((existingAttrs[.strikethroughStyle] as? Int) ?? 0) != 0
        let curScript = TextScriptStyle(rawValue: (existingAttrs[AnnotationRenderer.richScriptKey] as? Int) ?? 0) ?? .normal

        var workingSpans = AnnotationRenderer.extractStyleSpans(from: attr)
        if workingSpans.isEmpty {
            workingSpans = [TextStyleSpan(location: 0, length: fullLen, isBold: baseBold, isItalic: baseItalic)]
        }

        let mutable = AnnotationRenderer.buildAttributedString(
            text: currentText,
            familyName: baseFontName,
            pointSize: baseFontSize,
            baseBold: baseBold,
            baseItalic: baseItalic,
            spans: workingSpans,
            color: annotationColor.nsColor,
            shadow: nil
        )

        mutable.enumerateAttributes(in: targetRange, options: []) { attrs, subRange, _ in
            let sBold = (attrs[AnnotationRenderer.richBoldKey] as? Bool) ?? curBold
            let sItalic = (attrs[AnnotationRenderer.richItalicKey] as? Bool) ?? curItalic
            let sUnderline = ((attrs[.underlineStyle] as? Int) ?? 0) != 0
            let sStrike = ((attrs[.strikethroughStyle] as? Int) ?? 0) != 0
            let sScript = TextScriptStyle(rawValue: (attrs[AnnotationRenderer.richScriptKey] as? Int) ?? 0) ?? .normal

            var nextBold = sBold
            var nextItalic = sItalic
            var nextUnderline = sUnderline
            var nextStrike = sStrike
            var nextScript = sScript

            switch action {
            case .bold: nextBold = !curBold
            case .italic: nextItalic = !curItalic
            case .underline: nextUnderline = !curUnderline
            case .strikethrough: nextStrike = !curStrike
            case .superscript: nextScript = (curScript == .superscript) ? .normal : .superscript
            case .subscriptText: nextScript = (curScript == .subscriptText) ? .normal : .subscriptText
            }

            let fontPt = nextScript == .normal ? baseFontSize : max(8.0, baseFontSize * 0.68)
            let updatedFont = AnnotationRenderer.resolvedFont(
                familyName: baseFontName,
                size: fontPt,
                isBold: nextBold,
                isItalic: nextItalic
            )
            mutable.addAttribute(.font, value: updatedFont, range: subRange)
            mutable.addAttribute(AnnotationRenderer.richBoldKey, value: nextBold, range: subRange)
            mutable.addAttribute(AnnotationRenderer.richItalicKey, value: nextItalic, range: subRange)
            mutable.addAttribute(AnnotationRenderer.richScriptKey, value: nextScript.rawValue, range: subRange)
            if nextUnderline {
                mutable.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: subRange)
            } else {
                mutable.removeAttribute(.underlineStyle, range: subRange)
            }
            if nextStrike {
                mutable.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: subRange)
            } else {
                mutable.removeAttribute(.strikethroughStyle, range: subRange)
            }
        }

        let updatedSpans = AnnotationRenderer.extractStyleSpans(from: mutable)
        if targetRange.length == fullLen {
            if action == .bold { textIsBold = !curBold }
            if action == .italic { textIsItalic = !curItalic }
        }
        updateSyncedText(content: currentText, spans: updatedSpans, recordUndo: true)
    }

    // MARK: - 裁剪 / 旋转 / 翻转 / 透视 / 智能抠图（仅对当前选中图片生效）

    func rotateSelectedLeft90() {
        mutateSelectedImage(recordUndo: true, keepFrameAspect: true) { item in
            item.editState.rotateLeft90()
        }
        syncDraftCropToSelectedImage()
    }

    func rotateSelectedRight90() {
        mutateSelectedImage(recordUndo: true, keepFrameAspect: true) { item in
            item.editState.rotateRight90()
        }
        syncDraftCropToSelectedImage()
    }

    func flipSelectedHorizontal() {
        mutateSelectedImage(recordUndo: true) { item in
            item.editState.toggleFlipHorizontal()
        }
        syncDraftCropToSelectedImage()
    }

    func flipSelectedVertical() {
        mutateSelectedImage(recordUndo: true) { item in
            item.editState.toggleFlipVertical()
        }
        syncDraftCropToSelectedImage()
    }

    func setSelectedFreeRotation(_ degrees: Double, recordUndo: Bool) {
        let clamped = max(-45.0, min(45.0, degrees))
        mutateSelectedImage(recordUndo: recordUndo) { item in
            item.editState.freeRotationDegrees = clamped
        }
    }

    func setSelectedVerticalPerspective(_ value: Double, recordUndo: Bool) {
        let clamped = max(-1.0, min(1.0, value))
        mutateSelectedImage(recordUndo: recordUndo) { item in
            item.editState.verticalPerspective = clamped
        }
    }

    func setSelectedHorizontalPerspective(_ value: Double, recordUndo: Bool) {
        let clamped = max(-1.0, min(1.0, value))
        mutateSelectedImage(recordUndo: recordUndo) { item in
            item.editState.horizontalPerspective = clamped
        }
    }

    func setCropAspectPreset(_ preset: CropAspectPreset) {
        cropAspectPreset = preset
        applyAspectRatioToDraftCrop()
    }

    func toggleCropAspectOrientation() {
        isCropAspectPortrait.toggle()
        applyAspectRatioToDraftCrop()
    }

    private func applyAspectRatioToDraftCrop() {
        guard let item = selectedImage,
              let rawRatio = cropAspectPreset.ratio else { return }
        let baseAspect = uncroppedRenderedAspectRatio(for: item)
        let targetRatio = isCropAspectPortrait ? (1.0 / rawRatio) : rawRatio
        let cx = draftCropRect.midX
        let cy = draftCropRect.midY
        let normRatio = targetRatio / max(0.05, baseAspect)
        var w = draftCropRect.width
        var h = w / max(0.05, normRatio)
        if h > 1.0 {
            h = 1.0
            w = h * normRatio
        }
        if w > 1.0 {
            w = 1.0
            h = w / normRatio
        }
        let x = max(0, min(1 - w, cx - w * 0.5))
        let y = max(0, min(1 - h, cy - h * 0.5))
        draftCropRect = CGRect(x: x, y: y, width: w, height: h)
    }

    func applyDraftCropToSelectedImage() {
        guard selectedImage != nil else { return }
        let r = CGRect(
            x: max(0, min(0.95, draftCropRect.minX)),
            y: max(0, min(0.95, draftCropRect.minY)),
            width: max(0.05, min(1.0 - max(0, draftCropRect.minX), draftCropRect.width)),
            height: max(0.05, min(1.0 - max(0, draftCropRect.minY), draftCropRect.height))
        )
        let isFull = r.minX < 0.002 && r.minY < 0.002 && r.width > 0.996 && r.height > 0.996
        mutateSelectedImage(recordUndo: true, keepFrameAspect: true) { item in
            item.editState.cropRect = isFull ? nil : r
        }
        showToast("已应用裁剪")
    }

    func resetSelectedCropAndRotation() {
        guard selectedImage != nil else { return }
        cropAspectPreset = .free
        isCropAspectPortrait = false
        draftCropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        mutateSelectedImage(recordUndo: true, keepFrameAspect: true) { item in
            item.editState.cropRect = nil
            item.editState.rotationQuarterTurns = 0
            item.editState.flipHorizontal = false
            item.editState.freeRotationDegrees = 0
            item.editState.horizontalPerspective = 0
            item.editState.verticalPerspective = 0
        }
        showToast("已重置选中图片的裁剪与角度")
    }

    func toggleRemoveBackgroundSelectedImage() {
        guard let item = selectedImage, !isRemovingBackground else { return }
        if item.editState.isBackgroundRemoved {
            mutateSelectedImage(recordUndo: true) { target in
                target.editState.isBackgroundRemoved = false
            }
            showToast("已恢复原始背景")
            return
        }
        if item.removedBGCGImage != nil {
            mutateSelectedImage(recordUndo: true) { target in
                target.editState.isBackgroundRemoved = true
            }
            showToast("已移除背景")
            return
        }
        let targetID = item.id
        let cg = item.originalCGImage
        isRemovingBackground = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let masked = Self.performVisionSubjectCutout(cgImage: cg)
            await MainActor.run {
                guard let self else { return }
                self.isRemovingBackground = false
                guard let masked else {
                    self.showToast("未能识别到可抠出的主体")
                    return
                }
                var foundLocation: (pageIdx: Int, itemIdx: Int)? = nil
                for pIdx in self.pages.indices {
                    if let iIdx = self.pages[pIdx].items.firstIndex(where: { $0.id == targetID }) {
                        foundLocation = (pIdx, iIdx)
                        break
                    }
                }
                guard let (pIdx, idx) = foundLocation else { return }
                self.recordUndoPoint()
                self.pages[pIdx].items[idx].removedBGCGImage = masked
                self.pages[pIdx].items[idx].editState.isBackgroundRemoved = true
                self.pages[pIdx].items[idx].rerender()
                self.refreshEstimatedPDFSize(debounced: true)
                self.showToast("已移除背景")
            }
        }
    }

    private nonisolated static func performVisionSubjectCutout(cgImage: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            guard let result = request.results?.first else { return nil }
            let maskBuffer = try result.generateMaskedImage(
                ofInstances: result.allInstances,
                from: handler,
                croppedToInstancesExtent: false
            )
            let ci = CIImage(cvPixelBuffer: maskBuffer)
            return ImagePipelineRenderer.shared.createCGImage(from: ci)
        } catch {
            return nil
        }
    }

    func syncDraftCropToSelectedImage() {
        if let crop = selectedImage?.editState.cropRect {
            draftCropRect = crop
        } else {
            draftCropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
    }

    private var cachedUncroppedPreviewKey: (UUID, Int)? = nil
    private var cachedUncroppedPreviewImage: CGImage? = nil

    func uncroppedPreviewCGImage(for item: PDFPlacedImageItem) -> CGImage {
        if item.editState.cropRect == nil {
            return item.renderedCGImage
        }
        if let key = cachedUncroppedPreviewKey, key.0 == item.id, key.1 == item.renderVersion, let cached = cachedUncroppedPreviewImage {
            return cached
        }
        var tempState = item.editState
        tempState.cropRect = nil
        let baseCI = (item.editState.isBackgroundRemoved ? item.removedBGCGImage.map(CIImage.init(cgImage:)) : nil) ?? item.sourceCIImage
        let rendered = ImagePipelineRenderer.shared.renderFinalCGImage(source: baseCI, state: tempState) ?? item.renderedCGImage
        cachedUncroppedPreviewKey = (item.id, item.renderVersion)
        cachedUncroppedPreviewImage = rendered
        return rendered
    }

    private func uncroppedRenderedAspectRatio(for item: PDFPlacedImageItem) -> CGFloat {
        let img = uncroppedPreviewCGImage(for: item)
        return CGFloat(max(1, img.width)) / CGFloat(max(1, img.height))
    }

    // MARK: - 撤销 / 重做

    private func captureSnapshot() -> Snapshot {
        Snapshot(
            pages: pages,
            selectedPageID: selectedPageID,
            selectedImageID: selectedImageID,
            selectedAnnotationID: selectedAnnotationID
        )
    }

    private func pushUndoSnapshot(_ snap: Snapshot) {
        undoStack.append(snap)
        if undoStack.count > 40 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
        hasSavedCurrentState = false
    }

    func recordUndoPoint() {
        pushUndoSnapshot(captureSnapshot())
    }

    func undo() {
        commitInlineTextIfNeeded()
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(captureSnapshot())
        hasSavedCurrentState = false
        pages = prev.pages
        selectedPageID = prev.selectedPageID
        selectedImageID = prev.selectedImageID
        selectedAnnotationID = prev.selectedAnnotationID
        syncDraftCropToSelectedImage()
        refreshSelectedImageEditorAssets()
        refreshEstimatedPDFSize(debounced: true)
        showToast("已撤销")
    }

    func redo() {
        commitInlineTextIfNeeded()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(captureSnapshot())
        hasSavedCurrentState = false
        pages = next.pages
        selectedPageID = next.selectedPageID
        selectedImageID = next.selectedImageID
        selectedAnnotationID = next.selectedAnnotationID
        syncDraftCropToSelectedImage()
        refreshSelectedImageEditorAssets()
        refreshEstimatedPDFSize(debounced: true)
        showToast("已重做")
    }

    // MARK: - 页面管理

    func selectPage(_ id: UUID) {
        commitInlineTextIfNeeded()
        guard let page = pages.first(where: { $0.id == id }) else { return }
        selectedPageID = id
        selectedAnnotationID = nil
        if let curImg = selectedImageID, page.items.contains(where: { $0.id == curImg }) {
            // keep
        } else {
            selectedImageID = nil
        }
    }

    func addBlankPage(afterPageID: UUID? = nil) {
        commitInlineTextIfNeeded()
        recordUndoPoint()
        let template = currentPage ?? PDFStudioPage()
        let newPage = PDFStudioPage(
            sizePreset: template.sizePreset == .fitImage ? .a4 : template.sizePreset,
            orientation: template.orientation,
            marginPt: template.marginPt,
            backgroundColor: template.backgroundColor,
            items: [],
            annotations: []
        )
        if let targetID = afterPageID ?? Optional(selectedPageID),
           let idx = pages.firstIndex(where: { $0.id == targetID }) {
            pages.insert(newPage, at: idx + 1)
        } else {
            pages.append(newPage)
        }
        selectedPageID = newPage.id
        selectedImageID = nil
        selectedAnnotationID = nil
        refreshEstimatedPDFSize(debounced: true)
        showToast("已新增第 \(selectedPageIndex + 1) 页")
    }

    func duplicatePage(id: UUID) {
        commitInlineTextIfNeeded()
        guard let idx = pages.firstIndex(where: { $0.id == id }) else { return }
        recordUndoPoint()
        let src = pages[idx]
        let copiedItems = src.items.map { item in
            PDFPlacedImageItem(
                id: UUID(),
                title: item.title,
                sourceURL: item.sourceURL,
                originalCGImage: item.originalCGImage,
                removedBGCGImage: item.removedBGCGImage,
                editState: item.editState,
                normalizedFrame: item.normalizedFrame
            )
        }
        let copiedAnnotations = src.annotations.map { ann in
            AnnotationItem(
                id: UUID(),
                kind: ann.kind,
                color: ann.color,
                lineWidthRatio: ann.lineWidthRatio,
                lineStyle: ann.lineStyle,
                opacity: ann.opacity,
                rotationDegrees: ann.rotationDegrees,
                cornerRadiusRatio: ann.cornerRadiusRatio
            )
        }
        let copyPage = PDFStudioPage(
            id: UUID(),
            sizePreset: src.sizePreset,
            orientation: src.orientation,
            marginPt: src.marginPt,
            backgroundColor: src.backgroundColor,
            items: copiedItems,
            annotations: copiedAnnotations
        )
        pages.insert(copyPage, at: idx + 1)
        selectedPageID = copyPage.id
        selectedImageID = copyPage.items.first?.id
        selectedAnnotationID = nil
        refreshEstimatedPDFSize(debounced: true)
        showToast("已复制页面")
    }

    func deletePage(id: UUID) {
        commitInlineTextIfNeeded()
        guard pages.count > 1, let idx = pages.firstIndex(where: { $0.id == id }) else {
            showToast("至少保留 1 个页面")
            return
        }
        recordUndoPoint()
        pages.remove(at: idx)
        let safeIdx = min(idx, pages.count - 1)
        selectedPageID = pages[safeIdx].id
        selectedImageID = pages[safeIdx].items.first?.id
        selectedAnnotationID = nil
        refreshEstimatedPDFSize(debounced: true)
        showToast("已删除页面")
    }

    func movePage(id: UUID, offset: Int) {
        commitInlineTextIfNeeded()
        guard let idx = pages.firstIndex(where: { $0.id == id }) else { return }
        let dest = idx + offset
        guard pages.indices.contains(dest) else { return }
        recordUndoPoint()
        let page = pages.remove(at: idx)
        pages.insert(page, at: dest)
        if selectedPageID != page.id {
            selectedPageID = page.id
            selectedImageID = nil
            selectedAnnotationID = nil
        }
    }

    func setCurrentPageSizePreset(_ preset: PDFPageSizePreset) {
        guard pages.indices.contains(selectedPageIndex) else { return }
        recordUndoPoint()
        let idx = selectedPageIndex
        pages[idx].sizePreset = preset
        if preset == .slide16x9 {
            pages[idx].orientation = .landscape
        }
        refitSingleImageIfOnlyOne(onPageIndex: idx)
        refreshEstimatedPDFSize(debounced: true)
    }

    func setCurrentPageOrientation(_ orientation: PDFPageOrientation) {
        guard pages.indices.contains(selectedPageIndex) else { return }
        guard pages[selectedPageIndex].sizePreset.supportsOrientationToggle else { return }
        recordUndoPoint()
        let idx = selectedPageIndex
        pages[idx].orientation = orientation
        refitSingleImageIfOnlyOne(onPageIndex: idx)
    }

    func setCurrentPageMargin(_ marginPt: CGFloat, recordUndo: Bool) {
        guard pages.indices.contains(selectedPageIndex) else { return }
        if recordUndo { recordUndoPoint() }
        pages[selectedPageIndex].marginPt = max(0, min(72, marginPt))
    }

    func setCurrentPageBackgroundColor(_ color: RGBAColor, recordUndo: Bool = true) {
        guard pages.indices.contains(selectedPageIndex) else { return }
        if recordUndo { recordUndoPoint() }
        pages[selectedPageIndex].backgroundColor = color
    }

    func applyCurrentBackgroundColorToAllPages() {
        guard let cur = currentPage else { return }
        recordUndoPoint()
        for i in pages.indices {
            pages[i].backgroundColor = cur.backgroundColor
        }
        showToast("已将页面背景色应用到全部 \(pages.count) 页")
    }

    private final class PageBackgroundColorPanelBridge: NSObject {
        let onColorPicked: (RGBAColor) -> Void

        init(onColorPicked: @escaping (RGBAColor) -> Void) {
            self.onColorPicked = onColorPicked
        }

        func present(initialColor: RGBAColor) {
            let panel = NSColorPanel.shared
            panel.showsAlpha = false
            panel.color = initialColor.nsColor
            panel.setTarget(self)
            panel.setAction(#selector(colorChanged(_:)))
            panel.orderFront(nil)
        }

        @objc func colorChanged(_ sender: NSColorPanel) {
            onColorPicked(RGBAColor(nsColor: sender.color))
        }
    }

    private var pageBgColorPanelBridge: PageBackgroundColorPanelBridge? = nil
    private var markupColorPanelBridge: PageBackgroundColorPanelBridge? = nil

    func openSystemColorPanelForPageBackground() {
        markupColorPanelBridge = nil
        let initial = currentPage?.backgroundColor ?? RGBAColor(red: 1, green: 1, blue: 1, alpha: 1)
        var didPushUndo = false
        var lastPageID: UUID? = nil
        let bridge = PageBackgroundColorPanelBridge { [weak self] picked in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if lastPageID != self.selectedPageID {
                    lastPageID = self.selectedPageID
                    didPushUndo = false
                }
                self.setCurrentPageBackgroundColor(picked, recordUndo: !didPushUndo)
                didPushUndo = true
            }
        }
        pageBgColorPanelBridge = bridge
        bridge.present(initialColor: initial)
    }

    func openSystemColorPanelForMarkup() {
        pageBgColorPanelBridge = nil
        var didPushUndo = false
        var lastTargetKey: (UUID, UUID?)? = nil
        let bridge = PageBackgroundColorPanelBridge { [weak self] picked in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let currentKey: (UUID, UUID?) = (self.selectedPageID, self.selectedAnnotationID)
                if lastTargetKey == nil || lastTargetKey!.0 != currentKey.0 || lastTargetKey!.1 != currentKey.1 {
                    lastTargetKey = currentKey
                    didPushUndo = false
                }
                self.setAnnotationColor(picked, recordUndo: !didPushUndo)
                didPushUndo = true
            }
        }
        markupColorPanelBridge = bridge
        bridge.present(initialColor: annotationColor)
    }

    func detachColorPanelIfNeeded() {
        guard pageBgColorPanelBridge != nil || markupColorPanelBridge != nil else { return }
        pageBgColorPanelBridge = nil
        markupColorPanelBridge = nil
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    func applyCurrentPageSetupToAllPages() {
        guard let cur = currentPage else { return }
        recordUndoPoint()
        for i in pages.indices {
            pages[i].sizePreset = cur.sizePreset
            pages[i].orientation = cur.orientation
            pages[i].marginPt = cur.marginPt
            pages[i].backgroundColor = cur.backgroundColor
            refitSingleImageIfOnlyOne(onPageIndex: i)
        }
        refreshEstimatedPDFSize(debounced: true)
        showToast("已将「\(cur.sizeSummaryText)」应用到全部 \(pages.count) 页")
    }

    func updateCompressionSpec(_ mutate: (inout PDFExportCompressionSpec) -> Void) {
        mutate(&compressionSpec)
        refreshEstimatedPDFSize(debounced: true)
    }

    func resetCompressionSpec() {
        compressionSpec = PDFExportCompressionSpec()
        refreshEstimatedPDFSize(debounced: false)
        showToast("已重置页面压缩规格")
    }

    private func refitSingleImageIfOnlyOne(onPageIndex idx: Int) {
        guard pages.indices.contains(idx), pages[idx].items.count == 1 else { return }
        let page = pages[idx]
        pages[idx].items[0].normalizedFrame = Self.fittedSingleItemFrame(for: page.items[0], on: page)
    }

    // MARK: - 插入图片（本 App 当前文件夹多选导入 / 外部文件浏览 / 拖拽导入）

    func promptInsertImagesFromDisk(asSeparatePages: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.prompt = asSeparatePages ? "导入为多页" : "插入到此页"
        panel.message = asSeparatePages ? "选择的每张图片将自动创建为一个独立页面" : "选择要插入到当前 PDF 页面的图片（可多选）"
        if let dir = currentFolderURL {
            panel.directoryURL = dir
        }
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        insertImages(from: panel.urls, asSeparatePages: asSeparatePages)
    }

    func insertImages(from urls: [URL], asSeparatePages: Bool) {
        let validURLs = urls.filter { !SupportedImages.isVideo($0) }
        var loaded: [(URL, CGImage)] = []
        for url in validURLs {
            if let cg = Self.loadCGImage(from: url) {
                loaded.append((url, cg))
            }
        }
        guard !loaded.isEmpty else {
            showToast("未能读取所选图片文件")
            return
        }

        recordUndoPoint()
        if asSeparatePages {
            let template = currentPage ?? PDFStudioPage()
            var insertPos = selectedPageIndex + 1
            var lastPageID = selectedPageID
            var lastItemID: UUID? = nil
            for (url, cg) in loaded {
                let item = PDFPlacedImageItem(
                    title: url.lastPathComponent,
                    sourceURL: url,
                    originalCGImage: cg
                )
                var page = PDFStudioPage(
                    sizePreset: template.sizePreset,
                    orientation: template.orientation,
                    marginPt: template.marginPt,
                    backgroundColor: template.backgroundColor,
                    items: [item],
                    annotations: []
                )
                page.items[0].normalizedFrame = Self.fittedSingleItemFrame(for: page.items[0], on: page)
                pages.insert(page, at: min(insertPos, pages.count))
                insertPos += 1
                lastPageID = page.id
                lastItemID = item.id
            }
            selectedPageID = lastPageID
            selectedImageID = lastItemID
            refreshEstimatedPDFSize(debounced: true)
            showToast("已导入 \(loaded.count) 页新图片")
        } else {
            guard pages.indices.contains(selectedPageIndex) else { return }
            let idx = selectedPageIndex
            var lastID: UUID? = nil
            for (offsetIdx, pair) in loaded.enumerated() {
                let (url, cg) = pair
                var item = PDFPlacedImageItem(
                    title: url.lastPathComponent,
                    sourceURL: url,
                    originalCGImage: cg
                )
                let existingCount = pages[idx].items.count
                if existingCount == 0 && loaded.count == 1 {
                    pages[idx].items.append(item)
                    pages[idx].items[0].normalizedFrame = Self.fittedSingleItemFrame(
                        for: pages[idx].items[0],
                        on: pages[idx]
                    )
                } else {
                    let pageSize = pages[idx].pageSizePoints
                    let margin = pages[idx].marginPt
                    var rect = Self.fittedNormalizedFrame(
                        imageAspect: item.effectiveAspectRatio,
                        pageSize: pageSize,
                        marginPt: margin,
                        maxCoverage: 0.54
                    )
                    let shift = CGFloat((existingCount + offsetIdx) % 6) * 0.035
                    rect.origin.x = min(1.0 - rect.width - 0.02, max(0.02, rect.origin.x + shift - 0.04))
                    rect.origin.y = min(1.0 - rect.height - 0.02, max(0.02, rect.origin.y + shift - 0.04))
                    item.normalizedFrame = rect
                    pages[idx].items.append(item)
                }
                lastID = item.id
            }
            selectedImageID = lastID
            refreshEstimatedPDFSize(debounced: true)
            showToast("已插入 \(loaded.count) 张图片到当前页")
        }
    }

    // MARK: - 选中图片移动、对齐、层级与删除

    func updateImageFrame(itemID: UUID, newFrame: CGRect, recordUndo: Bool) {
        guard pages.indices.contains(selectedPageIndex) else { return }
        guard let itemIdx = pages[selectedPageIndex].items.firstIndex(where: { $0.id == itemID }) else { return }
        if recordUndo { recordUndoPoint() }
        var w = max(0.04, newFrame.width)
        var h = max(0.04, newFrame.height)
        if w > 1.5 || h > 1.5 {
            let scaleDown = min(1.5 / w, 1.5 / h)
            w = max(0.04, w * scaleDown)
            h = max(0.04, h * scaleDown)
        }
        let clampedX = max(-w + 0.05, min(0.95, newFrame.origin.x))
        let clampedY = max(-h + 0.05, min(0.95, newFrame.origin.y))
        pages[selectedPageIndex].items[itemIdx].normalizedFrame = CGRect(
            x: clampedX, y: clampedY, width: w, height: h
        )
    }

    func alignSelectedImage(_ action: PDFImageAlignAction) {
        guard pages.indices.contains(selectedPageIndex),
              let itemIdx = selectedImageIndex else {
            showToast("请先选中一张图片")
            return
        }
        recordUndoPoint()
        let page = pages[selectedPageIndex]
        let pageSize = page.pageSizePoints
        let marginX = min(0.25, page.marginPt / max(1, pageSize.width))
        let marginY = min(0.25, page.marginPt / max(1, pageSize.height))
        var rect = page.items[itemIdx].normalizedFrame

        switch action {
        case .alignLeft:
            rect.origin.x = marginX
            showToast("已左对齐")
        case .alignCenterHorizontal:
            rect.origin.x = (1.0 - rect.width) * 0.5
            showToast("已水平居中")
        case .alignRight:
            rect.origin.x = 1.0 - marginX - rect.width
            showToast("已右对齐")
        case .alignTop:
            rect.origin.y = marginY
            showToast("已顶部对齐")
        case .alignCenterVertical:
            rect.origin.y = (1.0 - rect.height) * 0.5
            showToast("已垂直居中")
        case .alignBottom:
            rect.origin.y = 1.0 - marginY - rect.height
            showToast("已底部对齐")
        case .centerOnPage:
            rect.origin.x = (1.0 - rect.width) * 0.5
            rect.origin.y = (1.0 - rect.height) * 0.5
            showToast("已居中于页面")
        case .fitToMargins:
            rect = Self.fittedNormalizedFrame(
                imageAspect: page.items[itemIdx].effectiveAspectRatio,
                pageSize: pageSize,
                marginPt: page.marginPt
            )
            showToast("已适配页边距")
        }

        pages[selectedPageIndex].items[itemIdx].normalizedFrame = rect
    }

    func bringSelectedImageForward() {
        guard pages.indices.contains(selectedPageIndex),
              let itemIdx = selectedImageIndex,
              itemIdx + 1 < pages[selectedPageIndex].items.count else { return }
        recordUndoPoint()
        pages[selectedPageIndex].items.swapAt(itemIdx, itemIdx + 1)
        showToast("已上移一层")
    }

    func sendSelectedImageBackward() {
        guard pages.indices.contains(selectedPageIndex),
              let itemIdx = selectedImageIndex,
              itemIdx > 0 else { return }
        recordUndoPoint()
        pages[selectedPageIndex].items.swapAt(itemIdx, itemIdx - 1)
        showToast("已下移一层")
    }

    func duplicateSelectedImage() {
        guard pages.indices.contains(selectedPageIndex),
              let itemIdx = selectedImageIndex else { return }
        recordUndoPoint()
        let src = pages[selectedPageIndex].items[itemIdx]
        var shiftedFrame = src.normalizedFrame
        let maxOriginX = max(0.02, 0.96 - shiftedFrame.width)
        let maxOriginY = max(0.02, 0.96 - shiftedFrame.height)
        shiftedFrame.origin.x = max(0.02, min(maxOriginX, shiftedFrame.origin.x + 0.04))
        shiftedFrame.origin.y = max(0.02, min(maxOriginY, shiftedFrame.origin.y + 0.04))
        let copy = PDFPlacedImageItem(
            id: UUID(),
            title: src.title,
            sourceURL: src.sourceURL,
            originalCGImage: src.originalCGImage,
            removedBGCGImage: src.removedBGCGImage,
            editState: src.editState,
            normalizedFrame: shiftedFrame
        )
        pages[selectedPageIndex].items.append(copy)
        selectedImageID = copy.id
        refreshEstimatedPDFSize(debounced: true)
        showToast("已复制选中图片")
    }

    func deleteSelectedImage() {
        guard pages.indices.contains(selectedPageIndex),
              let itemIdx = selectedImageIndex else { return }
        recordUndoPoint()
        pages[selectedPageIndex].items.remove(at: itemIdx)
        selectedImageID = pages[selectedPageIndex].items.last?.id
        refreshEstimatedPDFSize(debounced: true)
        showToast("已移除选中图片")
    }

    // MARK: - 内部渲染与估算

    private func mutateSelectedImage(
        recordUndo: Bool,
        keepFrameAspect: Bool = false,
        _ mutate: (inout PDFPlacedImageItem) -> Void
    ) {
        guard pages.indices.contains(selectedPageIndex),
              let itemIdx = selectedImageIndex else { return }
        if recordUndo { recordUndoPoint() }
        let pageAspect = pages[selectedPageIndex].pageAspectRatio
        let oldCenter = CGPoint(
            x: pages[selectedPageIndex].items[itemIdx].normalizedFrame.midX,
            y: pages[selectedPageIndex].items[itemIdx].normalizedFrame.midY
        )
        let oldArea = pages[selectedPageIndex].items[itemIdx].normalizedFrame.width
            * pages[selectedPageIndex].items[itemIdx].normalizedFrame.height

        mutate(&pages[selectedPageIndex].items[itemIdx])
        pages[selectedPageIndex].items[itemIdx].rerender()

        if keepFrameAspect {
            let newAspect = pages[selectedPageIndex].items[itemIdx].effectiveAspectRatio
            let normRatio = newAspect / max(0.05, pageAspect)
            var newW = sqrt(max(0.005, oldArea * normRatio))
            var newH = newW / max(0.05, normRatio)
            let maxBound: CGFloat = 0.94
            if newW > maxBound {
                let s = maxBound / newW
                newW *= s; newH *= s
            }
            if newH > maxBound {
                let s = maxBound / newH
                newW *= s; newH *= s
            }
            let x = max(0.01, min(1 - newW - 0.01, oldCenter.x - newW * 0.5))
            let y = max(0.01, min(1 - newH - 0.01, oldCenter.y - newH * 0.5))
            pages[selectedPageIndex].items[itemIdx].normalizedFrame = CGRect(x: x, y: y, width: newW, height: newH)
        }

        if recordUndo {
            refreshHistogramOnly()
            refreshEstimatedPDFSize(debounced: true)
        }
    }

    func refreshSelectedImageEditorAssets() {
        assetRefreshTask?.cancel()
        guard let item = selectedImage else {
            filterThumbnails = [:]
            lightScrubStrip = []
            colorScrubStrip = []
            bwScrubStrip = []
            histogramData = nil
            return
        }
        let sourceCI = item.sourceCIImage
        let renderedCG = item.renderedCGImage
        assetRefreshTask = Task.detached(priority: .userInitiated) { [weak self] in
            let thumbs = ImagePipelineRenderer.shared.generateFilterThumbnails(from: sourceCI)
            let strips = ImagePipelineRenderer.shared.generateMasterScrubStrips(from: sourceCI)
            let hist = ImagePipelineRenderer.shared.computeHistogram(from: CIImage(cgImage: renderedCG))
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.filterThumbnails = thumbs
                self.lightScrubStrip = strips.light
                self.colorScrubStrip = strips.color
                self.bwScrubStrip = strips.bw
                self.histogramData = hist
            }
        }
    }

    private func refreshHistogramOnly() {
        guard let targetID = selectedImageID, let rendered = selectedImage?.renderedCGImage else { return }
        Task.detached(priority: .utility) { [weak self] in
            let hist = ImagePipelineRenderer.shared.computeHistogram(from: CIImage(cgImage: rendered))
            await MainActor.run {
                guard let self, self.selectedImageID == targetID else { return }
                self.histogramData = hist
            }
        }
    }

    func refreshEstimatedPDFSize(debounced: Bool = true) {
        sizeEstimateTask?.cancel()
        let pagesCopy = pages
        let specCopy = compressionSpec
        isEstimatingPDFSize = true
        sizeEstimateTask = Task.detached(priority: .utility) { [weak self] in
            if debounced {
                try? await Task.sleep(nanoseconds: 220_000_000)
            }
            guard !Task.isCancelled else { return }
            let data = PDFStudioExporter.renderPDFData(pages: pagesCopy, compression: specCopy)
            await MainActor.run {
                guard let self, !Task.isCancelled else { return }
                self.isEstimatingPDFSize = false
                self.estimatedPDFByteCount = data?.count
            }
        }
    }

    // MARK: - 另存 PDF / 系统打印

    /// 另存为 PDF（始终弹出系统保存面板让用户选择位置与文件名，并在后台线程生成写入）
    func saveAsPDFWithPanel() {
        commitInlineTextIfNeeded()
        guard !isExporting else { return }
        PDFStudioExporter.exportWithSavePanel(
            pages: pages,
            compression: compressionSpec,
            suggestedName: suggestedDocumentName,
            initialDirectory: lastSavedPDFURL?.deletingLastPathComponent() ?? currentFolderURL,
            onBeginExport: { [weak self] in
                self?.isExporting = true
                self?.showToast("正在导出 PDF…")
            }
        ) { [weak self] result in
            guard let self else { return }
            self.isExporting = false
            switch result {
            case .success(let url):
                self.lastSavedPDFURL = url
                self.hasSavedCurrentState = true
                self.showToast("已另存 PDF「\(url.lastPathComponent)」")
            case .failure(let err):
                self.showToast("另存失败：\(err.localizedDescription)")
            case .none:
                break
            }
        }
    }

    func printCurrentPDFDocument() {
        commitInlineTextIfNeeded()
        guard !isExporting else { return }
        let pagesSnapshot = pages
        let compressionSnapshot = compressionSpec
        let jobTitle = suggestedDocumentName
        isExporting = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let data = PDFStudioExporter.renderPDFData(pages: pagesSnapshot, compression: compressionSnapshot)
            await MainActor.run {
                guard let self else { return }
                self.isExporting = false
                guard let data, PDFStudioExporter.presentPrintPanel(pdfData: data, pages: pagesSnapshot, jobTitle: jobTitle) else {
                    self.showToast("无法启动打印任务")
                    return
                }
            }
        }
    }

    // MARK: - 几何与加载工具

    nonisolated static func fittedSingleItemFrame(
        for item: PDFPlacedImageItem,
        on page: PDFStudioPage
    ) -> CGRect {
        let imgAspect = max(0.05, item.effectiveAspectRatio)
        if page.sizePreset == .fitImage && page.marginPt <= 0.001 {
            let pageAspect = page.pageAspectRatio
            if abs(pageAspect - imgAspect) / imgAspect < 0.01 {
                return CGRect(x: 0, y: 0, width: 1, height: 1)
            }
        }
        return fittedNormalizedFrame(
            imageAspect: imgAspect,
            pageSize: page.pageSizePoints,
            marginPt: page.marginPt
        )
    }

    nonisolated static func fittedNormalizedFrame(
        imageAspect: CGFloat,
        pageSize: CGSize,
        marginPt: CGFloat,
        maxCoverage: CGFloat = 1.0
    ) -> CGRect {
        let safeW = max(20, pageSize.width - marginPt * 2) * maxCoverage
        let safeH = max(20, pageSize.height - marginPt * 2) * maxCoverage
        let safeAspect = safeW / max(1, safeH)

        let drawW: CGFloat
        let drawH: CGFloat
        if imageAspect >= safeAspect {
            drawW = safeW
            drawH = drawW / max(0.05, imageAspect)
        } else {
            drawH = safeH
            drawW = drawH * imageAspect
        }

        let normW = drawW / max(1, pageSize.width)
        let normH = drawH / max(1, pageSize.height)
        return CGRect(
            x: (1.0 - normW) * 0.5,
            y: (1.0 - normH) * 0.5,
            width: normW,
            height: normH
        )
    }

    nonisolated static func loadCGImage(from url: URL) -> CGImage? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

// MARK: - 原生 CoreGraphics PDF 渲染器（支持全页标注 + 体积压缩/DPI 重采样 + PDFKit 打印）

enum PDFStudioExporter {
    static func renderPDFData(
        pages: [PDFStudioPage],
        compression: PDFExportCompressionSpec = PDFExportCompressionSpec()
    ) -> Data? {
        guard !pages.isEmpty else { return nil }

        if compression.compressionMode == .targetFileSize {
            let targetBytes = max(30 * 1024, compression.targetMaxKilobytes * 1024)
            // 先试高画质，再二分搜索质量与适度降采样以满足目标体积上限
            let highTry = buildPDFData(pages: pages, dpiCap: compression.resolution.maxDPI, jpegQuality: 0.90, stripMetadata: compression.stripMetadata)
            if let highTry, highTry.count <= targetBytes {
                return highTry
            }
            var lowQ: Double = 0.16
            var highQ: Double = 0.88
            var bestData: Data? = nil
            for _ in 0..<6 {
                let midQ = (lowQ + highQ) * 0.5
                if let attempt = buildPDFData(pages: pages, dpiCap: compression.resolution.maxDPI ?? 180, jpegQuality: midQ, stripMetadata: compression.stripMetadata) {
                    if attempt.count <= targetBytes {
                        bestData = attempt
                        lowQ = midQ
                    } else {
                        highQ = midQ
                    }
                }
            }
            if let bestData { return bestData }
            return buildPDFData(pages: pages, dpiCap: min(compression.resolution.maxDPI ?? 120, 120), jpegQuality: 0.25, stripMetadata: compression.stripMetadata)
        } else {
            let q: Double? = (compression.hasCustomQuality && compression.quality < 0.99) ? compression.quality : nil
            return buildPDFData(pages: pages, dpiCap: compression.resolution.maxDPI, jpegQuality: q, stripMetadata: compression.stripMetadata)
        }
    }

    private static func buildPDFData(
        pages: [PDFStudioPage],
        dpiCap: CGFloat?,
        jpegQuality: Double?,
        stripMetadata: Bool
    ) -> Data? {
        let mutableData = NSMutableData()
        guard let consumer = CGDataConsumer(data: mutableData as CFMutableData) else {
            return nil
        }

        var initialBox = CGRect(origin: .zero, size: pages[0].pageSizePoints)
        let auxiliaryInfo: CFDictionary? = stripMetadata
            ? nil
            : ([
                kCGPDFContextCreator: "Plane PDF Studio",
                kCGPDFContextTitle: pages.first?.items.first?.title ?? "Plane PDF"
            ] as CFDictionary)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &initialBox, auxiliaryInfo) else {
            return nil
        }

        for page in pages {
            var pageBox = CGRect(origin: .zero, size: page.pageSizePoints)
            let boxData = NSData(bytes: &pageBox, length: MemoryLayout<CGRect>.size)
            let pageInfo: [CFString: Any] = [
                kCGPDFContextMediaBox: boxData
            ]
            ctx.beginPDFPage(pageInfo as CFDictionary)

            // 纸张背景底色（默认纯白，支持每页独立自定义颜色）
            ctx.setFillColor(page.backgroundColor.cgColor)
            ctx.fill(pageBox)

            // 1. 绘制放置图片（左上角归一化坐标 -> PDF 左下角坐标系）
            ctx.interpolationQuality = .high
            for item in page.items {
                let norm = item.normalizedFrame
                let drawW = norm.width * pageBox.width
                let drawH = norm.height * pageBox.height
                let drawX = norm.minX * pageBox.width
                let drawY = pageBox.height - (norm.minY * pageBox.height) - drawH
                let drawRect = CGRect(x: drawX, y: drawY, width: drawW, height: drawH)

                let prepared = prepareImageForPDF(
                    item.renderedCGImage,
                    drawSizePoints: CGSize(width: drawW, height: drawH),
                    dpiCap: dpiCap,
                    jpegQuality: jpegQuality,
                    stripMetadata: stripMetadata
                )
                ctx.draw(prepared, in: drawRect)
            }

            // 2. 绘制全页标注（翻转 Y 轴至左上角原点坐标系以直接复用 AnnotationRenderer）
            if !page.annotations.isEmpty {
                ctx.saveGState()
                ctx.translateBy(x: 0, y: pageBox.height)
                ctx.scaleBy(x: 1, y: -1)
                let targetRect = CGRect(origin: .zero, size: pageBox.size)

                // 如果存在马赛克标注，生成本页的轻量化合成底图用于局部马赛克采样
                var mosaicBase: CGImage? = nil
                if page.annotations.contains(where: { if case .mosaic = $0.kind { return true }; return false }) {
                    mosaicBase = rasterizePageImagesOnly(page: page, scale: 1.5)
                }

                for ann in page.annotations {
                    if case .mosaic(_, _, let scaleRatio, let style) = ann.kind {
                        let pix = mosaicBase.flatMap {
                            ImagePipelineRenderer.shared.createMosaicCGImage(from: $0, pixelScaleRatio: scaleRatio, style: style)
                        }
                        AnnotationRenderer.draw(item: ann, in: ctx, imageDrawRect: targetRect, pixelatedCGImage: pix, isSelected: false)
                    }
                }

                let hasInk = page.annotations.contains(where: { $0.participatesInInkLayer })
                if hasInk {
                    ctx.beginTransparencyLayer(in: targetRect, auxiliaryInfo: nil)
                    for ann in page.annotations where ann.participatesInInkLayer {
                        AnnotationRenderer.draw(item: ann, in: ctx, imageDrawRect: targetRect, pixelatedCGImage: nil, isSelected: false)
                    }
                    ctx.endTransparencyLayer()
                }

                AnnotationRenderer.drawSpotlightVeil(items: page.annotations, in: ctx, imageDrawRect: targetRect)

                for ann in page.annotations {
                    if case .mosaic = ann.kind { continue }
                    if case .spotlight = ann.kind { continue }
                    if ann.participatesInInkLayer { continue }
                    AnnotationRenderer.draw(item: ann, in: ctx, imageDrawRect: targetRect, pixelatedCGImage: nil, isSelected: false)
                }
                ctx.restoreGState()
            }

            ctx.endPDFPage()
        }

        ctx.closePDF()
        return mutableData as Data
    }

    static func rasterizePageImagesOnly(page: PDFStudioPage, scale: CGFloat) -> CGImage? {
        let size = page.pageSizePoints
        let w = max(32, Int((size.width * scale).rounded()))
        let h = max(32, Int((size.height * scale).rounded()))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(page.backgroundColor.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        for item in page.items {
            let n = item.normalizedFrame
            let rw = n.width * CGFloat(w)
            let rh = n.height * CGFloat(h)
            let rx = n.minX * CGFloat(w)
            let ry = CGFloat(h) - n.minY * CGFloat(h) - rh
            ctx.draw(item.renderedCGImage, in: CGRect(x: rx, y: ry, width: rw, height: rh))
        }
        return ctx.makeImage()
    }

    private static func imageHasNonOpaqueAlpha(_ image: CGImage) -> Bool {
        let alphaInfo = image.alphaInfo
        switch alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        case .alphaOnly:
            return true
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            break
        @unknown default:
            return true
        }

        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return false }

        let isFloat = image.bitmapInfo.contains(.floatComponents)
        if image.bitsPerComponent == 8,
           image.bitsPerPixel == 32,
           !isFloat,
           let cfData = image.dataProvider?.data,
           let basePtr = CFDataGetBytePtr(cfData) {
            let bytesPerRow = image.bytesPerRow
            let totalBytes = CFDataGetLength(cfData)
            if totalBytes >= bytesPerRow * h && bytesPerRow >= w * 4 {
                let isLittle = image.bitmapInfo.contains(.byteOrder32Little)
                let alphaOffset: Int
                switch alphaInfo {
                case .premultipliedLast, .last:
                    alphaOffset = isLittle ? 0 : 3
                case .premultipliedFirst, .first:
                    alphaOffset = isLittle ? 3 : 0
                default:
                    alphaOffset = 3
                }
                let corners = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
                for (cx, cy) in corners {
                    if basePtr[cy * bytesPerRow + cx * 4 + alphaOffset] < 255 {
                        return true
                    }
                }
                let step = (w * h > 4_000_000) ? 2 : 1
                var y = 0
                while y < h {
                    let row = basePtr.advanced(by: y * bytesPerRow)
                    var x = 0
                    while x < w {
                        if row[x * 4 + alphaOffset] < 255 {
                            return true
                        }
                        x += step
                    }
                    y += step
                }
                return false
            }
        }

        let probeW = min(w, 256)
        let probeH = min(h, 256)
        var buffer = [UInt8](repeating: 255, count: probeW * probeH * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buffer,
            width: probeW,
            height: probeH,
            bitsPerComponent: 8,
            bytesPerRow: probeW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return true
        }
        ctx.clear(CGRect(x: 0, y: 0, width: probeW, height: probeH))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: probeW, height: probeH))
        var idx = 3
        while idx < buffer.count {
            if buffer[idx] < 255 {
                return true
            }
            idx += 4
        }
        return false
    }

    private static func prepareImageForPDF(
        _ image: CGImage,
        drawSizePoints: CGSize,
        dpiCap: CGFloat?,
        jpegQuality: Double?,
        stripMetadata: Bool = false
    ) -> CGImage {
        var working = image
        let hasTransparency = imageHasNonOpaqueAlpha(image)

        // 1. 若设定了 DPI 上限，按实际排布物理尺寸进行高质量降采样（不透明图保持 noneSkipLast，确保后续可进行 JPEG 压缩）
        if let dpi = dpiCap {
            let targetW = max(32, Int((drawSizePoints.width / 72.0 * dpi).rounded()))
            let targetH = max(32, Int((drawSizePoints.height / 72.0 * dpi).rounded()))
            if working.width > targetW || working.height > targetH {
                let scale = min(CGFloat(targetW) / CGFloat(max(1, working.width)),
                                CGFloat(targetH) / CGFloat(max(1, working.height)))
                let nw = max(16, Int((CGFloat(working.width) * scale).rounded()))
                let nh = max(16, Int((CGFloat(working.height) * scale).rounded()))
                let cs: CGColorSpace = {
                    if let existing = working.colorSpace, existing.model == .rgb {
                        return existing
                    }
                    return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                }()
                let alphaRaw = hasTransparency
                    ? CGImageAlphaInfo.premultipliedLast.rawValue
                    : CGImageAlphaInfo.noneSkipLast.rawValue
                if let ctx = CGContext(
                    data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: alphaRaw
                ) {
                    ctx.interpolationQuality = .high
                    if !hasTransparency {
                        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                        ctx.fill(CGRect(x: 0, y: 0, width: nw, height: nh))
                    }
                    ctx.draw(working, in: CGRect(x: 0, y: 0, width: nw, height: nh))
                    if let resized = ctx.makeImage() {
                        working = resized
                    }
                }
            }
        }

        // 2. 若启用有损压缩画质，重编码为 JPEG 嵌入 PDF 流（仅对无真实透明像素的图像生效）
        if let q = jpegQuality, !hasTransparency {
            let imageToEncode: CGImage
            switch working.alphaInfo {
            case .none, .noneSkipFirst, .noneSkipLast:
                imageToEncode = working
            default:
                let cs: CGColorSpace = {
                    if let existing = working.colorSpace, existing.model == .rgb {
                        return existing
                    }
                    return CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                }()
                if let ctx = CGContext(
                    data: nil,
                    width: working.width,
                    height: working.height,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ) {
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: working.width, height: working.height))
                    ctx.draw(working, in: CGRect(x: 0, y: 0, width: working.width, height: working.height))
                    imageToEncode = ctx.makeImage() ?? working
                } else {
                    imageToEncode = working
                }
            }

            let data = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) {
                var props: [CFString: Any] = [
                    kCGImageDestinationLossyCompressionQuality: q
                ]
                if stripMetadata {
                    props[kCGImagePropertyExifDictionary] = [:] as CFDictionary
                    props[kCGImagePropertyGPSDictionary] = [:] as CFDictionary
                    props[kCGImagePropertyTIFFDictionary] = [:] as CFDictionary
                    props[kCGImagePropertyIPTCDictionary] = [:] as CFDictionary
                }
                CGImageDestinationAddImage(dest, imageToEncode, props as CFDictionary)
                if CGImageDestinationFinalize(dest),
                   let provider = CGDataProvider(data: data as CFData),
                   let jpegCG = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                    working = jpegCG
                }
            }
        }

        return working
    }

    static func writeSinglePagePDF(
        cgImage: CGImage,
        preset: PDFPageSizePreset,
        orientation: PDFPageOrientation,
        marginPt: CGFloat,
        to url: URL
    ) throws {
        let effectiveMargin: CGFloat = (preset == .fitImage) ? 0 : marginPt
        let item = PDFPlacedImageItem(title: url.lastPathComponent, originalCGImage: cgImage)
        var page = PDFStudioPage(sizePreset: preset, orientation: orientation, marginPt: effectiveMargin, items: [item], annotations: [])
        page.items[0].normalizedFrame = PDFStudioState.fittedSingleItemFrame(for: page.items[0], on: page)
        guard let data = renderPDFData(pages: [page]) else {
            throw NSError(domain: "Plane.PDFExport", code: -1, userInfo: [NSLocalizedDescriptionKey: "生成 PDF 数据失败"])
        }
        try data.write(to: url, options: .atomic)
    }

    @MainActor
    static func exportWithSavePanel(
        pages: [PDFStudioPage],
        compression: PDFExportCompressionSpec = PDFExportCompressionSpec(),
        suggestedName: String,
        initialDirectory: URL? = nil,
        onBeginExport: (() -> Void)? = nil,
        completion: @escaping (Result<URL, Error>?) -> Void
    ) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(suggestedName).pdf"
        panel.prompt = "导出 PDF"
        if let dir = initialDirectory {
            panel.directoryURL = dir
        }

        let handle: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else {
                completion(nil)
                return
            }
            onBeginExport?()
            let pagesSnapshot = pages
            let compressionSnapshot = compression
            Task.detached(priority: .userInitiated) {
                guard let data = renderPDFData(pages: pagesSnapshot, compression: compressionSnapshot) else {
                    await MainActor.run {
                        completion(.failure(NSError(domain: "Plane.PDFExport", code: -2, userInfo: [NSLocalizedDescriptionKey: "生成 PDF 失败"])))
                    }
                    return
                }
                do {
                    try data.write(to: url, options: .atomic)
                    await MainActor.run {
                        completion(.success(url))
                    }
                } catch {
                    await MainActor.run {
                        completion(.failure(error))
                    }
                }
            }
        }

        if let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) {
            panel.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(panel.runModal())
        }
    }

    @MainActor
    @discardableResult
    static func presentPrintPanel(
        pdfData: Data,
        pages: [PDFStudioPage],
        jobTitle: String
    ) -> Bool {
        guard let pdfDoc = PDFDocument(data: pdfData) else {
            return false
        }
        let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        printInfo.topMargin = 0
        printInfo.bottomMargin = 0
        printInfo.leftMargin = 0
        printInfo.rightMargin = 0
        printInfo.isHorizontallyCentered = true
        printInfo.isVerticallyCentered = true
        if let first = pages.first {
            let size = first.pageSizePoints
            printInfo.orientation = size.width > size.height ? .landscape : .portrait
        }

        guard let op = pdfDoc.printOperation(
            for: printInfo,
            scalingMode: .pageScaleToFit,
            autoRotate: true
        ) else {
            return false
        }
        op.jobTitle = jobTitle
        op.showsPrintPanel = true
        op.showsProgressPanel = true

        if let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) {
            op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            op.run()
        }
        return true
    }

    @MainActor
    @discardableResult
    static func printPages(
        _ pages: [PDFStudioPage],
        compression: PDFExportCompressionSpec = PDFExportCompressionSpec(),
        jobTitle: String
    ) -> Bool {
        guard let data = renderPDFData(pages: pages, compression: compression) else {
            return false
        }
        return presentPrintPanel(pdfData: data, pages: pages, jobTitle: jobTitle)
    }
}
