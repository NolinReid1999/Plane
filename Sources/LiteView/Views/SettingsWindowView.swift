import AppKit
import AVFoundation
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Settings Navigation State

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "通用"
    case capture = "屏幕捕获"
    case shortcuts = "键盘快捷键"
    case menuBar = "菜单栏"
    case media = "图片与视频"
    case permissions = "权限与格式"
    case advanced = "高级"
    case about = "关于"

    var id: String { rawValue }

    static let groups: [[SettingsTab]] = [
        [.general, .capture, .shortcuts],
        [.menuBar, .media],
        [.permissions, .advanced]
    ]

    /// 优先匹配的 macOS 系统官方应用图标路径（NSWorkspace 原生 Retina 图标）
    var officialSystemAppPath: String? {
        switch self {
        case .general: return "/System/Applications/System Settings.app"
        case .capture: return "/System/Applications/Utilities/Screenshot.app"
        case .shortcuts: return "/System/Applications/Shortcuts.app"
        case .media: return "/System/Applications/Photos.app"
        default: return nil
        }
    }

    var iconName: String {
        switch self {
        case .general: return "gear"
        case .capture: return "camera.viewfinder"
        case .shortcuts: return "command"
        case .menuBar: return "switch.2"
        case .media: return "photo.on.rectangle.angled"
        case .permissions: return "hand.raised.fill"
        case .advanced: return "wrench.and.screwdriver.fill"
        case .about: return "info.circle.fill"
        }
    }

    /// 与 macOS 系统设置 1:1 对齐的官方色阶（用于系统设置专属图标与降级兜底）
    var gradientColors: [Color] {
        switch self {
        case .general:
            return [Color(red: 0.62, green: 0.63, blue: 0.66), Color(red: 0.44, green: 0.45, blue: 0.48)]
        case .capture:
            return [Color(red: 0.22, green: 0.60, blue: 1.0), Color(red: 0.04, green: 0.42, blue: 0.94)]
        case .shortcuts:
            return [Color(red: 0.22, green: 0.48, blue: 0.96), Color(red: 0.92, green: 0.30, blue: 0.56)]
        case .menuBar:
            // macOS「控制中心」官方金属银灰双开关图标色阶
            return [Color(red: 0.62, green: 0.63, blue: 0.66), Color(red: 0.42, green: 0.43, blue: 0.46)]
        case .media:
            return [Color(red: 0.98, green: 0.36, blue: 0.48), Color(red: 0.88, green: 0.20, blue: 0.42)]
        case .permissions:
            // macOS「隐私与安全性」官方深海蓝白手掌图标色阶
            return [Color(red: 0.16, green: 0.58, blue: 1.0), Color(red: 0.00, green: 0.38, blue: 0.92)]
        case .advanced:
            // macOS 系统设置深空钛灰工具图标色阶
            return [Color(red: 0.38, green: 0.39, blue: 0.42), Color(red: 0.20, green: 0.21, blue: 0.24)]
        case .about:
            return [Color(red: 0.18, green: 0.58, blue: 1.0), Color(red: 0.02, green: 0.42, blue: 0.92)]
        }
    }
}

/// 内存级缓存 macOS 系统官方图标，零重复磁盘读取
@MainActor
enum AppleOfficialIconCache {
    private static var cache: [String: NSImage] = [:]

    static func image(forSystemAppPath path: String) -> NSImage? {
        if let cached = cache[path] { return cached }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let img = NSWorkspace.shared.icon(forFile: path)
        cache[path] = img
        return img
    }

    static func clear() {
        cache.removeAll()
    }
}

/// Apple 官方风格设置边栏图标（优先使用 macOS 原生系统应用图标，系统设置专属项 1:1 复刻 macOS 系统设置边栏 squircle 质感）
private struct AppleOfficialSettingsIcon: View {
    let tab: SettingsTab
    var size: CGFloat = 24

    var body: some View {
        if let path = tab.officialSystemAppPath,
           let sysImage = AppleOfficialIconCache.image(forSystemAppPath: path) {
            // macOS .icns 应用图标四周自带约 10% 透明留白，适度放大使可见圆角矩形与原生 squircle 像素级等大
            Image(nsImage: sysImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size * 1.18, height: size * 1.18)
                .frame(width: size, height: size)
        } else {
            let corner = size * 0.235
            ZStack {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: tab.gradientColors,
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                // 顶部极细高光折射边（还原 macOS 系统设置官方图标立体感）
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.45), Color.white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.7
                    )

                Image(systemName: tab.iconName)
                    .font(.system(size: size * 0.54, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white)
                    .shadow(color: Color.black.opacity(0.22), radius: 1, y: 0.6)
            }
            .frame(width: size, height: size)
            .shadow(color: Color.black.opacity(0.16), radius: 1.8, y: 0.8)
        }
    }
}

enum CaptureSubPane: String, CaseIterable, Identifiable {
    case general = "通用"
    case screenshot = "截图"
    case recording = "录屏"
    case quickAccess = "快速预览浮窗"
    case pin = "钉图"

    var id: String { rawValue }
}

enum MediaSubPane: String, CaseIterable, Identifiable {
    case image = "图片"
    case video = "视频"

    var id: String { rawValue }
}

@MainActor
final class SettingsNavigationState: ObservableObject {
    static let shared = SettingsNavigationState()

    @Published var selectedTab: SettingsTab = .capture
    @Published var capturePane: CaptureSubPane = .general
    @Published var mediaPane: MediaSubPane = .image
    @Published var aboutSubTab: Int = 0
    @Published var shouldAutoTriggerUpdateCheck: Bool = false
    @Published var isSettingsWindowVisible: Bool = false

    private init() {}
}

// MARK: - Search Index

private struct SettingsSearchEntry: Identifiable {
    let id = UUID()
    let title: String
    let tab: SettingsTab
    var capturePane: CaptureSubPane?
    var mediaPane: MediaSubPane?
    var aboutSubTab: Int? = nil
    var keywords: String = ""

    var location: String {
        if let capturePane { return "\(tab.rawValue) › \(capturePane.rawValue)" }
        if let mediaPane { return "\(tab.rawValue) › \(mediaPane.rawValue)" }
        if aboutSubTab == 1 { return "\(tab.rawValue) › 软件更新" }
        return tab.rawValue
    }

    static let all: [SettingsSearchEntry] = {
        func g(_ title: String, _ tab: SettingsTab, _ kw: String = "") -> SettingsSearchEntry {
            SettingsSearchEntry(title: title, tab: tab, keywords: kw)
        }
        func c(_ title: String, _ pane: CaptureSubPane, _ kw: String = "") -> SettingsSearchEntry {
            SettingsSearchEntry(title: title, tab: .capture, capturePane: pane, keywords: kw)
        }
        func m(_ title: String, _ pane: MediaSubPane, _ kw: String = "") -> SettingsSearchEntry {
            SettingsSearchEntry(title: title, tab: .media, mediaPane: pane, keywords: kw)
        }
        return [
            g("开机自动启动", .general, "login startup"),
            g("显示菜单栏图标", .general, "menu bar icon"),
            g("外观 浅色 深色 材质", .general, "appearance theme dark light glass material"),
            g("保存位置 与 文件命名", .general, "export directory folder naming template"),
            c("包含 Plane 自身窗口", .general, "app own window"),
            c("截图包含钉图", .general, "pin pinned window include screenshot 钉图"),
            c("隐藏桌面图标与小组件", .general, "desktop icons widgets"),
            c("选区暗色遮罩", .general, "overlay selection"),
            c("自动识别窗口", .general, "detect window"),
            c("冻结屏幕", .general, "freeze"),
            c("放大镜", .general, "magnifier zoom"),
            c("取色格式", .general, "color picker hex rgb"),
            c("屏幕标尺", .general, "ruler"),
            c("快门音效", .general, "sound"),
            c("截图格式 PNG HEIC JPEG", .screenshot, "format quality"),
            c("剪贴板内容", .screenshot, "clipboard copy"),
            c("截图包含鼠标光标", .screenshot, "cursor"),
            c("窗口阴影", .screenshot, "window shadow"),
            c("区域截图窗口高亮", .screenshot, "area window highlight full border 整窗亮起 仅亮边线 边线 自动识别"),
            c("延时截图", .screenshot, "delay timer"),
            c("滚动长截图提示", .screenshot, "scrolling"),
            c("智能抠图与自动裁切", .screenshot, "cutout autocrop"),
            c("截图标注完成后显示浮窗 / 完成按钮复制", .screenshot, "annotate done quick access copy"),
            c("截取后动作", .quickAccess, "after capture"),
            c("快速预览浮窗位置与大小", .quickAccess, "quick access position scale"),
            c("自动关闭倒计时", .quickAccess, "auto dismiss"),
            c("拖拽分享", .quickAccess, "drag share"),
            c("钉图实时预览 / 钉图按钮 / 钉图缩放方式", .pin, "pin zoom copy save open delete"),
            c("录屏格式 帧率 画质 GIF", .recording, "format fps quality gif"),
            c("录屏最高分辨率", .recording, "resolution"),
            c("倒计时", .recording, "countdown"),
            c("系统声音 / 麦克风", .recording, "audio microphone"),
            c("摄像头画中画", .recording, "camera continuity"),
            c("点击波纹高亮", .recording, "mouse highlight click"),
            c("按键显示 HUD", .recording, "keystroke"),
            g("全局快捷键", .shortcuts, "hotkey shortcut"),
            g("菜单栏图标样式与工具独立开关 / 拼图", .menuBar, "menu bar sections tools collage 拼图"),
            m("打开图片默认缩放 / 真实尺寸基准", .image, "zoom fit actual pixel"),
            m("底部文件夹预览风格 / 工具栏固定", .image, "filmstrip toolbar pin"),
            m("所有文件夹默认排序 / 网格排列方向 / 缩略图", .image, "grid sort direction top bottom photos folder"),
            m("保存 / 完成 按钮逻辑", .image, "save done swap"),
            m("侧边栏常用位置", .image, "sidebar locations photos downloads"),
            SettingsSearchEntry(title: "检查更新与版本信息", tab: .about, aboutSubTab: 1, keywords: "update check version"),
            m("视频自动播放 循环 倍速", .video, "autoplay loop rate"),
            m("视频快进步长 控制条", .video, "seek step controls"),
            g("屏幕录制权限", .permissions, "screen recording"),
            g("麦克风 / 摄像头 / 辅助功能 / 输入监控权限", .permissions, "microphone camera accessibility input monitoring keystroke 输入监控 按键 HUD"),
            g("图片默认打开方式绑定 / 格式绑定", .permissions, "default open associate jpg png heic webp gif tiff bmp avif raw format"),
            g("视频默认打开方式绑定 / 格式绑定", .permissions, "default open associate mp4 mov m4v mkv webm avi format"),
            g("导入 / 导出配置", .advanced, "config backup"),
            g("恢复默认设置", .advanced, "reset defaults"),
            g("关于 Plane", .about, "version plane 定界")
        ]
    }()
}

// MARK: - Root Settings Window View

