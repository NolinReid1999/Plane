import AppKit
import PhotosUI
import SwiftUI

// MARK: - 1. 窗口整体背景材质视图（严格遵循 Apple HIG 规范：窗口背景始终为系统纯色，按钮与浮窗施加液态玻璃）

struct WindowBackdropView: View {
    var style: WindowBackgroundStyle = .liquidGlass

    var body: some View {
        Color(nsColor: .windowBackgroundColor)
            .ignoresSafeArea()
    }
}

private struct FrostedVisualEffectRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .underWindowBackground
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}

private struct SystemClearGlassRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> NSGlassEffectView {
        let glassView = NSGlassEffectView()
        glassView.style = .clear
        glassView.cornerRadius = 14
        return glassView
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        nsView.style = .clear
    }
}

// MARK: - 2. 主界面

struct MainView: View {
    @ObservedObject var vm: AppViewModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var topGlassNamespace
    @Namespace private var bottomGlassNamespace

    @State private var isHoveringTop: Bool = false
    @State private var isHoveringBottom: Bool = false
    @State private var isHoveringVideoHUDZone: Bool = false
    @State private var isHoveringBottomBar: Bool = false
    @State private var isHoveringPinButton: Bool = false
    @State private var isHoveringTitleCard: Bool = false
    @State private var viewSize: CGSize = CGSize(width: 1120, height: 740)
    @State private var imageDisplayRectInView: CGRect = .zero
    @State private var isEditingTitle: Bool = false
    @State private var draftTitleText: String = ""
    @State private var isLivePhotoClickLocked: Bool = false

    /// 顶栏边距加一倍：12pt；底栏保持 10pt
    private let topEdgeMargin: CGFloat = 12
    private let bottomEdgeMargin: CGFloat = 10
    private let sidebarWidth: CGFloat = 228

    /// 名称栏与展开详情卡的固定宽度（始终相对于右侧图片区域居中）
    private let centerInfoWidth: CGFloat = 264

    /// 标注与高级编辑模式下顶部固定工具栏底缘位置（topEdgeMargin 12pt + toolbar 38pt = 50pt），使图片到顶部调整栏与到窗口下边缘间距严格对称；以及右侧功能区预留宽度
    private var annotationHeaderHeight: CGFloat { topEdgeMargin + 38 }
    private let annotationTrailingInset: CGFloat = 60
    private let advancedEditTrailingInset: CGFloat = 318

    private var shouldShowContentTopBar: Bool {
        if vm.isVideoEditorStageExpanded { return false }
        return isHoveringTop || vm.isTopBarPinned || vm.isInfoExpanded || isEditingTitle || vm.isSidebarVisible || vm.isGridMode || vm.isAnnotationMode || vm.isAdvancedEditMode || vm.isVideoEditMode || vm.isPDFStudioMode || vm.isUserDraggingZoomSlider
    }

    private var shouldShowTrafficLights: Bool {
        if vm.isPDFStudioMode { return true }
        if vm.isVideoEditorStageExpanded {
            return isHoveringTop
        }
        return shouldShowContentTopBar
    }

    private var contentAreaWidth: CGFloat {
        max(520, viewSize.width - (vm.isSidebarVisible ? sidebarWidth : 0))
    }

    private var bottomBarWidth: CGFloat {
        if vm.isSidebarVisible {
            return max(320, min(contentAreaWidth - 150, 620))
        } else {
            return max(440, min(contentAreaWidth - 150, 860))
        }
    }

    private var bottomBarHeight: CGFloat {
        vm.filmstripStyle == .applePhotos ? 68 : 76
    }

