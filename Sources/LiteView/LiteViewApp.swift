import AppKit
import Darwin
import SwiftUI

/// macOS 26/27 深度内存回收器：
/// 先通过 `malloc_zone_pressure_relief` 将已释放的 Malloc Large / Small 杂志页归还至延迟回收环（Deferred Reclamation Buffer），
/// 再立即调用内核 `mach_vm_deferred_reclamation_buffer_flush` 将环内全部空页（`Malloc Large (empty)` / `Malloc Small (empty)`）同步刷回 XNU 内核，
/// 使活动监视器中的「内存」（`phys_footprint`）立刻回落，绝不滞留。
enum LiteViewMemoryReclaimer {
    private typealias DeferredReclaimFlushFn = @convention(c) (
        mach_port_t,
        UInt32,
        UnsafeMutablePointer<UInt64>?,
        UnsafeMutablePointer<UInt64>?
    ) -> kern_return_t

    private static let deferredReclaimFlush: DeferredReclaimFlushFn? = {
        guard let handle = dlopen("/usr/lib/system/libsystem_kernel.dylib", RTLD_LAZY),
              let sym = dlsym(handle, "mach_vm_deferred_reclamation_buffer_flush") else {
            return nil
        }
        return unsafeBitCast(sym, to: DeferredReclaimFlushFn.self)
    }()

    static func reclaimNow() {
        malloc_zone_pressure_relief(nil, 0)
        if let flush = deferredReclaimFlush {
            var reclaimed: UInt64 = 0
            var deadline: UInt64 = 0
            _ = flush(mach_task_self_, 100_000, &reclaimed, &deadline)
        }
    }

    static func scheduleDeepReclaim() {
        reclaimNow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            CATransaction.flush()
            reclaimNow()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            CATransaction.flush()
            reclaimNow()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onOpenURLs: (([URL]) -> Void)?
    var onReopenMainWindow: (() -> Void)?
    var onDidFinishLaunching: (() -> Void)?
    var pendingOpenURLs: [URL] = []
    var hasProcessedLaunchArguments: Bool = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        // 清理可能残留的旧版异常窗口 autosave 坐标，避免 AppKit 在首帧将窗口恢复到屏幕底部或屏外
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("NSWindow Frame main-AppWindow") {
            UserDefaults.standard.removeObject(forKey: key)
        }
        if let appIcon = LiteViewBrandIcon.appIconImage() {
            NSApp.applicationIconImage = appIcon
        }
        NSApp.setActivationPolicy(.regular)
        CapturePreferences.shared.applyAppAppearance()
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in
            self?.onDidFinishLaunching?()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            onReopenMainWindow?()
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let onOpenURLs {
            onOpenURLs(urls)
        } else {
            pendingOpenURLs.append(contentsOf: urls)
        }
    }

    func drainPendingOpenURLs() -> [URL] {
        guard !pendingOpenURLs.isEmpty else { return [] }
        let urls = pendingOpenURLs
        pendingOpenURLs.removeAll()
        return urls
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidResignActive(_ notification: Notification) {
        ImagePipelineRenderer.shared.clearCaches()
        LiteViewMemoryReclaimer.scheduleDeepReclaim()
    }
}

/// 标记非窗口拖动区域（所有滑块、工具栏胶囊、侧边栏、编辑面板均挂载此标记）
/// hitTest 返回 nil，绝不抢占点击事件；由 MainWindowInteractionGuard 在 NSWindow.sendEvent 之前做精确坐标判定
final class WindowDragExclusionMarkerNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct WindowDragExclusionBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragExclusionMarkerNSView {
        WindowDragExclusionMarkerNSView(frame: .zero)
    }

    func updateNSView(_ nsView: WindowDragExclusionMarkerNSView, context: Context) {}
}

extension View {
    /// 声明该区域属于交互控件，禁止触发窗口拖动（包括顶部 0~28pt 系统标题栏热区）
    func blocksWindowDrag() -> some View {
        background(WindowDragExclusionBackground())
    }
}

