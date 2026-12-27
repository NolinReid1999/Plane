import AppKit
import SwiftUI

enum LiteViewLayout {
    /// 普通模式 [边栏|网格] 胶囊与标注模式 [撤销|前进] 胶囊共用固定宽度，使两者右侧的缩放按钮位置与展开尺寸完全一致
    static let leftGroupFixedWidth: CGFloat = 86
    static let collapsedZoomWidth: CGFloat = 38
    static let expandedZoomWidth: CGFloat = 140
}

// MARK: - 1. Apple 原生液态玻璃缩放滑块胶囊 (1:1 像素级复刻 Apple 原生设计，悬停/拖拽时胶囊内部拇指正上方淡入百分比)

struct StandaloneZoomPill: View {
    @ObservedObject var vm: AppViewModel
    var fixedWidth: CGFloat? = nil

    @State private var isHovering: Bool = false

    private let trackWidth: CGFloat = 72
    private let thumbWidth: CGFloat = 17.0

    var body: some View {
        let showPercentage = isHovering || vm.isUserDraggingZoomSlider
        let clampedVal = max(0.0, min(CGFloat(vm.normalizedZoomSlider), 1.0))
        let availableTravel = max(trackWidth - thumbWidth, 1.0)
        let thumbCenterX = thumbWidth / 2 + clampedVal * availableTravel

        HStack(spacing: 6) {
            // 缩小按钮 (⌘-) - 严格垂直居中于 38pt 胶囊，颜色与其他工具栏按钮自适应一致
            Button(action: vm.stepZoomOut) {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("缩小 (⌘-)")

            // AppKit 原生轨道滑块：重写 mouseDownCanMoveWindow = false 彻底阻断窗口联动拖动，并实现 120fps 顺滑响应
            NativeZoomSliderTrack(
                value: vm.normalizedZoomSlider,
                onValueChanged: { newRatio in
                    vm.normalizedZoomSlider = newRatio
                },
                onDraggingChanged: { dragging in
                    vm.isUserDraggingZoomSlider = dragging
                },
                onDoubleClick: {
                    vm.zoomToFit()
                }
            )
            .frame(width: trackWidth, height: 38)
            .overlay(alignment: .topLeading) {
                Text(vm.zoomPercentageString)
                    .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.primary.opacity(0.90))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: 36, alignment: .center)
                    .offset(x: max(-4, min(thumbCenterX - 18, trackWidth - 32)), y: 1.5)
                    .opacity(showPercentage ? 1.0 : 0.0)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.16), value: showPercentage)
            }
            .help("双击重置为自适应")

            // 放大按钮 (⌘+) - 严格垂直居中于 38pt 胶囊
            Button(action: vm.stepZoomIn) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("放大 (⌘+)")
        }
        .padding(.horizontal, 9)
        .frame(width: fixedWidth, height: 38)
        .blocksWindowDrag()
        .glassEffect(.regular, in: .capsule)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.16)) {
                isHovering = hovering
            }
        }
    }
}

/// AppKit 原生高精度缩放滑块（独占 trackEvents 事件循环 + 锁死屏幕坐标轨道，绝不触发窗口拖动、绝不闪烁）
final class ZoomSliderTrackNSView: NSView {
    var value: Double = 0.0
    var isDragging: Bool = false
    var onValueChanged: ((Double) -> Void)?
    var onDraggingChanged: ((Bool) -> Void)?
    var onDoubleClick: (() -> Void)?

    private let trackHeight: CGFloat = 4.0
    private let thumbWidth: CGFloat = 17.0
    private let thumbHeight: CGFloat = 11.0

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width
        let h = bounds.height
        let midY = h * 0.5
        let clamped = CGFloat(max(0.0, min(value, 1.0)))
        let availableTravel = max(w - thumbWidth, 1.0)
        let thumbCenterX = thumbWidth * 0.5 + clamped * availableTravel

        // 1. 自适应浅/深色半透明底轨
        let bgRect = CGRect(x: 0, y: midY - trackHeight * 0.5, width: w, height: trackHeight)
        let bgPath = CGPath(roundedRect: bgRect, cornerWidth: trackHeight * 0.5, cornerHeight: trackHeight * 0.5, transform: nil)
        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.18).cgColor)
        ctx.addPath(bgPath)
        ctx.fillPath()

        // 2. Apple 蓝高亮激活轨道
        let fillW = max(thumbCenterX, trackHeight)
        let fillRect = CGRect(x: 0, y: midY - trackHeight * 0.5, width: fillW, height: trackHeight)
        let fillPath = CGPath(roundedRect: fillRect, cornerWidth: trackHeight * 0.5, cornerHeight: trackHeight * 0.5, transform: nil)
        ctx.setFillColor(NSColor.systemBlue.cgColor)
        ctx.addPath(fillPath)
        ctx.fillPath()

        // 3. 纯白药丸滑块拇指 + 柔和阴影
        let thumbRect = CGRect(
            x: thumbCenterX - thumbWidth * 0.5,
            y: midY - thumbHeight * 0.5,
            width: thumbWidth,
            height: thumbHeight
        )
        let thumbPath = CGPath(roundedRect: thumbRect, cornerWidth: thumbHeight * 0.5, cornerHeight: thumbHeight * 0.5, transform: nil)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -1),
            blur: 2.5,
            color: NSColor.black.withAlphaComponent(0.35).cgColor
        )
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.addPath(thumbPath)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func ratio(forScreenX screenX: CGFloat, trackMinScreenX: CGFloat, travel: CGFloat) -> Double {
        let relX = screenX - (trackMinScreenX + thumbWidth * 0.5)
        return Double(max(0.0, min(relX / max(travel, 1.0), 1.0)))
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        guard let win = window else { return }

        isDragging = true
        onDraggingChanged?(true)

        // 在按下瞬间锁定轨道的屏幕绝对坐标，整个拖拽过程只依据物理鼠标屏幕 X 计算，彻底免疫任何坐标抖动
        let rectInWin = convert(bounds, to: nil)
        let rectOnScreen = win.convertToScreen(rectInWin)
        let trackMinScreenX = rectOnScreen.minX
        let travel = max(rectOnScreen.width - thumbWidth, 1.0)

        func applyMouseX(_ screenX: CGFloat, force: Bool) {
            let r = ratio(forScreenX: screenX, trackMinScreenX: trackMinScreenX, travel: travel)
            if force || abs(r - value) > 0.0005 {
                value = r
                needsDisplay = true
                displayIfNeeded()
                onValueChanged?(r)
            }
        }

        applyMouseX(NSEvent.mouseLocation.x, force: true)

        win.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { trackEvent, stop in
            guard let trackEvent else {
                stop.pointee = true
                return
            }
            applyMouseX(NSEvent.mouseLocation.x, force: false)
            if trackEvent.type == .leftMouseUp || (NSEvent.pressedMouseButtons & 0x1) == 0 {
                stop.pointee = true
            }
        }

        isDragging = false
        onDraggingChanged?(false)
    }
}

private struct NativeZoomSliderTrack: NSViewRepresentable {
    let value: Double
    let onValueChanged: (Double) -> Void
    let onDraggingChanged: (Bool) -> Void
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> ZoomSliderTrackNSView {
        let view = ZoomSliderTrackNSView()
        view.value = value
        view.onValueChanged = onValueChanged
        view.onDraggingChanged = onDraggingChanged
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: ZoomSliderTrackNSView, context: Context) {
        nsView.onValueChanged = onValueChanged
        nsView.onDraggingChanged = onDraggingChanged
        nsView.onDoubleClick = onDoubleClick
        if !nsView.isDragging && abs(nsView.value - value) > 0.0005 {
            nsView.value = value
            nsView.needsDisplay = true
        }
    }
}

/// 通用 AppKit 独占事件追踪滑块（用于标注栏粗细、橡皮擦、透明度与录屏标注工具栏，绝不拖动窗口且零闪烁）
final class NativeInlineSliderNSView: NSView {
    var minValue: Double = 0
    var maxValue: Double = 1
    var currentValue: Double = 0.5
    var isDragging: Bool = false
    var onValueChanged: ((Double) -> Void)?
    var onEditingChanged: ((Bool) -> Void)?