    private var shouldShowBottomBar: Bool {
        isHoveringBottom || isHoveringBottomBar || isHoveringPinButton || vm.isBottomBarPinned
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // 1. 窗口背景层
                WindowBackdropView(style: vm.windowBackgroundStyle)

                // 2. 主体双栏容器：左侧原生灰色边栏（从左向右展开/从右向左收起） + 右侧图片/文件夹独立居中的内容区
                HStack(spacing: 0) {
                    // 左侧边栏：平滑宽度 + 位移裁剪，实现从左向右展开、从右向左关闭
                    let effectiveSidebarVisible = vm.isSidebarVisible && !vm.isVideoEditorStageExpanded && !vm.isPDFStudioMode
                    AppSidebarView(vm: vm, topEdgeMargin: topEdgeMargin)
                        .frame(width: sidebarWidth)
                        .blocksWindowDrag()
                        .offset(x: effectiveSidebarVisible ? 0 : -sidebarWidth)
                        .frame(width: effectiveSidebarVisible ? sidebarWidth : 0, alignment: .leading)
                        .clipped()
                        .zIndex(2)
                        .allowsHitTesting(effectiveSidebarVisible)

                    // 右侧图片/文件夹内容区（内部所有元素自动跟随本区域居中排列，严格裁剪不越界）
                    contentAreaView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .zIndex(1)
                }
                .ignoresSafeArea(.container, edges: .top)

                // 3. 窗口左上角红绿灯按钮（固定于 18pt / topEdgeMargin，绝不随系统标题栏重排跳动）
                TrafficLightsView(vm: vm)
                    .frame(height: 38)
                    .blocksWindowDrag()
                    .padding(.leading, 18)
                    .padding(.top, topEdgeMargin)
                    .opacity(shouldShowTrafficLights ? 1.0 : 0.0)
                    .allowsHitTesting(shouldShowTrafficLights)
                    .ignoresSafeArea(.container, edges: .top)
            }
            .onAppear {
                viewSize = geo.size
            }
            .onChange(of: geo.size) { _, newSize in
                viewSize = newSize
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    let topZoneHeight: CGFloat = vm.isInfoExpanded ? 320 : 86
                    let isVideoViewing = !vm.isGridMode && vm.isCurrentVideo && !vm.isVideoEditMode
                    let bottomZoneHeight: CGFloat = isVideoViewing ? (bottomBarHeight + 16) : 115
                    let videoSafeInset: CGFloat = (!vm.isGridMode && vm.entries.count > 1) ? bottomBarHeight : 0
                    let videoHUDZoneHeight: CGFloat = videoSafeInset + 108
                    let inTop = location.y <= topZoneHeight
                    let inBottom = location.y >= (viewSize.height - bottomZoneHeight)
                    let inVideoHUD = isVideoViewing && location.y >= (viewSize.height - videoHUDZoneHeight)

                    if inTop != isHoveringTop || inBottom != isHoveringBottom || inVideoHUD != isHoveringVideoHUDZone {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                            isHoveringTop = inTop
                            isHoveringBottom = inBottom
                            isHoveringVideoHUDZone = inVideoHUD
                        }
                    }
                case .ended:
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        isHoveringTop = false
                        isHoveringBottom = false
                        isHoveringVideoHUDZone = false
                        isHoveringPinButton = false
                    }
                }
            }
        }
        .frame(minWidth: 1020, minHeight: 620)
        .animation(.easeInOut(duration: 0.2), value: vm.statusToast)
        .sheet(item: $vm.activeInAppImagePickerMode) { mode in
            InAppFolderImagePickerSheet(
                context: vm.makeInAppImagePickerContext(),
                showsPageInsertModeToggle: false,
                onImport: { urls, _ in
                    switch mode {
                    case .collageAddImages:
                        vm.addImagesToCollage(urls: urls)
                    case .annotationInsertImage:
                        vm.insertImageOverlays(from: urls)
                    }
                }
            )
        }
        .onAppear {
            CaptureWorkflowCoordinator.shared.onOpenCaptureSettings = {
                SettingsWindowConfigurator.prepareForOpen(tab: .capture)
                openSettings()
            }
        }
        .onDisappear {
            isHoveringTop = false
            isHoveringBottom = false
            isHoveringVideoHUDZone = false
            isHoveringBottomBar = false
            isHoveringPinButton = false
            isHoveringTitleCard = false
            isEditingTitle = false
            isLivePhotoClickLocked = false
            vm.isComparingOriginal = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if vm.isComparingOriginal {
                vm.isComparingOriginal = false
            }
            if let vs = vm.videoEditorState, vs.isComparingOriginal {
                vs.isComparingOriginal = false
            }
            if vm.isPlayingLivePhoto || isLivePhotoClickLocked {
                isLivePhotoClickLocked = false
                vm.isPlayingLivePhoto = false
            }
        }
        .onChange(of: vm.isGridMode) { _, grid in
            isLivePhotoClickLocked = false
            vm.isPlayingLivePhoto = false
            if grid {
                isEditingTitle = false
                vm.isInfoExpanded = false
                isHoveringVideoHUDZone = false
                isHoveringBottomBar = false
                isHoveringPinButton = false
            } else {
                vm.isCollageSelectionMode = false
                vm.isPDFSelectionMode = false
            }
        }
        .onChange(of: vm.isAnnotationMode) { _, active in
            isLivePhotoClickLocked = false
            vm.isPlayingLivePhoto = false
            if active {
                isEditingTitle = false
                vm.isInfoExpanded = false
                isHoveringVideoHUDZone = false
                isHoveringBottomBar = false
                isHoveringPinButton = false
            }
        }
        .onChange(of: vm.isAdvancedEditMode) { _, active in
            isLivePhotoClickLocked = false
            vm.isPlayingLivePhoto = false
            if active {
                isEditingTitle = false
                vm.isInfoExpanded = false
                isHoveringVideoHUDZone = false
                isHoveringBottomBar = false
                isHoveringPinButton = false
            }
        }
        .onChange(of: vm.isVideoEditMode) { _, active in
            isLivePhotoClickLocked = false
            vm.isPlayingLivePhoto = false
            if active {
                isEditingTitle = false
                vm.isInfoExpanded = false
                isHoveringVideoHUDZone = false
                isHoveringBottomBar = false
                isHoveringPinButton = false
            }
        }
        .onChange(of: vm.isPDFStudioMode) { _, _ in
            isLivePhotoClickLocked = false
            vm.isPlayingLivePhoto = false
        }
        .onChange(of: vm.currentEntry?.id) { _, _ in
            isLivePhotoClickLocked = false
            vm.isPlayingLivePhoto = false
        }
        .onChange(of: vm.zoomScale) { _, _ in
            if vm.isPlayingLivePhoto || isLivePhotoClickLocked {
                isLivePhotoClickLocked = false
                vm.isPlayingLivePhoto = false
            }
        }
        .onChange(of: vm.isUserDraggingZoomSlider) { _, dragging in
            if dragging && (vm.isPlayingLivePhoto || isLivePhotoClickLocked) {
                isLivePhotoClickLocked = false
                vm.isPlayingLivePhoto = false
            }
        }
        .onChange(of: vm.entries.count) { _, count in
            if count <= 1 {
                isHoveringBottomBar = false
            }
        }
        .onChange(of: vm.sidebarSelection) { _, _ in
            isEditingTitle = false
        }
        .onChange(of: vm.currentFolderURL) { _, _ in
            isEditingTitle = false
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("LiteViewCancelTitleEdit"))) { _ in
            isEditingTitle = false
        }
        .onChange(of: isEditingTitle) { oldVal, newVal in
            if oldVal && !newVal && !vm.isInfoExpanded {
                restorePrimaryCanvasOrPlayerResponder()
            }
        }
        .onChange(of: vm.isInfoExpanded) { oldVal, newVal in
            if oldVal && !newVal && !isEditingTitle {
                restorePrimaryCanvasOrPlayerResponder()
            }
        }
        .contextMenu {
            if !vm.isPDFStudioMode {
                Button("打开图片或文件夹... (⌘O)") {
                    vm.openPanel()
                }
                Button("加载内置演示相册") {
                    vm.loadDemoGallery()
                }
                if !vm.isGridMode && !vm.isCurrentVideo {
                    Divider()
                    Button("适应窗口大小") {
                        vm.fitRequestToken += 1
                    }
                    Button("实际像素大小 (1:1)") {
                        vm.actualSizeRequestToken += 1
                    }
                }
                Divider()
                Button(vm.isCurrentVideo ? "视频设置..." : "图片设置...") {
                    SettingsWindowConfigurator.prepareForOpen(tab: .media, mediaPane: vm.isCurrentVideo ? .video : .image)
                    openSettings()
                }
            }
        }
    }

    // MARK: - 3. 右侧图片 / 文件夹内容区域（所有元素自动跟随本区域居中）

    @ViewBuilder
    private var contentAreaView: some View {
        if vm.isPDFStudioMode, let pdfState = vm.pdfStudioState {
            PDFStudioView(
                state: pdfState,
                topEdgeMargin: topEdgeMargin,
                bottomEdgeMargin: bottomEdgeMargin,
                onClose: { vm.exitPDFStudioMode() }
            )
            .transition(.opacity)
        } else {
            normalContentAreaView
        }
    }

    private var normalContentAreaView: some View {
        ZStack {
            // A. 主体内容：瀑布流网格视图 OR 视频播放器 OR 单图画布
            if vm.isGridMode {
                PhotoGridView(vm: vm, topEdgeMargin: topEdgeMargin)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
            } else if vm.isCurrentVideo {
                if vm.isVideoEditMode, let editorState = vm.videoEditorState {
                    LiteVideoEditorView(state: editorState, isStageExpanded: $vm.isVideoEditorStageExpanded)
                        .id(ObjectIdentifier(editorState))
                        .blocksWindowDrag(respectTopTitlebar: true)
                        .padding(.top, vm.isVideoEditorStageExpanded ? 0 : annotationHeaderHeight)
                        .padding(.trailing, vm.isVideoEditorStageExpanded ? 0 : advancedEditTrailingInset)
                        .padding(.bottom, vm.isVideoEditorStageExpanded ? 0 : bottomEdgeMargin)
                        .transaction { $0.animation = nil }
                        .clipped()
                } else {
                    VideoCanvasView(
                        playerModel: vm.videoPlayer,
                        bottomSafeInset: (!vm.isGridMode && vm.entries.count > 1) ? bottomBarHeight : 0,
                        isHoveringHUDZone: isHoveringVideoHUDZone,
                        isBottomBarVisible: shouldShowBottomBar,
                        isBottomBarPinned: vm.isBottomBarPinned,
                        seekStepSeconds: vm.videoSeekStepSeconds,
                        controlsHideDelay: vm.videoControlsHideDelay,
                        onPreviousMedia: { vm.previousImage() },
                        onNextMedia: { vm.nextImage() },
                        onCaptureFrame: { cg in
                            vm.handleCapturedVideoFrame(cg)
                        },
                        onCaptureFrameFailed: {
                            vm.showToast("无法截取当前视频画面")
                        },
                        onEnterVideoEdit: {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                vm.enterVideoEditMode()
                            }
                        },
                        onDropURLs: { urls in
                            vm.open(urls: urls)
                        }
                    )
                    .padding(.top, 0)
                    .clipped()
                }
            } else {
                ZStack {
                    InteractiveCanvasView(
                        entryID: vm.renderedEntryID,
                        currentEntry: vm.currentEntry,
                        baseCGImage: vm.displayedCanvasCGImage,
                        scrollBehavior: vm.canvasScrollBehavior,
                        defaultOpenZoomMode: vm.imageOpenZoomMode,
                        actualSizeBasis: vm.actualSizeScaleBasis,
                        isEditingSession: vm.isAnnotationMode || vm.isAdvancedEditMode,
                        isLiveTextOCREnabled: vm.isLiveTextOCREnabled,
                        liveTextAnalysis: vm.liveTextAnalysis,
                        ocrExtractedText: vm.ocrExtractedText,
                        ocrTextBoxes: vm.ocrNormalizedTextBoxes,
                        isCurrentFavorite: vm.isCurrentFavorite,
                        hasFileURL: vm.currentEntry?.url != nil,
                        isAutoEnhanced: vm.editState.adjustments.isAutoEnhanced,
                        annotations: vm.isComparingOriginal ? [] : vm.editState.annotations,
                        isAnnotationMode: vm.isCanvasAnnotationInteractive,
                        isAdvancedEditMode: vm.isAdvancedEditMode,
                        isCollageMode: vm.isCollageMode,
                        collageItems: vm.collageItems,
                        collageCanvasSize: vm.collageCanvasSize,
                        isCollageSnapEnabled: vm.isCollageSnapEnabled,
                        isEditingInlineText: vm.editingTextNormalizedOrigin != nil,
                        editingTextExistingID: vm.editingTextExistingID,
                        activeTool: vm.effectiveCanvasTool,
                        annotationColor: vm.annotationColor,
                        annotationLineWidthRatio: vm.annotationLineWidthRatio,
                        annotationLineStyle: vm.annotationLineStyle,
                        annotationFillShape: vm.annotationFillShape,
                        annotationOpacity: vm.annotationOpacity,
                        rectangleCornerRadiusRatio: vm.rectangleCornerRadiusRatio,
                        watermarkText: vm.watermarkText,
                        watermarkStyle: vm.watermarkStyle,
                        watermarkFontName: vm.watermarkFontName,
                        watermarkSizeRatio: vm.watermarkSizeRatio,
                        watermarkRotationDegrees: vm.watermarkRotationDegrees,
                        watermarkOpacity: vm.watermarkOpacity,
                        watermarkDensity: vm.watermarkDensity,
                        spotlightDarkness: vm.spotlightDarkness,
                        spotlightCornerRadiusRatio: vm.spotlightCornerRadiusRatio,
                        mosaicStyle: vm.mosaicStyle,
                        mosaicPixelScaleRatio: vm.mosaicPixelScaleRatio,
                        isPenEraserActive: vm.isPenEraserActive,
                        eraserMode: vm.eraserMode,
                        eraserWidthRatio: vm.eraserWidthRatio,
                        freeRotationDegrees: vm.editState.freeRotationDegrees,
                        cropAspectPreset: vm.cropAspectPreset,
                        isCropAspectPortrait: vm.isCropAspectPortrait,
                        activeSamplerMode: vm.activeSamplerMode,
                        zoomExplicitRequestToken: vm.zoomExplicitRequestToken,
                        isUserDraggingZoomSlider: vm.isUserDraggingZoomSlider,
                        zoomScale: $vm.zoomScale,
                        fitRequestScale: $vm.fitRequestScale,
                        fitRequestToken: $vm.fitRequestToken,
                        actualSizeRequestToken: $vm.actualSizeRequestToken,
                        selectedAnnotationID: $vm.selectedAnnotationID,
                        selectedCollageImageID: $vm.selectedCollageImageID,
                        draftCropRect: $vm.draftCropRect,
                        imageDisplayRectInView: $imageDisplayRectInView,
                        onPreviousImage: { vm.previousImage() },
                        onNextImage: { vm.nextImage() },
                        onDropURLs: { urls in vm.open(urls: urls) },
                        onUpdateCollageItemFrame: { id, frame, recordUndo in
                            vm.updateCollageItemFrame(id: id, newFrame: frame, recordUndo: recordUndo)
                        },
                        onCommitCollageLayout: { vm.commitCollageLayoutNormalization() },
                        onDropCollageURLs: { urls in vm.addImagesToCollage(urls: urls) },
                        onCommitNewAnnotation: { item in vm.addAnnotation(item) },
                        onUpdateAnnotation: { item, recordUndo in vm.updateAnnotation(item, recordUndo: recordUndo) },
                        onDeleteAnnotationByID: { id in vm.deleteAnnotation(id: id) },
                        onDeleteSelectedAnnotation: { vm.deleteSelectedAnnotation() },
                        onBeginTextEdit: { normPoint, existing in vm.beginInlineTextEditing(at: normPoint, existingItem: existing) },
                        onPlaceStepNumber: { normPoint in vm.placeStepNumberAnnotation(at: normPoint) },
                        onCommitInlineText: { vm.commitInlineTextIfNeeded() },
                        onUpdateFreeRotation: { deg, recordUndo in vm.setFreeRotationDegrees(deg, recordUndo: recordUndo) },
                        onUndo: { vm.undoAnnotation() },
                        onRedo: { vm.redoAnnotation() },
                        onCopyImage: { vm.copyCurrentImageToPasteboard() },
                        onSampleCanvasPixel: { norm, color in vm.handleCanvasSampledPixel(normPoint: norm, pixelColor: color) },
                        onContextAction: { action in handleImageContextAction(action) }
                    )
                    .ignoresSafeArea()

                    if vm.currentEntry != nil && !vm.isCurrentVideo && !vm.isCollageMode && vm.renderedBaseCGImage == nil && vm.loadingEntryID == nil {
                        VStack(spacing: 10) {
                            Image(systemName: "photo.badge.exclamationmark")
                                .font(.system(size: 38, weight: .light))
                                .foregroundStyle(.secondary)
                            Text("无法解码该图片（文件可能已损坏或为空）")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 18)
                        .glassEffect(.regular, in: .rect(cornerRadius: 16))
                        .allowsHitTesting(false)
                    }

                    if vm.isCanvasAnnotationInteractive {
                        InlineAnnotationTextEditor(vm: vm, imageDisplayRect: imageDisplayRectInView)
                    }

                    // 系统「照片」图库实况照片原生播放与 Apple Photos 风格「实况」徽标（悬停预览、点击锁定播放）
                    if !vm.isGridMode,
                       !vm.isAnnotationMode,
                       !vm.isAdvancedEditMode,
                       !vm.isVideoEditMode,
                       !vm.isLiveTextOCREnabled,
                       vm.currentEntry?.isLivePhoto == true {
                        if let livePhoto = vm.currentLivePhoto,
                           vm.isPlayingLivePhoto,
                           !vm.isUserDraggingZoomSlider,
                           imageDisplayRectInView.width > 10,
                           imageDisplayRectInView.height > 10 {
                            NativeLivePhotoOverlayView(
                                livePhoto: livePhoto,
                                isPlaying: $vm.isPlayingLivePhoto,
                                isMuted: vm.videoDefaultMuted || vm.videoPlayer.isMuted,
                                onPlaybackFinished: { isLivePhotoClickLocked = false }
                            )
                            .frame(width: imageDisplayRectInView.width, height: imageDisplayRectInView.height)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .position(x: imageDisplayRectInView.midX, y: imageDisplayRectInView.midY)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                        }

                        if imageDisplayRectInView.width > 60, imageDisplayRectInView.height > 60 {
                            let clampedX = max(56, min(contentAreaWidth - 56, imageDisplayRectInView.minX + 46))
                            let clampedY = max(68, min(viewSize.height - 40, imageDisplayRectInView.minY + 24))
                            livePhotoBadgePill
                                .position(x: clampedX, y: clampedY)
                        }
                    }
                }
                .padding(.top, (vm.isAnnotationMode || vm.isAdvancedEditMode) ? annotationHeaderHeight : 0)
                .padding(.trailing, vm.isAdvancedEditMode ? advancedEditTrailingInset : (vm.isAnnotationMode ? annotationTrailingInset : 0))
                .transaction { $0.animation = nil }
                .clipped()
            }

            // B. 点击空白处自动收起展开的「图片详细信息」或退出名称编辑
            if !vm.isGridMode && !vm.isAnnotationMode && !vm.isAdvancedEditMode && !vm.isVideoEditMode && (vm.isInfoExpanded || isEditingTitle) {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture {
                        if isEditingTitle {
                            isEditingTitle = false
                        }
                        if vm.isInfoExpanded {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                vm.isInfoExpanded = false
                            }
                        }
                    }
            }

            // C. 内容区顶栏（标注/高级编辑模式固定顶栏 + 右侧工具区）& 底栏悬浮层
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    VStack(alignment: .trailing, spacing: 8) {
                        contentTopToolbar
                            .padding(.horizontal, 14)

                        if vm.isAnnotationMode && !vm.isGridMode {
                            AnnotationVerticalToolbarPill(vm: vm)
                                .padding(.trailing, 14)
                                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                        } else if vm.isAdvancedEditMode && !vm.isGridMode {
                            // 位于高级编辑按钮下一行：显示 4 个主功能标签（标注/调整/滤镜/裁剪）及完整编辑区
                            AdvancedEditPanelView(vm: vm)
                                .blocksWindowDrag()
                                .padding(.trailing, 14)
                                .padding(.bottom, bottomEdgeMargin)
                                .transition(.opacity.combined(with: .move(edge: .trailing)))
                        } else if vm.isVideoEditMode && !vm.isGridMode && !vm.isVideoEditorStageExpanded, let editorState = vm.videoEditorState {
                            // 视频编辑右侧功能区：与高级编辑面板同宽对称（剪辑 / 运镜 / 音频 / 画布 / 导出）
                            LiteVideoEditorSidebarPanel(
                                state: editorState,
                                onExportAs: { vm.exportVideoAsDialog() },
                                onSaveCopy: { vm.saveVideoCopyToFolder() }
                            )
                            .blocksWindowDrag()
                            .padding(.trailing, 14)
                            .padding(.bottom, bottomEdgeMargin)
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                        }
                    }
                    .padding(.top, topEdgeMargin)
                    .opacity(shouldShowContentTopBar ? 1.0 : 0.0)
                    .offset(y: shouldShowContentTopBar ? 0 : -8)
                    .allowsHitTesting(shouldShowContentTopBar)

                    if !((vm.isAdvancedEditMode || vm.isVideoEditMode) && !vm.isGridMode) {
                        Spacer(minLength: 0)
                    }

                    if !vm.isGridMode && !vm.isAnnotationMode && !vm.isAdvancedEditMode && !vm.isVideoEditMode && (vm.hasMedia || vm.sidebarSelection == .captureHistory) {
                        VStack(spacing: 8) {
                            if vm.hasMedia && vm.entries.count > 1 {
                                ZStack {
                                    bottomPreviewBar
                                        .environment(\.isBottomBarInteractive, shouldShowBottomBar)
                                        .opacity(shouldShowBottomBar ? 1.0 : 0.0)
                                        .offset(y: shouldShowBottomBar ? 0 : 12)
                                        .allowsHitTesting(shouldShowBottomBar)

                                    // 最左边固定按钮（不在预览框内，仅在鼠标直接放到该按钮区域时显示；无论是否固定均如此）
                                    HStack {
                                        ZStack {
                                            Color.clear
                                                .frame(width: 44, height: 44)
                                                .contentShape(Rectangle())

                                            HStack(spacing: 0) {
                                                Button {
                                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.84)) {
                                                        vm.isBottomBarPinned.toggle()
                                                    }
                                                } label: {
                                                    Image(systemName: vm.isBottomBarPinned ? "pin.fill" : "pin")
                                                        .font(.system(size: 14, weight: .medium))
                                                        .foregroundStyle(Color.primary)
                                                        .frame(width: 34, height: 34)
                                                        .contentShape(Circle())
                                                }
                                                .buttonStyle(.plain)
                                            }
                                            .frame(width: 34, height: 34)
                                            .blocksWindowDrag()
                                            .glassEffect(.regular.interactive(), in: .circle)
                                            .help(vm.isBottomBarPinned ? "取消固定底部预览栏" : "固定底部预览栏")
                                            .opacity(isHoveringPinButton ? 1.0 : 0.0)
                                            .scaleEffect(isHoveringPinButton ? 1.0 : 0.86)
                                            .allowsHitTesting(isHoveringPinButton)
                                        }
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                        .onHover { hovering in
                                            withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) {
                                                isHoveringPinButton = hovering
                                            }
                                        }
                                        Spacer()
                                    }
                                    .padding(.leading, 14)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, bottomEdgeMargin)
                    }
                }

                // 右下角恢复按钮（纯图标、与底部左侧固定按钮完全对称同款：34×34 液态玻璃圆钮、44pt 居中槽位、与底栏同高居中对齐，仅图标线条使用绿色）
                if vm.showRestoreDeletedButton && !vm.isAnnotationMode && !vm.isAdvancedEditMode && !vm.isVideoEditMode {
                    HStack {
                        Spacer()
                        ZStack {
                            HStack(spacing: 0) {
                                Button {
                                    withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                                        vm.restoreRecentlyDeletedImages()
                                    }
                                } label: {
                                    Image(systemName: "arrow.uturn.backward")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(Color(nsColor: .systemGreen))
                                        .frame(width: 34, height: 34)
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                            }
                            .frame(width: 34, height: 34)
                            .blocksWindowDrag()
                            .glassEffect(.regular.interactive(), in: .circle)
                            .help(vm.recentlyDeletedItems.count > 1 ? "恢复刚刚删除的 \(vm.recentlyDeletedItems.count) 张图片" : "恢复刚刚删除的图片")
                        }
                        .frame(width: 44, height: bottomBarHeight)
                    }
                    .padding(.trailing, 14)
                    .padding(.bottom, bottomEdgeMargin)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing)))
                    .zIndex(25)
                }

                if let toast = vm.statusToast {
                    Text(toast)
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.trailing, ((vm.isAdvancedEditMode || (vm.isVideoEditMode && !vm.isVideoEditorStageExpanded)) && !vm.isGridMode) ? advancedEditTrailingInset : 0)
                        .padding(.bottom, (!vm.isGridMode && !vm.isAnnotationMode && !vm.isAdvancedEditMode && !vm.isVideoEditMode && vm.hasMedia && vm.entries.count > 1 && shouldShowBottomBar) ? (bottomBarHeight + 20) : 20)
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        .allowsHitTesting(false)
                }
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: vm.isAnnotationMode)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: vm.isAdvancedEditMode)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: vm.isVideoEditMode)
        .animation(.spring(response: 0.26, dampingFraction: 0.84), value: vm.showRestoreDeletedButton)
    }

    // MARK: - 4. 内容区顶部栏

    private var contentTopToolbar: some View {
        ZStack(alignment: .top) {
            HStack(alignment: .top, spacing: 8) {
                if vm.isVideoEditMode && !vm.isGridMode, let editorState = vm.videoEditorState {
                    VideoEditorTopLeftToolbar(vm: vm, state: editorState)
                        .blocksWindowDrag()
                        .padding(.leading, vm.isSidebarVisible ? 0 : 70)
                        .zIndex(20)
                        .transition(.opacity)
                } else if (vm.isAnnotationMode || vm.isAdvancedEditMode) && !vm.isGridMode {
                    // 标注/高级编辑模式左侧：缩放（左）+ 撤销/前进（右），展开缩放时遮盖撤销/前进；向右依次为 [复制 | 另存 | 保存 | 完成] 四个图标按钮一组
                    HStack(spacing: 10) {
                        SwappedZoomAndUndoRedoCluster(vm: vm)

                        HStack(spacing: 2) {
                            Button {
                                vm.executeCopyEditedImage()
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 15.5, weight: .medium))
                                    .frame(width: 34, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("复制（复制当前图片与所有编辑并保持当前界面）")

                            Button {
                                vm.exportCurrentEditedImage()
                            } label: {
                                Image(systemName: "square.and.arrow.down.on.square")
                                    .font(.system(size: 15.5, weight: .medium))
                                    .frame(width: 34, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("另存为...（另存副本后退出编辑模式）")

                            Button {
                                vm.executeSaveButton()
                            } label: {
                                Image(systemName: "square.and.arrow.down")
                                    .font(.system(size: 15.5, weight: .medium))
                                    .frame(width: 34, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(vm.isCollageMode ? "保存拼图（在当前目录生成新拼图文件）" : (vm.swapSaveAndDoneBehavior ? "保存（直接覆盖本图并退出，不可撤销）" : "保存（原图与编辑副本同存当前目录并退出）"))

                            Button {
                                vm.executeDoneButton()
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15.5, weight: .bold))
                                    .foregroundStyle(Color(nsColor: .systemGreen))
                                    .frame(width: 34, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(vm.isCollageMode ? "完成（保存拼图并退出拼图模式）" : (vm.swapSaveAndDoneBehavior ? "完成（生成编辑副本并退出）" : "完成（覆盖保存至本图并退出，不可撤销）"))
                        }
                        .padding(.horizontal, 6)
                        .frame(height: 38)
                        .blocksWindowDrag()
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    .padding(.leading, vm.isSidebarVisible ? 0 : 70)
                    .zIndex(20)
                    .transition(.opacity)
                } else {
                    // 普通模式左侧：[边栏 | 预览]（一组，固定86pt）+ 独立缩放胶囊（一组）
                    HStack(spacing: 8) {
                        leftSidebarAndGridPill
                        if !vm.isGridMode && !vm.isCurrentVideo {
                            StandaloneZoomPill(vm: vm)
                        }
                    }
                    .padding(.leading, vm.isSidebarVisible ? 0 : 70)
                    .transition(.opacity)
                }

                // 中间弹性居中区域：仅存在中间卡片时使用双 Spacer，标注模式下只保留单个 Spacer 避免挤压右侧标注栏
                Spacer(minLength: 6)

                if !vm.isGridMode && !vm.isAnnotationMode && !vm.isAdvancedEditMode && !vm.isVideoEditMode {
                    expandableCenterTitleCard
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    Spacer(minLength: 8)
                } else if vm.isVideoEditMode && !vm.isGridMode, let editorState = vm.videoEditorState {
                    VideoEditorCenterStatusPill(state: editorState)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    Spacer(minLength: 8)
                } else if vm.isCollageMode && !vm.isGridMode {
                    // 拼图模式顶部居中工具胶囊：添加图片 | 删除图片 | 吸附 | 全部水平排列 | 全部竖直排列 | 自动排列
                    collageCenterTopToolbar
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    Spacer(minLength: 8)
                } else if vm.isAdvancedEditMode && !vm.isGridMode, let selected = vm.selectedAnnotation {
                    HStack(spacing: 0) {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.accentColor)
                            Text("已选中画布标注")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)

                        Divider()
                            .frame(height: 14)
                            .opacity(0.42)

                        Button {
                            vm.deleteAnnotation(id: selected.id)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "trash")
                                    .font(.system(size: 11.5, weight: .medium))
                                Text("删除")
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(Color.red)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("删除选中标注 (⌫)")
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 38)
                    .blocksWindowDrag()
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .fixedSize(horizontal: true, vertical: false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    Spacer(minLength: 8)
                }

                // 文件夹页面彻底去掉顶部编辑栏
                if !vm.isGridMode {
                    rightTopControls
                        .blocksWindowDrag()
                }
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: vm.isAnnotationMode)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: vm.isAdvancedEditMode)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: vm.isVideoEditMode)
    }

    /// 拼图模式顶部居中工具栏：添加图片、删除图片、吸附、三个预设拼图模板（全部水平 / 全部竖直 / 自动最小长宽排列）
    private var collageCenterTopToolbar: some View {
        let canDeleteCollageItem = vm.selectedCollageImageID != nil && vm.collageItems.count > 1

        return HStack(spacing: 2) {
            Button {
                vm.promptAddImagesToCollage()
            } label: {
                Image(systemName: "photo.badge.plus")
                    .font(.system(size: 14.5, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .frame(width: 32, height: 30)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("添加图片到拼图")

            Button {
                vm.deleteSelectedCollageImage()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(canDeleteCollageItem ? Color.red : Color.secondary.opacity(0.45))
                    .frame(width: 32, height: 30)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canDeleteCollageItem)
            .help(canDeleteCollageItem ? "删除选中的拼图图片 (⌫)" : "先选中一张图片（至少保留 1 张）")

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    vm.isCollageSnapEnabled.toggle()
                }
            } label: {
                MagnetSnapIconView(isActive: vm.isCollageSnapEnabled)
                    .frame(width: 32, height: 30)
                    .background(
                        Circle()
                            .fill(vm.isCollageSnapEnabled ? Color.accentColor.opacity(0.16) : Color.clear)
                            .frame(width: 30, height: 30)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(vm.isCollageSnapEnabled ? "边缘吸附：已开启（拖拽时按住 ⌘ 可临时关闭）" : "边缘吸附：已关闭")

            Divider()
                .frame(height: 16)
                .opacity(0.38)
                .padding(.horizontal, 3)

            ForEach(CollageLayoutTemplate.allCases) { template in
                let isActive = vm.activeCollageTemplate == template
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                        vm.applyCollageTemplate(template)
                    }
                } label: {
                    Image(systemName: template.iconName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                        .frame(width: 32, height: 30)
                        .background(
                            Circle()
                                .fill(isActive ? Color.accentColor.opacity(0.16) : Color.clear)
                                .frame(width: 30, height: 30)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(template.tooltip)
            }
        }
        .padding(.horizontal, 6)
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: 38)
        .blocksWindowDrag()
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    /// 左侧第一组胶囊：边栏按钮 + 文件夹网格预览按钮（闭合边栏时固定宽度 86pt，保证右侧缩放按钮与标注模式对齐）
    private var leftSidebarAndGridPill: some View {
        let isSingleButton = vm.isSidebarVisible

        return HStack(spacing: 2) {
            if !vm.isSidebarVisible {
                Button {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        vm.isSidebarVisible = true
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 16.5, weight: .medium))
                        .foregroundStyle(Color.primary)
                        .frame(width: 36, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("显示边栏")
            }

            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                    vm.isGridMode.toggle()
                    vm.isInfoExpanded = false
                    isEditingTitle = false
                }
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(vm.isGridMode ? Color.accentColor : Color.primary)
                    .frame(width: isSingleButton ? 38 : 36, height: isSingleButton ? 38 : 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(vm.isGridMode ? "返回单图查看" : "浏览当前文件夹所有图片")
        }
        .padding(.horizontal, isSingleButton ? 0 : 6)
        .frame(width: isSingleButton ? 38 : LiteViewLayout.leftGroupFixedWidth, height: 38)
        .blocksWindowDrag()
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func beginTitleEdit() {
        guard vm.currentEntry != nil else { return }
        draftTitleText = vm.currentTitle
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            isEditingTitle = true
        }
    }

    private func commitTitleEdit() {
        if vm.renameCurrentEntry(to: draftTitleText) {
            isEditingTitle = false
        }
    }

    private func restorePrimaryCanvasOrPlayerResponder() {
        DispatchQueue.main.async {
            guard let win = AppWindowRegistry.shared.window(for: vm) ?? NSApp.keyWindow, let root = win.contentView else { return }
            if let frView = win.firstResponder as? NSView,
               frView.window === win,
               (frView is NSTextView || frView is NSTextField) {
                return
            }
            func findResponder(in view: NSView) -> NSView? {
                if !view.isHiddenOrHasHiddenAncestor {
                    if view is CanvasNSView || view is PlayerSurfaceNSView {
                        return view
                    }
                }
                for sub in view.subviews {
                    if let found = findResponder(in: sub) {
                        return found
                    }
                }
                return nil
            }
            if let target = findResponder(in: root) {
                win.makeFirstResponder(target)
            }
        }
    }

    /// 居中名称栏：点击直接无闪烁编辑名称；悬停时右侧出现展开按钮，点击展开/收起详情信息栏
    private var expandableCenterTitleCard: some View {
        let cornerRadius: CGFloat = 20

        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .trailing) {
                if isEditingTitle {
                    HStack(spacing: 6) {
                        RenameTitleNSField(
                            text: $draftTitleText,
                            onCommit: { finalText in
                                draftTitleText = finalText
                                commitTitleEdit()
                            },
                            onCancel: {
                                isEditingTitle = false
                            }
                        )
                        .frame(height: 20)

                        Button {
                            commitTitleEdit()
                        } label: {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(Color.green)
                        }
                        .buttonStyle(.plain)
                        .help("确认重命名")

                        Button {
                            isEditingTitle = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("取消")
                    }
                    .padding(.horizontal, 14)
                    .frame(width: centerInfoWidth, height: 38)
                } else {
                    Button {
                        beginTitleEdit()
                    } label: {
                        VStack(spacing: 1) {
                            Text(vm.currentTitle)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)

                            if !vm.currentSubtitle.isEmpty {
                                Text(vm.currentSubtitle)
                                    .font(.system(size: 10.5, weight: .regular))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, (isHoveringTitleCard || vm.isInfoExpanded) ? 34 : 16)
                        .frame(width: centerInfoWidth, height: 38)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("点击直接修改名称；右侧按钮可展开详情")

                    if vm.currentEntry != nil {
                        Button {
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                                vm.isInfoExpanded.toggle()
                            }
                        } label: {
                            Image(systemName: vm.isInfoExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(Color.primary.opacity(0.08)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 8)
                        .opacity((isHoveringTitleCard || vm.isInfoExpanded) ? 1.0 : 0.0)
                        .allowsHitTesting(isHoveringTitleCard || vm.isInfoExpanded)
                        .help(vm.isInfoExpanded ? "收起详情信息" : "展开详情信息")
                    }
                }
            }
            .onChange(of: vm.currentEntry?.id) { _, _ in
                isEditingTitle = false
            }

            if vm.isInfoExpanded, let entry = vm.currentEntry {
                Divider()
                    .padding(.horizontal, 14)
                    .opacity(0.45)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text(entry.formatBadge)
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule()
                                    .fill(Color.primary.opacity(0.14))
                            )

                        Text(entry.dimensionsString)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 4)

                        Text(entry.fileSizeString)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }

                    Divider()
                        .opacity(0.3)

                    infoRow(icon: "calendar", label: "拍摄日期", value: entry.dateString)
                    if entry.mediaKind == .video {
                        infoRow(icon: "aspectratio", label: "分辨率", value: entry.dimensionsString)
                        infoRow(icon: "doc", label: "文件大小", value: entry.fileSizeString)
                        infoRow(icon: "clock", label: "时长", value: entry.durationString.isEmpty ? "—" : entry.durationString)
                    } else {
                        infoRow(icon: "camera", label: "设备型号", value: entry.cameraModelString)
                        infoRow(icon: "camera.aperture", label: "镜头参数", value: entry.lensAndExposureString)
                        infoRow(icon: "eyedropper.halffull", label: "色彩空间", value: entry.colorSpaceString)
                    }
                    infoRow(icon: "folder", label: "所在位置", value: entry.locationOrPathString)

                    if let fileURL = entry.url {
                        HStack {
                            Spacer()
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                            } label: {
                                Label("在访达中显示", systemImage: "arrow.up.forward.app")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(width: centerInfoWidth)
                .transition(.opacity)
            }
        }
        .frame(width: centerInfoWidth)
        .blocksWindowDrag()
        .glassEffect(isEditingTitle ? .regular : .regular.interactive(), in: .rect(cornerRadius: cornerRadius))
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHoveringTitleCard = hovering
            }
        }
    }

    private func infoRow(icon: String, label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .center)

            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)

            Text(value)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(2)
                .truncationMode(.middle)

            Spacer(minLength: 0)
        }
    }

    /// 顶部右侧：
    /// - 普通态：[收藏 | 删除] + [高级编辑 | 标注]（视频隐藏图像编辑按钮）
    /// - 标注态：[工具调整栏] + [红色×关闭]
    /// - 高级编辑态：[对比原图 | 还原 | 自动增强]（宽 <= 250pt，不超出下方 296pt 功能区左边缘）+ [红色×关闭]
    private var rightTopControls: some View {
        HStack(spacing: 8) {
            if vm.isVideoEditMode, let editorState = vm.videoEditorState {
                VideoEditorTopRightToolbar(vm: vm, state: editorState)
                    .transition(.opacity)

                redCloseEditButton
                    .transition(.opacity)
            } else if vm.isAnnotationMode {
                AnnotationAdjustmentBar(vm: vm)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))

                redCloseEditButton
                    .transition(.opacity)
            } else if vm.isAdvancedEditMode {
                HStack(spacing: 0) {
                    // 1. 按住实时对比未编辑原图
                    HStack(spacing: 3) {
                        Image(systemName: vm.isComparingOriginal ? "eye.fill" : "eye")
                            .font(.system(size: 12, weight: .medium))
                        Text("对比原图")
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(vm.isComparingOriginal ? Color.accentColor : Color.primary)
                    .frame(width: 84, height: 32)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in
                                if !vm.isComparingOriginal {
                                    vm.isComparingOriginal = true
                                }
                            }
                            .onEnded { _ in
                                vm.isComparingOriginal = false
                            }
                    )
                    .help("按住查看未编辑原图")

                    Divider()
                        .frame(height: 14)
                        .opacity(0.42)

                    // 2. 还原按钮（始终显示；未有编辑时为灰色禁用态）
                    Button {
                        vm.resetAllEditsForCurrentImage()
                    } label: {
                        Text("还原")
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .foregroundStyle(vm.isCurrentImageDirty ? Color.red : Color.secondary.opacity(0.55))
                            .frame(width: 52, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!vm.isCurrentImageDirty)
                    .help(vm.isCurrentImageDirty ? "还原全部调整、滤镜、裁剪、规格与标注" : "当前暂无可还原的编辑")

                    Divider()
                        .frame(height: 14)
                        .opacity(0.42)

                    // 3. 自动增强按钮（紧靠关闭按钮左侧，再次点击可取消）
                    let autoEnhanced = vm.editState.adjustments.isAutoEnhanced
                    Button {
                        vm.applyAutoEnhance()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 11.5, weight: .medium))
                            Text("自动增强")
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(autoEnhanced ? Color.white : Color.accentColor)
                        .frame(width: 82, height: 28)
                        .background(
                            Capsule(style: .continuous)
                                .fill(autoEnhanced ? Color.accentColor : Color.clear)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(autoEnhanced ? "点击取消自动增强" : "自动增强曝光、光效与色彩")
                }
                .padding(.horizontal, 6)
                .frame(width: 250, height: 38)
                .glassEffect(.regular.interactive(), in: .capsule)
                .transition(.opacity)

                redCloseEditButton
                    .transition(.opacity)
            } else {
                // 第一组：L→R：收藏 | (OCR | 置顶) | 另存 | 复制 | 删除
                HStack(spacing: 2) {
                    Button(action: vm.onTapFavoriteButton) {
                        Image(systemName: vm.isCurrentFavorite ? "heart.fill" : "heart")
                            .font(.system(size: 16.5, weight: .medium))
                            .foregroundStyle(vm.currentEntry == nil ? Color.secondary : (vm.isCurrentFavorite ? Color.pink : Color.primary))
                            .frame(width: 36, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.currentEntry == nil)
                    .help("收藏")

                    if !vm.isCurrentVideo {
                        Button(action: vm.toggleLiveTextOCR) {
                            ZStack {
                                if vm.isPerformingOCR {
                                    ProgressView()
                                        .controlSize(.mini)
                                } else {
                                    Image(systemName: "text.viewfinder")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(vm.isLiveTextOCREnabled ? Color.accentColor : Color.primary)
                                }
                            }
                            .frame(width: 36, height: 34)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!vm.hasImage)
                        .help(vm.isLiveTextOCREnabled ? "关闭 Apple 实况文本 (OCR)" : "识别图中文字 (Apple 原生实况文本)")

                        Button {
                            vm.pinCurrentImageToScreen()
                        } label: {
                            Image(systemName: "pin")
                                .font(.system(size: 15.5, weight: .medium))
                                .frame(width: 36, height: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!vm.hasImage)
                        .help("置顶固定在屏幕上")
                    }

                    Button {
                        vm.exportCurrentEditedImage()
                    } label: {
                        Image(systemName: "square.and.arrow.down.on.square")
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 36, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.currentEntry == nil)
                    .help("另存为...")

                    Button {
                        vm.executeCopyEditedImage()
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 36, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.currentEntry == nil)
                    .help("复制")

                    Button(action: vm.deleteCurrentImage) {
                        Image(systemName: "trash")
                            .font(.system(size: 16.5, weight: .medium))
                            .foregroundStyle(vm.currentEntry == nil ? Color.secondary : Color.red)
                            .frame(width: 36, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.currentEntry == nil)
                    .help("删除（移入废纸篓）")
                }
                .padding(.horizontal, 6)
                .frame(height: 38)
                .glassEffect(.regular.interactive(), in: .capsule)
                .transition(.opacity)

                if !vm.isCurrentVideo {
                    // 第二组（图片主界面仅保留标注按钮；高级编辑可从标注页或右键菜单进入）
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.toggleAnnotationMode()
                        }
                    } label: {
                        Image(systemName: "pencil.tip.crop.circle")
                            .font(.system(size: 16.5, weight: .medium))
                            .foregroundStyle(vm.hasImage ? Color.primary : Color.secondary)
                            .frame(width: 38, height: 38)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!vm.hasImage)
                    .frame(width: 38, height: 38)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("标注")
                    .transition(.opacity)
                } else if vm.currentEntry?.url != nil {
                    // 第二组（视频界面右上角）：仅显示视频编辑图标按钮
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            vm.enterVideoEditMode()
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(Color.primary)
                            .frame(width: 38, height: 38)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: 38, height: 38)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("视频编辑")
                    .transition(.opacity)
                }
            }
        }
    }

    /// 标注、高级编辑与视频编辑共用的右上角红色「×」关闭按钮（放弃未保存更改并返回）
    private var redCloseEditButton: some View {
        let isBusy = vm.isVideoEditMode && (vm.videoEditorState?.isExporting == true)
        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                if vm.isVideoEditMode {
                    vm.abandonVideoEditsAndExit()
                } else {
                    vm.abandonEditsAndExit()
                }
            }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 15.5, weight: .bold))
                .foregroundStyle(Color(nsColor: .systemRed))
                .frame(width: 38, height: 38)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: 38, height: 38)
        .glassEffect(.regular.interactive(), in: .circle)
        .disabled(isBusy)
        .opacity(isBusy ? 0.45 : 1.0)
        .help(isBusy ? "正在导出视频，请稍候" : "放弃全部未保存更改并退出")
    }

    private func handleImageContextAction(_ action: ImageCanvasContextAction) {
        switch action {
        case .copyImage:
            vm.executeCopyEditedImage()
        case .toggleOCR:
            vm.toggleLiveTextOCR()
        case .copyAllOCRText:
            vm.copyAllRecognizedOCRText()
        case .enterAnnotation:
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                vm.enterAnnotationMode()
            }
        case .enterAdvancedEdit:
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                vm.enterAdvancedEditMode()
            }
        case .enterCollage:
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                vm.enterCollageModeFromCurrentImage()
            }
        case .toggleAutoEnhance:
            vm.applyAutoEnhance()
        case .rotateLeft90:
            vm.rotateLeft90()
        case .rotateRight90:
            vm.rotateRight90()
        case .flipHorizontal:
            vm.flipHorizontal()
        case .flipVertical:
            vm.flipVertical()
        case .fitToWindow:
            vm.fitRequestToken += 1
        case .actualSize:
            vm.actualSizeRequestToken += 1
        case .pinToScreen:
            vm.pinCurrentImageToScreen()
        case .toggleFavorite:
            vm.onTapFavoriteButton()
        case .saveAs:
            vm.exportCurrentEditedImage()
        case .saveAsPDF:
            vm.saveCurrentImageAsPDF()
        case .openAdvancedPDF:
            vm.enterPDFStudioMode(defaultPreset: .a4)
        case .printImage:
            vm.printCurrentImage()
        case .moveToFolder:
            vm.moveCurrentImageToFolder()
        case .revealInFinder:
            if let url = vm.currentEntry?.url {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case .trashImage:
            vm.deleteCurrentImage()
        case .openFilesOrFolder:
            vm.openPanel()
        case .loadDemoGallery:
            vm.loadDemoGallery()
        case .openImageSettings:
            SettingsWindowConfigurator.prepareForOpen(tab: .media, mediaPane: .image)
            openSettings()
        }
    }

    // MARK: - 5. 底部文件夹预览区（在图片区域内居中，悬停显示左右液态玻璃切换箭头）

    private var bottomPreviewBar: some View {
        ZStack {
            GlassEffectContainer(spacing: 10) {
                switch vm.filmstripStyle {
                case .applePhotos:
                    CenteredApplePhotosScrubberBar(
                        entries: vm.entries,
                        currentIndex: vm.currentIndex,
                        barWidth: bottomBarWidth,
                        onSelect: { idx in
                            vm.selectImage(at: idx)
                        }
                    )
                    .glassEffectID("bottom-filmstrip", in: bottomGlassNamespace)

                case .windowsPhotos:
                    CenteredWindowsPhotosFilmstripBar(
                        entries: vm.entries,
                        currentIndex: vm.currentIndex,
                        barWidth: bottomBarWidth,
                        onSelect: { idx in
                            vm.selectImage(at: idx)
                        }
                    )
                    .glassEffectID("bottom-filmstrip", in: bottomGlassNamespace)
                }
            }

            if isHoveringBottomBar && vm.entries.count > 1 {
                HStack(spacing: 0) {
                    bottomNavGradientEdgeButton(
                        systemName: "chevron.left",
                        isLeading: true,
                        helpText: "上一张"
                    ) {
                        vm.previousImage()
                    }

                    Spacer(minLength: 0)

                    bottomNavGradientEdgeButton(
                        systemName: "chevron.right",
                        isLeading: false,
                        helpText: "下一张"
                    ) {
                        vm.nextImage()
                    }
                }
                .frame(width: bottomBarWidth, height: bottomBarHeight)
                .clipShape(
                    vm.filmstripStyle == .applePhotos
                        ? AnyShape(Capsule())
                        : AnyShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                )
                .transition(.opacity)
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                isHoveringBottomBar = hovering
            }
        }
        .blocksWindowDrag()
    }

    private func bottomNavGradientEdgeButton(
        systemName: String,
        isLeading: Bool,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        let isDark = colorScheme == .dark
        let edgeBase = isDark ? Color(white: 0.08) : Color(white: 0.97)
        let strongOpacity: Double = isDark ? 0.78 : 0.90
        let midOpacity: Double = isDark ? 0.36 : 0.48
        let chevronColor: Color = isDark ? Color.white.opacity(0.95) : Color.primary.opacity(0.86)
        let chevronShadow: Color = isDark ? Color.black.opacity(0.45) : Color.white.opacity(0.70)

        return Button(action: action) {
            ZStack(alignment: isLeading ? .leading : .trailing) {
                LinearGradient(
                    colors: isLeading
                        ? [edgeBase.opacity(strongOpacity), edgeBase.opacity(midOpacity), Color.clear]
                        : [Color.clear, edgeBase.opacity(midOpacity), edgeBase.opacity(strongOpacity)],
                    startPoint: .leading,
                    endPoint: .trailing
                )

                Image(systemName: systemName)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(chevronColor)
                    .shadow(color: chevronShadow, radius: 2.5, x: 0, y: 1)
                    .padding(isLeading ? .leading : .trailing, 14)
            }
            .frame(width: 56, height: bottomBarHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    private var livePhotoBadgePill: some View {
        let isReady = vm.currentLivePhoto != nil
        return Button {
            guard isReady else { return }
            if isLivePhotoClickLocked {
                isLivePhotoClickLocked = false
                vm.isPlayingLivePhoto = false
            } else {
                isLivePhotoClickLocked = true
                vm.isPlayingLivePhoto = true
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: vm.isPlayingLivePhoto ? "livephoto.play" : "livephoto")
                    .font(.system(size: 12, weight: .semibold))
                Text("实况")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(vm.isPlayingLivePhoto ? Color.accentColor : Color.primary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .blocksWindowDrag()
        .glassEffect(.regular.interactive(), in: .capsule)
        .opacity(isReady ? 1.0 : 0.65)
        .onHover { hovering in
            guard isReady else { return }
            if hovering {
                if !vm.isPlayingLivePhoto {
                    vm.isPlayingLivePhoto = true
                }
            } else if vm.isPlayingLivePhoto && !isLivePhotoClickLocked {
                vm.isPlayingLivePhoto = false
            }
        }
        .help(isReady ? "悬停预览或点击播放实况照片" : "正在加载实况照片…")
    }
}

/// 隐藏系统 PHLivePhotoView 自带的左下角重复实况徽标，且完全穿透命中测试，绝不拦截窗口顶部拖拽与画布事件
private final class BadgeHiddenLivePhotoView: PHLivePhotoView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func hideSystemBadge() {
        if let badge = livePhotoBadgeView {
            badge.isHidden = true
            badge.alphaValue = 0
        }
    }

    override func layout() {
        super.layout()
        hideSystemBadge()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hideSystemBadge()
    }
}

/// 系统「照片」图库实况照片原生播放视图（封装 PhotosUI PHLivePhotoView）
private struct NativeLivePhotoOverlayView: NSViewRepresentable {
    let livePhoto: PHLivePhoto
    @Binding var isPlaying: Bool
    let isMuted: Bool
    var onPlaybackFinished: () -> Void = {}

    func makeNSView(context: Context) -> PHLivePhotoView {
        let view = BadgeHiddenLivePhotoView(frame: .zero)
        view.contentMode = .aspectFit
        view.isMuted = isMuted
        view.delegate = context.coordinator
        view.livePhoto = livePhoto
        view.livePhotoBadgeView?.isHidden = true
        view.livePhotoBadgeView?.alphaValue = 0
        if isPlaying {
            context.coordinator.hasStartedPlayback = true
            view.startPlayback(with: .full)
        }
        return view
    }

    func updateNSView(_ nsView: PHLivePhotoView, context: Context) {
        context.coordinator.parent = self
        if nsView.isMuted != isMuted {
            nsView.isMuted = isMuted
        }
        if nsView.livePhoto !== livePhoto {
            nsView.livePhoto = livePhoto
            context.coordinator.hasStartedPlayback = false
        }
        nsView.livePhotoBadgeView?.isHidden = true
        nsView.livePhotoBadgeView?.alphaValue = 0
        if isPlaying {
            if !context.coordinator.hasStartedPlayback {
                context.coordinator.hasStartedPlayback = true
                nsView.startPlayback(with: .full)
            }
        } else if context.coordinator.hasStartedPlayback {
            context.coordinator.hasStartedPlayback = false
            nsView.stopPlayback()
        }
    }

    static func dismantleNSView(_ nsView: PHLivePhotoView, coordinator: Coordinator) {
        nsView.stopPlayback()
        nsView.delegate = nil
        nsView.livePhoto = nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, PHLivePhotoViewDelegate {
        var parent: NativeLivePhotoOverlayView
        var hasStartedPlayback: Bool = false

        init(parent: NativeLivePhotoOverlayView) {
            self.parent = parent
        }

        func livePhotoView(_ livePhotoView: PHLivePhotoView, willBeginPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            livePhotoView.livePhotoBadgeView?.isHidden = true
            livePhotoView.livePhotoBadgeView?.alphaValue = 0
        }

        func livePhotoView(_ livePhotoView: PHLivePhotoView, didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            hasStartedPlayback = false
            DispatchQueue.main.async {
                self.parent.onPlaybackFinished()
                if self.parent.isPlaying {
                    self.parent.isPlaying = false
                }
            }
        }
    }
}

// MARK: - 7. 底层滚轮捕获辅助视图

private struct BottomBarInteractiveKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

private extension EnvironmentValues {
    var isBottomBarInteractive: Bool {
        get { self[BottomBarInteractiveKey.self] }
        set { self[BottomBarInteractiveKey.self] = newValue }
    }
}

private struct ScrollWheelCaptureOverlay: NSViewRepresentable {
    @Environment(\.isBottomBarInteractive) private var isBottomBarInteractive
    let onScrollStep: (Int) -> Void

    func makeNSView(context: Context) -> ScrollWheelMonitorNSView {
        let view = ScrollWheelMonitorNSView()
        view.isActive = isBottomBarInteractive
        view.onScrollStep = onScrollStep
        return view
    }

    func updateNSView(_ nsView: ScrollWheelMonitorNSView, context: Context) {
        nsView.isActive = isBottomBarInteractive
        nsView.onScrollStep = onScrollStep
    }
}

private final class ScrollWheelMonitorNSView: NSView {
    var onScrollStep: ((Int) -> Void)?
    var isActive: Bool = true
    private var monitor: Any?
    private var accumulator: CGFloat = 0

    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self,
                      self.isActive,
                      !self.isHiddenOrHasHiddenAncestor,
                      let win = self.window,
                      event.window === win else {
                    return event
                }
                let local = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(local) else {
                    return event
                }
                if event.momentumPhase != [] {
                    self.accumulator = 0
                    return nil
                }
                if event.phase == .ended || event.phase == .cancelled {
                    self.accumulator = 0
                }
                let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                    ? event.scrollingDeltaX
                    : event.scrollingDeltaY
                if abs(delta) > 0.01 {
                    if event.hasPreciseScrollingDeltas {
                        self.accumulator += delta
                        let stepThreshold: CGFloat = 28.0
                        if abs(self.accumulator) >= stepThreshold {
                            let step = self.accumulator < 0 ? 1 : -1
                            self.accumulator = 0
                            self.onScrollStep?(step)
                        }
                    } else {
                        let step = delta < 0 ? 1 : -1
                        self.onScrollStep?(step)
                    }
                }
                return nil
            }
        } else if window == nil, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

// MARK: - 8. 严格居中锁定的底栏预览组件

private struct CenteredApplePhotosScrubberBar: View {
    let entries: [PhotoEntry]
    let currentIndex: Int
    let barWidth: CGFloat
    let onSelect: (Int) -> Void

    @State private var dragDeltaX: CGFloat = 0
    @State private var lastSteppedTranslationX: CGFloat = 0

    private let barHeight: CGFloat = 68
    private let unselectedWidth: CGFloat = 28
    private let unselectedHeight: CGFloat = 42
    private let selectedHeight: CGFloat = 54
    private let itemSpacing: CGFloat = 4
    private let selectedExtraPadding: CGFloat = 8
    private let dragStepDistance: CGFloat = 32

    var body: some View {
        let selectedWidth = currentSelectedWidth()

        ZStack {
            ScrollWheelCaptureOverlay { step in
                let target = min(max(currentIndex + step, 0), entries.count - 1)
                if target != currentIndex {
                    onSelect(target)
                }
            }

            ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                let distance = idx - currentIndex
                if abs(distance) <= 22 {
                    let isSelected = distance == 0
                    let w: CGFloat = isSelected ? selectedWidth : unselectedWidth
                    let h: CGFloat = isSelected ? selectedHeight : unselectedHeight
                    let offsetX = horizontalOffset(for: idx, selectedWidth: selectedWidth) + dragDeltaX

                    FilmstripThumbnailImage(entry: entry)
                        .frame(width: w, height: h)
                        .clipShape(RoundedRectangle(cornerRadius: isSelected ? 7 : 4, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: isSelected ? 7 : 4, style: .continuous)
                                .strokeBorder(
                                    Color.white.opacity(isSelected ? 0.95 : 0.18),
                                    lineWidth: isSelected ? 1.8 : 0.5
                                )
                        )
                        .opacity(isSelected ? 1.0 : 0.80)
                        .contentShape(Rectangle())
                        .offset(x: offsetX)
                        .zIndex(isSelected ? 10 : Double(26 - abs(distance)))
                        .onTapGesture {
                            onSelect(idx)
                        }
                }
            }
        }
        .frame(width: barWidth, height: barHeight)
        .animation(.spring(response: 0.26, dampingFraction: 0.84), value: currentIndex)
        .clipShape(Capsule())
        .glassEffect(.regular.interactive(), in: .capsule)
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    let diff = value.translation.width - lastSteppedTranslationX
                    dragDeltaX = diff
                    if abs(diff) >= dragStepDistance {
                        let step = diff < 0 ? 1 : -1
                        let target = min(max(currentIndex + step, 0), entries.count - 1)
                        lastSteppedTranslationX += (diff < 0 ? -dragStepDistance : dragStepDistance)
                        dragDeltaX = value.translation.width - lastSteppedTranslationX
                        if target != currentIndex {
                            onSelect(target)
                        }
                    }
                }
                .onEnded { _ in
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                        dragDeltaX = 0
                    }
                    lastSteppedTranslationX = 0
                }
        )
    }

    private func currentSelectedWidth() -> CGFloat {
        guard currentIndex >= 0, currentIndex < entries.count else { return 54 }
        let aspect = entries[currentIndex].aspectRatio
        return min(max(46, selectedHeight * aspect), 92)
    }

    private func horizontalOffset(for index: Int, selectedWidth: CGFloat) -> CGFloat {
        let delta = index - currentIndex
        if delta == 0 { return 0 }
        let sign: CGFloat = delta > 0 ? 1.0 : -1.0
        let steps = CGFloat(abs(delta) - 1)
        let firstNeighborDistance = (selectedWidth / 2.0) + selectedExtraPadding + (unselectedWidth / 2.0)
        return sign * (firstNeighborDistance + steps * (unselectedWidth + itemSpacing))
    }
}