/// 主窗口事件守卫（兼顾 100% 滑块零误拖 与 100% macOS 原生窗口边缘吸附/平铺特性）：
/// 1. 始终保持 `isMovableByWindowBackground = false`。
/// 2. 当光标位于顶部栏右侧交互控件（缩放滑块、胶囊按钮等 `.blocksWindowDrag()` 区域）上方或按下拖拽控件时，
///    动态将 `window.isMovable` 设为 `false`，从底层切断 WindowServer / NSTitlebarContainerView 的服务端拖动热区，
///    彻底杜绝点击/拖动顶部缩放滑块与标注栏滑块时窗口连带拖动或闪烁。
/// 3. 当光标位于原生红绿灯、空白顶栏、画布空白区或系统菜单栏时，保持 `window.isMovable = true`，
///    使 macOS 原生绿色全屏/平铺按钮悬停菜单（左半屏/右半屏/全屏填充/四角分屏）、系统「窗口 → 移动并调整大小」菜单与快捷键全部原生可用。
/// 4. 当用户在空白区按下并拖拽 >= 3pt 时，调用系统原生 `window.performDrag(with:)` 交由 WindowServer 接管拖拽会话，
///    完整触发 macOS 原生拖到屏幕左边缘（左半边窗口吸附）、右边缘（右半边窗口吸附）、顶部边缘（全窗口填充吸附）、四角吸附及 Option+拖拽快速吸附预览。
@MainActor
final class MainWindowInteractionGuard {
    private weak var window: NSWindow?
    private var localMonitor: Any?
    private var isMovableByBgObservation: NSKeyValueObservation?

    private var isBlockingCurrentPress: Bool = false
    private var hasPendingWindowDrag: Bool = false
    private var pendingDragDownEvent: NSEvent?
    private var dragStartMouseScreen: NSPoint = .zero

    init(window: NSWindow) {
        self.window = window
        if window.isMovableByWindowBackground {
            window.isMovableByWindowBackground = false
        }
        if !window.isMovable {
            window.isMovable = true
        }
        installKVO(on: window)
        installMonitor()
    }

    deinit {
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        isMovableByBgObservation?.invalidate()
    }

    func detach() {
        if let m = localMonitor {
            NSEvent.removeMonitor(m)
            localMonitor = nil
        }
        isMovableByBgObservation?.invalidate()
        isMovableByBgObservation = nil
        resetDragState()
    }

    private func installKVO(on win: NSWindow) {
        isMovableByBgObservation = win.observe(\.isMovableByWindowBackground, options: [.new]) { [weak self] target, change in
            guard change.newValue == true else { return }
            DispatchQueue.main.async {
                guard let self, self.window === target else { return }
                if target.isMovableByWindowBackground {
                    target.isMovableByWindowBackground = false
                }
            }
        }
    }

