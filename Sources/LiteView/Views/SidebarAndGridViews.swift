import AppKit
import SwiftUI
import UniformTypeIdentifiers

private func handleDroppedFileURLProviders(
    _ providers: [NSItemProvider],
    onOpen: @escaping ([URL]) -> Void
) -> Bool {
    let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
    guard !fileProviders.isEmpty else { return false }
    let group = DispatchGroup()
    let lock = NSLock()
    var urls: [URL] = []
    for provider in fileProviders {
        group.enter()
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            defer { group.leave() }
            if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                lock.lock()
                urls.append(url)
                lock.unlock()
            } else if let url = item as? URL {
                lock.lock()
                urls.append(url)
                lock.unlock()
            }
        }
    }
    group.notify(queue: .main) {
        if !urls.isEmpty {
            onOpen(urls)
        }
    }
    return true
}

// MARK: - 原生 macOS 灰色侧栏背景 (NSVisualEffectView .sidebar)

private struct NativeSidebarBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .sidebar
        nsView.blendingMode = .withinWindow
        nsView.state = .active
    }
}

// MARK: - 左侧边栏（对齐 macOS 原生「照片」字体、间距与浅灰选中态）

struct AppSidebarView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                // 顶部栏区：左侧留空给红绿灯，最右侧固定「边栏按钮」
                HStack {
                    Spacer()

                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            vm.isSidebarVisible = false
                        }
                    } label: {
                        Image(systemName: "sidebar.left")
                            .font(.system(size: 16.5, weight: .medium))
                            .foregroundStyle(Color.primary)
                            .frame(width: 38, height: 38)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("隐藏边栏")
                }
                .frame(height: 38)
                .padding(.top, topEdgeMargin)
                .padding(.trailing, 12)
                .padding(.bottom, 10)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        // 1. 收藏夹
                        CollapsibleSidebarSection(
                            title: "收藏夹",
                            isCollapsed: $vm.isFavoritesCollapsed
                        ) {
                            VStack(spacing: 2) {
                                sidebarRow(
                                    title: "个人收藏",
                                    icon: "heart",
                                    iconColor: .pink,
                                    count: vm.favoriteCount,
                                    isSelected: vm.sidebarSelection == .favorites
                                ) {
                                    vm.videoPlayer.pause()
                                    vm.selectedEntryIDs.removeAll()
                                    vm.selectedEntryOrder.removeAll()
                                    vm.isMultiSelectMode = false
                                    vm.isCollageSelectionMode = false
                                    vm.isPDFSelectionMode = false
                                    vm.isInfoExpanded = false
                                    NotificationCenter.default.post(name: Notification.Name("LiteViewCancelTitleEdit"), object: nil)
                                    vm.sidebarSelection = .favorites
                                    vm.isGridMode = true
                                }
                            }
                        }

                        // 2. 照片与捕获历史记录（关闭「照片」时不隐藏「捕获历史记录」）
                        CollapsibleSidebarSection(
                            title: vm.isPhotosSidebarVisible ? "照片" : "捕获历史",
                            isCollapsed: $vm.isPhotosCollapsed
                        ) {
                            VStack(spacing: 2) {
                                if vm.isPhotosSidebarVisible {
                                    sidebarRow(
                                        title: "照片",
                                        icon: "photo.stack",
                                        customImage: systemPhotosAppIcon,
                                        iconColor: Color.accentColor,
                                        count: vm.sidebarSelection == .photosLibrary ? vm.totalPhotosLibraryCount : nil,
                                        isSelected: vm.isSidebarPhotosHighlighted
                                    ) {
                                        vm.videoPlayer.pause()
                                        vm.selectedEntryIDs.removeAll()
                                        vm.selectedEntryOrder.removeAll()
                                        vm.isMultiSelectMode = false
                                        vm.isCollageSelectionMode = false
                                        vm.isPDFSelectionMode = false
                                        vm.isInfoExpanded = false
                                        NotificationCenter.default.post(name: Notification.Name("LiteViewCancelTitleEdit"), object: nil)
                                        vm.openSystemPhotosLibrary()
                                    }
                                }

                                captureHistorySidebarTree
                            }
                        }

                        // 3. 已添加文件夹（下载、桌面、文稿、图片及用户自定义位置，右键可排序与移除）
                        CollapsibleSidebarSection(
                            title: "已添加文件夹",
                            isCollapsed: $vm.isAddedFoldersCollapsed
                        ) {
                            VStack(spacing: 2) {
                                let folderEntries = vm.sidebarAddedEntries.filter {
                                    if case .folder = $0 { return true }
                                    return false
                                }
                                ForEach(Array(folderEntries.enumerated()), id: \.element.id) { idx, entry in
                                    let isFirst = idx == 0
                                    let isLast = idx == folderEntries.count - 1
                                    if case .folder(let folderURL) = entry {
                                        AddedFolderRow(
                                            title: displayName(for: folderURL),
                                            icon: systemIcon(for: folderURL),
                                            count: nil,
                                            isSelected: vm.isSidebarAddedFolderHighlighted(folderURL),
                                            canMoveUp: !isFirst,
                                            canMoveDown: !isLast,
                                            onOpen: {
                                                vm.videoPlayer.pause()
                                                vm.selectedEntryIDs.removeAll()
                                                vm.selectedEntryOrder.removeAll()
                                                vm.isMultiSelectMode = false
                                                vm.isCollageSelectionMode = false
                                                vm.isPDFSelectionMode = false
                                                vm.isInfoExpanded = false
                                                NotificationCenter.default.post(name: Notification.Name("LiteViewCancelTitleEdit"), object: nil)
                                                vm.openFolderFromSidebar(folderURL)
                                            },
                                            onMoveUp: {
                                                withAnimation(.easeInOut(duration: 0.16)) {
                                                    vm.moveAddedEntry(entry, offset: -1)
                                                }
                                            },
                                            onMoveDown: {
                                                withAnimation(.easeInOut(duration: 0.16)) {
                                                    vm.moveAddedEntry(entry, offset: 1)
                                                }
                                            },
                                            onMoveToTop: {
                                                withAnimation(.easeInOut(duration: 0.16)) {
                                                    vm.moveAddedEntryToTop(entry)
                                                }
                                            },
                                            onMoveToBottom: {
                                                withAnimation(.easeInOut(duration: 0.16)) {
                                                    vm.moveAddedEntryToBottom(entry)
                                                }
                                            },
                                            onRemove: {
                                                withAnimation(.easeInOut(duration: 0.16)) {
                                                    vm.removeAddedEntry(entry)
                                                }
                                            }
                                        )
                                    }
                                }

                                Button {
                                    vm.addFolderPanel()
                                } label: {
                                    HStack(spacing: 9) {
                                        Image(systemName: "folder.badge.plus")
                                            .font(.system(size: 15.5, weight: .medium))
                                            .foregroundStyle(Color.accentColor)
                                            .frame(width: 20)
                                        Text("添加文件夹...")
                                            .font(.system(size: 13.5, weight: .regular))
                                            .foregroundStyle(Color.accentColor)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        // 4. 当前文件夹（仅当打开的媒体不在「照片」或以上「已添加文件夹」中时才显示）
                        if let curFolder = vm.unaddedCurrentFolderURL {
                            CollapsibleSidebarSection(
                                title: "当前文件夹",
                                isCollapsed: $vm.isCurrentFolderCollapsed
                            ) {
                                VStack(spacing: 2) {
                                    sidebarRow(
                                        title: displayName(for: curFolder),
                                        icon: systemIcon(for: curFolder),
                                        iconColor: Color.accentColor,
                                        count: nil,
                                        isSelected: true
                                    ) {
                                        vm.videoPlayer.pause()
                                        vm.selectedEntryIDs.removeAll()
                                        vm.selectedEntryOrder.removeAll()
                                        vm.isMultiSelectMode = false
                                        vm.isCollageSelectionMode = false
                                        vm.isPDFSelectionMode = false
                                        vm.isInfoExpanded = false
                                        NotificationCenter.default.post(name: Notification.Name("LiteViewCancelTitleEdit"), object: nil)
                                        vm.openFolderFromSidebar(curFolder)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 2)
                    .padding(.bottom, 18)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    NativeSidebarBackground()
                    Color(nsColor: .windowBackgroundColor).opacity(0.32)
                }
            }

            Rectangle()
                .fill(Color.primary.opacity(0.10))
                .frame(width: 0.5)
        }
        .ignoresSafeArea(.container, edges: .vertical)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDroppedFileURLProviders(providers) { urls in
                vm.open(urls: urls)
            }
        }
        .onAppear {
            vm.refreshCaptureHistorySubfolders()
        }
    }

    let topEdgeMargin: CGFloat

    private var captureHistorySidebarTree: some View {
        let totalCount: Int? = vm.captureHistoryRawEntries.isEmpty
            ? (vm.sidebarSelection == .captureHistory ? vm.entries.count : nil)
            : vm.captureHistoryRawEntries.count
        let hasSubfolders = !vm.captureHistorySubfolders.isEmpty
        let isParentSelected = vm.isCaptureHistoryParentRowHighlighted

        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Button {
                    vm.openCaptureHistory(subfolder: nil)
                } label: {
                    HStack(spacing: 9) {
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
                                .frame(width: 19, height: 19)
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .frame(width: 20, height: 20)

                        Text("捕获历史记录")
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: 4)

                        if let totalCount {
                            Text("\(totalCount)")
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if hasSubfolders {
                    Button {
                        vm.refreshCaptureHistorySubfolders()
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                            vm.isCaptureHistoryExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(vm.isCaptureHistoryExpanded ? 90 : 0))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(vm.isCaptureHistoryExpanded ? "收起捕获历史子文件夹" : "展开捕获历史子文件夹")
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, hasSubfolders ? 6 : 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isParentSelected ? Color.primary.opacity(0.085) : Color.clear)
            )

            if vm.isCaptureHistoryExpanded && hasSubfolders {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(vm.captureHistorySubfolders, id: \.path) { subURL in
                        let subSelected = vm.isCaptureHistorySubfolderHighlighted(subURL)
                        let subCount = vm.captureHistoryCount(forSubfolder: subURL)
                        Button {
                            vm.openCaptureHistory(subfolder: subURL)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: subSelected ? "folder.fill" : "folder")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(subSelected ? Color.accentColor : Color.secondary)
                                    .frame(width: 18)

                                Text(subURL.lastPathComponent)
                                    .font(.system(size: 12.5, weight: subSelected ? .medium : .regular))
                                    .foregroundStyle(subSelected ? Color.primary : Color.primary.opacity(0.88))
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                Spacer(minLength: 4)

                                if let subCount {
                                    Text("\(subCount)")
                                        .font(.system(size: 11.5, weight: .regular))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                            .padding(.leading, 26)
                            .padding(.trailing, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(subSelected ? Color.primary.opacity(0.085) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func sidebarSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)

            content()
        }
    }

    private func systemIcon(for url: URL) -> String {
        let fm = FileManager.default
        let std = url.standardizedFileURL
        if std == fm.urls(for: .downloadsDirectory, in: .userDomainMask).first?.standardizedFileURL {
            return "arrow.down.circle"
        }
        if std == fm.urls(for: .desktopDirectory, in: .userDomainMask).first?.standardizedFileURL {
            return "menubar.dock.rectangle"
        }
        if std == fm.urls(for: .documentDirectory, in: .userDomainMask).first?.standardizedFileURL {
            return "doc.text"
        }
        if std == fm.urls(for: .picturesDirectory, in: .userDomainMask).first?.standardizedFileURL {
            return "photo.on.rectangle"
        }
        return "folder"
    }

    private func displayName(for url: URL) -> String {
        let fm = FileManager.default
        let std = url.standardizedFileURL
        if std == fm.urls(for: .downloadsDirectory, in: .userDomainMask).first?.standardizedFileURL {
            return "下载"
        }
        if std == fm.urls(for: .desktopDirectory, in: .userDomainMask).first?.standardizedFileURL {
            return "桌面 (Desktop)"
        }
        if std == fm.urls(for: .documentDirectory, in: .userDomainMask).first?.standardizedFileURL {
            return "文稿 (Documents)"
        }
        if std == fm.urls(for: .picturesDirectory, in: .userDomainMask).first?.standardizedFileURL {
            return "图片 (Pictures)"
        }
        return url.lastPathComponent
    }

    private var systemPhotosAppIcon: NSImage? {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") {
            return NSWorkspace.shared.icon(forFile: appURL.path)
        }
        let fallbackPath = "/System/Applications/Photos.app"
        if FileManager.default.fileExists(atPath: fallbackPath) {
            return NSWorkspace.shared.icon(forFile: fallbackPath)
        }
        return nil
    }

    private func sidebarRow(
        title: String,
        icon: String? = nil,
        customImage: NSImage? = nil,
        iconColor: Color = .accentColor,
        isColorfulGradient: Bool = false,
        count: Int?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if let customImage {
                    Image(nsImage: customImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 20, height: 20)
                } else if let icon {
                    if isColorfulGradient {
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
                                .frame(width: 19, height: 19)
                            Image(systemName: icon)
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .frame(width: 20, height: 20)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 15.5, weight: .medium))
                            .foregroundStyle(iconColor)
                            .frame(width: 20)
                    }
                }

                Text(title)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                if let count {
                    Text("\(count)")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.primary.opacity(0.085) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct AccordionRevealLayout: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let width = proposal.width ?? child.sizeThatFits(proposal).width
        let natural = child.sizeThatFits(ProposedViewSize(width: width, height: nil))
        let clamped = max(0, min(1, progress))
        return CGSize(width: natural.width, height: natural.height * clamped)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let natural = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        child.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: natural.height)
        )
    }
}

private struct CollapsibleSidebarSection<Content: View>: View {
    let title: String
    @Binding var isCollapsed: Bool
    @ViewBuilder let content: () -> Content

    @State private var isHoveringHeader: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: isCollapsed ? 0 : 5) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        isCollapsed.toggle()
                    }
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isHoveringHeader ? 1.0 : 0.0)
                .allowsHitTesting(isHoveringHeader)
                .help(isCollapsed ? "展开\(title)" : "收起\(title)")
            }
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.14)) {
                    isHoveringHeader = hovering
                }
            }

            AccordionRevealLayout(progress: isCollapsed ? 0 : 1) {
                content()
            }
            .opacity(isCollapsed ? 0.0 : 1.0)
            .clipped()
            .allowsHitTesting(!isCollapsed)
        }
    }
}