    private let trackHeight: CGFloat = 3.5
    private let thumbDiameter: CGFloat = 13.0

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var normalized: CGFloat {
        let span = max(1e-9, maxValue - minValue)
        return CGFloat(max(0.0, min(1.0, (currentValue - minValue) / span)))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width
        let h = bounds.height
        let midY = h * 0.5
        let travel = max(w - thumbDiameter, 1.0)
        let thumbCenterX = thumbDiameter * 0.5 + normalized * travel

        let bgRect = CGRect(x: 0, y: midY - trackHeight * 0.5, width: w, height: trackHeight)
        let bgPath = CGPath(roundedRect: bgRect, cornerWidth: trackHeight * 0.5, cornerHeight: trackHeight * 0.5, transform: nil)
        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.18).cgColor)
        ctx.addPath(bgPath)
        ctx.fillPath()

        let fillW = max(thumbCenterX, trackHeight)
        let fillRect = CGRect(x: 0, y: midY - trackHeight * 0.5, width: fillW, height: trackHeight)
        let fillPath = CGPath(roundedRect: fillRect, cornerWidth: trackHeight * 0.5, cornerHeight: trackHeight * 0.5, transform: nil)
        ctx.setFillColor(NSColor.controlAccentColor.cgColor)
        ctx.addPath(fillPath)
        ctx.fillPath()

        let thumbRect = CGRect(
            x: thumbCenterX - thumbDiameter * 0.5,
            y: midY - thumbDiameter * 0.5,
            width: thumbDiameter,
            height: thumbDiameter
        )
        let thumbPath = CGPath(ellipseIn: thumbRect, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -0.8), blur: 2.0, color: NSColor.black.withAlphaComponent(0.32).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.addPath(thumbPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(0.5)
        ctx.addPath(thumbPath)
        ctx.strokePath()
    }

    override func mouseDown(with event: NSEvent) {
        guard let win = window else { return }
        isDragging = true
        onEditingChanged?(true)

        let rectInWin = convert(bounds, to: nil)
        let rectOnScreen = win.convertToScreen(rectInWin)
        let trackMinScreenX = rectOnScreen.minX
        let travel = max(rectOnScreen.width - thumbDiameter, 1.0)
        let span = max(1e-9, maxValue - minValue)

        func applyMouseX(_ screenX: CGFloat, force: Bool) {
            let rel = Double(max(0.0, min((screenX - (trackMinScreenX + thumbDiameter * 0.5)) / travel, 1.0)))
            let nextVal = minValue + rel * span
            if force || abs(nextVal - currentValue) > span * 0.0005 {
                currentValue = nextVal
                needsDisplay = true
                displayIfNeeded()
                onValueChanged?(nextVal)
            }
        }

        applyMouseX(NSEvent.mouseLocation.x, force: true)

        win.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { trackEvent, stop in
            guard let trackEvent else {
                stop.pointee = true
                return
            }
            applyMouseX(NSEvent.mouseLocation.x, force: false)
            if trackEvent.type == .leftMouseUp || (NSEvent.pressedMouseButtons & 0x1) == 0 {
                stop.pointee = true
            }
        }

        isDragging = false
        onEditingChanged?(false)
    }
}

struct NativeInlineSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var onEditingChanged: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> NativeInlineSliderNSView {
        let view = NativeInlineSliderNSView()
        view.minValue = range.lowerBound
        view.maxValue = range.upperBound
        view.currentValue = value
        view.onValueChanged = { next in
            value = next
        }
        view.onEditingChanged = onEditingChanged
        return view
    }

    func updateNSView(_ nsView: NativeInlineSliderNSView, context: Context) {
        nsView.minValue = range.lowerBound
        nsView.maxValue = range.upperBound
        nsView.onValueChanged = { next in
            value = next
        }
        nsView.onEditingChanged = onEditingChanged
        if !nsView.isDragging && abs(nsView.currentValue - value) > 1e-6 {
            nsView.currentValue = value
            nsView.needsDisplay = true
        }
    }
}

// MARK: - 3. 标注模式左侧：撤销 / 前进胶囊（与普通界面边栏+网格胶囊等宽）

struct AnnotationUndoRedoPill: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        HStack(spacing: 2) {
            Button {
                vm.undoAnnotation()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(vm.canUndo ? Color.primary : Color.secondary.opacity(0.45))
                    .frame(width: 36, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!vm.canUndo)
            .help("撤销 (⌘Z)")

            Button {
                vm.redoAnnotation()
            } label: {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(vm.canRedo ? Color.primary : Color.secondary.opacity(0.45))
                    .frame(width: 36, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!vm.canRedo)
            .help("前进 (⇧⌘Z)")
        }
        .padding(.horizontal, 6)
        .frame(width: LiteViewLayout.leftGroupFixedWidth, height: 38)
        .blocksWindowDrag()
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// 标注与高级编辑模式左侧：缩放按钮默认收起为放大镜+号圆按钮，悬停时向右展开并刚好覆盖右侧撤销/前进按钮
struct SwappedZoomAndUndoRedoCluster: View {
    @ObservedObject var vm: AppViewModel
    @State private var isHoveringZoom: Bool = false
    @State private var isHoveringButton: Bool = false
    @State private var isHoveringPill: Bool = false
    @State private var collapseGeneration: Int = 0

    private let clusterSpacing: CGFloat = 8
    /// 收起圆按钮(38) + 间距(8) + 撤销前进胶囊(86) = 132pt，展开后左右边缘精准对齐
    private var expandedCoverWidth: CGFloat {
        LiteViewLayout.collapsedZoomWidth + clusterSpacing + LiteViewLayout.leftGroupFixedWidth
    }

    private var isZoomExpanded: Bool {
        isHoveringZoom || vm.isUserDraggingZoomSlider
    }

    private func updateHoverState(button: Bool? = nil, pill: Bool? = nil) {
        if let button { isHoveringButton = button }
        if let pill { isHoveringPill = pill }
        collapseGeneration &+= 1
        if isHoveringButton || isHoveringPill {
            if !isHoveringZoom {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                    isHoveringZoom = true
                }
            }
        } else {
            let gen = collapseGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                guard collapseGeneration == gen,
                      !isHoveringButton,
                      !isHoveringPill,
                      !vm.isUserDraggingZoomSlider else { return }
                withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                    isHoveringZoom = false
                }
            }
        }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(spacing: clusterSpacing) {
                // 左侧收起态：仅保留放大镜+号图标圆按钮
                Button(action: vm.stepZoomIn) {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(Color.primary)
                        .frame(width: LiteViewLayout.collapsedZoomWidth, height: 38)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .opacity(isZoomExpanded ? 0 : 1)
                .allowsHitTesting(!isZoomExpanded)
                .help("缩放（悬停展开滑块）")
                .onHover { hovering in
                    updateHoverState(button: hovering)
                }

                // 右侧撤销/前进胶囊（缩放展开时被平滑盖住）
                AnnotationUndoRedoPill(vm: vm)
                    .opacity(isZoomExpanded ? 0 : 1)
                    .allowsHitTesting(!isZoomExpanded)
            }

            // 悬停或拖动滑块时向右展开，宽度刚好覆盖到撤销/前进按钮右边缘
            if isZoomExpanded {
                StandaloneZoomPill(vm: vm, fixedWidth: expandedCoverWidth)
                    .onHover { hovering in
                        updateHoverState(pill: hovering)
                    }
                    .transition(
                        .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.92, anchor: .leading)),
                            removal: .opacity.combined(with: .scale(scale: 0.94, anchor: .leading))
                        )
                    )
                    .zIndex(5)
            }
        }
        .frame(width: expandedCoverWidth, height: 38, alignment: .leading)
        .blocksWindowDrag()
        .onChange(of: vm.isUserDraggingZoomSlider) { _, dragging in
            if !dragging {
                updateHoverState()
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.84), value: isZoomExpanded)
    }
}

// MARK: - 4. 标注模式右侧竖向工具栏（6 个常用工具一组 + 下方独立「高级编辑」按钮一组）

struct AnnotationVerticalToolbarPill: View {
    @ObservedObject var vm: AppViewModel
    @StateObject private var lineHover = HoverMenuState()
    @StateObject private var shapeHover = HoverMenuState()

