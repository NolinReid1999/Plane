import AppKit
import CoreGraphics
import CoreImage
import ImageIO
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - PDF 页面规格与枚举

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

enum PDFStudioTab: String, CaseIterable, Identifiable {
    case page = "页面"
    case adjust = "调整"
    case filter = "滤镜"
    case crop = "裁剪"

    var id: String { rawValue }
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
    /// 未应用当前编辑参数的原始图像
    var originalCGImage: CGImage
    /// 供核心渲染管线使用的原始 CIImage
    var sourceCIImage: CIImage
    /// 独立编辑状态（光效/颜色/黑白/白平衡/曲线/色阶/滤镜/裁剪/旋转/透视）
    var editState: ImageEditState
    /// 在页面坐标系中的归一化矩形 [0, 1] × [0, 1]（左上角原点）
    var normalizedFrame: CGRect
    /// 最新渲染后的位图缓存（随 editState 更新）
    var renderedCGImage: CGImage
    /// 用于高效触发视图刷新的版本号
    var renderVersion: Int = 0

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
        editState: ImageEditState = ImageEditState(),
        normalizedFrame: CGRect = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84)
    ) {
        self.id = id
        self.title = title
        self.sourceURL = sourceURL
        self.originalCGImage = originalCGImage
        let ci = CIImage(cgImage: originalCGImage)
        self.sourceCIImage = ci
        self.editState = editState
        self.normalizedFrame = normalizedFrame
        if editState.isClean {
            self.renderedCGImage = originalCGImage
        } else {
            self.renderedCGImage = ImagePipelineRenderer.shared.renderFinalCGImage(source: ci, state: editState) ?? originalCGImage
        }
    }

    mutating func rerender() {
        if editState.isClean {
            renderedCGImage = originalCGImage
        } else if let rendered = ImagePipelineRenderer.shared.renderFinalCGImage(source: sourceCIImage, state: editState) {
            renderedCGImage = rendered
        }
        renderVersion &+= 1
    }
}

// MARK: - PDF 页面模型

struct PDFStudioPage: Identifiable, Equatable {
    let id: UUID
    var sizePreset: PDFPageSizePreset
    var orientation: PDFPageOrientation
    /// 页边距（pt，0...72）
    var marginPt: CGFloat
    var items: [PDFPlacedImageItem]

    init(
        id: UUID = UUID(),
        sizePreset: PDFPageSizePreset = .a4,
        orientation: PDFPageOrientation = .portrait,
        marginPt: CGFloat = 28,
        items: [PDFPlacedImageItem] = []
    ) {
        self.id = id
        self.sizePreset = sizePreset
        self.orientation = orientation
        self.marginPt = marginPt
        self.items = items
    }