    private func installMonitor() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return event }
            let consume = MainActor.assumeIsolated {
                self.processLocalEvent(event)
            }
            return consume ? nil : event
        }
    }

    private func resetDragState() {
        isBlockingCurrentPress = false
        hasPendingWindowDrag = false
        pendingDragDownEvent = nil
    }

    private func syncMovableStateForMouseLocation(in win: NSWindow) {
        if win.isMovableByWindowBackground {
            win.isMovableByWindowBackground = false
        }
        if isBlockingCurrentPress {
            if win.isMovable { win.isMovable = false }
            return
        }
        let mouseScreen = NSEvent.mouseLocation
        let winPt = win.convertPoint(fromScreen: mouseScreen)
        let shouldDisableMovable = isPointOverTopBarInteractiveControl(in: win, winPt: winPt)
        let targetMovable = !shouldDisableMovable
        if win.isMovable != targetMovable {
            win.isMovable = targetMovable
        }
    }

    /// 返回 true 表示本次事件已被窗口拖拽消费
    private func processLocalEvent(_ event: NSEvent) -> Bool {
        guard let win = window else { return false }

        if event.type == .mouseMoved {
            if (NSEvent.pressedMouseButtons & 0x1) == 0 {
                isBlockingCurrentPress = false
                syncMovableStateForMouseLocation(in: win)
            }
            return false
        }

        if event.type == .leftMouseUp || (NSEvent.pressedMouseButtons & 0x1) == 0 {
            resetDragState()
            syncMovableStateForMouseLocation(in: win)
            return false
        }

        guard event.window === win else {
            if !isBlockingCurrentPress && !win.isMovable {
                win.isMovable = true
            }
            return false
        }

        switch event.type {
        case .leftMouseDown:
            resetDragState()
            let winPt = event.locationInWindow
            if shouldBlockWindowDrag(in: win, event: event) {
                isBlockingCurrentPress = true
                if win.isMovable { win.isMovable = false }
                return false
            }
            if !win.isMovable { win.isMovable = true }
            if event.clickCount == 2 && winPt.y >= win.frame.height - 52 {
                performNativeTitlebarDoubleClickAction(on: win)
                return true
            }
            if event.clickCount == 1 {
                hasPendingWindowDrag = true
                pendingDragDownEvent = event
                dragStartMouseScreen = NSEvent.mouseLocation
            }
            return false

        case .leftMouseDragged:
            if isBlockingCurrentPress {
                if win.isMovable { win.isMovable = false }
                return false
            }
            guard hasPendingWindowDrag else { return false }
            let cur = NSEvent.mouseLocation
            if hypot(cur.x - dragStartMouseScreen.x, cur.y - dragStartMouseScreen.y) >= 3.0 {
                let downEvent = pendingDragDownEvent ?? event
                hasPendingWindowDrag = false
                pendingDragDownEvent = nil
                if !win.isMovable {
                    win.isMovable = true
                }
                // 调用系统原生 performDrag，完整激活 macOS 原生拖至屏幕左/右/上边缘与四角的分屏吸附预览
                win.performDrag(with: downEvent)
                resetDragState()
                syncMovableStateForMouseLocation(in: win)
                return true
            }
            return false

        default:
            return false
        }
    }

    private func performNativeTitlebarDoubleClickAction(on win: NSWindow) {
        let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        switch action {
        case "Minimize":
            win.miniaturize(nil)
        case "None":
            break
        default:
            let fillSel = Selector(("_zoomFill:"))
            if win.responds(to: fillSel) {
                win.perform(fillSel, with: nil)
            } else {
                win.performZoom(nil)
            }
        }
    }

    /// 判定光标是否正处于顶部 56pt 内的交互控件（红绿灯、缩放滑块、工具胶囊等）之上
    private func isPointOverTopBarInteractiveControl(in win: NSWindow, winPt: NSPoint) -> Bool {
        guard winPt.x >= 0, winPt.x <= win.frame.width,
              winPt.y >= win.frame.height - 56, winPt.y <= win.frame.height else {
            return false
        }
        guard let contentView = win.contentView else { return false }
        let ptInContent = contentView.convert(winPt, from: nil)
        var stack: [NSView] = [contentView]
        while let v = stack.popLast() {
            guard !v.isHidden && v.alphaValue > 0.01 else { continue }
            if v is WindowDragExclusionMarkerNSView
                || v is ZoomSliderTrackNSView
                || v is NativeInlineSliderNSView
                || v is NSSlider
                || v is NSControl
            {
                let rect = v.convert(v.bounds, to: contentView).insetBy(dx: -5, dy: -5)
                if rect.contains(ptInContent) {
                    return true
                }
            }
            stack.append(contentsOf: v.subviews)
        }
        return false
    }

    private func shouldBlockWindowDrag(in win: NSWindow, event: NSEvent) -> Bool {
        guard let contentView = win.contentView else { return true }
        let winPt = event.locationInWindow

        // 0. 窗口四周 6pt 留给系统原生调窗尺寸热区，绝不误判为拖窗
        let edgeMargin: CGFloat = 6.0
        if winPt.x <= edgeMargin
            || winPt.x >= win.frame.width - edgeMargin
            || winPt.y <= edgeMargin
            || winPt.y >= win.frame.height - edgeMargin
        {
            return true
        }

        // 0.5 左上角原生红绿灯区域交由系统按钮处理
        if winPt.x <= 78 && winPt.y >= win.frame.height - 52 {
            return true
        }

        let ptInContent = contentView.convert(winPt, from: nil)

        // 1. 优先扫描全部显式禁止拖窗标记层、原生自绘滑块及交互控件（向四周外扩 5pt 容错）
        var stack: [NSView] = [contentView]
        while let v = stack.popLast() {
            guard !v.isHidden && v.alphaValue > 0.01 else { continue }
            if v is WindowDragExclusionMarkerNSView
                || v is ZoomSliderTrackNSView
                || v is NativeInlineSliderNSView
                || v is NSSlider
                || v is NSScroller
                || v is NSTextView
                || v is NSTextField
                || v is NSControl
            {
                let rect = v.convert(v.bounds, to: contentView).insetBy(dx: -5, dy: -5)
                if rect.contains(ptInContent) {
                    return true
                }
            }
            stack.append(contentsOf: v.subviews)
        }

        // 2. 顶部 50pt 栏内未命中任何胶囊/滑块/按钮/边栏的纯空白隙：始终允许拖拽移动主窗口
        if winPt.y >= win.frame.height - 50 {
            return false
        }

        // 3. 主内容区检查真实命中视图链（覆盖缩放/标注/编辑/拼图画布及视频播放器）
        let superPt = contentView.superview?.convert(winPt, from: nil) ?? winPt
        if let hit = contentView.hitTest(superPt) {
            var cursor: NSView? = hit
            while let cur = cursor {
                if let canvas = cur as? CanvasNSView {
                    return !canvas.mouseDownCanMoveWindow
                }
                if cur is PlayerSurfaceNSView || cur is NSControl || cur is NSTextView || cur is NSScroller {
                    return true
                }
                if cur !== contentView && !cur.mouseDownCanMoveWindow {
                    return true
                }
                cursor = cur.superview
            }
        }
        return false
    }
}