private struct CenteredWindowsPhotosFilmstripBar: View {
    let entries: [PhotoEntry]
    let currentIndex: Int
    let barWidth: CGFloat
    let onSelect: (Int) -> Void

    @State private var dragDeltaX: CGFloat = 0
    @State private var lastSteppedTranslationX: CGFloat = 0

    private let barHeight: CGFloat = 76
    private let cardWidth: CGFloat = 68
    private let cardHeight: CGFloat = 48
    private let cardSpacing: CGFloat = 8
    private let dragStepDistance: CGFloat = 76

    var body: some View {
        ZStack {
            ScrollWheelCaptureOverlay { step in
                let target = min(max(currentIndex + step, 0), entries.count - 1)
                if target != currentIndex {
                    onSelect(target)
                }
            }

            ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                let distance = idx - currentIndex
                if abs(distance) <= 12 {
                    let isSelected = distance == 0
                    let offsetX = CGFloat(distance) * (cardWidth + cardSpacing) + dragDeltaX

                    VStack(spacing: 4) {
                        FilmstripThumbnailImage(entry: entry)
                            .frame(width: cardWidth, height: cardHeight)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color.white : Color.white.opacity(0.20),
                                        lineWidth: isSelected ? 2.0 : 0.6
                                    )
                            )
                            .scaleEffect(isSelected ? 1.06 : 1.0)
                            .offset(y: isSelected ? -2 : 0)

                        Capsule()
                            .fill(isSelected ? Color.white : Color.clear)
                            .frame(width: isSelected ? 20 : 6, height: 3)
                    }
                    .contentShape(Rectangle())
                    .offset(x: offsetX)
                    .zIndex(isSelected ? 10 : Double(16 - abs(distance)))
                    .onTapGesture {
                        onSelect(idx)
                    }
                }
            }
        }
        .frame(width: barWidth, height: barHeight)
        .animation(.spring(response: 0.26, dampingFraction: 0.84), value: currentIndex)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    let diff = value.translation.width - lastSteppedTranslationX
                    dragDeltaX = diff
                    if abs(diff) >= dragStepDistance {
                        let step = diff < 0 ? 1 : -1
                        let target = min(max(currentIndex + step, 0), entries.count - 1)
                        lastSteppedTranslationX += (diff < 0 ? -dragStepDistance : dragStepDistance)
                        dragDeltaX = value.translation.width - lastSteppedTranslationX
                        if target != currentIndex {
                            onSelect(target)
                        }
                    }
                }
                .onEnded { _ in
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                        dragDeltaX = 0
                    }
                    lastSteppedTranslationX = 0
                }
        )
    }
}

