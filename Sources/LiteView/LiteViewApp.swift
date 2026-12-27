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
        URLCache.shared.removeAllCachedResponses()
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
    static weak var shared: AppDelegate?

    var onOpenURLs: (([URL]) -> Void)?
    var onReopenMainWindow: (() -> Void)?
    var onDidFinishLaunching: ((Bool) -> Void)?
    var onBootstrapFromScene: (() -> Void)?
    var pendingOpenURLs: [URL] = []
    var hasProcessedLaunchArguments: Bool = false
    var hasOpenedExternalFilesOnLaunch: Bool = false
    var didFinishLaunching: Bool = false
    var hasDeliveredDidFinishLaunching: Bool = false
    /// 开机自启（Login Item）静默后台启动标记：仅驻留菜单栏，不在 Dock 显示图标也不弹出主窗口
    var launchedSilentlyAtLogin: Bool = false

    func registerSceneBootstrap(_ handler: @escaping () -> Void) {
        onBootstrapFromScene = handler
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        !launchedSilentlyAtLogin
    }

    @MainActor
    private func detectLoginItemLaunch(notification: Notification?) -> Bool {
        if hasOpenedExternalFilesOnLaunch || !pendingOpenURLs.isEmpty {
            return false
        }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--background") || args.contains("--login-item") {
            return true
        }
        let hasFileArgs = args.dropFirst().contains { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
        if hasFileArgs {
            return false
        }
        if let event = NSAppleEventManager.shared().currentAppleEvent {
            if event.eventID == AEEventID(kAEOpenDocuments)
                || event.eventID == AEEventID(kAEPrintDocuments)
                || event.eventID == AEEventID(kAEOpenContents) {
                return false
            }
            if event.eventID == AEEventID(kAEOpenApplication),
               let prop = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData)) {
                return prop.enumCodeValue == DescType(keyAELaunchedAsLogInItem)
            }
        }
        if CapturePreferences.shared.launchAtLogin,
           let isDefaultUserLaunch = (notification?.userInfo?["NSApplicationLaunchIsDefaultUserLaunchKey"] as? NSNumber)?.boolValue,
           !isDefaultUserLaunch {
            return true
        }
        return false
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        Self.shared = self
        if detectLoginItemLaunch(notification: notification) {
            launchedSilentlyAtLogin = true
            if CapturePreferences.shared.showMenuBarIcon {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
        // 清理可能残留的旧版异常窗口 autosave 坐标，避免 AppKit 在首帧将窗口恢复到屏幕底部或屏外
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("NSWindow Frame main-AppWindow") {
            UserDefaults.standard.removeObject(forKey: key)
        }
        // 仅在非 .app 包（如开发态 swift run 二进制）时手动覆盖 applicationIconImage；
        // 正式 Plane.app 已在 Info.plist 声明 CFBundleIconFile=AppIcon，由 macOS 原生按需绘制，
        // 避免在纯后台常驻状态下触发 1024×1024 NSCGImageSnapshotRep + ColorSync LUT + CoreDockContext (~7.4 MB 常驻脏内存)
        if !Bundle.main.bundlePath.hasSuffix(".app"),
           let appIcon = LiteViewBrandIcon.appIconImage() {
            NSApp.applicationIconImage = appIcon
        }
        CapturePreferences.shared.applyAppAppearance()

        let silentLogin = (launchedSilentlyAtLogin || detectLoginItemLaunch(notification: notification))
            && !hasOpenedExternalFilesOnLaunch
            && pendingOpenURLs.isEmpty
        launchedSilentlyAtLogin = silentLogin
        didFinishLaunching = true

        // 无论是否创建主窗口（含 --background 静默后台启动），立即装配菜单栏图标与全局回调
        onBootstrapFromScene?()

        if silentLogin {
            // 开机自启：纯后台常驻菜单栏，隐藏 Dock 图标并先隐身 SwiftUI 自动创建的空主窗（待回调注册后再彻底关闭）
            if CapturePreferences.shared.showMenuBarIcon {
                NSApp.setActivationPolicy(.accessory)
            }
            for win in NSApp.windows {
                if !(win is NSPanel),
                   !win.className.contains("StatusBar"),
                   !win.className.contains("MenuBarExtra") {
                    win.alphaValue = 0
                    win.orderOut(nil)
                }
            }
        } else {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }

        DispatchQueue.main.async { [weak self] in
            self?.deliverDidFinishLaunchingIfReady()
        }
    }

    func deliverDidFinishLaunchingIfReady() {
        guard didFinishLaunching, !hasDeliveredDidFinishLaunching, let handler = onDidFinishLaunching else { return }
        hasDeliveredDidFinishLaunching = true
        let effectiveSilent = launchedSilentlyAtLogin && !hasOpenedExternalFilesOnLaunch && pendingOpenURLs.isEmpty
        handler(effectiveSilent)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            onReopenMainWindow?()
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        launchedSilentlyAtLogin = false
        hasOpenedExternalFilesOnLaunch = true
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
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

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if NativeRecordingCoordinator.shared.isActive {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "当前正在录屏"
            alert.informativeText = "退出 Plane 前是否先停止并保存当前录屏？"
            alert.addButton(withTitle: "停止并保存后退出")
            alert.addButton(withTitle: "放弃录屏并退出")
            alert.addButton(withTitle: "取消")

            let resp = alert.runModal()
            switch resp {
            case .alertFirstButtonReturn:
                NativeRecordingCoordinator.shared.finishRecordingForTermination {
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
                return .terminateLater
            case .alertSecondButtonReturn:
                NativeRecordingCoordinator.shared.discardActiveRecording()
            default:
                return .terminateCancel
            }
        }

        let hasUnsavedEdits = AppWindowRegistry.shared.allActiveViewModels.contains {
            $0.isMainWindowVisible && $0.hasUnsavedEditsForWindowClose
        }
        if hasUnsavedEdits {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "有未保存的编辑更改"
            alert.informativeText = "退出 Plane 将放弃当前未保存的图片、拼图、PDF 或视频编辑更改。"
            alert.addButton(withTitle: "放弃更改并退出")
            alert.addButton(withTitle: "取消")
            if alert.runModal() != .alertFirstButtonReturn {
                return .terminateCancel
            }
        }

        return .terminateNow
    }

    func applicationDidResignActive(_ notification: Notification) {
        ImagePipelineRenderer.shared.clearCaches()
        LiteViewMemoryReclaimer.scheduleDeepReclaim()
    }
}

/// 标记非窗口拖动区域（所有滑块、工具栏胶囊、侧边栏、编辑面板均挂载此标记）
/// hitTest 返回 nil，绝不抢占点击事件；由 MainWindowInteractionGuard 在 NSWindow.sendEvent 之前做精确坐标判定
final class WindowDragExclusionMarkerNSView: NSView {
    var respectTopTitlebar: Bool = false
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct WindowDragExclusionBackground: NSViewRepresentable {
    var respectTopTitlebar: Bool = false

    func makeNSView(context: Context) -> WindowDragExclusionMarkerNSView {
        let v = WindowDragExclusionMarkerNSView(frame: .zero)
        v.respectTopTitlebar = respectTopTitlebar
        return v
    }

    func updateNSView(_ nsView: WindowDragExclusionMarkerNSView, context: Context) {
        nsView.respectTopTitlebar = respectTopTitlebar
    }
}

extension View {
    /// 声明该区域属于交互控件，禁止触发窗口拖动（包括顶部 0~28pt 系统标题栏热区）
    /// 当 `respectTopTitlebar == true` 时（例如滚动网格卡片或主内容区控件），该标记绝不会拦截顶部 56pt 标题栏的窗口拖动。
    func blocksWindowDrag(respectTopTitlebar: Bool = false) -> some View {
        background(WindowDragExclusionBackground(respectTopTitlebar: respectTopTitlebar))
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
    static let externalDragDidEndNotification = Notification.Name("PlaneExternalDragDidEnd")

    private weak var window: NSWindow?
    private var localMonitor: Any?
    private var isMovableByBgObservation: NSKeyValueObservation?
    private var resetObservers: [NSObjectProtocol] = []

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
        installResetObservers(on: window)
        installMonitor()
    }

    deinit {
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        isMovableByBgObservation?.invalidate()
        for obs in resetObservers { NotificationCenter.default.removeObserver(obs) }
    }

    func detach() {
        if let m = localMonitor {
            NSEvent.removeMonitor(m)
            localMonitor = nil
        }
        isMovableByBgObservation?.invalidate()
        isMovableByBgObservation = nil
        for obs in resetObservers { NotificationCenter.default.removeObserver(obs) }
        resetObservers.removeAll()
        resetDragState()
    }

    private func installResetObservers(on win: NSWindow) {
        let nc = NotificationCenter.default
        let names: [(Notification.Name, Any?)] = [
            (Self.externalDragDidEndNotification, nil),
            (NSWindow.didResignKeyNotification, win),
            (NSWindow.didBecomeKeyNotification, win),
            (NSApplication.didResignActiveNotification, nil),
            (NSApplication.didBecomeActiveNotification, nil)
        ]
        for (name, obj) in names {
            let token = nc.addObserver(forName: name, object: obj, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let w = self.window else { return }
                    self.resetDragState()
                    if !w.isMovable {
                        w.isMovable = true
                    }
                    self.syncMovableStateForMouseLocation(in: w)
                }
            }
            resetObservers.append(token)
        }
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
        if (NSEvent.pressedMouseButtons & 0x1) == 0 {
            isBlockingCurrentPress = false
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

        if event.type == .leftMouseUp {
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

    private func isInsideScrollDocumentOrLivePhoto(_ view: NSView) -> Bool {
        var cur: NSView? = view
        while let v = cur {
            if v is NSClipView { return true }
            let cls = NSStringFromClass(type(of: v))
            if cls.contains("PHLivePhoto") || cls.contains("BadgeHiddenLivePhoto") { return true }
            cur = v.superview
        }
        return false
    }

    /// 计算视图在 `contentView` 中的真实可见裁剪区域：
    /// macOS 14+ 中 `NSView.clipsToBounds` 默认为 `false`，直接读取 `v.visibleRect` 会返回整个窗口尺寸（如 1020×652），
    /// 必须先与 `v.bounds` 求交集，既能准确裁剪掉已收起/滚出屏外的视图，又能严格限定在控件自身尺寸内。
    private func clippedRectInContent(_ v: NSView, contentView: NSView) -> NSRect {
        let clipped = v.bounds.intersection(v.visibleRect)
        guard !clipped.isEmpty, clipped.width > 0.5, clipped.height > 0.5 else { return .null }
        return v.convert(clipped, to: contentView)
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
            let cls = NSStringFromClass(type(of: v))
            if cls.contains("PHLivePhoto") || cls.contains("BadgeHiddenLivePhoto") {
                continue
            }
            if let marker = v as? WindowDragExclusionMarkerNSView, marker.respectTopTitlebar {
                continue
            }
            if v is WindowDragExclusionMarkerNSView
                || v is ZoomSliderTrackNSView
                || v is NativeInlineSliderNSView
                || v is NSSlider
                || v is NSControl
            {
                // 滚动区下方被顶栏盖住的卡片（如网格缩略图）绝不可拦截顶部 56pt 标题栏拖窗
                if isInsideScrollDocumentOrLivePhoto(v) {
                    continue
                }
                let rawRect = clippedRectInContent(v, contentView: contentView)
                guard !rawRect.isNull else { continue }
                let rect = rawRect.insetBy(dx: -2, dy: -2)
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
        let isInTopTitlebarBand = winPt.y >= win.frame.height - 56

        // 1. 优先扫描全部显式禁止拖窗标记层、原生自绘滑块及交互控件（外扩 2pt 容错）
        var stack: [NSView] = [contentView]
        while let v = stack.popLast() {
            guard !v.isHidden && v.alphaValue > 0.01 else { continue }
            let cls = NSStringFromClass(type(of: v))
            if cls.contains("PHLivePhoto") || cls.contains("BadgeHiddenLivePhoto") {
                continue
            }
            if isInTopTitlebarBand, let marker = v as? WindowDragExclusionMarkerNSView, marker.respectTopTitlebar {
                continue
            }
            if v is WindowDragExclusionMarkerNSView
                || v is ZoomSliderTrackNSView
                || v is NativeInlineSliderNSView
                || v is NSSlider
                || v is NSScroller
                || v is NSTextView
                || v is NSTextField
                || v is NSControl
            {
                if isInTopTitlebarBand && isInsideScrollDocumentOrLivePhoto(v) {
                    continue
                }
                let rawRect = clippedRectInContent(v, contentView: contentView)
                guard !rawRect.isNull else { continue }
                let rect = rawRect.insetBy(dx: -2, dy: -2)
                if rect.contains(ptInContent) {
                    return true
                }
            }
            stack.append(contentsOf: v.subviews)
        }

        // 2. 顶部 56pt 栏内未命中任何胶囊/滑块/按钮/边栏的纯空白隙：始终允许拖拽移动主窗口
        if isInTopTitlebarBand {
            return false
        }

        // 3. 主内容区检查真实命中视图链（覆盖缩放/标注/编辑/拼图画布及视频播放器）
        let superPt = contentView.superview?.convert(winPt, from: nil) ?? winPt
        if let hit = contentView.hitTest(superPt) {
            var cursor: NSView? = hit
            while let cur = cursor {
                if let canvas = cur as? CanvasNSView {
                    return canvas.shouldBlockWindowDrag(atWindowPoint: winPt)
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

/// 全局主窗口注册表：每个打开的主窗口持有完全独立的 AppViewModel（互不干扰编辑/标注/拼图/PDF/网格状态），
/// 同时确保菜单栏、快捷键、设置窗口与截图回调始终精准路由至当前聚焦窗口。
@MainActor
final class AppWindowRegistry: ObservableObject {
    static let shared = AppWindowRegistry()

    private struct Entry {
        weak var vm: AppViewModel?
        weak var window: NSWindow?
    }

    let primaryViewModel = AppViewModel(deferInitialMedia: true)
    private var primaryClaimedByWindowID: UUID? = nil
    private var entries: [UUID: Entry] = [:]
    private var activeWindowID: UUID? = nil

    @Published private(set) var activeViewModel: AppViewModel
    var pendingURLsForNewWindow: [URL]? = nil

    private init() {
        self.activeViewModel = primaryViewModel
    }

    /// 为新创建的 MainWindowSceneHostView 分配独立 AppViewModel：
    /// 若当前无任何活跃窗口占用 primaryViewModel，则直接复用它（消除从菜单栏/截图浮窗唤醒窗口的异步竞态）；
    /// 若已有至少一个主窗口存在，则创建全新的独立 AppViewModel 实例，保证多窗口状态完全隔离！
    func allocateViewModel(for windowSessionID: UUID) -> AppViewModel {
        pruneDeadEntries()
        if primaryClaimedByWindowID == nil {
            primaryClaimedByWindowID = windowSessionID
            entries[windowSessionID] = Entry(vm: primaryViewModel, window: nil)
            activeWindowID = windowSessionID
            activeViewModel = primaryViewModel
            CaptureWorkflowCoordinator.shared.appViewModel = primaryViewModel
            return primaryViewModel
        }
        let fresh = AppViewModel(deferInitialMedia: true)
        entries[windowSessionID] = Entry(vm: fresh, window: nil)
        activeWindowID = windowSessionID
        activeViewModel = fresh
        CaptureWorkflowCoordinator.shared.appViewModel = fresh
        return fresh
    }

    func attach(window: NSWindow, vm: AppViewModel, for windowSessionID: UUID) {
        entries[windowSessionID] = Entry(vm: vm, window: window)
        activeWindowID = windowSessionID
        activeViewModel = vm
        CaptureWorkflowCoordinator.shared.appViewModel = vm
    }

    func markActive(windowSessionID: UUID, vm: AppViewModel, window: NSWindow?) {
        entries[windowSessionID] = Entry(vm: vm, window: window ?? entries[windowSessionID]?.window)
        if vm === primaryViewModel && primaryClaimedByWindowID == nil {
            primaryClaimedByWindowID = windowSessionID
        }
        activeWindowID = windowSessionID
        if activeViewModel !== vm {
            activeViewModel = vm
        }
        CaptureWorkflowCoordinator.shared.appViewModel = vm
    }

    func unregister(windowSessionID: UUID) {
        entries.removeValue(forKey: windowSessionID)
        if primaryClaimedByWindowID == windowSessionID {
            primaryClaimedByWindowID = nil
        }
        pruneDeadEntries()
        if activeWindowID == windowSessionID {
            if let next = entries.first(where: { $0.value.window?.isVisible == true && $0.value.vm != nil }),
               let nextVM = next.value.vm {
                activeWindowID = next.key
                activeViewModel = nextVM
                CaptureWorkflowCoordinator.shared.appViewModel = nextVM
            } else if let any = entries.first(where: { $0.value.vm != nil }), let anyVM = any.value.vm {
                activeWindowID = any.key
                activeViewModel = anyVM
                CaptureWorkflowCoordinator.shared.appViewModel = anyVM
            } else {
                activeWindowID = nil
                activeViewModel = primaryViewModel
                CaptureWorkflowCoordinator.shared.appViewModel = primaryViewModel
            }
        }
    }

    var allActiveViewModels: [AppViewModel] {
        var list = entries.values.compactMap(\.vm)
        if !list.contains(where: { $0 === primaryViewModel }) {
            list.append(primaryViewModel)
        }
        return list
    }

    func activeMainWindow() -> NSWindow? {
        pruneDeadEntries()
        if let activeID = activeWindowID, let win = entries[activeID]?.window {
            return win
        }
        if let visible = entries.values.compactMap(\.window).first(where: { $0.isVisible }) {
            return visible
        }
        return entries.values.compactMap(\.window).first
    }

    func viewModel(for window: NSWindow) -> AppViewModel? {
        entries.values.first(where: { $0.window === window })?.vm
    }

    func window(for vm: AppViewModel) -> NSWindow? {
        entries.values.first(where: { $0.vm === vm })?.window
    }

    func visibleOtherMainWindow(excluding window: NSWindow?) -> NSWindow? {
        entries.values.compactMap(\.window).first { $0 !== window && $0.isVisible }
    }

    func hasOtherVisibleMainWindow(excluding window: NSWindow?) -> Bool {
        visibleOtherMainWindow(excluding: window) != nil
    }

    func takePendingURLsForNewWindow() -> [URL]? {
        guard let urls = pendingURLsForNewWindow, !urls.isEmpty else { return nil }
        pendingURLsForNewWindow = nil
        return urls
    }

    private func pruneDeadEntries() {
        entries = entries.filter { $0.value.vm != nil }
        if let owner = primaryClaimedByWindowID, entries[owner] == nil {
            primaryClaimedByWindowID = nil
        }
    }
}

/// 配置主窗口为全尺寸无边框窗口，并管理窗口关闭与 Dock 栏后台常驻切换
struct LiquidGlassWindowConfigurator: NSViewRepresentable {
    @ObservedObject var vm: AppViewModel
    let windowSessionID: UUID
    var onBootstrap: (() -> Void)? = nil
    @MainActor static var savedMainWindowSize: NSSize = NSSize(width: 1020, height: 652)

    func makeNSView(context: Context) -> WindowAttachCallbackView {
        let view = WindowAttachCallbackView(frame: .zero)
        let bootstrap = onBootstrap
        view.onWillAttachToWindow = { window in
            MainActor.assumeIsolated {
                bootstrap?()
                configureIfNeeded(window: window, context: context)
            }
        }
        DispatchQueue.main.async {
            bootstrap?()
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
        Coordinator(vm: vm, windowSessionID: windowSessionID)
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
            context.coordinator.ensureDelegateProxyAttached(to: window, vm: vm)
            context.coordinator.ensureInteractionGuardAttached(to: window)
            return
        }
        context.coordinator.configuredWindow = window
        context.coordinator.windowSessionID = windowSessionID
        AppWindowRegistry.shared.attach(window: window, vm: vm, for: windowSessionID)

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
        // 开机自启静默驻留（或启动阶段尚未判定完成前）：禁止 SwiftUI 首次自动弹出主窗与 Dock 图标
        let isPendingLaunchDecision = !(AppDelegate.shared?.didFinishLaunching ?? false)
            && !(AppDelegate.shared?.hasOpenedExternalFilesOnLaunch ?? false)
            && (AppDelegate.shared?.pendingOpenURLs.isEmpty ?? true)
        if AppDelegate.shared?.launchedSilentlyAtLogin == true || isPendingLaunchDecision {
            window.alphaValue = 0
            window.orderOut(nil)
            if AppDelegate.shared?.launchedSilentlyAtLogin == true {
                vm.isMainWindowVisible = false
                DispatchQueue.main.async { [weak window] in
                    guard AppDelegate.shared?.launchedSilentlyAtLogin == true,
                          AppDelegate.shared?.hasOpenedExternalFilesOnLaunch == false,
                          (AppDelegate.shared?.pendingOpenURLs.isEmpty ?? true) else {
                        window?.alphaValue = 1
                        return
                    }
                    window?.orderOut(nil)
                    window?.close()
                    window?.alphaValue = 1
                    LiquidGlassWindowConfigurator.hideDockIfNoVisibleStandardWindows(excluding: window)
                }
            }
        } else {
            // 若已有其他可见主窗口，新建独立窗口轻微错开排布避免完全重叠；否则严格居中于活动屏幕
            if let other = AppWindowRegistry.shared.visibleOtherMainWindow(excluding: window) {
                let screenFrame = Self.activeScreenForMainWindow(window)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                let baseW = min(max(680, other.frame.width), max(480, screenFrame.width - 40))
                let baseH = min(max(460, other.frame.height), max(360, screenFrame.height - 40))
                var nx = other.frame.origin.x + 28
                var ny = other.frame.origin.y - 28
                if nx + baseW > screenFrame.maxX - 10 { nx = screenFrame.minX + 28 }
                if ny < screenFrame.minY + 10 { ny = screenFrame.maxY - baseH - 28 }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                window.setFrame(NSRect(x: nx.rounded(), y: ny.rounded(), width: baseW, height: baseH), display: window.isVisible, animate: false)
                CATransaction.commit()
            } else {
                // 在窗口首次上屏之前同步居中定位，绝不先出现在底部再跳动
                Self.centerWindowOnActiveScreen(window)
            }
            Self.shouldCenterNextAppearance = false
        }

        Self.hideSystemStandardTrafficLights(in: window)

        // 通过透传代理拦截 windowShouldClose(_:)，同时完整保留 SwiftUI 原生 AppKitWindowController 委托行为
        context.coordinator.ensureDelegateProxyAttached(to: window, vm: vm)
        context.coordinator.installWindowObservers(for: window)
        context.coordinator.ensureInteractionGuardAttached(to: window)
    }

    @MainActor
    static func hideDockIfNoVisibleStandardWindows(excluding closingWindow: NSWindow? = nil) {
        // 若用户关闭了顶部菜单栏图标，禁止切入 .accessory 模式，保证应用始终可从 Dock 唤起
        guard CapturePreferences.shared.showMenuBarIcon else {
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
            return
        }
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

    private final class MainWindowDelegateProxy: NSObject, NSWindowDelegate {
        weak var originalDelegate: (any NSWindowDelegate)?
        weak var vm: AppViewModel?

        init(originalDelegate: (any NSWindowDelegate)?, vm: AppViewModel?) {
            self.originalDelegate = originalDelegate
            self.vm = vm
            super.init()
        }

        override func responds(to aSelector: Selector!) -> Bool {
            if aSelector == #selector(NSWindowDelegate.windowShouldClose(_:)) {
                return true
            }
            if super.responds(to: aSelector) {
                return true
            }
            return originalDelegate?.responds(to: aSelector) ?? false
        }

        override func forwardingTarget(for aSelector: Selector!) -> Any? {
            if aSelector == #selector(NSWindowDelegate.windowShouldClose(_:)) {
                return self
            }
            if let orig = originalDelegate, orig.responds(to: aSelector) {
                return orig
            }
            return super.forwardingTarget(for: aSelector)
        }

        @MainActor
        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if let vm, vm.hasUnsavedEditsForWindowClose {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "关闭窗口将放弃当前未保存的编辑更改"
                alert.informativeText = "关闭此窗口会放弃当前未保存的编辑内容。是否仍要关闭？"
                alert.addButton(withTitle: "放弃并关闭")
                alert.addButton(withTitle: "取消")
                if alert.runModal() != .alertFirstButtonReturn {
                    return false
                }
            }
            return originalDelegate?.windowShouldClose?(sender) ?? true
        }
    }

    final class Coordinator: NSObject {
        weak var vm: AppViewModel?
        var windowSessionID: UUID
        weak var configuredWindow: NSWindow?
        private var interactionGuard: MainWindowInteractionGuard?
        private var windowDelegateProxy: MainWindowDelegateProxy?
        private var windowObservers: [NSObjectProtocol] = []

        init(vm: AppViewModel?, windowSessionID: UUID) {
            self.vm = vm
            self.windowSessionID = windowSessionID
        }

        deinit {
            for obs in windowObservers {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        @MainActor
        func ensureDelegateProxyAttached(to window: NSWindow, vm: AppViewModel) {
            if let existing = window.delegate as? MainWindowDelegateProxy {
                existing.vm = vm
                self.windowDelegateProxy = existing
            } else {
                let proxy = MainWindowDelegateProxy(originalDelegate: window.delegate, vm: vm)
                self.windowDelegateProxy = proxy
                window.delegate = proxy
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
                    if let vm = self.vm {
                        AppWindowRegistry.shared.markActive(windowSessionID: self.windowSessionID, vm: vm, window: window)
                        if !vm.isMainWindowVisible || (!vm.hasMedia && vm.entries.isEmpty) {
                            vm.isMainWindowVisible = true
                            vm.restoreCurrentMediaIfNeeded()
                        }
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
                    let hasOtherMainWin = AppWindowRegistry.shared.hasOtherVisibleMainWindow(excluding: window)
                    // 1. 卸载主界面视图树并释放本窗口的大图解码、渲染管道、网格缩略图与视频等全部重型内存
                    // 多窗口场景下仅释放当前窗口私有状态，不取消其他可见窗口的全局缩略图与缓存
                    self?.vm?.releaseHeavyMemoryForBackground(isLastVisibleWindow: !hasOtherMainWin)
                    if let contentView = window?.contentView {
                        contentView.needsLayout = true
                        contentView.layoutSubtreeIfNeeded()
                    }
                    if let sid = self?.windowSessionID {
                        AppWindowRegistry.shared.unregister(windowSessionID: sid)
                    }
                    // 2. 若无其他可见主/设置窗口，立刻转为纯后台 Accessory，Dock 栏图标消失并清理闲置菜单栏宿主
                    LiquidGlassWindowConfigurator.hideDockIfNoVisibleStandardWindows(excluding: window)
                    if NSApp.activationPolicy() == .accessory {
                        MenuBarController.shared.releaseMenuContentIfClosed()
                    }
                    CATransaction.flush()
                    LiteViewMemoryReclaimer.reclaimNow()
                    // 延迟到 SwiftUI 完成 isMainWindowVisible=false 视图卸载事务后再做一次托管视图刷新与全缓存回收
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak window] in
                        MainActor.assumeIsolated {
                            if let window, !window.isVisible {
                                window.contentView?.needsLayout = true
                                window.contentView?.layoutSubtreeIfNeeded()
                            }
                            if !AppWindowRegistry.shared.hasOtherVisibleMainWindow(excluding: nil) {
                                ImageCacheService.shared.clearFullMemoryCaches()
                                ImagePipelineRenderer.shared.clearCaches()
                                AppleOfficialIconCache.clear()
                                if NSApp.activationPolicy() == .accessory {
                                    MenuBarController.shared.releaseMenuContentIfClosed()
                                }
                            }
                            CATransaction.flush()
                            LiteViewMemoryReclaimer.reclaimNow()
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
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
    static func prepareForOpen(tab: SettingsTab? = nil, mediaPane: MediaSubPane? = nil) {
        if let tab {
            SettingsNavigationState.shared.selectedTab = tab
        }
        if let mediaPane {
            SettingsNavigationState.shared.mediaPane = mediaPane
        }
        SettingsNavigationState.shared.isSettingsWindowVisible = true
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let existing = NSApp.windows.first(where: { $0.identifier?.rawValue == "LiteViewSettingsWindow" }) {
            restoreSettingsWindowFrameIfNeeded(existing)
        }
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
                    // 强制在窗口隐藏前同步刷新 SwiftUI 内容树，确保 SettingsWindowView 立刻卸载而不是在离屏窗口中永久滞留
                    if let contentView = window?.contentView {
                        contentView.needsLayout = true
                        contentView.layoutSubtreeIfNeeded()
                    }
                    AppleOfficialIconCache.clear()
                    LiquidGlassWindowConfigurator.hideDockIfNoVisibleStandardWindows(excluding: window)
                    if NSApp.activationPolicy() == .accessory {
                        MenuBarController.shared.releaseMenuContentIfClosed()
                    }
                    CATransaction.flush()
                    LiteViewMemoryReclaimer.scheduleDeepReclaim()
                }
            }
            windowObservers.append(closeToken)
        }
    }
}

/// 每个主窗口独立持有的宿主视图：确保打开多个 Plane 窗口时，每个窗口的编辑、标注、拼图、视频编辑、PDF 排版与当前图片状态完全独立
private struct MainWindowSceneHostView: View {
    let appDelegate: AppDelegate
    let onBootstrap: () -> Void
    let onPresentOnboardingIfNeeded: () -> Void

    @State private var windowSessionID: UUID
    @StateObject private var vm: AppViewModel

    init(
        appDelegate: AppDelegate,
        onBootstrap: @escaping () -> Void,
        onPresentOnboardingIfNeeded: @escaping () -> Void
    ) {
        self.appDelegate = appDelegate
        self.onBootstrap = onBootstrap
        self.onPresentOnboardingIfNeeded = onPresentOnboardingIfNeeded
        let sid = UUID()
        _windowSessionID = State(initialValue: sid)
        _vm = StateObject(wrappedValue: {
            let allocated = AppWindowRegistry.shared.allocateViewModel(for: sid)
            return allocated
        }())
    }

    var body: some View {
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
        .background(
            LiquidGlassWindowConfigurator(
                vm: vm,
                windowSessionID: windowSessionID,
                onBootstrap: onBootstrap
            )
        )
        .onAppear {
            onBootstrap()
            if appDelegate.launchedSilentlyAtLogin {
                vm.releaseHeavyMemoryForBackground(isLastVisibleWindow: true)
                return
            }
            if !vm.isMainWindowVisible {
                vm.isMainWindowVisible = true
            }
            var openedExternalFiles = false
            if let queuedNewWinURLs = AppWindowRegistry.shared.takePendingURLsForNewWindow() {
                openedExternalFiles = true
                appDelegate.hasOpenedExternalFilesOnLaunch = true
                vm.open(urls: queuedNewWinURLs)
            } else {
                let pendingURLs = appDelegate.drainPendingOpenURLs()
                if !pendingURLs.isEmpty {
                    openedExternalFiles = true
                    appDelegate.hasOpenedExternalFilesOnLaunch = true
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
                        appDelegate.hasOpenedExternalFilesOnLaunch = true
                        vm.open(urls: fileURLs)
                    }
                }
            }
            appDelegate.hasProcessedLaunchArguments = true
            if !openedExternalFiles {
                vm.restoreCurrentMediaIfNeeded()
            }

            if !openedExternalFiles && !OnboardingWindowController.hasCompletedOnboarding {
                DispatchQueue.main.async {
                    onPresentOnboardingIfNeeded()
                }
            }
        }
    }
}

@main
struct LiteViewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var windowRegistry = AppWindowRegistry.shared
    @ObservedObject private var settingsNav = SettingsNavigationState.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    private func findExistingMainWindow() -> NSWindow? {
        if let active = windowRegistry.activeMainWindow() {
            return active
        }
        // 仅复用当前可见（尚未被关闭注销）的主窗口，绝不错误复活已关闭且 VM 已脱离注册表的缓存二号窗
        return NSApp.windows.first(where: { win in
            guard win.isVisible else { return false }
            return win.identifier?.rawValue == "LiteViewMainWindow"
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

    private func openOrFocusMainWindow(centerOnScreen: Bool = false, restoreMediaIfNeeded: Bool = true) {
        appDelegate.launchedSilentlyAtLogin = false
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let existing = findExistingMainWindow() {
            let targetVM = windowRegistry.viewModel(for: existing) ?? windowRegistry.activeViewModel
            existing.alphaValue = 1
            // 先在窗口上屏前同步设置到目标居中位置，再挂载内容与显示，彻底杜绝从底部弹出再跳动
            let shouldCenter = centerOnScreen || !existing.isVisible || existing.frame.width < 480 || existing.frame.height < 360
            if shouldCenter {
                LiquidGlassWindowConfigurator.shouldCenterNextAppearance = false
                LiquidGlassWindowConfigurator.centerWindowOnActiveScreen(existing)
            }
            if !targetVM.isMainWindowVisible {
                targetVM.isMainWindowVisible = true
            }
            if restoreMediaIfNeeded {
                targetVM.restoreCurrentMediaIfNeeded()
            }
            existing.deminiaturize(nil)
            existing.makeKeyAndOrderFront(nil)
        } else {
            let vm = windowRegistry.primaryViewModel
            if !vm.isMainWindowVisible {
                vm.isMainWindowVisible = true
            }
            if restoreMediaIfNeeded {
                vm.restoreCurrentMediaIfNeeded()
            }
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
        OnboardingWindowController.shared.present(vm: windowRegistry.activeViewModel, isFirstLaunch: true) {
            openOrFocusMainWindow(centerOnScreen: true)
        }
    }

    private func openSettingsWindow(tab: SettingsTab? = nil, mediaPane: MediaSubPane? = nil) {
        if let tab {
            SettingsNavigationState.shared.selectedTab = tab
        }
        if let mediaPane {
            SettingsNavigationState.shared.mediaPane = mediaPane
        }
        SettingsNavigationState.shared.isSettingsWindowVisible = true
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let existing = NSApp.windows.first(where: { $0.identifier?.rawValue == "LiteViewSettingsWindow" }) {
            SettingsWindowConfigurator.restoreSettingsWindowFrameIfNeeded(existing)
        }
        openSettings()
    }

    private func openCaptureSettingsWindow() {
        openSettingsWindow(tab: .capture)
    }

    private func setupAppCallbacksIfNeeded() {
        MenuBarController.shared.setup(
            viewModel: windowRegistry.activeViewModel,
            openMainWindow: {
                // 从菜单栏打开主界面时始终居中于当前活动屏幕
                openOrFocusMainWindow(centerOnScreen: true)
            },
            openSettings: {
                openCaptureSettingsWindow()
            }
        )
        CaptureWorkflowCoordinator.shared.appViewModel = windowRegistry.activeViewModel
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
        appDelegate.onDidFinishLaunching = { silentLogin in
            if silentLogin && !appDelegate.hasOpenedExternalFilesOnLaunch && appDelegate.pendingOpenURLs.isEmpty {
                for vm in windowRegistry.allActiveViewModels {
                    vm.isMainWindowVisible = false
                    vm.releaseHeavyMemoryForBackground(isLastVisibleWindow: true)
                }
                for win in NSApp.windows where win.identifier?.rawValue == "LiteViewMainWindow" {
                    win.alphaValue = 0
                    win.orderOut(nil)
                    win.close()
                    win.alphaValue = 1
                }
                LiquidGlassWindowConfigurator.hideDockIfNoVisibleStandardWindows()
                return
            }
            if !appDelegate.hasOpenedExternalFilesOnLaunch
                && appDelegate.pendingOpenURLs.isEmpty
                && !OnboardingWindowController.hasCompletedOnboarding {
                presentFirstLaunchOnboardingIfNeeded()
            } else if let existing = findExistingMainWindow() {
                // 主窗已由默认 WindowGroup 创建完毕：直接同步居中并显示，绝不额外再调 openWindow 造成双窗竞态
                openOrFocusMainWindow(centerOnScreen: true, restoreMediaIfNeeded: !appDelegate.hasOpenedExternalFilesOnLaunch)
                _ = existing
            } else {
                // 等待下一轮主循环，若默认 WindowGroup 尚未挂载再兜底打开主窗
                DispatchQueue.main.async {
                    openOrFocusMainWindow(centerOnScreen: true, restoreMediaIfNeeded: !appDelegate.hasOpenedExternalFilesOnLaunch)
                }
            }
        }
        appDelegate.onOpenURLs = { urls in
            Task { @MainActor in
                let activeVM = windowRegistry.activeViewModel
                let isActiveBusyEditing = activeVM.isAnnotationMode
                    || activeVM.isAdvancedEditMode
                    || activeVM.isVideoEditMode
                    || activeVM.isPDFStudioMode
                if isActiveBusyEditing && findExistingMainWindow()?.isVisible == true {
                    // 若当前窗口正在编辑中，则自动在新独立窗口打开外部文件，绝不打断原窗口的编辑状态
                    appDelegate.launchedSilentlyAtLogin = false
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    windowRegistry.pendingURLsForNewWindow = urls
                    openWindow(id: "main")
                } else {
                    openOrFocusMainWindow(centerOnScreen: true, restoreMediaIfNeeded: false)
                    windowRegistry.activeViewModel.open(urls: urls)
                }
            }
        }
        appDelegate.deliverDidFinishLaunchingIfReady()
    }

    var body: some Scene {
        let _ = appDelegate.registerSceneBootstrap {
            MainActor.assumeIsolated {
                self.setupAppCallbacksIfNeeded()
            }
        }
        WindowGroup(id: "main") {
            MainWindowSceneHostView(
                appDelegate: appDelegate,
                onBootstrap: setupAppCallbacksIfNeeded,
                onPresentOnboardingIfNeeded: presentFirstLaunchOnboardingIfNeeded
            )
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1020, height: 652)
        .defaultPosition(.center)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建窗口") {
                    appDelegate.launchedSilentlyAtLogin = false
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("打开图片或文件夹...") {
                    if findExistingMainWindow() == nil {
                        openOrFocusMainWindow(centerOnScreen: true, restoreMediaIfNeeded: false)
                    }
                    windowRegistry.activeViewModel.openPanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("加载内置演示相册") {
                    windowRegistry.activeViewModel.loadDemoGallery()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Divider()

                Button("关闭窗口") {
                    (NSApp.keyWindow ?? NSApp.mainWindow)?.performClose(nil)
                }
                .keyboardShortcut("w", modifiers: .command)
            }

            CommandMenu("视图与外观") {
                Picker("窗口背景材质", selection: Binding(
                    get: { windowRegistry.activeViewModel.windowBackgroundStyle },
                    set: { newStyle in
                        for vm in windowRegistry.allActiveViewModels {
                            vm.windowBackgroundStyle = newStyle
                        }
                    }
                )) {
                    ForEach(WindowBackgroundStyle.allCases) { bg in
                        Text(bg.rawValue).tag(bg)
                    }
                }

                Picker("底部预览栏风格", selection: Binding(
                    get: { windowRegistry.activeViewModel.filmstripStyle },
                    set: { newStyle in
                        for vm in windowRegistry.allActiveViewModels {
                            vm.filmstripStyle = newStyle
                        }
                    }
                )) {
                    ForEach(FilmstripStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }

                Picker("图片滚轮默认行为", selection: Binding(
                    get: { windowRegistry.activeViewModel.canvasScrollBehavior },
                    set: { newBehavior in
                        for vm in windowRegistry.allActiveViewModels {
                            vm.canvasScrollBehavior = newBehavior
                        }
                    }
                )) {
                    ForEach(CanvasScrollBehavior.allCases) { behavior in
                        Text(behavior.rawValue).tag(behavior)
                    }
                }

                Divider()

                Button("展开/收起图片详情") {
                    let vm = windowRegistry.activeViewModel
                    guard !vm.isGridMode && !vm.isAnnotationMode && !vm.isAdvancedEditMode && !vm.isVideoEditMode && !vm.isPDFStudioMode && vm.hasMedia else { return }
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        vm.isInfoExpanded.toggle()
                    }
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled({
                    let vm = windowRegistry.activeViewModel
                    return vm.isGridMode || vm.isAnnotationMode || vm.isAdvancedEditMode || vm.isVideoEditMode || vm.isPDFStudioMode || !vm.hasMedia
                }())

                Divider()

                Button("适应窗口") {
                    windowRegistry.activeViewModel.fitRequestToken += 1
                }
                .keyboardShortcut("0", modifiers: .command)

                Button("实际大小 (1:1)") {
                    windowRegistry.activeViewModel.actualSizeRequestToken += 1
                }
                .keyboardShortcut("1", modifiers: .command)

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
                    SettingsWindowView(vm: windowRegistry.activeViewModel)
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