struct SettingsWindowView: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject private var prefs = CapturePreferences.shared
    @ObservedObject private var nav = SettingsNavigationState.shared

    @State private var query = ""
    @FocusState private var isSearchFocused: Bool

    private var appVersionText: String {
        PlaneReleaseConfig.displayVersion
    }

    private var searchResults: [SettingsSearchEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return SettingsSearchEntry.all.filter {
            $0.title.lowercased().contains(q) || $0.keywords.lowercased().contains(q) || $0.tab.rawValue.contains(q)
        }
    }

    var body: some View {
        ZStack {
            WindowBackdropView(style: vm.windowBackgroundStyle)

            HStack(spacing: 0) {
                sidebar
                Divider().opacity(0.28)
                detailArea
            }
        }
        .frame(minWidth: 920, idealWidth: 980, maxWidth: 1160, minHeight: 640, idealHeight: 720, maxHeight: 940)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, 14)
                .padding(.top, 24)
                .padding(.bottom, 12)

            ScrollView(.vertical, showsIndicators: false) {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    browseContent
                } else {
                    searchList
                }
            }
            .defaultScrollAnchor(.top)
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
        }
        .frame(width: 238)
        .frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.025))
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("搜索设置", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .focused($isSearchFocused)
                .onSubmit {
                    if let first = searchResults.first { open(first) }
                }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 32)
        .background(Capsule().fill(Color.primary.opacity(0.065)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(isSearchFocused ? 0.20 : 0.06), lineWidth: 1))
    }

    private var browseContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            profileHeader

            ForEach(Array(SettingsTab.groups.enumerated()), id: \.offset) { groupIdx, group in
                if groupIdx > 0 {
                    Divider()
                        .opacity(0.22)
                        .padding(.horizontal, 8)
                }
                VStack(spacing: 3) {
                    ForEach(group) { tab in
                        sidebarRow(tab)
                    }
                }
            }
        }
    }

    private var profileHeader: some View {
        let isSelected = nav.selectedTab == .about
        return Button {
            nav.selectedTab = .about
        } label: {
            HStack(spacing: 11) {
                if let icon = LiteViewBrandIcon.appIconImage() {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 40, height: 40)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Plane")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                    HStack(spacing: 5) {
                        Circle().fill(Color.green).frame(width: 6.5, height: 6.5)
                        Text(appVersionText)
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 56)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func sidebarRow(_ tab: SettingsTab) -> some View {
        let isSelected = nav.selectedTab == tab
        return Button {
            nav.selectedTab = tab
        } label: {
            HStack(spacing: 11) {
                AppleOfficialSettingsIcon(tab: tab, size: 24)

                Text(tab.rawValue)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var searchList: some View {
        VStack(spacing: 4) {
            if searchResults.isEmpty {
                Text("没有匹配的设置")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 28)
            } else {
                ForEach(searchResults) { entry in
                    Button {
                        open(entry)
                    } label: {
                        HStack(spacing: 9) {
                            AppleOfficialSettingsIcon(tab: entry.tab, size: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(entry.location)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func open(_ entry: SettingsSearchEntry) {
        nav.selectedTab = entry.tab
        if let p = entry.capturePane { nav.capturePane = p }
        if let p = entry.mediaPane { nav.mediaPane = p }
        if let sub = entry.aboutSubTab { nav.aboutSubTab = sub }
        query = ""
    }

    // MARK: Detail

    private var activeDetailPageID: String {
        switch nav.selectedTab {
        case .capture:
            return "\(nav.selectedTab.rawValue)|\(nav.capturePane.rawValue)"
        case .media:
            return "\(nav.selectedTab.rawValue)|\(nav.mediaPane.rawValue)"
        case .about:
            return "\(nav.selectedTab.rawValue)|\(nav.aboutSubTab)"
        default:
            return nav.selectedTab.rawValue
        }
    }

    private var detailArea: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text(nav.selectedTab.rawValue)
                    .font(.system(size: 21, weight: .bold))
                Spacer()
                if nav.selectedTab == .capture {
                    Picker("", selection: $nav.capturePane) {
                        ForEach(CaptureSubPane.allCases) { p in Text(p.rawValue).tag(p) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 480)
                } else if nav.selectedTab == .media {
                    Picker("", selection: $nav.mediaPane) {
                        ForEach(MediaSubPane.allCases) { p in Text(p.rawValue).tag(p) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 190)
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 24)
            .padding(.bottom, 14)

            Divider().opacity(0.24)

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id("settingsPageTopAnchor")
                        VStack(alignment: .leading, spacing: 20) {
                            switch nav.selectedTab {
                            case .general: GeneralSettingsPage(prefs: prefs, vm: vm)
                            case .capture: CaptureSettingsPage(prefs: prefs, pane: nav.capturePane)
                            case .shortcuts: ShortcutsSettingsPage(prefs: prefs)
                            case .menuBar: MenuBarSettingsPage(prefs: prefs)
                            case .media:
                                if nav.mediaPane == .image { ImageSettingsPage(vm: vm) } else { VideoSettingsPage(vm: vm) }
                            case .permissions: PermissionsSettingsPage()
                            case .advanced: AdvancedSettingsPage(prefs: prefs)
                            case .about: AboutSettingsPage(vm: vm, prefs: prefs, version: appVersionText)
                            }
                        }
                        .padding(.horizontal, 26)
                        .padding(.vertical, 22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(SettingsScrollTopResetter(pageID: activeDetailPageID))
                }
                .defaultScrollAnchor(.top)
                .id(activeDetailPageID)
                .onAppear {
                    if !isSearchFocused {
                        NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                    proxy.scrollTo("settingsPageTopAnchor", anchor: .top)
                }
            }
            .onChange(of: activeDetailPageID) { _, _ in
                if !isSearchFocused {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
            }
        }
    }
}

// MARK: - Settings Scroll Top Resetter (AppKit NSScrollView exact top anchor)

private struct SettingsScrollTopResetter: NSViewRepresentable {
    let pageID: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { Self.scrollToTop(from: view) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { Self.scrollToTop(from: view) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { Self.scrollToTop(from: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if context.coordinator.lastPageID != pageID {
            context.coordinator.lastPageID = pageID
            DispatchQueue.main.async { Self.scrollToTop(from: nsView) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { Self.scrollToTop(from: nsView) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(lastPageID: pageID) }

    final class Coordinator {
        var lastPageID: String
        init(lastPageID: String) { self.lastPageID = lastPageID }
    }

    @MainActor
    private static func scrollToTop(from view: NSView) {
        guard let scrollView = view.enclosingScrollView,
              let docView = scrollView.documentView else { return }
        if let win = scrollView.window,
           let frView = win.firstResponder as? NSView,
           frView.isDescendant(of: scrollView) {
            win.makeFirstResponder(nil)
        }
        let clipBounds = scrollView.contentView.bounds
        let topY: CGFloat = docView.isFlipped
            ? -scrollView.contentInsets.top
            : max(0, docView.bounds.height - clipBounds.height + scrollView.contentInsets.top)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: topY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

// MARK: - Compact Primitives

private struct InfoHint: View {
    let text: String
    @State private var hovering = false

    var body: some View {
        Image(systemName: "info.circle")
            .font(.system(size: 12.5))
            .foregroundStyle(hovering ? Color.accentColor : Color.secondary.opacity(0.68))
            .padding(3)
            .contentShape(Circle())
            .onHover { hovering = $0 }
            .popover(isPresented: $hovering, arrowEdge: .bottom) {
                Text(text)
                    .font(.system(size: 12.5))
                    .lineSpacing(2.5)
                    .padding(12)
                    .frame(maxWidth: 280, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
    }
}

private struct PendingBadge: View {
    var body: some View {
        Text("待实现")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.orange.opacity(0.14)))
    }
}

private struct ToggleCell: View {
    let title: String
    var hint: String = ""
    var info: String = ""
    var pending: Bool = false
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: hint.isEmpty ? .center : .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(Color.primary)
                    if !info.isEmpty {
                        InfoHint(text: info)
                    }
                    if pending { PendingBadge() }
                }
                if !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 10)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.top, hint.isEmpty ? 0 : 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: hint.isEmpty ? .leading : .topLeading)
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.032))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.055), lineWidth: 0.75)
        )
    }
}

private struct ToggleGrid<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())],
            alignment: .leading,
            spacing: 12
        ) {
            content()
        }
    }
}

private func settingsDivider() -> some View {
    Divider().opacity(0.22)
}

// MARK: - Page: General

private struct GeneralSettingsPage: View {
    @ObservedObject var prefs: CapturePreferences
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardSection(title: "启动与外观") {
                ToggleGrid {
                    ToggleCell(title: "开机自动启动", isOn: $prefs.launchAtLogin)
                    ToggleCell(title: "显示菜单栏图标", isOn: $prefs.showMenuBarIcon)
                    ToggleCell(title: "快门与完成音效", isOn: $prefs.playCaptureSound)
                }
                if prefs.launchAtLoginRequiresApproval {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                        Text("开机自启尚需在「系统设置 → 登录项」中批准后台运行")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("打开登录项设置") {
                            if #available(macOS 13.0, *) {
                                SMAppService.openSystemSettingsLoginItems()
                            }
                        }
                        .controlSize(.mini)
                    }
                    .padding(.top, 2)
                } else if let loginErr = prefs.launchAtLoginLastError, !loginErr.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                        Text("开机自启配置失败：\(loginErr)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                    .padding(.top, 2)
                }
                settingsDivider()
                SettingsRow(title: "外观主题") {
                    Picker("", selection: $prefs.appAppearanceMode) {
                        Text("跟随系统").tag("system")
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                settingsDivider()
                SettingsRow(title: "控件材质") {
                    Picker("", selection: $vm.windowBackgroundStyle) {
                        ForEach(WindowBackgroundStyle.allCases) { style in
                            Label(style.rawValue, systemImage: style.iconName).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
            }

            SettingsCardSection(title: "保存位置") {
                SettingsRow(title: "导出文件夹", description: prefs.exportDirectoryURL.path) {
                    HStack(spacing: 8) {
                        Text(prefs.exportDirectoryURL.lastPathComponent)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(maxWidth: 150, alignment: .trailing)
                        Button("打开") { NSWorkspace.shared.open(prefs.exportDirectoryURL) }
                            .controlSize(.small)
                        Button("更改…") { prefs.chooseExportDirectory() }
                            .controlSize(.small)
                    }
                }
                settingsDivider()
                ToggleGrid {
                    ToggleCell(title: "截图自动保存", isOn: saveBinding(.screenshot))
                    ToggleCell(title: "录屏自动保存", isOn: saveBinding(.recording))
                    ToggleCell(title: "按月份建子文件夹", isOn: $prefs.organizeByMonthSubfolder)
                    ToggleCell(title: "另存后在访达定位", isOn: $prefs.quickAccessOpenInFinderAfterSave)
                }
            }

            SettingsCardSection(title: "捕获历史记录来源文件夹") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("除了默认保存位置外，以下文件夹中的截图与录屏也将汇总展示在「捕获历史记录」中")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    // 默认保存位置（不可删除）
                    HStack(spacing: 8) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(Color.accentColor)
                            .font(.system(size: 14))
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(prefs.exportDirectoryURL.lastPathComponent)
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text("(默认保存位置)")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                            }
                            Text(prefs.exportDirectoryURL.path)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([prefs.exportDirectoryURL])
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.primary.opacity(0.04))
                    )

                    // 用户添加的来源文件夹列表
                    if !prefs.captureHistorySourceFolderPaths.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(Array(prefs.captureHistorySourceFolderPaths.enumerated()), id: \.element) { index, path in
                                let url = URL(fileURLWithPath: path)
                                HStack(spacing: 8) {
                                    Image(systemName: "folder.badge.gearshape")
                                        .foregroundStyle(.secondary)
                                        .font(.system(size: 14))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(url.lastPathComponent)
                                            .font(.system(size: 12.5, weight: .medium))
                                        Text(path)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Button("在访达中显示") {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                    .controlSize(.small)

                                    Button(role: .destructive) {
                                        prefs.removeCaptureHistorySourceFolder(at: index)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(.red)
                                    }
                                    .buttonStyle(.plain)
                                    .help("从历史记录来源中移除")
                                }
                                .padding(8)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(Color.primary.opacity(0.03))
                                )
                            }
                        }
                    }

                    HStack {
                        Button {
                            chooseAdditionalCaptureHistoryFolder()
                        } label: {
                            Label("添加来源文件夹…", systemImage: "plus.circle.fill")
                        }
                        .controlSize(.small)

                        Spacer()
                    }
                }
            }

            SettingsCardSection(title: "文件命名") {
                SettingsRow(title: "截图模板", description: "预览：\(screenshotPreview)") {
                    TextField("", text: $prefs.screenshotFileNameTemplate)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                }
                SettingsRow(title: "录屏模板", description: "预览：\(recordingPreview)") {
                    TextField("", text: $prefs.recordingFileNameTemplate)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                }
                settingsDivider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Text("可用变量")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        InfoHint(text: "点击变量追加到截图模板；录屏模板可手动输入。{datetime}=日期时间，{ms}=毫秒，{app}=前台应用名，{width}/{height}=像素尺寸，{type}=screenshot/recording")
                        Spacer()
                        Button("恢复默认模板") { prefs.resetNamingDefaults() }
                            .controlSize(.small)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 5)], alignment: .leading, spacing: 5) {
                        ForEach(CaptureOutputNaming.availableTokens, id: \.self) { token in
                            Button(token) { prefs.screenshotFileNameTemplate += token }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .font(.system(size: 10.5, design: .monospaced))
                        }
                    }
                }
            }
        }
    }

    private func saveBinding(_ type: CaptureType) -> Binding<Bool> {
        Binding(
            get: { prefs.isAfterCaptureEnabled(.save, for: type) },
            set: { prefs.setAfterCapture(.save, for: type, enabled: $0) }
        )
    }

    private func chooseAdditionalCaptureHistoryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        panel.prompt = "添加为来源"
        panel.message = "选择包含截图或录屏的文件夹"
        if panel.runModal() == .OK {
            for url in panel.urls {
                prefs.addCaptureHistorySourceFolder(url)
            }
        }
    }

    private var screenshotPreview: String {
        CaptureOutputNaming.sampleOutputName(template: prefs.screenshotFileNameTemplate, kind: .screenshot, ext: prefs.imageFormat.fileExtension)
    }

    private var recordingPreview: String {
        CaptureOutputNaming.sampleOutputName(template: prefs.recordingFileNameTemplate, kind: .recording, ext: prefs.recordingFormat.fileExtension)
    }
}

// MARK: - Page: Capture & Recording (5 sub tabs: 通用 / 截图 / 录屏 / 快速预览浮窗 / 钉图)

private struct CaptureSettingsPage: View {
    @ObservedObject var prefs: CapturePreferences
    let pane: CaptureSubPane