    /// 实际 PDF 物理页面尺寸（72 pt / inch）
    var pageSizePoints: CGSize {
        if sizePreset == .fitImage, let first = items.first {
            let imgW = CGFloat(max(1, first.renderedCGImage.width))
            let imgH = CGFloat(max(1, first.renderedCGImage.height))
            // 归一化至长边 841.89pt（A4 高度尺度），保证打印与阅读比例自然舒适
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

// MARK: - PDF 高级排版编辑器状态（共享 Plane 调整/滤镜宿主协议）

@MainActor
final class PDFStudioState: ObservableObject, PictureAdjustmentHost {
    @Published var pages: [PDFStudioPage] = []
    @Published var selectedPageID: UUID
    @Published var selectedImageID: UUID? {
        didSet {
            if selectedImageID != oldValue {
                syncDraftCropToSelectedImage()
                refreshSelectedImageEditorAssets()
            }
        }
    }
    @Published var activeTab: PDFStudioTab = .page {
        didSet {
            if activeTab == .crop {
                syncDraftCropToSelectedImage()
            }
        }
    }

    /// 当前页面画布预览缩放倍率（1.0 = 自动适配视图）
    @Published var canvasZoom: CGFloat = 1.0
    /// 是否按住对比原图
    @Published var isComparingOriginal: Bool = false
    /// 居中/边缘吸附开关
    @Published var isSnapEnabled: Bool = true
    /// 裁剪草稿区（在当前选中图片的未裁剪基准空间内，[0, 1]×[0, 1]）
    @Published var draftCropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @Published var cropAspectPreset: CropAspectPreset = .free
    @Published var isCropAspectPortrait: Bool = false

    /// 供 PictureAdjustmentHost 使用的实时缩略图/直方图/通道状态
    @Published var filterThumbnails: [PhotoFilterPreset: CGImage] = [:]
    @Published var lightScrubStrip: [CGImage] = []
    @Published var colorScrubStrip: [CGImage] = []
    @Published var bwScrubStrip: [CGImage] = []
    @Published var histogramData: HistogramData? = nil
    @Published var activeSamplerMode: CanvasSamplerMode? = nil
    @Published var selectedCurveChannel: AdjustChannel = .rgb
    @Published var selectedLevelsChannel: AdjustChannel = .rgb
    @Published var selectedSelectiveColorTarget: SelectiveColorTarget = .red

    @Published var suggestedDocumentName: String = "Plane-文档"
    @Published var statusToast: String? = nil

    private struct Snapshot {
        let pages: [PDFStudioPage]
        let selectedPageID: UUID
        let selectedImageID: UUID?
    }

    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var isDraggingContinuousEdit: Bool = false
    private var continuousEditPreSnapshot: Snapshot? = nil
    private var assetRefreshTask: Task<Void, Never>? = nil
    private var toastTask: Task<Void, Never>? = nil

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var supportsCanvasSampling: Bool { false }

    init(
        initialImage: CGImage,
        title: String,
        sourceURL: URL?,
        initialEditState: ImageEditState = ImageEditState(),
        defaultPreset: PDFPageSizePreset = .a4
    ) {
        let baseName = URL(fileURLWithPath: title).deletingPathExtension().lastPathComponent
        self.suggestedDocumentName = baseName.isEmpty ? "Plane-文档" : baseName

        let pageID = UUID()
        var page = PDFStudioPage(
            id: pageID,
            sizePreset: defaultPreset,
            orientation: .portrait,
            marginPt: 28,
            items: []
        )
        var item = PDFPlacedImageItem(
            title: title,
            sourceURL: sourceURL,
            originalCGImage: initialImage,
            editState: initialEditState
        )
        item.normalizedFrame = Self.fittedNormalizedFrame(
            imageAspect: item.effectiveAspectRatio,
            pageSize: page.pageSizePoints,
            marginPt: page.marginPt
        )
        page.items = [item]

        self.pages = [page]
        self.selectedPageID = pageID
        self.selectedImageID = item.id

        syncDraftCropToSelectedImage()
        refreshSelectedImageEditorAssets()
    }

    deinit {
        assetRefreshTask?.cancel()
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

    // MARK: - 当前页与当前选中图片访问器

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
        guard selectedImage != nil else { return }
        mutateSelectedImage(recordUndo: true, keepFrameAspect: true) { target in
            target.editState = ImageEditState()
        }
        syncDraftCropToSelectedImage()
        showToast("已还原选中图片的全部编辑")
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

    // MARK: - 裁剪 / 旋转 / 翻转 / 透视（仅对当前选中图片生效）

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
        guard let item = selectedImage else { return }
        let baseAspect = uncroppedRenderedAspectRatio(for: item)
        let targetRatio: CGFloat? = {
            switch cropAspectPreset {
            case .free: return nil
            case .square: return 1.0
            case .ratio4x3: return isCropAspectPortrait ? (3.0 / 4.0) : (4.0 / 3.0)
            case .ratio16x9: return isCropAspectPortrait ? (9.0 / 16.0) : (16.0 / 9.0)
            case .ratio3x2: return isCropAspectPortrait ? (2.0 / 3.0) : (3.0 / 2.0)
            }
        }()
        guard let targetRatio else { return }
        let cx = draftCropRect.midX
        let cy = draftCropRect.midY
        // 在归一化坐标中，w_norm * baseAspect / h_norm == targetRatio => w_norm / h_norm == targetRatio / baseAspect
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

    func syncDraftCropToSelectedImage() {
        if let crop = selectedImage?.editState.cropRect {
            draftCropRect = crop
        } else {
            draftCropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
    }

    /// 供裁剪模式下在画布上显示「未裁剪但已应用旋转/调色/滤镜」的底图
    func uncroppedPreviewCGImage(for item: PDFPlacedImageItem) -> CGImage {
        if item.editState.cropRect == nil {
            return item.renderedCGImage
        }
        var tempState = item.editState
        tempState.cropRect = nil
        return ImagePipelineRenderer.shared.renderFinalCGImage(source: item.sourceCIImage, state: tempState) ?? item.renderedCGImage
    }

    private func uncroppedRenderedAspectRatio(for item: PDFPlacedImageItem) -> CGFloat {
        let img = uncroppedPreviewCGImage(for: item)
        return CGFloat(max(1, img.width)) / CGFloat(max(1, img.height))
    }

    // MARK: - 撤销 / 重做

    private func captureSnapshot() -> Snapshot {
        Snapshot(pages: pages, selectedPageID: selectedPageID, selectedImageID: selectedImageID)
    }

    private func pushUndoSnapshot(_ snap: Snapshot) {
        undoStack.append(snap)
        if undoStack.count > 40 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }

    func recordUndoPoint() {
        pushUndoSnapshot(captureSnapshot())
    }

    func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(captureSnapshot())
        pages = prev.pages
        selectedPageID = prev.selectedPageID
        selectedImageID = prev.selectedImageID
        syncDraftCropToSelectedImage()
        refreshSelectedImageEditorAssets()
        showToast("已撤销")
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(captureSnapshot())
        pages = next.pages
        selectedPageID = next.selectedPageID
        selectedImageID = next.selectedImageID
        syncDraftCropToSelectedImage()
        refreshSelectedImageEditorAssets()
        showToast("已重做")
    }

    // MARK: - 页面管理（新增 / 删除 / 复制 / 排序 / 设置纸张与边距）

    func selectPage(_ id: UUID) {
        guard let page = pages.first(where: { $0.id == id }) else { return }
        selectedPageID = id
        if let curImg = selectedImageID, page.items.contains(where: { $0.id == curImg }) {
            // keep
        } else {
            selectedImageID = page.items.first?.id
        }
    }

    func addBlankPage(afterPageID: UUID? = nil) {
        recordUndoPoint()
        let template = currentPage ?? PDFStudioPage()
        let newPage = PDFStudioPage(
            sizePreset: template.sizePreset == .fitImage ? .a4 : template.sizePreset,
            orientation: template.orientation,
            marginPt: template.marginPt,
            items: []
        )
        if let targetID = afterPageID ?? Optional(selectedPageID),
           let idx = pages.firstIndex(where: { $0.id == targetID }) {
            pages.insert(newPage, at: idx + 1)
        } else {
            pages.append(newPage)
        }
        selectedPageID = newPage.id
        selectedImageID = nil
        showToast("已新增第 \(selectedPageIndex + 1) 页")
    }

    func duplicatePage(id: UUID) {
        guard let idx = pages.firstIndex(where: { $0.id == id }) else { return }
        recordUndoPoint()
        let src = pages[idx]
        let copiedItems = src.items.map { item -> PDFPlacedImageItem in
            var copy = item
            copy = PDFPlacedImageItem(
                id: UUID(),
                title: item.title,
                sourceURL: item.sourceURL,
                originalCGImage: item.originalCGImage,
                editState: item.editState,
                normalizedFrame: item.normalizedFrame
            )
            return copy
        }
        let copyPage = PDFStudioPage(
            id: UUID(),
            sizePreset: src.sizePreset,
            orientation: src.orientation,
            marginPt: src.marginPt,
            items: copiedItems
        )
        pages.insert(copyPage, at: idx + 1)
        selectedPageID = copyPage.id
        selectedImageID = copyPage.items.first?.id
        showToast("已复制页面")
    }

    func deletePage(id: UUID) {
        guard pages.count > 1, let idx = pages.firstIndex(where: { $0.id == id }) else {
            showToast("至少保留 1 个页面")
            return
        }
        recordUndoPoint()
        pages.remove(at: idx)
        let safeIdx = min(idx, pages.count - 1)
        selectedPageID = pages[safeIdx].id
        selectedImageID = pages[safeIdx].items.first?.id
        showToast("已删除页面")
    }

    func movePage(id: UUID, offset: Int) {
        guard let idx = pages.firstIndex(where: { $0.id == id }) else { return }
        let dest = idx + offset
        guard pages.indices.contains(dest) else { return }
        recordUndoPoint()
        let page = pages.remove(at: idx)
        pages.insert(page, at: dest)
        selectedPageID = page.id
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

    func applyCurrentPageSetupToAllPages() {
        guard let cur = currentPage else { return }
        recordUndoPoint()
        for i in pages.indices {
            pages[i].sizePreset = cur.sizePreset
            pages[i].orientation = cur.orientation
            pages[i].marginPt = cur.marginPt
            refitSingleImageIfOnlyOne(onPageIndex: i)
        }
        showToast("已将「\(cur.sizeSummaryText)」应用到全部 \(pages.count) 页")
    }

    private func refitSingleImageIfOnlyOne(onPageIndex idx: Int) {
        guard pages.indices.contains(idx), pages[idx].items.count == 1 else { return }
        let page = pages[idx]
        let item = page.items[0]
        pages[idx].items[0].normalizedFrame = Self.fittedNormalizedFrame(
            imageAspect: item.effectiveAspectRatio,
            pageSize: page.pageSizePoints,
            marginPt: page.marginPt
        )
    }

    // MARK: - 插入图片（插入到当前页 / 批量导入为多页）

    func promptInsertImagesToCurrentPage() {
        let urls = pickImageURLs(prompt: "插入到此页", message: "选择要插入到当前 PDF 页面的图片（可多选）")
        guard !urls.isEmpty else { return }
        insertImages(from: urls, asSeparatePages: false)
    }

    func promptImportImagesAsNewPages() {
        let urls = pickImageURLs(prompt: "导入为多页", message: "选择的每张图片将自动创建为一个独立页面")
        guard !urls.isEmpty else { return }
        insertImages(from: urls, asSeparatePages: true)
    }

    private func pickImageURLs(prompt: String, message: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.prompt = prompt
        panel.message = message
        guard panel.runModal() == .OK else { return [] }
        return panel.urls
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
                var page = PDFStudioPage(
                    sizePreset: template.sizePreset,
                    orientation: template.orientation,
                    marginPt: template.marginPt,
                    items: []
                )
                var item = PDFPlacedImageItem(
                    title: url.lastPathComponent,
                    sourceURL: url,
                    originalCGImage: cg
                )
                item.normalizedFrame = Self.fittedNormalizedFrame(
                    imageAspect: item.effectiveAspectRatio,
                    pageSize: page.pageSizePoints,
                    marginPt: page.marginPt
                )
                page.items = [item]
                pages.insert(page, at: min(insertPos, pages.count))
                insertPos += 1
                lastPageID = page.id
                lastItemID = item.id
            }
            selectedPageID = lastPageID
            selectedImageID = lastItemID
            showToast("已导入 \(loaded.count) 页新图片")
        } else {
            guard pages.indices.contains(selectedPageIndex) else { return }
            let idx = selectedPageIndex
            let pageSize = pages[idx].pageSizePoints
            let margin = pages[idx].marginPt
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
                    item.normalizedFrame = Self.fittedNormalizedFrame(
                        imageAspect: item.effectiveAspectRatio,
                        pageSize: pageSize,
                        marginPt: margin
                    )
                } else {
                    // 多图插入时以适中比例错开居中放置，方便自由拖拽排布
                    var rect = Self.fittedNormalizedFrame(
                        imageAspect: item.effectiveAspectRatio,
                        pageSize: pageSize,
                        marginPt: margin,
                        maxCoverage: 0.56
                    )
                    let shift = CGFloat((existingCount + offsetIdx) % 5) * 0.03
                    rect.origin.x = min(1.0 - rect.width - 0.02, max(0.02, rect.origin.x + shift - 0.03))
                    rect.origin.y = min(1.0 - rect.height - 0.02, max(0.02, rect.origin.y + shift - 0.03))
                    item.normalizedFrame = rect
                }
                pages[idx].items.append(item)
                lastID = item.id
            }
            selectedImageID = lastID
            showToast("已插入 \(loaded.count) 张图片到当前页")
        }
    }

    // MARK: - 选中图片移动、缩放、对齐、层级与删除

    func updateImageFrame(itemID: UUID, newFrame: CGRect, recordUndo: Bool) {
        guard pages.indices.contains(selectedPageIndex) else { return }
        guard let itemIdx = pages[selectedPageIndex].items.firstIndex(where: { $0.id == itemID }) else { return }
        if recordUndo { recordUndoPoint() }
        let clampedW = max(0.04, min(1.5, newFrame.width))
        let clampedH = max(0.04, min(1.5, newFrame.height))
        let clampedX = max(-clampedW + 0.05, min(0.95, newFrame.origin.x))
        let clampedY = max(-clampedH + 0.05, min(0.95, newFrame.origin.y))
        pages[selectedPageIndex].items[itemIdx].normalizedFrame = CGRect(
            x: clampedX, y: clampedY, width: clampedW, height: clampedH
        )
    }

    func scaleSelectedImageWidth(to widthFraction: CGFloat, recordUndo: Bool) {
        guard pages.indices.contains(selectedPageIndex),
              let itemIdx = selectedImageIndex else { return }
        if recordUndo { recordUndoPoint() }
        let page = pages[selectedPageIndex]
        let item = page.items[itemIdx]
        let pageAspect = page.pageAspectRatio
        let imgAspect = item.effectiveAspectRatio
        let newW = max(0.08, min(1.0, widthFraction))
        let newH = newW * (pageAspect / max(0.05, imgAspect))
        let cx = item.normalizedFrame.midX
        let cy = item.normalizedFrame.midY
        let newRect = CGRect(
            x: max(0, min(1 - newW, cx - newW * 0.5)),
            y: max(0, min(1 - newH, cy - newH * 0.5)),
            width: newW,
            height: newH
        )
        pages[selectedPageIndex].items[itemIdx].normalizedFrame = newRect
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
    }

    func sendSelectedImageBackward() {
        guard pages.indices.contains(selectedPageIndex),
              let itemIdx = selectedImageIndex,
              itemIdx > 0 else { return }
        recordUndoPoint()
        pages[selectedPageIndex].items.swapAt(itemIdx, itemIdx - 1)
    }

    func duplicateSelectedImage() {
        guard pages.indices.contains(selectedPageIndex),
              let itemIdx = selectedImageIndex else { return }
        recordUndoPoint()
        let src = pages[selectedPageIndex].items[itemIdx]
        var shiftedFrame = src.normalizedFrame
        shiftedFrame.origin.x = min(0.92 - shiftedFrame.width, shiftedFrame.origin.x + 0.04)
        shiftedFrame.origin.y = min(0.92 - shiftedFrame.height, shiftedFrame.origin.y + 0.04)
        let copy = PDFPlacedImageItem(
            id: UUID(),
            title: src.title,
            sourceURL: src.sourceURL,
            originalCGImage: src.originalCGImage,
            editState: src.editState,
            normalizedFrame: shiftedFrame
        )
        pages[selectedPageIndex].items.append(copy)
        selectedImageID = copy.id
        showToast("已复制选中图片")
    }

    func deleteSelectedImage() {
        guard pages.indices.contains(selectedPageIndex),
              let itemIdx = selectedImageIndex else { return }
        recordUndoPoint()
        pages[selectedPageIndex].items.remove(at: itemIdx)
        selectedImageID = pages[selectedPageIndex].items.last?.id
        showToast("已移除图片")
    }

    // MARK: - 内部渲染与辅助资源更新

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
            // 保持近似视觉面积，根据新长宽比自动更新页面上的外框比例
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
        guard let rendered = selectedImage?.renderedCGImage else { return }
        Task.detached(priority: .utility) { [weak self] in
            let hist = ImagePipelineRenderer.shared.computeHistogram(from: CIImage(cgImage: rendered))
            await MainActor.run {
                self?.histogramData = hist
            }
        }
    }

