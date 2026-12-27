import AppKit
import AVFoundation
import ApplicationServices
import Photos
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Plane First-Launch Onboarding Window Controller

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let shared = OnboardingWindowController()
    static let completedKey = "Plane.onboarding.completedV1"

    private var window: NSWindow?
    private var completionHandler: (() -> Void)?
    private var didInvokeCompletion = false

    static var hasCompletedOnboarding: Bool {
        UserDefaults.standard.bool(forKey: completedKey)
    }

    static func markCompleted() {
        UserDefaults.standard.set(true, forKey: completedKey)
    }

    var isShowing: Bool {
        window?.isVisible == true
    }

    func present(vm: AppViewModel, isFirstLaunch: Bool, onCompleted: @escaping () -> Void) {
        if let existing = window, existing.isVisible {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        self.completionHandler = onCompleted
        self.didInvokeCompletion = false

        let rootView = PlaneOnboardingRootView(
            vm: vm,
            prefs: CapturePreferences.shared,
            isFirstLaunch: isFirstLaunch,
            onFinish: { [weak self] in
                self?.finishAndClose()
            },
            onSkip: { [weak self] in
                self?.finishAndClose()
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        let size = NSSize(width: 680, height: 540)
        hosting.frame = NSRect(origin: .zero, size: size)

        let vis = Self.activeVisibleFrame()
        let rect = NSRect(
            x: (vis.midX - size.width * 0.5).rounded(),
            y: (vis.midY - size.height * 0.5).rounded(),
            width: size.width,
            height: size.height
        )

        let win = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.identifier = NSUserInterfaceItemIdentifier("PlaneOnboardingWindow")
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.isRestorable = false
        win.backgroundColor = .windowBackgroundColor
        win.contentView = hosting
        win.delegate = self

        self.window = win
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        win.setFrame(rect, display: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func finishAndClose() {
        Self.markCompleted()
        let cb = completionHandler
        let alreadyCalled = didInvokeCompletion
        didInvokeCompletion = true
        completionHandler = nil
        window?.delegate = nil
        window?.contentView = nil
        window?.close()
        window = nil
        LiteViewMemoryReclaimer.scheduleDeepReclaim()
        if !alreadyCalled {
            cb?()
        }
    }

    func windowWillClose(_ notification: Notification) {
        Self.markCompleted()
        let cb = completionHandler
        let alreadyCalled = didInvokeCompletion
        didInvokeCompletion = true
        completionHandler = nil
        window?.contentView = nil
        window = nil
        LiteViewMemoryReclaimer.scheduleDeepReclaim()
        if !alreadyCalled {
            cb?()
        }
    }

    private static func activeVisibleFrame() -> NSRect {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first {
            return screen.visibleFrame
        }
        return CGRect(x: 100, y: 100, width: 1280, height: 800)
    }
}

// MARK: - Onboarding Root View

private struct PlaneOnboardingRootView: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var prefs: CapturePreferences
    let isFirstLaunch: Bool
    let onFinish: () -> Void
    let onSkip: () -> Void

    @State private var step: Int = 0
    private let totalSteps = 4

    // 权限实时状态
    @State private var hasScreenRecording: Bool = false
    @State private var hasPhotos: Bool = false
    @State private var hasMicrophone: Bool = false
    @State private var hasCamera: Bool = false
    @State private var hasAccessibility: Bool = false
    @State private var hasInputMonitoring: Bool = false

    // 第 3 步偏好草稿：开机自启默认静默预勾选，在用户点「确认」后正式向系统注册并触发系统弹窗提示
    @State private var draftLaunchAtLogin: Bool = true
    @State private var didConfirmLoginItem: Bool = false
    @State private var defaultAssocBanner: String? = nil
    @State private var defaultAssocIsError: Bool = false
    @State private var isBindingDefaults: Bool = false

    private let stepTitles = ["欢迎", "系统权限", "默认配置", "快捷键"]

    var body: some View {
        VStack(spacing: 0) {
            // 顶栏：步骤指示 + 跳过
            HStack(spacing: 12) {
                Spacer().frame(width: 56) // 避开左上角红黄绿交通灯

                HStack(spacing: 6) {
                    ForEach(0..<totalSteps, id: \.self) { idx in
                        Button {
                            if step == 2 && idx != 2 && !draftLaunchAtLogin {
                                prefs.launchAtLogin = false
                            }
                            withAnimation(.easeInOut(duration: 0.2)) { step = idx }
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(idx == step ? Color.accentColor : (idx < step ? Color.green : Color.primary.opacity(0.18)))
                                    .frame(width: 6.5, height: 6.5)
                                Text(stepTitles[idx])
                                    .font(.system(size: 12, weight: idx == step ? .semibold : .regular))
                                    .foregroundStyle(idx == step ? Color.primary : Color.secondary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(idx == step ? Color.accentColor.opacity(0.12) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer()

                Button("跳过") {
                    onSkip()
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .padding(.trailing, 4)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider().opacity(0.45)

            // 主体内容
            ScrollView(.vertical, showsIndicators: false) {
                Group {
                    switch step {
                    case 0: welcomePage
                    case 1: permissionsPage
                    case 2: preferencesPage
                    default: shortcutsPage
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, 30)
                .padding(.vertical, 20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.45)

            // 底栏操作
            HStack {
                if step > 0 {
                    Button("上一步") {
                        if step == 2 && !draftLaunchAtLogin {
                            prefs.launchAtLogin = false
                        }
                        withAnimation(.easeInOut(duration: 0.2)) { step -= 1 }
                    }
                    .controlSize(.large)
                } else {
                    Text("Plane — 定界 \(PlaneReleaseConfig.displayVersion)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if step == 2 {
                    Button(draftLaunchAtLogin && !didConfirmLoginItem ? "确认并继续" : "下一步") {
                        if draftLaunchAtLogin && !didConfirmLoginItem {
                            confirmAndEnableLaunchAtLogin()
                        } else if !draftLaunchAtLogin {
                            prefs.launchAtLogin = false
                        }
                        withAnimation(.easeInOut(duration: 0.2)) { step += 1 }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                } else if step < totalSteps - 1 {
                    Button("下一步") {
                        withAnimation(.easeInOut(duration: 0.2)) { step += 1 }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                } else {
                    Button("开始使用 Plane") {
                        if draftLaunchAtLogin && !didConfirmLoginItem {
                            confirmAndEnableLaunchAtLogin()
                        } else if !draftLaunchAtLogin {
                            prefs.launchAtLogin = false
                        }
                        onFinish()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .onAppear {
            draftLaunchAtLogin = isFirstLaunch ? true : prefs.launchAtLogin
            didConfirmLoginItem = prefs.launchAtLogin
            refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
        }
    }

    // MARK: - Step 1: 欢迎页

    private var welcomePage: some View {
        VStack(spacing: 18) {
            if let icon = LiteViewBrandIcon.appIconImage() {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 74, height: 74)
            }

            VStack(spacing: 6) {
                Text("欢迎使用 Plane — 定界")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("专为 macOS 原生打造的极速看图、专业标注、精修抠图与全能截录屏工具")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                featureCard(icon: "photo.on.rectangle.angled", title: "极速看图与图库", desc: "支持 15+ 图像与视频格式，系统照片与文件夹一站式浏览")
                featureCard(icon: "pencil.tip.crop.circle", title: "20 种标注与 AI 精修", desc: "矢量箭头、中英真斜体、11 项调色、本地 AI 一键抠图")
                featureCard(icon: "camera.viewfinder", title: "全能截屏与高清录屏", desc: "7 种截屏、双向长截图、4K/GIF 录屏与边录边画")
                featureCard(icon: "pin.fill", title: "快览浮窗与后台钉图", desc: "拖拽外发、桌面置顶钉图，后台同样支持边缘直接缩放")
            }

            HStack(spacing: 8) {
                Image(systemName: "menubar.rectangle")
                    .foregroundStyle(Color.accentColor)
                Text("关闭主窗口后自动隐藏 Dock 图标并释放内存，静默常驻顶部菜单栏随时唤醒。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        }
    }

    private func featureCard(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.11)))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(desc)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.85))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.07), lineWidth: 1))
        )
    }

    // MARK: - Step 2: 系统权限

    private var permissionsPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("授予系统关键权限")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                    Text("全部能力 100% 本地离线运行；可现在按需授权，也可稍后在「设置 → 权限与格式」中补开。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("刷新状态") { refreshPermissions() }
                    .controlSize(.small)
            }

            VStack(spacing: 8) {
                permissionRow(
                    icon: "rectangle.dashed.badge.record",
                    title: "屏幕录制与系统音频",
                    badge: "核心推荐",
                    desc: "用于区域/窗口/滚动长截图、屏幕取色与高清录屏",
                    granted: hasScreenRecording
                ) {
                    _ = CGRequestScreenCaptureAccess()
                    openPrivacyURL("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                }

                permissionRow(
                    icon: "photo.on.rectangle",
                    title: "系统照片图库",
                    badge: nil,
                    desc: "在侧边栏直接浏览、检索与编辑 macOS「照片」图库",
                    granted: hasPhotos
                ) {
                    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                    if status == .denied || status == .restricted {
                        openPrivacyURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")
                    } else {
                        PHPhotoLibrary.requestAuthorization(for: .readWrite) { newStatus in
                            DispatchQueue.main.async {
                                refreshPermissions()
                                if newStatus == .denied || newStatus == .restricted {
                                    openPrivacyURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")
                                }
                            }
                        }
                    }
                }

                permissionRow(
                    icon: "mic.fill",
                    title: "麦克风",
                    badge: nil,
                    desc: "录屏时收录人声讲解与实时音频波形",
                    granted: hasMicrophone
                ) {
                    Task {
                        let ok = await CapturePermissionHelper.ensureMicrophoneAccessIfNeeded()
                        await MainActor.run {
                            refreshPermissions()
                            if !ok { openPrivacyURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") }
                        }
                    }
                }

                permissionRow(
                    icon: "video.fill",
                    title: "摄像头",
                    badge: nil,
                    desc: "录屏时显示画中画人像浮窗",
                    granted: hasCamera
                ) {
                    Task {
                        let ok = await CapturePermissionHelper.ensureCameraAccessIfNeeded()
                        await MainActor.run {
                            refreshPermissions()
                            if !ok { openPrivacyURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") }
                        }
                    }
                }

                permissionRow(
                    icon: "accessibility",
                    title: "辅助功能",
                    badge: nil,
                    desc: "用于滚动长截图窗口滚动控制与辅助交互",
                    granted: hasAccessibility
                ) {
                    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    _ = AXIsProcessTrustedWithOptions(opts)
                    openPrivacyURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                }

                permissionRow(
                    icon: "keyboard",
                    title: "输入监控",
                    badge: nil,
                    desc: "用于录屏按键回显 HUD 与全局滚轮监测",
                    granted: hasInputMonitoring
                ) {
                    _ = CGRequestListenEventAccess()
                    openPrivacyURL("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func permissionRow(icon: String, title: String, badge: String?, desc: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(granted ? Color.green : Color.accentColor)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill((granted ? Color.green : Color.accentColor).opacity(0.12)))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                    if let badge {
                        Text(badge)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    }
                }
                Text(desc)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if granted {
                Label("已授权", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.green)
            } else {
                Button("去授权", action: action)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.85))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.primary.opacity(0.07), lineWidth: 1))
        )
    }

    // MARK: - Step 3: 默认偏好与开机自启确认

    private var preferencesPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("快速完成常用配置")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text("已为你预置最顺手的默认参数，下面几项可按习惯微调，随时可在设置中更改。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 10) {
                // 1. 开机自动启动（静默默认勾选，点击确认后弹出系统提示）
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("开机自动启动（推荐）")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("默认勾选，点击下方「确认并继续」时将向 macOS 注册并弹出系统确认提示。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $draftLaunchAtLogin)
                        .labelsHidden()
                        .toggleStyle(.switch)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(cardBackground)

                // 2. 截屏/录屏保存目录
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("截屏与录屏保存位置")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(prefs.exportDirectoryURL.path)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("选择文件夹…") { chooseSaveDirectory() }
                        .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(cardBackground)

                // 3. 窗口背景材质 + 底栏胶片条风格
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("窗口背景材质")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("默认开启 macOS 原生液态玻璃，也可随时切换纯色")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: $vm.windowBackgroundStyle) {
                        ForEach(WindowBackgroundStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 156)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(cardBackground)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("底部缩略图预览栏风格")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("在 Mac / iPhone 灵动胶片条与 Windows 风格间自由切换")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("", selection: $vm.filmstripStyle) {
                        ForEach(FilmstripStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(cardBackground)

                // 4. 一键设为常用图片默认应用
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("设为常用图片默认打开方式（可选）")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(defaultAssocBanner ?? "一键将 JPG / PNG / HEIC / WebP / GIF 双击关联至 Plane")
                            .font(.system(size: 11.5))
                            .foregroundStyle(defaultAssocBanner != nil ? (defaultAssocIsError ? Color.orange : Color.green) : Color.secondary)
                    }
                    Spacer()
                    Button(isBindingDefaults ? "正在绑定…" : "一键设为默认") {
                        bindCommonImageDefaults()
                    }
                    .disabled(isBindingDefaults)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(cardBackground)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Step 4: 快捷键速览

    private var shortcutsPage: some View {
        let items: [(GlobalCaptureHotkeyAction, String, String)] = [
            (.areaScreenshot, "区域截图", "camera.viewfinder"),
            (.annotatedScreenshot, "截图标注", "pencil.tip.crop.circle"),
            (.scrollingCapture, "滚动长截图", "arrow.down.doc"),
            (.areaRecording, "区域 / 窗口录屏", "record.circle"),
            (.ocrCapture, "OCR 屏幕识字", "text.viewfinder"),
            (.colorPicker, "屏幕取色器", "eyedropper")
        ]

        return VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("一切就绪，指尖即达")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text("记住这 6 组高频快捷键，全部 12 组快捷键均可在设置中随时自定义。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(items, id: \.0.id) { action, title, icon in
                    let isEnabled = prefs.globalHotkeysEnabled && prefs.isHotkeyEnabled(action)
                    let parts = prefs.effectiveShortcut(for: action)?.displayParts ?? []
                    HStack(spacing: 10) {
                        Image(systemName: icon)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor.opacity(0.11)))
                        Text(title)
                            .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                        if isEnabled && !parts.isEmpty {
                            HStack(spacing: 4) {
                                ForEach(Array(parts.enumerated()), id: \.offset) { _, k in
                                    Text(k)
                                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                        .frame(minWidth: 22, minHeight: 22)
                                        .padding(.horizontal, 4)
                                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
                                }
                            }
                        } else {
                            Text(isEnabled ? "未设置" : "已停用")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(cardBackground)
                }
            }

            HStack(spacing: 10) {
                if let mbIcon = LiteViewBrandIcon.menuBarTemplateImage() {
                    Image(nsImage: mbIcon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                }
                Text("点击屏幕右上角顶部菜单栏中的 Plane 图标，随时展开截图、录屏与历史记录面板。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.08)))

            Spacer(minLength: 0)
        }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.85))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Color.primary.opacity(0.07), lineWidth: 1))
    }

    // MARK: - Helpers

    private func refreshPermissions() {
        hasScreenRecording = CGPreflightScreenCaptureAccess()
        let photoStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        hasPhotos = (photoStatus == .authorized || photoStatus == .limited)
        hasMicrophone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        hasCamera = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        hasAccessibility = AXIsProcessTrusted()
        hasInputMonitoring = CGPreflightListenEventAccess()
    }

    private func openPrivacyURL(_ urlString: String) {
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }

    private func chooseSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "设为默认保存目录"
        if panel.runModal() == .OK, let url = panel.url {
            prefs.exportDirectoryURL = url
        }
    }

    private func confirmAndEnableLaunchAtLogin() {
        didConfirmLoginItem = true
        // 先弹出系统确认弹窗，用户点确认后再向 macOS SMAppService 注册（触发系统后台登录项通知）
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "确认开启「开机自动启动」？"
        alert.informativeText = "开启后，Plane 将在您登录 macOS 时静默就绪于顶部菜单栏（关闭主窗口极低内存常驻）。注册时系统右上角可能会弹出允许后台项目的系统通知。"
        alert.addButton(withTitle: "允许开机自启")
        alert.addButton(withTitle: "暂不开启")

        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn {
            prefs.launchAtLogin = true
            if #available(macOS 13.0, *), SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } else {
            draftLaunchAtLogin = false
            prefs.launchAtLogin = false
        }
    }

    private func bindCommonImageDefaults() {
        isBindingDefaults = true
        defaultAssocBanner = nil
        defaultAssocIsError = false
        let types: [UTType] = [.jpeg, .png, .heic, .webP, .gif]
        let appURL = Bundle.main.bundleURL
        Task { @MainActor in
            var succeeded = 0
            var failed = 0
            for ut in types {
                do {
                    try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: ut)
                    succeeded += 1
                } catch {
                    failed += 1
                }
            }
            isBindingDefaults = false
            if failed == 0 {
                defaultAssocIsError = false
                defaultAssocBanner = "已将全部 \(succeeded) 项常用图片格式绑定为 Plane 默认打开"
            } else if succeeded > 0 {
                defaultAssocIsError = true
                defaultAssocBanner = "已绑定 \(succeeded) 项，\(failed) 项失败"
            } else {
                defaultAssocIsError = true
                defaultAssocBanner = "绑定失败（\(failed) 项未能设置默认应用）"
            }
        }
    }
}