    @State private var microphoneDevices: [RecordingMicrophoneDevice] = [
        RecordingMicrophoneDevice(id: RecordingMicrophoneDevice.systemDefaultID, name: "", isSystemDefault: true, isUnavailable: false)
    ]
    @State private var cameraDevices: [RecordingCameraDevice] = [
        RecordingCameraDevice(id: RecordingCameraDevice.systemDefaultID, name: "", isSystemDefault: true, isUnavailable: false, isContinuityCamera: false)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            switch pane {
            case .general: generalPane
            case .screenshot: screenshotPane
            case .recording: recordingPane
            case .quickAccess: quickAccessPane
            case .pin: pinPane
            }
        }
    }

    // MARK: 通用

    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardSection(title: "应用、窗口与桌面") {
                ToggleGrid {
                    ToggleCell(title: "截图包含 Plane", info: "默认排除 Plane 窗口本身，开启后可用于制作教程", isOn: $prefs.includeOwnAppInCapture)
                    ToggleCell(title: "截图包含钉图", info: "截图时保留置顶在屏幕上的钉图浮窗", isOn: $prefs.includePinnedWindowsInCapture)
                    ToggleCell(title: "录屏包含 Plane", isOn: $prefs.includeOwnAppInRecording)
                    ToggleCell(title: "隐藏桌面图标", isOn: $prefs.hideDesktopIcons)
                    ToggleCell(title: "隐藏桌面小组件", isOn: $prefs.hideDesktopWidgets)
                }
            }

            SettingsCardSection(title: "选区与叠层") {
                ToggleGrid {
                    ToggleCell(title: "区域选区时冻结屏幕", info: "定格悬浮菜单并以原始像素取色", isOn: $prefs.freezeScreenOnArea)
                    ToggleCell(title: "显示选区暗色遮罩", isOn: $prefs.showSelectionAreaOverlay)
                    ToggleCell(title: "自动识别光标下窗口", info: "移动光标时自动高亮可截取的窗口", isOn: $prefs.autoDetectWindowUnderCursor)
                }
            }

            SettingsCardSection(title: "放大镜与取色标尺") {
                ToggleGrid {
                    ToggleCell(title: "默认开启放大镜", info: "冻结屏幕后光标旁显示 2x 像素细节，按 Z 键可显隐", isOn: $prefs.showMagnifierByDefault)
                    ToggleCell(title: "显示取色色值栏", info: "放大镜底部显示色块与色值，按 C 复制", isOn: $prefs.showMagnifierColorPanel)
                    ToggleCell(title: "反转滚轮缩放方向", isOn: $prefs.reverseMagnifierZoomDirection)
                }
                settingsDivider()
                HStack(spacing: 14) {
                    labeledPicker("放大镜尺寸") {
                        Picker("", selection: $prefs.magnifierSize) {
                            ForEach(MagnifierSizeOption.allCases) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 110)
                    }
                    labeledPicker("取色格式") {
                        Picker("", selection: $prefs.colorPickerFormat) {
                            ForEach(ColorPickerFormat.allCases) { Text($0.title).tag($0) }
                        }
                        .frame(width: 100)
                    }
                    labeledPicker("标尺单位") {
                        Picker("", selection: $prefs.screenRulerUnit) {
                            ForEach(ScreenRulerUnit.allCases) { Text($0.displayName).tag($0) }
                        }
                        .frame(width: 120)
                    }
                }
                settingsDivider()
                SettingsRow(title: "边缘检测容差", info: "数值越大，屏幕标尺对渐变背景越宽容") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(prefs.screenRulerEdgeTolerance) },
                                set: { prefs.screenRulerEdgeTolerance = Int($0.rounded()) }
                            ),
                            in: 1...24, step: 1
                        )
                        .frame(width: 150)
                        Text("\(prefs.screenRulerEdgeTolerance)")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 24, alignment: .trailing)
                    }
                }
            }
        }
    }

    // MARK: 截图

    private var screenshotPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardSection(title: "格式与剪贴板") {
                HStack(alignment: .center, spacing: 18) {
                    HStack(spacing: 6) {
                        Text("输出格式")
                            .font(.system(size: 13.5, weight: .medium))
                        InfoHint(text: "PNG 无损保留 Display P3；HEIC / JPEG 体积更小")
                        Picker("", selection: $prefs.imageFormat) {
                            ForEach(CaptureImageFormat.allCases) { Text($0.displayName).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 152)
                    }

                    Spacer(minLength: 10)

                    HStack(spacing: 6) {
                        Text("剪贴板内容")
                            .font(.system(size: 13.5, weight: .medium))
                        InfoHint(text: "「文件 + 图像」可兼顾聊天直接粘贴与访达文件粘贴")
                        Picker("", selection: $prefs.clipboardPolicy) {
                            ForEach(ClipboardCopyPolicy.allCases) { Text($0.displayName).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 152)
                    }
                }
                .padding(.vertical, 4)

                if prefs.imageFormat != .png {
                    settingsDivider()
                    SettingsRow(title: "压缩画质") {
                        HStack(spacing: 8) {
                            Slider(value: $prefs.jpegQuality, in: 0.5...1.0, step: 0.02)
                                .frame(width: 140)
                            Text("\(Int((prefs.jpegQuality * 100).rounded()))%")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 42, alignment: .trailing)
                        }
                    }
                }
            }

            SettingsCardSection(title: "截图行为") {
                ToggleGrid {
                    ToggleCell(title: "显示鼠标光标", isOn: $prefs.showCursorInScreenshot)
                    ToggleCell(title: "窗口包含原生阴影", isOn: $prefs.includeWindowShadow)
                    ToggleCell(title: "实时穿透点击", info: "截图选区期间允许点击穿透到下层窗口（需辅助功能权限）", isOn: $prefs.livePassthrough)
                    ToggleCell(title: "滚动长截图提示", isOn: $prefs.scrollingCaptureShowHints)
                }
                settingsDivider()
                SettingsRow(
                    title: "区域截图窗口高亮",
                    description: "悬停自动识别窗口时，整窗亮起或仅高亮窗口边线"
                ) {
                    Picker("", selection: $prefs.areaWindowHighlightStyle) {
                        ForEach(AreaWindowHighlightStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 176)
                }
                settingsDivider()
                SettingsRow(title: "延时截图默认倒计时", description: "仅在「延时」菜单中选择全屏或区域截图时生效") {
                    Picker("", selection: Binding(
                        get: { prefs.delaySeconds > 0 ? prefs.delaySeconds : 3 },
                        set: { prefs.delaySeconds = $0 }
                    )) {
                        Text("3 秒").tag(3)
                        Text("5 秒").tag(5)
                        Text("10 秒").tag(10)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 176)
                }
            }

            SettingsCardSection(title: "截图标注完成后") {
                ToggleGrid {
                    ToggleCell(
                        title: "完成后显示浮窗",
                        hint: "点击截图标注的完成按钮后弹出快速预览浮窗",
                        isOn: $prefs.screenshotAnnotateShowQuickAccessOnDone
                    )
                    ToggleCell(
                        title: "完成按钮同时复制",
                        hint: "点击截图标注的完成按钮时将标注结果复制到剪贴板",
                        isOn: $prefs.screenshotAnnotateCopyOnDone
                    )
                }
            }

            SettingsCardSection(title: "智能抠图") {
                ToggleGrid {
                    ToggleCell(title: "抠图后自动裁切主体", isOn: $prefs.backgroundCutoutAutoCrop)
                }
            }
        }
    }

    // MARK: 快速预览浮窗（与实际 QuickAccessCardView 100% 实时同步）

    private struct SnapzyQuickAccessLivePreview: View {
        @ObservedObject var prefs: CapturePreferences
        @State private var isAnimating: Bool = true
        @State private var demoFavorited: Bool = false

        private var previewScale: CGFloat {
            CGFloat(min(max(prefs.quickAccessOverlayScale, 0.75), 1.35))
        }

        var body: some View {
            let cardW = (232 * previewScale).rounded()
            let cardH = (138 * previewScale).rounded()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("桌面浮窗实时效果预览")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)

                    Spacer()

                    Button("▶ 播放出现动画") {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            isAnimating = false
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                            withAnimation(.spring(response: 0.36, dampingFraction: 0.78)) {
                                isAnimating = true
                            }
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }

                ZStack(alignment: .center) {
                    LinearGradient(
                        colors: [Color.blue.opacity(0.22), Color.purple.opacity(0.18), Color.indigo.opacity(0.28)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text("屏幕\(prefs.quickAccessPosition.displayName) · 缩放 \(Int((prefs.quickAccessOverlayScale * 100).rounded()))%")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.75))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        }
                    }

                    if isAnimating {
                        ZStack {
                            // 模拟截图画面背景
                            LinearGradient(
                                colors: [Color(red: 0.14, green: 0.42, blue: 0.88), Color(red: 0.38, green: 0.24, blue: 0.78), Color(red: 0.78, green: 0.32, blue: 0.56)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            .overlay {
                                VStack(spacing: 3) {
                                    Image(systemName: "hand.draw")
                                        .font(.system(size: 11, weight: .medium))
                                    Text("中间拖拽区")
                                        .font(.system(size: 9.5, weight: .medium))
                                }
                                .foregroundStyle(.white.opacity(0.42))
                                .allowsHitTesting(false)
                            }

                            Color.black.opacity(0.24)
                                .allowsHitTesting(false)

                            // 与实际浮窗完全共用同一套两行叠层按钮组件
                            QuickAccessOverlayButtonsView(
                                actions: prefs.orderedEnabledQuickAccessActions,
                                hideLabels: prefs.quickAccessHideButtonLabels,
                                uiScale: previewScale * 0.92,
                                isFavorited: demoFavorited,
                                isVideo: false
                            ) { action in
                                if action == .favorite {
                                    demoFavorited.toggle()
                                }
                            }
                        }
                        .frame(width: cardW, height: cardH)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
                        .transition(transitionForAnimation(prefs.quickAccessAnimationStyle))
                    }
                }
                .frame(height: max(186, cardH + 46))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
        }

        private func transitionForAnimation(_ style: String) -> AnyTransition {
            switch style {
            case "fade": return .opacity
            case "scale": return .scale(scale: 0.78).combined(with: .opacity)
            default:
                let edge: Edge = prefs.quickAccessPosition.isLeftSide ? .leading : .trailing
                return .move(edge: edge).combined(with: .opacity)
            }
        }
    }

    private var quickAccessPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. 实时效果预览窗（与实际浮窗完全同步）
            SnapzyQuickAccessLivePreview(prefs: prefs)

            // 2. 快捷操作按钮配置栏（紧跟预览图下方：开关 + 排序 + 关闭按钮文字）
            SettingsCardSection(title: "快捷操作按钮") {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 128), spacing: 8)],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(Array(prefs.quickAccessActionOrder.enumerated()), id: \.element) { idx, id in
                            if let action = QuickAccessActionKind(rawValue: id) {
                                let isOn = prefs.quickAccessEnabledActions.contains(id)
                                let isFirst = idx == 0
                                let isLast = idx == prefs.quickAccessActionOrder.count - 1

                                HStack(spacing: 4) {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            if isOn {
                                                prefs.quickAccessEnabledActions.remove(id)
                                            } else {
                                                prefs.quickAccessEnabledActions.insert(id)
                                            }
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: action.iconName)
                                                .font(.system(size: 11, weight: .semibold))
                                            Text(action.title)
                                                .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                                                .lineLimit(1)
                                        }
                                        .foregroundStyle(isOn ? Color.white : Color.primary.opacity(0.75))
                                        .padding(.leading, 8)
                                        .padding(.trailing, 4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .frame(height: 28)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    HStack(spacing: 2) {
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.16)) {
                                                prefs.moveQuickAccessAction(id, offset: -1)
                                            }
                                        } label: {
                                            Image(systemName: "chevron.left")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(isOn ? Color.white.opacity(isFirst ? 0.3 : 0.9) : Color.secondary.opacity(isFirst ? 0.25 : 0.8))
                                                .frame(width: 18, height: 24)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isFirst)
                                        .help("前移")

                                        Button {
                                            withAnimation(.easeInOut(duration: 0.16)) {
                                                prefs.moveQuickAccessAction(id, offset: 1)
                                            }
                                        } label: {
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(isOn ? Color.white.opacity(isLast ? 0.3 : 0.9) : Color.secondary.opacity(isLast ? 0.25 : 0.8))
                                                .frame(width: 18, height: 24)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isLast)
                                        .help("后移")
                                    }
                                    .padding(.trailing, 4)
                                }
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isOn ? Color.accentColor : Color.primary.opacity(0.06))
                                )
                            }
                        }
                    }

                    settingsDivider()

                    HStack(spacing: 12) {
                        Toggle(isOn: $prefs.quickAccessHideButtonLabels) {
                            HStack(spacing: 5) {
                                Text("关闭按钮文字")
                                    .font(.system(size: 13.5, weight: .medium))
                                InfoHint(text: "按钮数量 ≤ 4 时默认同时显示图标与文字；开启后始终仅显示图标")
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Spacer()

                        Button("恢复默认") {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                prefs.resetQuickAccessActionDefaults()
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }

            SettingsCardSection(title: "截取后自动执行") {
                afterCaptureMatrix
                settingsDivider()
                ToggleGrid {
                    ToggleCell(
                        title: "截图标注完成后显示浮窗",
                        hint: "点击截图标注的完成按钮后弹出快速预览浮窗",
                        isOn: $prefs.screenshotAnnotateShowQuickAccessOnDone
                    )
                    ToggleCell(
                        title: "截图标注完成按钮同时复制",
                        hint: "点击截图标注的完成按钮时同时复制结果到剪贴板",
                        isOn: $prefs.screenshotAnnotateCopyOnDone
                    )
                }
            }

            SettingsCardSection(title: "快速预览浮窗特性") {
                ToggleGrid {
                    ToggleCell(title: "启用浮窗", isOn: $prefs.quickAccessEnabled)
                    ToggleCell(title: "支持拖拽分享", isOn: $prefs.quickAccessDragDropEnabled)
                    ToggleCell(title: "悬停暂停倒计时", isOn: $prefs.quickAccessPauseOnHover)
                    ToggleCell(title: "另存后在访达定位", isOn: $prefs.quickAccessOpenInFinderAfterSave)
                    ToggleCell(title: "主窗口打开时隐藏", isOn: $prefs.quickAccessHideWhenMainOpen)
                    ToggleCell(title: "双指滑动关闭", isOn: $prefs.quickAccessTwoFingerSwipeDismiss)
                }
                settingsDivider()
                HStack(spacing: 16) {
                    labeledPicker("出现位置") {
                        Picker("", selection: $prefs.quickAccessPosition) {
                            ForEach(QuickAccessPosition.allCases) { Text($0.displayName).tag($0) }
                        }
                        .frame(width: 120)
                        .onChange(of: prefs.quickAccessPosition) { _, _ in
                            QuickAccessManager.shared.refreshPositionAndScaleIfVisible()
                        }
                    }
                    labeledPicker("出现动画") {
                        Picker("", selection: $prefs.quickAccessAnimationStyle) {
                            Text("滑入").tag("slide")
                            Text("淡入").tag("fade")
                            Text("缩放").tag("scale")
                        }
                        .frame(width: 90)
                    }
                    Spacer(minLength: 0)
                }
                settingsDivider()
                SettingsRow(title: "卡片缩放比例") {
                    HStack(spacing: 8) {
                        Slider(value: $prefs.quickAccessOverlayScale, in: 0.75...1.35, step: 0.05)
                            .frame(width: 140)
                            .onChange(of: prefs.quickAccessOverlayScale) { _, _ in
                                QuickAccessManager.shared.refreshPositionAndScaleIfVisible()
                            }
                        Text("\(Int((prefs.quickAccessOverlayScale * 100).rounded()))%")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                    }
                }
                settingsDivider()
                SettingsRow(title: "自动关闭倒计时") {
                    HStack(spacing: 8) {
                        Toggle("", isOn: $prefs.quickAccessAutoDismissEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        Slider(value: $prefs.quickAccessAutoDismissDelay, in: 3...30, step: 1)
                            .frame(width: 140)
                            .disabled(!prefs.quickAccessAutoDismissEnabled)
                            .opacity(prefs.quickAccessAutoDismissEnabled ? 1.0 : 0.42)
                        Text("\(Int(prefs.quickAccessAutoDismissDelay)) 秒")
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .opacity(prefs.quickAccessAutoDismissEnabled ? 1.0 : 0.42)
                            .frame(width: 42, alignment: .trailing)
                    }
                }
            }
        }
    }

    // MARK: 钉图（独立分页 + 与真实钉图浮窗 100% 同步的实时界面预览）

    private struct PinnedWindowLivePreview: View {
        @ObservedObject var prefs: CapturePreferences
        @State private var demoZoom: CGFloat = 1.0
        @State private var demoHalfOpacity: Bool = false
        @State private var demoToast: String? = nil

        var body: some View {
            let isFixedViewport = prefs.quickAccessPinZoomMode == .fixedViewport
            let baseW: CGFloat = 292
            let baseH: CGFloat = 166
            let cardW: CGFloat = isFixedViewport ? baseW : min(360, max(190, (baseW * demoZoom).rounded()))
            let cardH: CGFloat = isFixedViewport ? baseH : min(204, max(112, (baseH * demoZoom).rounded()))
            let innerScale: CGFloat = isFixedViewport ? demoZoom : 1.0
            let actions = prefs.orderedEnabledPinnedWindowActions

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("桌面钉图实时效果预览")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)

                    Spacer()

                    Button("重置预览") {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            demoZoom = 1.0
                            demoHalfOpacity = false
                            demoToast = nil
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }

                ZStack(alignment: .center) {
                    LinearGradient(
                        colors: [Color.teal.opacity(0.20), Color.blue.opacity(0.18), Color.indigo.opacity(0.26)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    // 模拟桌面底层窗口轮廓，用于演示半透明对比效果
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.10))
                        .overlay(
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 5) {
                                    Circle().fill(Color.red.opacity(0.5)).frame(width: 7, height: 7)
                                    Circle().fill(Color.yellow.opacity(0.5)).frame(width: 7, height: 7)
                                    Circle().fill(Color.green.opacity(0.5)).frame(width: 7, height: 7)
                                    Spacer()
                                }
                                RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.16)).frame(width: 140, height: 8)
                                RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.12)).frame(width: 210, height: 8)
                                RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.10)).frame(width: 175, height: 8)
                                Spacer()
                            }
                            .padding(12)
                        )
                        .frame(width: 310, height: 150)
                        .offset(x: -44, y: 12)
                        .allowsHitTesting(false)

                    // 真实钉图浮窗预览卡片（直接复用 PinnedWindowActionBarView）
                    ZStack(alignment: .topTrailing) {
                        if isFixedViewport {
                            Color.black.opacity(0.86)
                        }

                        ZStack {
                            LinearGradient(
                                colors: [
                                    Color(red: 0.16, green: 0.48, blue: 0.92),
                                    Color(red: 0.42, green: 0.28, blue: 0.82),
                                    Color(red: 0.84, green: 0.36, blue: 0.54)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )

                            VStack(spacing: 4) {
                                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("任意位置按住拖动 · 四周缩放")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .foregroundStyle(.white.opacity(0.68))
                        }
                        .scaleEffect(innerScale)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()

                        if !actions.isEmpty {
                            PinnedWindowActionBarView(
                                actions: actions,
                                zoomPercent: Int((demoZoom * 100).rounded()),
                                isHalfOpacity: demoHalfOpacity,
                                showZoomBadge: true
                            ) { action in
                                triggerDemoAction(action)
                            }
                            .padding(.top, 10)
                            .padding(.trailing, 10)
                        }

                        if let toast = demoToast {
                            VStack {
                                Spacer()
                                Text(toast)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(Color.black.opacity(0.74)))
                                    .padding(.bottom, 10)
                            }
                            .frame(maxWidth: .infinity)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                        }
                    }
                    .frame(width: cardW, height: cardH)
                    .opacity(demoHalfOpacity ? 0.55 : 1.0)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.42), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
                    .animation(.spring(response: 0.26, dampingFraction: 0.82), value: cardW)
                    .animation(.spring(response: 0.26, dampingFraction: 0.82), value: innerScale)
                    .animation(.easeInOut(duration: 0.16), value: demoHalfOpacity)

                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text("\(prefs.quickAccessPinZoomMode.displayName) · \(Int((demoZoom * 100).rounded()))%")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.78))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        }
                    }
                }
                .frame(height: 230)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
        }

        private func triggerDemoAction(_ action: PinnedWindowActionKind) {
            switch action {
            case .zoomOut:
                demoZoom = max(0.7, demoZoom - 0.15)
                showToast("缩放：\(Int((demoZoom * 100).rounded()))%")
            case .zoomIn:
                demoZoom = min(1.3, demoZoom + 0.15)
                showToast("缩放：\(Int((demoZoom * 100).rounded()))%")
            case .opacity:
                demoHalfOpacity.toggle()
                showToast(demoHalfOpacity ? "已切换 55% 半透明对比" : "已恢复 100% 不透明")
            case .copy:
                showToast("已复制钉图到剪贴板")
            case .save:
                showToast("弹出「另存为…」保存面板")
            case .open:
                showToast("在 Plane 主窗口打开此图")
            case .delete:
                showToast("删除原图并关闭钉图")
            case .close:
                showToast("关闭钉图浮窗 (ESC)")
            }
        }

        private func showToast(_ msg: String) {
            withAnimation(.easeInOut(duration: 0.15)) {
                demoToast = msg
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                if demoToast == msg {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        demoToast = nil
                    }
                }
            }
        }
    }

    private var pinPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. 真实可交互钉图预览窗
            PinnedWindowLivePreview(prefs: prefs)

            // 2. 钉图右上角按钮配置（缩小 / 放大 / 半透明 / 复制 / 另存 / 打开 / 删除 / 关闭）
            SettingsCardSection(title: "钉图右上角按钮") {
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 128), spacing: 8)],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(Array(prefs.pinnedWindowActionOrder.enumerated()), id: \.element) { idx, id in
                            if let action = PinnedWindowActionKind(rawValue: id) {
                                let isOn = prefs.pinnedWindowEnabledActions.contains(id)
                                let isFirst = idx == 0
                                let isLast = idx == prefs.pinnedWindowActionOrder.count - 1

                                HStack(spacing: 4) {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            if isOn {
                                                prefs.pinnedWindowEnabledActions.remove(id)
                                            } else {
                                                prefs.pinnedWindowEnabledActions.insert(id)
                                            }
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: action.iconName)
                                                .font(.system(size: 11, weight: .semibold))
                                            Text(action.title)
                                                .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                                                .lineLimit(1)
                                        }
                                        .foregroundStyle(isOn ? Color.white : Color.primary.opacity(0.75))
                                        .padding(.leading, 8)
                                        .padding(.trailing, 4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .frame(height: 28)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    HStack(spacing: 2) {
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.16)) {
                                                prefs.movePinnedWindowAction(id, offset: -1)
                                            }
                                        } label: {
                                            Image(systemName: "chevron.left")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(isOn ? Color.white.opacity(isFirst ? 0.3 : 0.9) : Color.secondary.opacity(isFirst ? 0.25 : 0.8))
                                                .frame(width: 18, height: 24)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isFirst)
                                        .help("前移")

                                        Button {
                                            withAnimation(.easeInOut(duration: 0.16)) {
                                                prefs.movePinnedWindowAction(id, offset: 1)
                                            }
                                        } label: {
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(isOn ? Color.white.opacity(isLast ? 0.3 : 0.9) : Color.secondary.opacity(isLast ? 0.25 : 0.8))
                                                .frame(width: 18, height: 24)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isLast)
                                        .help("后移")
                                    }
                                    .padding(.trailing, 4)
                                }
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isOn ? Color.accentColor : Color.primary.opacity(0.06))
                                )
                            }
                        }
                    }

                    settingsDivider()

                    HStack {
                        Text("点击启用或隐藏对应按钮，使用左右箭头调整右上角按钮排列顺序")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("恢复默认") {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                prefs.resetPinnedWindowActionDefaults()
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }

            // 3. 钉图窗口缩放与交互行为
            SettingsCardSection(title: "钉图窗口行为") {
                SettingsRow(title: "钉图缩放方式", description: "滚轮或点击放大/缩小按钮时，窗口与内容的联动模式") {
                    Picker("", selection: $prefs.quickAccessPinZoomMode) {
                        ForEach(QuickAccessPinZoomMode.allCases) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 210)
                }
                settingsDivider()
                HStack(spacing: 8) {
                    Image(systemName: "hand.point.up.left")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text("交互提示：可在钉图任意位置按住鼠标拖动；拖拽四边或四角自由缩放（按住 ⌥ 可解除等比锁定）；双击恢复 100%；按 ESC 关闭。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var afterCaptureMatrix: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                Spacer()
                Text("截图").frame(width: 68)
                Text("录屏").frame(width: 68)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)

            ForEach(Array(AfterCaptureAction.allCases.enumerated()), id: \.element.id) { idx, action in
                if idx > 0 { settingsDivider() }
                HStack(spacing: 10) {
                    Image(systemName: Self.afterCaptureIcon(action))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22)
                    Text(action.displayName)
                        .font(.system(size: 13.5, weight: .medium))
                    InfoHint(text: action.description)
                    Spacer()
                    Toggle("", isOn: afterBinding(action, .screenshot))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .frame(width: 68)
                    Toggle("", isOn: afterBinding(action, .recording))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .frame(width: 68)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private static func afterCaptureIcon(_ action: AfterCaptureAction) -> String {
        switch action {
        case .showQuickAccess: return "rectangle.on.rectangle.angled"
        case .copyFile: return "doc.on.clipboard"
        case .save: return "square.and.arrow.down"
        case .openAnnotate: return "pencil.and.outline"
        }
    }

    private func afterBinding(_ action: AfterCaptureAction, _ type: CaptureType) -> Binding<Bool> {
        Binding(
            get: { prefs.isAfterCaptureEnabled(action, for: type) },
            set: { prefs.setAfterCapture(action, for: type, enabled: $0) }
        )
    }

    // MARK: 录屏

    private var recordingPane: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardSection(title: "编码与画质") {
                HStack(spacing: 14) {
                    labeledPicker("输出类型") {
                        Picker("", selection: $prefs.recordingOutputMode) {
                            ForEach(RecordingOutputMode.allCases) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 136)
                    }
                    labeledPicker("容器格式") {
                        Picker("", selection: $prefs.recordingFormat) {
                            ForEach(RecordingContainerFormat.allCases) { Text($0.displayName).tag($0) }
                        }
                        .frame(width: 136)
                    }
                    labeledPicker("帧率") {
                        Picker("", selection: $prefs.recordingFPS) {
                            Text("30").tag(30)
                            Text("60").tag(60)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 86)
                    }
                    Spacer(minLength: 0)
                }
                settingsDivider()
                HStack(spacing: 14) {
                    labeledPicker("画质") {
                        Picker("", selection: $prefs.recordingQuality) {
                            ForEach(RecordingQualityPreset.allCases) { Text($0.displayName).tag($0) }
                        }
                        .frame(width: 90)
                    }
                    labeledPicker("最高分辨率") {
                        Picker("", selection: $prefs.recordingMaxResolution) {
                            ForEach(RecordingMaxResolution.allCases) { Text($0.displayName).tag($0) }
                        }
                        .frame(width: 150)
                    }
                    labeledPicker("开录倒计时") {
                        Picker("", selection: $prefs.recordingCountdownSeconds) {
                            Text("无").tag(0)
                            Text("3 秒").tag(3)
                            Text("5 秒").tag(5)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 136)
                    }
                    Spacer(minLength: 0)
                }
                settingsDivider()
                ToggleGrid {
                    ToggleCell(title: "智能运镜鼠标轨迹", info: "同步记录鼠标轨迹 sidecar，视频编辑器自动开启跟随缩放", isOn: $prefs.recordingStudioMode)
                    ToggleCell(title: "显示鼠标光标", isOn: $prefs.recordingShowCursor)
                    ToggleCell(title: "压暗非录制区域", isOn: $prefs.recordingDimNonSelectedArea)
                    ToggleCell(title: "显示悬浮控制条", isOn: $prefs.recordingHoverBarVisible)
                    ToggleCell(title: "记忆上次录屏区域", isOn: $prefs.recordingRememberLastArea)
                    ToggleCell(title: "菜单栏显示计时", isOn: $prefs.recordingShowTimeOnMenuBar)
                }
            }

            SettingsCardSection(title: "音频与摄像头") {
                ToggleGrid {
                    ToggleCell(title: "系统声音", isOn: $prefs.recordingSystemAudio)
                    ToggleCell(title: "麦克风", isOn: $prefs.recordingMicrophone)
                    ToggleCell(title: "摄像头画中画", isOn: $prefs.recordingCameraOverlay)
                }
                settingsDivider()
                HStack(spacing: 14) {
                    labeledPicker("麦克风设备") {
                        Picker("", selection: Binding(
                            get: {
                                microphoneDevices.contains(where: { $0.id == prefs.recordingMicrophoneDeviceID })
                                    ? prefs.recordingMicrophoneDeviceID
                                    : (microphoneDevices.first?.id ?? RecordingMicrophoneDevice.systemDefaultID)
                            },
                            set: { prefs.recordingMicrophoneDeviceID = $0 }
                        )) {
                            ForEach(microphoneDevices) { Text($0.displayName).tag($0.id) }
                        }
                        .frame(width: 195)
                    }
                    labeledPicker("摄像头设备") {
                        Picker("", selection: Binding(
                            get: {
                                let target = prefs.recordingCameraDeviceID.isEmpty ? RecordingCameraDevice.systemDefaultID : prefs.recordingCameraDeviceID
                                return cameraDevices.contains(where: { $0.id == target })
                                    ? target
                                    : (cameraDevices.first?.id ?? RecordingCameraDevice.systemDefaultID)
                            },
                            set: { prefs.recordingCameraDeviceID = $0 }
                        )) {
                            ForEach(cameraDevices) { Text($0.displayName).tag($0.id) }
                        }
                        .frame(width: 195)
                    }
                    Spacer(minLength: 0)
                }
                if prefs.recordingCameraOverlay {
                    settingsDivider()
                    HStack(spacing: 14) {
                        labeledPicker("画中画外观") {
                            HStack(spacing: 8) {
                                Picker("", selection: $prefs.recordingCameraShape) {
                                    ForEach(RecordingCameraShape.allCases) { Text($0.displayName).tag($0) }
                                }
                                .frame(width: 112)
                                Picker("", selection: $prefs.recordingCameraSize) {
                                    ForEach(RecordingCameraSize.allCases) { Text($0.displayName).tag($0) }
                                }
                                .frame(width: 68)
                                Toggle("水平镜像", isOn: $prefs.recordingCameraMirrored)
                                    .toggleStyle(.checkbox)
                                    .controlSize(.small)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
            }

            SettingsCardSection(title: "点击波纹与按键提示") {
                ToggleGrid {
                    ToggleCell(title: "显示点击波纹", isOn: $prefs.recordingHighlightClicks)
                    ToggleCell(title: "显示按键 HUD", info: "录制演示时显示组合键浮层（捕获外部应用需辅助功能权限）", isOn: $prefs.recordingShowKeystrokes)
                }
                if prefs.recordingHighlightClicks {
                    settingsDivider()
                    HStack(spacing: 12) {
                        compactSlider("直径", value: $prefs.mouseHighlight.size, range: 30...100, step: 2, suffix: "px", format: "%.0f")
                        compactSlider("时长", value: $prefs.mouseHighlight.animationDuration, range: 0.25...1.5, step: 0.05, suffix: "s", format: "%.2f")
                        compactSlider("不透明", value: $prefs.mouseHighlight.opacity, range: 0.2...1.0, step: 0.05, suffix: "", format: "%.2f")
                    }
                    HStack(spacing: 12) {
                        labeledPicker("圈数") {
                            Picker("", selection: $prefs.mouseHighlight.rippleCount) {
                                ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
                            }
                            .frame(width: 60)
                        }
                        labeledPicker("颜色") {
                            ColorPicker(
                                "",
                                selection: Binding(
                                    get: { prefs.mouseHighlight.swiftUIColor },
                                    set: { newColor in
                                        let ns = NSColor(newColor).usingColorSpace(.displayP3) ?? NSColor(newColor)
                                        prefs.mouseHighlight.red = ns.redComponent
                                        prefs.mouseHighlight.green = ns.greenComponent
                                        prefs.mouseHighlight.blue = ns.blueComponent
                                    }
                                ),
                                supportsOpacity: false
                            )
                            .labelsHidden()
                        }
                        Spacer()
                        Button("重置") { prefs.resetMouseHighlightDefaults() }.controlSize(.small)
                    }
                }
                if prefs.recordingShowKeystrokes {
                    settingsDivider()
                    HStack(spacing: 12) {
                        labeledPicker("位置") {
                            Picker("", selection: $prefs.keystrokePosition) {
                                ForEach(KeystrokeOverlayPosition.allCases) { Text($0.displayName).tag($0) }
                            }
                            .frame(width: 110)
                        }
                        compactSlider("字号", value: $prefs.keystrokeFontSize, range: 12...32, step: 1, suffix: "pt", format: "%.0f")
                        compactSlider("停留", value: $prefs.keystrokeDisplayDuration, range: 0.5...5.0, step: 0.5, suffix: "s", format: "%.1f")
                        Button("重置") { prefs.resetKeystrokeDefaults() }.controlSize(.small)
                    }
                    HStack(spacing: 8) {
                        let granted = CapturePermissionHelper.hasGlobalKeystrokeAccess
                        Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(granted ? Color.green : Color.orange)
                        Text(granted ? "已授予全局键盘监听权限，可在任意应用中显示按键 HUD" : "未授予「输入监控 / 辅助功能」权限，目前仅在本应用内显示")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !granted {
                            Button("立即授权") {
                                _ = CapturePermissionHelper.requestKeystrokeAccessIfNeeded(showGuideAlert: true, forceAlert: true)
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .onAppear {
            microphoneDevices = RecordingMicrophoneDeviceProvider.availableDevices(selectedDeviceID: prefs.recordingMicrophoneDeviceID)
            cameraDevices = RecordingCameraDeviceProvider.availableDevices(selectedDeviceID: prefs.recordingCameraDeviceID)
        }
    }

    // MARK: Helpers

    private func labeledPicker<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            content().labelsHidden()
        }
    }

    private func compactSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        suffix: String,
        format: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Slider(value: value, in: range, step: step)
                .frame(width: 92)
            Text(String(format: format, value.wrappedValue) + suffix)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .leading)
        }
    }
}



// MARK: - Page: Shortcuts

private struct ShortcutsSettingsPage: View {
    @ObservedObject var prefs: CapturePreferences

    private let groups: [(String, [GlobalCaptureHotkeyAction])] = [
        ("截图", [.areaScreenshot, .annotatedScreenshot, .activeWindowScreenshot, .windowScreenshot, .fullscreenScreenshot, .scrollingCapture, .repeatLastArea]),
        ("录屏", [.areaRecording, .fullscreenRecording]),
        ("屏幕工具", [.ocrCapture, .colorPicker, .screenRuler])
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardSection(title: "全局快捷键") {
                SettingsRow(title: "启用全局快捷键", description: "在任意软件中随时一键触发截图、录屏与屏幕工具；如与系统截图键位冲突，请在系统键盘设置中关闭系统项") {
                    HStack(spacing: 12) {
                        Button("全部恢复默认") { prefs.resetAllHotkeysToDefault() }
                            .controlSize(.small)
                        Toggle("", isOn: $prefs.globalHotkeysEnabled)
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
            }

            ForEach(groups, id: \.0) { title, actions in
                SettingsCardSection(title: title) {
                    ForEach(Array(actions.enumerated()), id: \.element.id) { idx, action in
                        if idx > 0 { settingsDivider() }
                        HotkeyRecorderRow(
                            action: action,
                            shortcut: prefs.effectiveShortcut(for: action),
                            isEnabled: Binding(
                                get: { prefs.isHotkeyEnabled(action) },
                                set: { prefs.setHotkeyEnabled($0, for: action) }
                            ),
                            onChange: { prefs.setCustomShortcut($0, for: action) },
                            onReset: {
                                prefs.setHotkeyEnabled(true, for: action)
                                prefs.setCustomShortcut(action.defaultShortcut, for: action)
                            }
                        )
                    }
                }
                .disabled(!prefs.globalHotkeysEnabled)
                .opacity(prefs.globalHotkeysEnabled ? 1 : 0.55)
            }
        }
    }
}

// MARK: - Page: Menu Bar (with Snapzy Live Popover Preview Mockup)

private struct SnapzyMenuBarLivePreview: View {
    @ObservedObject var prefs: CapturePreferences

    private var hasAnyScreenshotTool: Bool {
        prefs.menuBarShowScreenshotGroup && (
            prefs.menuBarToolAreaScreenshot ||
            prefs.menuBarToolAnnotatedScreenshot ||
            prefs.menuBarToolActiveWindowScreenshot ||
            prefs.menuBarToolWindowScreenshot ||
            prefs.menuBarToolFullscreenScreenshot ||
            prefs.menuBarToolTimedScreenshot ||
            prefs.menuBarToolScrollingCapture ||
            prefs.menuBarToolRepeatAreaScreenshot
        )
    }

    private var hasAnyScreenTool: Bool {
        prefs.menuBarShowToolsRow && (
            prefs.menuBarToolOCR ||
            prefs.menuBarToolColorPicker ||
            prefs.menuBarToolScreenRuler
        )
    }

    private var hasAnyRecordingTool: Bool {
        prefs.menuBarShowRecordingGroup && (
            prefs.menuBarToolAreaRecording ||
            prefs.menuBarToolWindowRecording ||
            prefs.menuBarToolFullscreenRecording
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // 模拟 macOS 顶部状态栏
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "apple.logo")
                        .font(.system(size: 11))
                    Text("访达")
                        .font(.system(size: 11, weight: .semibold))
                    Text("文件")
                        .font(.system(size: 11))
                }
                .foregroundStyle(.secondary)

                Spacer()

                HStack(spacing: 3) {
                    if prefs.recordingShowTimeOnMenuBar {
                        Text("00:12")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.red)
                    }
                    if prefs.menuBarIconSymbol == LiteViewBrandIcon.customMenuBarIconID,
                       let brandIcon = LiteViewBrandIcon.menuBarTemplateImage(pointSize: 13) {
                        Image(nsImage: brandIcon)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 13, height: 13)
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Image(systemName: prefs.menuBarIconSymbol)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(Color.accentColor.opacity(0.18)))

                HStack(spacing: 5) {
                    Image(systemName: "wifi").font(.system(size: 9.5))
                    Image(systemName: "battery.100").font(.system(size: 10))
                    Text("19:30").font(.system(size: 10.5))
                }
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Color.primary.opacity(0.06))

            // 与实际 MenuBarControlPopoverView 1:1 同步的弹窗预览（无顶栏、直接从截屏按钮起排、底部纯图标栏）
            VStack(alignment: .leading, spacing: 7) {
                // 1. 截屏按钮区（名称与快捷键同行）
                if hasAnyScreenshotTool {
                    let delayLabel = prefs.delaySeconds > 0 ? "延时 \(prefs.delaySeconds)s" : "延时 3s"
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                        if prefs.menuBarToolAreaScreenshot { miniActionTile("区域截图", GlobalCaptureHotkeyAction.areaScreenshot.shortcutLabel, "viewfinder") }
                        if prefs.menuBarToolAnnotatedScreenshot { miniActionTile("截图标注", GlobalCaptureHotkeyAction.annotatedScreenshot.shortcutLabel, "pencil.and.outline") }
                        if prefs.menuBarToolActiveWindowScreenshot { miniActionTile("当前窗口", GlobalCaptureHotkeyAction.activeWindowScreenshot.shortcutLabel, "macwindow.on.rectangle") }
                        if prefs.menuBarToolWindowScreenshot { miniActionTile("窗口截图", GlobalCaptureHotkeyAction.windowScreenshot.shortcutLabel, "macwindow") }
                        if prefs.menuBarToolFullscreenScreenshot { miniActionTile("全屏截图", GlobalCaptureHotkeyAction.fullscreenScreenshot.shortcutLabel, "display") }
                        if prefs.menuBarToolTimedScreenshot { miniActionTile(delayLabel, "▾", "timer") }
                        if prefs.menuBarToolScrollingCapture { miniActionTile("长截图", GlobalCaptureHotkeyAction.scrollingCapture.shortcutLabel, "arrow.down.doc") }
                        if prefs.menuBarToolRepeatAreaScreenshot { miniActionTile("重复区域", GlobalCaptureHotkeyAction.repeatLastArea.shortcutLabel, "arrow.uturn.backward.square") }
                    }
                }

                // 2. 屏幕辅助工具（图标与文字同行）
                if hasAnyScreenTool {
                    HStack(spacing: 5) {
                        if prefs.menuBarToolOCR { miniHorizontalToolTile("OCR", "text.viewfinder") }
                        if prefs.menuBarToolColorPicker { miniHorizontalToolTile("取色", "eyedropper") }
                        if prefs.menuBarToolScreenRuler { miniHorizontalToolTile("标尺", "ruler") }
                    }
                }

                // 3. 屏幕录制区 + 居中放大的录屏快捷开关行
                if prefs.menuBarShowRecordingGroup {
                    if hasAnyScreenshotTool || hasAnyScreenTool {
                        Divider().opacity(0.32)
                    }
                    VStack(spacing: 6) {
                        if hasAnyRecordingTool {
                            HStack(spacing: 5) {
                                if prefs.menuBarToolAreaRecording { miniCompactTile("选区录屏", "record.circle") }
                                if prefs.menuBarToolWindowRecording { miniCompactTile("窗口录屏", "macwindow.badge.plus") }
                                if prefs.menuBarToolFullscreenRecording { miniCompactTile("全屏录屏", "display.and.arrow.down") }
                            }
                        }
                        HStack(spacing: 5) {
                            miniRecToggle("系统声", "speaker.wave.2.fill", active: prefs.recordingSystemAudio)
                            miniRecToggle("波纹", "cursorarrow.click.2", active: prefs.recordingHighlightClicks)
                            miniRecToggle("摄像头", "video.fill", active: prefs.recordingCameraOverlay)
                            miniRecToggle("麦克风", "mic.fill", active: prefs.recordingMicrophone)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }

                // 4. 捕获历史记录（展开态显示左侧固定历史按钮 + 横向缩略图流；收起态则隐藏此区并将历史图标移至下方按钮栏）
                if prefs.menuBarShowRecentHistory && !prefs.menuBarCompactHistoryInBottomBar {
                    Divider().opacity(0.32)
                    HStack(spacing: 5) {
                        if prefs.menuBarShowHistoryEntryButton {
                            VStack(spacing: 2) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                Text("历史")
                                    .font(.system(size: 7.5, weight: .medium))
                            }
                            .frame(width: 30, height: 34)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
                        }

                        ForEach(0..<3, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                                .frame(height: 34)
                                .overlay(
                                    Image(systemName: "photo")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                )
                        }
                    }
                }

                // 5. 底部独立功能图标栏（按用户启用与排序顺序渲染）
                let enabledBottomActions = prefs.orderedEnabledMenuBarIndependentActions
                if !enabledBottomActions.isEmpty {
                    Divider().opacity(0.32)
                    HStack(spacing: 6) {
                        ForEach(Array(enabledBottomActions.enumerated()), id: \.element.id) { idx, action in
                            miniBottomIcon(action.iconName, isDestructive: action.isDestructive)
                            if idx < enabledBottomActions.count - 1 {
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 12)
        }
        .frame(width: 276)
        .background(Color.primary.opacity(0.025))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func miniActionTile(_ title: String, _ shortcut: String, _ icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 13)
            Text(title)
                .font(.system(size: 9.5, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 2)
            if !shortcut.isEmpty {
                Text(shortcut)
                    .font(.system(size: 8, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.055)))
    }

    private func miniHorizontalToolTile(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 3.5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.055)))
    }

    private func miniCompactTile(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(.system(size: 8.5, weight: .medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.055)))
    }

    private func miniRecToggle(_ title: String, _ icon: String, active: Bool) -> some View {
        HStack(spacing: 2) {
            Image(systemName: icon)
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
            Text(title)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity)
        .frame(height: 20)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(active ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
        )
    }

    private func miniBottomIcon(_ icon: String, isDestructive: Bool = false) -> some View {
        Image(systemName: icon)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(isDestructive ? Color.red.opacity(0.85) : Color.primary.opacity(0.82))
            .frame(width: 24, height: 21)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}

private struct MenuBarSettingsPage: View {
    @ObservedObject var prefs: CapturePreferences

    private let symbols = [
        LiteViewBrandIcon.customMenuBarIconID,
        "camera.viewfinder", "viewfinder", "camera.fill", "photo.on.rectangle.angled",
        "rectangle.dashed", "scope", "record.circle", "sparkles.rectangle.stack"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // 1. 菜单栏弹出页实时预览 (与浮窗预览使用完全一样的卡片风格，居中展示在正中间)
            SettingsCardSection(title: "菜单栏弹出页实时效果预览") {
                ZStack(alignment: .center) {
                    LinearGradient(
                        colors: [Color.blue.opacity(0.20), Color.purple.opacity(0.15), Color.indigo.opacity(0.22)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    SnapzyMenuBarLivePreview(prefs: prefs)
                        .padding(.vertical, 16)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }

            // 2. 独立功能按钮（与快速预览浮窗「快捷操作按钮」完全一致的紧凑胶囊网格风格，紧跟预览图顶部展示）
            SettingsCardSection(title: "独立功能按钮") {
                VStack(alignment: .leading, spacing: 12) {
                    let bottomOrder = prefs.activeMenuBarBottomActionOrder
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 158), spacing: 8)],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(Array(bottomOrder.enumerated()), id: \.element) { idx, id in
                            if let action = MenuBarIndependentActionKind(rawValue: id) {
                                let isOn = prefs.menuBarIndependentEnabledActions.contains(id)
                                let isFirst = idx == 0
                                let isLast = idx == bottomOrder.count - 1

                                HStack(spacing: 4) {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.16)) {
                                            if isOn {
                                                prefs.menuBarIndependentEnabledActions.remove(id)
                                            } else {
                                                prefs.menuBarIndependentEnabledActions.insert(id)
                                            }
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: action.iconName)
                                                .font(.system(size: 11, weight: .semibold))
                                            Text(action.title)
                                                .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                                                .lineLimit(1)
                                        }
                                        .foregroundStyle(isOn ? Color.white : Color.primary.opacity(0.75))
                                        .padding(.leading, 8)
                                        .padding(.trailing, 4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .frame(height: 28)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    HStack(spacing: 2) {
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.16)) {
                                                prefs.moveMenuBarIndependentAction(id, offset: -1)
                                            }
                                        } label: {
                                            Image(systemName: "chevron.left")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(isOn ? Color.white.opacity(isFirst ? 0.3 : 0.9) : Color.secondary.opacity(isFirst ? 0.25 : 0.8))
                                                .frame(width: 18, height: 24)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isFirst)
                                        .help("前移")

                                        Button {
                                            withAnimation(.easeInOut(duration: 0.16)) {
                                                prefs.moveMenuBarIndependentAction(id, offset: 1)
                                            }
                                        } label: {
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundStyle(isOn ? Color.white.opacity(isLast ? 0.3 : 0.9) : Color.secondary.opacity(isLast ? 0.25 : 0.8))
                                                .frame(width: 18, height: 24)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isLast)
                                        .help("后移")
                                    }
                                    .padding(.trailing, 4)
                                }
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isOn ? Color.accentColor : Color.primary.opacity(0.06))
                                )
                            }
                        }
                    }

                    settingsDivider()

                    HStack(spacing: 12) {
                        if prefs.menuBarShowRecentHistory && !prefs.menuBarCompactHistoryInBottomBar {
                            Toggle(isOn: $prefs.menuBarShowHistoryEntryButton) {
                                HStack(spacing: 5) {
                                    Text("显示历史按钮")
                                        .font(.system(size: 13.5, weight: .medium))
                                    InfoHint(text: "展开横向缩略图时固定位于最近捕获历史区域最左侧（不可排序），点击打开捕获历史记录全部预览")
                                }
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }

                        Spacer()

                        Button("恢复菜单栏默认") {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                prefs.resetMenuBarDefaults()
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }

            // 3. 状态栏图标与设置
            SettingsCardSection(title: "状态栏图标") {
                ToggleCell(title: "显示菜单栏图标", hint: "在 macOS 顶部菜单栏显示 Plane 快捷图标", isOn: $prefs.showMenuBarIcon)
                ToggleCell(title: "录制时显示计时", hint: "录制期间在图标旁显示 00:00 录屏时长", isOn: $prefs.recordingShowTimeOnMenuBar)
                settingsDivider()
                HStack(spacing: 8) {
                    Text("图标样式")
                        .font(.system(size: 14, weight: .medium))
                    Spacer()
                    ForEach(symbols, id: \.self) { sym in
                        let selected = prefs.menuBarIconSymbol == sym
                        Button {
                            prefs.menuBarIconSymbol = sym
                        } label: {
                            Group {
                                if sym == LiteViewBrandIcon.customMenuBarIconID,
                                   let brandIcon = LiteViewBrandIcon.menuBarTemplateImage(pointSize: 17) {
                                    Image(nsImage: brandIcon)
                                        .renderingMode(.template)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 17, height: 17)
                                } else {
                                    Image(systemName: sym)
                                        .font(.system(size: 15))
                                }
                            }
                            .foregroundStyle(selected ? Color.accentColor : Color.primary)
                            .frame(width: 34, height: 34)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }

            // 3. 屏幕截图分组（标题右侧带分组总开关，开启后下方展开全部独立开关）
            SettingsGroupToggleCardSection(title: "屏幕截图分组", isOn: $prefs.menuBarShowScreenshotGroup) {
                ToggleGrid {
                    ToggleCell(title: "区域截图", isOn: $prefs.menuBarToolAreaScreenshot)
                    ToggleCell(title: "截图标注", isOn: $prefs.menuBarToolAnnotatedScreenshot)
                    ToggleCell(title: "当前窗口", isOn: $prefs.menuBarToolActiveWindowScreenshot)
                    ToggleCell(title: "窗口截图", isOn: $prefs.menuBarToolWindowScreenshot)
                    ToggleCell(title: "全屏截图", isOn: $prefs.menuBarToolFullscreenScreenshot)
                    ToggleCell(title: "延时截图", isOn: $prefs.menuBarToolTimedScreenshot)
                    ToggleCell(title: "滚动长截图", isOn: $prefs.menuBarToolScrollingCapture)
                    ToggleCell(title: "重复上次区域", isOn: $prefs.menuBarToolRepeatAreaScreenshot)
                }
            }

            // 4. 屏幕辅助工具分组（标题右侧带分组总开关，开启后下方展开独立开关）
            SettingsGroupToggleCardSection(title: "屏幕辅助工具", isOn: $prefs.menuBarShowToolsRow) {
                ToggleGrid {
                    ToggleCell(title: "OCR 屏幕识字", isOn: $prefs.menuBarToolOCR)
                    ToggleCell(title: "屏幕取色", isOn: $prefs.menuBarToolColorPicker)
                    ToggleCell(title: "屏幕标尺", isOn: $prefs.menuBarToolScreenRuler)
                }
            }

            // 5. 屏幕录制分组（标题右侧带分组总开关，开启后下方展开独立开关）
            SettingsGroupToggleCardSection(title: "屏幕录制分组", isOn: $prefs.menuBarShowRecordingGroup) {
                ToggleGrid {
                    ToggleCell(title: "区域录屏", isOn: $prefs.menuBarToolAreaRecording)
                    ToggleCell(title: "窗口录屏", isOn: $prefs.menuBarToolWindowRecording)
                    ToggleCell(title: "全屏录屏", isOn: $prefs.menuBarToolFullscreenRecording)
                }
            }

            // 6. 最近捕获历史分组（标题右侧带分组总开关）
            SettingsGroupToggleCardSection(title: "最近捕获历史", isOn: $prefs.menuBarShowRecentHistory) {
                VStack(alignment: .leading, spacing: 10) {
                    ToggleCell(
                        title: "收起横向缩略图，将历史按钮放入下方按钮栏",
                        info: "开启后隐藏横向缩略图流，将「历史记录」图标移至底部独立按钮栏并支持排序",
                        isOn: $prefs.menuBarCompactHistoryInBottomBar
                    )
                }
            }
        }
    }
}

/// 标题文字右侧紧贴总开关的分组卡片：开启时在卡片内展开全部子开关，关闭时收起内容仅保留标题与紧邻的总开关
private struct SettingsGroupToggleCardSection<Content: View>: View {
    let title: String
    @Binding var isOn: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.72))
                Toggle("", isOn: $isOn.animation(.easeInOut(duration: 0.18)))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                Spacer()
            }
            .padding(.horizontal, 6)

            if isOn {
                VStack(alignment: .leading, spacing: 14) {
                    content()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.92))
                        .shadow(color: Color.black.opacity(0.04), radius: 4, y: 1)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