    // MARK: - 导出 PDF 与系统原生打印

    func exportPDFWithSavePanel() {
        PDFStudioExporter.exportWithSavePanel(
            pages: pages,
            suggestedName: suggestedDocumentName
        ) { [weak self] result in
            switch result {
            case .success(let url):
                self?.showToast("已导出 PDF「\(url.lastPathComponent)」")
            case .failure(let err):
                self?.showToast("导出失败：\(err.localizedDescription)")
            case .none:
                break
            }
        }
    }

    func printCurrentPDFDocument() {
        let ok = PDFStudioExporter.printPages(pages, jobTitle: suggestedDocumentName)
        if !ok {
            showToast("无法启动打印任务")
        }
    }

    // MARK: - 几何与加载工具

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

    static func loadCGImage(from url: URL) -> CGImage? {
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

// MARK: - 原生 CoreGraphics PDF 渲染与 PDFKit 打印导出器

enum PDFStudioExporter {
    static func renderPDFData(pages: [PDFStudioPage]) -> Data? {
        guard !pages.isEmpty else { return nil }
        let mutableData = NSMutableData()
        guard let consumer = CGDataConsumer(data: mutableData as CFMutableData) else {
            return nil
        }

        var initialBox = CGRect(origin: .zero, size: pages[0].pageSizePoints)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &initialBox, nil) else {
            return nil
        }

        for page in pages {
            var pageBox = CGRect(origin: .zero, size: page.pageSizePoints)
            let boxData = NSData(bytes: &pageBox, length: MemoryLayout<CGRect>.size)
            let pageInfo: [CFString: Any] = [
                kCGPDFContextMediaBox: boxData
            ]
            ctx.beginPDFPage(pageInfo as CFDictionary)

            // 白色纸张底色
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(pageBox)

            // 按图层顺序绘制全部放置图片（左上角归一化坐标 -> PDF 左下角坐标系）
            ctx.interpolationQuality = .high
            for item in page.items {
                let norm = item.normalizedFrame
                let drawW = norm.width * pageBox.width
                let drawH = norm.height * pageBox.height
                let drawX = norm.minX * pageBox.width
                let drawY = pageBox.height - (norm.minY * pageBox.height) - drawH
                let drawRect = CGRect(x: drawX, y: drawY, width: drawW, height: drawH)
                ctx.draw(item.renderedCGImage, in: drawRect)
            }

            ctx.endPDFPage()
        }

        ctx.closePDF()
        return mutableData as Data
    }

    static func writeSinglePagePDF(
        cgImage: CGImage,
        preset: PDFPageSizePreset,
        orientation: PDFPageOrientation,
        marginPt: CGFloat,
        to url: URL
    ) throws {
        var page = PDFStudioPage(sizePreset: preset, orientation: orientation, marginPt: marginPt, items: [])
        var item = PDFPlacedImageItem(title: url.lastPathComponent, originalCGImage: cgImage)
        item.normalizedFrame = PDFStudioState.fittedNormalizedFrame(
            imageAspect: item.effectiveAspectRatio,
            pageSize: page.pageSizePoints,
            marginPt: preset == .fitImage ? 0 : marginPt
        )
        page.items = [item]
        guard let data = renderPDFData(pages: [page]) else {
            throw NSError(domain: "Plane.PDFExport", code: -1, userInfo: [NSLocalizedDescriptionKey: "生成 PDF 数据失败"])
        }
        try data.write(to: url, options: .atomic)
    }

    @MainActor
    static func exportWithSavePanel(
        pages: [PDFStudioPage],
        suggestedName: String,
        completion: @escaping (Result<URL, Error>?) -> Void
    ) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(suggestedName).pdf"
        panel.prompt = "导出 PDF"

        let handle: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else {
                completion(nil)
                return
            }
            guard let data = renderPDFData(pages: pages) else {
                completion(.failure(NSError(domain: "Plane.PDFExport", code: -2, userInfo: [NSLocalizedDescriptionKey: "生成 PDF 失败"])))
                return
            }
            do {
                try data.write(to: url, options: .atomic)
                completion(.success(url))
            } catch {
                completion(.failure(error))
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
    static func printPages(_ pages: [PDFStudioPage], jobTitle: String) -> Bool {
        guard let data = renderPDFData(pages: pages),
              let pdfDoc = PDFDocument(data: data) else {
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
}