private struct AddedFolderRow: View {
    let title: String
    let icon: String
    let count: Int?
    let isSelected: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onOpen: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onMoveToTop: () -> Void
    let onMoveToBottom: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 15.5, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 20)

            Text(title)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if let count {
                Text("\(count)")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.primary.opacity(0.085) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onOpen()
        }
        .contextMenu {
            Button("上移") {
                onMoveUp()
            }
            .disabled(!canMoveUp)

            Button("下移") {
                onMoveDown()
            }
            .disabled(!canMoveDown)

            Button("移到顶部") {
                onMoveToTop()
            }
            .disabled(!canMoveUp)

            Button("移到底部") {
                onMoveToBottom()
            }
            .disabled(!canMoveDown)

            Divider()

            Button("从「已添加文件夹」中移除", role: .destructive) {
                onRemove()
            }
        }
    }
}

// MARK: - 文件夹所有图片瀑布流 / 网格预览视图（无顶部编辑栏、无名称玻璃框、扁平排序菜单）

struct PhotoGridView: View {
    @ObservedObject var vm: AppViewModel
    let topEdgeMargin: CGFloat

    var body: some View {
        let items = vm.displayedGridEntries

        VStack(spacing: 0) {
            // 顶部控制条（与窗口顶栏同一高度：左侧为边栏+网格胶囊，紧接着纯文字文件夹名称日期，右侧为大小/形状/排序/多选/删除）
            gridToolbar
                .padding(.leading, vm.isSidebarVisible ? 70 : 182)
                .padding(.trailing, 16)
                .padding(.top, topEdgeMargin)
                .padding(.bottom, 12)

            if items.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    Image(systemName: vm.sidebarSelection == .favorites ? "heart.slash" : (vm.sidebarSelection == .captureHistory ? "camera.viewfinder" : "photo.on.rectangle.angled"))
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(
                        vm.sidebarSelection == .favorites ? "暂无收藏的图片" :
                        (vm.sidebarSelection == .captureHistory ? "暂无\(vm.captureHistoryFilter.title)记录" : "当前文件夹没有可显示的图片")
                    )
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                GeometryReader { geo in
                    ScrollViewReader { proxy in
                        ZStack(alignment: .bottom) {
                            ScrollView(.vertical, showsIndicators: true) {
                                VStack(spacing: 0) {
                                    // 「自下而上」排列时：上滑至顶部边界按批加载更多照片
                                    if vm.hasMoreOlderPhotos && vm.gridLayoutDirection == .bottomToTop {
                                        HStack(spacing: 8) {
                                            ProgressView()
                                                .controlSize(.small)
                                            Text("正在加载更多照片…")
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.secondary)
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .onAppear {
                                            vm.loadMoreOlderPhotosIfNeeded()
                                        }
                                    }

                                    if vm.sidebarSelection == .captureHistory && vm.isCaptureHistoryGroupedByMonth {
                                        monthlyGroupedGridContent(items: items, availableWidth: geo.size.width)
                                    } else {
                                        photoGridContent(items: items, availableWidth: geo.size.width)
                                    }

                                    // 「自上而下」排列时：下滑至底部边界按批加载更多照片
                                    if vm.hasMoreOlderPhotos && vm.gridLayoutDirection == .topToBottom {
                                        HStack(spacing: 8) {
                                            ProgressView()
                                                .controlSize(.small)
                                            Text("正在加载更多照片…")
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(.secondary)
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .onAppear {
                                            vm.loadMoreOlderPhotosIfNeeded()
                                        }
                                    }

                                    Color.clear
                                        .frame(height: 80)
                                        .id("__grid_bottom_anchor__")
                                }
                                // 关键：内容不足一屏时按顶部对齐填满视口，避免「自下而上」的 .defaultScrollAnchor(.bottom) 把少量条目压到底部；
                                // 内容超过一屏时自动按实际高度撑开并默认定位到底部，与系统「照片」行为完全一致。
                                .frame(minHeight: geo.size.height, alignment: .top)
                                .background(
                                    GridScrollPersistenceOverlay(
                                        collectionKey: vm.currentGridCollectionKey,
                                        itemsCount: items.count,
                                        vm: vm
                                    )
                                )
                            }
                            .defaultScrollAnchor(vm.gridLayoutDirection == .bottomToTop ? .bottom : .top)
                            .id(vm.currentGridCollectionKey)

                            // 截图历史记录底部时间刻度线 (与底边 0 间距)
                            if vm.sidebarSelection == .captureHistory && !items.isEmpty {
                                CaptureHistoryTimelineRuler(
                                    vm: vm,
                                    items: items,
                                    onSelectDate: { targetEntry in
                                        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                                            proxy.scrollTo(targetEntry.id, anchor: .top)
                                        }
                                        vm.selectGridEntry(targetEntry)
                                    }
                                )
                                .padding(.bottom, 0)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                        }
                    }
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDroppedFileURLProviders(providers) { urls in
                vm.open(urls: urls)
            }
        }
    }

    private var gridToolbar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                // 1. 文件夹名称（隐藏日期以留足空间，确保右侧所有按钮文字完整显示）
                Text(vm.currentFolderDisplayName)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(height: 38)
                    .layoutPriority(0)

                Spacer(minLength: 8)

                // 1.5 仅在「截屏历史记录」网格界面显示：全部 / 截屏 / 录屏 筛选开关（位于缩小缩略图左侧）
                if vm.sidebarSelection == .captureHistory {
                    HStack(spacing: 2) {
                        ForEach(CaptureHistoryFilter.allCases) { filter in
                            let active = vm.captureHistoryFilter == filter
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    vm.setCaptureHistoryFilter(filter)
                                }
                            } label: {
                                Text(filter.title)
                                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                                    .foregroundStyle(active ? Color.accentColor : Color.primary)
                                    .lineLimit(1)
                                    .fixedSize()
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .background(
                                        Capsule()
                                            .fill(active ? Color.accentColor.opacity(0.18) : Color.clear)
                                    )
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 5)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(height: 38)
                    .layoutPriority(1)
                    .blocksWindowDrag()
                    .glassEffect(.regular.interactive(), in: .capsule)
                }

                // 2. 减号加号按钮调整预览大小
                HStack(spacing: 2) {
                    Button {
                        vm.adjustGridSize(delta: -25)
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(width: 28, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("缩小缩略图")

                    Divider()
                        .frame(height: 14)

                    Button {
                        vm.adjustGridSize(delta: 25)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(width: 28, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("放大缩略图")
                }
                .padding(.horizontal, 6)
                .fixedSize(horizontal: true, vertical: false)
                .frame(height: 38)
                .layoutPriority(1)
                .blocksWindowDrag()
                .glassEffect(.regular.interactive(), in: .capsule)

                // 3. [按月分类] / 形状 / 排序 / 拼图 / 多选 纯图标按钮组合在同一液态玻璃胶囊内
                HStack(spacing: 2) {
                    // 3.0 仅在「捕获历史记录」全部预览顶部显示：按月分类按钮（位于按原图比例按钮左侧，使用 calendar 图标与标注工具高亮风格）
                    if vm.sidebarSelection == .captureHistory {
                        Button {
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                                vm.isCaptureHistoryGroupedByMonth.toggle()
                            }
                        } label: {
                            Image(systemName: "calendar")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(vm.isCaptureHistoryGroupedByMonth ? Color.accentColor : Color.primary)
                                .frame(width: 32, height: 30)
                                .background(
                                    Circle()
                                        .fill(vm.isCaptureHistoryGroupedByMonth ? Color.accentColor.opacity(0.16) : Color.clear)
                                        .frame(width: 30, height: 30)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(vm.isCaptureHistoryGroupedByMonth ? "取消按月分类显示" : "按月分类显示（以月份横分割线分组）")
                    }

                    // 3.1 显示形状（正方形 / 原图比例，纯图标原地平滑切换，不重建网格与滚动视图）
                    Button {
                        withAnimation(.easeInOut(duration: 0.20)) {
                            vm.gridAspectMode = (vm.gridAspectMode == .square) ? .originalApple : .square
                        }
                    } label: {
                        Image(systemName: vm.gridAspectMode.iconName)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.primary)
                            .frame(width: 32, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(vm.gridAspectMode == .square ? "切换为原图比例" : "切换为正方形网格")

                    // 3.2 排序方式与排列方向（纯图标一级扁平菜单）
                    Menu {
                        ForEach(GallerySortOrder.allCases) { order in
                            Button {
                                vm.gridSortOrder = order
                            } label: {
                                if vm.gridSortOrder == order {
                                    Label(order.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(order.rawValue)
                                }
                            }
                        }

                        Divider()

                        ForEach(GalleryLayoutDirection.allCases) { direction in
                            Button {
                                vm.gridLayoutDirection = direction
                            } label: {
                                if vm.gridLayoutDirection == direction {
                                    Label(direction.menuTitle, systemImage: "checkmark")
                                } else {
                                    Text(direction.menuTitle)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Color.primary)
                            .frame(width: 32, height: 30)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .help("排序与排列方向（当前：\(vm.gridSortOrder.rawValue) · \(vm.gridLayoutDirection.shortLabel)）")

                    Divider()
                        .frame(height: 15)
                        .opacity(0.35)

                    // 3.25 高级 PDF 按钮（位于拼图左侧；点击高亮开启多选模式，单图多图均可，默认每张图一页）
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            vm.togglePDFSelectionMode()
                        }
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(vm.isPDFSelectionMode ? Color.accentColor : Color.primary)
                            .frame(width: 32, height: 30)
                            .background(
                                Circle()
                                    .fill(vm.isPDFSelectionMode ? Color.accentColor.opacity(0.16) : Color.clear)
                                    .frame(width: 30, height: 30)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(vm.isPDFSelectionMode ? "取消高级 PDF 选择" : "高级 PDF（单选或多选图片后点击右侧完成，默认每图一页）")

                    // 3.3 拼图按钮（位于多选左侧；点击采用标注工具同款高亮并开启多选模式，右侧删除按钮变为完成按钮）
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            vm.toggleCollageSelectionMode()
                        }
                    } label: {
                        Image(systemName: "rectangle.split.2x2")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(vm.isCollageSelectionMode ? Color.accentColor : Color.primary)
                            .frame(width: 32, height: 30)
                            .background(
                                Circle()
                                    .fill(vm.isCollageSelectionMode ? Color.accentColor.opacity(0.16) : Color.clear)
                                    .frame(width: 30, height: 30)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(vm.isCollageSelectionMode ? "取消拼图选择" : "拼图（多选图片后点击右侧完成进入拼图模式）")

                    // 3.4 多选按钮（普通态为多选图标；进入拼图 / 高级 PDF 选择态后切换为红色叉号按钮表示取消，最右侧绿色完成按钮照旧）
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            if vm.isCollageSelectionMode || vm.isPDFSelectionMode {
                                vm.isCollageSelectionMode = false
                                vm.isPDFSelectionMode = false
                                vm.isMultiSelectMode = false
                                vm.selectedEntryIDs.removeAll()
                                vm.selectedEntryOrder.removeAll()
                            } else {
                                vm.isMultiSelectMode.toggle()
                                if !vm.isMultiSelectMode {
                                    vm.selectedEntryIDs.removeAll()
                                    vm.selectedEntryOrder.removeAll()
                                }
                            }
                        }
                    } label: {
                        let specialModeActive = vm.isCollageSelectionMode || vm.isPDFSelectionMode
                        let regularMultiActive = vm.isMultiSelectMode && !specialModeActive
                        Image(systemName: specialModeActive ? "xmark" : (vm.isMultiSelectMode ? "checkmark.circle.fill" : "checkmark.circle"))
                            .font(.system(size: specialModeActive ? 13.5 : 14.5, weight: specialModeActive ? .bold : .medium))
                            .foregroundStyle(specialModeActive ? Color.red : (regularMultiActive ? Color.accentColor : Color.primary))
                            .frame(width: 32, height: 30)
                            .background(
                                Circle()
                                    .fill(specialModeActive ? Color.red.opacity(0.14) : (regularMultiActive ? Color.accentColor.opacity(0.16) : Color.clear))
                                    .frame(width: 30, height: 30)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(
                        vm.isPDFSelectionMode
                            ? "取消高级 PDF 选择"
                            : (vm.isCollageSelectionMode
                                ? "取消拼图选择"
                                : (vm.isMultiSelectMode ? "退出多选（已选 \(vm.selectedEntryIDs.count) 项）" : "多选图片"))
                    )
                }
                .padding(.horizontal, 5)
                .fixedSize(horizontal: true, vertical: false)
                .frame(height: 38)
                .layoutPriority(1)
                .blocksWindowDrag()
                .glassEffect(.regular.interactive(), in: .capsule)

                // 4. 最右侧圆形按钮：拼图 / 高级 PDF 选择态下切换为绿色「完成」按钮，普通态下为红色「删除」按钮
                if vm.isCollageSelectionMode || vm.isPDFSelectionMode {
                    let count = vm.selectedCollageImageCount
                    let isPDFMode = vm.isPDFSelectionMode
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            if isPDFMode {
                                vm.enterPDFStudioModeFromGridSelection()
                            } else {
                                vm.enterCollageModeFromGridSelection()
                            }
                        }
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(count > 0 ? Color(nsColor: .systemGreen) : Color.secondary)
                            .frame(width: 38, height: 38)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(count == 0)
                    .layoutPriority(1)
                    .blocksWindowDrag()
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help(
                        isPDFMode
                            ? (count > 0 ? "完成选择并进入高级 PDF 模式（已选 \(count) 张图片，默认每图一页）" : "请先点选要加入 PDF 的图片")
                            : (count > 0 ? "完成选择并进入拼图模式（已选 \(count) 张图片）" : "请先点选要拼图的图片")
                    )
                } else {
                    let isTrashDisabled = vm.displayedGridEntries.isEmpty || (vm.isMultiSelectMode && vm.selectedEntryIDs.isEmpty)
                    Button {
                        vm.deleteSelectedInGrid()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(isTrashDisabled ? Color.secondary : Color.red)
                            .frame(width: 38, height: 38)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isTrashDisabled)
                    .layoutPriority(1)
                    .blocksWindowDrag()
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("删除选中图片（移入废纸篓）")
                }
            }
        }
    }

    private struct CaptureMonthGroup: Identifiable {
        let id: String
        let title: String
        let entries: [PhotoEntry]
    }

    private static let monthKeyFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM"
        return df
    }()

    private static let monthTitleFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy年M月"
        return df
    }()

    private func buildMonthGroups(from items: [PhotoEntry]) -> [CaptureMonthGroup] {
        var groupsByKey: [String: [PhotoEntry]] = [:]
        var titlesByKey: [String: String] = [:]
        var orderedKeys: [String] = []

        for entry in items {
            let key: String
            let title: String
            if entry.captureDate > Date.distantPast {
                key = Self.monthKeyFormatter.string(from: entry.captureDate)
                title = Self.monthTitleFormatter.string(from: entry.captureDate)
            } else {
                key = "unknown"
                title = "未知日期"
            }

            if groupsByKey[key] == nil {
                orderedKeys.append(key)
                groupsByKey[key] = []
                titlesByKey[key] = title
            }
            groupsByKey[key]?.append(entry)
        }

        return orderedKeys.compactMap { key in
            guard let list = groupsByKey[key], !list.isEmpty else { return nil }
            return CaptureMonthGroup(
                id: key,
                title: titlesByKey[key] ?? key,
                entries: list
            )
        }
    }

    @ViewBuilder
    private func monthlyGroupedGridContent(items: [PhotoEntry], availableWidth: CGFloat) -> some View {
        let groups = buildMonthGroups(from: items)
        LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "calendar")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                            Text(group.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.primary.opacity(0.88))
                            Text("\(group.entries.count) 项")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }

                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(height: 1)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 2)

                    photoGridContent(items: group.entries, availableWidth: availableWidth)
                }
            }
        }
    }