/// macOS 原生窗口平铺与吸附辅助器（优先调用系统原生 _zoomLeft: / _zoomRight: / _zoomFill: 等动作，并提供精确屏幕分屏兜底）
@MainActor
enum NativeWindowTilingHelper {
    enum TileTarget {
        case leftHalf
        case rightHalf
        case topHalf
        case bottomHalf
        case fill
        case center
        case restore

        var nativeSelectorName: String {
            switch self {
            case .leftHalf: return "_zoomLeft:"
            case .rightHalf: return "_zoomRight:"
            case .topHalf: return "_zoomTop:"
            case .bottomHalf: return "_zoomBottom:"
            case .fill: return "_zoomFill:"
            case .center: return "_zoomCenter:"
            case .restore: return "_zoomUntile:"
            }
        }
    }

    static func performTile(_ target: TileTarget) {
        guard let win = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: {
            $0.identifier?.rawValue == "LiteViewMainWindow"
        }) else { return }

        let wasMovable = win.isMovable
        if !wasMovable { win.isMovable = true }

        let sel = Selector((target.nativeSelectorName))
        let item = NSMenuItem(title: "", action: sel, keyEquivalent: "")
        if win.responds(to: sel) && win.validateUserInterfaceItem(item) {
            win.perform(sel, with: nil)
            return
        }

        // 原生分屏几何兜底
        guard let screen = win.screen ?? NSScreen.main else { return }
        let vf = screen.visibleFrame
        let targetFrame: NSRect
        switch target {
        case .leftHalf:
            targetFrame = NSRect(x: vf.minX, y: vf.minY, width: floor(vf.width * 0.5), height: vf.height)
        case .rightHalf:
            let w = floor(vf.width * 0.5)
            targetFrame = NSRect(x: vf.maxX - w, y: vf.minY, width: w, height: vf.height)
        case .topHalf:
            let h = floor(vf.height * 0.5)
            targetFrame = NSRect(x: vf.minX, y: vf.maxY - h, width: vf.width, height: h)
        case .bottomHalf:
            targetFrame = NSRect(x: vf.minX, y: vf.minY, width: vf.width, height: floor(vf.height * 0.5))
        case .fill, .restore:
            targetFrame = vf
        case .center:
            let w = min(win.frame.width, vf.width)
            let h = min(win.frame.height, vf.height)
            targetFrame = NSRect(
                x: (vf.midX - w * 0.5).rounded(),
                y: (vf.midY - h * 0.5).rounded(),
                width: w,
                height: h
            )
        }
        win.setFrame(targetFrame, display: true, animate: true)
    }
}

/// 同步感知 NSView 挂载到 NSWindow 的时机（早于窗口首次显示在屏幕上），避免出现“先闪在底部再跳到居中”
final class WindowAttachCallbackView: NSView {
    var onWillAttachToWindow: ((NSWindow) -> Void)?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let newWindow {
            onWillAttachToWindow?(newWindow)
        }
    }
}

/// 配置主窗口为全尺寸无边框窗口，并管理窗口关闭与 Dock 栏后台常驻切换
struct LiquidGlassWindowConfigurator: NSViewRepresentable {
    @ObservedObject var vm: AppViewModel
    @MainActor static var savedMainWindowSize: NSSize = NSSize(width: 1020, height: 652)

    func makeNSView(context: Context) -> WindowAttachCallbackView {
        let view = WindowAttachCallbackView(frame: .zero)
        view.onWillAttachToWindow = { window in
            MainActor.assumeIsolated {
                configureIfNeeded(window: window, context: context)
            }
        }
        return view
    }