// MARK: - 9. 缩略图异步加载单元

private struct FilmstripThumbnailImage: View {
    let entry: PhotoEntry
    @State private var thumb: NSImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let thumb {
                    Image(nsImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                } else {
                    Color.primary.opacity(0.10)
                }
                if entry.mediaKind == .video {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .shadow(color: .black.opacity(0.5), radius: 2)
                }
            }
        }
        .onAppear {
            loadThumb()
        }
        .onChange(of: entry.id) { _, _ in
            thumb = nil
            loadThumb()
        }
    }

    private func loadThumb() {
        let targetEntry = entry
        let targetID = targetEntry.id
        ImageCacheService.shared.thumbLoadQueue.addOperation {
            let loaded = ImageCacheService.shared.loadThumbnail(for: targetEntry)
            DispatchQueue.main.async {
                if self.entry.id == targetID {
                    self.thumb = loaded
                }
            }
        }
    }
}

// MARK: - 10. 原生风格红绿灯按钮（无液态玻璃边框）

private final class WeakHostWindowBox: ObservableObject {
    weak var window: NSWindow?
}

private struct TrafficLightsWindowTracker: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowAttachCallbackView {
        let view = WindowAttachCallbackView(frame: .zero)
        view.onWillAttachToWindow = { window in
            DispatchQueue.main.async { onWindow(window) }
        }
        return view
    }

    func updateNSView(_ nsView: WindowAttachCallbackView, context: Context) {
        if let win = nsView.window {
            DispatchQueue.main.async { onWindow(win) }
        }
    }
}