    /// 统一媒体网格（正方形与原图比例复用同一 LazyVGrid 与固定格位尺寸，切换形状时仅原地平滑变换卡片比例，彻底杜绝重建闪跳与错位）
    private func photoGridContent(items: [PhotoEntry], availableWidth: CGFloat) -> some View {
        let horizontalPad: CGFloat = 16
        let spacing: CGFloat = 10
        let usableWidth = max(200, availableWidth - horizontalPad * 2)
        let columnCount = max(2, Int((usableWidth + spacing) / (vm.gridItemSize + spacing)))
        let cellWidth = (usableWidth - spacing * CGFloat(columnCount - 1)) / CGFloat(columnCount)
        let columns = Array(repeating: GridItem(.fixed(cellWidth), spacing: spacing), count: columnCount)

        return LazyVGrid(columns: columns, spacing: spacing) {
            ForEach(items) { entry in
                let multiSelected = vm.selectedEntryIDs.contains(entry.id)
                let singleSelected = !vm.isMultiSelectMode && (vm.gridSelectedEntryID == entry.id)
                GridPhotoCell(
                    entry: entry,
                    cellWidth: cellWidth,
                    layoutMode: vm.gridAspectMode,
                    isCurrent: vm.currentEntry?.id == entry.id,
                    isMultiSelectMode: vm.isMultiSelectMode,
                    isSelected: vm.isMultiSelectMode ? multiSelected : singleSelected,
                    isFavorite: vm.favoriteIDs.contains(entry.id),
                    onSingleTap: {
                        if vm.isMultiSelectMode {
                            vm.toggleSelection(for: entry)
                        } else {
                            vm.selectGridEntry(entry)
                        }
                    },
                    onDoubleTap: {
                        vm.openEntryFromGrid(entry)
                    }
                )
                .id(entry.id)
            }
        }
        .padding(.horizontal, horizontalPad)
        .padding(.top, 4)
        .padding(.bottom, 24)
    }

}