// MARK: - Page: Permissions

private struct PermissionsSettingsPage: View {
    @State private var screenGranted = CGPreflightScreenCaptureAccess()
    @State private var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var camStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var accessibilityGranted = AXIsProcessTrusted()
    @State private var inputMonitoringGranted = CGPreflightListenEventAccess()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsCardSection(title: "系统权限") {
                permissionRow(
                    icon: "rectangle.inset.filled.and.person.filled",
                    name: "屏幕录制",
                    hint: "用于截图、滚动长截图与系统音频录制；升级重签后若仍被拒绝，请在系统设置中「-」移除再「+」重新添加 Plane",
                    required: true,
                    granted: screenGranted,
                    label: screenGranted ? "已授权" : "未授权",
                    actionTitle: "打开设置",
                    action: {
                        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
                        openPane("Privacy_ScreenCapture")
                    }
                )
                settingsDivider()
                permissionRow(
                    icon: "mic.fill",
                    name: "麦克风",
                    hint: "录屏同时录制语音旁白时需要",
                    required: false,
                    granted: micStatus == .authorized,
                    label: statusLabel(micStatus),
                    actionTitle: micStatus == .notDetermined ? "请求授权" : "打开设置",
                    action: {
                        if micStatus == .notDetermined {
                            Task {
                                _ = await CapturePermissionHelper.ensureMicrophoneAccessIfNeeded()
                                micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
                            }
                        } else {
                            openPane("Privacy_Microphone")
                        }
                    }
                )
                settingsDivider()
                permissionRow(
                    icon: "video.fill",
                    name: "摄像头",
                    hint: "录屏时开启摄像头画中画需要",
                    required: false,
                    granted: camStatus == .authorized,
                    label: statusLabel(camStatus),
                    actionTitle: camStatus == .notDetermined ? "请求授权" : "打开设置",
                    action: {
                        if camStatus == .notDetermined {
                            Task {
                                _ = await CapturePermissionHelper.ensureCameraAccessIfNeeded()
                                camStatus = AVCaptureDevice.authorizationStatus(for: .video)
                            }
                        } else {
                            openPane("Privacy_Camera")
                        }
                    }
                )
                settingsDivider()
                permissionRow(
                    icon: "keyboard.fill",
                    name: "输入监控",
                    hint: "录屏时捕获外部应用的全局按键并显示按键 HUD 需要；升级重签后若失效，请在系统设置中移除再重新添加 Plane",
                    required: false,
                    granted: inputMonitoringGranted,
                    label: inputMonitoringGranted ? "已授权" : "未授权",
                    actionTitle: "打开设置",
                    action: {
                        if !CGPreflightListenEventAccess() {
                            _ = CGRequestListenEventAccess()
                        }
                        openPane("Privacy_ListenEvent")
                    }
                )
                settingsDivider()
                permissionRow(
                    icon: "hand.raised.fill",
                    name: "辅助功能",
                    hint: "显示外部应用的按键 HUD、窗口元素自动识别等功能需要",
                    required: false,
                    granted: accessibilityGranted,
                    label: accessibilityGranted ? "已授权" : "未授权",
                    actionTitle: "打开设置",
                    action: {
                        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(opts)
                        openPane("Privacy_Accessibility")
                    }
                )
            }