private struct TrafficLightsView: View {
    @ObservedObject var vm: AppViewModel
    @State private var isHoveringGroup: Bool = false
    @StateObject private var hostBox = WeakHostWindowBox()

    private func resolvedHostWindow() -> NSWindow? {
        if let w = hostBox.window { return w }
        if let registered = AppWindowRegistry.shared.window(for: vm) { return registered }
        if let key = NSApp.keyWindow, key.identifier?.rawValue == "LiteViewMainWindow" {
            return key
        }
        return NSApp.windows.first { $0.identifier?.rawValue == "LiteViewMainWindow" } ?? NSApp.keyWindow
    }

    var body: some View {
        HStack(spacing: 8) {
            trafficDot(
                color: Color(red: 1.0, green: 0.37, blue: 0.34),
                symbol: "xmark",
                action: { resolvedHostWindow()?.performClose(nil) }
            )
            trafficDot(
                color: Color(red: 1.0, green: 0.74, blue: 0.18),
                symbol: "minus",
                action: { resolvedHostWindow()?.miniaturize(nil) }
            )
            trafficDot(
                color: Color(red: 0.15, green: 0.78, blue: 0.25),
                symbol: "arrow.up.left.and.arrow.down.right",
                action: { resolvedHostWindow()?.toggleFullScreen(nil) }
            )
            .contextMenu {
                Button("移至屏幕左半边") {
                    resolvedHostWindow()?.makeKeyAndOrderFront(nil)
                    NativeWindowTilingHelper.performTile(.leftHalf)
                }
                Button("移至屏幕右半边") {
                    resolvedHostWindow()?.makeKeyAndOrderFront(nil)
                    NativeWindowTilingHelper.performTile(.rightHalf)
                }
                Button("移至屏幕上半边") {
                    resolvedHostWindow()?.makeKeyAndOrderFront(nil)
                    NativeWindowTilingHelper.performTile(.topHalf)
                }
                Button("移至屏幕下半边") {
                    resolvedHostWindow()?.makeKeyAndOrderFront(nil)
                    NativeWindowTilingHelper.performTile(.bottomHalf)
                }
                Divider()
                Button("全窗口吸附填充") {
                    resolvedHostWindow()?.makeKeyAndOrderFront(nil)
                    NativeWindowTilingHelper.performTile(.fill)
                }
                Button("居中窗口") {
                    resolvedHostWindow()?.makeKeyAndOrderFront(nil)
                    NativeWindowTilingHelper.performTile(.center)
                }
                Divider()
                Button("进入全屏幕") { resolvedHostWindow()?.toggleFullScreen(nil) }
            }
        }
        .background(
            TrafficLightsWindowTracker { win in
                if hostBox.window !== win {
                    hostBox.window = win
                }
            }
        )
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHoveringGroup = hovering
            }
        }
    }

    private func trafficDot(color: Color, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(color)
                    .frame(width: 12.5, height: 12.5)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.black.opacity(0.18), lineWidth: 0.6)
                    )
                    .shadow(color: Color.black.opacity(0.08), radius: 0.5, x: 0, y: 0.5)

                if isHoveringGroup {
                    Image(systemName: symbol)
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.68))
                }
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 视频编辑顶部栏联动组件