private struct GridPhotoCell: View {
    let entry: PhotoEntry
    let cellWidth: CGFloat
    let layoutMode: GalleryAspectMode
    let isCurrent: Bool
    let isMultiSelectMode: Bool
    let isSelected: Bool
    let isFavorite: Bool
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void

    @State private var thumb: NSImage?
    @State private var isHovering: Bool = false
    @State private var lastTapTimestamp: TimeInterval = 0

    init(
        entry: PhotoEntry,
        cellWidth: CGFloat,
        layoutMode: GalleryAspectMode,
        isCurrent: Bool,
        isMultiSelectMode: Bool,
        isSelected: Bool,
        isFavorite: Bool,
        onSingleTap: @escaping () -> Void,
        onDoubleTap: @escaping () -> Void
    ) {
        self.entry = entry
        self.cellWidth = cellWidth
        self.layoutMode = layoutMode
        self.isCurrent = isCurrent
        self.isMultiSelectMode = isMultiSelectMode
        self.isSelected = isSelected
        self.isFavorite = isFavorite
        self.onSingleTap = onSingleTap
        self.onDoubleTap = onDoubleTap
        self._thumb = State(initialValue: ImageCacheService.shared.cachedThumbnail(for: entry))
    }

    private var resolvedAspectRatio: CGFloat {
        if let thumb, thumb.size.height > 0 {
            return max(min(thumb.size.width / thumb.size.height, 4.0), 0.25)
        }
        return max(min(entry.aspectRatio, 4.0), 0.25)
    }

