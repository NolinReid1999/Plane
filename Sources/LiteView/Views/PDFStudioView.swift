import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 多页 PDF 高级排版与编辑主视图（与 Plane 高级编辑页完全统一）

struct PDFStudioView: View {
    @ObservedObject var state: PDFStudioState
    let topEdgeMargin: CGFloat
    let bottomEdgeMargin: CGFloat
    let onClose: () -> Void

    @State private var keyboardMonitor: Any? = nil
    @State private var isDropTargetedOnPage: Bool = false
    @State private var isDropTargetedOnRail: Bool = false
    @State private var isAlignExpanded: Bool = false
    @State private var isFolderPickerPresented: Bool = false

    private let leftRailWidth: CGFloat = 168
    private let rightPanelWidth: CGFloat = 296

    var body: some View {
        ZStack(alignment: .top) {
            // 主体三栏内容区（顶栏 38pt + 8pt 间距下方）
            HStack(spacing: 12) {
                // 1. 左侧多页缩略图栏
                leftThumbnailRail
                    .frame(width: leftRailWidth)
                    .frame(maxHeight: .infinity)
                    .blocksWindowDrag()

                // 2. 中央交互式 PDF 页面画布（仅纸面与底部胶囊阻挡拖窗，周围空白背景亦可顺畅拖动窗口）
                centerPageCanvasArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                // 3. 右侧 296pt 高级编辑面板（标注 / 调整 / 滤镜 / 裁剪 / 页面）
                PDFStudioInspectorPanel(
                    state: state,
                    onRequestInAppInsertPicker: { isFolderPickerPresented = true }
                )
                .frame(width: rightPanelWidth)
                .frame(maxHeight: .infinity)
                .blocksWindowDrag()
            }
            .padding(.top, topEdgeMargin + 38 + 8)
            .padding(.horizontal, 14)
            .padding(.bottom, bottomEdgeMargin)

            // 顶部悬浮液态玻璃工具栏（外层空白区域不阻挡窗口拖拽，仅各独立胶囊调用 .blocksWindowDrag()）
            topToolbar
                .padding(.top, topEdgeMargin)
                .padding(.horizontal, 14)

            // 提示文字：原地柔和浮现（不从上方滑落）
            if let toast = state.statusToast {
                Text(toast)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                    .padding(.top, topEdgeMargin + 50)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: state.statusToast)
        .sheet(isPresented: $isFolderPickerPresented) {
            InAppFolderImagePickerSheet(
                context: state.makeImagePickerContext(),
                showsPageInsertModeToggle: true,
                onImport: { urls, asSeparatePages in
                    state.insertImages(from: urls, asSeparatePages: asSeparatePages)
                }
            )
        }
        .onAppear {
            installKeyboardMonitor()
        }
        .onDisappear {
            removeKeyboardMonitor()
            state.detachColorPanelIfNeeded()
        }
    }

    // MARK: - 顶部液态玻璃工具栏（严格对称 + 大面积空白区域可自由拖拽窗口）

    private var topToolbar: some View {
        HStack(spacing: 0) {
            // 1. 左侧：预留红绿灯安全区 + [撤销 | 前进] + [导出 PDF]（与撤销前进同款液态玻璃高度与图标字号，无蓝色实心底色）
            HStack(spacing: 8) {
                // 撤销 / 前进（与 AnnotationUndoRedoPill 尺寸字号完全一致）
                HStack(spacing: 2) {
                    Button {
                        state.undo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(state.canUndo ? Color.primary : Color.secondary.opacity(0.45))
                            .frame(width: 36, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.canUndo)
                    .help("撤销 (⌘Z)")

                    Button {
                        state.redo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(state.canRedo ? Color.primary : Color.secondary.opacity(0.45))
                            .frame(width: 36, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.canRedo)
                    .help("前进 (⇧⌘Z)")
                }
                .padding(.horizontal, 6)
                .frame(width: LiteViewLayout.leftGroupFixedWidth, height: 38)
                .blocksWindowDrag()
                .glassEffect(.regular.interactive(), in: .capsule)

                // 前进按钮右侧：仅保留一个蓝色「导出 PDF」按钮（图标 + 文字，取消蓝色实心底色，与撤销前进胶囊同高同材质）
                Button {
                    state.saveAsPDFWithPanel()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 15, weight: .medium))
                        Text("导出 PDF")
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(state.isExporting ? Color.secondary.opacity(0.55) : Color.accentColor)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(state.isExporting)
                .frame(height: 38)
                .blocksWindowDrag()
                .glassEffect(.regular.interactive(), in: .capsule)
                .help("导出为多页 PDF 文件 (⌘S)")
            }
            .padding(.leading, 70)

            // 左侧空白拖拽区（与右侧空白拖拽区对称，均不调用 blocksWindowDrag，可顺畅拖动窗口）
            Spacer(minLength: 16)

            // 2. 中央工具胶囊（关于导出/保存按钮与右侧工具栏严格对称居中；全图标无文字，悬停显示提示）
            centerActionToolbarCapsule
                .blocksWindowDrag()

            // 右侧空白拖拽区
            Spacer(minLength: 16)

            // 3. 右侧工具栏（与高级编辑完全一致：250pt [打印 | 还原 | 自动增强] + 8pt + 38pt 红色×）
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    // 1. 打印（替换原「对比原图」）
                    Button {
                        state.printCurrentPDFDocument()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "printer")
                                .font(.system(size: 12, weight: .medium))
                            Text("打印")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(state.isExporting ? Color.secondary.opacity(0.55) : Color.primary)
                        .frame(width: 84, height: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isExporting)
                    .help("打印多页 PDF (⌘P)")

                    Divider()
                        .frame(height: 14)
                        .opacity(0.42)

                    // 2. 还原按钮（与高级编辑页一致）
                    Button {
                        state.resetSelectedImageAllEdits()
                    } label: {
                        Text("还原")
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .foregroundStyle(state.isCurrentSelectedOrPageDirty ? Color.red : Color.secondary.opacity(0.55))
                            .frame(width: 52, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.isCurrentSelectedOrPageDirty)
                    .help(state.isCurrentSelectedOrPageDirty ? "还原选中图片编辑与当前页标注" : "当前暂无可还原的编辑")

                    Divider()
                        .frame(height: 14)
                        .opacity(0.42)

                    // 3. 自动增强按钮（图标 + 文字，与高级编辑页完全一致）
                    let autoEnhanced = state.selectedImage?.editState.adjustments.isAutoEnhanced ?? false
                    Button {
                        state.applyAutoEnhanceSelectedImage()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 11.5, weight: .medium))
                            Text("自动增强")
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(
                            !state.hasSelectedImage
                                ? Color.secondary.opacity(0.55)
                                : (autoEnhanced ? Color.white : Color.accentColor)
                        )
                        .frame(width: 82, height: 28)
                        .background(
                            Capsule(style: .continuous)
                                .fill(autoEnhanced && state.hasSelectedImage ? Color.accentColor : Color.clear)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.hasSelectedImage)
                    .help(autoEnhanced ? "点击取消自动增强" : "自动增强选中图片曝光、光效与色彩")
                }
                .padding(.horizontal, 6)
                .frame(width: 250, height: 38)
                .blocksWindowDrag()
                .glassEffect(.regular.interactive(), in: .capsule)

                // 最右侧红色圆形退出按钮
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(Color(nsColor: .systemRed))
                        .frame(width: 38, height: 38)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .frame(width: 38, height: 38)
                .blocksWindowDrag()
                .glassEffect(.regular.interactive(), in: .circle)
                .help("退出高级 PDF 模式")
            }
        }
        .frame(height: 38)
    }