    func updateNSView(_ nsView: WindowAttachCallbackView, context: Context) {
        context.coordinator.vm = vm
        nsView.onWillAttachToWindow = { window in
            MainActor.assumeIsolated {
                configureIfNeeded(window: window, context: context)
            }
        }
        if let window = nsView.window {
            configureIfNeeded(window: window, context: context)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(vm: vm)
    }

    @MainActor
    static func hideSystemStandardTrafficLights(in window: NSWindow) {
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
    }

    @MainActor
    static var shouldCenterNextAppearance: Bool = true

    @MainActor
    static func activeScreenForMainWindow(_ window: NSWindow? = nil) -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        if let underMouse = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return underMouse
        }
        return NSScreen.main ?? window?.screen ?? NSScreen.screens.first
    }

    @MainActor
    static func centerWindowOnActiveScreen(_ window: NSWindow) {
        let screenFrame = activeScreenForMainWindow(window)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let baseSize: NSSize
        if savedMainWindowSize.width >= 480 && savedMainWindowSize.height >= 360 {
            baseSize = savedMainWindowSize
        } else if window.frame.width >= 480 && window.frame.height >= 360 {
            baseSize = window.frame.size
        } else {
            baseSize = NSSize(width: 1020, height: 652)
        }
        let w = min(baseSize.width, max(480, screenFrame.width - 40))
        let h = min(baseSize.height, max(360, screenFrame.height - 40))
        let target = NSRect(
            x: (screenFrame.midX - w * 0.5).rounded(),
            y: (screenFrame.midY - h * 0.5).rounded(),
            width: w,
            height: h
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        window.setFrame(target, display: window.isVisible, animate: false)
        CATransaction.commit()
    }

    @MainActor
    static func restoreMainWindowFrameIfNeeded(_ window: NSWindow, forceCenter: Bool = false) {
        if forceCenter || shouldCenterNextAppearance || window.frame.width < 480 || window.frame.height < 360 {
            shouldCenterNextAppearance = false
            centerWindowOnActiveScreen(window)
        }
    }

    private func configureIfNeeded(window: NSWindow, context: Context) {
        if context.coordinator.configuredWindow === window {
            if vm.isMainWindowVisible && (Self.shouldCenterNextAppearance || window.frame.width < 480 || window.frame.height < 360) {
                Self.restoreMainWindowFrameIfNeeded(window)
            }
            if window.isMovableByWindowBackground {
                window.isMovableByWindowBackground = false
            }
            Self.hideSystemStandardTrafficLights(in: window)
            context.coordinator.ensureInteractionGuardAttached(to: window)
            return
        }
        context.coordinator.configuredWindow = window

        window.identifier = NSUserInterfaceItemIdentifier("LiteViewMainWindow")
        window.setFrameAutosaveName("")
        window.isRestorable = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert([.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = false
        window.isMovable = true
        window.acceptsMouseMovedEvents = true
        window.minSize = NSSize(width: 680, height: 460)
        // 在窗口首次上屏之前同步居中定位，绝不先出现在底部再跳动
        Self.centerWindowOnActiveScreen(window)
        Self.shouldCenterNextAppearance = false

        Self.hideSystemStandardTrafficLights(in: window)

        // 严禁覆盖 SwiftUI 的 window.delegate（AppKitWindowController），改为通过 NotificationCenter 监听窗口生命周期
        context.coordinator.installWindowObservers(for: window)
        context.coordinator.ensureInteractionGuardAttached(to: window)
    }

    @MainActor
    static func hideDockIfNoVisibleStandardWindows(excluding closingWindow: NSWindow? = nil) {
        let hasOtherVisibleWindow = NSApp.windows.contains { win in
            guard win !== closingWindow else { return false }
            guard win.isVisible, !(win is NSPanel) else { return false }
            let cls = win.className
            if cls.contains("MenuBarExtra") || cls.contains("StatusBar") { return false }
            return win.canBecomeMain
                || win.identifier?.rawValue == "LiteViewSettingsWindow"
                || win.identifier?.rawValue == "PlaneOnboardingWindow"
        }
        if !hasOtherVisibleWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    final class Coordinator: NSObject {
        weak var vm: AppViewModel?
        weak var configuredWindow: NSWindow?
        private var interactionGuard: MainWindowInteractionGuard?
        private var windowObservers: [NSObjectProtocol] = []

        init(vm: AppViewModel?) {
            self.vm = vm
        }

        deinit {
            for obs in windowObservers {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        @MainActor
        func ensureInteractionGuardAttached(to window: NSWindow) {
            if interactionGuard == nil {
                interactionGuard = MainWindowInteractionGuard(window: window)
            }
        }

        @MainActor
        func installWindowObservers(for window: NSWindow) {
            for obs in windowObservers {
                NotificationCenter.default.removeObserver(obs)
            }
            windowObservers.removeAll()

            let nc = NotificationCenter.default
            let resizeEvents: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didEndLiveResizeNotification,
                NSWindow.didExitFullScreenNotification
            ]
            for name in resizeEvents {
                let token = nc.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                    guard let window else { return }
                    MainActor.assumeIsolated {
                        LiquidGlassWindowConfigurator.hideSystemStandardTrafficLights(in: window)
                        if window.isVisible && window.frame.width >= 480 && window.frame.height >= 360 {
                            LiquidGlassWindowConfigurator.savedMainWindowSize = window.frame.size
                        }
                    }
                }
                windowObservers.append(token)
            }

            let keyToken = nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self, weak window] _ in
                Task { @MainActor [weak self, weak window] in
                    guard let self else { return }
                    if let window {
                        LiquidGlassWindowConfigurator.hideSystemStandardTrafficLights(in: window)
                        self.ensureInteractionGuardAttached(to: window)
                    }
                    if let vm = self.vm, !vm.isMainWindowVisible {
                        vm.isMainWindowVisible = true
                        vm.restoreCurrentMediaIfNeeded()
                    }
                }
            }
            windowObservers.append(keyToken)

            let closeToken = nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    if let window, window.frame.width >= 480 && window.frame.height >= 360 {
                        LiquidGlassWindowConfigurator.savedMainWindowSize = window.frame.size
                    }
                    self?.interactionGuard?.detach()
                    self?.interactionGuard = nil
                    // 1. 卸载主界面视图树并释放大图解码、渲染管道、网格缩略图与视频等全部重型内存
                    self?.vm?.releaseHeavyMemoryForBackground()
                    // 2. 若无其他可见主/设置窗口，立刻转为纯后台 Accessory，Dock 栏图标消失
                    LiquidGlassWindowConfigurator.hideDockIfNoVisibleStandardWindows(excluding: window)
                    CATransaction.flush()
                    LiteViewMemoryReclaimer.reclaimNow()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        CATransaction.flush()
                        LiteViewMemoryReclaimer.reclaimNow()
                    }
                }
            }
            windowObservers.append(closeToken)
        }
    }
}