    /// 外层槽位尺寸（统一固定正方形槽位）
    private var outerSlotSize: CGSize {
        CGSize(width: cellWidth, height: cellWidth)
    }

    /// 实际媒体卡片尺寸（原图比例下在正方形槽位内完整自适应，边框与角标紧贴真实画面）
    private var mediaCardSize: CGSize {
        switch layoutMode {
        case .square:
            return CGSize(width: cellWidth, height: cellWidth)
        case .originalApple:
            let ratio = resolvedAspectRatio
            if ratio >= 1.0 {
                return CGSize(width: cellWidth, height: max(28, cellWidth / ratio))
            } else {
                return CGSize(width: max(28, cellWidth * ratio), height: cellWidth)
            }
        }
    }

    var body: some View {
        let slot = outerSlotSize
        let card = mediaCardSize
        let cornerRadius: CGFloat = (layoutMode == .originalApple) ? 6 : 8

        ZStack {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    if let thumb {
                        Image(nsImage: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(width: card.width, height: card.height)
                            .clipped()
                    } else {
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: card.width, height: card.height)
                    }
                }
                .frame(width: card.width, height: card.height)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            isSelected
                                ? Color.accentColor
                                : (isCurrent ? Color.white.opacity(0.92) : Color.white.opacity(isHovering ? 0.45 : 0.10)),
                            lineWidth: isSelected ? 3 : (isCurrent ? 2 : 0.6)
                        )
                )

                if isMultiSelectMode {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.white.opacity(0.85))
                        .shadow(radius: 3)
                        .padding(7)
                } else if isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.pink)
                        .shadow(radius: 2)
                        .padding(7)
                }
            }
            .overlay(alignment: .topLeading) {
                if entry.isLivePhoto {
                    Image(systemName: "livephoto")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(Circle().fill(Color.black.opacity(0.54)))
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if entry.mediaKind == .video {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9, weight: .bold))
                        if !entry.durationString.isEmpty {
                            Text(entry.durationString)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.black.opacity(0.62)))
                    .padding(6)
                }
            }
            .scaleEffect(isHovering ? 1.015 : 1.0)
        }
        .frame(width: slot.width, height: slot.height, alignment: .center)
        .contentShape(Rectangle())
        .blocksWindowDrag(respectTopTitlebar: true)
        .onDrag {
            ImageCacheService.shared.makeDragItemProvider(for: entry)
        }
        .onHover { hovering in
            isHovering = hovering
        }
        .onTapGesture(count: 1) {
            if isMultiSelectMode {
                onSingleTap()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let clickCount = NSApp.currentEvent?.clickCount ?? 1
            if clickCount >= 2 || (now - lastTapTimestamp) <= NSEvent.doubleClickInterval {
                lastTapTimestamp = 0
                onDoubleTap()
            } else {
                lastTapTimestamp = now
                onSingleTap()
            }
        }
        .onAppear {
            if thumb == nil {
                loadThumb()
            }
        }
        .onChange(of: entry.id) { _, _ in
            thumb = ImageCacheService.shared.cachedThumbnail(for: entry)
            if thumb == nil {
                loadThumb()
            }
        }
    }

    private func loadThumb() {
        let current = entry
        if let cached = ImageCacheService.shared.cachedThumbnail(for: current) {
            self.thumb = cached
            return
        }
        ImageCacheService.shared.thumbLoadQueue.addOperation {
            let loaded = ImageCacheService.shared.loadThumbnail(for: current, maxPixelSize: 320)
            DispatchQueue.main.async {
                if self.entry.id == current.id {
                    self.thumb = loaded
                }
            }
        }
    }
}