            HStack(spacing: 8) {
                Button {
                    refresh()
                } label: {
                    Label("刷新状态", systemImage: "arrow.clockwise")
                }
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                } label: {
                    Label("在访达中定位 Plane", systemImage: "app.badge.checkmark")
                }
                Spacer()
            }
            .controlSize(.small)

            DefaultFileAssociationSection(category: .image)

            DefaultFileAssociationSection(category: .video)
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func refresh() {
        screenGranted = CGPreflightScreenCaptureAccess()
        micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        camStatus = AVCaptureDevice.authorizationStatus(for: .video)
        accessibilityGranted = AXIsProcessTrusted()
        inputMonitoringGranted = CGPreflightListenEventAccess()
    }

    private func statusLabel(_ s: AVAuthorizationStatus) -> String {
        switch s {
        case .authorized: return "已授权"
        case .notDetermined: return "未请求"
        default: return "已拒绝"
        }
    }

    private func openPane(_ key: String) {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(key)") {
            NSWorkspace.shared.open(u)
        }
    }

    private func permissionRow(
        icon: String,
        name: String,
        hint: String,
        required: Bool,
        granted: Bool,
        label: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
                .frame(width: 26)
            Text(name)
                .font(.system(size: 14, weight: .medium))
            if required {
                Text("必需")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
            InfoHint(text: hint)
            Spacer()
            HStack(spacing: 5) {
                Image(systemName: granted ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                Text(label)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(granted ? Color.green : Color.orange)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill((granted ? Color.green : Color.orange).opacity(0.14)))
            Button(actionTitle, action: action)
                .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Page: Advanced

private struct AdvancedSettingsPage: View {
    @ObservedObject var prefs: CapturePreferences
    @State private var showRestoreConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCardSection(title: "配置备份") {
                SettingsRow(title: "导入配置", info: "从 .plist 备份文件恢复全部 Plane 偏好设置") {
                    Button("导入…") { importConfig() }.controlSize(.small)
                }
                settingsDivider()
                SettingsRow(title: "导出配置", info: "将当前全部 Plane 偏好设置导出保存为 .plist 备份文件") {
                    Button("导出…") { exportConfig() }.controlSize(.small)
                }
                settingsDivider()
                SettingsRow(title: "恢复截屏录屏默认设置", info: "仅将截图、录屏、快速预览浮窗、快捷键与菜单栏设置恢复默认；图片与视频设置不受影响") {
                    Button("恢复默认…", role: .destructive) { showRestoreConfirm = true }
                        .controlSize(.small)
                }
            }
        }
        .alert("恢复默认设置？", isPresented: $showRestoreConfirm) {
            Button("取消", role: .cancel) {}
            Button("恢复", role: .destructive) { prefs.restoreAllCaptureDefaults() }
        } message: {
            Text("截图、录屏、快速预览浮窗、快捷键与菜单栏设置将恢复为默认值。")
        }
    }

    private func exportConfig() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Plane-config.plist"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try prefs.exportConfiguration(to: url) } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func importConfig() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try prefs.importConfiguration(from: url)
            let alert = NSAlert()
            alert.messageText = "配置已导入"
            alert.informativeText = "部分设置需要重启 Plane 后完全生效。"
            alert.runModal()
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

// MARK: - Page: About

// MARK: - Plane Release & Official Website Configuration

enum PlaneReleaseConfig {
    /// 内部测试版本开关：true 时显示 "V1.0 build 01" 格式；正式版改为 false 仅显示 CFBundleShortVersionString
    static let isInternalBuild: Bool = false

    static var displayVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        guard isInternalBuild else { return short }
        let rawBuild = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "01")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let paddedBuild: String = {
            if let num = Int(rawBuild) {
                return String(format: "%02d", num)
            }
            return rawBuild.isEmpty ? "01" : rawBuild
        }()
        return "V\(short) build \(paddedBuild)"
    }

    /// Plane 官方网站（GitHub Pages）
    static let officialWebsiteURLString: String = "https://nolinreid1999.github.io/Plane/"
    /// Plane GitHub 仓库主页
    static let githubRepoURLString: String = "https://github.com/NolinReid1999/Plane"
    /// Plane GitHub Releases 最新发布页
    static let releasesPageURLString: String = "https://github.com/NolinReid1999/Plane/releases/latest"
    /// GitHub Releases 最新版本检查 API
    static let updateFeedURLString: String = "https://api.github.com/repos/NolinReid1999/Plane/releases/latest"

    static var officialWebsiteURL: URL? {
        let trimmed = officialWebsiteURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    static var githubRepoURL: URL? {
        let trimmed = githubRepoURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    static var releasesPageURL: URL? {
        let trimmed = releasesPageURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    static var updateFeedURL: URL? {
        let trimmed = updateFeedURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    /// 语义版本号比较：若 remote 严格大于 current 返回 true（兼容 "v1.1"、"1.1.0"、"1.2" 等格式）
    static func isVersion(_ remote: String, newerThan current: String) -> Bool {
        func parse(_ s: String) -> [Int] {
            let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
                .split(separator: "-").first.map(String.init) ?? s
            return clean.split(separator: ".").map { Int($0) ?? 0 }
        }
        let r = parse(remote)
        let c = parse(current)
        let n = max(r.count, c.count)
        for i in 0..<n {
            let rv = i < r.count ? r[i] : 0
            let cv = i < c.count ? c[i] : 0
            if rv != cv { return rv > cv }
        }
        return false
    }
}

private struct GitHubLatestReleasePayload: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: String
    }
    let tag_name: String
    let html_url: String
    let assets: [Asset]?
}

private struct AboutSettingsPage: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var prefs: CapturePreferences
    @ObservedObject private var nav = SettingsNavigationState.shared
    let version: String

    @State private var isCheckingUpdates: Bool = false
    @State private var updateMessage: String? = nil
    @State private var availableUpdateURL: URL? = nil
    @State private var availableUpdateVersion: String? = nil

    private func triggerUpdateCheck() {
        guard !isCheckingUpdates else { return }
        guard let feedURL = PlaneReleaseConfig.updateFeedURL else {
            updateMessage = "已是最新版本：Plane \(version)"
            return
        }
        isCheckingUpdates = true
        updateMessage = "正在连接 GitHub Releases 检查更新…"
        availableUpdateURL = nil
        availableUpdateVersion = nil

        let currentShort = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? version

        Task {
            var request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Plane-macOS/\(currentShort)", forHTTPHeaderField: "User-Agent")

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                await MainActor.run {
                    isCheckingUpdates = false
                    if status == 404 {
                        updateMessage = "已是最新版本：Plane \(version)"
                        return
                    }
                    guard (200..<300).contains(status),
                          let payload = try? JSONDecoder().decode(GitHubLatestReleasePayload.self, from: data) else {
                        updateMessage = "检查更新暂时不可用（HTTP \(status)），可点击右侧前往发布页查看"
                        availableUpdateURL = PlaneReleaseConfig.releasesPageURL
                        return
                    }
                    let remoteClean = payload.tag_name
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: #"^[vV]"#, with: "", options: .regularExpression)
                    if PlaneReleaseConfig.isVersion(remoteClean, newerThan: currentShort) {
                        let dmgAssets = (payload.assets ?? []).filter { $0.name.lowercased().hasSuffix(".dmg") }
                        let preferredAsset: GitHubLatestReleasePayload.Asset? = {
                            #if arch(arm64)
                            return dmgAssets.first(where: {
                                let lower = $0.name.lowercased()
                                return lower.contains("arm64") || lower.contains("apple")
                            }) ?? dmgAssets.first(where: {
                                $0.name.lowercased().contains("universal")
                            }) ?? dmgAssets.first(where: {
                                let lower = $0.name.lowercased()
                                return !lower.contains("x86_64") && !lower.contains("intel")
                            }) ?? dmgAssets.first
                            #else
                            return dmgAssets.first(where: {
                                let lower = $0.name.lowercased()
                                return lower.contains("x86_64") || lower.contains("intel")
                            }) ?? dmgAssets.first(where: {
                                $0.name.lowercased().contains("universal")
                            }) ?? dmgAssets.first(where: {
                                !$0.name.lowercased().contains("arm64")
                            }) ?? dmgAssets.first
                            #endif
                        }()
                        let dmgAssetURL = preferredAsset.flatMap { URL(string: $0.browser_download_url) }
                        availableUpdateVersion = remoteClean
                        availableUpdateURL = dmgAssetURL ?? URL(string: payload.html_url) ?? PlaneReleaseConfig.releasesPageURL
                        updateMessage = "发现新版本：Plane \(remoteClean)（当前 \(version)）"
                    } else {
                        availableUpdateVersion = nil
                        availableUpdateURL = nil
                        updateMessage = "已是最新版本：Plane \(version)"
                    }
                }
            } catch {
                await MainActor.run {
                    isCheckingUpdates = false
                    updateMessage = "检查更新失败（网络不可达），可点击右侧前往发布页手动查看"
                    availableUpdateURL = PlaneReleaseConfig.releasesPageURL
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            // App Header（仅设置信息页同时展示英文名与中文名：Plane - 定界）
            VStack(spacing: 8) {
                if let icon = LiteViewBrandIcon.appIconImage() {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 84, height: 84)
                }
                Text("Plane - 定界")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text("macOS 原生看图、截图、录屏与高级 PDF 工作台")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text("V\(version)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)

            // 分组标签切换：信息 / 软件更新
            Picker("", selection: $nav.aboutSubTab) {
                Text("信息").tag(0)
                Text("软件更新").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)

            if nav.aboutSubTab == 0 {
                // 标签 1: 信息
                SettingsCardSection(title: "基本信息") {
                    SettingsRow(title: "开发者：NolinReid", description: "协助开发：Antigravity") {
                        if let repoURL = PlaneReleaseConfig.githubRepoURL {
                            Link("GitHub 仓库", destination: repoURL)
                                .font(.system(size: 12))
                        }
                    }
                    settingsDivider()
                    if let siteURL = PlaneReleaseConfig.officialWebsiteURL {
                        SettingsRow(title: "官方网站", description: siteURL.absoluteString) {
                            Link("访问官网", destination: siteURL)
                                .font(.system(size: 12))
                        }
                        settingsDivider()
                    }
                    SettingsRow(
                        title: "致谢",
                        description: "截图、录屏交互与偏好架构参考开源项目 Snapzy（BSD 3-Clause, © 2026 Trong Duong Duc）；其余模块均基于 Apple 原生系统框架构建",
                        descriptionLineLimit: 2
                    ) {
                        Link("访问 Snapzy", destination: URL(string: "https://github.com/duongductrong/Snapzy")!)
                            .font(.system(size: 12))
                    }
                    settingsDivider()
                    SettingsRow(title: "新手引导", description: "重新查看首次启动引导、系统权限状态与常用偏好向导") {
                        Button("重新打开引导") {
                            OnboardingWindowController.shared.present(vm: vm, isFirstLaunch: false) {}
                        }
                        .controlSize(.small)
                    }
                }
            } else {
                // 标签 2: 软件更新
                SettingsCardSection(title: "检查更新") {
                    SettingsRow(title: "当前状态", description: updateMessage ?? "当前版本：Plane \(version)") {
                        HStack(spacing: 8) {
                            if let dlURL = availableUpdateURL {
                                Button(availableUpdateVersion != nil ? "下载 V\(availableUpdateVersion!)" : "查看发布页") {
                                    NSWorkspace.shared.open(dlURL)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            Button(isCheckingUpdates ? "正在检查…" : "检查更新…") {
                                triggerUpdateCheck()
                            }
                            .disabled(isCheckingUpdates)
                            .controlSize(.small)
                        }
                    }
                    settingsDivider()
                    if let siteURL = PlaneReleaseConfig.officialWebsiteURL {
                        SettingsRow(title: "官方网站", description: siteURL.absoluteString) {
                            Link("访问官网", destination: siteURL)
                                .font(.system(size: 12))
                        }
                    }
                    if let releasesURL = PlaneReleaseConfig.releasesPageURL {
                        settingsDivider()
                        SettingsRow(title: "发布历史 (GitHub Releases)", description: releasesURL.absoluteString) {
                            Link("前往 Releases", destination: releasesURL)
                                .font(.system(size: 12))
                        }
                    }
                }
            }
        }
        .onAppear {
            if nav.shouldAutoTriggerUpdateCheck {
                nav.shouldAutoTriggerUpdateCheck = false
                nav.aboutSubTab = 1
                triggerUpdateCheck()
            }
        }
        .onChange(of: nav.shouldAutoTriggerUpdateCheck) { _, newValue in
            if newValue {
                nav.shouldAutoTriggerUpdateCheck = false
                nav.aboutSubTab = 1
                triggerUpdateCheck()
            }
        }
    }
}


// MARK: - Hotkey Recorder Row

@MainActor
private final class ActiveHotkeyRecorderRegistry {
    static let shared = ActiveHotkeyRecorderRegistry()
    private var activeAction: GlobalCaptureHotkeyAction?
    private var stopHandler: (() -> Void)?

    func beginRecording(for action: GlobalCaptureHotkeyAction, stopHandler: @escaping () -> Void) {
        if activeAction != action {
            self.stopHandler?()
        }
        self.activeAction = action
        self.stopHandler = stopHandler
    }

    func endRecording(for action: GlobalCaptureHotkeyAction) {
        if activeAction == action {
            activeAction = nil
            stopHandler = nil
        }
    }
}

private struct HotkeyRecorderRow: View {
    let action: GlobalCaptureHotkeyAction
    let shortcut: ShortcutConfig?
    @Binding var isEnabled: Bool
    let onChange: (ShortcutConfig?) -> Void
    let onReset: () -> Void

    @ObservedObject private var prefs = CapturePreferences.shared
    @ObservedObject private var hotkeyManager = GlobalCaptureHotkeyManager.shared
    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var recordingWindow: NSWindow?
    @State private var recorderHint: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(action.title)
                        .font(.system(size: 14, weight: .medium))
                    if isEnabled && hotkeyManager.failedHotkeyActions.contains(action) {
                        Label("注册失败", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.red.opacity(0.12)))
                            .help("系统未能注册此全局快捷键，可能已被其他应用或系统占用")
                    }
                }
                if let hint = recorderHint {
                    Text(hint)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                } else if isEnabled && hotkeyManager.failedHotkeyActions.contains(action) {
                    Text("全局热键注册失败，可能与其他应用或系统快捷键冲突，请更换组合键")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.red)
                } else if let sc = shortcut,
                          let conflict = SystemScreenshotConflictChecker.systemConflictName(for: sc) {
                    Text("与 \(conflict) 键位相同，如无效请在系统键盘设置中关闭系统项")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                }
            }

            Spacer()

            Button {
                if isRecording { stopRecording() } else { startRecording() }
            } label: {
                if isRecording {
                    Text("按下组合键 (Esc 取消)...")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 1.2)
                        )
                } else if let shortcut {
                    HStack(spacing: 4) {
                        ForEach(Array(shortcut.displayParts.enumerated()), id: \.offset) { _, part in
                            Text(part)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
                        }
                    }
                } else {
                    Text("点击录入")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))
                }
            }
            .buttonStyle(.plain)
            .help("点击后按下新的修饰键+按键组合；Backspace 清空；Esc 取消")

            Button(action: onReset) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("恢复默认 (\(action.defaultShortcut.displayString))")
            .disabled(shortcut == action.defaultShortcut && isEnabled)
            .opacity((shortcut == action.defaultShortcut && isEnabled) ? 0.3 : 1.0)

            Toggle("", isOn: $isEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.vertical, 4)
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if isRecording, let recWin = recordingWindow, (note.object as? NSWindow) === recWin {
                stopRecording()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if isRecording {
                stopRecording()
            }
        }
    }

    private func startRecording() {
        stopRecording()
        recorderHint = nil
        ActiveHotkeyRecorderRegistry.shared.beginRecording(for: action) { [self] in
            stopRecording()
        }
        let targetWindow = NSApp.keyWindow
        recordingWindow = targetWindow
        isRecording = true
        GlobalCaptureHotkeyManager.shared.beginTemporarySuppression()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if let targetWindow, event.window !== targetWindow {
                stopRecording()
                return event
            }
            if event.keyCode == UInt16(kVK_Escape) {
                recorderHint = nil
                stopRecording()
                return nil
            }
            if event.keyCode == UInt16(kVK_Delete) || event.keyCode == UInt16(kVK_ForwardDelete),
               event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                recorderHint = nil
                onChange(nil)
                stopRecording()
                return nil
            }
            if let cfg = ShortcutConfig(from: event) {
                recorderHint = nil
                stopRecording()
                if let conflictAction = GlobalCaptureHotkeyAction.allCases.first(where: {
                    $0 != action && prefs.effectiveShortcut(for: $0) == cfg
                }) {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "快捷键「\(cfg.displayString)」已被「\(conflictAction.title)」占用"
                    alert.informativeText = "是否覆盖并分配给「\(action.title)」（将清空「\(conflictAction.title)」的快捷键）？"
                    alert.addButton(withTitle: "覆盖并绑定")
                    alert.addButton(withTitle: "取消")
                    if alert.runModal() == .alertFirstButtonReturn {
                        prefs.setCustomShortcut(nil, for: conflictAction)
                        onChange(cfg)
                    } else {
                        recorderHint = "已保留原有键位（「\(cfg.displayString)」与「\(conflictAction.title)」冲突）"
                    }
                } else {
                    onChange(cfg)
                }
                return nil
            }
            if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                recorderHint = "请同时按下至少一个修饰键（⌘ / ⌥ / ⌃ / ⇧）与目标按键"
            }
            return nil
        }
    }

    private func stopRecording() {
        ActiveHotkeyRecorderRegistry.shared.endRecording(for: action)
        recordingWindow = nil
        if isRecording {
            isRecording = false
            GlobalCaptureHotkeyManager.shared.endTemporarySuppression()
        }
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }
}