/// 配置独立设置窗口，使其背景透出当前选中的材质（磨砂 / 纯色 / 全透明液态玻璃）
struct SettingsWindowConfigurator: NSViewRepresentable {
    @MainActor static var savedSettingsWindowFrame: NSRect?

    func makeNSView(context: Context) -> WindowAttachCallbackView {
        let view = WindowAttachCallbackView(frame: .zero)
        view.onWillAttachToWindow = { window in
            MainActor.assumeIsolated {
                configure(window: window, context: context)
            }
        }
        return view
    }

    func updateNSView(_ nsView: WindowAttachCallbackView, context: Context) {
        nsView.onWillAttachToWindow = { window in
            MainActor.assumeIsolated {
                configure(window: window, context: context)
            }
        }
        if let window = nsView.window {
            configure(window: window, context: context)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    static func restoreSettingsWindowFrameIfNeeded(_ window: NSWindow) {
        if window.frame.width < 600 || window.frame.height < 480 {
            let screenFrame = LiquidGlassWindowConfigurator.activeScreenForMainWindow(window)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let w: CGFloat = savedSettingsWindowFrame?.width ?? 920
            let h: CGFloat = savedSettingsWindowFrame?.height ?? 672
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            window.setFrame(
                NSRect(
                    x: (screenFrame.midX - w * 0.5).rounded(),
                    y: (screenFrame.midY - h * 0.5).rounded(),
                    width: w,
                    height: h
                ),
                display: window.isVisible,
                animate: false
            )
            CATransaction.commit()
        }
    }

    private func configure(window: NSWindow, context: Context) {
        window.identifier = NSUserInterfaceItemIdentifier("LiteViewSettingsWindow")
        window.isRestorable = false
        window.title = "设置"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert([.fullSizeContentView, .resizable])
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = false
        if SettingsNavigationState.shared.isSettingsWindowVisible {
            Self.restoreSettingsWindowFrameIfNeeded(window)
        }
        if window.frame.width >= 600 && window.frame.height >= 480 {
            Self.savedSettingsWindowFrame = window.frame
        }
        if context.coordinator.configuredWindow !== window {
            context.coordinator.configuredWindow = window
            if !SettingsNavigationState.shared.isSettingsWindowVisible {
                SettingsNavigationState.shared.isSettingsWindowVisible = true
            }
            // 严禁覆盖 SwiftUI 的 window.delegate，改为通过 NotificationCenter 监听
            context.coordinator.installWindowObservers(for: window)
        }
    }

    final class Coordinator: NSObject {
        weak var configuredWindow: NSWindow?
        private var windowObservers: [NSObjectProtocol] = []

        deinit {
            for obs in windowObservers {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        @MainActor
        func installWindowObservers(for window: NSWindow) {
            for obs in windowObservers {
                NotificationCenter.default.removeObserver(obs)
            }
            windowObservers.removeAll()

            let nc = NotificationCenter.default
            let keyToken = nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    if let window {
                        SettingsWindowConfigurator.restoreSettingsWindowFrameIfNeeded(window)
                    }
                    if !SettingsNavigationState.shared.isSettingsWindowVisible {
                        SettingsNavigationState.shared.isSettingsWindowVisible = true
                    }
                }
            }
            windowObservers.append(keyToken)

            let closeToken = nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    if let window, window.frame.width >= 600 && window.frame.height >= 480 {
                        SettingsWindowConfigurator.savedSettingsWindowFrame = window.frame
                    }
                    SettingsNavigationState.shared.isSettingsWindowVisible = false
                    AppleOfficialIconCache.clear()
                    LiquidGlassWindowConfigurator.hideDockIfNoVisibleStandardWindows(excluding: window)
                    CATransaction.flush()
                    LiteViewMemoryReclaimer.reclaimNow()
                }
            }
            windowObservers.append(closeToken)
        }
    }
}