/// 网格滚动位置记忆与恢复器：打开单图返回后保持精确滚动坐标（初次打开由 .defaultScrollAnchor 零帧定位，彻底杜绝闪烁）
private struct GridScrollPersistenceOverlay: NSViewRepresentable {
    let collectionKey: String
    let itemsCount: Int
    let vm: AppViewModel

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let coord = context.coordinator
        coord.vm = vm
        coord.collectionKey = collectionKey

        DispatchQueue.main.async {
            guard let scrollView = nsView.enclosingScrollView else { return }
            coord.attachIfNeeded(to: scrollView)
            coord.restoreIfNeeded(collectionKey: collectionKey, itemsCount: itemsCount)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var vm: AppViewModel?
        weak var observedScrollView: NSScrollView?
        var collectionKey: String = ""
        private var restoredKey: String = ""
        private var isRestoring: Bool = false
        private var restoreGeneration: UInt64 = 0
        private var observers: [NSObjectProtocol] = []

        deinit {
            for token in observers {
                NotificationCenter.default.removeObserver(token)
            }
        }

        func attachIfNeeded(to scrollView: NSScrollView) {
            guard observedScrollView !== scrollView else { return }
            for token in observers {
                NotificationCenter.default.removeObserver(token)
            }
            observers.removeAll()
            observedScrollView = scrollView

            let clipView = scrollView.contentView
            clipView.postsBoundsChangedNotifications = true
            let nc = NotificationCenter.default

            let boundsToken = nc.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.recordCurrentOffsetIfReady()
                }
            }
            let liveStartToken = nc.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.restoreGeneration &+= 1
                    self.isRestoring = false
                }
            }
            let liveEndToken = nc.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.recordCurrentOffsetIfReady()
                }
            }
            observers.append(contentsOf: [boundsToken, liveStartToken, liveEndToken])
        }

        private func recordCurrentOffsetIfReady() {
            guard !isRestoring,
                  let scrollView = observedScrollView,
                  let vm,
                  !collectionKey.isEmpty else { return }
            let clipView = scrollView.contentView
            let docHeight = scrollView.documentView?.bounds.height ?? 0
            let maxY = max(0, docHeight - clipView.bounds.height)
            if maxY <= 1 {
                vm.gridScrollOffsets.removeValue(forKey: collectionKey)
                return
            }
            let y = min(max(0, clipView.bounds.origin.y), maxY)
            vm.gridScrollOffsets[collectionKey] = y
        }

        func restoreIfNeeded(collectionKey: String, itemsCount: Int, retryAttempt: Int = 0) {
            guard let scrollView = observedScrollView, itemsCount > 0 else { return }
            guard restoredKey != collectionKey else { return }

            guard let savedY = vm?.gridScrollOffsets[collectionKey], savedY > 1 else {
                restoredKey = collectionKey
                isRestoring = false
                return
            }

            let clipView = scrollView.contentView
            let docHeight = scrollView.documentView?.bounds.height ?? 0
            let maxY = max(0, docHeight - clipView.bounds.height)

            if maxY <= 1 {
                if retryAttempt < 6 {
                    let expectedGen = restoreGeneration
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                        guard let self,
                              self.collectionKey == collectionKey,
                              self.restoreGeneration == expectedGen else { return }
                        self.restoreIfNeeded(collectionKey: collectionKey, itemsCount: itemsCount, retryAttempt: retryAttempt + 1)
                    }
                } else {
                    restoredKey = collectionKey
                    isRestoring = false
                }
                return
            }

            restoredKey = collectionKey
            restoreGeneration &+= 1
            let expectedGen = restoreGeneration
            isRestoring = true

            let targetY = min(max(0, savedY), maxY)
            clipView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(clipView)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                guard let self, self.restoreGeneration == expectedGen else { return }
                self.isRestoring = false
            }
        }
    }
}