    private let lineToolsLeftToRight: [AnnotationTool] = [.line, .doubleArrow, .arrow]
    private let shapeToolsLeftToRight: [AnnotationTool] = [.triangle, .ellipse, .rectangle]

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            // 第一组：常用标注按钮（线条、图形、文字批注、画笔、橡皮、马赛克、裁剪与旋转）
            VStack(alignment: .trailing, spacing: 4) {
                // 1. 线条按钮（悬停向左展开覆盖原位：直线、双箭头、单箭头[原位]）
                leftwardExpandingSlot(
                    currentTool: vm.activeLineGroupTool,
                    isGroupActive: vm.activeAnnotationTool.isLineGroupTool,
                    toolsLeftToRight: lineToolsLeftToRight,
                    hoverState: lineHover,
                    otherHoverState: shapeHover
                )
                .zIndex(lineHover.isPresented ? 30 : 1)

                // 2. 图形按钮（悬停向左展开覆盖原位：从右向左为 方形[默认]、椭圆、三角形）
                leftwardExpandingSlot(
                    currentTool: vm.activeShapeGroupTool,
                    isGroupActive: vm.activeAnnotationTool.isShapeGroupTool,
                    toolsLeftToRight: shapeToolsLeftToRight,
                    hoverState: shapeHover,
                    otherHoverState: lineHover
                )
                .zIndex(shapeHover.isPresented ? 30 : 1)

                // 3. 文字批注
                toolButton(.text)

                // 3.5 添加序号（位于文本工具旁，替换原插入图片按钮）
                toolButton(.stepNumber, helpOverride: "添加序号")

                // 4. 马赛克
                toolButton(.mosaic)

                // 5. 裁剪和旋转
                toolButton(.crop, iconOverride: "crop.rotate", helpOverride: "裁剪与旋转")

                // 6. 画笔按钮（直接点击，不再展开）
                toolButton(.pen, helpOverride: "画笔")

                // 7. 橡皮按钮（位于画笔下方）
                toolButton(.eraser)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .background(alignment: .trailing) {
                Color.clear
                    .frame(width: 38)
                    .glassEffect(.regular.interactive(), in: .capsule)
            }
            .zIndex(2)

            // 第二组：独立「高级编辑」按钮
            HStack(spacing: 0) {
                Button(action: vm.onTapEditButton) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(vm.isEditButtonHighlighted ? Color.accentColor : Color.primary)
                        .frame(width: 38, height: 38)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .frame(width: 38, height: 38)
            .glassEffect(
                vm.isEditButtonHighlighted
                    ? .regular.tint(.accentColor).interactive()
                    : .regular.interactive(),
                in: .circle
            )
            .help("高级编辑")
            .zIndex(1)
        }
        .blocksWindowDrag()
    }