@main
struct LiteViewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var vm = AppViewModel()
    @ObservedObject private var settingsNav = SettingsNavigationState.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private func findExistingMainWindow() -> NSWindow? {
        NSApp.windows.first(where: { win in
            win.identifier?.rawValue == "LiteViewMainWindow"
            || (
                !(win is NSPanel)
                && win.canBecomeMain
                && !win.className.contains("MenuBarExtra")
                && !win.className.contains("StatusBar")
                && win.identifier?.rawValue != "LiteViewSettingsWindow"
                && win.identifier?.rawValue != "PlaneOnboardingWindow"
                && !(win.identifier?.rawValue.localizedCaseInsensitiveContains("settings") ?? false)
                && win.title != "设置"
            )
        })
    }

    private func openOrFocusMainWindow(centerOnScreen: Bool = false) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let existing = findExistingMainWindow() {
            // 先在窗口上屏前同步设置到目标居中位置，再挂载内容与显示，彻底杜绝从底部弹出再跳动
            let shouldCenter = centerOnScreen || !existing.isVisible || existing.frame.width < 480 || existing.frame.height < 360
            if shouldCenter {
                LiquidGlassWindowConfigurator.shouldCenterNextAppearance = false
                LiquidGlassWindowConfigurator.centerWindowOnActiveScreen(existing)
            }
            if !vm.isMainWindowVisible {
                vm.isMainWindowVisible = true
            }
            vm.restoreCurrentMediaIfNeeded()
            existing.deminiaturize(nil)
            existing.makeKeyAndOrderFront(nil)
        } else {
            if !vm.isMainWindowVisible {
                vm.isMainWindowVisible = true
            }
            vm.restoreCurrentMediaIfNeeded()
            LiquidGlassWindowConfigurator.shouldCenterNextAppearance = true
            openWindow(id: "main")
        }
    }

    private func presentFirstLaunchOnboardingIfNeeded() {
        guard !OnboardingWindowController.hasCompletedOnboarding,
              !OnboardingWindowController.shared.isShowing else { return }
        if let existing = findExistingMainWindow(), existing.isVisible {
            existing.orderOut(nil)
        }
        OnboardingWindowController.shared.present(vm: vm, isFirstLaunch: true) {
            openOrFocusMainWindow(centerOnScreen: true)
        }
    }

    private func openCaptureSettingsWindow() {
        SettingsNavigationState.shared.isSettingsWindowVisible = true
        SettingsNavigationState.shared.selectedTab = .capture
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let existing = NSApp.windows.first(where: { $0.identifier?.rawValue == "LiteViewSettingsWindow" }) {
            SettingsWindowConfigurator.restoreSettingsWindowFrameIfNeeded(existing)
        }
        openSettings()
    }

    private func setupAppCallbacksIfNeeded() {
        MenuBarController.shared.setup(
            viewModel: vm,
            openMainWindow: {
                // 从菜单栏打开主界面时始终居中于当前活动屏幕
                openOrFocusMainWindow(centerOnScreen: true)
            },
            openSettings: {
                openCaptureSettingsWindow()
            }
        )
        CaptureWorkflowCoordinator.shared.appViewModel = vm
        CaptureWorkflowCoordinator.shared.onOpenMainWindow = {
            // 截图 / 录屏 / 快览 / 钉图后打开主界面时始终居中于当前活动屏幕
            openOrFocusMainWindow(centerOnScreen: true)
        }
        CaptureWorkflowCoordinator.shared.onOpenCaptureSettings = {
            openCaptureSettingsWindow()
        }
        appDelegate.onReopenMainWindow = {
            openOrFocusMainWindow(centerOnScreen: true)
        }
        appDelegate.onDidFinishLaunching = {
            if !OnboardingWindowController.hasCompletedOnboarding {
                presentFirstLaunchOnboardingIfNeeded()
            } else {
                openOrFocusMainWindow(centerOnScreen: true)
            }
        }
        appDelegate.onOpenURLs = { urls in
            Task { @MainActor in
                openOrFocusMainWindow(centerOnScreen: true)
                vm.open(urls: urls)
            }
        }
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            Group {
                if vm.isMainWindowVisible {
                    MainView(vm: vm)
                } else {
                    Color.clear
                        .frame(
                            width: LiquidGlassWindowConfigurator.savedMainWindowSize.width,
                            height: LiquidGlassWindowConfigurator.savedMainWindowSize.height
                        )
                }
            }
            .background(LiquidGlassWindowConfigurator(vm: vm))
                .onAppear {
                    vm.restoreCurrentMediaIfNeeded()
                    setupAppCallbacksIfNeeded()
                    var openedExternalFiles = false
                    let pendingURLs = appDelegate.drainPendingOpenURLs()
                    if !pendingURLs.isEmpty {
                        openedExternalFiles = true
                        vm.open(urls: pendingURLs)
                    } else if !appDelegate.hasProcessedLaunchArguments {
                        appDelegate.hasProcessedLaunchArguments = true
                        let fileURLs = CommandLine.arguments.dropFirst().compactMap { arg -> URL? in
                            guard !arg.hasPrefix("-") else { return nil }
                            let url = URL(fileURLWithPath: arg)
                            return FileManager.default.fileExists(atPath: url.path) ? url : nil
                        }
                        if !fileURLs.isEmpty {
                            openedExternalFiles = true
                            vm.open(urls: fileURLs)
                        }
                    }
                    appDelegate.hasProcessedLaunchArguments = true

                    if !openedExternalFiles && !OnboardingWindowController.hasCompletedOnboarding {
                        DispatchQueue.main.async {
                            presentFirstLaunchOnboardingIfNeeded()
                        }
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1020, height: 652)
        .defaultPosition(.center)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开图片或文件夹...") {
                    vm.openPanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("加载内置演示相册") {
                    vm.loadDemoGallery()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Divider()

                Button("关闭窗口") {
                    (NSApp.keyWindow ?? NSApp.mainWindow)?.close()
                }
                .keyboardShortcut("w", modifiers: .command)
            }

            CommandMenu("视图与外观") {
                Picker("窗口背景材质", selection: $vm.windowBackgroundStyle) {
                    ForEach(WindowBackgroundStyle.allCases) { bg in
                        Text(bg.rawValue).tag(bg)
                    }
                }

                Picker("底部预览栏风格", selection: $vm.filmstripStyle) {
                    ForEach(FilmstripStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }

                Picker("图片滚轮默认行为", selection: $vm.canvasScrollBehavior) {
                    ForEach(CanvasScrollBehavior.allCases) { behavior in
                        Text(behavior.rawValue).tag(behavior)
                    }
                }

                Divider()

                Button("展开/收起图片详情") {
                    guard !vm.isGridMode && !vm.isAnnotationMode && !vm.isAdvancedEditMode && !vm.isVideoEditMode && vm.hasMedia else { return }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        vm.isInfoExpanded.toggle()
                    }
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(vm.isGridMode || vm.isAnnotationMode || vm.isAdvancedEditMode || vm.isVideoEditMode || !vm.hasMedia)

                Divider()

                Button("适应窗口") {
                    vm.fitRequestToken += 1
                }
                .keyboardShortcut("0", modifiers: [])

                Button("实际大小 (1:1)") {
                    vm.actualSizeRequestToken += 1
                }
                .keyboardShortcut("1", modifiers: [])

                Divider()

                Menu("窗口平铺与吸附") {
                    Button("移至屏幕左半边") {
                        NativeWindowTilingHelper.performTile(.leftHalf)
                    }
                    Button("移至屏幕右半边") {
                        NativeWindowTilingHelper.performTile(.rightHalf)
                    }
                    Button("移至屏幕上半边") {
                        NativeWindowTilingHelper.performTile(.topHalf)
                    }
                    Button("移至屏幕下半边") {
                        NativeWindowTilingHelper.performTile(.bottomHalf)
                    }
                    Divider()
                    Button("全窗口吸附填充") {
                        NativeWindowTilingHelper.performTile(.fill)
                    }
                    Button("居中窗口") {
                        NativeWindowTilingHelper.performTile(.center)
                    }
                    Button("恢复之前的大小") {
                        NativeWindowTilingHelper.performTile(.restore)
                    }
                }
            }
        }

        // 原生系统级「设置」弹出窗口（通过顶部菜单 Plane -> 设置... 或 ⌘, 进入；关闭后卸载视图树释放内存，同时保持窗口几何不被缩为 1x1）
        Settings {
            Group {
                if settingsNav.isSettingsWindowVisible {
                    SettingsWindowView(vm: vm)
                } else {
                    Color.clear.frame(width: 920, height: 672)
                }
            }
            .background(SettingsWindowConfigurator())
        }
        .defaultSize(width: 920, height: 672)
        .defaultPosition(.center)
    }
}