// MARK: - Page 2: Image Viewer & Editor Settings

private struct ImageSettingsPage: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCardSection(title: "看图界面外观") {
                SettingsRow(title: "底部文件夹预览风格") {
                    Picker("", selection: $vm.filmstripStyle) {
                        ForEach(FilmstripStyle.allCases) { style in
                            Label(style.rawValue, systemImage: style.iconName).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 260)
                }

                Divider().opacity(0.22)

                SettingsRow(title: "工具栏自动固定") {
                    HStack(spacing: 14) {
                        Toggle("固定顶栏", isOn: $vm.isTopBarPinned)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                        Toggle("固定底栏", isOn: $vm.isBottomBarPinned)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                    }
                }
            }

            SettingsCardSection(title: "图像缩放、滚轮与浏览") {
                SettingsRow(
                    title: "打开图片默认缩放",
                    info: "适应窗口：小图保持原尺寸、大图等比缩小；铺满窗口：小图也会放大适应窗口（看图时可按 0 / 1 随时切换）"
                ) {
                    Picker("", selection: $vm.imageOpenZoomMode) {
                        ForEach(ImageOpenZoomMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 280)
                }

                Divider().opacity(0.22)

                SettingsRow(
                    title: "真实尺寸 / 1:1 基准",
                    info: "物理像素：1 图像像素对应 1 屏幕物理像素，适合 Retina 截图保持原生锐利；逻辑点：按 1px = 1pt 显示"
                ) {
                    Picker("", selection: $vm.actualSizeScaleBasis) {
                        ForEach(ActualSizeScaleBasis.allCases) { basis in
                            Text(basis.rawValue).tag(basis)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }

                Divider().opacity(0.22)

                SettingsRow(
                    title: "鼠标滚轮在图片上的默认行为",
                    info: "未选中的另一项行为可在滚动时按住 ⌘ 或 ⌥ 组合键临时触发"
                ) {
                    Picker("", selection: $vm.canvasScrollBehavior) {
                        ForEach(CanvasScrollBehavior.allCases) { behavior in
                            Label(behavior.rawValue, systemImage: behavior.iconName).tag(behavior)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }
            }

            SettingsCardSection(title: "图库网格默认显示") {
                SettingsRow(title: "缩略图裁切比例") {
                    Picker("", selection: $vm.gridAspectMode) {
                        ForEach(GalleryAspectMode.allCases) { mode in
                            Text(mode.shortLabel).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }

                Divider().opacity(0.22)

                SettingsRow(
                    title: "所有文件夹默认排序",
                    info: "统一应用于系统「照片」图库、捕获历史、收藏夹及所有本地文件夹"
                ) {
                    Picker("", selection: $vm.gridSortOrder) {
                        ForEach(GallerySortOrder.allCases) { order in
                            Text(order.rawValue).tag(order)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 196)
                }

                Divider().opacity(0.22)

                SettingsRow(
                    title: "网格排列方向",
                    info: "自上而下：从顶部开始向下排列并默认定位顶部；自下而上：从底部开始向上排列并默认定位底部（与系统「照片」一致）"
                ) {
                    Picker("", selection: $vm.gridLayoutDirection) {
                        ForEach(GalleryLayoutDirection.allCases) { direction in
                            Text(direction.shortLabel).tag(direction)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }

                Divider().opacity(0.22)

                SettingsRow(title: "缩略图尺寸") {
                    HStack(spacing: 10) {
                        Slider(value: $vm.gridItemSize, in: 100...320, step: 5)
                            .frame(width: 165)
                        Text("\(Int(vm.gridItemSize.rounded())) pt")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }

            SettingsCardSection(title: "编辑保存逻辑与导出默认项") {
                SettingsRow(
                    title: "交换「保存」与「完成」按钮逻辑",
                    info: "开启（默认）：「保存」直接不可撤销覆盖本图并退出，绿色「完成」保留原图另存编辑副本；关闭后两者职责互换"
                ) {
                    Toggle("", isOn: $vm.swapSaveAndDoneBehavior).labelsHidden()
                }

                Divider().opacity(0.22)

                SettingsRow(title: "另存/导出默认格式与品质") {
                    HStack(spacing: 10) {
                        Picker("", selection: $vm.imageExportFormat) {
                            ForEach(CaptureImageFormat.allCases) { fmt in
                                Text(fmt.fileExtension.uppercased()).tag(fmt)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 82)

                        if vm.imageExportFormat != .png {
                            Slider(value: $vm.imageExportQuality, in: 0.5...1.0, step: 0.02)
                                .frame(width: 118)
                            Text("\(Int((vm.imageExportQuality * 100).rounded()))%")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 36, alignment: .trailing)
                        }
                    }
                }
            }

            SettingsCardSection(title: "侧边栏常用位置") {
                ForEach(Array(SidebarLocationKind.allCases.enumerated()), id: \.element.id) { idx, loc in
                    if idx > 0 {
                        Divider().opacity(0.22)
                    }
                    SettingsRow(title: loc.displayName) {
                        Toggle("", isOn: Binding(
                            get: { vm.isSidebarLocationEnabled(loc) },
                            set: { enabled in vm.setSidebarLocation(loc, enabled: enabled) }
                        ))
                        .labelsHidden()
                    }
                }

                Divider().opacity(0.22)

                SettingsRow(
                    title: "恢复全部默认位置",
                    info: "恢复显示侧边栏全部默认目录：照片 / 下载 / 桌面 / 文稿 / 图片"
                ) {
                    HStack(spacing: 8) {
                        if vm.hasAllDefaultAddedFolders {
                            Text("已全部开启")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            vm.restoreDefaultAddedFolders()
                        } label: {
                            Label("恢复默认", systemImage: "arrow.counterclockwise")
                        }
                        .controlSize(.small)
                        .disabled(vm.hasAllDefaultAddedFolders)
                    }
                }
            }
        }
    }
}

// MARK: - Page 3: Video Playback & Frame Capture Settings

private struct VideoSettingsPage: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsCardSection(title: "播放默认行为") {
                SettingsRow(title: "打开视频时自动播放") {
                    Toggle("", isOn: $vm.videoAutoPlay).labelsHidden()
                }

                Divider().opacity(0.22)

                SettingsRow(title: "默认开启循环播放") {
                    Toggle("", isOn: $vm.videoDefaultLooping).labelsHidden()
                }

                Divider().opacity(0.22)

                SettingsRow(title: "默认播放倍速") {
                    Picker("", selection: $vm.videoDefaultPlaybackRate) {
                        ForEach([Float(0.5), 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                            Text(String(format: "%.2gx", rate)).tag(rate)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 280)
                }

                Divider().opacity(0.22)

                SettingsRow(title: "默认静音与初始音量") {
                    HStack(spacing: 10) {
                        Toggle("静音开播", isOn: $vm.videoDefaultMuted)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)

                        Slider(value: $vm.videoDefaultVolume, in: 0...1, step: 0.05)
                            .frame(width: 120)
                            .disabled(vm.videoDefaultMuted)

                        Text("\(Int((vm.videoDefaultVolume * 100).rounded()))%")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                }
            }

            SettingsCardSection(title: "操控步长与悬浮控制条") {
                SettingsRow(
                    title: "快进 / 快退跳转步长",
                    info: "点击播放控制条跳转按钮，或按键盘 J / L / ⌥← / ⌥→ 时的单次跳转秒数"
                ) {
                    Picker("", selection: $vm.videoSeekStepSeconds) {
                        Text("3 秒").tag(3.0)
                        Text("5 秒").tag(5.0)
                        Text("10 秒").tag(10.0)
                        Text("15 秒").tag(15.0)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }

                Divider().opacity(0.22)

                SettingsRow(title: "播放控制条自动隐藏") {
                    Picker("", selection: $vm.videoControlsHideDelay) {
                        Text("1.5 秒").tag(1.5)
                        Text("3 秒").tag(3.2)
                        Text("5 秒").tag(5.0)
                        Text("常驻不隐藏").tag(0.0)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 280)
                }
            }

            SettingsCardSection(title: "视频画面截取 (Snap Frame)") {
                SettingsRow(
                    title: "截取当前画面后的默认处理",
                    info: "点击播放控制条最右侧相机图标，精准无损抓取当前帧画面后的默认处理方式"
                ) {
                    Picker("", selection: $vm.videoFrameCaptureAction) {
                        ForEach(VideoFrameCaptureAction.allCases) { act in
                            Text(act.rawValue).tag(act)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 220)
                }
            }
        }
    }
}

// MARK: - Default File Format Association Manager & UI (Images & Videos)

private enum MediaAssociationCategory {
    case image
    case video

    var sectionTitle: String {
        switch self {
        case .image: return "图片默认打开方式绑定"
        case .video: return "视频默认打开方式绑定"
        }
    }

    var systemFallbackAppURL: URL {
        switch self {
        case .image: return URL(fileURLWithPath: "/System/Applications/Preview.app")
        case .video: return URL(fileURLWithPath: "/System/Applications/QuickTime Player.app")
        }
    }

    var systemFallbackLabel: String {
        switch self {
        case .image: return "恢复系统预览"
        case .video: return "恢复 QuickTime"
        }
    }

    var formats: [MediaFormatAssociationItem] {
        switch self {
        case .image:
            return [
                MediaFormatAssociationItem(id: "jpeg", title: "JPEG", extensionsText: ".jpg, .jpeg", utiIdentifiers: ["public.jpeg"], fallbackExt: "jpg"),
                MediaFormatAssociationItem(id: "png", title: "PNG", extensionsText: ".png", utiIdentifiers: ["public.png"], fallbackExt: "png"),
                MediaFormatAssociationItem(id: "heic", title: "HEIC / HEIF", extensionsText: ".heic, .heif", utiIdentifiers: ["public.heic", "public.heif"], fallbackExt: "heic"),
                MediaFormatAssociationItem(id: "webp", title: "WebP", extensionsText: ".webp", utiIdentifiers: ["org.webmproject.webp"], fallbackExt: "webp"),
                MediaFormatAssociationItem(id: "gif", title: "GIF", extensionsText: ".gif", utiIdentifiers: ["com.compuserve.gif"], fallbackExt: "gif"),
                MediaFormatAssociationItem(id: "tiff", title: "TIFF", extensionsText: ".tiff, .tif", utiIdentifiers: ["public.tiff"], fallbackExt: "tiff"),
                MediaFormatAssociationItem(id: "bmp", title: "BMP", extensionsText: ".bmp", utiIdentifiers: ["com.microsoft.bmp"], fallbackExt: "bmp"),
                MediaFormatAssociationItem(id: "avif", title: "AVIF", extensionsText: ".avif", utiIdentifiers: ["public.avif"], fallbackExt: "avif"),
                MediaFormatAssociationItem(id: "raw", title: "RAW / DNG", extensionsText: ".dng, .cr2, .nef, .arw", utiIdentifiers: ["public.camera-raw-image", "com.adobe.raw-image"], fallbackExt: "dng"),
                MediaFormatAssociationItem(id: "icon", title: "ICO / ICNS", extensionsText: ".ico, .icns", utiIdentifiers: ["com.microsoft.ico", "com.apple.icns"], fallbackExt: "ico")
            ]
        case .video:
            return [
                MediaFormatAssociationItem(id: "mp4", title: "MP4", extensionsText: ".mp4", utiIdentifiers: ["public.mpeg-4"], fallbackExt: "mp4"),
                MediaFormatAssociationItem(id: "mov", title: "MOV", extensionsText: ".mov", utiIdentifiers: ["com.apple.quicktime-movie"], fallbackExt: "mov"),
                MediaFormatAssociationItem(id: "m4v", title: "M4V", extensionsText: ".m4v", utiIdentifiers: ["com.apple.m4v-video"], fallbackExt: "m4v"),
                MediaFormatAssociationItem(id: "webm", title: "WebM", extensionsText: ".webm", utiIdentifiers: ["org.webmproject.webm"], fallbackExt: "webm"),
                MediaFormatAssociationItem(id: "mkv", title: "MKV", extensionsText: ".mkv", utiIdentifiers: ["org.matroska.mkv"], fallbackExt: "mkv"),
                MediaFormatAssociationItem(id: "avi", title: "AVI", extensionsText: ".avi", utiIdentifiers: ["public.avi"], fallbackExt: "avi"),
                MediaFormatAssociationItem(id: "mpeg", title: "MPEG / TS", extensionsText: ".mpeg, .mpg, .ts", utiIdentifiers: ["public.mpeg", "public.mpeg-2-transport-stream"], fallbackExt: "mpeg")
            ]
        }
    }
}

private struct MediaFormatAssociationItem: Identifiable, Hashable {
    let id: String
    let title: String
    let extensionsText: String
    let utiIdentifiers: [String]
    let fallbackExt: String

    func resolvedUTTypes() -> [UTType] {
        var types: [UTType] = []
        for idStr in utiIdentifiers {
            if let ut = UTType(idStr) {
                types.append(ut)
            }
        }
        if types.isEmpty, let byExt = UTType(filenameExtension: fallbackExt) {
            types.append(byExt)
        }
        return types
    }
}

private struct MediaFormatHandlerStatus: Equatable {
    let isLiteViewDefault: Bool
    let currentAppName: String
    let currentAppURL: URL?
}

private struct DefaultFileAssociationSection: View {
    private static let previousAppsDefaultsKey = "LiteView.fileAssoc.previousNonLiteViewApps"

    let category: MediaAssociationCategory

    @State private var statuses: [String: MediaFormatHandlerStatus] = [:]
    @State private var previousNonLiteViewApps: [String: URL] = Self.loadPersistedPreviousApps()
    @State private var isUpdating: Bool = false
    @State private var statusBanner: String? = nil
    @State private var statusBannerIsError: Bool = false

    private static func loadPersistedPreviousApps() -> [String: URL] {
        guard let raw = UserDefaults.standard.dictionary(forKey: previousAppsDefaultsKey) as? [String: String] else {
            return [:]
        }
        var result: [String: URL] = [:]
        for (k, path) in raw where FileManager.default.fileExists(atPath: path) {
            result[k] = URL(fileURLWithPath: path)
        }
        return result
    }

    private func persistPreviousApps(_ map: [String: URL]) {
        var existing = UserDefaults.standard.dictionary(forKey: Self.previousAppsDefaultsKey) as? [String: String] ?? [:]
        for (k, url) in map {
            existing[k] = url.path
        }
        UserDefaults.standard.set(existing, forKey: Self.previousAppsDefaultsKey)
    }

    private var formats: [MediaFormatAssociationItem] { category.formats }

    private var boundCount: Int {
        formats.filter { statuses[$0.id]?.isLiteViewDefault == true }.count
    }

    var body: some View {
        SettingsCardSection(title: category.sectionTitle) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("将 Plane 设为双击打开以下格式时的系统默认应用（已绑定 \(boundCount)/\(formats.count)）")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("全部设为默认") {
                        applyBatch(bindToLiteView: true)
                    }
                    .controlSize(.small)
                    .disabled(isUpdating || boundCount == formats.count)

                    Button(category.systemFallbackLabel) {
                        applyBatch(bindToLiteView: false)
                    }
                    .controlSize(.small)
                    .disabled(isUpdating || boundCount == 0)

                    Button {
                        refreshStatuses()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                    .help("刷新当前系统默认打开方式")
                }

                if let banner = statusBanner {
                    Text(banner)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(statusBannerIsError ? Color.orange : Color.accentColor)
                }

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())],
                    alignment: .leading,
                    spacing: 10
                ) {
                    ForEach(formats) { item in
                        let st = statuses[item.id] ?? MediaFormatHandlerStatus(isLiteViewDefault: false, currentAppName: "未指定", currentAppURL: nil)
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2.5) {
                                HStack(spacing: 6) {
                                    Text(item.title)
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(item.extensionsText)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(st.isLiteViewDefault ? Color.green : Color.secondary.opacity(0.45))
                                        .frame(width: 6, height: 6)
                                    Text("当前：\(st.currentAppName)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(st.isLiteViewDefault ? Color.primary.opacity(0.85) : Color.secondary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 6)

                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { st.isLiteViewDefault },
                                    set: { enabled in
                                        setAssociation(for: item, bindToLiteView: enabled)
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(isUpdating)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(st.isLiteViewDefault ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.032))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(st.isLiteViewDefault ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.055), lineWidth: 0.75)
                        )
                    }
                }
            }
        }
        .onAppear {
            refreshStatuses()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshStatuses()
        }
    }

    private func refreshStatuses() {
        let myBundleID = Bundle.main.bundleIdentifier ?? "com.nolin.Plane"
        let myBundleURL = Bundle.main.bundleURL.standardizedFileURL
        var next: [String: MediaFormatHandlerStatus] = [:]
        var changedPrevious = false

        for item in formats {
            let types = item.resolvedUTTypes()
            let handlerURL = types.compactMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }.first
            let isMine: Bool = {
                guard let url = handlerURL else { return false }
                if url.standardizedFileURL == myBundleURL { return true }
                if let bid = Bundle(url: url)?.bundleIdentifier, bid == myBundleID { return true }
                return false
            }()
            if !isMine, let url = handlerURL {
                if previousNonLiteViewApps[item.id]?.standardizedFileURL != url.standardizedFileURL {
                    previousNonLiteViewApps[item.id] = url
                    changedPrevious = true
                }
            }
            let appName: String = {
                if isMine { return "Plane" }
                guard let url = handlerURL else { return "系统默认" }
                return FileManager.default.displayName(atPath: url.path)
            }()
            next[item.id] = MediaFormatHandlerStatus(
                isLiteViewDefault: isMine,
                currentAppName: appName,
                currentAppURL: handlerURL
            )
        }
        if changedPrevious {
            persistPreviousApps(previousNonLiteViewApps)
        }
        statuses = next
    }

    private func setAssociation(for item: MediaFormatAssociationItem, bindToLiteView: Bool) {
        let fallbackURL: URL = {
            if let prev = previousNonLiteViewApps[item.id], FileManager.default.fileExists(atPath: prev.path) {
                return prev
            }
            return category.systemFallbackAppURL
        }()
        let targetAppURL: URL = bindToLiteView ? Bundle.main.bundleURL : fallbackURL

        let types = item.resolvedUTTypes()
        guard !types.isEmpty else { return }

        isUpdating = true
        statusBanner = nil
        statusBannerIsError = false
        Task { @MainActor in
            var lastError: Error?
            for ut in types {
                do {
                    try await NSWorkspace.shared.setDefaultApplication(at: targetAppURL, toOpen: ut)
                } catch {
                    lastError = error
                }
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            refreshStatuses()
            isUpdating = false
            if let err = lastError, statuses[item.id]?.isLiteViewDefault != bindToLiteView {
                statusBannerIsError = true
                statusBanner = "设置 \(item.title) 默认应用失败：\(err.localizedDescription)"
            } else {
                statusBannerIsError = false
                statusBanner = bindToLiteView
                    ? "已将 \(item.title) 默认打开方式绑定为 Plane"
                    : "已恢复 \(item.title) 的默认打开方式"
            }
        }
    }

    private func applyBatch(bindToLiteView: Bool) {
        isUpdating = true
        statusBanner = nil
        statusBannerIsError = false
        Task { @MainActor in
            var succeededItems = 0
            var failedItems = 0
            for item in formats {
                let fallbackURL: URL = {
                    if let prev = previousNonLiteViewApps[item.id], FileManager.default.fileExists(atPath: prev.path) {
                        return prev
                    }
                    return category.systemFallbackAppURL
                }()
                let targetAppURL: URL = bindToLiteView ? Bundle.main.bundleURL : fallbackURL
                let types = item.resolvedUTTypes()
                guard !types.isEmpty else { continue }
                var itemSucceededAny = false
                var itemHadError = false
                for ut in types {
                    do {
                        try await NSWorkspace.shared.setDefaultApplication(at: targetAppURL, toOpen: ut)
                        itemSucceededAny = true
                    } catch {
                        itemHadError = true
                    }
                }
                if itemHadError && !itemSucceededAny {
                    failedItems += 1
                } else {
                    succeededItems += 1
                }
            }
            try? await Task.sleep(nanoseconds: 180_000_000)
            refreshStatuses()
            isUpdating = false
            // 以实际系统查询结果兜底校验
            let actualFailed = formats.filter {
                (statuses[$0.id]?.isLiteViewDefault ?? false) != bindToLiteView
            }.count
            let finalFailed = max(failedItems, actualFailed)
            let finalSucceeded = max(0, formats.count - finalFailed)
            if finalFailed == 0 {
                statusBannerIsError = false
                statusBanner = bindToLiteView
                    ? "已将全部 \(finalSucceeded) 项格式绑定为 Plane 默认打开"
                    : "已恢复全部 \(finalSucceeded) 项格式的默认打开方式"
            } else if finalSucceeded > 0 {
                statusBannerIsError = true
                statusBanner = bindToLiteView
                    ? "已绑定 \(finalSucceeded) 项，\(finalFailed) 项失败"
                    : "已恢复 \(finalSucceeded) 项，\(finalFailed) 项失败"
            } else {
                statusBannerIsError = true
                statusBanner = bindToLiteView
                    ? "绑定失败（\(finalFailed) 项未能设置默认应用）"
                    : "恢复失败（\(finalFailed) 项未能恢复默认应用）"
            }
        }
    }
}

// MARK: - Shared Settings Card & Row Primitives

private struct SettingsCardSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.72))
                .padding(.horizontal, 6)

            VStack(alignment: .leading, spacing: 14) {
                content()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.92))
                    .shadow(color: Color.black.opacity(0.04), radius: 4, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }
}

private struct SettingsRow<Control: View>: View {
    let title: String
    var description: String = ""
    var info: String = ""
    var pending: Bool = false
    var descriptionLineLimit: Int = 1
    @ViewBuilder let control: () -> Control

    init(title: String, description: String = "", info: String = "", pending: Bool = false, descriptionLineLimit: Int = 1, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.description = description
        self.info = info
        self.pending = pending
        self.descriptionLineLimit = descriptionLineLimit
        self.control = control
    }

    var body: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(title)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.primary)
                    if !info.isEmpty {
                        InfoHint(text: info)
                    }
                    if pending {
                        PendingBadge()
                    }
                }
                if !description.isEmpty {
                    Text(description)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(descriptionLineLimit)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 18)

            control()
        }
        .padding(.vertical, 5)
    }
}