private struct VideoEditorTopLeftToolbar: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var state: VideoEditorState

    var body: some View {
        HStack(spacing: 10) {
            // 第一组：撤销 / 前进
            HStack(spacing: 2) {
                Button {
                    state.undo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(state.canUndo ? Color.primary : Color.secondary.opacity(0.45))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!state.canUndo)
                .help("撤销上一步 (⌘Z)")

                Button {
                    state.redo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(state.canRedo ? Color.primary : Color.secondary.opacity(0.45))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!state.canRedo)
                .help("前进 / 重做 (⇧⌘Z)")
            }
            .padding(.horizontal, 6)
            .frame(height: 38)
            .glassEffect(.regular.interactive(), in: .capsule)

            // 第二组（对齐图像高级编辑）：[截帧 | 另存 | 保存 | 完成] 四个图标按钮一组
            HStack(spacing: 2) {
                Button {
                    vm.captureCurrentVideoEditorFrame()
                } label: {
                    Image(systemName: "camera.aperture")
                        .font(.system(size: 15.5, weight: .medium))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(state.isGIF)
                .help("截取当前画面并在图片编辑中打开")

                Button {
                    vm.exportVideoAsDialog()
                } label: {
                    Image(systemName: "square.and.arrow.down.on.square")
                        .font(.system(size: 15.5, weight: .medium))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(state.isExporting)
                .help("另存为...（导出至自选位置）")

                Button {
                    vm.executeVideoSaveButton()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 15.5, weight: .medium))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(state.isExporting)
                .help(vm.swapSaveAndDoneBehavior ? "保存（覆盖原视频文件）" : "保存（生成编辑后副本至当前目录）")

                Button {
                    vm.executeVideoDoneButton()
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(Color(nsColor: .systemGreen))
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(state.isExporting)
                .help(vm.swapSaveAndDoneBehavior ? "完成（保存副本并退出编辑）" : "完成（覆盖保存至原视频并退出）")
            }
            .padding(.horizontal, 6)
            .frame(height: 38)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
    }
}

private struct VideoEditorCenterStatusPill: View {
    @ObservedObject var state: VideoEditorState

    var body: some View {
        let outSize = state.exportSettings.exportSize(from: state.naturalSize)
        let canvas = VideoEditorExportLayout.canvasSize(
            exportSize: outSize,
            backgroundStyle: state.backgroundStyle,
            padding: state.backgroundPadding
        )
        HStack(spacing: 6) {
            Text(state.formattedOutputDuration)
                .foregroundStyle(state.hasSpeedSegments || state.hasSequenceEdits ? Color.accentColor : .primary)
            Text("·")
                .foregroundStyle(.secondary)
            Text("\(Int(canvas.width))×\(Int(canvas.height))")
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
        .padding(.horizontal, 12)
        .frame(height: 30)
        .glassEffect(.regular, in: .capsule)
        .padding(.top, 4)
        .allowsHitTesting(false)
    }
}

private struct VideoEditorTopRightToolbar: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var state: VideoEditorState

    var body: some View {
        // 总宽严格对齐下方 296pt 功能区（250pt 胶囊 + 8pt 间距 + 38pt 红色关闭 = 296pt）
        HStack(spacing: 0) {
            HStack(spacing: 3) {
                Image(systemName: state.isComparingOriginal ? "eye.fill" : "eye")
                    .font(.system(size: 11.5, weight: .medium))
                Text("对比原片")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(state.isComparingOriginal ? Color.accentColor : Color.primary)
            .frame(width: 88, height: 32)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !state.isComparingOriginal {
                            state.isComparingOriginal = true
                        }
                    }
                    .onEnded { _ in
                        state.isComparingOriginal = false
                    }
            )
            .help("按住暂停视频并对比原始画面")

            Divider()
                .frame(height: 14)
                .opacity(0.42)

            Button {
                vm.resetAllEditsForCurrentVideo()
            } label: {
                Text("还原")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(state.hasUnsavedChanges ? Color.red : Color.secondary.opacity(0.55))
                    .frame(width: 52, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!state.hasUnsavedChanges)
            .help(state.hasUnsavedChanges ? "还原全部视频与画面编辑" : "当前暂无可还原的编辑")

            Divider()
                .frame(height: 14)
                .opacity(0.42)

            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                    state.isPictureEditPanelActive.toggle()
                }
            } label: {
                Text(state.isPictureEditPanelActive ? "视频编辑" : "画面编辑")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(state.isPictureEditPanelActive ? Color.accentColor : Color.primary)
                    .frame(width: 94, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(state.isPictureEditPanelActive ? "切换回视频剪辑与运镜/音频面板" : "切换为画面调色与滤镜面板")
        }
        .padding(.horizontal, 6)
        .frame(width: 250, height: 38)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// 原生 AppKit 名称编辑框：首次挂载仅聚焦并全选一次，避免 SwiftUI TextField 与液态玻璃动画互相触发导致文字闪烁
private struct RenameTitleNSField: NSViewRepresentable {
    @Binding var text: String
    let onCommit: (String) -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let tf = NSTextField()
        tf.delegate = context.coordinator
        tf.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        tf.isBordered = false
        tf.drawsBackground = false
        tf.focusRingType = .none
        tf.usesSingleLineMode = true
        tf.lineBreakMode = .byTruncatingTail
        tf.placeholderString = "输入新文件名"
        tf.stringValue = text
        return tf
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.currentEditor() == nil && nsView.stringValue != text {
            nsView.stringValue = text
        }
        if !context.coordinator.didFocusInitial {
            context.coordinator.didFocusInitial = true
            context.coordinator.initialText = text
            DispatchQueue.main.async {
                guard let win = nsView.window else { return }
                if win.firstResponder !== nsView && win.firstResponder !== nsView.currentEditor() {
                    win.makeFirstResponder(nsView)
                    if let editor = nsView.currentEditor() as? NSTextView {
                        let full = nsView.stringValue as NSString
                        let ext = full.pathExtension
                        let stemLen = (!ext.isEmpty && full.length > ext.count + 1) ? (full.length - ext.count - 1) : full.length
                        editor.selectedRange = NSRange(location: 0, length: max(0, stemLen))
                    } else {
                        nsView.selectText(nil)
                    }
                }
                context.coordinator.hasEnteredFocus = true
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: RenameTitleNSField
        var didFocusInitial: Bool = false
        var hasEnteredFocus: Bool = false
        var initialText: String = ""
        var didHandleExplicitEnd: Bool = false

        init(parent: RenameTitleNSField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let tf = obj.object as? NSTextField else { return }
            let val = tf.stringValue
            if parent.text != val {
                parent.text = val
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            if didHandleExplicitEnd {
                didHandleExplicitEnd = false
                return
            }
            guard hasEnteredFocus, let tf = obj.object as? NSTextField else { return }
            let finalText = tf.stringValue
            if finalText != initialText {
                parent.onCommit(finalText)
            } else {
                parent.onCancel()
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                didHandleExplicitEnd = true
                parent.onCommit(control.stringValue)
                DispatchQueue.main.async { [weak self] in
                    self?.didHandleExplicitEnd = false
                }
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                didHandleExplicitEnd = true
                parent.onCancel()
                return true
            }
            return false
        }
    }
}

/// 拼图模式顶栏「磁吸对齐」自定义矢量图标（SF Symbols 无 magnet 符号，手绘标准马蹄形磁铁以确保高 DPI 清晰锐利）
struct MagnetSnapIconView: View {
    let isActive: Bool

    var body: some View {
        let fg: Color = isActive ? Color.accentColor : Color.primary
        ZStack {
            // 磁铁 U 形主体
            Path { p in
                p.move(to: CGPoint(x: 3.1, y: 4.9))
                p.addLine(to: CGPoint(x: 3.1, y: 7.7))
                p.addArc(
                    center: CGPoint(x: 7.0, y: 7.7),
                    radius: 3.9,
                    startAngle: .degrees(180),
                    endAngle: .degrees(0),
                    clockwise: true
                )
                p.addLine(to: CGPoint(x: 10.9, y: 4.9))
            }
            .stroke(fg, style: StrokeStyle(lineWidth: 2.15, lineCap: .butt, lineJoin: .round))

            // 左右磁极极头（与主体之间保留清晰缝隙，经典磁铁视觉辨识）
            RoundedRectangle(cornerRadius: 0.7, style: .continuous)
                .fill(fg)
                .frame(width: 2.35, height: 2.3)
                .position(x: 3.1, y: 2.65)

            RoundedRectangle(cornerRadius: 0.7, style: .continuous)
                .fill(fg)
                .frame(width: 2.35, height: 2.3)
                .position(x: 10.9, y: 2.65)
        }
        .frame(width: 14, height: 14)
    }
}
