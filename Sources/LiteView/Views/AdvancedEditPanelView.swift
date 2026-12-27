import AppKit
import SwiftUI

/// 高级编辑右侧功能区面板：顶部四标签（标注 / 调整 / 滤镜 / 裁剪）+ 完整 Mac 相册风格编辑面板
struct AdvancedEditPanelView: View {
    @ObservedObject var vm: AppViewModel

    @State private var angleInput: String = "0.0"
    @FocusState private var isAngleFieldFocused: Bool
    @State private var expandedStepStyle: StepNumberStyle? = nil
    @State private var lastExpandedStepStyle: StepNumberStyle = .outlinedCircle
    @State private var stepNumberSeedInput: String = ""
    @FocusState private var isStepSeedFocused: Bool

    private enum ResizeSizeField: Hashable {
        case width, height
    }
    @State private var customWidthInput: String = ""
    @State private var customHeightInput: String = ""
    @FocusState private var focusedSizeField: ResizeSizeField?

    private let panelWidth: CGFloat = 296
    private let markupLabelWidth: CGFloat = 32
    private let markupLabelSpacing: CGFloat = 10

    var body: some View {
        panelContainer
            .frame(width: panelWidth)
            .frame(maxHeight: .infinity)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .onAppear {
                angleInput = String(format: "%.1f", vm.editState.freeRotationDegrees)
                vm.refreshAdvancedEditAssetsIfNeeded()
            }
            .onChange(of: vm.editState.freeRotationDegrees) { _, newValue in
                if !isAngleFieldFocused {
                    angleInput = String(format: "%.1f", newValue)
                }
            }
            .onChange(of: vm.activeAdvancedTab) { _, _ in
                expandedStepStyle = nil
                isStepSeedFocused = false
                isAngleFieldFocused = false
                focusedSizeField = nil
            }
            .onChange(of: vm.activeAnnotationTool) { _, _ in
                if vm.activeAnnotationTool != .stepNumber {
                    expandedStepStyle = nil
                    isStepSeedFocused = false
                }
            }
            .onChange(of: vm.selectedAnnotationID) { _, _ in
                isStepSeedFocused = false
            }
    }