    private func leftwardExpandingSlot(
        currentTool: AnnotationTool,
        isGroupActive: Bool,
        toolsLeftToRight: [AnnotationTool],
        hoverState: HoverMenuState,
        otherHoverState: HoverMenuState
    ) -> some View {
        Button {
            vm.selectAnnotationTool(currentTool)
        } label: {
            Image(systemName: currentTool.iconName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isGroupActive ? Color.accentColor : Color.primary)
                .frame(width: 30, height: 30)
                .background(
                    Circle()
                        .fill(isGroupActive ? Color.accentColor.opacity(0.16) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(currentTool.title)
        .background(
            HoverMenuFrameProbe { view in
                hoverState.triggerNSView = view
            }
        )
        .onHover { hovering in
            if hovering { otherHoverState.closeImmediately() }
            hoverState.setTriggerHovered(hovering)
        }
        .frame(width: 30, height: 30, alignment: .trailing)
        .overlay(alignment: .trailing) {
            if hoverState.isPresented {
                HStack(spacing: 6) {
                    ForEach(toolsLeftToRight) { tool in
                        let active = vm.activeAnnotationTool == tool
                        Button {
                            let didSwitch = (vm.activeAnnotationTool != tool)
                            vm.selectAnnotationTool(tool)
                            if didSwitch {
                                hoverState.closeImmediately()
                            }
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(active ? Color.accentColor.opacity(0.16) : Color.clear)
                                    .frame(width: 30, height: 30)
                                Image(systemName: tool.iconName)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                            }
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(tool.title)
                    }
                }
                .padding(.horizontal, 4)
                .frame(height: 38)
                .fixedSize()
                .background(
                    HoverMenuFrameProbe { view in
                        hoverState.popoverNSView = view
                    }
                )
                .glassEffect(.regular.interactive(), in: .capsule)
                .offset(x: 4)
                .onHover { hovering in
                    hoverState.setPopoverHovered(hovering)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
            }
        }
        .animation(.easeOut(duration: 0.16), value: hoverState.isPresented)
    }

    private func toolButton(_ tool: AnnotationTool, iconOverride: String? = nil, helpOverride: String? = nil) -> some View {
        let active = vm.activeAnnotationTool == tool
        return Button {
            HoverMenuCoordinator.shared.closeAll()
            vm.selectAnnotationTool(tool)
        } label: {
            Image(systemName: iconOverride ?? tool.iconName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .frame(width: 30, height: 30)
                .background(
                    Circle()
                        .fill(active ? Color.accentColor.opacity(0.16) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(helpOverride ?? tool.title)
    }
}

// MARK: - 5. 悬停自动展开下拉浮层辅助器（全局单菜单互斥 + 真实光标命中校验，彻底杜绝关闭后幽灵重开）

/// 用于获取触发按钮与弹窗内容的底层 NSView，结合 NSEvent.mouseLocation 做物理光标命中校验
private struct HoverMenuFrameProbe: NSViewRepresentable {
    let onResolve: (NSView) -> Void

    func makeNSView(context: Context) -> ProbeNSView {
        let view = ProbeNSView()
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: ProbeNSView, context: Context) {
        nsView.onResolve = onResolve
        DispatchQueue.main.async {
            onResolve(nsView)
        }
    }

    final class ProbeNSView: NSView {
        var onResolve: ((NSView) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onResolve?(self)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

@MainActor
final class HoverMenuCoordinator {
    static let shared = HoverMenuCoordinator()

    private let menus = NSHashTable<HoverMenuState>.weakObjects()
    private var extraCloseHandlers: [UUID: () -> Void] = [:]
    weak var activeMenu: HoverMenuState?

    private init() {}

    func register(_ menu: HoverMenuState) {
        menus.add(menu)
    }

    func registerExtraCloseHandler(id: UUID, handler: @escaping () -> Void) {
        extraCloseHandlers[id] = handler
    }

    func unregisterExtraCloseHandler(id: UUID) {
        extraCloseHandlers.removeValue(forKey: id)
    }

    /// 立即关闭除 `active` 以外的全部悬停菜单；若此前有其他已展开的菜单则返回 true
    @discardableResult
    func closeAllExcept(_ active: HoverMenuState?) -> Bool {
        var closedPresentedMenu = false
        for menu in menus.allObjects where menu !== active {
            if menu.isPresented {
                closedPresentedMenu = true
            }
            menu.closeImmediately()
        }
        if let active {
            activeMenu = active
            for handler in extraCloseHandlers.values {
                handler()
            }
        } else {
            activeMenu = nil
        }
        return closedPresentedMenu
    }

    func closeAll() {
        closeAllExcept(nil)
        for handler in extraCloseHandlers.values {
            handler()
        }
    }
}

@MainActor
final class HoverMenuState: ObservableObject {
    @Published var isPresented: Bool = false {
        didSet {
            if !isPresented {
                openTask?.cancel()
                openTask = nil
                closeTask?.cancel()
                closeTask = nil
                watchdogTask?.cancel()
                watchdogTask = nil
                isTriggerHovered = false
                isPopoverHovered = false
                popoverNSView = nil
                if HoverMenuCoordinator.shared.activeMenu === self {
                    HoverMenuCoordinator.shared.activeMenu = nil
                }
            } else {
                HoverMenuCoordinator.shared.activeMenu = self
                startWatchdog()
            }
        }
    }

    weak var triggerNSView: NSView?
    weak var popoverNSView: NSView?

    private var isTriggerHovered: Bool = false
    private var isPopoverHovered: Bool = false
    private var openTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?

    init() {
        HoverMenuCoordinator.shared.register(self)
    }

    /// 校验物理鼠标光标是否真正位于触发按钮范围内（过滤 NSPopover 开关时 AppKit 误发的虚假 onHover(true)）
    var isMouseActuallyInsideTrigger: Bool {
        guard let view = triggerNSView,
              let window = view.window,
              window.isVisible,
              view.bounds.width > 1,
              view.bounds.height > 1 else {
            return isTriggerHovered
        }
        let mouseScreen = NSEvent.mouseLocation
        let rectInWin = view.convert(view.bounds, to: nil)
        let rectOnScreen = window.convertToScreen(rectInWin)
        return rectOnScreen.insetBy(dx: -2, dy: -2).contains(mouseScreen)
    }

    /// 校验物理鼠标光标是否真正位于当前已展开的二级弹窗/胶囊内（包含 NSPopover 箭头区域）
    var isMouseActuallyInsidePopover: Bool {
        guard isPresented else { return false }
        if let popView = popoverNSView,
           let popWin = popView.window,
           popWin.isVisible,
           popView.bounds.width > 1,
           popView.bounds.height > 1 {
            let mouseScreen = NSEvent.mouseLocation
            if let trigWin = triggerNSView?.window, popWin !== trigWin {
                if popWin.frame.insetBy(dx: -4, dy: -4).contains(mouseScreen) {
                    return true
                }
            }
            let rectInWin = popView.convert(popView.bounds, to: nil)
            let rectOnScreen = popWin.convertToScreen(rectInWin)
            return rectOnScreen.insetBy(dx: -8, dy: -8).contains(mouseScreen)
        }
        return isPopoverHovered
    }

    func setTriggerHovered(_ hovered: Bool) {
        if hovered {
            // 若物理光标并不在该触发按钮上（如其他弹窗关闭瞬间的虚假事件），直接忽略
            guard isMouseActuallyInsideTrigger else {
                isTriggerHovered = false
                return
            }
            isTriggerHovered = true
            closeTask?.cancel()
            closeTask = nil

            let hadOtherPresented = HoverMenuCoordinator.shared.closeAllExcept(self)
            guard !isPresented else { return }

            openTask?.cancel()
            let delayNs: UInt64 = hadOtherPresented ? 95_000_000 : 55_000_000
            openTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delayNs)
                guard let self, !Task.isCancelled else { return }
                guard self.isTriggerHovered && self.isMouseActuallyInsideTrigger else {
                    self.isTriggerHovered = false
                    return
                }
                HoverMenuCoordinator.shared.closeAllExcept(self)
                if !self.isPresented {
                    self.isPresented = true
                }
            }
        } else {
            isTriggerHovered = false
            openTask?.cancel()
            openTask = nil
            if isPresented && !isPopoverHovered && !isMouseActuallyInsidePopover {
                scheduleClose()
            }
        }
    }

    func setPopoverHovered(_ hovered: Bool) {
        // 严禁在菜单已关闭或正在关闭时通过弹窗 onHover(true) 重新打开菜单
        guard isPresented else {
            isPopoverHovered = false
            return
        }
        isPopoverHovered = hovered
        if hovered {
            closeTask?.cancel()
            closeTask = nil
        } else if !isTriggerHovered && !isMouseActuallyInsideTrigger {
            scheduleClose()
        }
    }

    func toggleByClick() {
        if isPresented {
            closeImmediately()
        } else {
            openTask?.cancel()
            openTask = nil
            closeTask?.cancel()
            closeTask = nil
            isTriggerHovered = true
            HoverMenuCoordinator.shared.closeAllExcept(self)
            isPresented = true
        }
    }

    func closeImmediately() {
        openTask?.cancel()
        openTask = nil
        closeTask?.cancel()
        closeTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        isTriggerHovered = false
        isPopoverHovered = false
        popoverNSView = nil
        if HoverMenuCoordinator.shared.activeMenu === self {
            HoverMenuCoordinator.shared.activeMenu = nil
        }
        if isPresented {
            isPresented = false
        }
    }

    private func scheduleClose() {
        closeTask?.cancel()
        closeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let self, !Task.isCancelled, self.isPresented else { return }
            if !self.isMouseActuallyInsideTrigger && !self.isMouseActuallyInsidePopover {
                self.closeImmediately()
            }
        }
    }

    /// 展开期间轻量巡检真实鼠标位置，防止 AppKit 因弹窗焦点切换漏发 mouseExited 导致菜单悬停残留
    private func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isPresented {
                try? await Task.sleep(nanoseconds: 110_000_000)
                guard !Task.isCancelled, self.isPresented else { break }
                if let active = HoverMenuCoordinator.shared.activeMenu, active !== self {
                    self.closeImmediately()
                    break
                }
                // 用户正按住左键拖拽内部滑块时暂缓自动收起，避免拖出弹层边界中途关闭
                if (NSEvent.pressedMouseButtons & 0x1) != 0 {
                    continue
                }
                let inTrigger = self.isMouseActuallyInsideTrigger
                let inPopover = self.isMouseActuallyInsidePopover
                if !inTrigger {
                    self.isTriggerHovered = false
                }
                if !inPopover {
                    self.isPopoverHovered = false
                }
                if !inTrigger && !inPopover && self.closeTask == nil {
                    self.scheduleClose()
                }
            }
        }
    }
}

struct HoverDropdownControl<Label: View, PopoverContent: View>: View {
    @StateObject private var hoverState = HoverMenuState()
    let isHoverEnabled: Bool
    let onTap: (() -> Void)?
    let label: () -> Label
    let popoverContent: (@escaping () -> Void) -> PopoverContent

    init(
        isHoverEnabled: Bool = true,
        onTap: (() -> Void)? = nil,
        @ViewBuilder label: @escaping () -> Label,
        @ViewBuilder popoverContent: @escaping (@escaping () -> Void) -> PopoverContent
    ) {
        self.isHoverEnabled = isHoverEnabled
        self.onTap = onTap
        self.label = label
        self.popoverContent = popoverContent
    }

    var body: some View {
        Button {
            if let onTap {
                onTap()
            } else if isHoverEnabled {
                hoverState.toggleByClick()
            }
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .background(
            HoverMenuFrameProbe { view in
                hoverState.triggerNSView = view
            }
        )
        .onHover { hovering in
            if isHoverEnabled {
                hoverState.setTriggerHovered(hovering)
            } else if hoverState.isPresented {
                hoverState.closeImmediately()
            }
        }
        .onChange(of: isHoverEnabled) { _, enabled in
            if !enabled {
                hoverState.closeImmediately()
            }
        }
        .onDisappear {
            hoverState.closeImmediately()
        }
        .popover(
            isPresented: Binding(
                get: { hoverState.isPresented },
                set: { newValue in
                    // 仅允许系统在关闭弹窗时单向回写 false，彻底阻断 SwiftUI PopoverBridge 异步反向将已关闭菜单设为 true
                    if !newValue {
                        hoverState.closeImmediately()
                    }
                }
            ),
            arrowEdge: .bottom
        ) {
            popoverContent {
                hoverState.closeImmediately()
            }
            .background(
                HoverMenuFrameProbe { view in
                    hoverState.popoverNSView = view
                }
            )
            .onHover { hovering in
                if isHoverEnabled {
                    hoverState.setPopoverHovered(hovering)
                }
            }
        }
    }
}

/// 独立隔离的填充透明度滑块弹窗，彻底阻断与主栏粗细滑块的任何状态/布局联动
struct IsolatedFillOpacityPopover: View {
    let opacity: Double
    let onChange: (Double) -> Void
    let onEditingChanged: (Bool) -> Void
    @State private var localValue: Double = 1.0
    @State private var isDragging: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Text("透明度")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            NativeInlineSlider(
                value: Binding(
                    get: { isDragging ? localValue : opacity },
                    set: { next in
                        localValue = next
                        onChange(next)
                    }
                ),
                range: 0.1...1.0,
                onEditingChanged: { editing in
                    isDragging = editing
                    if editing { localValue = opacity }
                    onEditingChanged(editing)
                }
            )
            .id("shape-fill-opacity-slider")
            .frame(width: 110, height: 22)
            Text("\(Int(round((isDragging ? localValue : opacity) * 100)))%")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
        .padding(10)
        .blocksWindowDrag()
        .onAppear { localValue = opacity }
    }
}

// MARK: - 6. 完成按钮左侧水平调整栏（从右向左规范排列）

struct AnnotationAdjustmentBar: View {
    @ObservedObject var vm: AppViewModel
    @State private var angleText: String = "0.0"
    @FocusState private var isAngleFocused: Bool
    @State private var expandedStepStylePopover: StepNumberStyle? = nil
    @State private var stepPopoverRegistrationID = UUID()

    /// 当正在内联编辑文字或选中画布上已有的标注时，调整栏自动切换到对应工具类别
    private var effectiveToolForAdjustmentBar: AnnotationTool {
        if vm.editingTextNormalizedOrigin != nil {
            return .text
        }
        if let selected = vm.selectedAnnotation {
            switch selected.kind {
            case .arrow, .doubleArrow, .line, .curve:
                return .arrow
            case .triangle, .rectangle, .ellipse, .star:
                return .rectangle
            case .watermark:
                return .watermark
            case .spotlight:
                return .spotlight
            case .text:
                return .text
            case .stepNumber:
                return .stepNumber
            case .imageOverlay:
                return .insertImage
            case .freehand, .pencil:
                return .pen
            case .mosaic:
                return .mosaic
            case .eraserPixel:
                return .eraser
            }
        }
        return vm.activeAnnotationTool
    }

    private var hasVisibleAdjustmentControls: Bool {
        switch effectiveToolForAdjustmentBar {
        case .select, .watermark, .spotlight:
            return false
        default:
            return true
        }
    }

    var body: some View {
        Group {
            if hasVisibleAdjustmentControls {
                adjustmentContent
                    .padding(.horizontal, 10)
                    .frame(height: 38)
                    .fixedSize(horizontal: true, vertical: false)
                    .blocksWindowDrag()
                    .glassEffect(.regular, in: .capsule)
                    .id(effectiveToolForAdjustmentBar)
            }
        }
        .onAppear {
            angleText = String(format: "%.1f", vm.editState.freeRotationDegrees)
            HoverMenuCoordinator.shared.registerExtraCloseHandler(id: stepPopoverRegistrationID) {
                expandedStepStylePopover = nil
            }
        }
        .onDisappear {
            HoverMenuCoordinator.shared.unregisterExtraCloseHandler(id: stepPopoverRegistrationID)
            HoverMenuCoordinator.shared.closeAll()
        }
        .onChange(of: vm.editState.freeRotationDegrees) { _, newValue in
            if !isAngleFocused {
                angleText = String(format: "%.1f", newValue)
            }
        }
        .onChange(of: isAngleFocused) { _, focused in
            if !focused {
                commitAngleInput()
            }
        }
        .onChange(of: vm.activeAnnotationTool) { _, _ in
            expandedStepStylePopover = nil
            HoverMenuCoordinator.shared.closeAllExcept(nil)
        }
        .onChange(of: vm.selectedAnnotationID) { _, _ in
            expandedStepStylePopover = nil
            HoverMenuCoordinator.shared.closeAllExcept(nil)
        }
    }

    private var barDivider: some View {
        Divider()
            .frame(height: 16)
            .opacity(0.42)
    }

    // 颜色：5个常用颜色 + 下拉按钮（鼠标悬停展开仿 macOS 原生颜色选择弹窗 + 「显示颜色…」系统面板）
    private var colorPickerGroup: some View {
        let activeColor = vm.selectedAnnotation?.color ?? vm.annotationColor
        let matchesQuickFive = RGBAColor.commonFivePresets.contains { activeColor.isApproximatelyEqual(to: $0.color) }
        return HStack(spacing: 4) {
            ForEach(RGBAColor.commonFivePresets, id: \.name) { preset in
                let isSelected = activeColor.isApproximatelyEqual(to: preset.color)
                Button {
                    HoverMenuCoordinator.shared.closeAll()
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

            HoverDropdownControl {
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
            .help("更多颜色")
        }
    }

    // 粗细：细点（点击变小一个单位）+ 滑块 + 粗点（点击变大一个单位），鼠标悬停有高亮背景提示
    private var strokeWidthGroup: some View {
        let binding = Binding<Double>(
            get: { Double(vm.selectedAnnotation?.lineWidthRatio ?? vm.annotationLineWidthRatio) },
            set: { vm.setAnnotationLineWidth(CGFloat($0)) }
        )
        return HStack(spacing: 3) {
            HoverHighlightDotButton(dotSize: 4.5, helpText: "减小粗细") {
                vm.stepAnnotationLineWidth(delta: -0.0015)
            }

            NativeInlineSlider(
                value: binding,
                range: 0.002...0.018,
                onEditingChanged: { editing in
                    vm.handleContinuousEditChanged(isEditing: editing)
                }
            )
            .id("annotation-stroke-width-slider")
            .frame(width: 58, height: 24)

            HoverHighlightDotButton(dotSize: 10, helpText: "增大粗细") {
                vm.stepAnnotationLineWidth(delta: 0.0015)
            }
        }
    }

    // 线条样式：不显示文字只显示线条样例，悬停展开
    private var lineStyleGroup: some View {
        let currentStyle = vm.selectedAnnotation?.lineStyle ?? vm.annotationLineStyle
        return HoverDropdownControl {
            HStack(spacing: 5) {
                LineSamplePreview(style: currentStyle, width: 24)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .contentShape(Capsule())
        } popoverContent: { close in
            VStack(spacing: 4) {
                ForEach(AnnotationLineStyle.allCases) { style in
                    let active = currentStyle == style
                    Button {
                        vm.setAnnotationLineStyle(style)
                        close()
                    } label: {
                        HStack(spacing: 8) {
                            LineSamplePreview(style: style, width: 58)
                            Image(systemName: "checkmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                                .opacity(active ? 1 : 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(active ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(style.title)
                }
            }
            .padding(8)
        }
        .help("线条样式")
    }

    private var adjustmentContent: some View {
        HStack(spacing: 7) {
            switch effectiveToolForAdjustmentBar {
            case .arrow, .doubleArrow, .line, .curve:
                lineStyleGroup
                barDivider
                strokeWidthGroup
                barDivider
                colorPickerGroup

            case .triangle, .rectangle, .circle, .ellipse, .star:
                fillAndOpacityGroup
                barDivider
                lineStyleGroup
                barDivider
                strokeWidthGroup
                barDivider
                colorPickerGroup

            case .pencil, .pen:
                lineStyleGroup
                barDivider
                strokeWidthGroup
                barDivider
                colorPickerGroup

            case .eraser:
                eraserSizeGroup
                barDivider
                eraserTypeGroup

            case .text:
                boldItalicGroup
                barDivider
                fontFamilyGroup
                fontSizeGroup
                barDivider
                colorPickerGroup

            case .stepNumber:
                stepNumberTypesGroup
                barDivider
                stepNumberSizeGroup
                barDivider
                colorPickerGroup

            case .insertImage:
                imageOverlayOpacityGroup
                barDivider
                Button {
                    vm.promptInsertImageOverlay()
                } label: {
                    Label("插入图片…", systemImage: "photo.badge.plus")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)

            case .mosaic:
                strokeWidthGroup
                barDivider
                mosaicPixelScaleGroup
                barDivider
                mosaicTypeGroup

            case .crop:
                cropAndRotateControls

            case .select, .watermark, .spotlight:
                EmptyView()
            }
        }
    }

    // 填充按钮：点击直接开关填充；仅开启填充后在右侧显示独立下拉按钮，鼠标仅悬停在下拉按钮上才展开百分比滑块
    private var fillAndOpacityGroup: some View {
        let isFilled = vm.selectedAnnotation?.isShapeFilled ?? vm.annotationFillShape
        let opacityVal = Double(vm.selectedAnnotation?.opacity ?? vm.annotationOpacity)
        let opacityPct = Int(round(opacityVal * 100))

        return HStack(spacing: 0) {
            Button {
                vm.setAnnotationFillShape(!isFilled)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isFilled ? "square.fill" : "square")
                        .font(.system(size: 11, weight: .semibold))
                    Text("填充")
                        .font(.system(size: 11, weight: isFilled ? .semibold : .medium))
                    if isFilled {
                        Text("\(opacityPct)%")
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

                HoverDropdownControl {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 20, height: 24)
                        .contentShape(Rectangle())
                } popoverContent: { _ in
                    IsolatedFillOpacityPopover(
                        opacity: opacityVal,
                        onChange: { newVal in
                            vm.setAnnotationOpacity(CGFloat(newVal))
                        },
                        onEditingChanged: { editing in
                            vm.handleContinuousEditChanged(isEditing: editing)
                        }
                    )
                }
                .help("悬停调节填充透明度")
            }
        }
        .background(
            Capsule()
                .fill(isFilled ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
        )
    }

    // MARK: 画笔橡皮擦控件

    private var eraserTypeGroup: some View {
        HStack(spacing: 3) {
            ForEach(EraserMode.allCases) { mode in
                let active = vm.eraserMode == mode
                Button {
                    vm.eraserMode = mode
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: mode.iconName)
                            .font(.system(size: 12, weight: .medium))
                        Text(mode.rawValue)
                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                    }
                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 7)
                    .frame(height: 25)
                    .background(
                        Capsule()
                            .fill(active ? Color.accentColor.opacity(0.16) : Color.clear)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var eraserSizeGroup: some View {
        HStack(spacing: 4) {
            HoverHighlightDotButton(dotSize: 4.5, helpText: "减小橡皮擦") {
                vm.stepEraserWidth(delta: -0.002)
            }

            NativeInlineSlider(
                value: Binding(
                    get: { vm.eraserWidthRatio },
                    set: { vm.setEraserWidth($0) }
                ),
                range: 0.003...0.030
            )
            .frame(width: 68, height: 24)

            HoverHighlightDotButton(dotSize: 10, helpText: "增大橡皮擦") {
                vm.stepEraserWidth(delta: 0.002)
            }
        }
    }

    // MARK: 文本 & 序号控件

    private var fontFamilyGroup: some View {
        let currentFontName = vm.selectedAnnotation?.textAttributes?.fontName ?? vm.textFontName
        return fontFamilyDropdown(currentFontName: currentFontName) { family in
            vm.setTextFontName(family)
        }
    }

    private var stepNumberSizeGroup: some View {
        let activeSize = vm.selectedAnnotation?.stepNumberAttributes?.sizeRatio ?? vm.stepNumberSizeRatio
        let currentDisplaySize = activeSize * 1000.0
        let presets = AppViewModel.commonFontSizes.filter { $0 >= 14 && $0 <= 80 }
        return HStack(spacing: 4) {
            HoverDropdownControl {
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
            } popoverContent: { close in
                VStack(spacing: 2) {
                    ForEach(presets, id: \.self) { sz in
                        let selected = Int(round(currentDisplaySize)) == Int(sz)
                        Button {
                            vm.setStepNumberSizeRatio(sz / 1000.0, recordUndo: true)
                            close()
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
            .help("序号大小")

            Button {
                vm.stepStepNumberSizeRatio(delta: 0.002)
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
                vm.stepStepNumberSizeRatio(delta: -0.002)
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

    private func fontFamilyDropdown(
        currentFontName: String,
        onSelect: @escaping (String) -> Void
    ) -> some View {
        HoverDropdownControl {
            HStack(spacing: 5) {
                Text(currentFontName)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 94, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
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
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(8)
            }
            .frame(width: 220, height: 260)
        }
        .help("选择系统字体")
    }

    /// 常用序号类型，每种右侧配独立展开按钮（点击展开 0–10 供单独添加）
    private var stepNumberTypesGroup: some View {
        let activeStyle = vm.selectedAnnotation?.stepNumberAttributes?.style ?? vm.activeStepStyle
        let activeColor = vm.selectedAnnotation?.color ?? vm.annotationColor
        let activeFont = vm.selectedAnnotation?.stepNumberAttributes?.fontName ?? vm.stepNumberFontName
        let displayNum = vm.pendingManualStepNumber ?? vm.nextStepNumber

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
                        HoverMenuCoordinator.shared.closeAllExcept(nil)
                        expandedStepStylePopover = nil
                        vm.selectStepNumberTool(style: style)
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
                        HoverMenuCoordinator.shared.closeAllExcept(nil)
                        expandedStepStylePopover = (expandedStepStylePopover == style) ? nil : style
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
                            selectedManualNumber: (isSelected ? vm.pendingManualStepNumber : nil),
                            onSelectNumber: { num in
                                vm.selectStepNumberTool(style: style, specificNumber: num)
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

    private var fontSizeGroup: some View {
        let currentFontSize = vm.selectedAnnotation?.textAttributes?.fontSize ?? vm.textFontSize
        return HStack(spacing: 4) {
            HoverDropdownControl {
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
            } popoverContent: { close in
                VStack(spacing: 2) {
                    ForEach(AppViewModel.commonFontSizes, id: \.self) { sz in
                        let selected = Int(round(currentFontSize)) == Int(sz)
                        Button {
                            vm.setTextFontSize(sz)
                            close()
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
            .help("字体大小")

            Button {
                vm.stepTextFontSize(delta: 2)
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
                vm.stepTextFontSize(delta: -2)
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

    private var imageOverlayOpacityGroup: some View {
        HStack(spacing: 6) {
            Text("不透明度")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            NativeInlineSlider(
                value: Binding(
                    get: { Double(vm.selectedAnnotation?.opacity ?? vm.annotationOpacity) },
                    set: { vm.setAnnotationOpacity(CGFloat($0)) }
                ),
                range: 0.1...1.0,
                onEditingChanged: { editing in
                    vm.handleContinuousEditChanged(isEditing: editing)
                }
            )
            .frame(width: 74, height: 24)
        }
    }

    private var boldItalicGroup: some View {
        let flags = vm.activeRichStyleFlags()
        return HStack(spacing: 4) {
            Button {
                vm.toggleTextBold()
            } label: {
                Image(systemName: "bold")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(flags.bold ? Color.accentColor : Color.primary)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(flags.bold ? Color.accentColor.opacity(0.16) : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("加粗")

            Button {
                vm.toggleTextItalic()
            } label: {
                Image(systemName: "italic")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(flags.italic ? Color.accentColor : Color.primary)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(flags.italic ? Color.accentColor.opacity(0.16) : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("斜体")
        }
    }

    // MARK: 马赛克控件

    private var mosaicPixelScaleGroup: some View {
        HStack(spacing: 4) {
            Image(systemName: "square.grid.3x3")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)

            NativeInlineSlider(
                value: Binding(
                    get: { Double(vm.mosaicPixelScaleRatio) },
                    set: { vm.mosaicPixelScaleRatio = CGFloat($0) }
                ),
                range: 0.008...0.060
            )
            .frame(width: 58, height: 24)
            .help("调节马赛克颗粒大小")
        }
    }

    private var mosaicTypeGroup: some View {
        HStack(spacing: 4) {
            ForEach(MosaicStyle.allCases) { style in
                let active = vm.mosaicStyle == style
                Button {
                    vm.mosaicStyle = style
                } label: {
                    Image(systemName: style.iconName)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(active ? Color.accentColor : Color.primary)
                        .frame(width: 28, height: 28)
                        .background(
                            Circle()
                                .fill(active ? Color.accentColor.opacity(0.16) : Color.clear)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(style.title)
            }
        }
    }

    // MARK: 旋转与裁剪合并控件（严格按从右向左顺序：向右90°、向左90°、角度输入框、左右翻转、上下翻转、左右失真、上下失真、常用比例、自由比例）

    private func commitAngleInput() {
        let cleaned = angleText.replacingOccurrences(of: "°", with: "").trimmingCharacters(in: .whitespaces)
        if let val = Double(cleaned), abs(val - vm.editState.freeRotationDegrees) > 0.05 {
            vm.setFreeRotationDegrees(val, recordUndo: true)
        }
        angleText = String(format: "%.1f", vm.editState.freeRotationDegrees)
        isAngleFocused = false
    }

    private var cropAndRotateControls: some View {
        HStack(spacing: 6) {
            // 应用裁剪 / 重置按钮（位于最左侧便于执行裁剪）
            Button {
                commitAngleInput()
                vm.applyDraftCrop()
            } label: {
                Text("应用")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(Capsule().fill(Color.accentColor))
            }
            .buttonStyle(.plain)
            .help("应用当前裁剪区域")

            Button("重置") {
                isAngleFocused = false
                vm.resetCropAndRotation()
                angleText = String(format: "%.1f", vm.editState.freeRotationDegrees)
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .help("重置裁剪与旋转角度")

            barDivider

            // 自由比例裁剪 + 多个常用比例裁剪（悬停/点击也可快速切换）
            HStack(spacing: 2) {
                ForEach(CropAspectPreset.allCases) { preset in
                    let active = vm.cropAspectPreset == preset
                    let labelText: String = {
                        guard vm.isCropAspectPortrait, preset.ratio != nil else { return preset.rawValue }
                        let parts = preset.rawValue.split(separator: ":")
                        return parts.count == 2 ? "\(parts[1]):\(parts[0])" : preset.rawValue
                    }()
                    Button {
                        vm.setCropAspectPreset(preset)
                    } label: {
                        Text(labelText)
                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? Color.accentColor : Color.primary)
                            .padding(.horizontal, 6)
                            .frame(height: 24)
                            .background(
                                Capsule()
                                    .fill(active ? Color.accentColor.opacity(0.16) : Color.clear)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            barDivider

            // 上下翻转
            Button {
                vm.flipVertical()
            } label: {
                Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("上下翻转")

            // 左右翻转
            Button {
                vm.flipHorizontal()
            } label: {
                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("左右翻转")

            // 实时旋转角度文本框（可输入）
            HStack(spacing: 1) {
                TextField("0", text: $angleText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 36)
                    .focused($isAngleFocused)
                    .onSubmit {
                        commitAngleInput()
                    }
                Text("°")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
                    )
            )
            .help("实时旋转角度（可输入数值回车）")

            // 向左旋转 90°
            Button {
                vm.rotateLeft90()
            } label: {
                Image(systemName: "rotate.left")
                    .font(.system(size: 14.5, weight: .medium))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("向左旋转 90°")

            // 向右旋转 90°（最右侧）
            Button {
                vm.rotateRight90()
            } label: {
                Image(systemName: "rotate.right")
                    .font(.system(size: 14.5, weight: .medium))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("向右旋转 90°")
        }
    }
}

struct HoverHighlightDotButton: View {
    let dotSize: CGFloat
    let helpText: String
    let action: () -> Void
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(isHovered ? Color.accentColor : Color.primary.opacity(0.82))
                .frame(width: dotSize, height: dotSize)
                .scaleEffect(isHovered ? 1.15 : 1.0)
                .frame(width: 22, height: 22)
                .background(
                    Circle()
                        .fill(isHovered ? Color.primary.opacity(0.14) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .help(helpText)
    }
}

struct LineSamplePreview: View {
    let style: AnnotationLineStyle
    let width: CGFloat

    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            path.move(to: CGPoint(x: 2, y: size.height * 0.5))
            path.addLine(to: CGPoint(x: size.width - 2, y: size.height * 0.5))
            let dash: [CGFloat]
            switch style {
            case .solid: dash = []
            case .dashed: dash = [6, 3.5]
            case .dotted: dash = [1.8, 3.2]
            case .dashDot: dash = [7, 3, 1.8, 3]
            }
            ctx.stroke(
                path,
                with: .color(.primary),
                style: StrokeStyle(lineWidth: 2.0, lineCap: .round, dash: dash)
            )
        }
        .frame(width: width, height: 14)
    }
}

// MARK: - 7. 多行自适应内联文本编辑器（回车换行，长度/高度随文字自动扩展，ESC/关闭不保存）

struct InlineAnnotationTextEditor: View {
    @ObservedObject var vm: AppViewModel
    let imageDisplayRect: CGRect
    @State private var measuredSize: CGSize = CGSize(width: 110, height: 26)

    var body: some View {
        if let origin = vm.editingTextNormalizedOrigin, imageDisplayRect.width > 10, imageDisplayRect.height > 10 {
            let viewX = imageDisplayRect.origin.x + origin.x * imageDisplayRect.width
            let viewY = imageDisplayRect.origin.y + origin.y * imageDisplayRect.height
            let resolvedNSFont = AnnotationRenderer.resolvedTextFont(
                familyName: vm.textFontName,
                fontSize: vm.textFontSize,
                isBold: vm.textIsBold,
                isItalic: vm.textIsItalic,
                in: imageDisplayRect
            )
            let singleLineHeight = ceil(NSLayoutManager().defaultLineHeight(for: resolvedNSFont))
            let boxH = min(360, max(singleLineHeight + 4, measuredSize.height))
            let containerH = boxH + 6
            let unclampedCenterY = (viewY - 3) + containerH * 0.5

            GeometryReader { geo in
                let maxBoxW = max(460, geo.size.width - 80)
                let boxW = max(84, min(maxBoxW, measuredSize.width + 8))
                let containerW = boxW + 59 // 8 left pad + 6 spacing + ~37 buttons + 8 right pad
                let unclampedCenterX = (viewX - 8) + containerW * 0.5
                let minCenterX = containerW * 0.5 + 8
                let maxCenterX = max(minCenterX, geo.size.width - containerW * 0.5 - 8)
                let minCenterY = containerH * 0.5 + 8
                let maxCenterY = max(minCenterY, geo.size.height - containerH * 0.5 - 8)
                let clampedX = max(minCenterX, min(maxCenterX, unclampedCenterX))
                let clampedY = max(minCenterY, min(maxCenterY, unclampedCenterY))

                HStack(alignment: .center, spacing: 6) {
                    AutoGrowingTextView(
                        text: $vm.editingTextContent,
                        spans: $vm.editingTextSpans,
                        selectionRange: $vm.activeTextSelectionRange,
                        familyName: vm.textFontName,
                        font: resolvedNSFont,
                        isBold: vm.textIsBold,
                        isItalic: vm.textIsItalic,
                        textColor: vm.annotationColor.nsColor,
                        measuredSize: $measuredSize,
                        onCommit: { vm.commitInlineTextIfNeeded() },
                        onCancel: { vm.cancelInlineTextEditing() }
                    )
                    .frame(width: boxW, height: boxH)

                    HStack(spacing: 5) {
                        Button {
                            vm.commitInlineTextIfNeeded()
                        } label: {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(Color.green)
                        }
                        .buttonStyle(.plain)
                        .help("完成文本输入 (回车完成，Shift+回车换行)")

                        Button {
                            vm.cancelInlineTextEditing()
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
                .blocksWindowDrag()
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                .position(x: clampedX, y: clampedY)
            }
        }
    }
}

struct AutoGrowingTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var spans: [TextStyleSpan]
    @Binding var selectionRange: NSRange
    let familyName: String
    let font: NSFont
    let isBold: Bool
    let isItalic: Bool
    let textColor: NSColor
    @Binding var measuredSize: CGSize
    let onCommit: () -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let tv = InlineTextEditorNSTextView()
        tv.delegate = context.coordinator
        tv.isRichText = true
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isHorizontallyResizable = true
        tv.isVerticallyResizable = true
        tv.textContainerInset = NSSize(width: 2, height: 2)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.insertionPointColor = textColor
        let initTyping: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            AnnotationRenderer.richBoldKey: isBold,
            AnnotationRenderer.richItalicKey: isItalic,
            AnnotationRenderer.richScriptKey: TextScriptStyle.normal.rawValue
        ]
        tv.typingAttributes = initTyping
        let attr = AnnotationRenderer.buildAttributedString(
            text: text,
            familyName: familyName,
            pointSize: font.pointSize,
            baseBold: isBold,
            baseItalic: isItalic,
            spans: spans,
            color: textColor,
            shadow: nil
        )
        tv.textStorage?.setAttributedString(attr)
        tv.onCommit = onCommit
        tv.onCancel = onCancel

        context.coordinator.lastText = text
        context.coordinator.lastSpans = spans
        context.coordinator.lastFontName = familyName
        context.coordinator.lastFontSize = font.pointSize
        context.coordinator.lastBold = isBold
        context.coordinator.lastItalic = isItalic
        context.coordinator.lastColor = textColor

        scroll.documentView = tv

        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
            let endLoc = (tv.string as NSString).length
            let initialRange = NSRange(location: endLoc, length: 0)
            tv.setSelectedRange(initialRange)
            self.selectionRange = initialRange
            context.coordinator.recomputeSize(for: tv)
        }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let tv = nsView.documentView as? InlineTextEditorNSTextView else { return }
        let coord = context.coordinator
        coord.parent = self
        tv.onCommit = onCommit
        tv.onCancel = onCancel
        tv.insertionPointColor = textColor

        if tv.hasMarkedText() {
            coord.recomputeSize(for: tv)
            return
        }

        let needsRebuild = tv.string != text
            || coord.lastText != text
            || coord.lastSpans != spans
            || coord.lastFontName != familyName
            || abs(coord.lastFontSize - font.pointSize) > 0.1
            || coord.lastBold != isBold
            || coord.lastItalic != isItalic
            || coord.lastColor != textColor

        if needsRebuild {
            coord.isApplyingExternalUpdate = true
            let prevSel = tv.selectedRange()
            let attr = AnnotationRenderer.buildAttributedString(
                text: text,
                familyName: familyName,
                pointSize: font.pointSize,
                baseBold: isBold,
                baseItalic: isItalic,
                spans: spans,
                color: textColor,
                shadow: nil
            )
            tv.textStorage?.setAttributedString(attr)
            let utf16Len = (text as NSString).length
            let loc = max(0, min(utf16Len, prevSel.location))
            let len = max(0, min(utf16Len - loc, prevSel.length))
            tv.setSelectedRange(NSRange(location: loc, length: len))
            coord.lastText = text
            coord.lastSpans = spans
            coord.lastFontName = familyName
            coord.lastFontSize = font.pointSize
            coord.lastBold = isBold
            coord.lastItalic = isItalic
            coord.lastColor = textColor
            coord.isApplyingExternalUpdate = false
        }

        let nextTyping: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            AnnotationRenderer.richBoldKey: isBold,
            AnnotationRenderer.richItalicKey: isItalic,
            AnnotationRenderer.richScriptKey: TextScriptStyle.normal.rawValue
        ]
        if text.isEmpty {
            tv.typingAttributes = nextTyping
        } else if needsRebuild {
            var updatedTyping = tv.typingAttributes
            let curScriptRaw = updatedTyping[AnnotationRenderer.richScriptKey] as? Int ?? TextScriptStyle.normal.rawValue
            let curScript = TextScriptStyle(rawValue: curScriptRaw) ?? .normal
            let typingSize = curScript == .normal ? font.pointSize : max(3.0, font.pointSize * 0.68)
            updatedTyping[.font] = AnnotationRenderer.resolvedFont(
                familyName: familyName,
                size: typingSize,
                isBold: isBold,
                isItalic: isItalic
            )
            updatedTyping[.foregroundColor] = textColor
            updatedTyping[AnnotationRenderer.richBoldKey] = isBold
            updatedTyping[AnnotationRenderer.richItalicKey] = isItalic
            tv.typingAttributes = updatedTyping
        }
        coord.recomputeSize(for: tv)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AutoGrowingTextView
        var isApplyingExternalUpdate: Bool = false
        var lastText: String = ""
        var lastSpans: [TextStyleSpan] = []
        var lastFontName: String = ""
        var lastFontSize: CGFloat = 0
        var lastBold: Bool = false
        var lastItalic: Bool = false
        var lastColor: NSColor?

        init(parent: AutoGrowingTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingExternalUpdate, let tv = notification.object as? NSTextView else { return }
            let str = tv.string
            let extracted = AnnotationRenderer.extractStyleSpans(from: tv.attributedString())
            let sel = tv.selectedRange()
            lastText = str
            lastSpans = extracted
            parent.text = str
            parent.spans = extracted
            if parent.selectionRange != sel {
                parent.selectionRange = sel
            }
            recomputeSize(for: tv)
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

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() {
                let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
                if flags.contains(.shift) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                } else {
                    parent.onCommit()
                }
                return true
            }
            return false
        }

        func recomputeSize(for tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc)
            let activeFont = tv.font ?? parent.font
            let lineHeight = ceil(lm.defaultLineHeight(for: activeFont))
            let target = CGSize(
                width: max(76, ceil(used.width) + 12),
                height: max(lineHeight + 4, ceil(used.height) + 4)
            )
            if abs(parent.measuredSize.width - target.width) > 1 ||
                abs(parent.measuredSize.height - target.height) > 1 {
                DispatchQueue.main.async {
                    self.parent.measuredSize = target
                }
            }
        }
    }
}

private final class InlineTextEditorNSTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            onCancel?()
            return
        }
        if (event.keyCode == 36 || event.keyCode == 76), !hasMarkedText() {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.shift) {
                insertNewlineIgnoringFieldEditor(nil)
            } else {
                onCommit?()
            }
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - 8. 仿 macOS 原生标记颜色选择弹窗（顶部常用色条 + 12×10 色板矩阵 + 「显示颜色…」系统面板）

struct MacNativeColorPopoverContent: View {
    let activeColor: RGBAColor
    let onSelectColor: (RGBAColor) -> Void
    let onOpenSystemColorPanel: () -> Void

    @State private var hoveredMatrixKey: String?

    var body: some View {
        VStack(spacing: 10) {
            // 顶部 10 个常用鲜明色块横条（整数像素尺寸，杜绝亚像素模糊边缘）
            HStack(spacing: 2) {
                ForEach(RGBAColor.nativeQuickStripPresets, id: \.name) { preset in
                    let isSelected = activeColor.isApproximatelyEqual(to: preset.color)
                    Button {
                        onSelectColor(preset.color)
                    } label: {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color(nsColor: preset.color.nsColor))
                            .frame(width: 20, height: 18)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? Color.white : Color.black.opacity(0.16),
                                        lineWidth: isSelected ? 1.5 : 0.5
                                    )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .stroke(Color.accentColor, lineWidth: isSelected ? 1.5 : 0)
                                    .padding(-1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )

            // 12 列 × 10 行紧密拼接矩阵（灰度行 + 9 档深浅色阶）
            VStack(spacing: 0) {
                ForEach(Array(RGBAColor.nativeColorMatrixRows.enumerated()), id: \.offset) { rowIdx, rowColors in
                    HStack(spacing: 0) {
                        ForEach(Array(rowColors.enumerated()), id: \.offset) { colIdx, color in
                            let key = "\(rowIdx)-\(colIdx)"
                            let isSelected = activeColor.isApproximatelyEqual(to: color, tolerance: 0.025)
                            let isHovered = hoveredMatrixKey == key
                            Button {
                                onSelectColor(color)
                            } label: {
                                Rectangle()
                                    .fill(Color(nsColor: color.nsColor))
                                    .frame(width: 18, height: 16)
                                    .overlay {
                                        if isSelected || isHovered {
                                            Rectangle()
                                                .strokeBorder(Color.white, lineWidth: 1.6)
                                                .overlay(
                                                    Rectangle()
                                                        .strokeBorder(Color.black.opacity(0.55), lineWidth: 0.6)
                                                )
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                hoveredMatrixKey = hovering ? key : (hoveredMatrixKey == key ? nil : hoveredMatrixKey)
                            }
                            .zIndex((isSelected || isHovered) ? 2 : 0)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.8)
            )

            // 底部「显示颜色…」按钮，点击打开系统原生 NSColorPanel
            Button {
                onOpenSystemColorPanel()
            } label: {
                Text("显示颜色…")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.7)
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(11)
        .frame(width: 240)
    }
}

// MARK: - 10. 序号徽标预览与展开选择面板（标注栏与高级编辑共享）

struct StepNumberBadgePreview: View {
    let number: Int
    let style: StepNumberStyle
    let rgbaColor: RGBAColor
    let fontName: String
    var size: CGFloat = 22
    var expandsWidthForWideText: Bool = false

    private var badgeColor: Color {
        Color(nsColor: rgbaColor.nsColor)
    }

    private var contrastForeground: Color {
        let luminance = 0.299 * rgbaColor.red + 0.587 * rgbaColor.green + 0.114 * rgbaColor.blue
        return luminance > 0.76 ? Color.black : Color.white
    }

    private var formattedText: String {
        style.formattedText(for: number)
    }

    private var fontSize: CGFloat {
        let count = formattedText.count
        if style == .roman {
            if count >= 4 { return size * 0.42 }
            if count >= 2 { return size * 0.50 }
            return size * 0.60
        }
        if count >= 3 { return size * 0.40 }
        if count == 2 { return size * 0.46 }
        return size * 0.54
    }

    private var badgeWidth: CGFloat {
        let count = formattedText.count
        if style == .roman {
            return max(size, CGFloat(count) * size * (expandsWidthForWideText ? 0.46 : 0.36))
        }
        if count >= 3 {
            return size + CGFloat(min(4, count - 2)) * size * (expandsWidthForWideText ? 0.34 : 0.26)
        }
        return size
    }

    private var badgeFont: Font {
        let trimmed = fontName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "系统默认" || trimmed == ".AppleSystemUIFont" {
            return .system(size: fontSize, weight: .bold)
        }
        return .custom(trimmed, size: fontSize).weight(.bold)
    }

    var body: some View {
        ZStack {
            switch style {
            case .outlinedCircle:
                if badgeWidth > size + 0.5 {
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.88))
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(badgeColor, lineWidth: max(1.5, size * 0.085))
                        )
                } else {
                    Circle()
                        .fill(Color.white.opacity(0.88))
                        .overlay(
                            Circle()
                                .strokeBorder(badgeColor, lineWidth: max(1.5, size * 0.085))
                        )
                }
                Text(formattedText)
                    .font(badgeFont)
                    .foregroundStyle(badgeColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .padding(.horizontal, 2)

            case .filledCircle:
                if badgeWidth > size + 0.5 {
                    Capsule(style: .continuous)
                        .fill(badgeColor)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.6)
                        )
                } else {
                    Circle()
                        .fill(badgeColor)
                        .overlay(
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.6)
                        )
                }
                Text(formattedText)
                    .font(badgeFont)
                    .foregroundStyle(contrastForeground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .padding(.horizontal, 2)

            case .outlinedRoundedSquare:
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(Color.white.opacity(0.88))
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                            .strokeBorder(badgeColor, lineWidth: max(1.5, size * 0.085))
                    )
                Text(formattedText)
                    .font(badgeFont)
                    .foregroundStyle(badgeColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .padding(.horizontal, 2)

            case .roman:
                Text(formattedText)
                    .font(badgeFont)
                    .foregroundStyle(badgeColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            }
        }
        .frame(width: badgeWidth, height: size)
    }
}

struct StepNumberExpandGridPopover: View {
    let style: StepNumberStyle
    let rgbaColor: RGBAColor
    let fontName: String
    let selectedManualNumber: Int?
    let onSelectNumber: (Int) -> Void

    private let columns = Array(repeating: GridItem(.fixed(34), spacing: 6), count: 4)

    var body: some View {
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(0...10, id: \.self) { num in
                let isPicked = selectedManualNumber == num
                Button {
                    onSelectNumber(num)
                } label: {
                    StepNumberBadgePreview(
                        number: num,
                        style: style,
                        rgbaColor: rgbaColor,
                        fontName: fontName,
                        size: 24,
                        expandsWidthForWideText: true
                    )
                    .frame(width: 34, height: 32)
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
        .padding(10)
    }
}