// MARK: - 截屏历史记录分类筛选栏 (全部、截屏、录屏)

// MARK: - 截图历史记录时间刻度尺 (Timeline Date Scrubber)

struct CaptureHistoryTimelineRuler: View {
    @ObservedObject var vm: AppViewModel
    let items: [PhotoEntry]
    let onSelectDate: (PhotoEntry) -> Void

    @State private var hoverLocationX: CGFloat? = nil
    @State private var isHovering: Bool = false

    private struct DateBucket: Identifiable {
        let id: String
        let date: Date
        let displayLabel: String
        let fullDateString: String
        let entries: [PhotoEntry]
        var firstEntry: PhotoEntry { entries.first! }
        var count: Int { entries.count }
        var screenshotCount: Int { entries.filter { $0.mediaKind == .image }.count }
        var recordingCount: Int { entries.filter { $0.mediaKind == .video }.count }
    }

    private static let bucketKeyFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    private static let bucketFullFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy年M月d日 EEEE"
        return df
    }()

    private static let bucketShortFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "M/d"
        return df
    }()

    private var buckets: [DateBucket] {
        let cal = Calendar.current
        var dict: [String: [PhotoEntry]] = [:]
        var order: [String] = []

        for item in items {
            guard item.captureDate > Date.distantPast else { continue }
            let key = Self.bucketKeyFormatter.string(from: item.captureDate)
            if dict[key] == nil {
                order.append(key)
                dict[key] = []
            }
            dict[key]?.append(item)
        }

        return order.compactMap { key -> DateBucket? in
            guard let list = dict[key], !list.isEmpty else { return nil }
            let d = list.first!.captureDate
            let shortStr: String
            if cal.isDateInToday(d) {
                shortStr = "今天"
            } else if cal.isDateInYesterday(d) {
                shortStr = "昨天"
            } else {
                shortStr = Self.bucketShortFormatter.string(from: d)
            }
            return DateBucket(
                id: key,
                date: d,
                displayLabel: shortStr,
                fullDateString: Self.bucketFullFormatter.string(from: d),
                entries: list
            )
        }
    }

    var body: some View {
        let dateBuckets = buckets
        guard !dateBuckets.isEmpty else { return AnyView(EmptyView()) }

        let count = dateBuckets.count
        let rulerWidth = min(max(CGFloat(count) * 64, 320), 680)

        return AnyView(
            ZStack(alignment: .bottom) {
                // 弹出日期窗（液态玻璃，纯净只显示日期，取消多余小字提示）
                if isHovering, let hoverX = hoverLocationX, let activeBucket = activeBucket(for: hoverX, in: dateBuckets, rulerWidth: rulerWidth) {
                    Text(activeBucket.fullDateString)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                        .offset(x: clampedBubbleOffset(for: hoverX, rulerWidth: rulerWidth), y: -48)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                }

                // 底部日期刻度线主容器（收起和展开均不加液态玻璃，与 App 底部严格 0 间距）
                timelineTicksBar(dateBuckets: dateBuckets, count: count, rulerWidth: rulerWidth)
                    .padding(.horizontal, 16)
                    .frame(width: rulerWidth, height: isHovering ? 42 : 10, alignment: .bottom)
                    .background(Color.clear)
                    .contentShape(Rectangle())
                    .blocksWindowDrag()
                    .padding(.bottom, 0)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                                isHovering = true
                                hoverLocationX = location.x
                            }
                        case .ended:
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                                isHovering = false
                                hoverLocationX = nil
                            }
                        }
                    }
            }
        )
    }

    @ViewBuilder
    private func timelineTicksBar(dateBuckets: [DateBucket], count: Int, rulerWidth: CGFloat) -> some View {
        let newestDateID = dateBuckets.max(by: { $0.date < $1.date })?.id
        HStack(spacing: 0) {
            ForEach(Array(dateBuckets.enumerated()), id: \.element.id) { index, bucket in
                let tickCenterX = bucketCenter(index: index, total: count, width: rulerWidth)
                let dist = hoverLocationX.map { abs($0 - tickCenterX) } ?? 999
                let factor: CGFloat = dist < 65 ? cos((dist / 65) * (.pi / 2)) : 0
                let scaleY: CGFloat = 1.0 + 0.85 * factor
                let isHovered = dist < 22 && isHovering
                let isNewest = (bucket.id == newestDateID)

                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        onSelectDate(bucket.firstEntry)
                    }
                } label: {
                    VStack(spacing: isHovering ? 3 : 0) {
                        // 刻度线
                        HStack(spacing: 4) {
                            if index > 0 {
                                Rectangle()
                                    .fill(Color.secondary.opacity(isHovering ? 0.38 : 0.28))
                                    .frame(width: 1, height: isHovering ? 7 * (1.0 + 0.4 * factor) : 4)
                            }

                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(isHovered ? Color.accentColor : (isNewest ? Color.primary.opacity(0.85) : Color.secondary.opacity(isHovering ? 0.78 : 0.55)))
                                .frame(width: isHovered ? 3 : (isHovering ? 2 : 1.5), height: isHovering ? 15 * scaleY : 7)
                                .shadow(color: isHovered ? Color.accentColor.opacity(0.45) : Color.clear, radius: 4)

                            if index < count - 1 {
                                Rectangle()
                                    .fill(Color.secondary.opacity(isHovering ? 0.38 : 0.28))
                                    .frame(width: 1, height: isHovering ? 7 * (1.0 + 0.4 * factor) : 4)
                            }
                        }
                        .frame(height: isHovering ? 26 : 8, alignment: .bottom)

                        // 日期标签 (仅在鼠标悬停展开时呈现)
                        if isHovering {
                            Text(bucket.displayLabel)
                                .font(.system(size: isHovered ? 11 : 10, weight: isHovered ? .bold : .medium))
                                .foregroundStyle(isHovered ? Color.accentColor : Color.secondary)
                                .lineLimit(1)
                                .padding(.bottom, 2)
                                .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .top)))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func bucketCenter(index: Int, total: Int, width: CGFloat) -> CGFloat {
        let pad: CGFloat = 16
        let usable = width - pad * 2
        guard total > 1 else { return width / 2 }
        return pad + (CGFloat(index) + 0.5) * (usable / CGFloat(total))
    }

    private func activeBucket(for x: CGFloat, in buckets: [DateBucket], rulerWidth: CGFloat) -> DateBucket? {
        let pad: CGFloat = 16
        let usable = rulerWidth - pad * 2
        guard !buckets.isEmpty else { return nil }
        let relX = max(0, min(usable, x - pad))
        let idx = min(Int(relX / (usable / CGFloat(buckets.count))), buckets.count - 1)
        return buckets[idx]
    }

    private func clampedBubbleOffset(for x: CGFloat, rulerWidth: CGFloat) -> CGFloat {
        let center = rulerWidth / 2
        let raw = x - center
        return max(-center + 120, min(center - 120, raw))
    }
}