    private var panelContainer: some View {
        VStack(spacing: 0) {
            // 1. 顶部四个主功能标签：标注、调整、滤镜、裁剪（无图标，仅纯文字并放大字号）
            tabHeaderRow
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .padding(.bottom, 8)

            Divider()
                .opacity(0.35)

            // 2. 当前功能标签内容区（不再显示复制图像 / 导出副本底部栏）
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 10) {
                    switch vm.activeAdvancedTab {
                    case .markup:
                        markupTabContent
                    case .adjust:
                        adjustTabContent
                    case .filter:
                        filterTabContent
                    case .crop:
                        cropTabContent
                    case .resize:
                        resizeSpecTabContent
                    }
                }
                .padding(12)
            }
        }
    }

    // MARK: - 1. 顶部五标签切换栏（纯文字样式：标注 / 调整 / 滤镜 / 裁剪 / 规格）

    private var tabHeaderRow: some View {
        HStack(spacing: 2) {
            ForEach(AdvancedEditTab.allCases) { tab in
                let isActive = vm.activeAdvancedTab == tab
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        vm.selectAdvancedTab(tab)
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
    }

    // MARK: - 2. 「标注」标签（每行 4 个工具，底部一行左到右依次：文本 / 序号 / 插入图片 / 马赛克）

    private let markupRowOne: [AnnotationTool] = [.select, .arrow, .doubleArrow, .line]
    private let markupRowTwo: [AnnotationTool] = [.curve, .triangle, .rectangle, .circle]
    private let markupRowThree: [AnnotationTool] = [.ellipse, .star, .watermark, .spotlight]
    private let markupRowFour: [AnnotationTool] = [.pen, .eraser]
    private let markupRowFive: [AnnotationTool] = [.text, .stepNumber, .insertImage, .mosaic]

    private var effectiveMarkupTool: AnnotationTool {
        if vm.editingTextNormalizedOrigin != nil {
            return .text
        }
        if let selected = vm.selectedAnnotation {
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
        return vm.activeAnnotationTool == .crop ? .arrow : vm.activeAnnotationTool
    }

    private var markupTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 全部标注工具：星形右边依次为 水印 / 聚光灯；画笔和橡皮位于上方；最底一行依次：文本 / 序号 / 插入图片 / 马赛克
            sectionCard(title: "标注工具") {
                VStack(alignment: .leading, spacing: 5) {
                    toolFourColumnRow(tools: markupRowOne)
                    toolFourColumnRow(tools: markupRowTwo)
                    toolFourColumnRow(tools: markupRowThree)
                    toolFourColumnRow(tools: markupRowFour)
                    Divider()
                        .opacity(0.28)
                        .padding(.vertical, 1)
                    toolFourColumnRow(tools: markupRowFive)
                }
            }

            markupSettingsSection
        }
    }

    private func toolFourColumnRow(tools: [AnnotationTool]) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<4, id: \.self) { index in
                if index < tools.count {
                    let tool = tools[index]
                    let isActive = vm.activeAnnotationTool == tool
                    Button {
                        vm.selectAnnotationTool(tool)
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
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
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
    private var markupSettingsSection: some View {
        switch effectiveMarkupTool {
        case .arrow, .doubleArrow, .line, .curve, .pen, .pencil:
            sectionCard(title: "线条与画笔样式") {
                VStack(alignment: .leading, spacing: 10) {
                    markupColorRow
                    markupStrokeWidthRow
                    markupLineStyleRow
                }
            }

        case .triangle, .rectangle, .circle, .ellipse, .star:
            sectionCard(title: "图形样式") {
                VStack(alignment: .leading, spacing: 10) {
                    markupColorRow
                    markupStrokeWidthRow
                    markupLineStyleRow
                    Divider().opacity(0.35)
                    markupSettingRow("填充") {
                        Toggle(
                            "填充图形",
                            isOn: Binding(
                                get: { vm.selectedAnnotation?.isShapeFilled ?? vm.annotationFillShape },
                                set: { vm.setAnnotationFillShape($0) }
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
                                get: { vm.selectedAnnotation?.opacity ?? vm.annotationOpacity },
                                set: { vm.setAnnotationOpacity($0) }
                            ),
                            in: 0.1...1.0,
                            onEditingChanged: { editing in
                                vm.handleContinuousEditChanged(isEditing: editing)
                            }
                        )
                        .controlSize(.small)
                        Text("\(Int(round((vm.selectedAnnotation?.opacity ?? vm.annotationOpacity) * 100)))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }

                    if effectiveMarkupTool == .rectangle {
                        let radiusVal: CGFloat = {
                            if let sel = vm.selectedAnnotation, case .rectangle = sel.kind {
                                return sel.cornerRadiusRatio
                            }
                            return vm.rectangleCornerRadiusRatio
                        }()
                        markupSettingRow("圆角") {
                            Slider(
                                value: Binding(
                                    get: { Double(radiusVal) },
                                    set: { vm.setRectangleCornerRadiusRatio(CGFloat($0), recordUndo: false) }
                                ),
                                in: 0.0...0.5,
                                onEditingChanged: { editing in
                                    vm.handleContinuousEditChanged(isEditing: editing)
                                }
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
            let curStyle = vm.selectedAnnotation?.watermarkAttributes?.style ?? vm.watermarkStyle
            let curText = vm.selectedAnnotation?.watermarkAttributes?.text ?? vm.watermarkText
            let curSize = vm.selectedAnnotation?.watermarkAttributes?.sizeRatio ?? vm.watermarkSizeRatio
            let curRot: Double = {
                if let sel = vm.selectedAnnotation, let wm = sel.watermarkAttributes {
                    return wm.style == .single ? (sel.rotationDegrees + wm.rotationDegrees) : wm.rotationDegrees
                }
                return vm.watermarkRotationDegrees
            }()
            let curOpacity = vm.selectedAnnotation?.opacity ?? vm.watermarkOpacity
            let curDensity = vm.selectedAnnotation?.watermarkAttributes?.density ?? vm.watermarkDensity

            sectionCard(title: "水印设置（Snapzy 样式）") {
                VStack(alignment: .leading, spacing: 10) {
                    markupSettingRow("样式") {
                        HStack(spacing: 4) {
                            ForEach(WatermarkStyle.allCases) { st in
                                let active = curStyle == st
                                Button {
                                    vm.setWatermarkStyle(st)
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
                                set: { vm.setWatermarkText($0, recordUndo: false) }
                            ),
                            onEditingChanged: { editing in
                                vm.handleContinuousEditChanged(isEditing: editing)
                            }
                        )
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    }

                    markupColorRow

                    markupSettingRow("大小") {
                        Slider(
                            value: Binding(
                                get: { Double(curSize) },
                                set: { vm.setWatermarkSizeRatio(CGFloat($0), recordUndo: false) }
                            ),
                            in: 0.016...0.10,
                            onEditingChanged: { editing in
                                vm.handleContinuousEditChanged(isEditing: editing)
                            }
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
                                get: { min(max(curRot, -90.0), 90.0) },
                                set: { vm.setWatermarkRotationDegrees($0, recordUndo: false) }
                            ),
                            in: -90.0...90.0,
                            onEditingChanged: { editing in
                                vm.handleContinuousEditChanged(isEditing: editing)
                            }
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
                                set: { vm.setWatermarkOpacity(CGFloat($0), recordUndo: false) }
                            ),
                            in: 0.05...1.0,
                            onEditingChanged: { editing in
                                vm.handleContinuousEditChanged(isEditing: editing)
                            }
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
                                    set: { vm.setWatermarkDensity(CGFloat($0), recordUndo: false) }
                                ),
                                in: 0.4...2.2,
                                onEditingChanged: { editing in
                                    vm.handleContinuousEditChanged(isEditing: editing)
                                }
                            )
                            .controlSize(.small)
                            Text("\(Int(round(curDensity * 100)))%")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }

                    if vm.selectedAnnotation?.watermarkAttributes == nil {
                        Button {
                            vm.addWatermarkFromPanel()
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
            let curDark = vm.selectedAnnotation?.spotlightAttributes?.darkness ?? vm.spotlightDarkness
            let curCR = vm.selectedAnnotation?.spotlightAttributes?.cornerRadiusRatio ?? vm.spotlightCornerRadiusRatio

            sectionCard(title: "聚光灯设置（拖拽框选聚焦区）") {
                VStack(alignment: .leading, spacing: 10) {
                    markupSettingRow("暗度") {
                        Slider(
                            value: Binding(
                                get: { Double(curDark) },
                                set: { vm.setSpotlightDarkness(CGFloat($0), recordUndo: false) }
                            ),
                            in: 0.15...0.90,
                            onEditingChanged: { editing in
                                vm.handleContinuousEditChanged(isEditing: editing)
                            }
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
                                set: { vm.setSpotlightCornerRadiusRatio(CGFloat($0), recordUndo: false) }
                            ),
                            in: 0.0...0.50,
                            onEditingChanged: { editing in
                                vm.handleContinuousEditChanged(isEditing: editing)
                            }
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
            textMarkupSectionCard

        case .stepNumber:
            stepNumberSectionCard

        case .insertImage:
            sectionCard(title: "插入图片贴图") {
                VStack(alignment: .leading, spacing: 10) {
                    markupSettingRow("图像") {
                        Button {
                            vm.promptInsertImageOverlay()
                        } label: {
                            Label("选择本地图片插入…", systemImage: "photo.badge.plus")
                                .font(.system(size: 11.5, weight: .medium))
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                    }

                    markupSettingRow("透明") {
                        Slider(
                            value: Binding(
                                get: { vm.selectedAnnotation?.opacity ?? vm.annotationOpacity },
                                set: { vm.setAnnotationOpacity($0) }
                            ),
                            in: 0.1...1.0,
                            onEditingChanged: { editing in
                                vm.handleContinuousEditChanged(isEditing: editing)
                            }
                        )
                        .controlSize(.small)
                        Text("\(Int(round((vm.selectedAnnotation?.opacity ?? vm.annotationOpacity) * 100)))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }

        case .mosaic:
            sectionCard(title: "马赛克类型与颗粒大小") {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
                        ForEach(MosaicStyle.allCases) { style in
                            let active = vm.mosaicStyle == style
                            Button {
                                vm.mosaicStyle = style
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
                    markupSettingRow("颗粒") {
                        Slider(
                            value: Binding(
                                get: { Double(vm.mosaicPixelScaleRatio) },
                                set: { vm.mosaicPixelScaleRatio = CGFloat($0) }
                            ),
                            in: 0.008...0.060
                        )
                        .controlSize(.small)
                        Text("\(Int(round(vm.mosaicPixelScaleRatio * 1000)))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }

        case .eraser:
            sectionCard(title: "橡皮擦设置（仅擦除画笔笔迹）") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        ForEach(EraserMode.allCases) { mode in
                            let active = vm.eraserMode == mode
                            Button {
                                vm.eraserMode = mode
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
                            vm.stepEraserWidth(delta: -0.002)
                        }
                        Slider(
                            value: Binding(
                                get: { vm.eraserWidthRatio },
                                set: { vm.setEraserWidth($0) }
                            ),
                            in: 0.003...0.030
                        )
                        .controlSize(.small)
                        HoverHighlightDotButton(dotSize: 10, helpText: "增大橡皮擦") {
                            vm.stepEraserWidth(delta: 0.002)
                        }
                    }
                }
            }

        case .select, .crop:
            sectionCard(title: "提示") {
                Text("在画布上点击线条、图形或文本框的边界框限即可选中，也可按 Delete 删除。")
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

    private var stepNumberSectionCard: some View {
        let activeStyle = vm.selectedAnnotation?.stepNumberAttributes?.style ?? vm.activeStepStyle
        let activeColor = vm.selectedAnnotation?.color ?? vm.annotationColor
        let activeFont = vm.selectedAnnotation?.stepNumberAttributes?.fontName ?? vm.stepNumberFontName
        let activeSize = vm.selectedAnnotation?.stepNumberAttributes?.sizeRatio ?? vm.stepNumberSizeRatio
        let displayNum = vm.pendingManualStepNumber ?? vm.nextStepNumber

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
                                        vm.selectStepNumberTool(style: style)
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
                                    .help("\(style.title)（点击后连续点击图片递增添加）")

                                    Button {
                                        lastExpandedStepStyle = style
                                        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                            expandedStepStyle = isExpanded ? nil : style
                                            if !isExpanded {
                                                vm.selectStepNumberTool(style: style)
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
                        if let rawSeed = Int(trimmed), rawSeed >= 0 {
                            let seed = min(rawSeed, 9999)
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
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )

                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                                ForEach(generatedNumbers, id: \.self) { num in
                                    let isPicked = activeStyle == displayStyle && vm.pendingManualStepNumber == num
                                    Button {
                                        vm.selectStepNumberTool(style: displayStyle, specificNumber: num)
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
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                        )
                        .padding(.top, 8)
                    }
                    .opacity(isPanelExpanded ? 1 : 0)
                    .clipped()
                    .allowsHitTesting(isPanelExpanded)
                }

                markupSettingRow("字体") {
                    markupFontPickerDropdown(currentFontName: activeFont) { family in
                        vm.setStepNumberFontName(family)
                    }
                }

                markupColorRow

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
                                        vm.setStepNumberSizeRatio(sz / 1000.0, recordUndo: true)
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
                            vm.stepStepNumberSizeRatio(delta: -0.002)
                        } label: {
                            Text("A-")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 28, height: 26)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                        .help("减小序号大小")

                        Button {
                            vm.stepStepNumberSizeRatio(delta: 0.002)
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

    private var textMarkupSectionCard: some View {
        let currentFontName = vm.selectedAnnotation?.textAttributes?.fontName ?? vm.textFontName
        let currentFontSize = vm.selectedAnnotation?.textAttributes?.fontSize ?? vm.textFontSize
        let currentBold = vm.selectedAnnotation?.textAttributes?.isBold ?? vm.textIsBold
        let currentItalic = vm.selectedAnnotation?.textAttributes?.isItalic ?? vm.textIsItalic
        let flags = vm.activeRichStyleFlags()

        return sectionCard(title: "文本排版样式") {
            VStack(alignment: .leading, spacing: 9) {
                markupColorRow

                markupSettingRow("字体") {
                    markupFontPickerDropdown(currentFontName: currentFontName) { family in
                        vm.setTextFontName(family)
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
                                        vm.setTextFontSize(sz)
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
                            vm.stepTextFontSize(delta: -2)
                        } label: {
                            Text("A-")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 28, height: 26)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                        .help("减小字号")

                        Button {
                            vm.stepTextFontSize(delta: 2)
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

                // 加粗 / 斜体 / 下划线 / 删除线 / 上标 / 下标 同一行排列，与左侧“颜色/字体”等标签间距完全对齐
                markupSettingRow("样式") {
                    HStack(spacing: 4) {
                        richStyleButton(
                            isActive: flags.bold,
                            help: "加粗（可仅选中部分文字）"
                        ) {
                            vm.applyRichTextFormatAction(.bold)
                        } label: {
                            Image(systemName: "bold")
                                .font(.system(size: 11.5, weight: .semibold))
                        }

                        richStyleButton(
                            isActive: flags.italic,
                            help: "斜体（可仅选中部分文字）"
                        ) {
                            vm.applyRichTextFormatAction(.italic)
                        } label: {
                            Image(systemName: "italic")
                                .font(.system(size: 11.5, weight: .semibold))
                        }

                        richStyleButton(
                            isActive: flags.underline,
                            help: "下划线（可仅选中部分文字）"
                        ) {
                            vm.applyRichTextFormatAction(.underline)
                        } label: {
                            Image(systemName: "underline")
                                .font(.system(size: 11.5, weight: .semibold))
                        }

                        richStyleButton(
                            isActive: flags.strikethrough,
                            help: "删除线（可仅选中部分文字）"
                        ) {
                            vm.applyRichTextFormatAction(.strikethrough)
                        } label: {
                            Image(systemName: "strikethrough")
                                .font(.system(size: 11.5, weight: .semibold))
                        }

                        richStyleButton(
                            isActive: flags.script == .superscript,
                            help: "上角标（选中字母或数字可设为上标）"
                        ) {
                            vm.applyRichTextFormatAction(.superscript)
                        } label: {
                            Text("x²")
                                .font(.system(size: 11.5, weight: .semibold))
                        }

                        richStyleButton(
                            isActive: flags.script == .subscriptText,
                            help: "下角标（选中字母或数字可设为下标）"
                        ) {
                            vm.applyRichTextFormatAction(.subscriptText)
                        } label: {
                            Text("x₂")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                    }
                }

                Divider().opacity(0.32)

                // 与画布实时双向同步的文本框，支持光标框选局部文字设置下划线/删除线/上下角标
                markupSettingRow("内容") {
                    if vm.hasActiveSyncedText {
                        RichSyncTextEditor(
                            text: Binding(
                                get: { vm.syncedTextContent },
                                set: { vm.updateSyncedText(content: $0, spans: vm.syncedTextSpans, recordUndo: false) }
                            ),
                            spans: Binding(
                                get: { vm.syncedTextSpans },
                                set: { vm.updateSyncedText(content: vm.syncedTextContent, spans: $0, recordUndo: false) }
                            ),
                            selectionRange: $vm.activeTextSelectionRange,
                            familyName: currentFontName,
                            baseBold: currentBold,
                            baseItalic: currentItalic,
                            onSyncContentAndSpans: { newText, newSpans in
                                vm.updateSyncedText(content: newText, spans: newSpans, recordUndo: false)
                            },
                            onEditingChanged: { editing in
                                vm.handleContinuousEditChanged(isEditing: editing)
                            }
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

    private var markupColorRow: some View {
        let activeColor = vm.selectedAnnotation?.color ?? vm.annotationColor
        let matchesQuickFive = RGBAColor.commonFivePresets.contains { activeColor.isApproximatelyEqual(to: $0.color) }
        return markupSettingRow("颜色") {
            HStack(spacing: 4) {
                ForEach(RGBAColor.commonFivePresets, id: \.name) { preset in
                    let isSelected = activeColor.isApproximatelyEqual(to: preset.color)
                    Button {
                        vm.setAnnotationColor(preset.color)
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
                            vm.setAnnotationColor(color)
                            close()
                        },
                        onOpenSystemColorPanel: {
                            close()
                            DispatchQueue.main.async {
                                vm.openSystemColorPanel()
                            }
                        }
                    )
                }
            }
        }
    }

    private var markupStrokeWidthRow: some View {
        markupSettingRow("粗细") {
            HoverHighlightDotButton(dotSize: 5, helpText: "减小粗细") {
                vm.stepAnnotationLineWidth(delta: -0.0015)
            }
            Slider(
                value: Binding(
                    get: { vm.selectedAnnotation?.lineWidthRatio ?? vm.annotationLineWidthRatio },
                    set: { vm.setAnnotationLineWidth($0) }
                ),
                in: 0.002...0.018,
                onEditingChanged: { editing in
                    vm.handleContinuousEditChanged(isEditing: editing)
                }
            )
            .controlSize(.small)
            HoverHighlightDotButton(dotSize: 10, helpText: "增大粗细") {
                vm.stepAnnotationLineWidth(delta: 0.0015)
            }
        }
    }

    private var markupLineStyleRow: some View {
        let currentStyle = vm.selectedAnnotation?.lineStyle ?? vm.annotationLineStyle
        return markupSettingRow("线型") {
            HStack(spacing: 4) {
                ForEach(AnnotationLineStyle.allCases) { style in
                    let active = currentStyle == style
                    Button {
                        vm.setAnnotationLineStyle(style)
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

    // MARK: - 3. 「调整」与「滤镜」标签（共享视图，图像与视频编辑复用）

    private var adjustTabContent: some View {
        PictureAdjustmentsEditorView(host: vm)
    }

    private var filterTabContent: some View {
        PictureFiltersEditorView(host: vm)
    }

    // MARK: - 5. 「裁剪」标签（完整 Mac 相册旋转、拉直、透视校正、比例与裁剪控制）

    private var cropTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionCard(title: "方向与翻转") {
                HStack(spacing: 6) {
                    cropIconButton(icon: "rotate.left", title: "左转90°") { vm.rotateLeft90() }
                    cropIconButton(icon: "rotate.right", title: "右转90°") { vm.rotateRight90() }
                    cropIconButton(icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", title: "水平翻转") { vm.flipHorizontal() }
                    cropIconButton(icon: "arrow.up.and.down.righttriangle.up.righttriangle.down", title: "垂直翻转") { vm.flipVertical() }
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
                                    .focused($isAngleFieldFocused)
                                    .onSubmit {
                                        commitAngleInput()
                                        isAngleFieldFocused = false
                                    }
                                    .onChange(of: isAngleFieldFocused) { _, focused in
                                        if !focused {
                                            commitAngleInput()
                                        }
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
                                get: { max(-45, min(45, vm.editState.freeRotationDegrees)) },
                                set: { vm.setFreeRotationDegrees($0, recordUndo: false) }
                            ),
                            in: -45.0...45.0,
                            onEditingChanged: { editing in
                                vm.handleContinuousEditChanged(isEditing: editing)
                            }
                        )
                        .controlSize(.mini)
                    }

                    perspectiveSliderRow(
                        title: "垂直透视",
                        value: vm.editState.verticalPerspective,
                        onChange: { vm.setVerticalPerspective($0, recordUndo: false) },
                        onReset: { vm.setVerticalPerspective(0, recordUndo: true) }
                    )

                    perspectiveSliderRow(
                        title: "水平透视",
                        value: vm.editState.horizontalPerspective,
                        onChange: { vm.setHorizontalPerspective($0, recordUndo: false) },
                        onReset: { vm.setHorizontalPerspective(0, recordUndo: true) }
                    )
                }
            }

            sectionCard(title: "宽高比预设（画布拖拽四角/边线裁剪）") {
                VStack(spacing: 8) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                        ForEach(CropAspectPreset.allCases) { preset in
                            let active = vm.cropAspectPreset == preset
                            let displayLabel: String = {
                                guard vm.isCropAspectPortrait else { return preset.rawValue }
                                switch preset {
                                case .ratio4x3: return "3:4"
                                case .ratio16x9: return "9:16"
                                case .ratio3x2: return "2:3"
                                default: return preset.rawValue
                                }
                            }()
                            Button {
                                vm.setCropAspectPreset(preset)
                            } label: {
                                Text(displayLabel)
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
                            vm.toggleCropAspectOrientation()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: vm.isCropAspectPortrait ? "rectangle.portrait" : "rectangle")
                                    .font(.system(size: 11))
                                Text(vm.isCropAspectPortrait ? "纵向" : "横向")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                        .help("切换横向/纵向比例")
                    }

                    HStack(spacing: 8) {
                        Button {
                            isAngleFieldFocused = false
                            vm.resetCropAndRotation()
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
                            commitAngleInput()
                            isAngleFieldFocused = false
                            vm.applyDraftCrop()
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
                    vm.toggleRemoveBackground()
                } label: {
                    HStack(spacing: 6) {
                        if vm.isRemovingBackground {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: vm.editState.isBackgroundRemoved ? "arrow.uturn.backward.circle" : "person.and.background.dotted")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(
                            vm.isRemovingBackground
                                ? "正在识别主体并移除背景…"
                                : (vm.editState.isBackgroundRemoved ? "恢复原始背景" : "移除背景")
                        )
                        .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(vm.editState.isBackgroundRemoved ? Color.primary : Color.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(vm.editState.isBackgroundRemoved ? Color.primary.opacity(0.10) : Color.accentColor)
                    )
                }
                .buttonStyle(.plain)
                .disabled(vm.isRemovingBackground || !vm.hasImage)
                .help(vm.editState.isBackgroundRemoved ? "恢复图片的原始背景" : "一键抠除图片背景，保留前景主体")
            }
        }
    }

    private func cropIconButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .medium))
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func perspectiveSliderRow(
        title: String,
        value: Double,
        onChange: @escaping (Double) -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        let isModified = abs(value) > 0.002
        return VStack(spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5, weight: isModified ? .semibold : .regular))
                    .foregroundStyle(isModified ? Color.primary : Color.secondary)
                    .onTapGesture(count: 2) { onReset() }
                    .help("双击归零")
                Spacer()
                Text(isModified ? String(format: "%+.0f", value * 100) : "0")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(isModified ? Color.accentColor : Color.secondary)
            }
            Slider(
                value: Binding(get: { value }, set: { onChange($0) }),
                in: -1.0...1.0,
                onEditingChanged: { editing in
                    vm.handleContinuousEditChanged(isEditing: editing)
                }
            )
            .controlSize(.mini)
        }
    }

    // MARK: - 6. 「规格」标签页：像素扩缩、超清增强、格式转换与体积压缩

    private var resizeSpecTabContent: some View {
        let baseW = max(1, vm.renderedBaseCGImage?.width ?? Int(vm.sourceCIImage?.extent.width.rounded() ?? 1))
        let baseH = max(1, vm.renderedBaseCGImage?.height ?? Int(vm.sourceCIImage?.extent.height.rounded() ?? 1))
        let spec = vm.editState.outputSpec
        let resolvedSize = spec.resolvedPixelSize(from: baseW, height: baseH)
        let displayEstW = vm.estimatedOutputPixelSize.width > 0 ? Int(vm.estimatedOutputPixelSize.width) : resolvedSize.width
        let displayEstH = vm.estimatedOutputPixelSize.height > 0 ? Int(vm.estimatedOutputPixelSize.height) : resolvedSize.height
        let isUpscaling = resolvedSize.width > baseW || resolvedSize.height > baseH
        let originalBytes: Int64? = vm.currentEntry.flatMap { $0.fileSizeBytes > 0 ? $0.fileSizeBytes : nil }

        return VStack(alignment: .leading, spacing: 10) {
            // 1. 实时输出规格与预估体积卡片
            sectionCard(title: "输出规格预估") {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("当前画布")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(baseW) × \(baseH) px")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Text("导出像素")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(displayEstW) × \(displayEstH) px")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle((displayEstW != baseW || displayEstH != baseH) ? Color.accentColor : Color.primary)
                    }

                    Divider().opacity(0.32)

                    HStack(spacing: 6) {
                        Text("预估体积")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if vm.isEstimatingOutputSpec {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        if let bytes = vm.estimatedOutputByteCount {
                            Text(formattedSpecByteCount(bytes))
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.accentColor)
                            if !vm.estimatedOutputFormatLabel.isEmpty {
                                Text(vm.estimatedOutputFormatLabel)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                            }
                        } else {
                            Text("计算中…")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let orig = originalBytes, orig > 0, let est = vm.estimatedOutputByteCount {
                        let ratioPct = Int(round((Double(est) / Double(orig)) * 100.0))
                        HStack {
                            Text("原文件大小：\(formattedSpecByteCount(Int(orig)))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("约为原图的 \(ratioPct)%")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(ratioPct < 95 ? Color.green : (ratioPct > 110 ? Color.orange : Color.secondary))
                        }
                    }
                }
            }

            // 2. 像素尺寸调整与放大算法
            sectionCard(title: "像素尺寸与放大") {
                VStack(alignment: .leading, spacing: 10) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 2), spacing: 5) {
                        ForEach(ImageResizeMode.allCases) { mode in
                            let active = spec.resizeMode == mode
                            Button {
                                vm.updateOutputSpec({ s in
                                    s.resizeMode = mode
                                    if mode == .custom && (s.customWidth <= 0 || s.customHeight <= 0) {
                                        s.customWidth = baseW
                                        s.customHeight = baseH
                                    }
                                }, recordUndo: true)
                                if mode == .custom {
                                    let resolvedW = vm.editState.outputSpec.customWidth > 0 ? vm.editState.outputSpec.customWidth : baseW
                                    let resolvedH = vm.editState.outputSpec.customHeight > 0 ? vm.editState.outputSpec.customHeight : baseH
                                    customWidthInput = "\(resolvedW)"
                                    customHeightInput = "\(resolvedH)"
                                }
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

                    switch spec.resizeMode {
                    case .original:
                        EmptyView()

                    case .percentage:
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text("缩放倍率")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int(round(spec.scalePercentage * 100)))%")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(Color.accentColor)
                            }
                            Slider(
                                value: Binding(
                                    get: { spec.scalePercentage },
                                    set: { val in vm.updateOutputSpec { $0.scalePercentage = val } }
                                ),
                                in: 0.1...4.0,
                                step: 0.05,
                                onEditingChanged: { editing in
                                    vm.handleContinuousEditChanged(isEditing: editing)
                                }
                            )
                            .controlSize(.small)

                            HStack(spacing: 4) {
                                ForEach([0.25, 0.5, 1.0, 1.5, 2.0, 4.0], id: \.self) { pct in
                                    let selected = abs(spec.scalePercentage - pct) < 0.01
                                    Button {
                                        vm.updateOutputSpec({ $0.scalePercentage = pct }, recordUndo: true)
                                    } label: {
                                        Text("\(Int(pct * 100))%")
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

                    case .longestEdgePreset:
                        HStack(spacing: 4) {
                            ForEach([512, 1200, 1920, 2560, 3840], id: \.self) { edge in
                                let selected = spec.longestEdgeTarget == edge
                                Button {
                                    vm.updateOutputSpec({ $0.longestEdgeTarget = edge }, recordUndo: true)
                                } label: {
                                    Text("\(edge)")
                                        .font(.system(size: 10.5, weight: selected ? .semibold : .medium, design: .monospaced))
                                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 25)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                    case .custom:
                        VStack(alignment: .leading, spacing: 8) {
                            let curW = spec.customWidth > 0 ? spec.customWidth : baseW
                            let curH = spec.customHeight > 0 ? spec.customHeight : baseH
                            HStack(spacing: 6) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("宽 (px)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                    TextField("宽度", text: $customWidthInput)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .focused($focusedSizeField, equals: .width)
                                        .onSubmit {
                                            commitCustomWidth(baseW: baseW, baseH: baseH)
                                            focusedSizeField = nil
                                        }
                                }

                                Button {
                                    if focusedSizeField == .width {
                                        commitCustomWidth(baseW: baseW, baseH: baseH)
                                    } else if focusedSizeField == .height {
                                        commitCustomHeight(baseW: baseW, baseH: baseH)
                                    }
                                    focusedSizeField = nil
                                    vm.updateOutputSpec({ s in
                                        s.lockAspectRatio.toggle()
                                        if s.lockAspectRatio {
                                            let w = s.customWidth > 0 ? s.customWidth : baseW
                                            s.customWidth = w
                                            s.customHeight = max(16, min(16384, Int((Double(w) * Double(baseH) / Double(max(1, baseW))).rounded())))
                                        }
                                    }, recordUndo: true)
                                } label: {
                                    Image(systemName: spec.lockAspectRatio ? "link" : "link.badge.plus")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(spec.lockAspectRatio ? Color.accentColor : .secondary)
                                        .frame(width: 28, height: 28)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(spec.lockAspectRatio ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                                        )
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 14)
                                .help(spec.lockAspectRatio ? "已锁定宽高比例（点击解锁）" : "自由修改宽高（点击锁定比例）")

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("高 (px)")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                    TextField("高度", text: $customHeightInput)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .focused($focusedSizeField, equals: .height)
                                        .onSubmit {
                                            commitCustomHeight(baseW: baseW, baseH: baseH)
                                            focusedSizeField = nil
                                        }
                                }
                            }
                            .onAppear {
                                customWidthInput = "\(curW)"
                                customHeightInput = "\(curH)"
                            }
                            .onChange(of: curW) { _, newW in
                                if focusedSizeField != .width {
                                    customWidthInput = "\(newW)"
                                }
                            }
                            .onChange(of: curH) { _, newH in
                                if focusedSizeField != .height {
                                    customHeightInput = "\(newH)"
                                }
                            }
                            .onChange(of: focusedSizeField) { oldField, _ in
                                if oldField == .width {
                                    commitCustomWidth(baseW: baseW, baseH: baseH)
                                } else if oldField == .height {
                                    commitCustomHeight(baseW: baseW, baseH: baseH)
                                }
                            }
                        }
                    }

                    if spec.resizeMode != .original {
                        Divider().opacity(0.32)
                        HStack {
                            Text(isUpscaling ? "放大重建" : "重采样算法")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("", selection: Binding(
                                get: { spec.scaleAlgorithm },
                                set: { alg in vm.updateOutputSpec({ $0.scaleAlgorithm = alg }, recordUndo: true) }
                            )) {
                                ForEach(ImageScaleAlgorithm.allCases) { alg in
                                    Text(alg.rawValue).tag(alg)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 140)
                        }
                    }
                }
            }

            // 3. 文件压缩（含元数据清理，无冗余说明文字）
            sectionCard(title: "文件压缩") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        ForEach(ImageCompressionMode.allCases) { mode in
                            let active = spec.compressionMode == mode
                            Button {
                                vm.updateOutputSpec({ $0.compressionMode = mode }, recordUndo: true)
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
                        let effectiveQ = spec.hasCustomQuality ? spec.quality : vm.imageExportQuality
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("压缩画质")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int(round(effectiveQ * 100)))%")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(spec.hasCustomQuality ? Color.accentColor : Color.primary)
                            }
                            Slider(
                                value: Binding(
                                    get: { effectiveQ },
                                    set: { val in
                                        vm.updateOutputSpec {
                                            $0.hasCustomQuality = true
                                            $0.quality = val
                                        }
                                    }
                                ),
                                in: 0.15...1.0,
                                step: 0.02,
                                onEditingChanged: { editing in
                                    vm.handleContinuousEditChanged(isEditing: editing)
                                }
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
                                    set: { val in vm.updateOutputSpec { $0.targetMaxKilobytes = max(30, Int(val.rounded())) } }
                                ),
                                in: 30...4096,
                                step: 10,
                                onEditingChanged: { editing in
                                    vm.handleContinuousEditChanged(isEditing: editing)
                                }
                            )
                            .controlSize(.small)

                            HStack(spacing: 4) {
                                ForEach([100, 200, 500, 1024, 2048], id: \.self) { kb in
                                    let selected = spec.targetMaxKilobytes == kb
                                    Button {
                                        vm.updateOutputSpec({ $0.targetMaxKilobytes = kb }, recordUndo: true)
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

                    Toggle(
                        "移除位置与相机元数据",
                        isOn: Binding(
                            get: { spec.stripMetadata },
                            set: { val in vm.updateOutputSpec({ $0.stripMetadata = val }, recordUndo: true) }
                        )
                    )
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11.5))
                }
            }

            // 4. 格式转换（置于文件压缩下方，一行 5 个选项：原图 + 四种格式）
            sectionCard(title: "格式转换") {
                HStack(spacing: 4) {
                    ForEach(ImageOutputFormatOption.allCases) { opt in
                        let active = spec.formatOption == opt
                        Button {
                            vm.updateOutputSpec({ $0.formatOption = opt }, recordUndo: true)
                        } label: {
                            Text(opt.rawValue)
                                .font(.system(size: 11, weight: active ? .semibold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .foregroundStyle(active ? Color.accentColor : Color.primary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 5. 最下方操作栏：重置图片规格 + 应用规格
            let canApplySpec = !spec.isDefault || !vm.editState.isClean || focusedSizeField != nil
            HStack(spacing: 8) {
                Button {
                    vm.resetOutputSpec()
                } label: {
                    Label("重置图片规格", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .frame(height: 31)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(spec.isDefault ? 0.03 : 0.08))
                        )
                }
                .buttonStyle(.plain)
                .disabled(spec.isDefault)
                .opacity(spec.isDefault ? 0.5 : 1.0)

                Button {
                    if spec.resizeMode == .custom {
                        if focusedSizeField == .height {
                            commitCustomHeight(baseW: baseW, baseH: baseH)
                            if !vm.editState.outputSpec.lockAspectRatio {
                                commitCustomWidth(baseW: baseW, baseH: baseH)
                            }
                        } else {
                            commitCustomWidth(baseW: baseW, baseH: baseH)
                            if !vm.editState.outputSpec.lockAspectRatio {
                                commitCustomHeight(baseW: baseW, baseH: baseH)
                            }
                        }
                        focusedSizeField = nil
                    }
                    vm.applyOutputSpecInPlace()
                } label: {
                    Label("应用规格", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(canApplySpec ? Color.white : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 31)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(canApplySpec ? Color.accentColor : Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canApplySpec)
            }
        }
        .onAppear {
            if vm.estimatedOutputByteCount == nil {
                vm.refreshOutputSpecEstimate(immediate: true)
            }
        }
    }

    private func commitAngleInput() {
        let cleaned = angleInput.replacingOccurrences(of: "°", with: "").trimmingCharacters(in: .whitespaces)
        if let val = Double(cleaned), abs(val - vm.editState.freeRotationDegrees) > 0.05 {
            vm.setFreeRotationDegrees(val, recordUndo: true)
        }
        angleInput = String(format: "%.1f", vm.editState.freeRotationDegrees)
    }

    private func commitCustomWidth(baseW: Int, baseH: Int) {
        let cleaned = customWidthInput.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let currentW = vm.editState.outputSpec.customWidth > 0 ? vm.editState.outputSpec.customWidth : baseW
        let currentH = vm.editState.outputSpec.customHeight > 0 ? vm.editState.outputSpec.customHeight : baseH
        guard let parsed = Int(cleaned) else {
            customWidthInput = "\(currentW)"
            return
        }
        let w = max(16, min(16384, parsed))
        let h = vm.editState.outputSpec.lockAspectRatio
            ? max(16, min(16384, Int((Double(w) * Double(baseH) / Double(max(1, baseW))).rounded())))
            : currentH
        if vm.editState.outputSpec.customWidth != w || vm.editState.outputSpec.customHeight != h {
            vm.updateOutputSpec({ s in
                s.customWidth = w
                s.customHeight = h
            }, recordUndo: true)
        }
        customWidthInput = "\(w)"
        customHeightInput = "\(h)"
    }

    private func commitCustomHeight(baseW: Int, baseH: Int) {
        let cleaned = customHeightInput.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let currentW = vm.editState.outputSpec.customWidth > 0 ? vm.editState.outputSpec.customWidth : baseW
        let currentH = vm.editState.outputSpec.customHeight > 0 ? vm.editState.outputSpec.customHeight : baseH
        guard let parsed = Int(cleaned) else {
            customHeightInput = "\(currentH)"
            return
        }
        let h = max(16, min(16384, parsed))
        let w = vm.editState.outputSpec.lockAspectRatio
            ? max(16, min(16384, Int((Double(h) * Double(baseW) / Double(max(1, baseH))).rounded())))
            : currentW
        if vm.editState.outputSpec.customWidth != w || vm.editState.outputSpec.customHeight != h {
            vm.updateOutputSpec({ s in
                s.customWidth = w
                s.customHeight = h
            }, recordUndo: true)
        }
        customWidthInput = "\(w)"
        customHeightInput = "\(h)"
    }

    private func formattedSpecByteCount(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useBytes, .useKB, .useMB]
        return formatter.string(fromByteCount: Int64(max(0, bytes)))
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }
}

// MARK: - Shared 「调整 / 滤镜」组件（图片高级编辑与视频画面编辑共用）

struct PictureAdjustmentsEditorView<Host: PictureAdjustmentHost & ObservableObject>: View {
    @ObservedObject var host: Host

    @State private var expandedSections: Set<AdjustmentSectionKind> = [.light, .color]
    @State private var isLightOptionsExpanded: Bool = true
    @State private var isColorOptionsExpanded: Bool = false
    @State private var isBWOptionsExpanded: Bool = true

    var body: some View {
        let adj = host.hostAdjustments
        return VStack(alignment: .leading, spacing: 8) {
            if !adj.isDefault {
                Button {
                    host.resetAllAdjustments()
                } label: {
                    Label("还原全部调整参数", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
                        .foregroundStyle(Color.primary)
                }
                .buttonStyle(.plain)
            }

            photosAdjustmentModule(
                kind: .light,
                icon: "sun.max",
                isEnabled: Binding(
                    get: { host.hostAdjustments.lightEnabled },
                    set: { enabled in
                        host.applyAdjustmentMutation({ $0.lightEnabled = enabled }, recordUndo: true)
                    }
                ),
                isModified: !adj.isLightDefault,
                showsAuto: true
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    MasterScrubStripView(
                        thumbnails: host.lightScrubStrip,
                        value: Binding(
                            get: { host.hostAdjustments.lightMaster },
                            set: { val in
                                host.applyAdjustmentMutation({
                                    $0.lightEnabled = true
                                    $0.lightMaster = val
                                }, recordUndo: false)
                            }
                        ),
                        onEditingChanged: { host.handleContinuousEditChanged(isEditing: $0) }
                    )

                    optionsDisclosureButton(title: "选项", isExpanded: $isLightOptionsExpanded)
                    if isLightOptionsExpanded {
                        VStack(spacing: 4) {
                            photosBarRow("鲜明度", keyPath: \.brilliance, enableKeyPath: \.lightEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                            photosBarRow("曝光", keyPath: \.exposure, enableKeyPath: \.lightEnabled, range: -1.5...1.5, defaultValue: 0.0, isBipolar: true)
                            photosBarRow("高光", keyPath: \.highlights, enableKeyPath: \.lightEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                            photosBarRow("阴影", keyPath: \.shadows, enableKeyPath: \.lightEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                            photosBarRow("亮度", keyPath: \.brightness, enableKeyPath: \.lightEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                            photosBarRow("对比度", keyPath: \.contrast, enableKeyPath: \.lightEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                            photosBarRow("黑点", keyPath: \.blackPoint, enableKeyPath: \.lightEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                        }
                    }
                }
            }

            photosAdjustmentModule(
                kind: .color,
                icon: "paintpalette",
                isEnabled: Binding(
                    get: { host.hostAdjustments.colorEnabled },
                    set: { enabled in
                        host.applyAdjustmentMutation({ $0.colorEnabled = enabled }, recordUndo: true)
                    }
                ),
                isModified: !adj.isColorDefault,
                showsAuto: true
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    MasterScrubStripView(
                        thumbnails: host.colorScrubStrip,
                        value: Binding(
                            get: { host.hostAdjustments.colorMaster },
                            set: { val in
                                host.applyAdjustmentMutation({
                                    $0.colorEnabled = true
                                    $0.colorMaster = val
                                }, recordUndo: false)
                            }
                        ),
                        onEditingChanged: { host.handleContinuousEditChanged(isEditing: $0) }
                    )

                    optionsDisclosureButton(title: "选项", isExpanded: $isColorOptionsExpanded)
                    if isColorOptionsExpanded {
                        VStack(spacing: 4) {
                            photosBarRow("饱和度", keyPath: \.saturation, enableKeyPath: \.colorEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                            photosBarRow("自然饱和度", keyPath: \.vibrance, enableKeyPath: \.colorEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                            photosBarRow("色偏", keyPath: \.colorCast, enableKeyPath: \.colorEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                        }
                    }
                }
            }

            photosAdjustmentModule(
                kind: .blackAndWhite,
                icon: "circle.lefthalf.filled",
                isEnabled: Binding(
                    get: { host.hostAdjustments.bwEnabled },
                    set: { enabled in
                        host.applyAdjustmentMutation({ $0.bwEnabled = enabled }, recordUndo: true)
                    }
                ),
                isModified: !adj.isBWDefault,
                showsAuto: true
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    MasterScrubStripView(
                        thumbnails: host.bwScrubStrip,
                        value: Binding(
                            get: { host.hostAdjustments.bwMaster },
                            set: { val in
                                host.applyAdjustmentMutation({
                                    $0.bwEnabled = true
                                    $0.bwMaster = val
                                }, recordUndo: false)
                            }
                        ),
                        onEditingChanged: { host.handleContinuousEditChanged(isEditing: $0) }
                    )

                    optionsDisclosureButton(title: "选项", isExpanded: $isBWOptionsExpanded)
                    if isBWOptionsExpanded {
                        VStack(spacing: 4) {
                            photosBarRow("强度", keyPath: \.bwIntensity, enableKeyPath: \.bwEnabled, range: 0.0...1.0, defaultValue: 0.5, isBipolar: false)
                            photosBarRow("中性", keyPath: \.bwNeutrals, enableKeyPath: \.bwEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                            photosBarRow("色调", keyPath: \.bwTone, enableKeyPath: \.bwEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                            photosBarRow("颗粒", keyPath: \.bwGrain, enableKeyPath: \.bwEnabled, range: 0.0...1.0, defaultValue: 0.0, isBipolar: false)
                        }
                    }
                }
            }

            photosAdjustmentModule(
                kind: .whiteBalance,
                icon: "rectangle.split.2x1",
                isEnabled: Binding(
                    get: { host.hostAdjustments.whiteBalanceEnabled },
                    set: { enabled in
                        host.applyAdjustmentMutation({ $0.whiteBalanceEnabled = enabled }, recordUndo: true)
                    }
                ),
                isModified: !adj.isWhiteBalanceDefault,
                showsAuto: true
            ) {
                whiteBalanceContent
            }

            photosAdjustmentModule(
                kind: .curves,
                icon: "chart.xyaxis.line",
                isEnabled: Binding(
                    get: { host.hostAdjustments.curvesEnabled },
                    set: { enabled in
                        host.applyAdjustmentMutation({ $0.curvesEnabled = enabled }, recordUndo: true)
                    }
                ),
                isModified: !adj.isCurvesDefault,
                showsAuto: true
            ) {
                curvesSectionContent
            }

            photosAdjustmentModule(
                kind: .levels,
                icon: "chart.bar.xaxis",
                isEnabled: Binding(
                    get: { host.hostAdjustments.levelsEnabled },
                    set: { enabled in
                        host.applyAdjustmentMutation({ $0.levelsEnabled = enabled }, recordUndo: true)
                    }
                ),
                isModified: !adj.isLevelsDefault,
                showsAuto: true
            ) {
                levelsSectionContent
            }

            photosAdjustmentModule(
                kind: .definition,
                icon: "triangle",
                isEnabled: Binding(
                    get: { host.hostAdjustments.definitionEnabled },
                    set: { enabled in
                        host.applyAdjustmentMutation({ $0.definitionEnabled = enabled }, recordUndo: true)
                    }
                ),
                isModified: !adj.isDefinitionDefault,
                showsAuto: true
            ) {
                photosBarRow("数量", keyPath: \.definition, enableKeyPath: \.definitionEnabled, range: 0.0...1.0, defaultValue: 0.0, isBipolar: false)
            }

            photosAdjustmentModule(
                kind: .selectiveColor,
                icon: "circle.hexagongrid.fill",
                isEnabled: Binding(
                    get: { host.hostAdjustments.selectiveColorEnabled },
                    set: { enabled in
                        host.applyAdjustmentMutation({ $0.selectiveColorEnabled = enabled }, recordUndo: true)
                    }
                ),
                isModified: !adj.isSelectiveColorDefault,
                showsAuto: false
            ) {
                selectiveColorContent
            }

            photosAdjustmentModule(
                kind: .noiseReduction,
                icon: "checkerboard.rectangle",
                isEnabled: Binding(
                    get: { host.hostAdjustments.noiseReductionEnabled },
                    set: { enabled in
                        host.applyAdjustmentMutation({ $0.noiseReductionEnabled = enabled }, recordUndo: true)
                    }
                ),
                isModified: !adj.isNoiseReductionDefault,
                showsAuto: true
            ) {
                photosBarRow("数量", keyPath: \.noiseReduction, enableKeyPath: \.noiseReductionEnabled, range: 0.0...1.0, defaultValue: 0.0, isBipolar: false)
            }

            photosAdjustmentModule(
                kind: .sharpen,
                icon: "triangle.righthalf.filled",
                isEnabled: Binding(
                    get: { host.hostAdjustments.sharpenEnabled },
                    set: { enabled in
                        host.applyAdjustmentMutation({ $0.sharpenEnabled = enabled }, recordUndo: true)
                    }
                ),
                isModified: !adj.isSharpenDefault,
                showsAuto: true
            ) {
                VStack(spacing: 4) {
                    photosBarRow("强度", keyPath: \.sharpenIntensity, enableKeyPath: \.sharpenEnabled, range: 0.0...1.0, defaultValue: 0.0, isBipolar: false)
                    photosBarRow("边缘", keyPath: \.sharpenEdges, enableKeyPath: \.sharpenEnabled, range: 0.0...1.0, defaultValue: 0.22, isBipolar: false)
                    photosBarRow("衰减", keyPath: \.sharpenFalloff, enableKeyPath: \.sharpenEnabled, range: 0.0...1.0, defaultValue: 0.69, isBipolar: false)
                }
            }

            photosAdjustmentModule(
                kind: .vignette,
                icon: "smallcircle.circle",
                isEnabled: Binding(
                    get: { host.hostAdjustments.vignetteEnabled },
                    set: { enabled in
                        host.applyAdjustmentMutation({ $0.vignetteEnabled = enabled }, recordUndo: true)
                    }
                ),
                isModified: !adj.isVignetteDefault,
                showsAuto: true
            ) {
                VStack(spacing: 4) {
                    photosBarRow("强度", keyPath: \.vignetteIntensity, enableKeyPath: \.vignetteEnabled, range: -1.0...1.0, defaultValue: 0.0, isBipolar: true)
                    photosBarRow("半径", keyPath: \.vignetteRadius, enableKeyPath: \.vignetteEnabled, range: 0.0...1.0, defaultValue: 0.50, isBipolar: false)
                    photosBarRow("柔和度", keyPath: \.vignetteSoftness, enableKeyPath: \.vignetteEnabled, range: 0.0...1.0, defaultValue: 0.0, isBipolar: false)
                }
            }
        }
        .onChange(of: host.hostAdjustments.bwEnabled) { _, enabled in
            if enabled {
                withAnimation(.easeInOut(duration: 0.2)) {
                    expandedSections.insert(.blackAndWhite)
                    isBWOptionsExpanded = true
                }
            }
        }
    }

    private func photosAdjustmentModule<Content: View>(
        kind: AdjustmentSectionKind,
        icon: String,
        isEnabled: Binding<Bool>,
        isModified: Bool,
        showsAuto: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isExpanded = expandedSections.contains(kind)
        return VStack(alignment: .leading, spacing: isExpanded ? 8 : 0) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if isExpanded {
                            expandedSections.remove(kind)
                        } else {
                            expandedSections.insert(kind)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 11)
                        Image(systemName: icon)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(isModified ? Color.accentColor : Color.secondary)
                            .frame(width: 16)
                        Text(kind.rawValue)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Color.primary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                Button {
                    host.resetAdjustmentsSection(kind)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isModified ? Color.primary : Color.secondary.opacity(0.55))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .disabled(!isModified)
                .help("还原「\(kind.rawValue)」")

                if showsAuto {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            _ = expandedSections.insert(kind)
                        }
                        host.applyAutoForSection(kind)
                    } label: {
                        Text("自动")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.88))
                            .padding(.horizontal, 8)
                            .frame(height: 18)
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.primary.opacity(0.32), lineWidth: 0.9)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("自动增强「\(kind.rawValue)」")
                }

                Button {
                    isEnabled.wrappedValue.toggle()
                } label: {
                    ZStack {
                        if isEnabled.wrappedValue {
                            Circle()
                                .fill(Color.accentColor)
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                        } else {
                            Circle()
                                .strokeBorder(Color.accentColor, lineWidth: 1.4)
                        }
                    }
                    .frame(width: 15, height: 15)
                }
                .buttonStyle(.plain)
                .help(isEnabled.wrappedValue ? "点击停用「\(kind.rawValue)」" : "点击启用「\(kind.rawValue)」")
            }

            if isExpanded {
                content()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
    }

    private func optionsDisclosureButton(title: String, isExpanded: Binding<Bool>) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                isExpanded.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 11)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func photosBarRow(
        _ title: String,
        keyPath: WritableKeyPath<ColorAdjustments, Double>,
        enableKeyPath: WritableKeyPath<ColorAdjustments, Bool>,
        range: ClosedRange<Double>,
        defaultValue: Double,
        isBipolar: Bool,
        decimals: Int = 2,
        displayScale: Double = 1.0
    ) -> some View {
        PhotosBarSlider(
            title: title,
            value: Binding(
                get: { host.hostAdjustments[keyPath: keyPath] },
                set: { newVal in
                    host.applyAdjustmentMutation({
                        $0[keyPath: enableKeyPath] = true
                        $0[keyPath: keyPath] = newVal
                    }, recordUndo: false)
                }
            ),
            range: range,
            defaultValue: defaultValue,
            isBipolar: isBipolar,
            decimals: decimals,
            displayScale: displayScale,
            onReset: {
                host.applyAdjustmentMutation({
                    $0[keyPath: keyPath] = defaultValue
                }, recordUndo: true)
            },
            onEditingChanged: { editing in
                host.handleContinuousEditChanged(isEditing: editing)
            }
        )
    }

    private var whiteBalanceContent: some View {
        let mode = host.hostAdjustments.whiteBalanceMode
        let samplerTarget: CanvasSamplerMode = mode == .skinTone ? .whiteBalanceSkin : .whiteBalanceGray
        let isSampling = host.activeSamplerMode == .whiteBalanceGray || host.activeSamplerMode == .whiteBalanceSkin

        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                if host.supportsCanvasSampling {
                    Button {
                        host.activeSamplerMode = isSampling ? nil : samplerTarget
                    } label: {
                        Image(systemName: "eyedropper")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(isSampling ? Color.white : Color.primary)
                            .frame(width: 28, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSampling ? Color.accentColor : Color.primary.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("在图片上点击采样白平衡基准点")
                }

                Menu {
                    ForEach(WhiteBalanceMode.allCases) { wbMode in
                        Button {
                            host.applyAdjustmentMutation({
                                $0.whiteBalanceEnabled = true
                                $0.whiteBalanceMode = wbMode
                            }, recordUndo: true)
                        } label: {
                            HStack {
                                Text(wbMode.rawValue)
                                if mode == wbMode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(mode.rawValue)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.primary)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
                }
                .menuStyle(.borderlessButton)
            }

            photosBarRow(
                "色温",
                keyPath: \.wbWarmth,
                enableKeyPath: \.whiteBalanceEnabled,
                range: -1.0...1.0,
                defaultValue: 0.0,
                isBipolar: true,
                decimals: 0,
                displayScale: 100.0
            )

            if mode == .temperatureTint || abs(host.hostAdjustments.wbTint) > 0.002 {
                photosBarRow(
                    "色调",
                    keyPath: \.wbTint,
                    enableKeyPath: \.whiteBalanceEnabled,
                    range: -1.0...1.0,
                    defaultValue: 0.0,
                    isBipolar: true,
                    decimals: 0,
                    displayScale: 100.0
                )
            }
        }
    }

    private var curvesSectionContent: some View {
        let ch = host.selectedCurveChannel
        let pts = host.hostAdjustments.curves.points(for: ch)

        return VStack(spacing: 6) {
            channelPickerDropdown(selected: Binding(
                get: { host.selectedCurveChannel },
                set: { host.selectedCurveChannel = $0 }
            ))

            if host.supportsCanvasSampling {
                HStack(spacing: 6) {
                    HStack(spacing: 0) {
                        eyedropperSampleButton(
                            icon: "eyedropper",
                            tint: Color.primary.opacity(0.65),
                            isActive: host.activeSamplerMode == .curveBlack,
                            help: "设置黑点采样"
                        ) {
                            host.activeSamplerMode = (host.activeSamplerMode == .curveBlack) ? nil : .curveBlack
                        }
                        Divider().frame(height: 13).opacity(0.35)
                        eyedropperSampleButton(
                            icon: "eyedropper.halffull",
                            tint: Color.primary.opacity(0.85),
                            isActive: host.activeSamplerMode == .curveGray,
                            help: "设置灰点采样"
                        ) {
                            host.activeSamplerMode = (host.activeSamplerMode == .curveGray) ? nil : .curveGray
                        }
                        Divider().frame(height: 13).opacity(0.35)
                        eyedropperSampleButton(
                            icon: "eyedropper.full",
                            tint: Color.primary,
                            isActive: host.activeSamplerMode == .curveWhite,
                            help: "设置白点采样"
                        ) {
                            host.activeSamplerMode = (host.activeSamplerMode == .curveWhite) ? nil : .curveWhite
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))

                    Button {
                        let target = CanvasSamplerMode.curvePoint(ch)
                        host.activeSamplerMode = (host.activeSamplerMode == target) ? nil : target
                    } label: {
                        Image(systemName: "scope")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(host.activeSamplerMode == .curvePoint(ch) ? Color.white : Color.primary)
                            .frame(width: 48, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(host.activeSamplerMode == .curvePoint(ch) ? Color.accentColor : Color.primary.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("在图像上取点添加到当前曲线")
                }
            }

            InteractiveCurvesGraphView(
                histogram: host.histogramData,
                channel: ch,
                points: Binding(
                    get: { pts },
                    set: { newPts in
                        host.applyAdjustmentMutation({
                            $0.curvesEnabled = true
                            $0.curves.setPoints(newPts, for: ch)
                        }, recordUndo: false)
                    }
                ),
                onEditingChanged: { editing in
                    host.handleContinuousEditChanged(isEditing: editing)
                }
            )
            .frame(height: 162)
        }
    }

    private func eyedropperSampleButton(
        icon: String,
        tint: Color,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isActive ? Color.white : tint)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isActive ? Color.accentColor : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var levelsSectionContent: some View {
        let ch = host.selectedLevelsChannel
        let chanLevels = host.hostAdjustments.levels.levels(for: ch)

        return VStack(spacing: 6) {
            channelPickerDropdown(selected: Binding(
                get: { host.selectedLevelsChannel },
                set: { host.selectedLevelsChannel = $0 }
            ))

            InteractiveLevelsGraphView(
                histogram: host.histogramData,
                channel: ch,
                levels: Binding(
                    get: { chanLevels },
                    set: { newLevels in
                        host.applyAdjustmentMutation({
                            $0.levelsEnabled = true
                            $0.levels.setLevels(newLevels, for: ch)
                        }, recordUndo: false)
                    }
                ),
                onEditingChanged: { editing in
                    host.handleContinuousEditChanged(isEditing: editing)
                }
            )
            .frame(height: 98)
        }
    }

    private func channelPickerDropdown(selected: Binding<AdjustChannel>) -> some View {
        Menu {
            ForEach(AdjustChannel.allCases) { ch in
                Button {
                    selected.wrappedValue = ch
                } label: {
                    HStack {
                        Text(ch.rawValue)
                        if selected.wrappedValue == ch {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack {
                Text(selected.wrappedValue.rawValue)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.primary)
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
        }
        .menuStyle(.borderlessButton)
    }

    private var selectiveColorContent: some View {
        let target = host.selectedSelectiveColorTarget
        let band = host.hostAdjustments.selectiveColor[target]
        let baseColor = Color(nsColor: target.swatchColor)
        let hueLeft = Color(hue: ((target.centerHueDegrees - 60 + 360).truncatingRemainder(dividingBy: 360)) / 360.0, saturation: 0.55, brightness: 0.55)
        let hueRight = Color(hue: ((target.centerHueDegrees + 60).truncatingRemainder(dividingBy: 360)) / 360.0, saturation: 0.65, brightness: 0.60)
        let satLeft = Color.primary.opacity(0.14)
        let satRight = baseColor.opacity(0.55)
        let lumLeft = Color.black.opacity(0.55)
        let lumRight = baseColor.opacity(0.45)

        return VStack(spacing: 5) {
            HStack(spacing: 5) {
                if host.supportsCanvasSampling {
                    Button {
                        host.activeSamplerMode = (host.activeSamplerMode == .selectiveColor) ? nil : .selectiveColor
                    } label: {
                        Image(systemName: "eyedropper")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(host.activeSamplerMode == .selectiveColor ? Color.white : Color.primary)
                            .frame(width: 26, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(host.activeSamplerMode == .selectiveColor ? Color.accentColor : Color.primary.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                    .help("从图像采样并锁定最接近的颜色范围")
                }

                HStack(spacing: 0) {
                    ForEach(Array(SelectiveColorTarget.allCases.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 {
                            Divider().frame(height: 14).opacity(0.3)
                        }
                        let selected = item == target
                        Button {
                            host.selectedSelectiveColorTarget = item
                        } label: {
                            ZStack {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(selected ? Color.primary.opacity(0.16) : Color.clear)
                                    .padding(2)
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(Color(nsColor: item.swatchColor))
                                    .frame(width: 11, height: 11)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                                            .strokeBorder(selected ? Color.white : Color.clear, lineWidth: 1.2)
                                    )
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                        }
                        .buttonStyle(.plain)
                        .help(item.title)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
            }

            PhotosBarSlider(
                title: "色调",
                value: Binding(
                    get: { band.hue },
                    set: { val in
                        host.applyAdjustmentMutation({
                            $0.selectiveColorEnabled = true
                            $0.selectiveColor[target].hue = val
                        }, recordUndo: false)
                    }
                ),
                range: -1.0...1.0,
                defaultValue: 0.0,
                isBipolar: true,
                trackGradient: LinearGradient(colors: [hueLeft.opacity(0.55), hueRight.opacity(0.55)], startPoint: .leading, endPoint: .trailing),
                onReset: {
                    host.applyAdjustmentMutation({ $0.selectiveColor[target].hue = 0.0 }, recordUndo: true)
                },
                onEditingChanged: { host.handleContinuousEditChanged(isEditing: $0) }
            )

            PhotosBarSlider(
                title: "饱和度",
                value: Binding(
                    get: { band.saturation },
                    set: { val in
                        host.applyAdjustmentMutation({
                            $0.selectiveColorEnabled = true
                            $0.selectiveColor[target].saturation = val
                        }, recordUndo: false)
                    }
                ),
                range: -1.0...1.0,
                defaultValue: 0.0,
                isBipolar: true,
                trackGradient: LinearGradient(colors: [satLeft, satRight], startPoint: .leading, endPoint: .trailing),
                onReset: {
                    host.applyAdjustmentMutation({ $0.selectiveColor[target].saturation = 0.0 }, recordUndo: true)
                },
                onEditingChanged: { host.handleContinuousEditChanged(isEditing: $0) }
            )

            PhotosBarSlider(
                title: "亮度",
                value: Binding(
                    get: { band.luminance },
                    set: { val in
                        host.applyAdjustmentMutation({
                            $0.selectiveColorEnabled = true
                            $0.selectiveColor[target].luminance = val
                        }, recordUndo: false)
                    }
                ),
                range: -1.0...1.0,
                defaultValue: 0.0,
                isBipolar: true,
                trackGradient: LinearGradient(colors: [lumLeft, lumRight], startPoint: .leading, endPoint: .trailing),
                onReset: {
                    host.applyAdjustmentMutation({ $0.selectiveColor[target].luminance = 0.0 }, recordUndo: true)
                },
                onEditingChanged: { host.handleContinuousEditChanged(isEditing: $0) }
            )

            PhotosBarSlider(
                title: "范围",
                value: Binding(
                    get: { band.range },
                    set: { val in
                        host.applyAdjustmentMutation({
                            $0.selectiveColorEnabled = true
                            $0.selectiveColor[target].range = val
                        }, recordUndo: false)
                    }
                ),
                range: 0.15...1.0,
                defaultValue: 1.0,
                isBipolar: false,
                onReset: {
                    host.applyAdjustmentMutation({ $0.selectiveColor[target].range = 1.0 }, recordUndo: true)
                },
                onEditingChanged: { host.handleContinuousEditChanged(isEditing: $0) }
            )
        }
    }
}

struct PictureFiltersEditorView<Host: PictureAdjustmentHost & ObservableObject>: View {
    @ObservedObject var host: Host

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if host.hostFilter.preset != .none {
                VStack(alignment: .leading, spacing: 8) {
                    Text("滤镜强度 · \(host.hostFilter.preset.rawValue)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { host.hostFilter.intensity },
                                set: { host.setFilterIntensity($0) }
                            ),
                            in: 0.0...1.0,
                            onEditingChanged: { editing in
                                host.handleContinuousEditChanged(isEditing: editing)
                            }
                        )
                        .controlSize(.small)

                        Text("\(Int(round(host.hostFilter.intensity * 100)))%")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                )
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
                ForEach(PhotoFilterPreset.allCases) { preset in
                    let isSelected = host.hostFilter.preset == preset
                    Button {
                        host.setFilterPreset(preset)
                    } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                if let cg = host.filterThumbnails[preset] {
                                    Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                } else {
                                    Color.primary.opacity(0.08)
                                        .overlay(
                                            Image(systemName: "photo")
                                                .font(.system(size: 14))
                                                .foregroundStyle(.secondary)
                                        )
                                }
                            }
                            .frame(width: 78, height: 78)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.14), lineWidth: isSelected ? 2.5 : 0.8)
                            )

                            Text(preset.rawValue)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - A. Mac 原生相册胶囊条滑块（支持从中心双向/从左单向填充、垂直标线、拖拽与双击复位）

private struct PhotosBarSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    let isBipolar: Bool
    var decimals: Int = 2
    var displayScale: Double = 1.0
    var trackGradient: LinearGradient? = nil
    let onReset: () -> Void
    let onEditingChanged: (Bool) -> Void

    @State private var isDragging: Bool = false
    @State private var lastDragEndedAt: Date = .distantPast

    private var normValue: CGFloat {
        let span = max(1e-6, range.upperBound - range.lowerBound)
        return CGFloat(max(0, min(1, (value - range.lowerBound) / span)))
    }

    private var normZero: CGFloat {
        let span = max(1e-6, range.upperBound - range.lowerBound)
        return CGFloat(max(0, min(1, (0.0 - range.lowerBound) / span)))
    }

    private var isModified: Bool {
        abs(value - defaultValue) > 0.002
    }

    private var formattedValue: String {
        let num = value * displayScale
        if decimals == 0 {
            return abs(num) < 0.5 ? "0" : String(format: "%.0f", num)
        }
        return String(format: "%.\(decimals)f", abs(num) < 0.005 ? 0.0 : num)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = geo.size.height

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.075))

                if let grad = trackGradient {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(grad)
                } else if isBipolar {
                    let startX = min(normZero, normValue) * w
                    let fillW = abs(normValue - normZero) * w
                    if fillW > 0.5 {
                        Rectangle()
                            .fill(Color.primary.opacity(0.16))
                            .frame(width: fillW, height: h)
                            .offset(x: startX)
                    }
                } else {
                    let fillW = normValue * w
                    if fillW > 0.5 {
                        Rectangle()
                            .fill(Color.primary.opacity(0.16))
                            .frame(width: fillW, height: h)
                    }
                }

                // 垂直指示针（双向零点无偏移或单向边缘时均保留清晰刻度线）
                let needleX = max(1.5, min(w - 1.5, normValue * w))
                Rectangle()
                    .fill(trackGradient != nil || abs(value) > 0.002 ? Color.primary.opacity(0.45) : Color.primary.opacity(0.32))
                    .frame(width: 2.2, height: h)
                    .offset(x: needleX - 1.1)

                HStack {
                    Text(title)
                        .font(.system(size: 11.5, weight: isModified ? .medium : .regular))
                        .foregroundStyle(isModified ? Color.primary : Color.secondary)
                    Spacer()
                    Text(formattedValue)
                        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(isModified ? Color.primary : Color.secondary)
                }
                .padding(.horizontal, 8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { drag in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let t = Double(max(0, min(1, drag.location.x / w)))
                        value = range.lowerBound + t * (range.upperBound - range.lowerBound)
                    }
                    .onEnded { _ in
                        isDragging = false
                        lastDragEndedAt = Date()
                        onEditingChanged(false)
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 2)
                    .exclusively(before: SpatialTapGesture(count: 1))
                    .onEnded { result in
                        guard Date().timeIntervalSince(lastDragEndedAt) > 0.12 else { return }
                        switch result {
                        case .first:
                            if abs(value - defaultValue) > 0.0005 {
                                onReset()
                            }
                        case .second(let tap):
                            let t = Double(max(0, min(1, tap.location.x / w)))
                            let target = range.lowerBound + t * (range.upperBound - range.lowerBound)
                            guard abs(target - value) > 0.0005 else { return }
                            onEditingChanged(true)
                            value = target
                            onEditingChanged(false)
                        }
                    }
            )
        }
        .frame(height: 22)
        .blocksWindowDrag()
        .help("拖拽调节「\(title)」（双击归位）")
    }
}

// MARK: - B. Mac 相册「总体调整」5 连帧缩略图横向擦洗条

private struct MasterScrubStripView: View {
    let thumbnails: [CGImage]
    @Binding var value: Double
    let onEditingChanged: (Bool) -> Void

    @State private var isDragging: Bool = false
    @State private var lastDragEndedAt: Date = .distantPast

    private var normX: CGFloat {
        CGFloat(max(0, min(1, (value + 1.0) * 0.5)))
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = geo.size.height

            ZStack(alignment: .leading) {
                if thumbnails.count == 5 {
                    HStack(spacing: 0) {
                        ForEach(0..<5, id: \.self) { idx in
                            let cg = thumbnails[idx]
                            Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: w / 5.0, height: h)
                                .clipped()
                        }
                    }
                } else {
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.32),
                            Color.primary.opacity(0.14),
                            Color.white.opacity(0.32)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }

                // 白色中心指示游标条
                let barX = max(2, min(w - 2, normX * w))
                Capsule()
                    .fill(Color.white)
                    .frame(width: 3, height: h + 2)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 0)
                    .offset(x: barX - 1.5)
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.8)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { drag in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let t = Double(max(0, min(1, drag.location.x / w)))
                        value = -1.0 + t * 2.0
                    }
                    .onEnded { _ in
                        isDragging = false
                        lastDragEndedAt = Date()
                        onEditingChanged(false)
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 2)
                    .exclusively(before: SpatialTapGesture(count: 1))
                    .onEnded { result in
                        guard Date().timeIntervalSince(lastDragEndedAt) > 0.12 else { return }
                        switch result {
                        case .first:
                            if abs(value) > 0.0005 {
                                onEditingChanged(true)
                                value = 0.0
                                onEditingChanged(false)
                            }
                        case .second(let tap):
                            let t = Double(max(0, min(1, tap.location.x / w)))
                            let target = -1.0 + t * 2.0
                            guard abs(target - value) > 0.0005 else { return }
                            onEditingChanged(true)
                            value = target
                            onEditingChanged(false)
                        }
                    }
            )
        }
        .frame(height: 38)
        .help("左右滑动预览总体调整（双击归零）")
    }
}

// MARK: - C. 交互式「曲线」直方图 + 样条绘制面板

private struct InteractiveCurvesGraphView: View {
    let histogram: HistogramData?
    let channel: AdjustChannel
    @Binding var points: [CurveControlPoint]
    let onEditingChanged: (Bool) -> Void

    @State private var activePointID: UUID? = nil
    @State private var lastDragEndedAt: Date = .distantPast

    private func clampedCurveX(_ rawX: Double, at idx: Int, in list: [CurveControlPoint]) -> Double {
        let minX = idx > 0 ? list[idx - 1].x + 0.02 : 0.0
        let maxX = idx < list.count - 1 ? list[idx + 1].x - 0.02 : 1.0
        if minX <= maxX {
            return max(minX, min(maxX, rawX))
        }
        return (minX + maxX) * 0.5
    }

    private func insertMonotonicPoint(atNorm nx: Double, ny: Double, into list: inout [CurveControlPoint]) -> UUID? {
        let insertIdx = list.firstIndex(where: { $0.x > nx }) ?? list.count
        let minX = insertIdx > 0 ? list[insertIdx - 1].x + 0.02 : 0.0
        let maxX = insertIdx < list.count ? list[insertIdx].x - 0.02 : 1.0
        guard minX <= maxX else {
            return nil
        }
        let newPt = CurveControlPoint(x: max(minX, min(maxX, nx)), y: ny)
        list.insert(newPt, at: insertIdx)
        return newPt.id
    }

    private var strokeColor: Color {
        switch channel {
        case .rgb: return .white
        case .red: return .red
        case .green: return .green
        case .blue: return .blue
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let size = geo.size
                let table = ImagePipelineRenderer.shared.evaluateSplineTable(points)

                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black.opacity(0.32))

                    Canvas { ctx, cSize in
                        // 1. 4×4 辅助网格线
                        let gridColor = Color.white.opacity(0.10)
                        for step in 1..<4 {
                            let gx = cSize.width * CGFloat(step) / 4.0
                            let gy = cSize.height * CGFloat(step) / 4.0
                            var vPath = Path()
                            vPath.move(to: CGPoint(x: gx, y: 0))
                            vPath.addLine(to: CGPoint(x: gx, y: cSize.height))
                            ctx.stroke(vPath, with: .color(gridColor), lineWidth: 0.7)

                            var hPath = Path()
                            hPath.move(to: CGPoint(x: 0, y: gy))
                            hPath.addLine(to: CGPoint(x: cSize.width, y: gy))
                            ctx.stroke(hPath, with: .color(gridColor), lineWidth: 0.7)
                        }

                        // 2. 直方图底图
                        if let hist = histogram {
                            drawHistogram(hist: hist, in: &ctx, size: cSize)
                        }

                        // 3. 对角参考线
                        var diag = Path()
                        diag.move(to: CGPoint(x: 0, y: cSize.height))
                        diag.addLine(to: CGPoint(x: cSize.width, y: 0))
                        ctx.stroke(diag, with: .color(Color.white.opacity(0.18)), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))

                        // 4. 三次单调样条曲线
                        var curvePath = Path()
                        for i in 0..<table.count {
                            let x = CGFloat(i) / 255.0 * cSize.width
                            let y = (1.0 - CGFloat(table[i])) * cSize.height
                            let pt = CGPoint(x: x, y: y)
                            if i == 0 { curvePath.move(to: pt) } else { curvePath.addLine(to: pt) }
                        }
                        ctx.stroke(curvePath, with: .color(strokeColor), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))

                        // 5. 控制点圆环
                        for p in points {
                            let cx = CGFloat(p.x) * cSize.width
                            let cy = (1.0 - CGFloat(p.y)) * cSize.height
                            let isActive = activePointID == p.id
                            let r: CGFloat = isActive ? 5.0 : 4.0
                            let circleRect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                            ctx.fill(Path(ellipseIn: circleRect), with: .color(isActive ? strokeColor : .black.opacity(0.75)))
                            ctx.stroke(Path(ellipseIn: circleRect), with: .color(strokeColor), lineWidth: 1.6)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { drag in
                                let width = max(1, size.width)
                                let height = max(1, size.height)
                                let nx = Double(max(0, min(1, drag.location.x / width)))
                                let ny = Double(max(0, min(1, 1.0 - drag.location.y / height)))

                                if activePointID == nil {
                                    onEditingChanged(true)
                                    let hitRadiusPx: CGFloat = 14.0
                                    if let hit = points.min(by: { a, b in
                                        let da = hypot(CGFloat(a.x) * width - drag.startLocation.x,
                                                       (1 - CGFloat(a.y)) * height - drag.startLocation.y)
                                        let db = hypot(CGFloat(b.x) * width - drag.startLocation.x,
                                                       (1 - CGFloat(b.y)) * height - drag.startLocation.y)
                                        return da < db
                                    }), hypot(CGFloat(hit.x) * width - drag.startLocation.x,
                                              (1 - CGFloat(hit.y)) * height - drag.startLocation.y) <= hitRadiusPx {
                                        activePointID = hit.id
                                    } else {
                                        let startNX = Double(max(0, min(1, drag.startLocation.x / width)))
                                        let startNY = Double(max(0, min(1, 1.0 - drag.startLocation.y / height)))
                                        var updated = points
                                        if let insertedID = insertMonotonicPoint(atNorm: startNX, ny: startNY, into: &updated) {
                                            activePointID = insertedID
                                            points = updated
                                        } else if let nearest = points.min(by: { a, b in
                                            let da = hypot(CGFloat(a.x) * width - drag.startLocation.x,
                                                           (1 - CGFloat(a.y)) * height - drag.startLocation.y)
                                            let db = hypot(CGFloat(b.x) * width - drag.startLocation.x,
                                                           (1 - CGFloat(b.y)) * height - drag.startLocation.y)
                                            return da < db
                                        }) {
                                            activePointID = nearest.id
                                        }
                                    }
                                }

                                if let activeID = activePointID,
                                   let idx = points.firstIndex(where: { $0.id == activeID }) {
                                    var updated = points
                                    updated[idx].x = clampedCurveX(nx, at: idx, in: updated)
                                    updated[idx].y = ny
                                    points = updated
                                }
                            }
                            .onEnded { _ in
                                activePointID = nil
                                lastDragEndedAt = Date()
                                onEditingChanged(false)
                            }
                    )
                    .simultaneousGesture(
                        SpatialTapGesture(count: 2)
                            .exclusively(before: SpatialTapGesture(count: 1))
                            .onEnded { result in
                                guard Date().timeIntervalSince(lastDragEndedAt) > 0.12 else { return }
                                let width = max(1, size.width)
                                let height = max(1, size.height)
                                switch result {
                                case .first(let tap):
                                    if points.count > 2 {
                                        let interiorIndices = 1..<(points.count - 1)
                                        if let closestIdx = interiorIndices.min(by: { i, j in
                                            let di = hypot(CGFloat(points[i].x) * width - tap.location.x,
                                                           (1 - CGFloat(points[i].y)) * height - tap.location.y)
                                            let dj = hypot(CGFloat(points[j].x) * width - tap.location.x,
                                                           (1 - CGFloat(points[j].y)) * height - tap.location.y)
                                            return di < dj
                                        }) {
                                            let dist = hypot(
                                                CGFloat(points[closestIdx].x) * width - tap.location.x,
                                                (1 - CGFloat(points[closestIdx].y)) * height - tap.location.y
                                            )
                                            if dist <= 18.0 {
                                                onEditingChanged(true)
                                                var updated = points
                                                updated.remove(at: closestIdx)
                                                points = updated
                                                onEditingChanged(false)
                                            }
                                        }
                                    }
                                case .second(let tap):
                                    let hitRadiusPx: CGFloat = 14.0
                                    let hitsExisting = points.contains { p in
                                        hypot(CGFloat(p.x) * width - tap.location.x,
                                              (1 - CGFloat(p.y)) * height - tap.location.y) <= hitRadiusPx
                                    }
                                    if !hitsExisting {
                                        let nx = Double(max(0, min(1, tap.location.x / width)))
                                        let ny = Double(max(0, min(1, 1.0 - tap.location.y / height)))
                                        var updated = points
                                        if insertMonotonicPoint(atNorm: nx, ny: ny, into: &updated) != nil {
                                            onEditingChanged(true)
                                            points = updated
                                            onEditingChanged(false)
                                        }
                                    }
                                }
                            }
                    )
                }
            }

            // 底部黑白端点提示滴标
            HStack {
                Circle()
                    .strokeBorder(Color.secondary, lineWidth: 1.3)
                    .background(Circle().fill(Color.black.opacity(0.65)))
                    .frame(width: 9, height: 9)
                Spacer()
                Text("拖拽添加/调整 · 双击移除中间点")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary.opacity(0.85))
                Spacer()
                Circle()
                    .fill(Color.primary.opacity(0.65))
                    .frame(width: 9, height: 9)
            }
            .padding(.horizontal, 2)
        }
    }

    private func drawHistogram(hist: HistogramData, in ctx: inout GraphicsContext, size: CGSize) {
        let bins = hist.luminance.count
        guard bins > 1 else { return }

        func strokeSeries(_ values: [Double], color: Color, fillOpacity: Double) {
            var fillPath = Path()
            var strokePath = Path()
            fillPath.move(to: CGPoint(x: 0, y: size.height))
            for i in 0..<bins {
                let x = CGFloat(i) / CGFloat(bins - 1) * size.width
                let y = size.height * (1.0 - CGFloat(min(1.0, values[i])) * 0.92)
                let pt = CGPoint(x: x, y: y)
                fillPath.addLine(to: pt)
                if i == 0 { strokePath.move(to: pt) } else { strokePath.addLine(to: pt) }
            }
            fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
            fillPath.closeSubpath()
            if fillOpacity > 0 {
                ctx.fill(fillPath, with: .color(color.opacity(fillOpacity)))
            }
            ctx.stroke(strokePath, with: .color(color.opacity(0.75)), lineWidth: 1.0)
        }

        switch channel {
        case .rgb:
            strokeSeries(hist.luminance, color: .white, fillOpacity: 0.16)
            strokeSeries(hist.red, color: .red, fillOpacity: 0)
            strokeSeries(hist.green, color: .green, fillOpacity: 0)
            strokeSeries(hist.blue, color: .blue, fillOpacity: 0)
        case .red:
            strokeSeries(hist.red, color: .red, fillOpacity: 0.25)
        case .green:
            strokeSeries(hist.green, color: .green, fillOpacity: 0.25)
        case .blue:
            strokeSeries(hist.blue, color: .blue, fillOpacity: 0.25)
        }
    }
}

// MARK: - D. 交互式「色阶」直方图 + 黑/灰/白三滑点面板

private struct InteractiveLevelsGraphView: View {
    let histogram: HistogramData?
    let channel: AdjustChannel
    @Binding var levels: ChannelLevels
    let onEditingChanged: (Bool) -> Void

    private enum StopHandle {
        case black, midtone, white
    }

    @State private var activeStop: StopHandle? = nil

    var body: some View {
        VStack(spacing: 4) {
            // 直方图本体
            Canvas { ctx, size in
                let bg = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 7)
                ctx.fill(bg, with: .color(Color.black.opacity(0.32)))

                if let hist = histogram {
                    let bins = hist.luminance.count
                    if bins > 1 {
                        let series: [(values: [Double], color: Color)] = {
                            switch channel {
                            case .rgb:
                                return [
                                    (hist.luminance, .white),
                                    (hist.red, .red),
                                    (hist.green, .green),
                                    (hist.blue, .blue)
                                ]
                            case .red: return [(hist.red, .red)]
                            case .green: return [(hist.green, .green)]
                            case .blue: return [(hist.blue, .blue)]
                            }
                        }()

                        for (idx, entry) in series.enumerated() {
                            var fillPath = Path()
                            var strokePath = Path()
                            fillPath.move(to: CGPoint(x: 0, y: size.height))
                            for i in 0..<bins {
                                let x = CGFloat(i) / CGFloat(bins - 1) * size.width
                                let y = size.height * (1.0 - CGFloat(min(1.0, entry.values[i])) * 0.90)
                                let pt = CGPoint(x: x, y: y)
                                fillPath.addLine(to: pt)
                                if i == 0 { strokePath.move(to: pt) } else { strokePath.addLine(to: pt) }
                            }
                            fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
                            fillPath.closeSubpath()
                            if idx == 0 {
                                ctx.fill(fillPath, with: .color(entry.color.opacity(0.22)))
                            }
                            ctx.stroke(strokePath, with: .color(entry.color.opacity(0.8)), lineWidth: 1.0)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .frame(height: 76)

            // 底部 黑点 / 中间调 / 白点 可拖拽轨道
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let bx = CGFloat(levels.black) * w
                let wx = CGFloat(levels.white) * w
                let mx = CGFloat(levels.black + (levels.white - levels.black) * levels.midtone) * w

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.14))
                        .frame(height: 2)

                    stopDroplet(fill: Color.black, stroke: Color.secondary)
                        .offset(x: max(0, min(w - 12, bx - 6)))

                    stopDroplet(fill: Color.gray, stroke: Color.white.opacity(0.75))
                        .offset(x: max(0, min(w - 12, mx - 6)))

                    stopDroplet(fill: Color.white.opacity(0.9), stroke: Color.secondary)
                        .offset(x: max(0, min(w - 12, wx - 6)))
                }
                .frame(height: 16)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let x = max(0, min(w, drag.location.x))
                            if activeStop == nil {
                                onEditingChanged(true)
                                let dists: [(StopHandle, CGFloat)] = [
                                    (.black, abs(x - bx)),
                                    (.midtone, abs(x - mx)),
                                    (.white, abs(x - wx))
                                ]
                                activeStop = dists.min(by: { $0.1 < $1.1 })?.0 ?? .midtone
                            }

                            let normX = Double(x / w)
                            var next = levels
                            switch activeStop {
                            case .black:
                                next.black = max(0.0, min(next.white - 0.05, normX))
                            case .white:
                                next.white = min(1.0, max(next.black + 0.05, normX))
                            case .midtone, .none:
                                let span = max(0.05, next.white - next.black)
                                next.midtone = max(0.10, min(0.90, (normX - next.black) / span))
                            }
                            levels = next
                        }
                        .onEnded { _ in
                            activeStop = nil
                            onEditingChanged(false)
                        }
                )
            }
            .frame(height: 16)
        }
    }

    private func stopDroplet(fill: Color, stroke: Color) -> some View {
        Circle()
            .fill(fill)
            .overlay(Circle().strokeBorder(stroke, lineWidth: 1.2))
            .frame(width: 12, height: 12)
            .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
    }
}

// MARK: - E. 高级编辑内嵌同步富文本输入框（支持局部选中文字并应用加粗/斜体/下划线/删除线/上标/下标）

struct RichSyncTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var spans: [TextStyleSpan]
    @Binding var selectionRange: NSRange
    let familyName: String
    let baseBold: Bool
    let baseItalic: Bool
    let onSyncContentAndSpans: (String, [TextStyleSpan]) -> Void
    var onEditingChanged: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let tv = NSTextView()
        tv.delegate = context.coordinator
        tv.isRichText = true
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.textContainer?.widthTracksTextView = true
        tv.insertionPointColor = NSColor.labelColor

        applyAttributedText(to: tv, coord: context.coordinator, preserveSelection: false)
        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let tv = nsView.documentView as? NSTextView else { return }
        let coord = context.coordinator
        coord.parent = self
        tv.insertionPointColor = NSColor.labelColor

        if tv.hasMarkedText() {
            return
        }

        let needsRebuild = tv.string != text
            || coord.lastText != text
            || coord.lastSpans != spans
            || coord.lastFontName != familyName
            || coord.lastBold != baseBold
            || coord.lastItalic != baseItalic

        if needsRebuild {
            applyAttributedText(to: tv, coord: coord, preserveSelection: true)
        }
    }

    private func applyAttributedText(to tv: NSTextView, coord: Coordinator, preserveSelection: Bool) {
        coord.isApplyingExternalUpdate = true
        let fallbackSel = tv.selectedRange()
        let attr = AnnotationRenderer.buildAttributedString(
            text: text,
            familyName: familyName,
            pointSize: 13.0,
            baseBold: baseBold,
            baseItalic: baseItalic,
            spans: spans,
            color: NSColor.labelColor,
            shadow: nil
        )
        if let storage = tv.textStorage {
            if storage.string == text {
                if !storage.isEqual(to: attr) {
                    storage.beginEditing()
                    let fullRange = NSRange(location: 0, length: storage.length)
                    attr.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
                        storage.setAttributes(attrs, range: range)
                    }
                    storage.endEditing()
                }
            } else {
                storage.setAttributedString(attr)
            }
        }

        let utf16Len = (text as NSString).length
        let candidate = preserveSelection ? (selectionRange.location <= utf16Len ? selectionRange : fallbackSel) : NSRange(location: utf16Len, length: 0)
        let loc = max(0, min(utf16Len, candidate.location))
        let len = max(0, min(utf16Len - loc, candidate.length))
        tv.setSelectedRange(NSRange(location: loc, length: len))

        let baseFont = AnnotationRenderer.resolvedFont(
            familyName: familyName,
            size: 13.0,
            isBold: baseBold,
            isItalic: baseItalic
        )
        let panelTyping: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            AnnotationRenderer.richBoldKey: baseBold,
            AnnotationRenderer.richItalicKey: baseItalic,
            AnnotationRenderer.richScriptKey: TextScriptStyle.normal.rawValue
        ]
        tv.typingAttributes = panelTyping

        coord.lastText = text
        coord.lastSpans = spans
        coord.lastFontName = familyName
        coord.lastBold = baseBold
        coord.lastItalic = baseItalic
        coord.isApplyingExternalUpdate = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RichSyncTextEditor
        var isApplyingExternalUpdate: Bool = false
        var lastText: String = ""
        var lastSpans: [TextStyleSpan] = []
        var lastFontName: String = ""
        var lastBold: Bool = false
        var lastItalic: Bool = false

        init(parent: RichSyncTextEditor) {
            self.parent = parent
        }

        func textDidBeginEditing(_ notification: Notification) {
            guard !isApplyingExternalUpdate else { return }
            parent.onEditingChanged?(true)
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingExternalUpdate, let tv = notification.object as? NSTextView else { return }
            let str = tv.string
            let extracted = AnnotationRenderer.extractStyleSpans(from: tv.attributedString())
            let sel = tv.selectedRange()
            lastText = str
            lastSpans = extracted
            parent.onSyncContentAndSpans(str, extracted)
            if parent.selectionRange != sel {
                parent.selectionRange = sel
            }
        }

        func textDidEndEditing(_ notification: Notification) {
            guard !isApplyingExternalUpdate else { return }
            parent.onEditingChanged?(false)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplyingExternalUpdate, let tv = notification.object as? NSTextView else { return }
            let sel = tv.selectedRange()
            if parent.selectionRange != sel {
                DispatchQueue.main.async {
                    if self.parent.selectionRange != sel {
                        self.parent.selectionRange = sel
                    }
                }
            }
        }
    }
}