    /// 中央工具胶囊（与撤销/前进同款 38pt 胶囊与 15pt 图标规格）：插图 | 对齐方式(同行展开6种) | 页面正中 | 适配边距 | 上移一层 | 下移一层 | 删除
    /// 当展开 6 种对齐时自适应收紧图标槽位至 27pt，确保在 1020pt 默认/最小窗宽下零溢出
    private var centerActionToolbarCapsule: some View {
        let noSelection = !state.hasSelectedImage
        let slotW: CGFloat = isAlignExpanded ? 27 : 34

        return HStack(spacing: isAlignExpanded ? 1 : 2) {
            // 1. 插图
            centerIconBtn("photo.badge.plus", help: "插入图片（从当前文件夹多选）", width: slotW) {
                isFolderPickerPresented = true
            }

            // 2. 对齐方式（点击同行展开 6 种对齐，再点收起；仅点击某对齐方式不收起）
            HStack(spacing: isAlignExpanded ? 1 : 2) {
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        isAlignExpanded.toggle()
                    }
                } label: {
                    Image(systemName: "align.horizontal.left")
                        .font(.system(size: isAlignExpanded ? 13.5 : 15, weight: .medium))
                        .foregroundStyle(isAlignExpanded ? Color.accentColor : Color.primary)
                        .frame(width: slotW, height: 34)
                        .background(
                            Circle()
                                .fill(isAlignExpanded ? Color.accentColor.opacity(0.16) : Color.clear)
                                .frame(width: isAlignExpanded ? 26 : 30, height: isAlignExpanded ? 26 : 30)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isAlignExpanded ? "收起对齐方式" : "对齐方式（点击展开六种对齐）")

                if isAlignExpanded {
                    HStack(spacing: 1) {
                        centerIconBtn("align.horizontal.left", help: "左对齐 (⌘⌥L)", disabled: noSelection, width: 26) {
                            state.alignSelectedImage(.alignLeft)
                        }
                        centerIconBtn("align.horizontal.center", help: "水平居中 (⌘⌥C)", disabled: noSelection, width: 26) {
                            state.alignSelectedImage(.alignCenterHorizontal)
                        }
                        centerIconBtn("align.horizontal.right", help: "右对齐 (⌘⌥R)", disabled: noSelection, width: 26) {
                            state.alignSelectedImage(.alignRight)
                        }
                        centerIconBtn("align.vertical.top", help: "顶对齐 (⌘⌥T)", disabled: noSelection, width: 26) {
                            state.alignSelectedImage(.alignTop)
                        }
                        centerIconBtn("align.vertical.center", help: "垂直居中 (⌘⌥M)", disabled: noSelection, width: 26) {
                            state.alignSelectedImage(.alignCenterVertical)
                        }
                        centerIconBtn("align.vertical.bottom", help: "底对齐 (⌘⌥B)", disabled: noSelection, width: 26) {
                            state.alignSelectedImage(.alignBottom)
                        }
                    }
                    .padding(.horizontal, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 28)
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .leading)))
                }
            }

            // 4. 页面正中
            centerIconBtn("viewfinder", help: "页面正中 (⌘⌥E)", disabled: noSelection, width: slotW) {
                state.alignSelectedImage(.centerOnPage)
            }

            // 5. 适配边距
            centerIconBtn("arrow.up.left.and.arrow.down.right", help: "适配页边距 (⌘⌥F)", disabled: noSelection, width: slotW) {
                state.alignSelectedImage(.fitToMargins)
            }

            // 6. 上移一层
            centerIconBtn("square.2.layers.3d.top.filled", help: "上移一层", disabled: !state.canBringSelectedForward, width: slotW) {
                state.bringSelectedImageForward()
            }

            // 7. 下移一层
            centerIconBtn("square.2.layers.3d.bottom.filled", help: "下移一层", disabled: !state.canSendSelectedBackward, width: slotW) {
                state.sendSelectedImageBackward()
            }

            // 8. 删除
            Button {
                state.deleteSelectedAnnotationOrImage()
            } label: {
                let canDel = state.hasSelectedImage || state.selectedAnnotationID != nil
                Image(systemName: "trash")
                    .font(.system(size: isAlignExpanded ? 13.5 : 15, weight: .medium))
                    .foregroundStyle(canDel ? Color.red : Color.secondary.opacity(0.45))
                    .frame(width: slotW, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!state.hasSelectedImage && state.selectedAnnotationID == nil)
            .help("删除选中元素 (⌫)")
        }
        .padding(.horizontal, isAlignExpanded ? 4 : 6)
        .frame(height: 38)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func centerIconBtn(_ symbol: String, help: String, disabled: Bool = false, width: CGFloat = 34, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: width < 30 ? 13.5 : 15, weight: .medium))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.42) : Color.primary)
                .frame(width: width, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    // MARK: - 1. 左侧多页缩略图栏（标题 + 本 App 默认样式彩虹环颜色切换 + 「+」添加页面按钮）

    private var leftThumbnailRail: some View {
        let activeBgColor = state.currentPage?.backgroundColor ?? RGBAColor(red: 1, green: 1, blue: 1, alpha: 1)

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("页面 (\(state.pages.count))")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()

                // 添加页面按钮左边：本 App 默认颜色选择器样式（彩虹环 + 当前色点 + 下拉箭头，展开 MacNativeColorPopoverContent）
                HoverDropdownControl {
                    HStack(spacing: 2) {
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
                                .fill(Color(nsColor: activeBgColor.nsColor))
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
                } popoverContent: { close in
                    VStack(spacing: 0) {
                        MacNativeColorPopoverContent(
                            activeColor: activeBgColor,
                            onSelectColor: { picked in
                                state.setCurrentPageBackgroundColor(picked, recordUndo: true)
                                close()
                            },
                            onOpenSystemColorPanel: {
                                close()
                                DispatchQueue.main.async {
                                    state.openSystemColorPanelForPageBackground()
                                }
                            }
                        )
                        if state.pages.count > 1 {
                            Divider().opacity(0.35)
                            Button {
                                state.applyCurrentBackgroundColorToAllPages()
                                close()
                            } label: {
                                Text("应用此背景色到全部页面")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .help("切换 PDF 页面背景色")

                Button {
                    state.addBlankPage()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.accentColor.opacity(0.16)))
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .help("添加空白页")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().opacity(0.35)

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 12) {
                        ForEach(Array(state.pages.enumerated()), id: \.element.id) { index, page in
                            PDFPageThumbnailCard(
                                page: page,
                                pageNumber: index + 1,
                                totalPages: state.pages.count,
                                isSelected: page.id == state.selectedPageID,
                                onSelect: { state.selectPage(page.id) },
                                onMoveUp: { state.movePage(id: page.id, offset: -1) },
                                onMoveDown: { state.movePage(id: page.id, offset: 1) },
                                onDuplicate: { state.duplicatePage(id: page.id) },
                                onDelete: { state.deletePage(id: page.id) }
                            )
                            .id(page.id)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: state.selectedPageID) { _, newID in
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(isDropTargetedOnRail ? Color.accentColor : Color.clear, lineWidth: 2)
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargetedOnRail) { providers in
            handleDroppedFileProviders(providers, asSeparatePages: true)
        }
    }

    // MARK: - 2. 中央交互式页面画布区

    private var centerPageCanvasArea: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { geo in
                if let page = state.currentPage {
                    let availW = max(200, geo.size.width - 44)
                    let availH = max(200, geo.size.height - 56)
                    let aspect = page.pageAspectRatio
                    let fitSize: CGSize = {
                        if availW / availH >= aspect {
                            let h = availH
                            return CGSize(width: h * aspect, height: h)
                        } else {
                            let w = availW
                            return CGSize(width: w, height: w / aspect)
                        }
                    }()
                    let renderedSize = CGSize(
                        width: fitSize.width * state.canvasZoom,
                        height: fitSize.height * state.canvasZoom
                    )

                    ScrollView([.horizontal, .vertical], showsIndicators: state.canvasZoom > 1.01) {
                        ZStack {
                            Color.clear
                                .frame(
                                    width: max(geo.size.width, renderedSize.width + 64),
                                    height: max(geo.size.height, renderedSize.height + 76)
                                )
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    state.selectedImageID = nil
                                    state.selectedAnnotationID = nil
                                    state.commitInlineTextIfNeeded()
                                }

                            PDFInteractivePageCanvas(
                                state: state,
                                page: page,
                                paperSize: renderedSize,
                                onRequestInsertPicker: { isFolderPickerPresented = true }
                            )
                            .frame(width: renderedSize.width, height: renderedSize.height)
                            .blocksWindowDrag()
                            .shadow(color: .black.opacity(0.22), radius: 20, y: 8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2)
                                    .strokeBorder(isDropTargetedOnPage ? Color.accentColor : Color.black.opacity(0.08), lineWidth: isDropTargetedOnPage ? 2.5 : 0.8)
                            )
                        }
                    }
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargetedOnPage) { providers in
                handleDroppedFileProviders(providers, asSeparatePages: false)
            }

            // 底部悬浮页码规格与缩放胶囊
            if let page = state.currentPage {
                HStack(spacing: 10) {
                    Text("第 \(state.selectedPageIndex + 1)/\(state.pages.count) 页 · \(page.sizeSummaryText)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.primary)

                    Divider().frame(height: 13).opacity(0.35)

                    HStack(spacing: 4) {
                        Button {
                            withAnimation(.easeOut(duration: 0.15)) {
                                state.canvasZoom = max(0.5, state.canvasZoom - 0.15)
                            }
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(.easeOut(duration: 0.15)) {
                                state.canvasZoom = 1.0
                            }
                        } label: {
                            Text("\(Int((state.canvasZoom * 100).rounded()))%")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .frame(minWidth: 38)
                        }
                        .buttonStyle(.plain)
                        .help("恢复适配页面缩放")

                        Button {
                            withAnimation(.easeOut(duration: 0.15)) {
                                state.canvasZoom = min(2.5, state.canvasZoom + 0.15)
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .blocksWindowDrag()
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.bottom, 6)
            }
        }
    }

    // MARK: - 拖拽图片文件导入

    private func handleDroppedFileProviders(_ providers: [NSItemProvider], asSeparatePages: Bool) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        Task {
            var urls: [URL] = []
            for provider in fileProviders {
                if let url = await loadDroppedURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                await MainActor.run {
                    state.insertImages(from: urls, asSeparatePages: asSeparatePages)
                }
            }
        }
        return true
    }

    private func loadDroppedURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - 快捷键监听

    private func installKeyboardMonitor() {
        removeKeyboardMonitor()
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                handleKeyDown(event) ? nil : event
            }
        }
    }

    private func removeKeyboardMonitor() {
        if let m = keyboardMonitor {
            NSEvent.removeMonitor(m)
            keyboardMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        // 当存在弹窗/选图 Sheet/保存面板/其他窗口聚焦时绝不拦截键盘事件
        guard !isFolderPickerPresented,
              let keyWin = NSApp.keyWindow,
              event.window === keyWin,
              keyWin.attachedSheet == nil,
              keyWin.identifier?.rawValue == "LiteViewMainWindow" else {
            return false
        }
        if let responder = keyWin.firstResponder, responder is NSTextView {
            return false
        }
        let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if mods == [.command, .option] {
            switch chars {
            case "l": state.alignSelectedImage(.alignLeft); return true
            case "c": state.alignSelectedImage(.alignCenterHorizontal); return true
            case "r": state.alignSelectedImage(.alignRight); return true
            case "t": state.alignSelectedImage(.alignTop); return true
            case "m": state.alignSelectedImage(.alignCenterVertical); return true
            case "b": state.alignSelectedImage(.alignBottom); return true
            case "e": state.alignSelectedImage(.centerOnPage); return true
            case "f": state.alignSelectedImage(.fitToMargins); return true
            default: break
            }
        }

        if mods == [.command] {
            switch chars {
            case "z": state.undo(); return true
            case "p": state.printCurrentPDFDocument(); return true
            case "s": state.saveAsPDFWithPanel(); return true
            case "d": state.duplicateSelectedImage(); return true
            default: break
            }
        }
        if mods == [.command, .shift], chars == "z" {
            state.redo()
            return true
        }

        if mods.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {
            if state.selectedAnnotationID != nil || state.hasSelectedImage {
                state.deleteSelectedAnnotationOrImage()
                return true
            }
        }

        if state.hasSelectedImage, (mods.isEmpty || mods == [.shift]),
           let item = state.selectedImage,
           let page = state.currentPage {
            let stepPt: CGFloat = mods.contains(.shift) ? 10.0 : 2.0
            let dx = stepPt / max(1, page.pageSizePoints.width)
            let dy = stepPt / max(1, page.pageSizePoints.height)
            var frame = item.normalizedFrame
            switch event.keyCode {
            case 123: frame.origin.x -= dx
            case 124: frame.origin.x += dx
            case 126: frame.origin.y -= dy
            case 125: frame.origin.y += dy
            default: return false
            }
            state.updateImageFrame(itemID: item.id, newFrame: frame, recordUndo: true)
            return true
        }

        return false
    }
}

// MARK: - 本 App 统一内置多文件夹选图浮层（高级 PDF / 拼图 / 所有标注插图 100% 统一样式）

struct InAppImagePickerContext {
    let currentFolderURL: URL?
    let folderImageEntries: [PhotoEntry]
    let pinnedFolderURLs: [URL]
    let favoriteImageURLs: [URL]
    let captureHistoryRootURL: URL
    let captureHistorySubfolders: [URL]
    let isPhotosSidebarVisible: Bool
}

private enum PDFPickerFolderSource: Hashable {
    case currentFolder
    case favorites
    case captureHistory(subfolder: URL?)
    case pinnedFolder(URL)
    case customFolder(URL)
}

struct InAppFolderImagePickerSheet: View {
    let context: InAppImagePickerContext
    var showsPageInsertModeToggle: Bool = true
    let onImport: ([URL], Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var activeSource: PDFPickerFolderSource = .currentFolder
    @State private var displayedEntries: [PhotoEntry] = []
    @State private var selectedURLs: [URL] = []
    @State private var importAsSeparatePages: Bool = false
    @State private var customBrowsedFolders: [URL] = []
    @State private var isCaptureSubfoldersExpanded: Bool = false

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    private var unaddedCurrentFolderURL: URL? {
        guard let cur = context.currentFolderURL?.standardizedFileURL else { return nil }
        if cur == context.captureHistoryRootURL.standardizedFileURL { return nil }
        if context.captureHistorySubfolders.contains(where: { $0.standardizedFileURL == cur }) { return nil }
        if context.pinnedFolderURLs.contains(where: { $0.standardizedFileURL == cur }) { return nil }
        return cur
    }

    private var activeFolderTitle: String {
        switch activeSource {
        case .currentFolder:
            return context.currentFolderURL.map { folderDisplayName($0) } ?? "当前文件夹"
        case .favorites:
            return "个人收藏"
        case .captureHistory(let sub):
            return sub?.lastPathComponent ?? "捕获历史记录"
        case .pinnedFolder(let url), .customFolder(let url):
            return folderDisplayName(url)
        }
    }

    private var allVisibleURLs: [URL] {
        displayedEntries.compactMap(\.url)
    }

    private var isAllCurrentSelected: Bool {
        let visible = allVisibleURLs
        guard !visible.isEmpty else { return false }
        let selectedSet = Set(selectedURLs.map(\.standardizedFileURL))
        return visible.allSatisfy { selectedSet.contains($0.standardizedFileURL) }
    }

    var body: some View {
        HStack(spacing: 0) {
            // 左侧：本 App 全部已有与已固定文件夹 + 底部「其他文件夹…」
            leftFolderSidebar
                .frame(width: 204)
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.75))

            Divider()

            // 右侧：当前文件夹名 + 四列多选网格 + 底部对称操作栏
            VStack(spacing: 0) {
                // 顶部：仅显示当前选中的文件夹名称
                HStack {
                    Text(activeFolderTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                Divider().opacity(0.5)

                // 中央多选图片网格
                if displayedEntries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 32, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("此位置暂无可选本地图片")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 10) {
                            ForEach(displayedEntries) { entry in
                                if let url = entry.url {
                                    let std = url.standardizedFileURL
                                    let orderIndex = selectedURLs.firstIndex(where: { $0.standardizedFileURL == std })
                                    PDFPickerThumbnailCell(
                                        entry: entry,
                                        selectedOrder: orderIndex.map { $0 + 1 }
                                    ) {
                                        if let idx = selectedURLs.firstIndex(where: { $0.standardizedFileURL == std }) {
                                            selectedURLs.remove(at: idx)
                                        } else {
                                            selectedURLs.append(url)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(14)
                    }
                }

                Divider().opacity(0.5)

                // 底部操作栏：左侧「全选」 | 中央对称「插入到当前页 / 每图新建一页」 | 右侧「取消 / 完成」（无小文字提示）
                HStack(spacing: 10) {
                    Button(isAllCurrentSelected ? "取消全选" : "全选") {
                        let visible = allVisibleURLs
                        if isAllCurrentSelected {
                            let visibleSet = Set(visible.map(\.standardizedFileURL))
                            selectedURLs.removeAll { visibleSet.contains($0.standardizedFileURL) }
                        } else {
                            var existing = Set(selectedURLs.map(\.standardizedFileURL))
                            for u in visible where !existing.contains(u.standardizedFileURL) {
                                selectedURLs.append(u)
                                existing.insert(u.standardizedFileURL)
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(allVisibleURLs.isEmpty)

                    Spacer(minLength: 8)

                    // 插入到当前页 / 每图新建一页（仅高级 PDF 模式显示，关于全选与取消按钮对称居中）
                    if showsPageInsertModeToggle {
                        HStack(spacing: 2) {
                            Button {
                                importAsSeparatePages = false
                            } label: {
                                Text("插入到当前页")
                                    .font(.system(size: 12, weight: !importAsSeparatePages ? .semibold : .medium))
                                    .foregroundStyle(!importAsSeparatePages ? Color.white : Color.primary)
                                    .padding(.horizontal, 11)
                                    .frame(height: 26)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(!importAsSeparatePages ? Color.accentColor : Color.clear)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                importAsSeparatePages = true
                            } label: {
                                Text("每图新建一页")
                                    .font(.system(size: 12, weight: importAsSeparatePages ? .semibold : .medium))
                                    .foregroundStyle(importAsSeparatePages ? Color.white : Color.primary)
                                    .padding(.horizontal, 11)
                                    .frame(height: 26)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(importAsSeparatePages ? Color.accentColor : Color.clear)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(2)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.07)))

                        Spacer(minLength: 8)
                    }

                    Button("取消") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)

                    Button(selectedURLs.isEmpty ? "完成" : "完成 (\(selectedURLs.count))") {
                        let chosen = selectedURLs
                        let mode = importAsSeparatePages
                        dismiss()
                        if !chosen.isEmpty {
                            onImport(chosen, mode)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedURLs.isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            }
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(width: 840, height: 520)
        .onAppear {
            selectInitialSource()
        }
    }

    // MARK: - 左侧边栏（与本 App 侧边栏完全对应：收藏夹 / 捕获历史记录及子文件夹 / 已添加文件夹 / 当前文件夹 / 其他文件夹…）

    private var leftFolderSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    // 1. 收藏夹
                    sidebarSectionHeader("收藏夹") {
                        folderRow(
                            title: "个人收藏",
                            icon: "heart.fill",
                            iconColor: .pink,
                            isSelected: activeSource == .favorites
                        ) {
                            switchSource(to: .favorites)
                        }
                    }

                    // 2. 捕获历史记录（含子文件夹展开）
                    if context.isPhotosSidebarVisible {
                        sidebarSectionHeader("照片与捕获") {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Button {
                                        switchSource(to: .captureHistory(subfolder: nil))
                                    } label: {
                                        let selected = activeSource == .captureHistory(subfolder: nil)
                                        HStack(spacing: 8) {
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                    .fill(
                                                        LinearGradient(
                                                            colors: [
                                                                Color(red: 0.14, green: 0.72, blue: 1.0),
                                                                Color(red: 0.48, green: 0.36, blue: 0.98),
                                                                Color(red: 1.0, green: 0.34, blue: 0.56)
                                                            ],
                                                            startPoint: .topLeading,
                                                            endPoint: .bottomTrailing
                                                        )
                                                    )
                                                    .frame(width: 18, height: 18)
                                                Image(systemName: "clock.arrow.circlepath")
                                                    .font(.system(size: 10.5, weight: .bold))
                                                    .foregroundStyle(.white)
                                            }
                                            Text("捕获历史记录")
                                                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                                .foregroundStyle(selected ? Color.white : Color.primary)
                                                .lineLimit(1)
                                            Spacer()
                                        }
                                        .padding(.horizontal, 8)
                                        .frame(height: 30)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(selected ? Color.accentColor : Color.clear)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if !context.captureHistorySubfolders.isEmpty {
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.16)) {
                                                isCaptureSubfoldersExpanded.toggle()
                                            }
                                        } label: {
                                            Image(systemName: isCaptureSubfoldersExpanded ? "chevron.down" : "chevron.right")
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 20, height: 26)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }

                                if isCaptureSubfoldersExpanded {
                                    ForEach(context.captureHistorySubfolders, id: \.self) { subURL in
                                        folderRow(
                                            title: subURL.lastPathComponent,
                                            icon: "folder",
                                            iconColor: .secondary,
                                            isSelected: activeSource == .captureHistory(subfolder: subURL),
                                            leadingIndent: 16
                                        ) {
                                            switchSource(to: .captureHistory(subfolder: subURL))
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 3. 已添加/已固定文件夹（下载、桌面、文稿、图片及用户自定义固定文件夹）
                    if !context.pinnedFolderURLs.isEmpty {
                        sidebarSectionHeader("已添加文件夹") {
                            VStack(spacing: 2) {
                                ForEach(context.pinnedFolderURLs, id: \.self) { url in
                                    folderRow(
                                        title: folderDisplayName(url),
                                        icon: folderSystemIcon(url),
                                        iconColor: .accentColor,
                                        isSelected: activeSource == .pinnedFolder(url)
                                    ) {
                                        switchSource(to: .pinnedFolder(url))
                                    }
                                }
                            }
                        }
                    }

                    // 4. 当前文件夹（若不在以上列表中则单独显示）
                    if let curURL = unaddedCurrentFolderURL {
                        sidebarSectionHeader("当前文件夹") {
                            folderRow(
                                title: folderDisplayName(curURL),
                                icon: folderSystemIcon(curURL),
                                iconColor: .accentColor,
                                isSelected: activeSource == .currentFolder
                            ) {
                                switchSource(to: .currentFolder)
                            }
                        }
                    }

                    // 5. 本次通过「其他文件夹…」临时浏览的外部文件夹
                    if !customBrowsedFolders.isEmpty {
                        sidebarSectionHeader("已浏览文件夹") {
                            VStack(spacing: 2) {
                                ForEach(customBrowsedFolders, id: \.self) { url in
                                    folderRow(
                                        title: folderDisplayName(url),
                                        icon: "folder.fill",
                                        iconColor: .accentColor,
                                        isSelected: activeSource == .customFolder(url)
                                    ) {
                                        switchSource(to: .customFolder(url))
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
            }

            Divider().opacity(0.45)

            // 左侧底部固定「其他文件夹…」按钮
            Button {
                browseExternalFolder()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    Text("其他文件夹…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(10)
        }
    }

    private func sidebarSectionHeader<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
            content()
        }
    }

    private func folderRow(
        title: String,
        icon: String,
        iconColor: Color,
        isSelected: Bool,
        leadingIndent: CGFloat = 0,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white : iconColor)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(.leading, 8 + leadingIndent)
            .padding(.trailing, 8)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 文件夹切换与扫描

    private func selectInitialSource() {
        if let cur = context.currentFolderURL?.standardizedFileURL {
            if cur == context.captureHistoryRootURL.standardizedFileURL {
                switchSource(to: .captureHistory(subfolder: nil))
                return
            }
            if let sub = context.captureHistorySubfolders.first(where: { $0.standardizedFileURL == cur }) {
                isCaptureSubfoldersExpanded = true
                switchSource(to: .captureHistory(subfolder: sub))
                return
            }
            if let pinned = context.pinnedFolderURLs.first(where: { $0.standardizedFileURL == cur }) {
                switchSource(to: .pinnedFolder(pinned))
                return
            }
            activeSource = .currentFolder
            displayedEntries = context.folderImageEntries
            if displayedEntries.isEmpty {
                loadImages(in: cur)
            }
            return
        }
        if let firstPinned = context.pinnedFolderURLs.first {
            switchSource(to: .pinnedFolder(firstPinned))
        } else {
            switchSource(to: .captureHistory(subfolder: nil))
        }
    }

    @State private var folderLoadGeneration: Int = 0

    private func switchSource(to source: PDFPickerFolderSource) {
        activeSource = source
        folderLoadGeneration &+= 1
        switch source {
        case .currentFolder:
            if !context.folderImageEntries.isEmpty {
                displayedEntries = context.folderImageEntries
            } else if let cur = context.currentFolderURL {
                displayedEntries = []
                loadImages(in: cur)
            } else {
                displayedEntries = []
            }
        case .favorites:
            displayedEntries = context.favoriteImageURLs.map { ImageCacheService.shared.makeFastStubEntry(for: $0) }
        case .captureHistory(let sub):
            displayedEntries = []
            let target = sub ?? context.captureHistoryRootURL
            loadImages(in: target, newestFirst: true)
        case .pinnedFolder(let url), .customFolder(let url):
            displayedEntries = []
            loadImages(in: url)
        }
    }

    private func loadImages(in folderURL: URL, newestFirst: Bool = false) {
        let targetSource = activeSource
        let gen = folderLoadGeneration
        DispatchQueue.global(qos: .userInitiated).async {
            var scanned = ImageCacheService.shared.scanFolderEntriesFast(for: folderURL)
                .filter { $0.mediaKind == .image && $0.url != nil }
            if newestFirst {
                scanned.sort { $0.captureDate > $1.captureDate }
            }
            DispatchQueue.main.async {
                if self.activeSource == targetSource && self.folderLoadGeneration == gen {
                    self.displayedEntries = scanned
                }
            }
        }
    }

    private func browseExternalFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "打开文件夹"
        panel.message = "选择包含图片的文件夹"
        if let cur = context.currentFolderURL {
            panel.directoryURL = cur
        }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let std = folder.standardizedFileURL
        if !customBrowsedFolders.contains(where: { $0.standardizedFileURL == std }) {
            customBrowsedFolders.append(std)
        }
        switchSource(to: .customFolder(std))
    }

    private func folderDisplayName(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let std = url.standardizedFileURL
        if std == home.appendingPathComponent("Downloads") { return "下载" }
        if std == home.appendingPathComponent("Desktop") { return "桌面" }
        if std == home.appendingPathComponent("Documents") { return "文稿" }
        if std == home.appendingPathComponent("Pictures") { return "图片" }
        return url.lastPathComponent
    }

    private func folderSystemIcon(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let std = url.standardizedFileURL
        if std == home.appendingPathComponent("Downloads") { return "arrow.down.circle" }
        if std == home.appendingPathComponent("Desktop") { return "menubar.dock.rectangle" }
        if std == home.appendingPathComponent("Documents") { return "doc" }
        if std == home.appendingPathComponent("Pictures") { return "photo" }
        return "folder"
    }
}

private struct PDFPickerThumbnailCell: View {
    let entry: PhotoEntry
    let selectedOrder: Int?
    let onToggle: () -> Void

    @State private var thumb: NSImage? = nil

    var body: some View {
        let isSelected = selectedOrder != nil

        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let thumb {
                        Image(nsImage: thumb)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle()
                            .fill(Color.primary.opacity(0.07))
                            .overlay(
                                Image(systemName: "photo")
                                    .foregroundStyle(.secondary)
                            )
                    }
                }
                .frame(width: 144, height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isSelected ? 2.5 : 0.8)
                )

                // 右上角勾选圆徽章
                ZStack {
                    Circle()
                        .fill(isSelected ? Color.accentColor : Color.black.opacity(0.35))
                        .frame(width: 22, height: 22)
                    Circle()
                        .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.4)
                        .frame(width: 22, height: 22)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .padding(6)
            }

            Text(entry.title)
                .font(.system(size: 10.5))
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .frame(width: 144)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
        .onAppear {
            if thumb == nil {
                ImageCacheService.shared.thumbLoadQueue.addOperation {
                    let loaded = ImageCacheService.shared.loadThumbnail(for: entry)
                    DispatchQueue.main.async {
                        self.thumb = loaded
                    }
                }
            }
        }
    }
}

// MARK: - 左侧页面缩略图卡片（实时渲染图片 + 全页标注）

private struct PDFPageThumbnailCard: View {
    let page: PDFStudioPage
    let pageNumber: Int
    let totalPages: Int
    let isSelected: Bool
    let onSelect: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        VStack(spacing: 5) {
            let maxW: CGFloat = 132
            let maxH: CGFloat = 152
            let aspect = page.pageAspectRatio
            let thumbSize: CGSize = {
                if maxW / maxH >= aspect {
                    return CGSize(width: maxH * aspect, height: maxH)
                } else {
                    return CGSize(width: maxW, height: maxW / aspect)
                }
            }()

            ZStack(alignment: .topTrailing) {
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(Color(nsColor: page.backgroundColor.nsColor))

                    ForEach(page.items) { item in
                        let w = max(2, item.normalizedFrame.width * thumbSize.width)
                        let h = max(2, item.normalizedFrame.height * thumbSize.height)
                        let x = item.normalizedFrame.minX * thumbSize.width
                        let y = item.normalizedFrame.minY * thumbSize.height
                        Image(decorative: item.renderedCGImage, scale: 1.0)
                            .resizable()
                            .frame(width: w, height: h)
                            .position(x: x + w * 0.5, y: y + h * 0.5)
                    }

                    if !page.annotations.isEmpty {
                        PDFAnnotationsCanvasLayer(annotations: page.annotations, draftAnnotation: nil)
                            .frame(width: thumbSize.width, height: thumbSize.height)
                            .allowsHitTesting(false)
                    }

                    if page.items.isEmpty && page.annotations.isEmpty {
                        VStack(spacing: 3) {
                            Image(systemName: "doc")
                                .font(.system(size: 14))
                                .foregroundStyle(Color.gray.opacity(0.45))
                            Text("空白页")
                                .font(.system(size: 9.5))
                                .foregroundStyle(Color.gray.opacity(0.55))
                        }
                        .frame(width: thumbSize.width, height: thumbSize.height)
                    }
                }
                .frame(width: thumbSize.width, height: thumbSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(isSelected ? Color.accentColor : Color.black.opacity(0.14), lineWidth: isSelected ? 2.2 : 0.8)
                )
                .shadow(color: .black.opacity(isSelected ? 0.18 : 0.10), radius: 6, y: 2)
                .overlay(alignment: .top) {
                    if isHovering {
                        HStack(spacing: 3) {
                            if pageNumber > 1 {
                                thumbHoverActionButton(symbol: "arrow.up", help: "上移一页") {
                                    isHovering = false
                                    onMoveUp()
                                }
                            }
                            if pageNumber < totalPages {
                                thumbHoverActionButton(symbol: "arrow.down", help: "下移一页") {
                                    isHovering = false
                                    onMoveDown()
                                }
                            }
                            thumbHoverActionButton(symbol: "plus.square.on.square", help: "复制此页", action: onDuplicate)
                            if totalPages > 1 {
                                thumbHoverActionButton(symbol: "trash", help: "删除此页", isDestructive: true) {
                                    isHovering = false
                                    onDelete()
                                }
                            }
                        }
                        .fixedSize()
                        .padding(.top, 4)
                    }
                }
            }

            HStack(spacing: 4) {
                Text("第 \(pageNumber) 页")
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                if page.items.count > 1 {
                    Text("· \(page.items.count)图")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("复制此页", action: onDuplicate)
            if pageNumber > 1 { Button("上移一页", action: onMoveUp) }
            if pageNumber < totalPages { Button("下移一页", action: onMoveDown) }
            if totalPages > 1 {
                Divider()
                Button("删除此页", role: .destructive, action: onDelete)
            }
        }
    }

    private func thumbHoverActionButton(
        symbol: String,
        help: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(isDestructive ? Color(nsColor: .systemRed) : Color.white)
                .frame(width: 20, height: 20)
                .background(
                    Circle()
                        .fill(Color.black.opacity(0.64))
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                        )
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - 全页标注实时渲染层（直接复用 AnnotationRenderer）

private struct PDFAnnotationsCanvasLayer: View {
    let annotations: [AnnotationItem]
    let draftAnnotation: AnnotationItem?
    var selectedAnnotationID: UUID? = nil
    var mosaicBaseImage: CGImage? = nil

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.withCGContext { ctx in
                var all = annotations
                if let d = draftAnnotation { all.append(d) }

                // 1. 马赛克层（使用当前页合成底图实时渲染，与高级编辑一致）
                var mosaicCache: [String: CGImage] = [:]
                for item in all {
                    if case .mosaic(_, _, let scaleRatio, let style) = item.kind {
                        let key = "\(style.rawValue)_\(Int((scaleRatio * 1000).rounded()))"
                        let pix: CGImage?
                        if let cached = mosaicCache[key] {
                            pix = cached
                        } else if let base = mosaicBaseImage,
                                  let generated = ImagePipelineRenderer.shared.createMosaicCGImage(from: base, pixelScaleRatio: scaleRatio, style: style) {
                            mosaicCache[key] = generated
                            pix = generated
                        } else {
                            pix = nil
                        }
                        AnnotationRenderer.draw(
                            item: item,
                            in: ctx,
                            imageDrawRect: rect,
                            pixelatedCGImage: pix,
                            isSelected: item.id == selectedAnnotationID
                        )
                    }
                }

                // 2. 画笔/像素橡皮擦透明图层
                let hasInk = all.contains(where: { $0.participatesInInkLayer })
                if hasInk {
                    ctx.beginTransparencyLayer(in: rect, auxiliaryInfo: nil)
                    for item in all where item.participatesInInkLayer {
                        AnnotationRenderer.draw(
                            item: item,
                            in: ctx,
                            imageDrawRect: rect,
                            pixelatedCGImage: nil,
                            isSelected: item.id == selectedAnnotationID
                        )
                    }
                    ctx.endTransparencyLayer()
                }

                // 3. 聚光灯暗罩
                AnnotationRenderer.drawSpotlightVeil(items: all, in: ctx, imageDrawRect: rect)

                // 4. 其余标注（线条、形状、文本、序号、水印等）
                for item in all {
                    if case .mosaic = item.kind { continue }
                    if case .spotlight = item.kind { continue }
                    if item.participatesInInkLayer { continue }
                    AnnotationRenderer.draw(
                        item: item,
                        in: ctx,
                        imageDrawRect: rect,
                        pixelatedCGImage: nil,
                        isSelected: item.id == selectedAnnotationID
                    )
                }
            }
        }
    }
}

// MARK: - 中央交互式单页画布（多图排布 + 三向独立磁吸 + 全页标注绘制 + 原位裁剪）

private struct PDFInteractivePageCanvas: View {
    @ObservedObject var state: PDFStudioState
    let page: PDFStudioPage
    let paperSize: CGSize
    let onRequestInsertPicker: () -> Void

    @State private var snapGuideX: CGFloat? = nil
    @State private var snapGuideY: CGFloat? = nil
    @State private var isActivelyDragging: Bool = false

    /// 全页标注草稿状态
    @State private var draftAnnotation: AnnotationItem? = nil
    @State private var markupDragStartNorm: CGPoint? = nil
    @State private var markupFreehandPoints: [CGPoint] = []
    @State private var inlineTextMeasuredSize: CGSize = CGSize(width: 110, height: 26)
    @State private var draggingAnnotationStart: AnnotationItem? = nil
    @State private var cachedMosaicBase: CGImage? = nil
    @State private var cachedMosaicBaseKey: String = ""

    private var isDrawingPageMarkup: Bool {
        state.activeTab == .markup && state.activeAnnotationTool != .select && state.activeAnnotationTool != .insertImage
    }

    private var isSelectingPageMarkup: Bool {
        state.activeTab == .markup && state.activeAnnotationTool == .select
    }

    private var needsMosaicBase: Bool {
        if state.activeTab == .markup && state.activeAnnotationTool == .mosaic { return true }
        if case .mosaic = draftAnnotation?.kind { return true }
        return page.annotations.contains(where: { if case .mosaic = $0.kind { return true }; return false })
    }

    private var mosaicBaseKey: String {
        let itemsSig = page.items.map { item in
            "\(item.id.uuidString):\(Int(item.normalizedFrame.minX * 1000)),\(Int(item.normalizedFrame.minY * 1000)),\(Int(item.normalizedFrame.width * 1000)),\(Int(item.normalizedFrame.height * 1000)),\(item.renderVersion)"
        }.joined(separator: "|")
        let bg = page.backgroundColor
        let bgSig = "\(Int(bg.red * 255)),\(Int(bg.green * 255)),\(Int(bg.blue * 255)),\(Int(bg.alpha * 255))"
        return "\(page.id.uuidString)|\(bgSig)|\(itemsSig)"
    }

    private func refreshMosaicBaseIfNeeded() {
        guard needsMosaicBase else { return }
        let key = mosaicBaseKey
        guard key != cachedMosaicBaseKey || cachedMosaicBase == nil else { return }
        cachedMosaicBaseKey = key
        cachedMosaicBase = PDFStudioExporter.rasterizePageImagesOnly(page: page, scale: 1.0)
    }

    var body: some View {
        let marginX = min(0.25, page.marginPt / max(1, page.pageSizePoints.width)) * paperSize.width
        let marginY = min(0.25, page.marginPt / max(1, page.pageSizePoints.height)) * paperSize.height

        ZStack(alignment: .topLeading) {
            // 1. PDF 纸面底板（跟随当前页自定义背景色）
            Rectangle()
                .fill(Color(nsColor: page.backgroundColor.nsColor))
                .onTapGesture {
                    state.selectedImageID = nil
                    state.selectedAnnotationID = nil
                    state.commitInlineTextIfNeeded()
                }

            // 2. 页边距虚线框
            if page.marginPt > 0.5 {
                let insetRect = CGRect(
                    x: marginX,
                    y: marginY,
                    width: max(0, paperSize.width - marginX * 2),
                    height: max(0, paperSize.height - marginY * 2)
                )
                Path { path in path.addRect(insetRect) }
                    .stroke(
                        Color.blue.opacity(isActivelyDragging || page.items.isEmpty ? 0.30 : 0.11),
                        style: StrokeStyle(lineWidth: 0.9, dash: [5, 4])
                    )
                    .allowsHitTesting(false)
            }

            // 3. 空页提示
            if page.items.isEmpty && page.annotations.isEmpty && !isDrawingPageMarkup {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(Color.gray.opacity(0.45))
                    Text("拖入图片至此页，或点击下方插入图片")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.gray.opacity(0.75))
                    Button(action: onRequestInsertPicker) {
                        Label("插入图片", systemImage: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.accentColor))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                .frame(width: paperSize.width, height: paperSize.height)
            }

            // 4. 页面图片图层
            ForEach(page.items) { item in
                let isSelected = (item.id == state.selectedImageID)
                let isCroppingThis = isSelected && state.activeTab == .crop
                PDFCanvasImageItemView(
                    state: state,
                    item: item,
                    page: page,
                    paperSize: paperSize,
                    isSelected: isSelected && !isDrawingPageMarkup,
                    isCropping: isCroppingThis,
                    isHitTestEnabled: !isDrawingPageMarkup,
                    onSnapGuidesChanged: { gx, gy, dragging in
                        snapGuideX = gx
                        snapGuideY = gy
                        isActivelyDragging = dragging
                    }
                )
            }

            // 5. 全页标注渲染层（叠加在全部图片之上，实现真正全图标注；隐藏正在内联编辑的旧文本框）
            if !page.annotations.isEmpty || draftAnnotation != nil {
                let visibleAnns = state.editingTextExistingID == nil
                    ? page.annotations
                    : page.annotations.filter { $0.id != state.editingTextExistingID }
                PDFAnnotationsCanvasLayer(
                    annotations: visibleAnns,
                    draftAnnotation: draftAnnotation,
                    selectedAnnotationID: state.selectedAnnotationID,
                    mosaicBaseImage: cachedMosaicBase
                )
                .frame(width: paperSize.width, height: paperSize.height)
                .allowsHitTesting(false)

                // 5.5 「标注-选择」模式下的已有标注点选、拖拽移动与双击文本二次编辑层（仅覆盖各标注自身包围盒，空白与图片区域正常穿透）
                if isSelectingPageMarkup {
                    ForEach(visibleAnns) { ann in
                        if isAnnotationHitSelectable(ann) {
                            let normBox = ann.boundingBoxNormalized()
                            let pad: CGFloat = 10
                            let w = max(24, normBox.width * paperSize.width + pad * 2)
                            let h = max(24, normBox.height * paperSize.height + pad * 2)
                            let cx = normBox.midX * paperSize.width
                            let cy = normBox.midY * paperSize.height
                            let hitShape = PDFAnnotationHitShape(
                                annotation: ann,
                                localOrigin: CGPoint(x: cx - w * 0.5, y: cy - h * 0.5),
                                paperSize: paperSize
                            )
                            Color.clear
                                .frame(width: w, height: h)
                                .contentShape(hitShape)
                                .onTapGesture(count: 2) {
                                    if let attrs = ann.textAttributes {
                                        state.selectedImageID = nil
                                        state.beginInlineTextEditing(at: attrs.origin, existingItem: ann)
                                    } else {
                                        state.selectedAnnotationID = ann.id
                                        state.selectedImageID = nil
                                    }
                                }
                                .onTapGesture(count: 1) {
                                    state.commitInlineTextIfNeeded()
                                    state.selectedAnnotationID = ann.id
                                    state.selectedImageID = nil
                                }
                                .gesture(
                                    DragGesture(minimumDistance: 2, coordinateSpace: .named("pdfPageSpace"))
                                        .onChanged { value in
                                            if draggingAnnotationStart == nil {
                                                state.commitInlineTextIfNeeded()
                                                state.selectedAnnotationID = ann.id
                                                state.selectedImageID = nil
                                                state.recordUndoPoint()
                                                draggingAnnotationStart = ann
                                            }
                                            guard let startItem = draggingAnnotationStart else { return }
                                            let dx = value.translation.width / max(1, paperSize.width)
                                            let dy = value.translation.height / max(1, paperSize.height)
                                            state.replaceAnnotation(startItem.translated(by: CGSize(width: dx, height: dy)), recordUndo: false)
                                        }
                                        .onEnded { _ in
                                            draggingAnnotationStart = nil
                                        }
                                )
                                .position(x: cx, y: cy)
                        }
                    }
                }
            }

            // 6. 全页标注交互接收层（当「标注」标签选中非选择工具时激活）
            if isDrawingPageMarkup {
                Color.clear
                    .frame(width: paperSize.width, height: paperSize.height)
                    .contentShape(Rectangle())
                    .gesture(pageMarkupGesture)
                    .onTapGesture { location in
                        handlePageMarkupTap(at: location)
                    }
            }

            // 7. 原位富文本标注输入框（与高级编辑 InlineAnnotationTextEditor 100% 同源，预览字号与提交结果严格像素一致）
            if let origin = state.editingTextNormalizedOrigin, paperSize.width > 10, paperSize.height > 10 {
                let drawRect = CGRect(origin: .zero, size: paperSize)
                let viewX = origin.x * paperSize.width
                let viewY = origin.y * paperSize.height
                let resolvedNSFont = AnnotationRenderer.resolvedTextFont(
                    familyName: state.textFontName,
                    fontSize: state.textFontSize,
                    isBold: state.textIsBold,
                    isItalic: state.textIsItalic,
                    in: drawRect
                )
                let singleLineHeight = ceil(NSLayoutManager().defaultLineHeight(for: resolvedNSFont))
                let boxW = max(84, min(paperSize.width - 70, inlineTextMeasuredSize.width + 8))
                let boxH = min(360, max(singleLineHeight + 4, inlineTextMeasuredSize.height))
                let containerW = boxW + 59
                let containerH = boxH + 6
                let minX = CGFloat(4)
                let maxX = max(minX, paperSize.width - containerW - 4)
                let minY = CGFloat(4)
                let maxY = max(minY, paperSize.height - containerH - 4)
                let originX = max(minX, min(maxX, viewX - 8))
                let originY = max(minY, min(maxY, viewY - 3))

                HStack(alignment: .center, spacing: 6) {
                    AutoGrowingTextView(
                        text: $state.editingTextContent,
                        spans: $state.editingTextSpans,
                        selectionRange: $state.activeTextSelectionRange,
                        familyName: state.textFontName,
                        font: resolvedNSFont,
                        isBold: state.textIsBold,
                        isItalic: state.textIsItalic,
                        textColor: state.annotationColor.nsColor,
                        measuredSize: $inlineTextMeasuredSize,
                        onCommit: { state.commitInlineTextIfNeeded() },
                        onCancel: { state.cancelInlineTextEditing() }
                    )
                    .frame(width: boxW, height: boxH)

                    HStack(spacing: 5) {
                        Button {
                            state.commitInlineTextIfNeeded()
                        } label: {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(Color.green)
                        }
                        .buttonStyle(.plain)
                        .help("完成文本输入 (回车完成，Shift+回车换行)")

                        Button {
                            state.cancelInlineTextEditing()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("取消（ESC，不保存）")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                .offset(x: originX, y: originY)
            }

            // 8. 磁吸参考线
            if let gx = snapGuideX {
                Path { p in
                    p.move(to: CGPoint(x: gx, y: 0))
                    p.addLine(to: CGPoint(x: gx, y: paperSize.height))
                }
                .stroke(Color.cyan, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                .allowsHitTesting(false)
            }
            if let gy = snapGuideY {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: gy))
                    p.addLine(to: CGPoint(x: paperSize.width, y: gy))
                }
                .stroke(Color.cyan, style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                .allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: "pdfPageSpace")
        .clipped()
        .onAppear { refreshMosaicBaseIfNeeded() }
        .onChange(of: mosaicBaseKey) { _, _ in refreshMosaicBaseIfNeeded() }
        .onChange(of: state.activeAnnotationTool) { _, _ in refreshMosaicBaseIfNeeded() }
        .onChange(of: page.annotations.count) { _, _ in refreshMosaicBaseIfNeeded() }
    }

    private func isAnnotationHitSelectable(_ item: AnnotationItem) -> Bool {
        switch item.kind {
        case .eraserPixel:
            return false
        case .watermark(_, _, let style, _, _, _, _):
            return style == .single
        default:
            return true
        }
    }
}

/// 标注点击命中区域形状：斜线/箭头/手绘笔迹使用沿路径加粗的精确命中带，避免其矩形包围盒误拦截下方图片点击
private struct PDFAnnotationHitShape: Shape {
    let annotation: AnnotationItem
    let localOrigin: CGPoint
    let paperSize: CGSize

    func path(in rect: CGRect) -> Path {
        func toLocal(_ norm: CGPoint) -> CGPoint {
            CGPoint(
                x: norm.x * paperSize.width - localOrigin.x,
                y: norm.y * paperSize.height - localOrigin.y
            )
        }
        let baseStroke = max(22, annotation.lineWidthRatio * min(paperSize.width, paperSize.height) + 14)
        let style = StrokeStyle(lineWidth: baseStroke, lineCap: .round, lineJoin: .round)

        switch annotation.kind {
        case .arrow(let start, let end), .doubleArrow(let start, let end), .line(let start, let end):
            let p1 = toLocal(start)
            let p2 = toLocal(end)
            if hypot(p2.x - p1.x, p2.y - p1.y) < 0.5 {
                let r = max(11, baseStroke * 0.5)
                var p = Path()
                p.addEllipse(in: CGRect(x: p1.x - r, y: p1.y - r, width: r * 2, height: r * 2))
                return p
            }
            var p = Path()
            p.move(to: p1)
            p.addLine(to: p2)
            return p.strokedPath(style)
        case .curve(let start, let control, let end):
            let p1 = toLocal(start)
            let pc = toLocal(control)
            let p2 = toLocal(end)
            if hypot(p2.x - p1.x, p2.y - p1.y) < 0.5 && hypot(pc.x - p1.x, pc.y - p1.y) < 0.5 {
                let r = max(11, baseStroke * 0.5)
                var p = Path()
                p.addEllipse(in: CGRect(x: p1.x - r, y: p1.y - r, width: r * 2, height: r * 2))
                return p
            }
            var p = Path()
            p.move(to: p1)
            p.addQuadCurve(to: p2, control: pc)
            return p.strokedPath(style)
        case .freehand(let pts), .pencil(let pts):
            guard let first = pts.first else { return Path(rect) }
            if pts.count == 1 {
                let c = toLocal(first)
                let r = max(11, baseStroke * 0.5)
                var p = Path()
                p.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                return p
            }
            var p = Path()
            p.move(to: toLocal(first))
            for pt in pts.dropFirst() {
                p.addLine(to: toLocal(pt))
            }
            return p.strokedPath(style)
        case .mosaic(let pts, let mRect, _, _):
            if mRect == nil, let first = pts.first {
                if pts.count == 1 {
                    let c = toLocal(first)
                    let r = max(11, baseStroke * 0.5)
                    var p = Path()
                    p.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                    return p
                }
                var p = Path()
                p.move(to: toLocal(first))
                for pt in pts.dropFirst() {
                    p.addLine(to: toLocal(pt))
                }
                return p.strokedPath(style)
            }
            return Path(rect)
        default:
            return Path(rect)
        }
    }
}

private extension PDFInteractivePageCanvas {

    // MARK: - 全页标注交互手势

    private func normalizedPagePoint(_ pt: CGPoint) -> CGPoint {
        CGPoint(
            x: max(0, min(1, pt.x / max(1, paperSize.width))),
            y: max(0, min(1, pt.y / max(1, paperSize.height)))
        )
    }

    private func handlePageMarkupTap(at location: CGPoint) {
        let norm = normalizedPagePoint(location)
        switch state.activeAnnotationTool {
        case .stepNumber:
            state.placeStepNumberAnnotation(at: norm)
        case .text:
            state.beginInlineTextEditing(at: norm)
        case .watermark:
            state.placeWatermarkOnCurrentPage()
        default:
            break
        }
    }

    private var pageMarkupGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("pdfPageSpace"))
            .onChanged { value in
                let start = normalizedPagePoint(value.startLocation)
                let cur = normalizedPagePoint(value.location)
                if markupDragStartNorm == nil {
                    markupDragStartNorm = start
                    markupFreehandPoints = [start]
                }

                let tool = state.activeAnnotationTool
                switch tool {
                case .pen, .pencil:
                    markupFreehandPoints.append(cur)
                    draftAnnotation = AnnotationItem(
                        kind: tool == .pencil ? .pencil(points: markupFreehandPoints) : .freehand(points: markupFreehandPoints),
                        color: state.annotationColor,
                        lineWidthRatio: state.annotationLineWidthRatio,
                        lineStyle: state.annotationLineStyle,
                        opacity: state.annotationOpacity
                    )
                case .mosaic:
                    refreshMosaicBaseIfNeeded()
                    markupFreehandPoints.append(cur)
                    draftAnnotation = AnnotationItem(
                        kind: .mosaic(points: markupFreehandPoints, rect: nil, pixelScaleRatio: state.mosaicPixelScaleRatio, style: state.mosaicStyle),
                        color: state.annotationColor,
                        lineWidthRatio: state.annotationLineWidthRatio,
                        lineStyle: .solid,
                        opacity: 1.0
                    )
                case .eraser:
                    if state.eraserMode == .stroke {
                        if let hit = page.annotations.last(where: { $0.isErasableBrushStroke && $0.hitTest(normalizedPoint: cur, tolerance: 0.025, imageAspect: page.pageAspectRatio) }) {
                            state.deleteAnnotation(id: hit.id)
                        }
                    } else {
                        markupFreehandPoints.append(cur)
                        draftAnnotation = AnnotationItem(
                            kind: .eraserPixel(points: markupFreehandPoints),
                            color: state.annotationColor,
                            lineWidthRatio: state.eraserWidthRatio,
                            lineStyle: .solid,
                            opacity: 1.0
                        )
                    }
                case .arrow:
                    draftAnnotation = AnnotationItem(
                        kind: .arrow(start: start, end: cur),
                        color: state.annotationColor,
                        lineWidthRatio: state.annotationLineWidthRatio,
                        lineStyle: state.annotationLineStyle,
                        opacity: state.annotationOpacity
                    )
                case .doubleArrow:
                    draftAnnotation = AnnotationItem(
                        kind: .doubleArrow(start: start, end: cur),
                        color: state.annotationColor,
                        lineWidthRatio: state.annotationLineWidthRatio,
                        lineStyle: state.annotationLineStyle,
                        opacity: state.annotationOpacity
                    )
                case .line:
                    draftAnnotation = AnnotationItem(
                        kind: .line(start: start, end: cur),
                        color: state.annotationColor,
                        lineWidthRatio: state.annotationLineWidthRatio,
                        lineStyle: state.annotationLineStyle,
                        opacity: state.annotationOpacity
                    )
                case .curve:
                    let mid = CGPoint(x: (start.x + cur.x) * 0.5, y: (start.y + cur.y) * 0.5 - 0.06)
                    draftAnnotation = AnnotationItem(
                        kind: .curve(start: start, control: mid, end: cur),
                        color: state.annotationColor,
                        lineWidthRatio: state.annotationLineWidthRatio,
                        lineStyle: state.annotationLineStyle,
                        opacity: state.annotationOpacity
                    )
                case .rectangle, .triangle, .circle, .ellipse, .star, .spotlight:
                    var r = CGRect(
                        x: min(start.x, cur.x),
                        y: min(start.y, cur.y),
                        width: abs(cur.x - start.x),
                        height: abs(cur.y - start.y)
                    )
                    if tool == .circle {
                        // 在纸张真实像素比例下保持正圆（避免 A4/16:9 页面拉出椭圆，且保持起点锚定）
                        let pageAspect = max(0.1, page.pageAspectRatio)
                        let pxW = abs(cur.x - start.x) * pageAspect
                        let pxH = abs(cur.y - start.y)
                        let side = max(pxW, pxH)
                        let normW = side / pageAspect
                        let normH = side
                        let originX = cur.x >= start.x ? start.x : (start.x - normW)
                        let originY = cur.y >= start.y ? start.y : (start.y - normH)
                        r = CGRect(x: originX, y: originY, width: normW, height: normH)
                    }
                    let kind: AnnotationKind = {
                        switch tool {
                        case .rectangle: return .rectangle(rect: r, filled: state.annotationFillShape)
                        case .triangle: return .triangle(rect: r, filled: state.annotationFillShape)
                        case .circle, .ellipse: return .ellipse(rect: r, filled: state.annotationFillShape)
                        case .star: return .star(rect: r, filled: state.annotationFillShape)
                        case .spotlight: return .spotlight(rect: r, darkness: state.spotlightDarkness, cornerRadiusRatio: state.spotlightCornerRadiusRatio)
                        default: return .rectangle(rect: r, filled: false)
                        }
                    }()
                    draftAnnotation = AnnotationItem(
                        kind: kind,
                        color: state.annotationColor,
                        lineWidthRatio: state.annotationLineWidthRatio,
                        lineStyle: state.annotationLineStyle,
                        opacity: state.annotationOpacity,
                        cornerRadiusRatio: tool == .rectangle ? state.rectangleCornerRadiusRatio : 0
                    )
                default:
                    break
                }
            }
            .onEnded { _ in
                if let committed = draftAnnotation {
                    state.addPageAnnotation(committed)
                }
                draftAnnotation = nil
                markupDragStartNorm = nil
                markupFreehandPoints = []
            }
    }
}

// MARK: - 单个页面图片的拖拽（含三项独立磁吸）、8控点缩放与原位裁剪控件

private struct PDFCanvasImageItemView: View {
    @ObservedObject var state: PDFStudioState
    let item: PDFPlacedImageItem
    let page: PDFStudioPage
    let paperSize: CGSize
    let isSelected: Bool
    let isCropping: Bool
    let isHitTestEnabled: Bool
    let onSnapGuidesChanged: (CGFloat?, CGFloat?, Bool) -> Void

    @State private var dragStartFrame: CGRect? = nil
    @State private var resizeStartFrame: CGRect? = nil

    private var itemRect: CGRect {
        CGRect(
            x: item.normalizedFrame.minX * paperSize.width,
            y: item.normalizedFrame.minY * paperSize.height,
            width: max(20, item.normalizedFrame.width * paperSize.width),
            height: max(20, item.normalizedFrame.height * paperSize.height)
        )
    }

    private var displayedCGImage: CGImage {
        if isCropping {
            return state.uncroppedPreviewCGImage(for: item)
        }
        return item.renderedCGImage
    }

    var body: some View {
        let rect = itemRect

        ZStack(alignment: .topLeading) {
            Image(decorative: displayedCGImage, scale: 1.0)
                .resizable()
                .interpolation(.high)
                .frame(width: rect.width, height: rect.height)
                .clipped()

            if isCropping {
                let uncroppedAspect = CGFloat(max(1, displayedCGImage.width)) / CGFloat(max(1, displayedCGImage.height))
                PDFInlineCropOverlay(
                    cropRect: $state.draftCropRect,
                    containerSize: rect.size,
                    imageAspectRatio: uncroppedAspect,
                    aspectPreset: state.cropAspectPreset,
                    isPortrait: state.isCropAspectPortrait
                )
            } else if isSelected {
                Rectangle()
                    .strokeBorder(Color.accentColor, lineWidth: 1.8)
                    .frame(width: rect.width, height: rect.height)
                    .allowsHitTesting(false)

                resizeHandlesOverlay(rect: rect)
            }
        }
        .frame(width: rect.width, height: rect.height)
        .contentShape(Rectangle())
        .allowsHitTesting(isHitTestEnabled)
        .onTapGesture {
            state.commitInlineTextIfNeeded()
            state.selectedAnnotationID = nil
            state.selectedImageID = item.id
        }
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named("pdfPageSpace"))
                .onChanged { value in
                    guard !isCropping else { return }
                    if state.selectedImageID != item.id || state.selectedAnnotationID != nil {
                        state.commitInlineTextIfNeeded()
                        state.selectedAnnotationID = nil
                        state.selectedImageID = item.id
                    }
                    if dragStartFrame == nil {
                        dragStartFrame = item.normalizedFrame
                        state.recordUndoPoint()
                    }
                    guard let start = dragStartFrame else { return }
                    let dx = value.translation.width / max(1, paperSize.width)
                    let dy = value.translation.height / max(1, paperSize.height)
                    var candidate = CGRect(
                        x: start.origin.x + dx,
                        y: start.origin.y + dy,
                        width: start.width,
                        height: start.height
                    )

                    let (snapped, gx, gy) = resolveThreeWaySnap(candidate: candidate)
                    candidate = snapped
                    onSnapGuidesChanged(gx, gy, true)
                    state.updateImageFrame(itemID: item.id, newFrame: candidate, recordUndo: false)
                }
                .onEnded { _ in
                    dragStartFrame = nil
                    onSnapGuidesChanged(nil, nil, false)
                }
        )
        .contextMenu {
            Button("左对齐 (⌘⌥L)") { state.selectedImageID = item.id; state.alignSelectedImage(.alignLeft) }
            Button("水平居中 (⌘⌥C)") { state.selectedImageID = item.id; state.alignSelectedImage(.alignCenterHorizontal) }
            Button("右对齐 (⌘⌥R)") { state.selectedImageID = item.id; state.alignSelectedImage(.alignRight) }
            Button("页面正中 (⌘⌥E)") { state.selectedImageID = item.id; state.alignSelectedImage(.centerOnPage) }
            Button("适配页边距 (⌘⌥F)") { state.selectedImageID = item.id; state.alignSelectedImage(.fitToMargins) }
            Divider()
            Button("上移一层") { state.selectedImageID = item.id; state.bringSelectedImageForward() }
            Button("下移一层") { state.selectedImageID = item.id; state.sendSelectedImageBackward() }
            Button("复制图片 (⌘D)") { state.selectedImageID = item.id; state.duplicateSelectedImage() }
            Divider()
            Button("移除图片", role: .destructive) { state.selectedImageID = item.id; state.deleteSelectedImage() }
        }
        .offset(x: rect.minX, y: rect.minY)
    }

    /// 独立支持：居中吸附 / 图片之间吸附 / 边距吸附
    private func resolveThreeWaySnap(candidate: CGRect) -> (CGRect, CGFloat?, CGFloat?) {
        guard state.isAnySnapEnabled else { return (candidate, nil, nil) }
        let tolX = 6.0 / max(1, paperSize.width)
        let tolY = 6.0 / max(1, paperSize.height)
        let marginX = min(0.25, page.marginPt / max(1, page.pageSizePoints.width))
        let marginY = min(0.25, page.marginPt / max(1, page.pageSizePoints.height))

        var bestX: (newMinX: CGFloat, dist: CGFloat, guideX: CGFloat)? = nil
        var bestY: (newMinY: CGFloat, dist: CGFloat, guideY: CGFloat)? = nil

        func considerX(_ newMinX: CGFloat, guideNormX: CGFloat) {
            let d = abs(candidate.minX - newMinX)
            if d <= tolX && (bestX == nil || d < bestX!.dist) {
                bestX = (newMinX, d, guideNormX * paperSize.width)
            }
        }
        func considerY(_ newMinY: CGFloat, guideNormY: CGFloat) {
            let d = abs(candidate.minY - newMinY)
            if d <= tolY && (bestY == nil || d < bestY!.dist) {
                bestY = (newMinY, d, guideNormY * paperSize.height)
            }
        }

        // 1. 居中吸附
        if state.snapToCenter {
            considerX(0.5 - candidate.width * 0.5, guideNormX: 0.5)
            considerY(0.5 - candidate.height * 0.5, guideNormY: 0.5)
        }

        // 2. 边距吸附
        if state.snapToMargins {
            considerX(marginX, guideNormX: marginX)
            considerX(1.0 - marginX - candidate.width, guideNormX: 1.0 - marginX)
            considerY(marginY, guideNormY: marginY)
            considerY(1.0 - marginY - candidate.height, guideNormY: 1.0 - marginY)
        }

        // 3. 图片之间吸附（左贴右 / 右贴左 / 左对齐 / 右对齐 / 水平中线对齐 / 上贴下 / 下贴上 / 顶底对齐 / 垂直中线对齐）
        if state.snapBetweenImages {
            for other in page.items where other.id != item.id {
                let o = other.normalizedFrame
                considerX(o.maxX, guideNormX: o.maxX)
                considerX(o.minX - candidate.width, guideNormX: o.minX)
                considerX(o.minX, guideNormX: o.minX)
                considerX(o.maxX - candidate.width, guideNormX: o.maxX)
                considerX(o.midX - candidate.width * 0.5, guideNormX: o.midX)

                considerY(o.maxY, guideNormY: o.maxY)
                considerY(o.minY - candidate.height, guideNormY: o.minY)
                considerY(o.minY, guideNormY: o.minY)
                considerY(o.maxY - candidate.height, guideNormY: o.maxY)
                considerY(o.midY - candidate.height * 0.5, guideNormY: o.midY)
            }
        }

        var result = candidate
        if let bx = bestX { result.origin.x = bx.newMinX }
        if let by = bestY { result.origin.y = by.newMinY }
        return (result, bestX?.guideX, bestY?.guideY)
    }

    private enum HandlePos: CaseIterable {
        case tl, tc, tr, ml, mr, bl, bc, br
    }

    @ViewBuilder
    private func resizeHandlesOverlay(rect: CGRect) -> some View {
        ForEach(HandlePos.allCases, id: \.self) { pos in
            let pt = handlePoint(pos, in: rect.size)
            Circle()
                .fill(Color.white)
                .frame(width: 10, height: 10)
                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 1.8))
                .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("pdfPageSpace"))
                        .onChanged { value in
                            if resizeStartFrame == nil {
                                resizeStartFrame = item.normalizedFrame
                                state.recordUndoPoint()
                            }
                            guard let start = resizeStartFrame else { return }
                            let freeAspect = NSEvent.modifierFlags.contains(.shift)
                            let next = computeResizedFrame(
                                start: start,
                                handle: pos,
                                translation: value.translation,
                                preserveAspect: !freeAspect && isCornerHandle(pos)
                            )
                            onSnapGuidesChanged(nil, nil, true)
                            state.updateImageFrame(itemID: item.id, newFrame: next, recordUndo: false)
                        }
                        .onEnded { _ in
                            resizeStartFrame = nil
                            onSnapGuidesChanged(nil, nil, false)
                        }
                )
                .offset(x: pt.x - 11, y: pt.y - 11)
        }
    }

    private func isCornerHandle(_ pos: HandlePos) -> Bool {
        switch pos {
        case .tl, .tr, .bl, .br: return true
        default: return false
        }
    }

    private func handlePoint(_ pos: HandlePos, in size: CGSize) -> CGPoint {
        switch pos {
        case .tl: return CGPoint(x: 0, y: 0)
        case .tc: return CGPoint(x: size.width * 0.5, y: 0)
        case .tr: return CGPoint(x: size.width, y: 0)
        case .ml: return CGPoint(x: 0, y: size.height * 0.5)
        case .mr: return CGPoint(x: size.width, y: size.height * 0.5)
        case .bl: return CGPoint(x: 0, y: size.height)
        case .bc: return CGPoint(x: size.width * 0.5, y: size.height)
        case .br: return CGPoint(x: size.width, y: size.height)
        }
    }

    private func computeResizedFrame(
        start: CGRect,
        handle: HandlePos,
        translation: CGSize,
        preserveAspect: Bool
    ) -> CGRect {
        let dx = translation.width / max(1, paperSize.width)
        let dy = translation.height / max(1, paperSize.height)
        let minNormW = 28.0 / max(1, paperSize.width)
        let minNormH = 28.0 / max(1, paperSize.height)

        var minX = start.minX
        var maxX = start.maxX
        var minY = start.minY
        var maxY = start.maxY

        switch handle {
        case .tl: minX += dx; minY += dy
        case .tc: minY += dy
        case .tr: maxX += dx; minY += dy
        case .ml: minX += dx
        case .mr: maxX += dx
        case .bl: minX += dx; maxY += dy
        case .bc: maxY += dy
        case .br: maxX += dx; maxY += dy
        }

        if maxX - minX < minNormW {
            if handle == .tl || handle == .ml || handle == .bl { minX = maxX - minNormW } else { maxX = minX + minNormW }
        }
        if maxY - minY < minNormH {
            if handle == .tl || handle == .tc || handle == .tr { minY = maxY - minNormH } else { maxY = minY + minNormH }
        }

        if preserveAspect {
            let startAspect = max(0.05, start.width / max(0.001, start.height))
            let curW = maxX - minX
            let curH = maxY - minY
            let scaleW = curW / max(0.001, start.width)
            let scaleH = curH / max(0.001, start.height)
            let targetW: CGFloat
            let targetH: CGFloat
            if abs(scaleW - 1) >= abs(scaleH - 1) {
                targetW = max(minNormW, curW)
                targetH = targetW / startAspect
            } else {
                targetH = max(minNormH, curH)
                targetW = targetH * startAspect
            }
            switch handle {
            case .tl: minX = start.maxX - targetW; minY = start.maxY - targetH; maxX = start.maxX; maxY = start.maxY
            case .tr: minX = start.minX; minY = start.maxY - targetH; maxX = start.minX + targetW; maxY = start.maxY
            case .bl: minX = start.maxX - targetW; minY = start.minY; maxX = start.maxX; maxY = start.minY + targetH
            case .br: minX = start.minX; minY = start.minY; maxX = start.minX + targetW; maxY = start.minY + targetH
            default: break
            }
        }

        return CGRect(x: minX, y: minY, width: max(minNormW, maxX - minX), height: max(minNormH, maxY - minY))
    }
}

// MARK: - 选中图片原位交互裁剪框

private struct PDFInlineCropOverlay: View {
    @Binding var cropRect: CGRect
    let containerSize: CGSize
    let imageAspectRatio: CGFloat
    var aspectPreset: CropAspectPreset = .free
    var isPortrait: Bool = false

    @State private var dragStartCrop: CGRect? = nil

    private enum CropHandle: CaseIterable {
        case tl, tr, bl, br, move
    }

    var body: some View {
        let pxRect = CGRect(
            x: cropRect.minX * containerSize.width,
            y: cropRect.minY * containerSize.height,
            width: max(16, cropRect.width * containerSize.width),
            height: max(16, cropRect.height * containerSize.height)
        )

        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: containerSize))
                path.addRect(pxRect)
            }
            .fill(Color.black.opacity(0.48), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            ZStack {
                Path { path in
                    let w = pxRect.width
                    let h = pxRect.height
                    for i in 1...2 {
                        let x = w * CGFloat(i) / 3.0
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: h))
                        let y = h * CGFloat(i) / 3.0
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: w, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.45), lineWidth: 0.7)

                Rectangle()
                    .strokeBorder(Color.white, lineWidth: 1.8)
            }
            .frame(width: pxRect.width, height: pxRect.height)
            .position(x: pxRect.midX, y: pxRect.midY)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("pdfCropSpace"))
                    .onChanged { val in
                        if dragStartCrop == nil { dragStartCrop = cropRect }
                        guard let start = dragStartCrop else { return }
                        let dx = val.translation.width / max(1, containerSize.width)
                        let dy = val.translation.height / max(1, containerSize.height)
                        let nx = max(0, min(1 - start.width, start.minX + dx))
                        let ny = max(0, min(1 - start.height, start.minY + dy))
                        cropRect = CGRect(x: nx, y: ny, width: start.width, height: start.height)
                    }
                    .onEnded { _ in dragStartCrop = nil }
            )

            ForEach([CropHandle.tl, .tr, .bl, .br], id: \.self) { corner in
                let pt: CGPoint = {
                    switch corner {
                    case .tl: return CGPoint(x: pxRect.minX, y: pxRect.minY)
                    case .tr: return CGPoint(x: pxRect.maxX, y: pxRect.minY)
                    case .bl: return CGPoint(x: pxRect.minX, y: pxRect.maxY)
                    case .br: return CGPoint(x: pxRect.maxX, y: pxRect.maxY)
                    case .move: return .zero
                    }
                }()
                Circle()
                    .fill(Color.white)
                    .frame(width: 11, height: 11)
                    .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 2))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                    .position(pt)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("pdfCropSpace"))
                            .onChanged { val in
                                if dragStartCrop == nil { dragStartCrop = cropRect }
                                guard let start = dragStartCrop else { return }
                                let dx = val.translation.width / max(1, containerSize.width)
                                let dy = val.translation.height / max(1, containerSize.height)
                                var minX = start.minX
                                var maxX = start.maxX
                                var minY = start.minY
                                var maxY = start.maxY
                                let minSpan: CGFloat = 0.08
                                switch corner {
                                case .tl:
                                    minX = max(0, min(maxX - minSpan, start.minX + dx))
                                    minY = max(0, min(maxY - minSpan, start.minY + dy))
                                case .tr:
                                    maxX = min(1, max(minX + minSpan, start.maxX + dx))
                                    minY = max(0, min(maxY - minSpan, start.minY + dy))
                                case .bl:
                                    minX = max(0, min(maxX - minSpan, start.minX + dx))
                                    maxY = min(1, max(minY + minSpan, start.maxY + dy))
                                case .br:
                                    maxX = min(1, max(minX + minSpan, start.maxX + dx))
                                    maxY = min(1, max(minY + minSpan, start.maxY + dy))
                                case .move:
                                    break
                                }
                                var nextRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                                if let rawRatio = aspectPreset.ratio, containerSize.width > 1, containerSize.height > 1 {
                                    let targetRatio = isPortrait ? (1.0 / rawRatio) : rawRatio
                                    let imgAspect = max(0.05, imageAspectRatio)
                                    let normRatio = targetRatio / imgAspect
                                    let maxAvailW: CGFloat = (corner == .tl || corner == .bl) ? start.maxX : (1.0 - start.minX)
                                    let maxAvailH: CGFloat = (corner == .tl || corner == .tr) ? start.maxY : (1.0 - start.minY)
                                    var w = min(maxAvailW, max(minSpan, max(nextRect.width, nextRect.height * normRatio)))
                                    var h = w / normRatio
                                    if h > maxAvailH {
                                        h = maxAvailH
                                        w = h * normRatio
                                    }
                                    switch corner {
                                    case .tl: nextRect = CGRect(x: start.maxX - w, y: start.maxY - h, width: w, height: h)
                                    case .tr: nextRect = CGRect(x: start.minX, y: start.maxY - h, width: w, height: h)
                                    case .bl: nextRect = CGRect(x: start.maxX - w, y: start.minY, width: w, height: h)
                                    case .br: nextRect = CGRect(x: start.minX, y: start.minY, width: w, height: h)
                                    case .move: break
                                    }
                                }
                                cropRect = nextRect
                            }
                            .onEnded { _ in dragStartCrop = nil }
                    )
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .coordinateSpace(name: "pdfCropSpace")
    }
}

// MARK: - 3. 右侧 296pt 高级编辑抽屉（严格与 AdvancedEditPanelView 保持一致：标注 / 调整 / 滤镜 / 裁剪 / 页面）

private struct PDFStudioInspectorPanel: View {
    @ObservedObject var state: PDFStudioState
    let onRequestInAppInsertPicker: () -> Void

    @State private var angleInput: String = "0.0"
    @FocusState private var isAngleFocused: Bool
    @State private var expandedStepStyle: StepNumberStyle? = nil
    @State private var lastExpandedStepStyle: StepNumberStyle = .outlinedCircle
    @State private var stepNumberSeedInput: String = ""
    @FocusState private var isStepSeedFocused: Bool

    private let markupLabelWidth: CGFloat = 32
    private let markupLabelSpacing: CGFloat = 10

    private let markupRowOne: [AnnotationTool] = [.select, .arrow, .doubleArrow, .line]
    private let markupRowTwo: [AnnotationTool] = [.curve, .triangle, .rectangle, .circle]
    private let markupRowThree: [AnnotationTool] = [.ellipse, .star, .watermark, .spotlight]
    private let markupRowFour: [AnnotationTool] = [.pen, .eraser]
    private let markupRowFive: [AnnotationTool] = [.text, .stepNumber, .insertImage, .mosaic]

    private var effectiveMarkupTool: AnnotationTool {
        if let selected = state.selectedAnnotation {
            switch selected.kind {
            case .arrow: return .arrow
            case .doubleArrow: return .doubleArrow
            case .line: return .line
            case .curve: return .curve
            case .triangle: return .triangle
            case .rectangle: return .rectangle
            case .ellipse: return .ellipse
            case .star: return .star
            case .watermark: return .watermark
            case .spotlight: return .spotlight
            case .text: return .text
            case .stepNumber: return .stepNumber
            case .imageOverlay: return .insertImage
            case .freehand, .pencil: return .pen
            case .mosaic: return .mosaic
            case .eraserPixel: return .eraser
            }
        }
        return state.activeAnnotationTool == .crop ? .arrow : state.activeAnnotationTool
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部五标签切换栏：标注 / 调整 / 滤镜 / 裁剪 / 页面（与高级编辑 100% 同步风格）
            HStack(spacing: 2) {
                ForEach(PDFStudioTab.allCases) { tab in
                    let isActive = state.activeTab == tab
                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                            state.activeTab = tab
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 12.5, weight: isActive ? .semibold : .medium))
                            .lineLimit(1)
                            .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isActive ? Color.accentColor.opacity(0.16) : Color.clear)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider().opacity(0.35)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 10) {
                    switch state.activeTab {
                    case .markup:
                        markupTabContent
                    case .adjust:
                        if state.hasSelectedImage {
                            PictureAdjustmentsEditorView(host: state)
                        } else {
                            noSelectedImagePlaceholder(icon: "slider.horizontal.3", text: "请先在页面中点击选中一张图片以进行色彩调整")
                        }
                    case .filter:
                        if state.hasSelectedImage {
                            PictureFiltersEditorView(host: state)
                        } else {
                            noSelectedImagePlaceholder(icon: "camera.filters", text: "请先在页面中点击选中一张图片以应用滤镜")
                        }
                    case .crop:
                        if state.hasSelectedImage {
                            cropTabContent
                        } else {
                            noSelectedImagePlaceholder(icon: "crop", text: "请先在页面中点击选中一张图片以进行旋转、拉直与裁剪")
                        }
                    case .page:
                        pageSpecTabContent
                    }
                }
                .padding(12)
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .onAppear { syncAngleText() }
        .onChange(of: state.selectedImageID) { _, _ in syncAngleText() }
        .onChange(of: state.selectedImage?.editState.freeRotationDegrees) { _, _ in
            if !isAngleFocused { syncAngleText() }
        }
    }

    private func syncAngleText() {
        let deg = state.selectedImage?.editState.freeRotationDegrees ?? 0
        angleInput = String(format: "%.1f", deg)
    }

    // MARK: - 1. 「标注」标签页（全页标注，与高级编辑完全一致的工具排列与样式设置）

    private var markupTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionCard(title: "标注工具（支持全页标注）") {
                VStack(alignment: .leading, spacing: 5) {
                    toolFourColumnRow(tools: markupRowOne)
                    toolFourColumnRow(tools: markupRowTwo)
                    toolFourColumnRow(tools: markupRowThree)
                    toolFourColumnRow(tools: markupRowFour)
                    Divider().opacity(0.28).padding(.vertical, 1)
                    toolFourColumnRow(tools: markupRowFive)
                }
            }

            markupToolSettingsCard

            if let page = state.currentPage, !page.annotations.isEmpty {
                sectionCard(title: "本页标注（\(page.annotations.count) 项）") {
                    Button {
                        state.recordUndoPoint()
                        if state.pages.indices.contains(state.selectedPageIndex) {
                            state.pages[state.selectedPageIndex].annotations.removeAll()
                            state.selectedAnnotationID = nil
                            state.showToast("已清空本页标注")
                        }
                    } label: {
                        Label("清空本页全部标注", systemImage: "trash")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.red)
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.red.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func toolFourColumnRow(tools: [AnnotationTool]) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<4, id: \.self) { idx in
                if idx < tools.count {
                    let tool = tools[idx]
                    let isActive = state.activeAnnotationTool == tool
                    Button {
                        if tool == .insertImage {
                            onRequestInAppInsertPicker()
                        } else {
                            state.selectAnnotationTool(tool)
                        }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tool.iconName)
                                .font(.system(size: 13, weight: .medium))
                            Text(shortToolLabel(tool))
                                .font(.system(size: 9.5, weight: isActive ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isActive ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(tool.title)
                } else {
                    Color.clear.frame(maxWidth: .infinity).frame(height: 38)
                }
            }
        }
    }

    private func shortToolLabel(_ tool: AnnotationTool) -> String {
        switch tool {
        case .select: return "选择"
        case .doubleArrow: return "双向"
        case .triangle: return "三角"
        case .ellipse: return "椭圆"
        case .star: return "星形"
        case .text: return "文本"
        case .stepNumber: return "序号"
        case .pen: return "画笔"
        default: return tool.title
        }
    }

    private func markupSettingRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: markupLabelSpacing) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: markupLabelWidth, alignment: .leading)
            content()
        }
    }

    @ViewBuilder
    private var markupToolSettingsCard: some View {
        switch effectiveMarkupTool {
        case .arrow, .doubleArrow, .line, .curve, .pen, .pencil:
            sectionCard(title: "线条与画笔样式") {
                VStack(alignment: .leading, spacing: 10) {
                    markupColorPickerRow
                    markupStrokeWidthRow
                    markupLineStyleRow
                }
            }

        case .triangle, .rectangle, .circle, .ellipse, .star:
            sectionCard(title: "图形样式") {
                VStack(alignment: .leading, spacing: 10) {
                    markupColorPickerRow
                    markupStrokeWidthRow
                    markupLineStyleRow
                    Divider().opacity(0.35)
                    markupSettingRow("填充") {
                        Toggle(
                            "填充图形",
                            isOn: Binding(
                                get: { state.selectedAnnotation?.isShapeFilled ?? state.annotationFillShape },
                                set: { state.setAnnotationFillShape($0) }
                            )
                        )
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 11.5, weight: .medium))
                        Spacer(minLength: 0)
                    }

                    markupSettingRow("透明") {
                        Slider(
                            value: Binding(
                                get: { state.selectedAnnotation?.opacity ?? state.annotationOpacity },
                                set: { state.setAnnotationOpacity($0) }
                            ),
                            in: 0.1...1.0,
                            onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
                        )
                        .controlSize(.small)
                        Text("\(Int(round((state.selectedAnnotation?.opacity ?? state.annotationOpacity) * 100)))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }

                    if effectiveMarkupTool == .rectangle {
                        let radiusVal: CGFloat = {
                            if let sel = state.selectedAnnotation, case .rectangle = sel.kind {
                                return sel.cornerRadiusRatio
                            }
                            return state.rectangleCornerRadiusRatio
                        }()
                        markupSettingRow("圆角") {
                            Slider(
                                value: Binding(
                                    get: { Double(radiusVal) },
                                    set: { state.setRectangleCornerRadiusRatio(CGFloat($0), recordUndo: false) }
                                ),
                                in: 0.0...0.5,
                                onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
                            )
                            .controlSize(.small)
                            Text("\(Int(round(radiusVal * 200)))%")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                }
            }

        case .watermark:
            let curStyle = state.selectedAnnotation?.watermarkAttributes?.style ?? state.watermarkStyle
            let curText = state.selectedAnnotation?.watermarkAttributes?.text ?? state.watermarkText
            let curSize = state.selectedAnnotation?.watermarkAttributes?.sizeRatio ?? state.watermarkSizeRatio
            let curRot = state.selectedAnnotation?.watermarkAttributes?.rotationDegrees ?? state.watermarkRotationDegrees
            let curOpacity = state.selectedAnnotation?.opacity ?? state.watermarkOpacity
            let curDensity = state.selectedAnnotation?.watermarkAttributes?.density ?? state.watermarkDensity

            sectionCard(title: "水印设置（Snapzy 样式）") {
                VStack(alignment: .leading, spacing: 10) {
                    markupSettingRow("样式") {
                        HStack(spacing: 4) {
                            ForEach(WatermarkStyle.allCases) { st in
                                let active = curStyle == st
                                Button {
                                    state.setWatermarkStyle(st)
                                } label: {
                                    Text(st.rawValue)
                                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? Color.accentColor : Color.primary)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 24)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    markupSettingRow("文本") {
                        TextField(
                            "输入水印文字",
                            text: Binding(
                                get: { curText },
                                set: { state.setWatermarkText($0, recordUndo: false) }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    }

                    markupColorPickerRow

                    markupSettingRow("大小") {
                        Slider(
                            value: Binding(
                                get: { Double(curSize) },
                                set: { state.setWatermarkSizeRatio(CGFloat($0), recordUndo: false) }
                            ),
                            in: 0.016...0.10,
                            onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
                        )
                        .controlSize(.small)
                        Text("\(Int(round(curSize * 1000)))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }

                    markupSettingRow("旋转") {
                        Slider(
                            value: Binding(
                                get: { curRot },
                                set: { state.setWatermarkRotationDegrees($0, recordUndo: false) }
                            ),
                            in: -90.0...90.0,
                            onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
                        )
                        .controlSize(.small)
                        Text("\(Int(round(curRot)))°")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }

                    markupSettingRow("不透") {
                        Slider(
                            value: Binding(
                                get: { Double(curOpacity) },
                                set: { state.setWatermarkOpacity(CGFloat($0), recordUndo: false) }
                            ),
                            in: 0.05...1.0,
                            onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
                        )
                        .controlSize(.small)
                        Text("\(Int(round(curOpacity * 100)))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }

                    if curStyle == .tiled {
                        markupSettingRow("密度") {
                            Slider(
                                value: Binding(
                                    get: { Double(curDensity) },
                                    set: { state.setWatermarkDensity(CGFloat($0), recordUndo: false) }
                                ),
                                in: 0.4...2.2,
                                onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
                            )
                            .controlSize(.small)
                            Text("\(Int(round(curDensity * 100)))%")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }

                    if state.selectedAnnotation?.watermarkAttributes == nil {
                        Button {
                            state.placeWatermarkOnCurrentPage()
                        } label: {
                            Label("添加水印到画布", systemImage: "seal")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 28)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

        case .spotlight:
            let curDark = state.selectedAnnotation?.spotlightAttributes?.darkness ?? state.spotlightDarkness
            let curCR = state.selectedAnnotation?.spotlightAttributes?.cornerRadiusRatio ?? state.spotlightCornerRadiusRatio

            sectionCard(title: "聚光灯设置（拖拽框选聚焦区）") {
                VStack(alignment: .leading, spacing: 10) {
                    markupSettingRow("暗度") {
                        Slider(
                            value: Binding(
                                get: { Double(curDark) },
                                set: { state.setSpotlightDarkness(CGFloat($0), recordUndo: false) }
                            ),
                            in: 0.15...0.90,
                            onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
                        )
                        .controlSize(.small)
                        Text("\(Int(round(curDark * 100)))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }

                    markupSettingRow("圆角") {
                        Slider(
                            value: Binding(
                                get: { Double(curCR) },
                                set: { state.setSpotlightCornerRadiusRatio(CGFloat($0), recordUndo: false) }
                            ),
                            in: 0.0...0.50,
                            onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
                        )
                        .controlSize(.small)
                        Text("\(Int(round(curCR * 200)))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }

        case .text:
            pdfTextMarkupSectionCard

        case .stepNumber:
            pdfStepNumberSectionCard

        case .insertImage:
            sectionCard(title: "插入图片") {
                markupSettingRow("图像") {
                    Button(action: onRequestInAppInsertPicker) {
                        Label("选择图片插入…", systemImage: "photo.badge.plus")
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .frame(maxWidth: .infinity)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                }
            }

        case .mosaic:
            sectionCard(title: "马赛克类型与颗粒大小") {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
                        ForEach(MosaicStyle.allCases) { style in
                            let active = state.mosaicStyle == style
                            Button {
                                state.mosaicStyle = style
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: style.iconName)
                                        .font(.system(size: 13))
                                    Text(style.title)
                                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                                }
                                .foregroundStyle(active ? Color.accentColor : Color.primary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    markupStrokeWidthRow
                }
            }

        case .eraser:
            sectionCard(title: "橡皮擦设置（仅擦除画笔笔迹）") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        ForEach(EraserMode.allCases) { mode in
                            let active = state.eraserMode == mode
                            Button {
                                state.eraserMode = mode
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: mode.iconName)
                                        .font(.system(size: 12))
                                    Text(mode.rawValue)
                                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                                }
                                .foregroundStyle(active ? Color.accentColor : Color.primary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    markupSettingRow("大小") {
                        HoverHighlightDotButton(dotSize: 5, helpText: "减小橡皮擦") {
                            state.stepEraserWidth(delta: -0.002)
                        }
                        Slider(
                            value: Binding(
                                get: { state.eraserWidthRatio },
                                set: { state.setEraserWidth($0) }
                            ),
                            in: 0.003...0.030
                        )
                        .controlSize(.small)
                        HoverHighlightDotButton(dotSize: 10, helpText: "增大橡皮擦") {
                            state.stepEraserWidth(delta: 0.002)
                        }
                    }
                }
            }

        case .select, .crop:
            sectionCard(title: "提示") {
                Text("点击画布中的标注或图片即可选中与拖拽；双击文本框可再次编辑，点击空白处取消选中，按 Delete 删除。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func markupFontPickerDropdown(
        currentFontName: String,
        onSelect: @escaping (String) -> Void
    ) -> some View {
        HoverDropdownControl {
            HStack(spacing: 4) {
                Text(currentFontName)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
        } popoverContent: { close in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(AppViewModel.availableSystemFonts, id: \.self) { family in
                        let selected = currentFontName == family
                        Button {
                            onSelect(family)
                            close()
                        } label: {
                            HStack {
                                Text(family)
                                    .font(.custom(family, size: 12.5))
                                    .lineLimit(1)
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
            .frame(width: 220, height: 260)
        }
    }

    private var pdfStepNumberSectionCard: some View {
        let activeStyle = state.selectedAnnotation?.stepNumberAttributes?.style ?? state.stepNumberStyle
        let activeColor = state.selectedAnnotation?.color ?? state.annotationColor
        let activeFont = state.selectedAnnotation?.stepNumberAttributes?.fontName ?? state.stepNumberFontName
        let activeSize = state.selectedAnnotation?.stepNumberAttributes?.sizeRatio ?? state.stepNumberSizeRatio
        let displayNum = state.pendingManualStepNumber ?? state.nextStepNumber

        return sectionCard(title: "序号样式与大小") {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    markupSettingRow("类型") {
                        HStack(spacing: 4) {
                            ForEach(StepNumberStyle.allCases, id: \.rawValue) { style in
                                let isSelected = activeStyle == style
                                let isExpanded = expandedStepStyle == style
                                HStack(spacing: 1) {
                                    Button {
                                        state.selectStepNumberTool(style: style)
                                    } label: {
                                        StepNumberBadgePreview(
                                            number: isSelected ? displayNum : 1,
                                            style: style,
                                            rgbaColor: activeColor,
                                            fontName: activeFont,
                                            size: 18
                                        )
                                        .frame(width: 24, height: 24)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("\(style.title)（点击后连续点击页面递增添加）")

                                    Button {
                                        lastExpandedStepStyle = style
                                        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                            expandedStepStyle = isExpanded ? nil : style
                                            if !isExpanded {
                                                state.selectStepNumberTool(style: style)
                                            }
                                        }
                                    } label: {
                                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundStyle(isExpanded ? Color.accentColor : .secondary)
                                            .frame(width: 14, height: 24)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("展开单独添加\(style.title)")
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
                            Spacer(minLength: 0)
                        }
                    }

                    let isPanelExpanded = expandedStepStyle != nil
                    let displayStyle = expandedStepStyle ?? lastExpandedStepStyle
                    let generatedNumbers: [Int] = {
                        let trimmed = stepNumberSeedInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let seed = Int(trimmed), seed >= 0 {
                            let start = max(0, seed - 6)
                            return Array(start...(start + 11))
                        }
                        return Array(0...10)
                    }()

                    AccordionRevealLayout(progress: isPanelExpanded ? 1 : 0) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "number")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                TextField("输入数字 (如 211 生成 205–216)", text: $stepNumberSeedInput)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .focused($isStepSeedFocused)
                                if !stepNumberSeedInput.isEmpty {
                                    Button {
                                        stepNumberSeedInput = ""
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))

                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                                ForEach(generatedNumbers, id: \.self) { num in
                                    let isPicked = activeStyle == displayStyle && state.pendingManualStepNumber == num
                                    Button {
                                        state.selectStepNumberTool(style: displayStyle, specificNumber: num)
                                    } label: {
                                        StepNumberBadgePreview(
                                            number: num,
                                            style: displayStyle,
                                            rgbaColor: activeColor,
                                            fontName: activeFont,
                                            size: 22,
                                            expandsWidthForWideText: true
                                        )
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 30)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(isPicked ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .strokeBorder(isPicked ? Color.accentColor : Color.clear, lineWidth: 1.2)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.04)))
                        .padding(.top, 8)
                    }
                    .opacity(isPanelExpanded ? 1 : 0)
                    .clipped()
                    .allowsHitTesting(isPanelExpanded)
                }

                markupSettingRow("字体") {
                    markupFontPickerDropdown(currentFontName: activeFont) { family in
                        state.setStepNumberFontName(family)
                    }
                }

                markupColorPickerRow

                markupSettingRow("大小") {
                    let currentDisplaySize = activeSize * 1000.0
                    let presets = AppViewModel.commonFontSizes.filter { $0 >= 14 && $0 <= 80 }
                    HStack(spacing: 5) {
                        HoverDropdownControl {
                            HStack(spacing: 4) {
                                Text("\(Int(round(currentDisplaySize)))")
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                        } popoverContent: { close in
                            VStack(spacing: 2) {
                                ForEach(presets, id: \.self) { sz in
                                    Button {
                                        state.setStepNumberSizeRatio(sz / 1000.0)
                                        close()
                                    } label: {
                                        HStack {
                                            Text("\(Int(sz))")
                                                .font(.system(size: 12, design: .monospaced))
                                            Spacer()
                                            if Int(round(currentDisplaySize)) == Int(sz) {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 10, weight: .bold))
                                                    .foregroundStyle(Color.accentColor)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(8)
                            .frame(width: 96)
                        }

                        Button {
                            state.stepStepNumberSizeRatio(delta: -0.002)
                        } label: {
                            Text("A-")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 28, height: 26)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                        .help("减小序号大小")

                        Button {
                            state.stepStepNumberSizeRatio(delta: 0.002)
                        } label: {
                            Text("A+")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 28, height: 26)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                        .help("增大序号大小")

                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private var pdfTextMarkupSectionCard: some View {
        let currentFontName = state.selectedAnnotation?.textAttributes?.fontName ?? state.textFontName
        let currentFontSize = state.selectedAnnotation?.textAttributes?.fontSize ?? state.textFontSize
        let currentBold = state.selectedAnnotation?.textAttributes?.isBold ?? state.textIsBold
        let currentItalic = state.selectedAnnotation?.textAttributes?.isItalic ?? state.textIsItalic
        let flags = state.activeRichStyleFlags()

        return sectionCard(title: "文本排版样式") {
            VStack(alignment: .leading, spacing: 9) {
                markupColorPickerRow

                markupSettingRow("字体") {
                    markupFontPickerDropdown(currentFontName: currentFontName) { family in
                        state.setTextFontName(family)
                    }
                }

                markupSettingRow("字号") {
                    HStack(spacing: 5) {
                        HoverDropdownControl {
                            HStack(spacing: 4) {
                                Text("\(Int(round(currentFontSize)))")
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                        } popoverContent: { close in
                            VStack(spacing: 2) {
                                ForEach(AppViewModel.commonFontSizes, id: \.self) { sz in
                                    Button {
                                        state.setTextFontSize(sz)
                                        close()
                                    } label: {
                                        HStack {
                                            Text("\(Int(sz))")
                                                .font(.system(size: 12, design: .monospaced))
                                            Spacer()
                                            if Int(round(currentFontSize)) == Int(sz) {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 10, weight: .bold))
                                                    .foregroundStyle(Color.accentColor)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(8)
                            .frame(width: 96)
                        }

                        Button {
                            state.stepTextFontSize(delta: -2)
                        } label: {
                            Text("A-")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 28, height: 26)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                        .help("减小字号")

                        Button {
                            state.stepTextFontSize(delta: 2)
                        } label: {
                            Text("A+")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 28, height: 26)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                        .help("增大字号")

                        Spacer(minLength: 0)
                    }
                }

                // 加粗 / 斜体 / 下划线 / 删除线 / 上标 / 下标（与高级编辑 100% 一致）
                markupSettingRow("样式") {
                    HStack(spacing: 4) {
                        richStyleButton(isActive: flags.bold, help: "加粗（可仅选中部分文字）") {
                            state.applyRichTextFormatAction(.bold)
                        } label: {
                            Image(systemName: "bold").font(.system(size: 11.5, weight: .semibold))
                        }
                        richStyleButton(isActive: flags.italic, help: "斜体（可仅选中部分文字）") {
                            state.applyRichTextFormatAction(.italic)
                        } label: {
                            Image(systemName: "italic").font(.system(size: 11.5, weight: .semibold))
                        }
                        richStyleButton(isActive: flags.underline, help: "下划线（可仅选中部分文字）") {
                            state.applyRichTextFormatAction(.underline)
                        } label: {
                            Image(systemName: "underline").font(.system(size: 11.5, weight: .semibold))
                        }
                        richStyleButton(isActive: flags.strikethrough, help: "删除线（可仅选中部分文字）") {
                            state.applyRichTextFormatAction(.strikethrough)
                        } label: {
                            Image(systemName: "strikethrough").font(.system(size: 11.5, weight: .semibold))
                        }
                        richStyleButton(isActive: flags.script == .superscript, help: "上角标（选中字母或数字可设为上标）") {
                            state.applyRichTextFormatAction(.superscript)
                        } label: {
                            Text("x²").font(.system(size: 11.5, weight: .semibold))
                        }
                        richStyleButton(isActive: flags.script == .subscriptText, help: "下角标（选中字母或数字可设为下标）") {
                            state.applyRichTextFormatAction(.subscriptText)
                        } label: {
                            Text("x₂").font(.system(size: 11.5, weight: .semibold))
                        }
                    }
                }

                Divider().opacity(0.32)

                markupSettingRow("内容") {
                    if state.hasActiveSyncedText {
                        RichSyncTextEditor(
                            text: Binding(
                                get: { state.syncedTextContent },
                                set: { state.updateSyncedText(content: $0, spans: state.syncedTextSpans, recordUndo: false) }
                            ),
                            spans: Binding(
                                get: { state.syncedTextSpans },
                                set: { state.updateSyncedText(content: state.syncedTextContent, spans: $0, recordUndo: false) }
                            ),
                            selectionRange: $state.activeTextSelectionRange,
                            familyName: currentFontName,
                            baseBold: currentBold,
                            baseItalic: currentItalic,
                            onSyncContentAndSpans: { newText, newSpans in
                                state.updateSyncedText(content: newText, spans: newSpans, recordUndo: false)
                            },
                            onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: 68)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.055))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8)
                                )
                        )
                    } else {
                        Text("点击画布新建文本或选中已有文本框后，可在此同步编辑并框选局部设上下角标")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))
                            )
                    }
                }
            }
        }
    }

    private func richStyleButton<Label: View>(
        isActive: Bool,
        help: String,
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) {
            label()
                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                .frame(width: 29, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isActive ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(isActive ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 0.9)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var markupColorPickerRow: some View {
        let activeColor = state.selectedAnnotation?.color ?? state.annotationColor
        let matchesQuickFive = RGBAColor.commonFivePresets.contains { activeColor.isApproximatelyEqual(to: $0.color) }
        return markupSettingRow("颜色") {
            HStack(spacing: 4) {
                ForEach(RGBAColor.commonFivePresets, id: \.name) { preset in
                    let isSelected = activeColor.isApproximatelyEqual(to: preset.color)
                    Button {
                        state.setAnnotationColor(preset.color)
                    } label: {
                        ZStack {
                            if isSelected {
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

                Spacer(minLength: 2)

                HoverDropdownControl {
                    HStack(spacing: 2) {
                        ZStack {
                            Circle()
                                .strokeBorder(
                                    AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center),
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
                } popoverContent: { close in
                    MacNativeColorPopoverContent(
                        activeColor: activeColor,
                        onSelectColor: { color in
                            state.setAnnotationColor(color)
                            close()
                        },
                        onOpenSystemColorPanel: {
                            close()
                            DispatchQueue.main.async {
                                state.openSystemColorPanelForMarkup()
                            }
                        }
                    )
                }
                .help("更多颜色")
            }
        }
    }

    private var markupStrokeWidthRow: some View {
        markupSettingRow("粗细") {
            HoverHighlightDotButton(dotSize: 5, helpText: "减小粗细") {
                state.stepAnnotationLineWidth(delta: -0.0015)
            }
            Slider(
                value: Binding(
                    get: { state.selectedAnnotation?.lineWidthRatio ?? state.annotationLineWidthRatio },
                    set: { state.setAnnotationLineWidth($0) }
                ),
                in: 0.002...0.018,
                onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
            )
            .controlSize(.small)
            HoverHighlightDotButton(dotSize: 10, helpText: "增大粗细") {
                state.stepAnnotationLineWidth(delta: 0.0015)
            }
        }
    }

    private var markupLineStyleRow: some View {
        let currentStyle = state.selectedAnnotation?.lineStyle ?? state.annotationLineStyle
        return markupSettingRow("线型") {
            HStack(spacing: 4) {
                ForEach(AnnotationLineStyle.allCases) { style in
                    let active = currentStyle == style
                    Button {
                        state.setAnnotationLineStyle(style)
                    } label: {
                        LineSamplePreview(style: style, width: 30)
                            .padding(.horizontal, 5)
                            .frame(height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(active ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(style.title)
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - 4. 「裁剪」标签页（与高级编辑完全一致，作用于选中图片）

    @ViewBuilder
    private var cropTabContent: some View {
        if let item = state.selectedImage {
            sectionCard(title: "方向与翻转") {
                HStack(spacing: 6) {
                    cropIconButton(icon: "rotate.left", title: "左转90°") { state.rotateSelectedLeft90() }
                    cropIconButton(icon: "rotate.right", title: "右转90°") { state.rotateSelectedRight90() }
                    cropIconButton(icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", title: "水平翻转") { state.flipSelectedHorizontal() }
                    cropIconButton(icon: "arrow.up.and.down.righttriangle.up.righttriangle.down", title: "垂直翻转") { state.flipSelectedVertical() }
                }
            }

            sectionCard(title: "拉直与透视校正") {
                VStack(spacing: 10) {
                    VStack(spacing: 4) {
                        HStack {
                            Text("拉直角度")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            HStack(spacing: 1) {
                                TextField("0.0", text: $angleInput)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 40)
                                    .focused($isAngleFocused)
                                    .onSubmit {
                                        commitAngleText()
                                        isAngleFocused = false
                                    }
                                    .onChange(of: isAngleFocused) { _, focused in
                                        if !focused { commitAngleText() }
                                    }
                                Text("°")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 6)
                            .frame(height: 22)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
                        }
                        Slider(
                            value: Binding(
                                get: { max(-45, min(45, item.editState.freeRotationDegrees)) },
                                set: { state.setSelectedFreeRotation($0, recordUndo: false) }
                            ),
                            in: -45...45,
                            onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
                        )
                        .controlSize(.mini)
                    }

                    perspectiveSlider(
                        title: "垂直透视",
                        value: item.editState.verticalPerspective,
                        onChange: { state.setSelectedVerticalPerspective($0, recordUndo: false) },
                        onReset: { state.setSelectedVerticalPerspective(0, recordUndo: true) }
                    )

                    perspectiveSlider(
                        title: "水平透视",
                        value: item.editState.horizontalPerspective,
                        onChange: { state.setSelectedHorizontalPerspective($0, recordUndo: false) },
                        onReset: { state.setSelectedHorizontalPerspective(0, recordUndo: true) }
                    )
                }
            }

            sectionCard(title: "宽高比预设（拖动图中白色角点裁剪）") {
                VStack(spacing: 8) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                        ForEach(CropAspectPreset.allCases) { preset in
                            let active = state.cropAspectPreset == preset
                            let label: String = {
                                guard state.isCropAspectPortrait else { return preset.rawValue }
                                switch preset {
                                case .ratio4x3: return "3:4"
                                case .ratio16x9: return "9:16"
                                case .ratio3x2: return "2:3"
                                default: return preset.rawValue
                                }
                            }()
                            Button {
                                state.setCropAspectPreset(preset)
                            } label: {
                                Text(label)
                                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 28)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            state.toggleCropAspectOrientation()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: state.isCropAspectPortrait ? "rectangle.portrait" : "rectangle")
                                    .font(.system(size: 11))
                                Text(state.isCropAspectPortrait ? "纵向" : "横向")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 8) {
                        Button {
                            isAngleFocused = false
                            state.resetSelectedCropAndRotation()
                            angleInput = "0.0"
                        } label: {
                            Text("重置裁剪与角度")
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            state.applyDraftCropToSelectedImage()
                        } label: {
                            Text("应用裁剪")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.accentColor))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            sectionCard(title: "智能抠图") {
                Button {
                    state.toggleRemoveBackgroundSelectedImage()
                } label: {
                    HStack(spacing: 6) {
                        if state.isRemovingBackground {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: item.editState.isBackgroundRemoved ? "arrow.uturn.backward.circle" : "person.and.background.dotted")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(
                            state.isRemovingBackground
                                ? "正在识别主体并移除背景…"
                                : (item.editState.isBackgroundRemoved ? "恢复原始背景" : "移除背景")
                        )
                        .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(item.editState.isBackgroundRemoved ? Color.primary : Color.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(item.editState.isBackgroundRemoved ? Color.primary.opacity(0.10) : Color.accentColor)
                    )
                }
                .buttonStyle(.plain)
                .disabled(state.isRemovingBackground)
            }
        }
    }

    // MARK: - 5. 「页面」标签页（取代原「规格」：页面大小、方向与页边距、压缩体积、DPI 与预估输出体积）

    @ViewBuilder
    private var pageSpecTabContent: some View {
        if let page = state.currentPage {
            let spec = state.compressionSpec

            // 1. 输出规格预估（来自原「规格」标签）
            sectionCard(title: "PDF 输出预估") {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("当前文档")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(state.pages.count) 页 · \(page.sizeSummaryText)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }

                    Divider().opacity(0.32)

                    HStack(spacing: 6) {
                        Text("预估体积")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if state.isEstimatingPDFSize {
                            ProgressView().controlSize(.mini)
                        }
                        if let bytes = state.estimatedPDFByteCount {
                            Text(formattedByteCount(bytes))
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.accentColor)
                            Text("PDF")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.primary.opacity(0.08)))
                        } else {
                            Text("计算中…")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // 2. 页面大小
            sectionCard(title: "页面大小（\(page.sizeSummaryText)）") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(PDFPageSizePreset.allCases) { preset in
                        let active = page.sizePreset == preset
                        Button {
                            state.setCurrentPageSizePreset(preset)
                        } label: {
                            VStack(spacing: 2) {
                                Text(preset.rawValue)
                                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                                Text(preset.subtitle)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.055))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(active ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 3. 方向与页边距
            sectionCard(title: "方向与页边距") {
                VStack(spacing: 10) {
                    if page.sizePreset.supportsOrientationToggle {
                        HStack(spacing: 6) {
                            ForEach(PDFPageOrientation.allCases) { orient in
                                let active = page.orientation == orient
                                Button {
                                    state.setCurrentPageOrientation(orient)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: orient == .portrait ? "rectangle.portrait" : "rectangle")
                                            .font(.system(size: 11))
                                        Text(orient.rawValue)
                                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                    }
                                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 28)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.055))
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(spacing: 4) {
                        HStack {
                            Text("页边距")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(page.marginPt.rounded())) pt")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                        }
                        Slider(
                            value: Binding(
                                get: { Double(page.marginPt) },
                                set: { state.setCurrentPageMargin(CGFloat($0), recordUndo: false) }
                            ),
                            in: 0...72,
                            onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
                        )
                        .controlSize(.mini)

                        HStack(spacing: 5) {
                            ForEach([(0, "无"), (16, "窄"), (28, "标准"), (48, "宽")], id: \.0) { val, name in
                                Button {
                                    state.setCurrentPageMargin(CGFloat(val), recordUndo: true)
                                } label: {
                                    Text(name)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 22)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(abs(page.marginPt - CGFloat(val)) < 1 ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.055))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if state.pages.count > 1 {
                        Button {
                            state.applyCurrentPageSetupToAllPages()
                        } label: {
                            Text("将此纸张与边距应用到全部页面")
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 28)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.075)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 3.5 智能吸附选项（单行三个纯文字开关：居中吸附 / 边缘吸附 / 图片吸附；选中带浅蓝底色，取消无底色）
            sectionCard(title: "智能吸附") {
                HStack(spacing: 4) {
                    snapModeTextButton("居中吸附", isOn: $state.snapToCenter)
                    snapModeTextButton("边缘吸附", isOn: $state.snapToMargins)
                    snapModeTextButton("图片吸附", isOn: $state.snapBetweenImages)
                }
            }

            // 4. 压缩体积与图片清晰度（来自原「规格」标签）
            sectionCard(title: "压缩体积") {
                VStack(alignment: .leading, spacing: 10) {
                    // 嵌入图片分辨率（DPI）
                    VStack(alignment: .leading, spacing: 5) {
                        Text("图片清晰度上限")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            ForEach(PDFImageResolutionOption.allCases) { opt in
                                let active = spec.resolution == opt
                                Button {
                                    state.updateCompressionSpec { $0.resolution = opt }
                                } label: {
                                    Text(opt.rawValue)
                                        .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? Color.accentColor : Color.primary)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 25)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Divider().opacity(0.32)

                    // 按画质压缩 / 按目标体积上限
                    HStack(spacing: 6) {
                        ForEach(ImageCompressionMode.allCases) { mode in
                            let active = spec.compressionMode == mode
                            Button {
                                state.updateCompressionSpec { $0.compressionMode = mode }
                            } label: {
                                Text(mode.rawValue)
                                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 27)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if spec.compressionMode == .quality {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("压缩画质")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int(round(spec.quality * 100)))%")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(spec.hasCustomQuality ? Color.accentColor : Color.primary)
                            }
                            Slider(
                                value: Binding(
                                    get: { spec.quality },
                                    set: { val in
                                        state.updateCompressionSpec {
                                            $0.hasCustomQuality = true
                                            $0.quality = val
                                        }
                                    }
                                ),
                                in: 0.15...1.0,
                                step: 0.02
                            )
                            .controlSize(.small)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text("目标体积上限")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(spec.targetMaxKilobytes >= 1024 ? String(format: "%.1f MB", Double(spec.targetMaxKilobytes) / 1024.0) : "\(spec.targetMaxKilobytes) KB")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Color.accentColor)
                            }
                            Slider(
                                value: Binding(
                                    get: { Double(spec.targetMaxKilobytes) },
                                    set: { val in
                                        state.updateCompressionSpec { $0.targetMaxKilobytes = max(50, Int(val.rounded())) }
                                    }
                                ),
                                in: 50...10240,
                                step: 50
                            )
                            .controlSize(.small)

                            HStack(spacing: 4) {
                                ForEach([200, 500, 1024, 2048, 5120], id: \.self) { kb in
                                    let selected = spec.targetMaxKilobytes == kb
                                    Button {
                                        state.updateCompressionSpec { $0.targetMaxKilobytes = kb }
                                    } label: {
                                        Text(kb >= 1024 ? "\(kb / 1024)M" : "\(kb)K")
                                            .font(.system(size: 10.5, weight: selected ? .semibold : .medium, design: .monospaced))
                                            .foregroundStyle(selected ? Color.accentColor : Color.primary)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 24)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    Divider().opacity(0.32)

                    HStack {
                        Text("移除位置与相机元数据")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.primary)
                        Spacer()
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { spec.stripMetadata },
                                set: { val in state.updateCompressionSpec { $0.stripMetadata = val } }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }

                    if !spec.isDefault {
                        Button {
                            state.resetCompressionSpec()
                        } label: {
                            Label("重置压缩规格", systemImage: "arrow.counterclockwise")
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 28)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func commitAngleText() {
        let trimmed = angleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Double(trimmed) {
            state.setSelectedFreeRotation(parsed, recordUndo: true)
            angleInput = String(format: "%.1f", max(-45, min(45, parsed)))
        } else {
            syncAngleText()
        }
    }

    private func formattedByteCount(_ bytes: Int) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB]
        return f.string(fromByteCount: Int64(max(0, bytes)))
    }

    // MARK: - 通用 UI 卡片组件

    private func noSelectedImagePlaceholder(icon: String, text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    private func snapModeTextButton(_ title: String, isOn: Binding<Bool>) -> some View {
        let active = isOn.wrappedValue
        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                isOn.wrappedValue.toggle()
            }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(active ? Color.accentColor.opacity(0.16) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    private func cropIconButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .medium))
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }

    private func perspectiveSlider(
        title: String,
        value: Double,
        onChange: @escaping (Double) -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.0f", value * 100))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(abs(value) > 0.005 ? Color.accentColor : Color.secondary)
                    .onTapGesture(count: 2, perform: onReset)
            }
            Slider(
                value: Binding(get: { value }, set: onChange),
                in: -1...1,
                onEditingChanged: { state.handleContinuousEditChanged(isEditing: $0) }
            )
            .controlSize(.mini)
        }
    }
}
