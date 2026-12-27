import AppKit
import CoreImage
import Photos
import SwiftUI
import UniformTypeIdentifiers
import Vision
import VisionKit

enum SidebarLocationKind: String, CaseIterable, Identifiable {
    case photos
    case downloads
    case desktop
    case documents
    case pictures

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .photos: return "照片"
        case .downloads: return "下载"
        case .desktop: return "桌面"
        case .documents: return "文稿"
        case .pictures: return "图片"
        }
    }

    var systemIcon: String {
        switch self {
        case .photos: return "photo.stack"
        case .downloads: return "arrow.down.circle"
        case .desktop: return "menubar.dock.rectangle"
        case .documents: return "doc.text"
        case .pictures: return "photo.on.rectangle"
        }
    }

    var folderURL: URL? {
        let fm = FileManager.default
        let dir: FileManager.SearchPathDirectory
        switch self {
        case .photos: return nil
        case .downloads: dir = .downloadsDirectory
        case .desktop: dir = .desktopDirectory
        case .documents: dir = .documentDirectory
        case .pictures: dir = .picturesDirectory
        }
        return fm.urls(for: dir, in: .userDomainMask).first?.standardizedFileURL
    }
}

enum SidebarAddedEntry: Hashable, Identifiable {
    case photosLibrary
    case folder(URL)

    var id: String {
        switch self {
        case .photosLibrary: return "__photos__"
        case .folder(let url): return url.standardizedFileURL.path
        }
    }
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published var entries: [PhotoEntry] = [] {
        didSet {
            if !entries.isEmpty {
                hasReleasedEntriesForBackground = false
            }
            rebuildDisplayedGridEntries()
        }
    }
    @Published var currentIndex: Int = 0
    private var backgroundRestorableSelection: SidebarSelection = .currentFolder
    private var backgroundRestorableFolderURL: URL? = nil
    private var backgroundRestorableSubfolderURL: URL? = nil
    private var backgroundRestorableEntryURL: URL? = nil
    private var backgroundRestorableEntryID: String? = nil
    private var backgroundRestorableIndex: Int = 0
    private var captureHistoryObserverToken: NSObjectProtocol?
    private var videoExportTask: Task<Void, Never>?
    private var backgroundWasGridMode: Bool = false
    private var hasReleasedEntriesForBackground: Bool = false

    @Published var sourceCIImage: CIImage?
    @Published var renderedBaseCGImage: CGImage?
    @Published private(set) var renderedEntryID: String?
    @Published var editState = ImageEditState()
    let videoPlayer = VideoPlayerModel()

    // Apple 原生实况文本 (VisionKit) 与 OCR 状态
    @Published var isLiveTextOCREnabled: Bool = false
    @Published var isPerformingOCR: Bool = false
    @Published var liveTextAnalysis: ImageAnalysis? = nil
    @Published var ocrExtractedText: String = ""
    @Published var ocrNormalizedTextBoxes: [CGRect] = []
    private var ocrAnalysisTask: Task<Void, Never>?
    private var preAutoEnhanceAdjustments: ColorAdjustments? = nil

    // Apple 原生实况照片 (PHLivePhoto) 播放状态（仅在查看系统「照片」图库实况照片时按需加载，切走/后台即释）
    @Published var currentLivePhoto: PHLivePhoto? = nil
    @Published var isPlayingLivePhoto: Bool = false
    private var livePhotoRequestID: PHImageRequestID?
    private var livePhotoTargetEntryID: String?

    // 缩放控制（与 macOS「照片」App 左上角缩放控件对齐）
    @Published var zoomScale: CGFloat = 1.0
    @Published var fitRequestScale: CGFloat = 1.0
    @Published var fitRequestToken: Int = 0
    @Published var actualSizeRequestToken: Int = 0

    // 外观、图片浏览与编辑设置（均持久化到 UserDefaults）
    @Published var windowBackgroundStyle: WindowBackgroundStyle = WindowBackgroundStyle(fromStored: UserDefaults.standard.string(forKey: "LiteView.windowBackgroundStyle") ?? "") {
        didSet { UserDefaults.standard.set(windowBackgroundStyle.rawValue, forKey: "LiteView.windowBackgroundStyle") }
    }
    @Published var filmstripStyle: FilmstripStyle = FilmstripStyle(rawValue: UserDefaults.standard.string(forKey: "LiteView.filmstripStyle") ?? "") ?? .applePhotos {
        didSet { UserDefaults.standard.set(filmstripStyle.rawValue, forKey: "LiteView.filmstripStyle") }
    }
    @Published var canvasScrollBehavior: CanvasScrollBehavior = CanvasScrollBehavior(rawValue: UserDefaults.standard.string(forKey: "LiteView.canvasScrollBehavior") ?? "") ?? .zoom {
        didSet { UserDefaults.standard.set(canvasScrollBehavior.rawValue, forKey: "LiteView.canvasScrollBehavior") }
    }
    @Published var imageOpenZoomMode: ImageOpenZoomMode = ImageOpenZoomMode(rawValue: UserDefaults.standard.string(forKey: "LiteView.imageOpenZoomMode") ?? "") ?? .fitToWindow {
        didSet { UserDefaults.standard.set(imageOpenZoomMode.rawValue, forKey: "LiteView.imageOpenZoomMode") }
    }
    @Published var actualSizeScaleBasis: ActualSizeScaleBasis = ActualSizeScaleBasis(rawValue: UserDefaults.standard.string(forKey: "LiteView.actualSizeScaleBasis") ?? "") ?? .physicalPixel {
        didSet { UserDefaults.standard.set(actualSizeScaleBasis.rawValue, forKey: "LiteView.actualSizeScaleBasis") }
    }
    @Published var imageExportFormat: CaptureImageFormat = CaptureImageFormat(rawValue: UserDefaults.standard.string(forKey: "LiteView.imageExportFormat") ?? "") ?? .jpeg {
        didSet {
            UserDefaults.standard.set(imageExportFormat.rawValue, forKey: "LiteView.imageExportFormat")
            if isAdvancedEditMode && activeAdvancedTab == .resize { refreshOutputSpecEstimate() }
        }
    }
    @Published var imageExportQuality: Double = (UserDefaults.standard.object(forKey: "LiteView.imageExportQuality") as? Double).map { min(max($0, 0.5), 1.0) } ?? 0.92 {
        didSet {
            UserDefaults.standard.set(imageExportQuality, forKey: "LiteView.imageExportQuality")
            if isAdvancedEditMode && activeAdvancedTab == .resize { refreshOutputSpecEstimate() }
        }
    }
    @Published var swapSaveAndDoneBehavior: Bool = UserDefaults.standard.object(forKey: "LiteView.swapSaveAndDoneBehavior") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(swapSaveAndDoneBehavior, forKey: "LiteView.swapSaveAndDoneBehavior")
        }
    }

    // 视频播放偏好设置（均持久化到 UserDefaults 并同步到播放器）
    @Published var videoAutoPlay: Bool = UserDefaults.standard.object(forKey: "LiteView.video.autoPlay") as? Bool ?? true {
        didSet { UserDefaults.standard.set(videoAutoPlay, forKey: "LiteView.video.autoPlay") }
    }
    @Published var videoDefaultLooping: Bool = UserDefaults.standard.object(forKey: "LiteView.video.defaultLooping") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(videoDefaultLooping, forKey: "LiteView.video.defaultLooping")
            videoPlayer.isLooping = videoDefaultLooping
        }
    }
    @Published var videoDefaultPlaybackRate: Float = (UserDefaults.standard.object(forKey: "LiteView.video.defaultRate") as? Float) ?? 1.0 {
        didSet {
            UserDefaults.standard.set(videoDefaultPlaybackRate, forKey: "LiteView.video.defaultRate")
            videoPlayer.playbackRate = videoDefaultPlaybackRate
        }
    }
    @Published var videoDefaultMuted: Bool = UserDefaults.standard.bool(forKey: "LiteView.video.defaultMuted") {
        didSet {
            UserDefaults.standard.set(videoDefaultMuted, forKey: "LiteView.video.defaultMuted")
            videoPlayer.isMuted = videoDefaultMuted
        }
    }
    @Published var videoDefaultVolume: Float = (UserDefaults.standard.object(forKey: "LiteView.video.defaultVolume") as? Float).map { min(max($0, 0), 1) } ?? 1.0 {
        didSet {
            UserDefaults.standard.set(videoDefaultVolume, forKey: "LiteView.video.defaultVolume")
            videoPlayer.volume = videoDefaultVolume
        }
    }
    @Published var videoSeekStepSeconds: Double = (UserDefaults.standard.object(forKey: "LiteView.video.seekStepSeconds") as? Double) ?? 5.0 {
        didSet { UserDefaults.standard.set(videoSeekStepSeconds, forKey: "LiteView.video.seekStepSeconds") }
    }
    @Published var videoControlsHideDelay: Double = (UserDefaults.standard.object(forKey: "LiteView.video.controlsHideDelay") as? Double) ?? 3.2 {
        didSet { UserDefaults.standard.set(videoControlsHideDelay, forKey: "LiteView.video.controlsHideDelay") }
    }
    @Published var videoFrameCaptureAction: VideoFrameCaptureAction = VideoFrameCaptureAction(rawValue: UserDefaults.standard.string(forKey: "LiteView.video.frameCaptureAction") ?? "") ?? .openInEditor {
        didSet { UserDefaults.standard.set(videoFrameCaptureAction.rawValue, forKey: "LiteView.video.frameCaptureAction") }
    }

    // 左侧边栏与文件夹瀑布流/网格预览状态
    @Published var isMainWindowVisible: Bool = true
    @Published var isSidebarVisible: Bool = false
    @Published var isGridMode: Bool = false {
        didSet {
            guard isGridMode != oldValue else { return }
            if isGridMode {
                if !isCollageMode, let cur = currentEntry, !editState.isClean {
                    savedEditStatesByEntryID[cur.id] = editState
                }
                videoPlayer.stopAndRelease()
                clearLivePhoto()
                isInfoExpanded = false
                sourceCIImage = nil
                renderedBaseCGImage = nil
                renderedEntryID = nil
                loadingEntryID = nil
                originalUnbakedSourceCIImage = nil
                uneditedCGImageCache = nil
                uneditedCacheEntryID = nil
                ImageCacheService.shared.clearImageDecodeCacheOnly()
                LiteViewMemoryReclaimer.reclaimNow()
            } else {
                isMultiSelectMode = false
                isCollageSelectionMode = false
                isPDFSelectionMode = false
                selectedEntryOrder.removeAll()
                if !isCollageMode && !isPDFStudioMode && !entries.isEmpty {
                    let safeIdx = min(max(0, currentIndex), entries.count - 1)
                    let target = entries[safeIdx]
                    if target.mediaKind == .video {
                        if videoPlayer.currentURL?.standardizedFileURL != target.url?.standardizedFileURL {
                            selectImage(at: safeIdx, savePreviousEdit: false)
                        }
                    } else if (renderedEntryID != target.id || renderedBaseCGImage == nil) && loadingEntryID != target.id {
                        selectImage(at: safeIdx, savePreviousEdit: false)
                    }
                }
            }
        }
    }
    @Published var isTopBarPinned: Bool = UserDefaults.standard.bool(forKey: "LiteView.isTopBarPinned") {
        didSet {
            UserDefaults.standard.set(isTopBarPinned, forKey: "LiteView.isTopBarPinned")
        }
    }
    @Published var isBottomBarPinned: Bool = UserDefaults.standard.object(forKey: "LiteView.isBottomBarPinned") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isBottomBarPinned, forKey: "LiteView.isBottomBarPinned")
        }
    }
    @Published var sidebarSelection: SidebarSelection = .currentFolder {
        didSet {
            if sidebarSelection != oldValue {
                rebuildDisplayedGridEntries()
            }
        }
    }
    @Published var currentFolderURL: URL?
    @Published var sidebarAddedEntries: [SidebarAddedEntry] = []

    // 侧边栏分组折叠与显示状态
    @Published var isFavoritesCollapsed: Bool = false
    @Published var isPhotosCollapsed: Bool = false
    @Published var isAddedFoldersCollapsed: Bool = false
    @Published var isCurrentFolderCollapsed: Bool = false
    @Published var isPhotosSidebarVisible: Bool = true {
        didSet {
            UserDefaults.standard.set(isPhotosSidebarVisible, forKey: photosVisibleDefaultsKey)
        }
    }

    private let addedFoldersDefaultsKey = "LiteView.addedFoldersPaths"
    private let addedLocationsDefaultsKey = "LiteView.addedLocationEntries"
    private let initializedDefaultsKey = "LiteView.hasInitializedDefaultFolders"
    private let initializedPhotosEntryKey = "LiteView.hasInitializedPhotosLocation"
    private let photosVisibleDefaultsKey = "LiteView.isPhotosSidebarVisible"
    private var colorPanelBridge: SystemColorPanelBridge?

    private static var defaultAddedLocationEntries: [SidebarAddedEntry] {
        let fm = FileManager.default
        var list: [SidebarAddedEntry] = []
        for loc in [SidebarLocationKind.downloads, .desktop, .documents, .pictures] {
            if let url = loc.folderURL, fm.fileExists(atPath: url.path) {
                list.append(.folder(url))
            }
        }
        return list
    }

    func isSidebarLocationEnabled(_ loc: SidebarLocationKind) -> Bool {
        switch loc {
        case .photos:
            return isPhotosSidebarVisible
        default:
            guard let target = loc.folderURL?.standardizedFileURL else { return false }
            return sidebarAddedEntries.contains {
                if case .folder(let url) = $0 { return url.standardizedFileURL == target }
                return false
            }
        }
    }

    func setSidebarLocation(_ loc: SidebarLocationKind, enabled: Bool) {
        if enabled {
            guard !isSidebarLocationEnabled(loc) else { return }
            switch loc {
            case .photos:
                isPhotosSidebarVisible = true
            default:
                guard let url = loc.folderURL, FileManager.default.fileExists(atPath: url.path) else { return }
                sidebarAddedEntries.append(.folder(url))
                saveAddedEntries()
            }
        } else {
            switch loc {
            case .photos:
                isPhotosSidebarVisible = false
            default:
                guard let target = loc.folderURL?.standardizedFileURL else { return }
                sidebarAddedEntries.removeAll {
                    if case .folder(let url) = $0 { return url.standardizedFileURL == target }
                    return false
                }
                saveAddedEntries()
            }
        }
    }

    var hasAllDefaultAddedFolders: Bool {
        SidebarLocationKind.allCases.allSatisfy { loc in
            if loc == .photos {
                return isPhotosSidebarVisible
            }
            guard let url = loc.folderURL, FileManager.default.fileExists(atPath: url.path) else {
                return true
            }
            return isSidebarLocationEnabled(loc)
        }
    }

    /// 统一规范化文件夹路径（解析软链接、去除末尾斜杠、大小写无关），彻底避免已添加文件夹匹配失败而弹出「当前文件夹」
    static func normalizedFolderPath(_ url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        let trimmed = resolved.count > 1 && resolved.hasSuffix("/") ? String(resolved.dropLast()) : resolved
        return trimmed.lowercased()
    }

    private func matchingAddedFolderURL(for folderURL: URL) -> URL? {
        let targetKey = Self.normalizedFolderPath(folderURL)
        for entry in sidebarAddedEntries {
            if case .folder(let addedURL) = entry,
               Self.normalizedFolderPath(addedURL) == targetKey {
                return addedURL.standardizedFileURL
            }
        }
        return nil
    }

    var activeMediaFolderURL: URL? {
        if sidebarSelection == .photosLibrary || sidebarSelection == .captureHistory || sidebarSelection == .favorites {
            return nil
        }
        if case .folder(let selectedURL) = sidebarSelection {
            return selectedURL.standardizedFileURL
        }
        if currentEntry?.phAssetLocalIdentifier != nil {
            return nil
        }
        return (currentFolderURL ?? currentEntry?.url?.deletingLastPathComponent())?.standardizedFileURL
    }

    var isSidebarPhotosHighlighted: Bool {
        sidebarSelection == .photosLibrary || (sidebarSelection != .favorites && sidebarSelection != .captureHistory && currentEntry?.phAssetLocalIdentifier != nil)
    }

    func isSidebarAddedFolderHighlighted(_ folderURL: URL) -> Bool {
        guard sidebarSelection != .favorites, sidebarSelection != .captureHistory, !isSidebarPhotosHighlighted, let activeFolder = activeMediaFolderURL else {
            return false
        }
        return Self.normalizedFolderPath(activeFolder) == Self.normalizedFolderPath(folderURL)
    }

    var unaddedCurrentFolderURL: URL? {
        guard sidebarSelection != .favorites, sidebarSelection != .captureHistory, !isSidebarPhotosHighlighted, let activeFolder = activeMediaFolderURL else {
            return nil
        }
        if isURLInCaptureHistory(activeFolder) {
            return nil
        }
        return matchingAddedFolderURL(for: activeFolder) == nil ? activeFolder : nil
    }

    /// 从悬浮菜单/快速预览/钉图打开截图或录屏时，强制保持边栏收起且不记住展开态
    func collapseSidebarForFloatingOpen() {
        wasSidebarVisibleBeforeAnnotation = false
        wasSidebarVisibleBeforeAdvancedEdit = false
        wasSidebarVisibleBeforeVideoEdit = false
        if isSidebarVisible {
            isSidebarVisible = false
        }
    }

    // MARK: - 捕获历史记录子文件夹识别与归属判断

    var captureHistoryRootFolders: [URL] {
        let prefs = CapturePreferences.shared
        var roots: [URL] = [prefs.exportDirectoryURL.standardizedFileURL]
        var seen = Set<String>([Self.normalizedFolderPath(prefs.exportDirectoryURL)])
        for path in prefs.captureHistorySourceFolderPaths {
            let u = URL(fileURLWithPath: path).standardizedFileURL
            let k = Self.normalizedFolderPath(u)
            if seen.insert(k).inserted {
                roots.append(u)
            }
        }
        return roots
    }

    func isURLInCaptureHistory(_ url: URL) -> Bool {
        let targetKey = Self.normalizedFolderPath(url)
        for root in captureHistoryRootFolders {
            let rootKey = Self.normalizedFolderPath(root)
            if targetKey == rootKey || targetKey.hasPrefix(rootKey + "/") {
                return true
            }
        }
        return false
    }

    func captureHistorySubfolder(containing fileOrFolderURL: URL) -> URL? {
        let targetKey = Self.normalizedFolderPath(fileOrFolderURL)
        for sub in captureHistorySubfolders {
            let subKey = Self.normalizedFolderPath(sub)
            if targetKey == subKey || targetKey.hasPrefix(subKey + "/") {
                return sub
            }
        }
        return nil
    }

    /// 当前在捕获历史记录下拉目录中应当高亮的子文件夹（当打开单张截图/录屏或点选了具体子目录时返回对应子目录）
    var activeCaptureHistoryHighlightedSubfolderURL: URL? {
        guard sidebarSelection == .captureHistory else { return nil }
        if !isGridMode, let fileURL = currentEntry?.url, let matched = captureHistorySubfolder(containing: fileURL) {
            return matched
        }
        if let selectedSub = selectedCaptureHistorySubfolderURL {
            return selectedSub
        }
        if !isGridMode, let curFolder = currentFolderURL, let matched = captureHistorySubfolder(containing: curFolder) {
            return matched
        }
        return nil
    }

    /// 顶层「捕获历史记录」行是否高亮：
    /// - 下拉目录收起时：只要处于捕获历史记录（含单文件属于捕获历史记录）就高亮顶层「捕获历史记录」；
    /// - 下拉目录展开时：仅当未命中具体子文件夹（如正在查看「捕获历史记录」全部预览网格）时高亮顶层，否则准确高亮具体子文件夹。
    var isCaptureHistoryParentRowHighlighted: Bool {
        guard sidebarSelection == .captureHistory else { return false }
        if !isCaptureHistoryExpanded {
            return true
        }
        return activeCaptureHistoryHighlightedSubfolderURL == nil
    }

    func isCaptureHistorySubfolderHighlighted(_ subfolderURL: URL) -> Bool {
        guard sidebarSelection == .captureHistory, isCaptureHistoryExpanded,
              let activeSub = activeCaptureHistoryHighlightedSubfolderURL else {
            return false
        }
        return Self.normalizedFolderPath(activeSub) == Self.normalizedFolderPath(subfolderURL)
    }

    func captureHistoryCount(forSubfolder subfolderURL: URL) -> Int? {
        guard !captureHistoryRawEntries.isEmpty else { return nil }
        let subKey = Self.normalizedFolderPath(subfolderURL)
        let count = captureHistoryRawEntries.filter { entry in
            guard let u = entry.url else { return false }
            let k = Self.normalizedFolderPath(u)
            return k == subKey || k.hasPrefix(subKey + "/")
        }.count
        return count > 0 ? count : nil
    }

    func refreshCaptureHistorySubfolders() {
        let fm = FileManager.default
        var found: [URL] = []
        var seen = Set<String>()

        for root in captureHistoryRootFolders {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { continue }
            guard let subdirs = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for sub in subdirs {
                var subIsDir: ObjCBool = false
                guard fm.fileExists(atPath: sub.path, isDirectory: &subIsDir), subIsDir.boolValue else { continue }
                let std = sub.standardizedFileURL
                let key = Self.normalizedFolderPath(std)
                if seen.insert(key).inserted {
                    found.append(std)
                }
            }
        }

        // 按文件夹名倒序排列（如 2026-11、2026-10 自然最新月份在上）
        found.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
        if found != captureHistorySubfolders {
            captureHistorySubfolders = found
        }
    }

    // 瀑布流 / 网格视图顶部控制栏状态
    @Published var gridItemSize: CGFloat = (UserDefaults.standard.object(forKey: "LiteView.gridItemSize") as? CGFloat).map { min(max($0, 100), 320) } ?? 100 {
        didSet { UserDefaults.standard.set(gridItemSize, forKey: "LiteView.gridItemSize") }
    }
    @Published var gridAspectMode: GalleryAspectMode = GalleryAspectMode(rawValue: UserDefaults.standard.string(forKey: "LiteView.gridAspectMode") ?? "") ?? .originalApple {
        didSet { UserDefaults.standard.set(gridAspectMode.rawValue, forKey: "LiteView.gridAspectMode") }
    }
    @Published var gridSortOrder: GallerySortOrder = GallerySortOrder(rawValue: UserDefaults.standard.string(forKey: "LiteView.gridSortOrder") ?? "") ?? .dateDesc {
        didSet {
            UserDefaults.standard.set(gridSortOrder.rawValue, forKey: "LiteView.gridSortOrder")
            rebuildDisplayedGridEntries()
        }
    }
    @Published var gridLayoutDirection: GalleryLayoutDirection = GalleryLayoutDirection(rawValue: UserDefaults.standard.string(forKey: "LiteView.gridLayoutDirection") ?? "") ?? .bottomToTop {
        didSet {
            UserDefaults.standard.set(gridLayoutDirection.rawValue, forKey: "LiteView.gridLayoutDirection")
            rebuildDisplayedGridEntries()
        }
    }
    @Published private(set) var cachedDisplayedGridEntries: [PhotoEntry] = []
    @Published private(set) var cachedGridDateSummary: String = "0 张照片"
    @Published var gridSelectedEntryID: String? = nil
    var gridScrollOffsets: [String: CGFloat] = [:]
    var pendingGridScrollToBottomKey: String? = nil
    @Published var isMultiSelectMode: Bool = false
    @Published var selectedEntryIDs: Set<String> = []
    @Published var selectedEntryOrder: [String] = []
    @Published var isCollageSelectionMode: Bool = false
    @Published var isPDFSelectionMode: Bool = false

    // 统一内置多文件夹选图浮层模式（拼图插图 / 标注插入图片，与高级 PDF 插图页 100% 一致）
    enum InAppImagePickerMode: Identifiable {
        case collageAddImages
        case annotationInsertImage

        var id: String {
            switch self {
            case .collageAddImages: return "collageAddImages"
            case .annotationInsertImage: return "annotationInsertImage"
            }
        }
    }
    @Published var activeInAppImagePickerMode: InAppImagePickerMode? = nil

    // 拼图模式状态（建立在高级编辑之上，高级编辑全部功能作用于拼图画布）
    @Published var isCollageMode: Bool = false
    @Published var collageItems: [CollageImageItem] = []
    @Published var selectedCollageImageID: UUID? = nil
    @Published var isCollageSnapEnabled: Bool = true
    @Published var activeCollageTemplate: CollageLayoutTemplate? = .autoCompact
    @Published var collageCanvasSize: CGSize = .zero
    private var collageRenderRevision: Int = 0
    private var wasInGridBeforeCollage: Bool = false
    private var preCollageCurrentIndex: Int = 0

    // 多页 PDF 高级排版与编辑模式状态
    @Published var isPDFStudioMode: Bool = false
    @Published var pdfStudioState: PDFStudioState? = nil
    private var wasSidebarVisibleBeforePDFStudio: Bool = false
    private var wasInGridBeforePDFStudio: Bool = false

    // 顶部居中名称栏点击原位展开详情卡片状态
    @Published var isInfoExpanded: Bool = false

    // 截屏历史记录状态与筛选器
    @Published var captureHistoryFilter: CaptureHistoryFilter = .all
    @Published private(set) var captureHistoryRawEntries: [PhotoEntry] = []
    @Published var isCaptureHistoryExpanded: Bool = UserDefaults.standard.bool(forKey: "LiteView.captureHistory.isExpanded") {
        didSet { UserDefaults.standard.set(isCaptureHistoryExpanded, forKey: "LiteView.captureHistory.isExpanded") }
    }
    @Published private(set) var captureHistorySubfolders: [URL] = []
    @Published var selectedCaptureHistorySubfolderURL: URL? = nil
    @Published var isCaptureHistoryGroupedByMonth: Bool = UserDefaults.standard.bool(forKey: "LiteView.captureHistory.groupedByMonth") {
        didSet { UserDefaults.standard.set(isCaptureHistoryGroupedByMonth, forKey: "LiteView.captureHistory.groupedByMonth") }
    }

    // 顶部右侧按钮视觉反馈、标注模式与高级编辑页面状态
    private static let favoriteIDsDefaultsKey = "LiteView.favoriteIDs"
    @Published var favoriteIDs: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "LiteView.favoriteIDs") ?? []) {
        didSet {
            UserDefaults.standard.set(Array(favoriteIDs), forKey: Self.favoriteIDsDefaultsKey)
            if sidebarSelection == .favorites {
                rebuildDisplayedGridEntries()
            }
        }
    }
    @Published var isEditButtonHighlighted: Bool = false
    @Published var isAnnotationMode: Bool = false
    @Published var isAdvancedEditMode: Bool = false
    @Published var isVideoEditMode: Bool = false {
        didSet {
            if !isVideoEditMode && isVideoEditorStageExpanded {
                isVideoEditorStageExpanded = false
            }
        }
    }
    @Published var isVideoEditorStageExpanded: Bool = false
    @Published var videoEditorState: VideoEditorState? = nil
    @Published var activeAdvancedTab: AdvancedEditTab = .adjust
    @Published var isComparingOriginal: Bool = false
    @Published var filterThumbnails: [PhotoFilterPreset: CGImage] = [:]
    @Published var lightScrubStrip: [CGImage] = []
    @Published var colorScrubStrip: [CGImage] = []
    @Published var bwScrubStrip: [CGImage] = []
    @Published var histogramData: HistogramData? = nil
    @Published var activeSamplerMode: CanvasSamplerMode? = nil
    @Published var selectedCurveChannel: AdjustChannel = .rgb
    @Published var selectedLevelsChannel: AdjustChannel = .rgb
    @Published var selectedSelectiveColorTarget: SelectiveColorTarget = .red
    @Published var isCropAspectPortrait: Bool = false
    @Published var activeAnnotationTool: AnnotationTool = .arrow
    @Published var activeLineGroupTool: AnnotationTool = .arrow
    @Published var activeShapeGroupTool: AnnotationTool = .rectangle
    @Published var activeBrushGroupTool: AnnotationTool = .pen
    @Published var annotationColor: RGBAColor = RGBAColor.defaultBlue
    @Published var annotationLineWidthRatio: CGFloat = 0.0055
    @Published var annotationLineStyle: AnnotationLineStyle = .solid
    @Published var annotationFillShape: Bool = false
    @Published var annotationOpacity: CGFloat = 1.0
    @Published var rectangleCornerRadiusRatio: CGFloat = 0.0
    @Published var watermarkText: String = "Plane"
    @Published var watermarkStyle: WatermarkStyle = .tiled
    @Published var watermarkFontName: String = "PingFang SC"
    @Published var watermarkSizeRatio: CGFloat = 0.036
    @Published var watermarkRotationDegrees: Double = -28.0
    @Published var watermarkOpacity: CGFloat = 0.35
    @Published var watermarkDensity: CGFloat = 1.0
    @Published var spotlightDarkness: CGFloat = 0.58
    @Published var spotlightCornerRadiusRatio: CGFloat = 0.08
    @Published var isRemovingBackground: Bool = false
    @Published var textFontName: String = "PingFang SC"
    @Published var textFontSize: CGFloat = 24
    @Published var textIsBold: Bool = false
    @Published var textIsItalic: Bool = false
    @Published var mosaicStyle: MosaicStyle = .pixellate
    @Published var mosaicPixelScaleRatio: CGFloat = 0.024
    @Published var isPenEraserActive: Bool = false
    @Published var eraserMode: EraserMode = .pixel
    @Published var eraserWidthRatio: CGFloat = 0.009
    @Published var selectedAnnotationID: UUID? = nil {
        didSet {
            if colorPanelBridge != nil, NSColorPanel.shared.isVisible {
                NSColorPanel.shared.color = (selectedAnnotation?.color ?? annotationColor).nsColor
            }
        }
    }

    // 序号标注状态（支持 4 种常用样式，默认空心圆序号；点击自增及单独选号）
    @Published var activeStepStyle: StepNumberStyle = .outlinedCircle
    @Published var nextStepNumber: Int = 1
    @Published var pendingManualStepNumber: Int? = nil
    @Published var stepNumberFontName: String = "PingFang SC"
    @Published var stepNumberSizeRatio: CGFloat = 0.024

    // 第 5 标签页「规格」（像素放大/超分/文件体积压缩预估）
    @Published var estimatedOutputByteCount: Int? = nil
    @Published var estimatedOutputPixelSize: CGSize = .zero
    @Published var estimatedOutputFormatLabel: String = ""
    @Published var isEstimatingOutputSpec: Bool = false
    private var specEstimateTask: Task<Void, Never>?
    private var specEstimateRevision: UInt64 = 0

    static let availableSystemFonts: [String] = {
        let priority = ["PingFang SC", "SF Pro", "Helvetica Neue", "Hiragino Sans", "Songti SC", "Kaiti SC", "Menlo", "Times New Roman", "Georgia"]
        let all = NSFontManager.shared.availableFontFamilies
        let existingPriority = priority.filter { all.contains($0) }
        let rest = all.filter { !existingPriority.contains($0) && !$0.hasPrefix(".") }.sorted()
        return existingPriority + rest
    }()

    static let commonFontSizes: [CGFloat] = [12, 14, 16, 18, 20, 24, 28, 32, 36, 48, 64, 72]

    // 文字标注内联编辑与富文本局部样式状态
    @Published var editingTextNormalizedOrigin: CGPoint? = nil
    @Published var editingTextContent: String = ""
    @Published var editingTextSpans: [TextStyleSpan] = []
    @Published var editingTextExistingID: UUID? = nil
    @Published var activeTextSelectionRange: NSRange = NSRange(location: 0, length: 0)

    // 裁剪子状态
    @Published var draftCropRect: CGRect = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84)
    @Published var cropAspectPreset: CropAspectPreset = .free

    struct EditUndoSnapshot {
        let state: ImageEditState
        let preAutoEnhance: ColorAdjustments?
        let sourceCIImage: CIImage?
        let hasBakedSpec: Bool
        let bakedFormatExtension: String?
        let collageItems: [CollageImageItem]?
        let collageCanvasSize: CGSize?
        let activeCollageTemplate: CollageLayoutTemplate?
    }

    // 撤销 / 前进栈与按图片 ID 暂存的编辑状态
    @Published private(set) var undoStack: [EditUndoSnapshot] = []
    @Published private(set) var redoStack: [EditUndoSnapshot] = []
    @Published private(set) var hasBakedSpecApplied: Bool = false
    @Published private(set) var bakedFormatExtension: String? = nil
    private var originalUnbakedSourceCIImage: CIImage? = nil
    private var backgroundSourceBeforeRemoval: CIImage? = nil
    private var cachedRemovedBG: (source: CIImage, allowAutoCrop: Bool, cutout: CIImage)? = nil
    private var savedEditStatesByEntryID: [String: ImageEditState] = [:]
    private var sessionBaselineEditStates: [String: ImageEditState] = [:]
    private var loadedAdjustAssetsEntryID: String?
    private var loadedFilterAssetsEntryID: String?
    private var metadataHydrationTask: Task<Void, Never>?
    private var photosLibraryRequestID: Int = 0
    @Published private(set) var loadingEntryID: String? = nil
    private var allPhotosLibraryEntries: [PhotoEntry] = []
    private let photosInitialBatchSize: Int = 180
    private let photosIncrementalBatchSize: Int = 200
    @Published private(set) var photosVisibleBatchCount: Int = 180
    @Published private(set) var isLoadingMoreOlderPhotos: Bool = false

    var totalPhotosLibraryCount: Int {
        sidebarSelection == .photosLibrary ? max(allPhotosLibraryEntries.count, entries.count) : entries.count
    }

    var hasMoreOlderPhotos: Bool {
        sidebarSelection == .photosLibrary && photosVisibleBatchCount < allPhotosLibraryEntries.count
    }
    private var wasSidebarVisibleBeforeAnnotation: Bool = false
    private var wasSidebarVisibleBeforeAdvancedEdit: Bool = false
    private var wasSidebarVisibleBeforeVideoEdit: Bool = false
    private var pendingContinuousUndoState: EditUndoSnapshot?
    private var uneditedCGImageCache: CGImage?
    private var uneditedCacheEntryID: String?

    var isCurrentImageDirty: Bool {
        !editState.isClean || hasBakedSpecApplied
    }

    var hasUnsavedEditsForWindowClose: Bool {
        if isCollageMode && !collageItems.isEmpty {
            return true
        }
        if isPDFStudioMode && (pdfStudioState?.hasUnsavedChanges == true) {
            return true
        }
        if isVideoEditMode && (videoEditorState?.hasUnsavedChanges == true) {
            return true
        }
        if (isAnnotationMode || isAdvancedEditMode) && (!editState.isClean || hasBakedSpecApplied) {
            return true
        }
        return false
    }

    var isCurrentVideo: Bool {
        if isCollageMode { return false }
        return currentEntry?.mediaKind == .video
    }

    var isCanvasAnnotationInteractive: Bool {
        !isCurrentVideo && (isAnnotationMode || (isAdvancedEditMode && (activeAdvancedTab == .markup || activeAdvancedTab == .crop)))
    }

    var effectiveCanvasTool: AnnotationTool {
        if isAdvancedEditMode && activeAdvancedTab == .crop {
            return .crop
        }
        return activeAnnotationTool
    }

    var displayedCanvasCGImage: CGImage? {
        if isComparingOriginal {
            if uneditedCacheEntryID == currentEntry?.id, let cached = uneditedCGImageCache {
                return cached
            }
            if let source = originalUnbakedSourceCIImage ?? sourceCIImage,
               let rawCG = ImagePipelineRenderer.shared.createCGImage(from: source) {
                uneditedCGImageCache = rawCG
                uneditedCacheEntryID = currentEntry?.id
                return rawCG
            }
        }
        return renderedBaseCGImage
    }

    @Published var statusToast: String?

    private var toastTask: Task<Void, Never>?

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var hasImage: Bool { sourceCIImage != nil }
    var hasMedia: Bool { sourceCIImage != nil || isCurrentVideo }

    var currentEntry: PhotoEntry? {
        guard currentIndex >= 0, currentIndex < entries.count else { return nil }
        return entries[currentIndex]
    }

    var currentTitle: String {
        currentEntry?.title ?? "Plane"
    }

    var currentSubtitle: String {
        currentEntry?.dateString ?? ""
    }

    var currentFolderDisplayName: String {
        switch sidebarSelection {
        case .favorites:
            return "个人收藏"
        case .photosLibrary:
            return "照片"
        case .captureHistory:
            if let sub = selectedCaptureHistorySubfolderURL {
                return "捕获历史记录 · \(sub.lastPathComponent)"
            }
            return "捕获历史记录"
        case .currentFolder, .folder:
            return currentFolderURL?.lastPathComponent ?? "内置演示相册"
        }
    }

    var currentGridCollectionKey: String {
        // 切换「正方形 / 原图比例」仅改变格内裁切形态，外层格位与行高完全一致，不纳入 collectionKey 以避免重建 ScrollView 导致界面跳动或错位
        let layoutSuffix = "|\(gridSortOrder.rawValue)|\(gridLayoutDirection.rawValue)"
        switch sidebarSelection {
        case .favorites:
            return "favorites" + layoutSuffix
        case .photosLibrary:
            return "photosLibrary" + layoutSuffix
        case .captureHistory:
            let subKey = selectedCaptureHistorySubfolderURL.map { Self.normalizedFolderPath($0) } ?? "all"
            return "captureHistory:\(subKey)|\(captureHistoryFilter.rawValue)" + layoutSuffix + "|\(isCaptureHistoryGroupedByMonth)"
        case .currentFolder, .folder:
            let path = currentFolderURL?.path ?? "demo"
            return "folder:\(path)" + layoutSuffix
        }
    }

    var currentFolderDateSummary: String {
        cachedGridDateSummary
    }

    var displayedGridEntries: [PhotoEntry] {
        cachedDisplayedGridEntries
    }

    private func sortEntriesByActiveOrder(_ list: [PhotoEntry]) -> [PhotoEntry] {
        switch gridSortOrder {
        case .nameAsc:
            return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .nameDesc:
            return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedDescending }
        case .dateDesc:
            return list.sorted { $0.captureDate > $1.captureDate }
        case .dateAsc:
            return list.sorted { $0.captureDate < $1.captureDate }
        case .sizeDesc:
            return list.sorted { $0.fileSizeBytes > $1.fileSizeBytes }
        }
    }

    private var isSyncingPhotosBatchEntries: Bool = false

    private func rebuildDisplayedGridEntries() {
        let sorted: [PhotoEntry]
        switch sidebarSelection {
        case .favorites:
            let base = entries.filter { favoriteIDs.contains($0.id) }
            sorted = sortEntriesByActiveOrder(base)
        case .photosLibrary:
            if !allPhotosLibraryEntries.isEmpty {
                let sortedAll = sortEntriesByActiveOrder(allPhotosLibraryEntries)
                let sliceCount = min(sortedAll.count, max(photosInitialBatchSize, photosVisibleBatchCount))
                let slice = Array(sortedAll.prefix(sliceCount))
                sorted = slice
                if !isSyncingPhotosBatchEntries && entries != slice {
                    isSyncingPhotosBatchEntries = true
                    entries = slice
                    isSyncingPhotosBatchEntries = false
                }
            } else {
                sorted = sortEntriesByActiveOrder(entries)
            }
        case .currentFolder, .folder, .captureHistory:
            sorted = sortEntriesByActiveOrder(entries)
        }

        let directional: [PhotoEntry] = (gridLayoutDirection == .bottomToTop)
            ? Array(sorted.reversed())
            : sorted
        cachedDisplayedGridEntries = directional

        if directional.isEmpty {
            cachedGridDateSummary = "0 项"
        } else {
            let hasVideos = directional.contains { $0.mediaKind == .video }
                || (sidebarSelection == .photosLibrary && allPhotosLibraryEntries.contains { $0.mediaKind == .video })
            let unitLabel = hasVideos ? "项" : "张照片"
            let totalCount = (sidebarSelection == .photosLibrary && allPhotosLibraryEntries.count > directional.count)
                ? allPhotosLibraryEntries.count
                : directional.count
            let countLabel = (sidebarSelection == .photosLibrary && allPhotosLibraryEntries.count > directional.count)
                ? "已载入 \(directional.count) / \(totalCount) \(unitLabel)"
                : "\(totalCount) \(unitLabel)"
            let dates = directional.map(\.captureDate).filter { $0 > Date.distantPast }.sorted()
            if let first = dates.first, let last = dates.last {
                let df = DateFormatter()
                df.locale = Locale(identifier: "zh_CN")
                df.dateFormat = "yyyy年M月d日"
                let s1 = df.string(from: first)
                let s2 = df.string(from: last)
                cachedGridDateSummary = (s1 == s2)
                    ? "\(s1)  ·  \(countLabel)"
                    : "\(s1) - \(s2)  ·  \(countLabel)"
            } else {
                cachedGridDateSummary = countLabel
            }
        }
    }

    var favoriteCount: Int {
        entries.filter { favoriteIDs.contains($0.id) }.count
    }

    var isCurrentFavorite: Bool {
        guard let id = currentEntry?.id else { return false }
        return favoriteIDs.contains(id)
    }

    /// 显式缩放请求标记，用于彻底解决按钮点击或滑块外部输入被画布异步回声抑制误杀导致不生效的根本问题
    @Published var zoomExplicitRequestToken: UInt64 = 0
    /// 用户是否正在拖拽缩放滑块，用于阻断画布反向写入死循环
    @Published var isUserDraggingZoomSlider: Bool = false

    /// 归一化缩放滑块值 (基于平滑对数 Logarithmic 映射，最大缩放上限为 600% / 6.0)
    var normalizedZoomSlider: Double {
        get {
            let base = max(fitRequestScale, 0.04)
            let minScale: CGFloat = max(0.04, min(base * 0.4, 0.2))
            let maxScale: CGFloat = 6.0
            let s = max(minScale, min(zoomScale, maxScale))
            let minLog = log(Double(minScale))
            let maxLog = log(Double(maxScale))
            guard maxLog > minLog else { return 0.5 }
            let fraction = (log(Double(s)) - minLog) / (maxLog - minLog)
            return min(max(fraction, 0.0), 1.0)
        }
        set {
            let base = max(fitRequestScale, 0.04)
            let minScale: CGFloat = max(0.04, min(base * 0.4, 0.2))
            let maxScale: CGFloat = 6.0
            let minLog = log(Double(minScale))
            let maxLog = log(Double(maxScale))
            let val = min(max(newValue, 0.0), 1.0)
            let target = exp(minLog + val * (maxLog - minLog))
            zoomScale = CGFloat(target)
            zoomExplicitRequestToken &+= 1
        }
    }

    init(deferInitialMedia: Bool = false) {
        loadSavedAddedEntries()
        refreshCaptureHistorySubfolders()
        videoPlayer.isLooping = videoDefaultLooping
        videoPlayer.playbackRate = videoDefaultPlaybackRate
        videoPlayer.isMuted = videoDefaultMuted
        videoPlayer.volume = videoDefaultVolume

        currentFolderURL = nil
        sidebarSelection = .currentFolder
        if deferInitialMedia {
            isMainWindowVisible = false
            hasReleasedEntriesForBackground = true
            entries = []
        } else {
            entries = ImageCacheService.shared.makeDemoEntries()
            selectImage(at: 0, deferPreload: true)
        }

        captureHistoryObserverToken = NotificationCenter.default.addObserver(forName: Notification.Name("LiteViewCaptureHistorySourcesChanged"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isMainWindowVisible else { return }
                self.refreshCaptureHistorySubfolders()
                if self.sidebarSelection == .captureHistory {
                    self.loadCaptureHistory(selectInitial: false)
                }
            }
        }
    }

    deinit {
        if let token = captureHistoryObserverToken {
            NotificationCenter.default.removeObserver(token)
        }
        videoExportTask?.cancel()
    }

    // MARK: - Added Folders & Locations

    private static func deduplicatedAddedEntries(_ entries: [SidebarAddedEntry]) -> [SidebarAddedEntry] {
        var seenKeys = Set<String>()
        var result: [SidebarAddedEntry] = []
        for item in entries {
            let key: String
            switch item {
            case .photosLibrary:
                key = "__photos__"
            case .folder(let url):
                key = url.standardizedFileURL.path.lowercased()
            }
            if seenKeys.insert(key).inserted {
                result.append(item)
            }
        }
        return result
    }

    private func loadSavedAddedEntries() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: photosVisibleDefaultsKey) != nil {
            isPhotosSidebarVisible = defaults.bool(forKey: photosVisibleDefaultsKey)
        } else {
            isPhotosSidebarVisible = true
        }

        if let tokens = defaults.stringArray(forKey: addedLocationsDefaultsKey) {
            if defaults.object(forKey: photosVisibleDefaultsKey) == nil {
                isPhotosSidebarVisible = tokens.contains("__photos__")
            }
            let parsed = tokens.compactMap { token -> SidebarAddedEntry? in
                if token == "__photos__" {
                    return nil
                }
                let url = URL(fileURLWithPath: token).standardizedFileURL
                return FileManager.default.fileExists(atPath: url.path) ? .folder(url) : nil
            }
            sidebarAddedEntries = Self.deduplicatedAddedEntries(parsed)
            return
        }

        if !defaults.bool(forKey: initializedDefaultsKey) {
            isPhotosSidebarVisible = true
            sidebarAddedEntries = Self.defaultAddedLocationEntries
            saveAddedEntries()
            defaults.set(true, forKey: initializedDefaultsKey)
            defaults.set(true, forKey: initializedPhotosEntryKey)
            return
        }

        let paths = defaults.stringArray(forKey: addedFoldersDefaultsKey) ?? []
        var loaded: [SidebarAddedEntry] = []
        if !defaults.bool(forKey: initializedPhotosEntryKey) {
            isPhotosSidebarVisible = true
            defaults.set(true, forKey: initializedPhotosEntryKey)
        }
        for path in paths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) {
                loaded.append(.folder(url))
            }
        }
        sidebarAddedEntries = Self.deduplicatedAddedEntries(loaded)
        saveAddedEntries()
    }

    func restoreDefaultAddedFolders() {
        isPhotosSidebarVisible = true
        var merged = sidebarAddedEntries.filter {
            if case .photosLibrary = $0 { return false }
            return true
        }
        for defEntry in Self.defaultAddedLocationEntries where !merged.contains(defEntry) {
            merged.append(defEntry)
        }
        sidebarAddedEntries = merged
        saveAddedEntries()
        UserDefaults.standard.set(true, forKey: initializedDefaultsKey)
        UserDefaults.standard.set(true, forKey: initializedPhotosEntryKey)
        showToast("已恢复默认侧栏位置")
    }

    private func saveAddedEntries() {
        let defaults = UserDefaults.standard
        defaults.set(sidebarAddedEntries.map(\.id), forKey: addedLocationsDefaultsKey)
        let folderPaths: [String] = sidebarAddedEntries.compactMap {
            if case .folder(let url) = $0 { return url.path }
            return nil
        }
        defaults.set(folderPaths, forKey: addedFoldersDefaultsKey)
    }

    func addFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加文件夹"
        panel.message = "选择要添加到侧边栏的文件夹"

        let handleResult: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, !panel.urls.isEmpty else { return }
            Task { @MainActor in
                var lastAdded: URL?
                for url in panel.urls {
                    let std = url.standardizedFileURL
                    let entry = SidebarAddedEntry.folder(std)
                    if !self.sidebarAddedEntries.contains(entry) {
                        self.sidebarAddedEntries.append(entry)
                    }
                    lastAdded = std
                }
                self.saveAddedEntries()
                if let lastAdded {
                    self.openFolderFromSidebar(lastAdded)
                }
            }
        }

        if let window = AppWindowRegistry.shared.window(for: self) ?? NSApp.keyWindow ?? NSApp.windows.first {
            panel.beginSheetModal(for: window, completionHandler: handleResult)
        } else {
            let res = panel.runModal()
            handleResult(res)
        }
    }

    func removeAddedEntry(_ entry: SidebarAddedEntry) {
        sidebarAddedEntries.removeAll { $0 == entry }
        saveAddedEntries()
    }

    func moveAddedEntry(_ entry: SidebarAddedEntry, offset: Int) {
        guard let idx = sidebarAddedEntries.firstIndex(of: entry) else { return }
        let target = idx + offset
        guard target >= 0, target < sidebarAddedEntries.count else { return }
        sidebarAddedEntries.swapAt(idx, target)
        saveAddedEntries()
    }

    func moveAddedEntryToTop(_ entry: SidebarAddedEntry) {
        guard let idx = sidebarAddedEntries.firstIndex(of: entry), idx > 0 else { return }
        let item = sidebarAddedEntries.remove(at: idx)
        sidebarAddedEntries.insert(item, at: 0)
        saveAddedEntries()
    }

    func moveAddedEntryToBottom(_ entry: SidebarAddedEntry) {
        guard let idx = sidebarAddedEntries.firstIndex(of: entry), idx < sidebarAddedEntries.count - 1 else { return }
        let item = sidebarAddedEntries.remove(at: idx)
        sidebarAddedEntries.append(item)
        saveAddedEntries()
    }

    /// 在替换或清空当前媒体列表前清理编辑态并暂存上一张图片的已改状态
    private func resetSessionBeforeReplacingCollection() {
        commitInlineTextIfNeeded()
        if let prev = currentEntry {
            savedEditStatesByEntryID[prev.id] = editState.isClean ? nil : editState
        }
        clearLiveTextOCR()
        clearLivePhoto()
        colorPanelBridge?.detach()
        specEstimateTask?.cancel()
        specEstimateRevision &+= 1
        estimatedOutputByteCount = nil
        estimatedOutputPixelSize = .zero
        estimatedOutputFormatLabel = ""
        pendingContinuousUndoState = nil
        pendingManualStepNumber = nil
        selectedAnnotationID = nil
        activeSamplerMode = nil
        isComparingOriginal = false
        isPenEraserActive = false
        isInfoExpanded = false
        selectedEntryIDs.removeAll()
        selectedEntryOrder.removeAll()
        isMultiSelectMode = false
        isCollageSelectionMode = false
        isPDFSelectionMode = false

        if isVideoEditMode || videoEditorState != nil {
            videoExportTask?.cancel()
            videoExportTask = nil
            videoEditorState?.onCancelExport = nil
            videoEditorState?.cleanup()
            videoEditorState = nil
            isVideoEditMode = false
            if wasSidebarVisibleBeforeVideoEdit {
                isSidebarVisible = true
                wasSidebarVisibleBeforeVideoEdit = false
            }
        }
        if isCollageMode {
            isCollageMode = false
            collageItems.removeAll()
            selectedCollageImageID = nil
            collageCanvasSize = .zero
            activeCollageTemplate = .autoCompact
        }
        if isPDFStudioMode || pdfStudioState != nil {
            pdfStudioState?.detachColorPanelIfNeeded()
            pdfStudioState = nil
            isPDFStudioMode = false
            if wasSidebarVisibleBeforePDFStudio {
                isSidebarVisible = true
                wasSidebarVisibleBeforePDFStudio = false
            }
            wasInGridBeforePDFStudio = false
        }
        if isAdvancedEditMode {
            isAdvancedEditMode = false
            isEditButtonHighlighted = false
            if wasSidebarVisibleBeforeAdvancedEdit {
                isSidebarVisible = true
                wasSidebarVisibleBeforeAdvancedEdit = false
            }
        }
        if isAnnotationMode {
            isAnnotationMode = false
            if wasSidebarVisibleBeforeAnnotation {
                isSidebarVisible = true
                wasSidebarVisibleBeforeAnnotation = false
            }
        }
        if activeAnnotationTool == .crop {
            activeAnnotationTool = .arrow
        }
    }

    /// 关闭主界面后彻底释放大图、渲染管道、视频编辑器、缩略图与缓存等重型内存，使常驻后台保持极低内存占用
    func releaseHeavyMemoryForBackground(isLastVisibleWindow: Bool = true) {
        isMainWindowVisible = false
        photosLibraryRequestID &+= 1
        videoExportTask?.cancel()
        videoExportTask = nil
        if !entries.isEmpty || !hasReleasedEntriesForBackground {
            backgroundRestorableSelection = sidebarSelection
            backgroundRestorableFolderURL = currentFolderURL
            backgroundRestorableSubfolderURL = selectedCaptureHistorySubfolderURL
            backgroundRestorableEntryURL = currentEntry?.url
            backgroundRestorableEntryID = currentEntry?.id
            backgroundRestorableIndex = currentIndex
            backgroundWasGridMode = isGridMode
        }
        metadataHydrationTask?.cancel()
        metadataHydrationTask = nil
        specEstimateTask?.cancel()
        specEstimateTask = nil
        clearLiveTextOCR()
        clearLivePhoto()
        colorPanelBridge?.detach()
        videoPlayer.stopAndRelease()
        videoEditorState?.onCancelExport = nil
        videoEditorState?.cleanup()
        videoEditorState = nil
        isVideoEditMode = false
        isAnnotationMode = false
        isAdvancedEditMode = false
        isPDFStudioMode = false
        pdfStudioState?.detachColorPanelIfNeeded()
        pdfStudioState = nil
        isCollageMode = false
        collageItems.removeAll()
        selectedCollageImageID = nil
        collageCanvasSize = .zero
        isEditButtonHighlighted = false
        sourceCIImage = nil
        renderedBaseCGImage = nil
        renderedEntryID = nil
        loadingEntryID = nil
        originalUnbakedSourceCIImage = nil
        backgroundSourceBeforeRemoval = nil
        cachedRemovedBG = nil
        uneditedCGImageCache = nil
        uneditedCacheEntryID = nil
        loadedAdjustAssetsEntryID = nil
        loadedFilterAssetsEntryID = nil
        filterThumbnails.removeAll()
        lightScrubStrip.removeAll()
        colorScrubStrip.removeAll()
        bwScrubStrip.removeAll()
        histogramData = nil
        undoStack.removeAll()
        redoStack.removeAll()
        savedEditStatesByEntryID.removeAll()
        sessionBaselineEditStates.removeAll()
        pendingContinuousUndoState = nil
        preAutoEnhanceAdjustments = nil
        editState = ImageEditState()
        captureHistoryRawEntries.removeAll()
        allPhotosLibraryEntries.removeAll()
        entries.removeAll()
        cachedDisplayedGridEntries.removeAll()
        selectedEntryIDs.removeAll()
        selectedEntryOrder.removeAll()
        isMultiSelectMode = false
        isCollageSelectionMode = false
        isPDFSelectionMode = false
        gridScrollOffsets.removeAll()
        hasReleasedEntriesForBackground = true
        if isLastVisibleWindow {
            AppleOfficialIconCache.clear()
            ImageCacheService.shared.clearFullMemoryCaches()
            ImagePipelineRenderer.shared.clearCaches()
            QuickAccessManager.shared.trimMemoryForBackground()
            LiteViewMemoryReclaimer.scheduleDeepReclaim()
        }
    }

    /// 从后台常驻重新打开主界面时，按需挂载主视图并恢复当前选中媒体
    func restoreCurrentMediaIfNeeded() {
        if !isMainWindowVisible {
            isMainWindowVisible = true
        }
        if entries.isEmpty && hasReleasedEntriesForBackground {
            hasReleasedEntriesForBackground = false
            let targetSelection = backgroundRestorableSelection
            let targetGrid = backgroundWasGridMode
            switch targetSelection {
            case .captureHistory:
                selectedCaptureHistorySubfolderURL = backgroundRestorableSubfolderURL
                currentFolderURL = backgroundRestorableSubfolderURL
                sidebarSelection = .captureHistory
                // 先设置 isGridMode，避免 loadCaptureHistory 在网格恢复路径下无谓解码第 0 张图
                isGridMode = targetGrid
                loadCaptureHistory(selectInitial: false)
                if !targetGrid, !entries.isEmpty {
                    let matchIdx: Int
                    if let url = backgroundRestorableEntryURL,
                       let found = entries.firstIndex(where: { $0.url?.standardizedFileURL == url.standardizedFileURL }) {
                        matchIdx = found
                    } else {
                        matchIdx = min(max(0, backgroundRestorableIndex), entries.count - 1)
                    }
                    currentIndex = matchIdx
                    isGridMode = false
                    selectImage(at: matchIdx, deferPreload: true, savePreviousEdit: false)
                } else {
                    isGridMode = true
                }
                return
            case .photosLibrary:
                openSystemPhotosLibrary(restoreSingleEntryID: targetGrid ? nil : backgroundRestorableEntryID)
                return
            case .folder(let folderURL):
                open(url: backgroundRestorableEntryURL ?? folderURL, preferGridMode: targetGrid)
                return
            case .favorites:
                if let entryURL = backgroundRestorableEntryURL {
                    open(url: entryURL, preferGridMode: targetGrid)
                    sidebarSelection = .favorites
                } else if let folderURL = backgroundRestorableFolderURL {
                    open(url: folderURL, preferGridMode: targetGrid)
                    sidebarSelection = .favorites
                } else {
                    entries = ImageCacheService.shared.makeDemoEntries()
                    sidebarSelection = .favorites
                    isGridMode = targetGrid
                    if !targetGrid {
                        let safeIdx = min(max(0, backgroundRestorableIndex), max(0, entries.count - 1))
                        currentIndex = safeIdx
                        selectImage(at: safeIdx, deferPreload: true, savePreviousEdit: false)
                    }
                }
                return
            case .currentFolder:
                if let entryURL = backgroundRestorableEntryURL {
                    open(url: entryURL, preferGridMode: targetGrid)
                } else if let folderURL = backgroundRestorableFolderURL {
                    open(url: folderURL, preferGridMode: targetGrid)
                } else {
                    entries = ImageCacheService.shared.makeDemoEntries()
                    let safeIdx = min(max(0, backgroundRestorableIndex), max(0, entries.count - 1))
                    currentIndex = safeIdx
                    isGridMode = targetGrid
                    if !targetGrid {
                        selectImage(at: safeIdx, deferPreload: true, savePreviousEdit: false)
                    }
                }
                return
            }
        }
        if isGridMode {
            if sidebarSelection == .captureHistory && captureHistoryRawEntries.isEmpty {
                loadCaptureHistory(selectInitial: false)
            } else if sidebarSelection == .photosLibrary && allPhotosLibraryEntries.isEmpty {
                openSystemPhotosLibrary()
            }
            return
        }
        guard !hasMedia, !entries.isEmpty else { return }
        let safeIdx = min(max(0, currentIndex), entries.count - 1)
        if loadingEntryID == entries[safeIdx].id { return }
        selectImage(at: safeIdx, deferPreload: true, savePreviousEdit: false)
    }

    func openSystemPhotosLibrary(restoreSingleEntryID: String? = nil) {
        // 已在照片网格视图且数据就绪时不再重复重置，避免多余闪烁
        if restoreSingleEntryID == nil && sidebarSelection == .photosLibrary && isGridMode && !entries.isEmpty {
            return
        }
        photosLibraryRequestID &+= 1
        let requestID = photosLibraryRequestID
        ImageCacheService.shared.fetchSystemPhotosLibraryEntries(limit: 5000) { [weak self] status, fetched in
            guard let self, self.photosLibraryRequestID == requestID, self.isMainWindowVisible else { return }
            if status != .authorized && status != .limited {
                self.showToast("请在「系统设置 → 隐私与安全性 → 照片」中允许 Plane 访问")
                return
            }
            // 照片文件夹与所有文件夹使用完全一致的排序与排列方向逻辑
            self.allPhotosLibraryEntries = fetched
            let sortedAll = self.sortEntriesByActiveOrder(fetched)
            let initialCount = min(sortedAll.count, self.photosInitialBatchSize)
            var initialBatch = Array(sortedAll.prefix(initialCount))
            if let restoreID = restoreSingleEntryID,
               !initialBatch.contains(where: { $0.id == restoreID }),
               let target = sortedAll.first(where: { $0.id == restoreID }) {
                initialBatch.append(target)
            }

            let alreadyShowingPhotos = (self.sidebarSelection == .photosLibrary && self.isGridMode)
            if !alreadyShowingPhotos {
                self.resetSessionBeforeReplacingCollection()
                self.currentFolderURL = nil
                self.clearGridScrollOffsets(prefix: "photosLibrary|")
                self.pendingGridScrollToBottomKey = nil
            }
            self.photosVisibleBatchCount = initialCount
            self.sidebarSelection = .photosLibrary
            self.entries = initialBatch
            if initialBatch.isEmpty {
                self.isGridMode = true
                self.videoPlayer.stopAndRelease()
                self.sourceCIImage = nil
                self.renderedBaseCGImage = nil
                self.renderedEntryID = nil
                self.loadingEntryID = nil
                self.currentIndex = 0
                self.gridSelectedEntryID = nil
            } else if let restoreID = restoreSingleEntryID,
                      let matchIdx = initialBatch.firstIndex(where: { $0.id == restoreID }) {
                self.currentIndex = matchIdx
                self.gridSelectedEntryID = restoreID
                self.isGridMode = false
                self.selectImage(at: matchIdx, deferPreload: true, savePreviousEdit: false)
            } else {
                // 网格模式下仅记录当前索引，不触发重型全尺寸大图解码，实现 0ms 零闪烁丝滑秒切
                self.isGridMode = true
                self.currentIndex = 0
                self.gridSelectedEntryID = initialBatch.first?.id
            }
        }
    }

    /// 浏览「照片」图库至边界时按批无感追加更多照片（兼容自上而下与自下而上两种排列方向）
    func loadMoreOlderPhotosIfNeeded() {
        guard sidebarSelection == .photosLibrary,
              !isLoadingMoreOlderPhotos,
              photosVisibleBatchCount < allPhotosLibraryEntries.count else {
            return
        }
        isLoadingMoreOlderPhotos = true
        let nextCount = min(allPhotosLibraryEntries.count, photosVisibleBatchCount + photosIncrementalBatchSize)
        photosVisibleBatchCount = nextCount
        rebuildDisplayedGridEntries()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.isLoadingMoreOlderPhotos = false
        }
    }

    // MARK: - 截屏历史记录 (Capture History)

    func openCaptureHistory(subfolder: URL? = nil) {
        photosLibraryRequestID &+= 1
        videoPlayer.pause()
        selectedEntryIDs.removeAll()
        selectedEntryOrder.removeAll()
        isMultiSelectMode = false
        isCollageSelectionMode = false
        isPDFSelectionMode = false
        isInfoExpanded = false
        NotificationCenter.default.post(name: Notification.Name("LiteViewCancelTitleEdit"), object: nil)
        resetSessionBeforeReplacingCollection()
        currentFolderURL = subfolder?.standardizedFileURL
        selectedCaptureHistorySubfolderURL = subfolder?.standardizedFileURL
        sidebarSelection = .captureHistory
        captureHistoryFilter = .all
        clearGridScrollOffsets(prefix: "captureHistory:")
        isGridMode = true
        loadCaptureHistory()
    }

    func loadCaptureHistory(selectInitial: Bool = true) {
        refreshCaptureHistorySubfolders()
        let prefs = CapturePreferences.shared
        let fm = FileManager.default
        var candidateURLs = Set<URL>()

        // 1. 用户设置的保存位置（及子文件夹，如按月份建的子目录）
        let exportDir = prefs.exportDirectoryURL.standardizedFileURL
        var isExportDir: ObjCBool = false
        if fm.fileExists(atPath: exportDir.path, isDirectory: &isExportDir), isExportDir.boolValue {
            let isSystemFolder = isSystemGenericFolder(exportDir)
            scanFolderForCaptures(exportDir, into: &candidateURLs, filterByPrefix: isSystemFolder)

            if let subdirs = try? fm.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                for sub in subdirs {
                    var subIsDir: ObjCBool = false
                    if fm.fileExists(atPath: sub.path, isDirectory: &subIsDir), subIsDir.boolValue {
                        scanFolderForCaptures(sub, into: &candidateURLs, filterByPrefix: false)
                    }
                }
            }
        }

        // 2. 在「设置-通用」中添加的额外截屏历史记录来源文件夹
        for folderPath in prefs.captureHistorySourceFolderPaths {
            let folderURL = URL(fileURLWithPath: folderPath).standardizedFileURL
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: folderURL.path, isDirectory: &isDir), isDir.boolValue {
                scanFolderForCaptures(folderURL, into: &candidateURLs, filterByPrefix: false)

                if let subdirs = try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                    for sub in subdirs {
                        var subIsDir: ObjCBool = false
                        if fm.fileExists(atPath: sub.path, isDirectory: &subIsDir), subIsDir.boolValue {
                            scanFolderForCaptures(sub, into: &candidateURLs, filterByPrefix: false)
                        }
                    }
                }
            }
        }

        // 转换为轻量 PhotoEntry（避免为目录中全部视频/图片同步拉起 AVURLAsset 与 ImageIO 管线）并按修改日期倒序排序
        let entriesWithDate: [(PhotoEntry, Date)] = candidateURLs.compactMap { url in
            let res = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            let date = res?.contentModificationDate ?? res?.creationDate ?? Date.distantPast
            let entry = ImageCacheService.shared.makeFastStubEntry(for: url)
            return (entry, date)
        }

        let sorted = entriesWithDate
            .sorted { $0.1 > $1.1 }
            .map { $0.0 }

        self.captureHistoryRawEntries = sorted
        applyCaptureHistoryFilter(selectInitial: selectInitial)
    }

    private func isSystemGenericFolder(_ url: URL) -> Bool {
        let fm = FileManager.default
        let std = url.standardizedFileURL
        let sysFolders = [
            fm.urls(for: .desktopDirectory, in: .userDomainMask).first?.standardizedFileURL,
            fm.urls(for: .downloadsDirectory, in: .userDomainMask).first?.standardizedFileURL,
            fm.urls(for: .documentDirectory, in: .userDomainMask).first?.standardizedFileURL,
            fm.urls(for: .picturesDirectory, in: .userDomainMask).first?.standardizedFileURL,
            fm.homeDirectoryForCurrentUser.standardizedFileURL
        ].compactMap { $0 }
        return sysFolders.contains(std)
    }

    private func isCaptureFileName(_ name: String) -> Bool {
        let lower = name.lowercased()
        let keywords = [
            "截屏", "截图", "录屏", "屏幕录制",
            "screenshot", "screen shot",
            "screen recording", "screen_recording", "recording",
            "plane", "liteview", "snapzy"
        ]
        return keywords.contains { lower.contains($0) }
    }

    private func scanFolderForCaptures(_ folder: URL, into set: inout Set<URL>, filterByPrefix: Bool) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        for file in files {
            guard SupportedImages.isSupported(file) else { continue }
            if filterByPrefix {
                if isCaptureFileName(file.lastPathComponent) {
                    set.insert(file.standardizedFileURL)
                }
            } else {
                set.insert(file.standardizedFileURL)
            }
        }
    }

    func setCaptureHistoryFilter(_ filter: CaptureHistoryFilter) {
        guard captureHistoryFilter != filter else { return }
        captureHistoryFilter = filter
        applyCaptureHistoryFilter(selectInitial: false)
    }

    private func applyCaptureHistoryFilter(selectInitial: Bool) {
        let baseEntries: [PhotoEntry]
        if let subURL = selectedCaptureHistorySubfolderURL {
            let subKey = Self.normalizedFolderPath(subURL)
            baseEntries = captureHistoryRawEntries.filter { entry in
                guard let u = entry.url else { return false }
                let k = Self.normalizedFolderPath(u)
                return k == subKey || k.hasPrefix(subKey + "/")
            }
        } else {
            baseEntries = captureHistoryRawEntries
        }

        let filtered: [PhotoEntry]
        switch captureHistoryFilter {
        case .all:
            filtered = baseEntries
        case .screenshot:
            filtered = baseEntries.filter {
                $0.mediaKind == .image
            }
        case .recording:
            filtered = baseEntries.filter {
                $0.mediaKind == .video
            }
        }

        self.entries = filtered
        rebuildDisplayedGridEntries()

        if filtered.isEmpty {
            videoPlayer.stopAndRelease()
            sourceCIImage = nil
            renderedBaseCGImage = nil
            renderedEntryID = nil
        } else if isGridMode {
            // 网格预览模式下绝不提前解码第 0 张全尺寸大图或启动视频播放器
            videoPlayer.stopAndRelease()
            sourceCIImage = nil
            renderedBaseCGImage = nil
            renderedEntryID = nil
            originalUnbakedSourceCIImage = nil
            uneditedCGImageCache = nil
            uneditedCacheEntryID = nil
            if selectInitial || currentEntry == nil || !filtered.contains(where: { $0.id == currentEntry?.id }) {
                currentIndex = 0
                gridSelectedEntryID = filtered.first?.id
            }
        } else {
            if selectInitial || currentEntry == nil || !filtered.contains(where: { $0.id == currentEntry?.id }) {
                selectImage(at: 0, savePreviousEdit: false)
            }
        }
    }

    private static func isGIFEntry(_ entry: PhotoEntry) -> Bool {
        if entry.formatBadge.caseInsensitiveCompare("GIF") == .orderedSame {
            return true
        }
        if let ext = entry.url?.pathExtension, ext.caseInsensitiveCompare("gif") == .orderedSame {
            return true
        }
        return false
    }

    // MARK: - Open & Navigation

    func clearGridScrollOffsets(prefix: String? = nil) {
        if let prefix {
            for k in gridScrollOffsets.keys where k.hasPrefix(prefix) {
                gridScrollOffsets.removeValue(forKey: k)
            }
        } else {
            gridScrollOffsets.removeAll()
        }
    }

    func selectGridEntry(_ entry: PhotoEntry) {
        if gridSelectedEntryID != entry.id {
            gridSelectedEntryID = entry.id
        }
    }

    func loadDemoGallery() {
        photosLibraryRequestID &+= 1
        resetSessionBeforeReplacingCollection()
        let demos = ImageCacheService.shared.makeDemoEntries()
        entries = demos
        currentIndex = 0
        currentFolderURL = nil
        sidebarSelection = .currentFolder
        pendingGridScrollToBottomKey = nil
        clearGridScrollOffsets(prefix: "folder:demo|")
        let wasGrid = isGridMode
        isGridMode = false
        if !wasGrid {
            selectImage(at: 0, savePreviousEdit: false)
        }
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .movie, .folder, .item]
        panel.prompt = "打开预览"
        panel.message = "选择任意图片、视频或整个文件夹进行预览"

        let handleResult: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, !panel.urls.isEmpty else { return }
            Task { @MainActor in
                self.open(urls: panel.urls)
            }
        }

        if let window = AppWindowRegistry.shared.window(for: self) ?? NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleResult)
        } else {
            let res = panel.runModal()
            handleResult(res)
        }
    }

    func open(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let fm = FileManager.default
        var folderURLs: [URL] = []
        var supportedFileURLs: [URL] = []
        var unsupportedCount = 0

        for raw in urls {
            let std = raw.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: std.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                folderURLs.append(std)
            } else if SupportedImages.isSupported(std) {
                supportedFileURLs.append(std)
            } else {
                unsupportedCount += 1
            }
        }

        if folderURLs.isEmpty && supportedFileURLs.isEmpty {
            showToast("不支持的文件格式")
            return
        }

        if urls.count == 1 {
            if let folder = folderURLs.first {
                open(url: folder)
            } else if let file = supportedFileURLs.first {
                open(url: file)
            }
            return
        }

        // 多选文件 / 混合文件夹与文件：展开文件夹中的受支持媒体并与单文件去重合并
        var seenPaths = Set<String>()
        var combinedEntries: [PhotoEntry] = []
        for file in supportedFileURLs {
            if seenPaths.insert(file.path).inserted {
                combinedEntries.append(ImageCacheService.shared.makeFastStubEntry(for: file))
            }
        }
        for folder in folderURLs {
            let scanned = ImageCacheService.shared.scanFolderEntriesFast(for: folder)
            for item in scanned {
                let key = item.url?.standardizedFileURL.path ?? item.id
                if seenPaths.insert(key).inserted {
                    combinedEntries.append(item)
                }
            }
        }

        guard !combinedEntries.isEmpty else {
            if let firstFolder = folderURLs.first {
                open(url: firstFolder, preferGridMode: true)
            }
            showToast("所选内容中没有支持的图片或视频")
            return
        }

        photosLibraryRequestID &+= 1
        resetSessionBeforeReplacingCollection()
        entries = combinedEntries
        currentIndex = 0
        gridSelectedEntryID = combinedEntries.first?.id
        let folder = folderURLs.first ?? supportedFileURLs.first?.deletingLastPathComponent() ?? combinedEntries.first?.url?.deletingLastPathComponent()
        currentFolderURL = folder
        if let folder, isURLInCaptureHistory(folder) {
            refreshCaptureHistorySubfolders()
            selectedCaptureHistorySubfolderURL = nil
            captureHistoryRawEntries = combinedEntries
            sidebarSelection = .captureHistory
        } else {
            sidebarSelection = .currentFolder
        }
        pendingGridScrollToBottomKey = nil
        let preferGrid = !folderURLs.isEmpty && supportedFileURLs.isEmpty
        if preferGrid {
            isGridMode = true
        } else {
            let wasGrid = isGridMode
            isGridMode = false
            if !wasGrid {
                selectImage(at: 0, savePreviousEdit: false)
            }
        }
        scheduleBatchMetadataHydration(prioritizingIndex: 0)
        if unsupportedCount > 0 {
            showToast("已跳过 \(unsupportedCount) 个不支持的文件")
        }
    }

    func open(url: URL, preferGridMode: Bool = false) {
        let targetURL = url.standardizedFileURL
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir)
        if exists && !isDir.boolValue && !SupportedImages.isSupported(targetURL) {
            showToast("不支持的文件格式")
            return
        }

        photosLibraryRequestID &+= 1
        let folder = isDir.boolValue ? targetURL : targetURL.deletingLastPathComponent()
        let belongsToCaptureHistory = isURLInCaptureHistory(targetURL) || isURLInCaptureHistory(folder)
        if belongsToCaptureHistory {
            refreshCaptureHistorySubfolders()
        }
        let resolvedSelection: SidebarSelection = belongsToCaptureHistory
            ? .captureHistory
            : (matchingAddedFolderURL(for: folder).map { .folder($0) } ?? .currentFolder)

        // 若打开的是捕获历史记录中的子文件夹（网格预览模式），直接切换为捕获历史子目录视图
        if belongsToCaptureHistory && isDir.boolValue {
            let matchedSub = captureHistorySubfolder(containing: folder)
            openCaptureHistory(subfolder: matchedSub)
            return
        }

        // 若正在侧栏重复点击当前已打开的网格文件夹，直接跳过避免无谓重载闪烁
        if preferGridMode,
           isGridMode,
           sidebarSelection == resolvedSelection,
           let existingFolder = currentFolderURL,
           Self.normalizedFolderPath(existingFolder) == Self.normalizedFolderPath(folder),
           !entries.isEmpty {
            return
        }

        let scanned = ImageCacheService.shared.scanFolderEntriesFast(for: targetURL)
        resetSessionBeforeReplacingCollection()
        currentFolderURL = folder
        sidebarSelection = resolvedSelection
        if belongsToCaptureHistory {
            selectedCaptureHistorySubfolderURL = nil
        }
        pendingGridScrollToBottomKey = nil
        clearGridScrollOffsets(prefix: "folder:\(folder.path)|")

        guard !scanned.isEmpty else {
            entries = []
            sourceCIImage = nil
            renderedBaseCGImage = nil
            renderedEntryID = nil
            loadingEntryID = nil
            videoPlayer.stopAndRelease()
            // 空文件夹始终切到网格空态提示，避免单图空白画布
            isGridMode = true
            return
        }

        entries = scanned
        if preferGridMode {
            isGridMode = true
            currentIndex = 0
            gridSelectedEntryID = scanned.first?.id
            scheduleBatchMetadataHydration(prioritizingIndex: 0)
            return
        }

        let matchIdx = scanned.firstIndex(where: { $0.url?.standardizedFileURL == targetURL }) ?? 0
        currentIndex = matchIdx
        gridSelectedEntryID = scanned[matchIdx].id
        let wasGrid = isGridMode
        if !isDir.boolValue {
            isGridMode = false
        }

        if !isGridMode && !wasGrid {
            selectImage(at: matchIdx, savePreviousEdit: false)
        }
        scheduleBatchMetadataHydration(prioritizingIndex: matchIdx)
    }

    /// 截图完成点击预览后零磁盘解码直开；视频截帧编辑也复用此快速通路
    func openCapturedScreenshot(cgImage: CGImage, url: URL?) {
        let ci = CIImage(cgImage: cgImage)
        let stdURL = url?.standardizedFileURL
        let entryID = stdURL?.path ?? "capture_\(UUID().uuidString)"
        let title = stdURL?.lastPathComponent ?? "截图_\(Int(Date().timeIntervalSince1970)).png"
        let mp = Double(cgImage.width * cgImage.height) / 1_000_000.0
        let dimStr = mp >= 0.1
            ? String(format: "%d × %d (%.1f MP)", cgImage.width, cgImage.height, mp)
            : "\(cgImage.width) × \(cgImage.height)"
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy年M月d日 HH:mm"

        let newEntry = PhotoEntry(
            id: entryID,
            url: stdURL,
            phAssetLocalIdentifier: nil,
            mediaKind: .image,
            durationSeconds: nil,
            isMetadataLoaded: true,
            title: title,
            dateString: df.string(from: Date()),
            captureDate: Date(),
            fileSizeBytes: 0,
            formatBadge: stdURL?.pathExtension.uppercased().isEmpty == false ? stdURL!.pathExtension.uppercased() : "PNG",
            dimensionsString: dimStr,
            fileSizeString: "—",
            cameraModelString: "屏幕截图",
            lensAndExposureString: "Retina 原始像素",
            colorSpaceString: "Display P3",
            locationOrPathString: stdURL?.deletingLastPathComponent().path ?? "临时截图缓存",
            aspectRatio: CGFloat(cgImage.width) / CGFloat(max(1, cgImage.height)),
            demoPalette: nil
        )

        if let stdURL, isURLInCaptureHistory(stdURL) {
            refreshCaptureHistorySubfolders()
            currentFolderURL = stdURL.deletingLastPathComponent().standardizedFileURL
            selectedCaptureHistorySubfolderURL = nil
            sidebarSelection = .captureHistory
            if let existingRawIdx = captureHistoryRawEntries.firstIndex(where: { $0.id == entryID }) {
                captureHistoryRawEntries[existingRawIdx] = newEntry
            } else {
                captureHistoryRawEntries.insert(newEntry, at: 0)
            }
        } else if stdURL == nil {
            refreshCaptureHistorySubfolders()
            sidebarSelection = .captureHistory
        }

        ImageCacheService.shared.primeCachedCIImage(ci, forEntryID: entryID)
        videoExportTask?.cancel()
        videoExportTask = nil
        videoPlayer.stopAndRelease()
        videoEditorState?.onCancelExport = nil
        videoEditorState?.cleanup()
        videoEditorState = nil
        clearLiveTextOCR()
        clearLivePhoto()
        colorPanelBridge?.detach()
        specEstimateTask?.cancel()
        specEstimateRevision &+= 1
        estimatedOutputByteCount = nil
        estimatedOutputPixelSize = .zero
        estimatedOutputFormatLabel = ""
        pendingContinuousUndoState = nil
        pendingManualStepNumber = nil
        nextStepNumber = 1
        preAutoEnhanceAdjustments = nil
        let shouldRestoreSidebar = wasSidebarVisibleBeforeVideoEdit
            || wasSidebarVisibleBeforeAnnotation
            || wasSidebarVisibleBeforeAdvancedEdit
            || wasSidebarVisibleBeforePDFStudio
        isAnnotationMode = false
        isAdvancedEditMode = false
        isVideoEditMode = false
        if isCollageMode {
            isCollageMode = false
            collageItems.removeAll()
            selectedCollageImageID = nil
            collageCanvasSize = .zero
            activeCollageTemplate = .autoCompact
        }
        if isPDFStudioMode || pdfStudioState != nil {
            pdfStudioState?.detachColorPanelIfNeeded()
            pdfStudioState = nil
            isPDFStudioMode = false
        }
        wasSidebarVisibleBeforeAnnotation = false
        wasSidebarVisibleBeforeAdvancedEdit = false
        wasSidebarVisibleBeforeVideoEdit = false
        wasSidebarVisibleBeforePDFStudio = false
        wasInGridBeforePDFStudio = false
        if shouldRestoreSidebar {
            isSidebarVisible = true
        }
        isEditButtonHighlighted = false
        editState = ImageEditState()
        undoStack.removeAll()
        redoStack.removeAll()
        hasBakedSpecApplied = false
        bakedFormatExtension = nil
        originalUnbakedSourceCIImage = ci
        selectedAnnotationID = nil
        cancelInlineTextEditing()

        if let existingIdx = entries.firstIndex(where: { $0.id == entryID }) {
            entries[existingIdx] = newEntry
            currentIndex = existingIdx
        } else {
            entries.insert(newEntry, at: min(currentIndex, entries.count))
            currentIndex = min(currentIndex, max(0, entries.count - 1))
        }

        uneditedCGImageCache = cgImage
        uneditedCacheEntryID = entryID
        loadedAdjustAssetsEntryID = nil
        loadedFilterAssetsEntryID = nil
        filterThumbnails = [:]
        lightScrubStrip = []
        colorScrubStrip = []
        bwScrubStrip = []
        histogramData = nil
        activeSamplerMode = nil
        sourceCIImage = ci
        renderedBaseCGImage = cgImage
        renderedEntryID = entryID
        isGridMode = false
        if imageOpenZoomMode == .actualSize {
            actualSizeRequestToken += 1
        } else {
            fitRequestToken += 1
        }
    }

    func openFolderFromSidebar(_ folderURL: URL) {
        open(url: folderURL, preferGridMode: true)
    }

    private func scheduleBatchMetadataHydration(prioritizingIndex: Int) {
        metadataHydrationTask?.cancel()
        let snapshot = entries
        metadataHydrationTask = Task.detached(priority: .utility) { [weak self] in
            var indices = Array(snapshot.indices)
            indices.sort { abs($0 - prioritizingIndex) < abs($1 - prioritizingIndex) }

            let batchSize = 12
            var cursor = 0
            while cursor < indices.count {
                if Task.isCancelled { return }
                let end = min(indices.count, cursor + batchSize)
                var updates: [(id: String, hydrated: PhotoEntry)] = []
                for idx in indices[cursor..<end] {
                    let stub = snapshot[idx]
                    guard !stub.isMetadataLoaded, let u = stub.url else { continue }
                    updates.append((stub.id, ImageCacheService.shared.makePhotoEntry(for: u)))
                }
                if !updates.isEmpty {
                    let batch = updates
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        for u in batch {
                            if let pos = self.entries.firstIndex(where: { $0.id == u.id }) {
                                self.entries[pos] = u.hydrated
                            }
                        }
                    }
                }
                cursor = end
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
    }

    func selectImage(at index: Int, deferPreload: Bool = false, savePreviousEdit: Bool = true) {
        guard index >= 0, index < entries.count else { return }

        commitInlineTextIfNeeded()
        colorPanelBridge?.detach()
        specEstimateTask?.cancel()
        specEstimateRevision &+= 1
        estimatedOutputFormatLabel = ""

        if savePreviousEdit, let prev = currentEntry {
            savedEditStatesByEntryID[prev.id] = editState.isClean ? nil : editState
        }

        currentIndex = index
        let entry = entries[index]
        loadingEntryID = entry.id
        gridSelectedEntryID = entry.id
        editState = savedEditStatesByEntryID[entry.id] ?? ImageEditState()
        if isAnnotationMode || isAdvancedEditMode {
            sessionBaselineEditStates[entry.id] = editState
        }
        pendingContinuousUndoState = nil
        preAutoEnhanceAdjustments = nil
        hasBakedSpecApplied = false
        bakedFormatExtension = nil
        originalUnbakedSourceCIImage = nil
        backgroundSourceBeforeRemoval = nil
        cachedRemovedBG = nil
        isRemovingBackground = false
        clearLiveTextOCR()
        undoStack.removeAll()
        redoStack.removeAll()
        selectedAnnotationID = nil
        cancelInlineTextEditing()
        pendingManualStepNumber = nil
        syncNextStepNumberFromAnnotations()
        estimatedOutputByteCount = nil
        estimatedOutputPixelSize = .zero
        draftCropRect = CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84)

        if isVideoEditMode || videoEditorState != nil {
            videoEditorState?.cleanup()
            videoEditorState = nil
            isVideoEditMode = false
            if wasSidebarVisibleBeforeVideoEdit {
                isSidebarVisible = true
                wasSidebarVisibleBeforeVideoEdit = false
            }
        }

        if entry.mediaKind == .video {
            clearLivePhoto()
            isAnnotationMode = false
            if isAdvancedEditMode {
                isAdvancedEditMode = false
                isEditButtonHighlighted = false
                if wasSidebarVisibleBeforeAdvancedEdit {
                    isSidebarVisible = true
                    wasSidebarVisibleBeforeAdvancedEdit = false
                }
            }
            if wasSidebarVisibleBeforeAnnotation {
                isSidebarVisible = true
                wasSidebarVisibleBeforeAnnotation = false
            }
            sourceCIImage = nil
            renderedBaseCGImage = nil
            renderedEntryID = nil
            uneditedCGImageCache = nil
            uneditedCacheEntryID = nil
            filterThumbnails = [:]
            lightScrubStrip = []
            colorScrubStrip = []
            bwScrubStrip = []
            histogramData = nil
            activeSamplerMode = nil
            if isGridMode {
                // 网格/文件夹/捕获历史预览模式下严禁加载或自动播放视频，仅在实际打开视频时播放
                videoPlayer.stopAndRelease()
            } else if let url = entry.url {
                videoPlayer.load(url: url, autoPlay: videoAutoPlay)
            }
            if !entry.isMetadataLoaded, let u = entry.url {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let full = ImageCacheService.shared.makePhotoEntry(for: u)
                    DispatchQueue.main.async {
                        guard let self, let pos = self.entries.firstIndex(where: { $0.id == entry.id }) else { return }
                        self.entries[pos] = full
                    }
                }
            }
            if loadingEntryID == entry.id {
                loadingEntryID = nil
            }
            return
        }

        videoPlayer.stopAndRelease()
        clearLivePhoto()

        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let ci = ImageCacheService.shared.loadCIImage(for: entry)
            DispatchQueue.main.async {
                guard let self else { return }
                guard !self.isGridMode, !self.isCollageMode, !self.isPDFStudioMode, self.currentEntry?.id == entry.id else {
                    if self.loadingEntryID == entry.id {
                        self.loadingEntryID = nil
                    }
                    return
                }
                self.uneditedCGImageCache = nil
                self.uneditedCacheEntryID = nil
                self.loadedAdjustAssetsEntryID = nil
                self.loadedFilterAssetsEntryID = nil
                self.filterThumbnails = [:]
                self.lightScrubStrip = []
                self.colorScrubStrip = []
                self.bwScrubStrip = []
                self.histogramData = nil
                self.activeSamplerMode = nil
                self.originalUnbakedSourceCIImage = ci
                self.sourceCIImage = ci
                self.recomputePreview()
                self.renderedEntryID = entry.id
                self.loadLivePhotoIfNeeded(for: entry)
                if self.loadingEntryID == entry.id {
                    self.loadingEntryID = nil
                }
                LiteViewMemoryReclaimer.reclaimNow()
                if self.isAdvancedEditMode {
                    self.refreshAdvancedEditAssetsIfNeeded()
                }
                if self.imageOpenZoomMode == .actualSize {
                    self.actualSizeRequestToken += 1
                } else {
                    self.fitRequestToken += 1
                }
                if deferPreload {
                    let preloadSnapshot = self.entries
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.18) {
                        ImageCacheService.shared.preload(entries: preloadSnapshot, around: index)
                    }
                } else {
                    ImageCacheService.shared.preload(entries: self.entries, around: index)
                }
            }
        }
    }

    func openEntryFromGrid(_ entry: PhotoEntry) {
        gridSelectedEntryID = entry.id
        selectedEntryIDs.removeAll()
        selectedEntryOrder.removeAll()
        isMultiSelectMode = false
        isCollageSelectionMode = false
        isPDFSelectionMode = false
        if let idx = entries.firstIndex(where: { $0.id == entry.id }) {
            currentIndex = idx
        }
        withAnimation(.easeOut(duration: 0.14)) {
            isGridMode = false
        }
        if let idx = entries.firstIndex(where: { $0.id == entry.id }) {
            if entry.mediaKind == .video {
                if videoPlayer.currentURL?.standardizedFileURL != entry.url?.standardizedFileURL {
                    selectImage(at: idx, savePreviousEdit: false)
                }
            } else if (renderedEntryID != entry.id || renderedBaseCGImage == nil) && loadingEntryID != entry.id {
                selectImage(at: idx, savePreviousEdit: false)
            }
        }
    }

    func nextImage() {
        guard !entries.isEmpty else { return }
        let next = (currentIndex + 1) % entries.count
        selectImage(at: next)
    }

    func previousImage() {
        guard !entries.isEmpty else { return }
        let prev = (currentIndex - 1 + entries.count) % entries.count
        selectImage(at: prev)
    }

    // MARK: - Grid Controls (Resize, Multi-select, Delete)

    func adjustGridSize(delta: CGFloat) {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            gridItemSize = min(max(gridItemSize + delta, 100), 320)
        }
    }

    var selectedCollageImageCount: Int {
        let visibleByID = Dictionary(uniqueKeysWithValues: displayedGridEntries.map { ($0.id, $0) })
        return selectedEntryIDs.reduce(0) { count, id in
            count + ((visibleByID[id]?.mediaKind == .image) ? 1 : 0)
        }
    }

    func toggleCollageSelectionMode() {
        if isCollageSelectionMode {
            isCollageSelectionMode = false
            isMultiSelectMode = false
            selectedEntryIDs.removeAll()
            selectedEntryOrder.removeAll()
        } else {
            isPDFSelectionMode = false
            isCollageSelectionMode = true
            isMultiSelectMode = true
            // 过滤掉已选中的视频，仅保留图片
            let imageIDs = Set(displayedGridEntries.filter { $0.mediaKind == .image }.map(\.id))
            selectedEntryIDs = selectedEntryIDs.intersection(imageIDs)
            selectedEntryOrder = selectedEntryOrder.filter { selectedEntryIDs.contains($0) }
        }
    }

    func togglePDFSelectionMode() {
        if isPDFSelectionMode {
            isPDFSelectionMode = false
            isMultiSelectMode = false
            selectedEntryIDs.removeAll()
            selectedEntryOrder.removeAll()
        } else {
            isCollageSelectionMode = false
            isPDFSelectionMode = true
            isMultiSelectMode = true
            let imageIDs = Set(displayedGridEntries.filter { $0.mediaKind == .image }.map(\.id))
            selectedEntryIDs = selectedEntryIDs.intersection(imageIDs)
            selectedEntryOrder = selectedEntryOrder.filter { selectedEntryIDs.contains($0) }
        }
    }

    func toggleSelection(for entry: PhotoEntry) {
        if isCollageSelectionMode && entry.mediaKind != .image {
            showToast("拼图模式仅支持选择图片")
            return
        }
        if isPDFSelectionMode && entry.mediaKind != .image {
            showToast("高级 PDF 模式仅支持选择图片")
            return
        }
        if selectedEntryIDs.contains(entry.id) {
            selectedEntryIDs.remove(entry.id)
            selectedEntryOrder.removeAll { $0 == entry.id }
        } else {
            selectedEntryIDs.insert(entry.id)
            if !selectedEntryOrder.contains(entry.id) {
                selectedEntryOrder.append(entry.id)
            }
        }
    }

    // MARK: - Snapzy Collage Mode (拼图模式，基于高级编辑画布)

    func enterCollageModeFromCurrentImage() {
        commitInlineTextIfNeeded()
        guard let baseSource = sourceCIImage ?? originalUnbakedSourceCIImage else {
            showToast("请先打开一张图片再进入拼图模式")
            return
        }
        let cg: CGImage?
        if !editState.isClean || hasBakedSpecApplied {
            cg = ImagePipelineRenderer.shared.renderFinalCGImage(source: baseSource, state: editState)
        } else {
            cg = ImagePipelineRenderer.shared.createCGImage(from: baseSource)
        }
        guard let cg else {
            showToast("请先打开一张图片再进入拼图模式")
            return
        }
        let item = CollageImageItem(
            sourceEntryID: currentEntry?.id ?? UUID().uuidString,
            sourceURL: currentEntry?.url,
            cgImage: cg
        )
        activateCollageSession(with: [item])
    }

    func enterCollageMode(withURLs urls: [URL]) {
        guard !urls.isEmpty else { return }
        showToast("正在加载拼图图片…")
        Task.detached(priority: .userInitiated) { [weak self] in
            var loadedItems: [CollageImageItem] = []
            var skippedCount = 0
            for url in urls {
                let stdURL = url.standardizedFileURL
                let entry = ImageCacheService.shared.makePhotoEntry(for: stdURL)
                guard entry.mediaKind == .image else {
                    skippedCount += 1
                    continue
                }
                if let ci = ImageCacheService.shared.loadCIImage(for: entry),
                   let cg = ImagePipelineRenderer.shared.createCGImage(from: ci) {
                    loadedItems.append(CollageImageItem(sourceEntryID: entry.id, sourceURL: stdURL, cgImage: cg))
                } else {
                    skippedCount += 1
                }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                guard !loadedItems.isEmpty else {
                    self.showToast("未能加载选中图片")
                    return
                }
                self.activateCollageSession(with: loadedItems)
                if skippedCount > 0 {
                    self.showToast("已加载 \(loadedItems.count) 张图片，跳过 \(skippedCount) 项不支持或损坏文件")
                }
            }
        }
    }

    func enterCollageModeFromGridSelection() {
        let allSelected = displayedGridEntries.filter { selectedEntryIDs.contains($0.id) }
        let skippedVideos = allSelected.filter { $0.mediaKind != .image }.count
        let visibleImages = displayedGridEntries.filter { $0.mediaKind == .image }
        let byID = Dictionary(uniqueKeysWithValues: visibleImages.map { ($0.id, $0) })
        var orderedEntries: [PhotoEntry] = selectedEntryOrder.compactMap { byID[$0] }
        let included = Set(orderedEntries.map(\.id))
        for e in visibleImages where selectedEntryIDs.contains(e.id) && !included.contains(e.id) {
            orderedEntries.append(e)
        }

        guard !orderedEntries.isEmpty else {
            showToast(skippedVideos > 0 ? "拼图仅支持图片（已跳过视频）" : "请至少选择 1 张图片进行拼图")
            return
        }

        showToast("正在加载 \(orderedEntries.count) 张图片…")
        Task.detached(priority: .userInitiated) { [weak self] in
            var loadedItems: [CollageImageItem] = []
            var failedCount = 0
            for entry in orderedEntries {
                if let ci = ImageCacheService.shared.loadCIImage(for: entry),
                   let cg = ImagePipelineRenderer.shared.createCGImage(from: ci) {
                    loadedItems.append(CollageImageItem(sourceEntryID: entry.id, sourceURL: entry.url, cgImage: cg))
                } else {
                    failedCount += 1
                }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                guard !loadedItems.isEmpty else {
                    self.showToast("未能加载选中图片")
                    return
                }
                self.activateCollageSession(with: loadedItems)
                let totalSkipped = skippedVideos + failedCount
                if totalSkipped > 0 {
                    self.showToast("已载入 \(loadedItems.count) 张图片（跳过 \(totalSkipped) 项视频或损坏文件）")
                }
            }
        }
    }

    private func activateCollageSession(with loadedItems: [CollageImageItem]) {

        wasInGridBeforeCollage = isGridMode
        preCollageCurrentIndex = currentIndex
        wasSidebarVisibleBeforeAdvancedEdit = isSidebarVisible
        if isSidebarVisible {
            isSidebarVisible = false
        }

        isCollageSelectionMode = false
        isPDFSelectionMode = false
        isMultiSelectMode = false
        selectedEntryIDs.removeAll()
        selectedEntryOrder.removeAll()
        clearLiveTextOCR()
        clearLivePhoto()

        let layout = CollageLayoutEngine.applyTemplate(.autoCompact, items: loadedItems, gap: 0)
        collageItems = layout.items
        collageCanvasSize = layout.canvasSize
        activeCollageTemplate = .autoCompact
        selectedCollageImageID = layout.items.first?.id
        isCollageSnapEnabled = true
        isCollageMode = true
        loadingEntryID = nil
        isGridMode = false
        isAnnotationMode = false
        isAdvancedEditMode = true
        isEditButtonHighlighted = true
        isComparingOriginal = false
        isInfoExpanded = false
        activeSamplerMode = nil
        activeAdvancedTab = .markup
        activeAnnotationTool = .select
        selectedAnnotationID = nil
        editState = ImageEditState()
        undoStack.removeAll()
        redoStack.removeAll()
        pendingContinuousUndoState = nil
        preAutoEnhanceAdjustments = nil
        hasBakedSpecApplied = false
        bakedFormatExtension = nil
        pendingManualStepNumber = nil
        nextStepNumber = 1

        rebuildCollageCompositeCanvas(resetBaselineOriginal: true, fitCanvas: true)
    }

    func rebuildCollageCompositeCanvas(resetBaselineOriginal: Bool = false, fitCanvas: Bool = false) {
        guard isCollageMode, !collageItems.isEmpty else { return }
        guard let compositeCG = CollageCompositor.composite(items: collageItems, canvasSize: collageCanvasSize) else { return }
        let ci = CIImage(cgImage: compositeCG)
        sourceCIImage = ci
        if resetBaselineOriginal || originalUnbakedSourceCIImage == nil {
            originalUnbakedSourceCIImage = ci
        }
        uneditedCGImageCache = compositeCG
        collageRenderRevision &+= 1
        let collageRenderID = "__collage__r\(collageRenderRevision)_\(collageItems.count)_\(Int(collageCanvasSize.width))x\(Int(collageCanvasSize.height))"
        renderedEntryID = collageRenderID
        uneditedCacheEntryID = collageRenderID
        loadedAdjustAssetsEntryID = nil
        loadedFilterAssetsEntryID = nil
        recomputePreview()
        if activeAdvancedTab == .adjust || activeAdvancedTab == .filter {
            refreshAdvancedEditAssetsIfNeeded()
        } else if activeAdvancedTab == .resize {
            refreshOutputSpecEstimate(immediate: true)
        }
        if fitCanvas {
            fitRequestToken += 1
        }
    }

    func applyCollageTemplate(_ template: CollageLayoutTemplate) {
        guard isCollageMode, !collageItems.isEmpty else { return }
        pushUndoSnapshot()
        let hadAnnotations = !editState.annotations.isEmpty
        if hadAnnotations {
            editState.annotations.removeAll()
            selectedAnnotationID = nil
            syncNextStepNumberFromAnnotations()
        }
        editState.cropRect = nil
        let layout = CollageLayoutEngine.applyTemplate(template, items: collageItems, gap: 0)
        collageItems = layout.items
        collageCanvasSize = layout.canvasSize
        activeCollageTemplate = template
        rebuildCollageCompositeCanvas(resetBaselineOriginal: true, fitCanvas: true)
        showToast(hadAnnotations ? "已切换：\(template.rawValue)（版式重排已清空标注，可 ⌘Z 撤销）" : "已切换：\(template.rawValue)")
    }

    func makeInAppImagePickerContext() -> InAppImagePickerContext {
        refreshCaptureHistorySubfolders()
        let pinnedURLs: [URL] = sidebarAddedEntries.compactMap { entry in
            if case .folder(let u) = entry { return u }
            return nil
        }
        let favURLs: [URL] = favoriteIDs.compactMap { path -> URL? in
            let u = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: u.path), !SupportedImages.isVideo(u) else { return nil }
            return u
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        return InAppImagePickerContext(
            currentFolderURL: currentFolderURL ?? currentEntry?.url?.deletingLastPathComponent(),
            folderImageEntries: entries.filter { $0.mediaKind == .image && $0.url != nil },
            pinnedFolderURLs: pinnedURLs,
            favoriteImageURLs: favURLs,
            captureHistoryRootURL: CapturePreferences.shared.saveDirectoryURL(for: .screenshot),
            captureHistorySubfolders: captureHistorySubfolders,
            isPhotosSidebarVisible: isPhotosSidebarVisible
        )
    }

    func promptAddImagesToCollage() {
        guard isCollageMode else { return }
        activeInAppImagePickerMode = .collageAddImages
    }

    func addImagesToCollage(urls: [URL]) {
        guard isCollageMode, !urls.isEmpty else { return }
        var appended: [CollageImageItem] = []
        for url in urls {
            let entry = ImageCacheService.shared.makePhotoEntry(for: url)
            guard entry.mediaKind == .image else { continue }
            if let ci = ImageCacheService.shared.loadCIImage(for: entry),
               let cg = ImagePipelineRenderer.shared.createCGImage(from: ci) {
                appended.append(CollageImageItem(sourceEntryID: entry.id, sourceURL: url, cgImage: cg))
            }
        }
        guard !appended.isEmpty else {
            showToast("所选文件不是支持的图片格式")
            return
        }

        pushUndoSnapshot()
        let hadAnnotations = !editState.annotations.isEmpty
        if hadAnnotations {
            editState.annotations.removeAll()
            selectedAnnotationID = nil
            syncNextStepNumberFromAnnotations()
        }
        editState.cropRect = nil
        let next = CollageLayoutEngine.appendItems(appended, to: collageItems, gap: 0)
        collageItems = next.items
        collageCanvasSize = next.canvasSize
        activeCollageTemplate = nil
        selectedCollageImageID = appended.last?.id
        rebuildCollageCompositeCanvas(resetBaselineOriginal: true, fitCanvas: true)
        showToast(hadAnnotations ? "已添加 \(appended.count) 张图片（布局变动已清空标注，可 ⌘Z 撤销）" : "已添加 \(appended.count) 张图片到拼图")
    }

    func deleteSelectedCollageImage() {
        guard isCollageMode, let selID = selectedCollageImageID else { return }
        guard collageItems.count > 1 else {
            showToast("拼图至少需要保留 1 张图片")
            return
        }
        pushUndoSnapshot()
        let hadAnnotations = !editState.annotations.isEmpty
        if hadAnnotations {
            editState.annotations.removeAll()
            selectedAnnotationID = nil
            syncNextStepNumberFromAnnotations()
        }
        editState.cropRect = nil
        collageItems.removeAll { $0.id == selID }
        let normalized = CollageLayoutEngine.normalizeBounds(items: collageItems)
        collageItems = normalized.items
        collageCanvasSize = normalized.canvasSize
        selectedCollageImageID = collageItems.last?.id
        activeCollageTemplate = nil
        rebuildCollageCompositeCanvas(resetBaselineOriginal: true, fitCanvas: true)
        if hadAnnotations {
            showToast("已移除拼图项（布局变动已清空标注，可 ⌘Z 撤销）")
        }
    }

    func updateCollageItemFrame(id: UUID, newFrame: CGRect, recordUndo: Bool) {
        guard isCollageMode, let idx = collageItems.firstIndex(where: { $0.id == id }) else { return }
        if recordUndo {
            pushUndoSnapshot()
        }
        collageItems[idx].frame = newFrame
        activeCollageTemplate = nil
    }

    func commitCollageLayoutNormalization() {
        guard isCollageMode, !collageItems.isEmpty else { return }
        editState.cropRect = nil
        let oldSize = collageCanvasSize
        var rawUnion = collageItems[0].frame
        for it in collageItems.dropFirst() {
            rawUnion = rawUnion.union(it.frame)
        }
        let shiftX = -rawUnion.minX
        let shiftY = -rawUnion.minY

        let normalized = CollageLayoutEngine.normalizeBounds(items: collageItems)
        collageItems = normalized.items
        collageCanvasSize = normalized.canvasSize

        // 保持已有画布标注相对于原内容视觉对齐（画布尺寸/原点变化及超大图等比缩放时自动映射归一化坐标）
        if !editState.annotations.isEmpty, oldSize.width > 1, oldSize.height > 1,
           collageCanvasSize.width > 1, collageCanvasSize.height > 1 {
            let newW = collageCanvasSize.width
            let newH = collageCanvasSize.height
            let rawW = max(1.0, rawUnion.width)
            let rawH = max(1.0, rawUnion.height)
            let scaleX = newW / rawW
            let scaleY = newH / rawH
            let scaleAvg = sqrt((oldSize.width * oldSize.height) / max(1, newW * newH))
            let remap: (CGPoint) -> CGPoint = { pt in
                let oldPxX = pt.x * oldSize.width
                let oldPxY = pt.y * oldSize.height
                return CGPoint(
                    x: ((oldPxX + shiftX) * scaleX) / newW,
                    y: ((oldPxY + shiftY) * scaleY) / newH
                )
            }
            editState.annotations = editState.annotations.map { $0.transformed(remap, visualScale: scaleAvg) }
        }

        rebuildCollageCompositeCanvas(resetBaselineOriginal: true, fitCanvas: false)
    }

    func saveCollageOutput(exitAfter: Bool) {
        guard isCollageMode, let source = sourceCIImage else { return }

        let dir: URL = {
            if let folder = currentFolderURL, FileManager.default.isWritableFile(atPath: folder.path) {
                return folder
            }
            return CapturePreferences.shared.exportDirectoryURL
        }()

        let snapshotState = editState
        let preferredExt = imageExportFormat.fileExtension
        let exportFmt = imageExportFormat
        let exportQual = imageExportQuality
        let capturedFolderURL = currentFolderURL
        let capturedWasInGrid = wasInGridBeforeCollage

        showToast("正在合成并保存拼图…")
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let finalCG = ImagePipelineRenderer.shared.renderFinalCGImage(source: source, state: snapshotState) else {
                await MainActor.run { [weak self] in self?.showToast("拼图渲染失败") }
                return
            }
            let encoded: (data: Data, ext: String, finalCG: CGImage)? = {
                if let specEncoded = ImagePipelineRenderer.shared.encodeWithOutputSpec(
                    cgImage: finalCG,
                    preferredExtension: preferredExt,
                    defaultFormat: exportFmt,
                    defaultQuality: exportQual,
                    spec: snapshotState.outputSpec,
                    sourceURL: nil
                ) {
                    let resized = ImagePipelineRenderer.shared.applyOutputSpecResize(to: finalCG, spec: snapshotState.outputSpec)
                    let actualCG: CGImage
                    if CGSize(width: resized.width, height: resized.height) != specEncoded.pixelSize,
                       let src = CGImageSourceCreateWithData(specEncoded.data as CFData, nil),
                       let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                        actualCG = decoded
                    } else {
                        actualCG = resized
                    }
                    return (specEncoded.data, specEncoded.fileExtension, actualCG)
                }
                return nil
            }()
            guard let encoded else {
                await MainActor.run { [weak self] in self?.showToast("拼图编码失败") }
                return
            }

            let df = DateFormatter()
            df.dateFormat = "yyyyMMdd_HHmmss"
            let stamp = df.string(from: Date())
            var destURL = dir.appendingPathComponent("拼图_\(stamp).\(encoded.ext)")
            var counter = 2
            while FileManager.default.fileExists(atPath: destURL.path) {
                destURL = dir.appendingPathComponent("拼图_\(stamp)_\(counter).\(encoded.ext)")
                counter += 1
            }

            do {
                try encoded.data.write(to: destURL, options: .atomic)
                let newEntry = ImageCacheService.shared.makePhotoEntry(for: destURL)
                let newCI = CIImage(cgImage: encoded.finalCG)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    ImageCacheService.shared.invalidateAllCaches(forEntryID: newEntry.id)
                    ImageCacheService.shared.primeCachedCIImage(newCI, forEntryID: newEntry.id)

                    if let folder = capturedFolderURL, folder.standardizedFileURL == dir.standardizedFileURL {
                        self.entries.insert(newEntry, at: 0)
                        if self.sidebarSelection == .captureHistory {
                            self.captureHistoryRawEntries.insert(newEntry, at: 0)
                        }
                        self.rebuildDisplayedGridEntries()
                        if exitAfter {
                            self.teardownCollageMode(returnToGrid: capturedWasInGrid)
                            if capturedWasInGrid {
                                self.gridSelectedEntryID = newEntry.id
                            } else {
                                self.selectImage(at: 0, savePreviousEdit: false)
                            }
                        }
                    } else {
                        if self.sidebarSelection == .captureHistory {
                            self.captureHistoryRawEntries.insert(newEntry, at: 0)
                            self.entries.insert(newEntry, at: 0)
                            self.rebuildDisplayedGridEntries()
                        }
                        if exitAfter {
                            self.teardownCollageMode(returnToGrid: capturedWasInGrid)
                        }
                    }
                    self.showToast("已保存拼图「\(destURL.lastPathComponent)」")
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.showToast("保存拼图失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func teardownCollageMode(returnToGrid: Bool) {
        cancelInlineTextEditing()
        colorPanelBridge?.detach()
        isCollageMode = false
        collageItems.removeAll()
        selectedCollageImageID = nil
        collageCanvasSize = .zero
        activeCollageTemplate = .autoCompact
        isAdvancedEditMode = false
        isAnnotationMode = false
        isEditButtonHighlighted = false
        isComparingOriginal = false
        selectedAnnotationID = nil
        activeSamplerMode = nil
        editState = ImageEditState()
        undoStack.removeAll()
        redoStack.removeAll()
        pendingContinuousUndoState = nil
        preAutoEnhanceAdjustments = nil
        hasBakedSpecApplied = false
        bakedFormatExtension = nil
        loadedAdjustAssetsEntryID = nil
        loadedFilterAssetsEntryID = nil

        if wasSidebarVisibleBeforeAdvancedEdit {
            isSidebarVisible = true
            wasSidebarVisibleBeforeAdvancedEdit = false
        }

        if returnToGrid {
            isGridMode = true
        } else if !entries.isEmpty {
            let safeIdx = max(0, min(preCollageCurrentIndex, entries.count - 1))
            selectImage(at: safeIdx, savePreviousEdit: false)
        }
    }

    struct RecentlyDeletedPhotoItem {
        let entry: PhotoEntry
        let originalIndex: Int
        let originalURL: URL?
        let trashedURL: URL?
        let wasFavorite: Bool
        let savedEditState: ImageEditState?
        let baselineEditState: ImageEditState?
    }

    @Published var recentlyDeletedItems: [RecentlyDeletedPhotoItem] = []
    @Published var showRestoreDeletedButton: Bool = false
    private var restoreButtonDismissTask: Task<Void, Never>?

    func deleteCurrentImage() {
        guard let current = currentEntry else { return }
        trashEntries(withIDs: [current.id])
    }

    func deleteSelectedInGrid() {
        let visibleIDs = Set(displayedGridEntries.map(\.id))
        let idsToDelete: Set<String>
        if isMultiSelectMode && !selectedEntryIDs.isEmpty {
            idsToDelete = selectedEntryIDs.intersection(visibleIDs)
        } else if let gridSelID = gridSelectedEntryID, visibleIDs.contains(gridSelID) {
            idsToDelete = [gridSelID]
        } else if let current = currentEntry, visibleIDs.contains(current.id) {
            idsToDelete = [current.id]
        } else {
            return
        }
        guard !idsToDelete.isEmpty else { return }
        trashEntries(withIDs: idsToDelete)
    }

    private func trashEntries(withIDs idsToDelete: Set<String>) {
        guard !idsToDelete.isEmpty else { return }

        let targetEntries = entries.filter { idsToDelete.contains($0.id) }
        let photoAssets = targetEntries.filter { $0.url == nil && $0.phAssetLocalIdentifier != nil }
        let nonPhotoIDs = Set(targetEntries.filter { !($0.url == nil && $0.phAssetLocalIdentifier != nil) }.map(\.id))

        if !photoAssets.isEmpty {
            let localIDs = photoAssets.compactMap(\.phAssetLocalIdentifier)
            let photoEntryIDs = Set(photoAssets.map(\.id))
            PHPhotoLibrary.shared().performChanges({
                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: localIDs, options: nil)
                PHAssetChangeRequest.deleteAssets(fetched)
            }) { [weak self] success, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if success {
                        self.applyRemovedEntriesAfterDeletion(
                            successfullyDeletedIDs: photoEntryIDs,
                            deletedSnapshots: [],
                            failedCount: 0,
                            successMessage: "已将 \(photoEntryIDs.count) 项移入「照片」最近删除"
                        )
                    } else {
                        let nsErr = error as NSError?
                        // PHPhotosError.userCancelled == 3072
                        if nsErr?.code == 3072 {
                            self.showToast("已取消删除系统照片")
                        } else {
                            self.showToast("删除系统照片失败：\(error?.localizedDescription ?? "未获得授权")")
                        }
                    }
                }
            }
            if nonPhotoIDs.isEmpty { return }
        }

        let effectiveIDs = nonPhotoIDs
        guard !effectiveIDs.isEmpty else { return }

        if !isCollageMode, let prev = currentEntry, !effectiveIDs.contains(prev.id) {
            savedEditStatesByEntryID[prev.id] = editState.isClean ? nil : editState
        } else if !isCollageMode, let cur = currentEntry, effectiveIDs.contains(cur.id), !editState.isClean {
            savedEditStatesByEntryID[cur.id] = editState
        }

        var deletedSnapshots: [RecentlyDeletedPhotoItem] = []
        var successfullyDeletedIDs = Set<String>()
        var failedCount = 0
        for (idx, entry) in entries.enumerated() where effectiveIDs.contains(entry.id) {
            var resultingURL: NSURL?
            if let url = entry.url {
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
                } catch {
                    failedCount += 1
                    continue
                }
            }
            let item = RecentlyDeletedPhotoItem(
                entry: entry,
                originalIndex: idx,
                originalURL: entry.url,
                trashedURL: resultingURL as URL?,
                wasFavorite: favoriteIDs.contains(entry.id),
                savedEditState: savedEditStatesByEntryID[entry.id],
                baselineEditState: sessionBaselineEditStates[entry.id]
            )
            deletedSnapshots.append(item)
            successfullyDeletedIDs.insert(entry.id)
            savedEditStatesByEntryID.removeValue(forKey: entry.id)
            sessionBaselineEditStates.removeValue(forKey: entry.id)
            ImageCacheService.shared.invalidateAllCaches(forEntryID: entry.id)
        }

        guard !successfullyDeletedIDs.isEmpty else {
            if failedCount > 0 {
                showToast("无法将文件移入废纸篓（文件可能只读或被锁定）")
            }
            return
        }

        applyRemovedEntriesAfterDeletion(
            successfullyDeletedIDs: successfullyDeletedIDs,
            deletedSnapshots: deletedSnapshots,
            failedCount: failedCount,
            successMessage: nil
        )
    }

    private func applyRemovedEntriesAfterDeletion(
        successfullyDeletedIDs: Set<String>,
        deletedSnapshots: [RecentlyDeletedPhotoItem],
        failedCount: Int,
        successMessage: String?
    ) {
        let trashedCount = successfullyDeletedIDs.count
        for id in successfullyDeletedIDs {
            savedEditStatesByEntryID.removeValue(forKey: id)
            sessionBaselineEditStates.removeValue(forKey: id)
            ImageCacheService.shared.invalidateAllCaches(forEntryID: id)
        }
        allPhotosLibraryEntries.removeAll { successfullyDeletedIDs.contains($0.id) }
        captureHistoryRawEntries.removeAll { successfullyDeletedIDs.contains($0.id) }
        entries.removeAll { successfullyDeletedIDs.contains($0.id) }
        selectedEntryIDs.subtract(successfullyDeletedIDs)
        selectedEntryOrder.removeAll { successfullyDeletedIDs.contains($0) }
        favoriteIDs.subtract(successfullyDeletedIDs)

        if let restorableID = backgroundRestorableEntryID, successfullyDeletedIDs.contains(restorableID) {
            backgroundRestorableEntryID = nil
            backgroundRestorableEntryURL = nil
        }

        if entries.isEmpty {
            colorPanelBridge?.detach()
            specEstimateTask?.cancel()
            estimatedOutputByteCount = nil
            estimatedOutputPixelSize = .zero
            estimatedOutputFormatLabel = ""
            clearLiveTextOCR()
            clearLivePhoto()
            videoPlayer.stopAndRelease()
            videoEditorState?.cleanup()
            videoEditorState = nil
            isVideoEditMode = false
            isAnnotationMode = false
            isAdvancedEditMode = false
            isEditButtonHighlighted = false
            editState = ImageEditState()
            undoStack.removeAll()
            redoStack.removeAll()
            selectedAnnotationID = nil
            sourceCIImage = nil
            renderedBaseCGImage = nil
            renderedEntryID = nil
            gridSelectedEntryID = nil
        } else {
            let safeIdx = min(currentIndex, entries.count - 1)
            if isGridMode {
                currentIndex = safeIdx
                gridSelectedEntryID = entries[safeIdx].id
            } else {
                selectImage(at: safeIdx, savePreviousEdit: false)
            }
        }

        if isMultiSelectMode && selectedEntryIDs.isEmpty {
            isMultiSelectMode = false
        }

        if !deletedSnapshots.isEmpty {
            recentlyDeletedItems = deletedSnapshots
            withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                showRestoreDeletedButton = true
            }
            scheduleRestoreButtonAutoDismiss()
        }

        if let successMessage {
            showToast(successMessage)
        } else if failedCount > 0 {
            showToast("已移除 \(trashedCount) 项（\(failedCount) 项无法移入废纸篓）")
        } else {
            showToast("已移除 \(trashedCount) 张图片")
        }
    }

    private func scheduleRestoreButtonAutoDismiss() {
        restoreButtonDismissTask?.cancel()
        restoreButtonDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.24)) {
                self.showRestoreDeletedButton = false
            }
            self.recentlyDeletedItems.removeAll()
        }
    }

    func restoreRecentlyDeletedImages() {
        restoreButtonDismissTask?.cancel()
        restoreButtonDismissTask = nil
        let itemsToRestore = recentlyDeletedItems.sorted { $0.originalIndex < $1.originalIndex }
        guard !itemsToRestore.isEmpty else {
            showRestoreDeletedButton = false
            return
        }

        recentlyDeletedItems.removeAll()
        withAnimation(.easeInOut(duration: 0.2)) {
            showRestoreDeletedButton = false
        }

        let fm = FileManager.default
        var restoredCount = 0
        var renamedCount = 0
        var firstRestoredID: String?

        for item in itemsToRestore {
            var restoredEntry = item.entry
            if let origURL = item.originalURL, let trashURL = item.trashedURL {
                if fm.fileExists(atPath: trashURL.path) {
                    var targetURL = origURL
                    if fm.fileExists(atPath: targetURL.path) {
                        // 原路径已存在新文件：绝不覆盖删除，改为自动生成不重名副本恢复
                        let dir = origURL.deletingLastPathComponent()
                        let stem = origURL.deletingPathExtension().lastPathComponent
                        let ext = origURL.pathExtension
                        var suffix = 1
                        while fm.fileExists(atPath: targetURL.path) {
                            let name = ext.isEmpty
                                ? (suffix == 1 ? "\(stem)_已恢复" : "\(stem)_已恢复 \(suffix)")
                                : (suffix == 1 ? "\(stem)_已恢复.\(ext)" : "\(stem)_已恢复 \(suffix).\(ext)")
                            targetURL = dir.appendingPathComponent(name)
                            suffix += 1
                        }
                        renamedCount += 1
                    }
                    do {
                        try fm.moveItem(at: trashURL, to: targetURL)
                        if targetURL.standardizedFileURL != origURL.standardizedFileURL {
                            restoredEntry = item.entry.renamed(to: targetURL)
                        }
                    } catch {
                        continue
                    }
                } else if !fm.fileExists(atPath: origURL.path) {
                    continue
                }
            }

            let targetIdx = min(max(0, item.originalIndex), entries.count)
            entries.insert(restoredEntry, at: targetIdx)
            if sidebarSelection == .captureHistory,
               !captureHistoryRawEntries.contains(where: { $0.id == restoredEntry.id }) {
                let rawIdx = min(max(0, item.originalIndex), captureHistoryRawEntries.count)
                captureHistoryRawEntries.insert(restoredEntry, at: rawIdx)
            }
            if sidebarSelection == .photosLibrary,
               !allPhotosLibraryEntries.contains(where: { $0.id == restoredEntry.id }) {
                let photoIdx = min(max(0, item.originalIndex), allPhotosLibraryEntries.count)
                allPhotosLibraryEntries.insert(restoredEntry, at: photoIdx)
            }
            if item.wasFavorite {
                favoriteIDs.insert(restoredEntry.id)
            }
            if let saved = item.savedEditState {
                savedEditStatesByEntryID[restoredEntry.id] = saved
            }
            if let base = item.baselineEditState {
                sessionBaselineEditStates[restoredEntry.id] = base
            }
            if firstRestoredID == nil {
                firstRestoredID = restoredEntry.id
            }
            restoredCount += 1
        }

        if let firstID = firstRestoredID,
           let restoredIdx = entries.firstIndex(where: { $0.id == firstID }) {
            if isGridMode {
                currentIndex = restoredIdx
                gridSelectedEntryID = firstID
            } else {
                selectImage(at: restoredIdx, savePreviousEdit: false)
            }
        }

        if restoredCount > 0 {
            if renamedCount > 0 {
                showToast("已恢复 \(restoredCount) 张图片（\(renamedCount) 项因原路径已有新文件已自动更名恢复）")
            } else {
                showToast("已恢复 \(restoredCount) 张图片")
            }
        }
    }

    // MARK: - Top Bar Button Actions

    // MARK: - Apple 原生图像缩放逻辑与平滑相对递进

    var zoomPercentageString: String {
        let pct = Int((zoomScale * 100).rounded())
        return "\(pct)%"
    }

    var isZoomAtFit: Bool {
        abs(zoomScale - fitRequestScale) < 0.02
    }

    func zoomToFit() {
        fitRequestToken &+= 1
    }

    func zoomToActualSize() {
        actualSizeRequestToken &+= 1
    }

    func zoomToLevel(_ level: CGFloat) {
        let clamped = max(0.04, min(level, 6.0))
        zoomScale = clamped
        zoomExplicitRequestToken &+= 1
    }

    /// 非线性缩放步进倍率：前三次从适应窗口放大时步幅柔和（+6% -> +8% -> +11%），随后非线性平滑加速，直达最大 600%
    private func nonlinearZoomInFactor(for scale: CGFloat) -> CGFloat {
        let base = max(fitRequestScale, 0.04)
        let rel = scale / base
        if rel < 0.96 {
            return 1.12 + min(0.16, (0.96 - rel) * 0.25)
        } else if rel <= 1.03 {
            return 1.06
        } else if rel <= 1.12 {
            return 1.08
        } else if rel <= 1.25 {
            return 1.11
        } else {
            return 1.15 + min(0.23, (rel - 1.25) * 0.075)
        }
    }

    private func nonlinearZoomOutFactor(for scale: CGFloat) -> CGFloat {
        let base = max(fitRequestScale, 0.04)
        let rel = scale / base
        if rel <= 1.08 {
            return 1.06 + min(0.16, max(0, 1.0 - rel) * 0.25)
        } else if rel <= 1.18 {
            return 1.08
        } else if rel <= 1.32 {
            return 1.11
        } else {
            return 1.15 + min(0.23, (rel - 1.32) * 0.075)
        }
    }

    func stepZoomIn() {
        let factor = nonlinearZoomInFactor(for: zoomScale)
        let target = zoomScale * factor
        if zoomScale < 0.985 && target >= 0.985 && target <= 1.035 {
            zoomToLevel(1.00)
        } else {
            zoomToLevel(min(target, 6.0))
        }
    }

    func stepZoomOut() {
        let factor = nonlinearZoomOutFactor(for: zoomScale)
        let target = zoomScale / factor
        if zoomScale > 1.015 && target <= 1.015 && target >= 0.965 {
            zoomToLevel(1.00)
        } else {
            zoomToLevel(max(target, 0.04))
        }
    }

    func sharingItemsForCurrentImage() -> [Any] {
        guard let entry = currentEntry else { return [] }
        if editState.isClean && !hasBakedSpecApplied, let url = entry.url {
            return [url]
        }
        if let source = sourceCIImage,
           let finalCG = ImagePipelineRenderer.shared.renderFinalCGImage(source: source, state: editState) {
            let size = NSSize(width: finalCG.width, height: finalCG.height)
            return [NSImage(cgImage: finalCG, size: size)]
        }
        if let url = entry.url {
            return [url]
        }
        return []
    }

    func copyCurrentImageToPasteboard() {
        if isCurrentVideo, let url = currentEntry?.url {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([url as NSURL])
            showToast("已复制当前视频")
            return
        }
        guard let source = sourceCIImage,
              let finalCG = ImagePipelineRenderer.shared.renderFinalCGImage(source: source, state: editState) else {
            return
        }
        let specAdjustedCG = editState.outputSpec.resizeMode == .original
            ? finalCG
            : ImagePipelineRenderer.shared.applyOutputSpecResize(to: finalCG, spec: editState.outputSpec)
        let img = NSImage(cgImage: specAdjustedCG, size: NSSize(width: specAdjustedCG.width, height: specAdjustedCG.height))
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([img])
        showToast("已复制到剪贴板")
    }

    func onTapFavoriteButton() {
        guard let id = currentEntry?.id else { return }
        if favoriteIDs.contains(id) {
            favoriteIDs.remove(id)
            showToast("已取消收藏")
        } else {
            favoriteIDs.insert(id)
            showToast("已加入收藏")
        }
    }

    func onTapRotateButton() {
        rotateLeft90()
    }

    func onTapEditButton() {
        if isAdvancedEditMode {
            exitAdvancedEditMode()
        } else {
            enterAdvancedEditMode()
        }
    }

    // MARK: - Advanced Edit Mode (标注 / 调整 / 滤镜 / 裁剪)

    func enterAdvancedEditMode(initialTab: AdvancedEditTab? = nil) {
        guard hasImage, !isCurrentVideo else { return }
        clearLiveTextOCR()
        clearLivePhoto()
        let cameFromAnnotation = isAnnotationMode
        if let entryID = currentEntry?.id, sessionBaselineEditStates[entryID] == nil {
            sessionBaselineEditStates[entryID] = editState
        }

        if cameFromAnnotation {
            commitInlineTextIfNeeded()
            isAnnotationMode = false
            isPenEraserActive = false
            wasSidebarVisibleBeforeAdvancedEdit = wasSidebarVisibleBeforeAnnotation
            wasSidebarVisibleBeforeAnnotation = false
            // 保持所有已编辑元素仍处于可编辑状态，不清除选中项也不自动写盘保存
        } else {
            wasSidebarVisibleBeforeAdvancedEdit = isSidebarVisible
            if isSidebarVisible {
                isSidebarVisible = false
            }
            selectedAnnotationID = nil
        }

        activeSamplerMode = nil
        isComparingOriginal = false
        isInfoExpanded = false
        if let tab = initialTab {
            activeAdvancedTab = tab
        } else if cameFromAnnotation {
            activeAdvancedTab = .markup
        } else {
            activeAdvancedTab = .adjust
        }
        if activeAdvancedTab != .markup {
            colorPanelBridge?.detach()
        }
        if activeAdvancedTab == .crop {
            resetDraftCropRect()
        } else if activeAnnotationTool == .crop {
            activeAnnotationTool = .arrow
        }
        isEditButtonHighlighted = true
        isAdvancedEditMode = true
        refreshAdvancedEditAssetsIfNeeded()
        fitRequestToken += 1
    }

    func exitAdvancedEditMode() {
        if isCollageMode {
            teardownCollageMode(returnToGrid: wasInGridBeforeCollage)
            return
        }
        guard isAdvancedEditMode else { return }
        commitInlineTextIfNeeded()
        if activeAnnotationTool == .crop {
            activeAnnotationTool = .arrow
        }
        activeSamplerMode = nil
        isPenEraserActive = false
        selectedAnnotationID = nil
        isComparingOriginal = false
        colorPanelBridge?.detach()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
            sessionBaselineEditStates.removeValue(forKey: entry.id)
        }
        isAdvancedEditMode = false
        isEditButtonHighlighted = false
        if wasSidebarVisibleBeforeAdvancedEdit {
            isSidebarVisible = true
            wasSidebarVisibleBeforeAdvancedEdit = false
        }
        if imageOpenZoomMode == .actualSize {
            actualSizeRequestToken += 1
        } else {
            fitRequestToken += 1
        }
    }

    func selectAdvancedTab(_ tab: AdvancedEditTab) {
        guard activeAdvancedTab != tab else { return }
        commitInlineTextIfNeeded()
        if tab != .markup {
            selectedAnnotationID = nil
            colorPanelBridge?.detach()
        }
        activeSamplerMode = nil
        isComparingOriginal = false
        if tab == .crop {
            resetDraftCropRect()
        } else if activeAnnotationTool == .crop {
            activeAnnotationTool = .arrow
        }
        activeAdvancedTab = tab
        if tab == .filter || tab == .adjust {
            refreshAdvancedEditAssetsIfNeeded()
        } else if tab == .resize {
            refreshOutputSpecEstimate(immediate: true)
        }
    }

    /// 根据当前所在高级编辑子标签页按需分批生成资产（点击「标注」「裁剪」时不提前渲染滤镜缩略图与直方图）
    func refreshAdvancedEditAssetsIfNeeded() {
        let resolvedID = isCollageMode ? (renderedEntryID ?? "__collage__") : currentEntry?.id
        guard let source = sourceCIImage, let targetEntryID = resolvedID else {
            filterThumbnails = [:]
            lightScrubStrip = []
            colorScrubStrip = []
            bwScrubStrip = []
            histogramData = nil
            return
        }

        switch activeAdvancedTab {
        case .adjust:
            guard loadedAdjustAssetsEntryID != targetEntryID else { return }
            loadedAdjustAssetsEntryID = targetEntryID
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let strips = ImagePipelineRenderer.shared.generateMasterScrubStrips(from: source)
                let hist = ImagePipelineRenderer.shared.computeHistogram(from: source)
                DispatchQueue.main.async {
                    guard let self else { return }
                    let currentID = self.isCollageMode ? (self.renderedEntryID ?? "__collage__") : self.currentEntry?.id
                    guard currentID == targetEntryID else { return }
                    self.lightScrubStrip = strips.light
                    self.colorScrubStrip = strips.color
                    self.bwScrubStrip = strips.bw
                    self.histogramData = hist
                }
            }

        case .filter:
            guard loadedFilterAssetsEntryID != targetEntryID else { return }
            loadedFilterAssetsEntryID = targetEntryID
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let thumbs = ImagePipelineRenderer.shared.generateFilterThumbnails(from: source)
                DispatchQueue.main.async {
                    guard let self else { return }
                    let currentID = self.isCollageMode ? (self.renderedEntryID ?? "__collage__") : self.currentEntry?.id
                    guard currentID == targetEntryID else { return }
                    self.filterThumbnails = thumbs
                }
            }

        case .markup, .crop:
            break
        case .resize:
            refreshOutputSpecEstimate(immediate: true)
        }
    }

    // MARK: - Annotation Mode & Undo/Redo

    func enterAnnotationMode() {
        guard hasImage, !isCurrentVideo, !isAnnotationMode else { return }
        clearLiveTextOCR()
        clearLivePhoto()
        isCropAspectPortrait = false
        if let entryID = currentEntry?.id, sessionBaselineEditStates[entryID] == nil {
            sessionBaselineEditStates[entryID] = editState
        }
        if isAdvancedEditMode {
            isAdvancedEditMode = false
            isEditButtonHighlighted = false
            wasSidebarVisibleBeforeAnnotation = wasSidebarVisibleBeforeAdvancedEdit
            wasSidebarVisibleBeforeAdvancedEdit = false
        } else {
            wasSidebarVisibleBeforeAnnotation = isSidebarVisible
        }
        activeSamplerMode = nil
        isComparingOriginal = false
        activeLineGroupTool = .arrow
        activeShapeGroupTool = .rectangle
        activeBrushGroupTool = .pen
        activeAnnotationTool = .arrow
        isPenEraserActive = false
        annotationColor = RGBAColor.defaultBlue
        isInfoExpanded = false
        isEditButtonHighlighted = false
        if isSidebarVisible {
            isSidebarVisible = false
        }
        isAnnotationMode = true
        fitRequestToken += 1
    }

    func exitAnnotationMode() {
        guard isAnnotationMode else { return }
        commitInlineTextIfNeeded()
        if activeAnnotationTool == .crop {
            activeAnnotationTool = .arrow
        }
        activeSamplerMode = nil
        isComparingOriginal = false
        isPenEraserActive = false
        selectedAnnotationID = nil
        pendingManualStepNumber = nil
        colorPanelBridge?.detach()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
            sessionBaselineEditStates.removeValue(forKey: entry.id)
        }
        isAnnotationMode = false
        if wasSidebarVisibleBeforeAnnotation {
            isSidebarVisible = true
            wasSidebarVisibleBeforeAnnotation = false
        }
        if imageOpenZoomMode == .actualSize {
            actualSizeRequestToken += 1
        } else {
            fitRequestToken += 1
        }
    }

    /// 右上角红色「×」关闭按钮：放弃本次编辑全部未保存更改并返回普通浏览模式
    func abandonEditsAndExit(toastMessage: String? = "已放弃未保存更改") {
        if isCollageMode {
            teardownCollageMode(returnToGrid: wasInGridBeforeCollage)
            if let msg = toastMessage {
                showToast(msg)
            }
            return
        }
        cancelInlineTextEditing()
        let hadEdits = isCurrentImageDirty || !undoStack.isEmpty
        specEstimateTask?.cancel()
        specEstimateRevision &+= 1
        estimatedOutputByteCount = nil
        estimatedOutputPixelSize = .zero
        estimatedOutputFormatLabel = ""
        if (hasBakedSpecApplied || editState.isBackgroundRemoved),
           let orig = (originalUnbakedSourceCIImage ?? backgroundSourceBeforeRemoval) {
            sourceCIImage = orig
            hasBakedSpecApplied = false
            bakedFormatExtension = nil
            backgroundSourceBeforeRemoval = nil
            loadedAdjustAssetsEntryID = nil
            loadedFilterAssetsEntryID = nil
            filterThumbnails = [:]
            lightScrubStrip = []
            colorScrubStrip = []
            bwScrubStrip = []
            histogramData = nil
        }
        if let entryID = currentEntry?.id {
            let baseline = sessionBaselineEditStates.removeValue(forKey: entryID) ?? ImageEditState()
            editState = baseline
            savedEditStatesByEntryID[entryID] = baseline.isClean ? nil : baseline
        } else {
            editState = ImageEditState()
        }
        undoStack.removeAll()
        redoStack.removeAll()
        pendingContinuousUndoState = nil
        preAutoEnhanceAdjustments = nil
        pendingManualStepNumber = nil
        syncNextStepNumberFromAnnotations()
        selectedAnnotationID = nil
        activeSamplerMode = nil
        isPenEraserActive = false
        isComparingOriginal = false
        if activeAnnotationTool == .crop {
            activeAnnotationTool = .arrow
        }
        colorPanelBridge?.detach()
        recomputePreview()

        let restoreSidebar: Bool
        if isAdvancedEditMode {
            restoreSidebar = wasSidebarVisibleBeforeAdvancedEdit
            wasSidebarVisibleBeforeAdvancedEdit = false
        } else {
            restoreSidebar = wasSidebarVisibleBeforeAnnotation
            wasSidebarVisibleBeforeAnnotation = false
        }
        isAnnotationMode = false
        isAdvancedEditMode = false
        isEditButtonHighlighted = false
        if restoreSidebar {
            isSidebarVisible = true
        }
        if imageOpenZoomMode == .actualSize {
            actualSizeRequestToken += 1
        } else {
            fitRequestToken += 1
        }
        if hadEdits, let msg = toastMessage {
            showToast(msg)
        }
    }

    func toggleAnnotationMode() {
        if isAnnotationMode {
            exitAnnotationMode()
        } else {
            enterAnnotationMode()
        }
    }

    @discardableResult
    func renameCurrentEntry(to newTitle: String) -> Bool {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasInvalidControl = trimmed.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || $0.value == 0 }
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains(":"),
              !trimmed.hasPrefix("."),
              !hasInvalidControl,
              trimmed.utf8.count <= 240 else {
            showToast("文件名无效（不能为空、含「/」「:」或控制字符，或超过长度限制）")
            return false
        }
        guard currentIndex >= 0, currentIndex < entries.count else { return false }
        let current = entries[currentIndex]

        if let oldURL = current.url {
            let ext = oldURL.pathExtension
            let typedExt = URL(fileURLWithPath: trimmed).pathExtension.lowercased()
            let extLower = ext.lowercased()
            let sameKindAllowed: Bool = {
                guard !typedExt.isEmpty else { return false }
                if typedExt == extLower { return true }
                if current.mediaKind == .video {
                    return SupportedImages.videoExtensions.contains(typedExt)
                }
                return SupportedImages.imageExtensions.contains(typedExt)
            }()
            let finalName = (sameKindAllowed || ext.isEmpty) ? trimmed : "\(trimmed).\(ext)"
            guard finalName.utf8.count <= 255 else {
                showToast("文件名过长（超过 255 字节）")
                return false
            }
            let newURL = oldURL.deletingLastPathComponent().appendingPathComponent(finalName).standardizedFileURL
            if newURL.path == oldURL.standardizedFileURL.path {
                return true
            }
            let isCaseOnlyRename = newURL.path.lowercased() == oldURL.standardizedFileURL.path.lowercased()
            if !isCaseOnlyRename && FileManager.default.fileExists(atPath: newURL.path) {
                showToast("目标文件名已存在")
                return false
            }
            do {
                if isCaseOnlyRename {
                    let tempURL = oldURL.deletingLastPathComponent()
                        .appendingPathComponent(".plane_rename_\(UUID().uuidString)_\(finalName)")
                    try FileManager.default.moveItem(at: oldURL, to: tempURL)
                    do {
                        try FileManager.default.moveItem(at: tempURL, to: newURL)
                    } catch {
                        try? FileManager.default.moveItem(at: tempURL, to: oldURL)
                        throw error
                    }
                } else {
                    try FileManager.default.moveItem(at: oldURL, to: newURL)
                }
                let updated = current.renamed(to: newURL)
                entries[currentIndex] = updated
                if let rawIdx = captureHistoryRawEntries.firstIndex(where: { $0.id == current.id }) {
                    captureHistoryRawEntries[rawIdx] = updated
                }
                if let photoIdx = allPhotosLibraryEntries.firstIndex(where: { $0.id == current.id }) {
                    allPhotosLibraryEntries[photoIdx] = updated
                }
                if favoriteIDs.contains(current.id) {
                    favoriteIDs.remove(current.id)
                    favoriteIDs.insert(updated.id)
                }
                if selectedEntryIDs.contains(current.id) {
                    selectedEntryIDs.remove(current.id)
                    selectedEntryIDs.insert(updated.id)
                }
                if let ordIdx = selectedEntryOrder.firstIndex(of: current.id) {
                    selectedEntryOrder[ordIdx] = updated.id
                }
                if gridSelectedEntryID == current.id {
                    gridSelectedEntryID = updated.id
                }
                if backgroundRestorableEntryID == current.id {
                    backgroundRestorableEntryID = updated.id
                    backgroundRestorableEntryURL = newURL
                }
                if let saved = savedEditStatesByEntryID.removeValue(forKey: current.id) {
                    savedEditStatesByEntryID[updated.id] = saved
                }
                if let baseline = sessionBaselineEditStates.removeValue(forKey: current.id) {
                    sessionBaselineEditStates[updated.id] = baseline
                }
                if renderedEntryID == current.id { renderedEntryID = updated.id }
                if uneditedCacheEntryID == current.id { uneditedCacheEntryID = updated.id }
                if loadedAdjustAssetsEntryID == current.id { loadedAdjustAssetsEntryID = updated.id }
                if loadedFilterAssetsEntryID == current.id { loadedFilterAssetsEntryID = updated.id }
                ImageCacheService.shared.renameCachedEntry(from: current.id, to: updated.id)
                if current.mediaKind == .video, videoPlayer.currentURL?.standardizedFileURL == oldURL.standardizedFileURL {
                    let wasPlaying = videoPlayer.isPlaying
                    let curTime = videoPlayer.currentCMTime()
                    videoPlayer.load(url: newURL, autoPlay: wasPlaying)
                    if curTime.isNumeric && curTime.seconds > 0 {
                        videoPlayer.seek(to: curTime)
                    }
                }
                showToast("已重命名为「\(finalName)」")
                return true
            } catch {
                showToast("重命名失败：\(error.localizedDescription)")
                return false
            }
        } else if current.phAssetLocalIdentifier != nil {
            showToast("系统「照片」图库不支持直接重命名")
            return false
        } else {
            entries[currentIndex] = current.renamed(toTitle: trimmed)
            showToast("已重命名为「\(trimmed)」")
            return true
        }
    }

    var selectedAnnotation: AnnotationItem? {
        guard let id = selectedAnnotationID else { return nil }
        return editState.annotations.first(where: { $0.id == id })
    }

    func setAnnotationColor(_ color: RGBAColor, recordUndo: Bool = true) {
        if activeAnnotationTool == .pen && isPenEraserActive {
            isPenEraserActive = false
        }
        annotationColor = color
        if colorPanelBridge != nil, NSColorPanel.shared.isVisible, NSColorPanel.shared.color != color.nsColor {
            NSColorPanel.shared.color = color.nsColor
        }
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }) {
            item.color = color
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func setAnnotationLineWidth(_ width: CGFloat, recordUndo: Bool = false) {
        if activeAnnotationTool == .pen && isPenEraserActive {
            isPenEraserActive = false
        }
        let clamped = min(max(width, 0.002), 0.018)
        annotationLineWidthRatio = clamped
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }) {
            item.lineWidthRatio = clamped
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func stepAnnotationLineWidth(delta: CGFloat) {
        let base = selectedAnnotation?.lineWidthRatio ?? annotationLineWidthRatio
        setAnnotationLineWidth(base + delta, recordUndo: true)
    }

    func setAnnotationLineStyle(_ style: AnnotationLineStyle) {
        if activeAnnotationTool == .pen && isPenEraserActive {
            isPenEraserActive = false
        }
        annotationLineStyle = style
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }) {
            item.lineStyle = style
            updateAnnotation(item, recordUndo: true)
        }
    }

    func setAnnotationOpacity(_ opacity: CGFloat, recordUndo: Bool = false) {
        let clamped = min(max(opacity, 0.1), 1.0)
        annotationOpacity = clamped
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }) {
            item.opacity = clamped
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func setAnnotationFillShape(_ filled: Bool) {
        annotationFillShape = filled
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }) {
            switch item.kind {
            case .triangle(let r, _):
                item.kind = .triangle(rect: r, filled: filled)
            case .rectangle(let r, _):
                item.kind = .rectangle(rect: r, filled: filled)
            case .ellipse(let r, _):
                item.kind = .ellipse(rect: r, filled: filled)
            case .star(let r, _):
                item.kind = .star(rect: r, filled: filled)
            default:
                break
            }
            updateAnnotation(item, recordUndo: true)
        }
    }

    func setRectangleCornerRadiusRatio(_ ratio: CGFloat, recordUndo: Bool = false) {
        let clamped = min(max(ratio, 0.0), 0.5)
        rectangleCornerRadiusRatio = clamped
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .rectangle = item.kind {
            item.cornerRadiusRatio = clamped
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func setWatermarkStyle(_ style: WatermarkStyle) {
        watermarkStyle = style
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .watermark(let rect, let text, _, let fontName, let sizeRatio, let rot, let density) = item.kind {
            let nextRect = style == .single
                ? (rect.width > 0.85 ? CGRect(x: 0.34, y: 0.45, width: 0.32, height: 0.10) : rect)
                : CGRect(x: 0, y: 0, width: 1, height: 1)
            item.kind = .watermark(
                rect: nextRect,
                text: text,
                style: style,
                fontName: fontName,
                sizeRatio: sizeRatio,
                rotationDegrees: rot,
                density: density
            )
            updateAnnotation(item, recordUndo: true)
        }
    }

    func setWatermarkText(_ text: String, recordUndo: Bool = false) {
        watermarkText = text
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .watermark(let rect, _, let style, let fontName, let sizeRatio, let rot, let density) = item.kind {
            item.kind = .watermark(
                rect: rect,
                text: text,
                style: style,
                fontName: fontName,
                sizeRatio: sizeRatio,
                rotationDegrees: rot,
                density: density
            )
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func setWatermarkSizeRatio(_ ratio: CGFloat, recordUndo: Bool = false) {
        let clamped = min(max(ratio, 0.016), 0.12)
        watermarkSizeRatio = clamped
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .watermark(let rect, let text, let style, let fontName, _, let rot, let density) = item.kind {
            item.kind = .watermark(
                rect: rect,
                text: text,
                style: style,
                fontName: fontName,
                sizeRatio: clamped,
                rotationDegrees: rot,
                density: density
            )
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func setWatermarkRotationDegrees(_ degrees: Double, recordUndo: Bool = false) {
        let clamped = min(max(degrees, -90.0), 90.0)
        watermarkRotationDegrees = clamped
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .watermark(let rect, let text, let style, let fontName, let sizeRatio, _, let density) = item.kind {
            if style == .single {
                item.rotationDegrees = clamped
                item.kind = .watermark(
                    rect: rect,
                    text: text,
                    style: style,
                    fontName: fontName,
                    sizeRatio: sizeRatio,
                    rotationDegrees: 0,
                    density: density
                )
            } else {
                item.kind = .watermark(
                    rect: rect,
                    text: text,
                    style: style,
                    fontName: fontName,
                    sizeRatio: sizeRatio,
                    rotationDegrees: clamped,
                    density: density
                )
            }
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func setWatermarkOpacity(_ opacity: CGFloat, recordUndo: Bool = false) {
        let clamped = min(max(opacity, 0.05), 1.0)
        watermarkOpacity = clamped
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           item.watermarkAttributes != nil {
            item.opacity = clamped
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func setWatermarkDensity(_ density: CGFloat, recordUndo: Bool = false) {
        let clamped = min(max(density, 0.4), 2.2)
        watermarkDensity = clamped
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .watermark(let rect, let text, let style, let fontName, let sizeRatio, let rot, _) = item.kind {
            item.kind = .watermark(
                rect: rect,
                text: text,
                style: style,
                fontName: fontName,
                sizeRatio: sizeRatio,
                rotationDegrees: rot,
                density: clamped
            )
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func addWatermarkFromPanel() {
        guard hasImage else { return }
        let clean = watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            showToast("请先输入水印文字")
            return
        }
        let rect = watermarkStyle == .single
            ? CGRect(x: 0.34, y: 0.45, width: 0.32, height: 0.10)
            : CGRect(x: 0, y: 0, width: 1, height: 1)
        let isSingle = (watermarkStyle == .single)
        let item = AnnotationItem(
            kind: .watermark(
                rect: rect,
                text: watermarkText,
                style: watermarkStyle,
                fontName: watermarkFontName,
                sizeRatio: watermarkSizeRatio,
                rotationDegrees: isSingle ? 0 : watermarkRotationDegrees,
                density: watermarkDensity
            ),
            color: annotationColor,
            opacity: watermarkOpacity,
            rotationDegrees: isSingle ? watermarkRotationDegrees : 0
        )
        addAnnotation(item)
        selectedAnnotationID = item.id
    }

    func setSpotlightDarkness(_ darkness: CGFloat, recordUndo: Bool = false) {
        let clamped = min(max(darkness, 0.15), 0.90)
        spotlightDarkness = clamped
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .spotlight(let rect, _, let cr) = item.kind {
            item.kind = .spotlight(rect: rect, darkness: clamped, cornerRadiusRatio: cr)
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func setSpotlightCornerRadiusRatio(_ ratio: CGFloat, recordUndo: Bool = false) {
        let clamped = min(max(ratio, 0.0), 0.50)
        spotlightCornerRadiusRatio = clamped
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .spotlight(let rect, let darkness, _) = item.kind {
            item.kind = .spotlight(rect: rect, darkness: darkness, cornerRadiusRatio: clamped)
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func toggleRemoveBackground() {
        guard hasImage, !isCurrentVideo, !isRemovingBackground else { return }
        if editState.isBackgroundRemoved {
            pushUndoSnapshot()
            if let orig = backgroundSourceBeforeRemoval ?? originalUnbakedSourceCIImage {
                sourceCIImage = orig
            }
            editState.isBackgroundRemoved = false
            loadedAdjustAssetsEntryID = nil
            loadedFilterAssetsEntryID = nil
            recomputePreview()
            if isAdvancedEditMode { refreshAdvancedEditAssetsIfNeeded() }
            if let entry = currentEntry {
                savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
            }
            showToast("已恢复原始背景")
            return
        }

        guard let currentSrc = sourceCIImage else { return }
        // 若已有标注或裁剪框，关闭自动裁切以避免已有标注/裁剪坐标漂移
        let allowAutoCrop = editState.annotations.isEmpty && editState.cropRect == nil
        if let cached = cachedRemovedBG, cached.source === currentSrc, cached.allowAutoCrop == allowAutoCrop {
            backgroundSourceBeforeRemoval = currentSrc
            pushUndoSnapshot()
            sourceCIImage = cached.cutout
            editState.isBackgroundRemoved = true
            loadedAdjustAssetsEntryID = nil
            loadedFilterAssetsEntryID = nil
            recomputePreview()
            if isAdvancedEditMode { refreshAdvancedEditAssetsIfNeeded() }
            if let entry = currentEntry {
                savedEditStatesByEntryID[entry.id] = editState
            }
            return
        }

        let targetEntryID = currentEntry?.id
        isRemovingBackground = true
        Task.detached(priority: .userInitiated) { [weak self] in
            let cutout = ImagePipelineRenderer.shared.removeBackground(from: currentSrc, autoCrop: allowAutoCrop)
            await MainActor.run { [weak self] in
                guard let self, self.currentEntry?.id == targetEntryID else {
                    self?.isRemovingBackground = false
                    return
                }
                self.isRemovingBackground = false
                guard let cutout else {
                    self.showToast("未识别到可分离的前景主体")
                    return
                }
                self.backgroundSourceBeforeRemoval = currentSrc
                self.cachedRemovedBG = (currentSrc, allowAutoCrop, cutout)
                self.pushUndoSnapshot()
                self.sourceCIImage = cutout
                self.editState.isBackgroundRemoved = true
                self.loadedAdjustAssetsEntryID = nil
                self.loadedFilterAssetsEntryID = nil
                self.recomputePreview()
                if self.isAdvancedEditMode {
                    self.refreshAdvancedEditAssetsIfNeeded()
                }
                if let entry = self.currentEntry {
                    self.savedEditStatesByEntryID[entry.id] = self.editState
                }
            }
        }
    }

    func selectStepNumberTool(style: StepNumberStyle, specificNumber: Int? = nil) {
        commitInlineTextIfNeeded()
        activeStepStyle = style
        pendingManualStepNumber = specificNumber
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .stepNumber(let center, let existingNum, _, let fontName, let sizeRatio) = item.kind,
           specificNumber == nil {
            item.kind = .stepNumber(
                center: center,
                number: existingNum,
                style: style,
                fontName: fontName,
                sizeRatio: sizeRatio
            )
            updateAnnotation(item, recordUndo: true)
            return
        }
        selectedAnnotationID = nil
        activeAnnotationTool = .stepNumber
    }

    @discardableResult
    func placeStepNumberAnnotation(at normPoint: CGPoint) -> AnnotationItem {
        let num = pendingManualStepNumber ?? nextStepNumber
        let item = AnnotationItem(
            kind: .stepNumber(
                center: normPoint,
                number: num,
                style: activeStepStyle,
                fontName: stepNumberFontName,
                sizeRatio: stepNumberSizeRatio
            ),
            color: annotationColor,
            lineWidthRatio: annotationLineWidthRatio,
            lineStyle: annotationLineStyle,
            opacity: 1.0
        )
        addAnnotation(item)
        selectedAnnotationID = item.id
        pendingManualStepNumber = nil
        syncNextStepNumberFromAnnotations()
        return item
    }

    func setStepNumberFontName(_ fontName: String) {
        stepNumberFontName = fontName
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .stepNumber(let center, let number, let style, _, let sizeRatio) = item.kind {
            item.kind = .stepNumber(center: center, number: number, style: style, fontName: fontName, sizeRatio: sizeRatio)
            updateAnnotation(item, recordUndo: true)
        }
    }

    func setStepNumberSizeRatio(_ ratio: CGFloat, recordUndo: Bool = false) {
        let clamped = min(max(ratio, 0.014), 0.08)
        stepNumberSizeRatio = clamped
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .stepNumber(let center, let number, let style, let fontName, _) = item.kind {
            item.kind = .stepNumber(center: center, number: number, style: style, fontName: fontName, sizeRatio: clamped)
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func stepStepNumberSizeRatio(delta: CGFloat) {
        let base = selectedAnnotation?.stepNumberAttributes?.sizeRatio ?? stepNumberSizeRatio
        setStepNumberSizeRatio(base + delta, recordUndo: true)
    }

    func applyOutputSpecInPlace() {
        commitInlineTextIfNeeded()
        guard let source = sourceCIImage,
              let finalCG = ImagePipelineRenderer.shared.renderFinalCGImage(source: source, state: editState) else {
            return
        }
        let fallbackExt = bakedFormatExtension
            ?? currentEntry?.url?.pathExtension.lowercased()
            ?? imageExportFormat.fileExtension
        let preferExt = fallbackExt.isEmpty ? imageExportFormat.fileExtension : fallbackExt
        guard let encoded = encodeFinalImageData(finalCG, preferredExtension: preferExt) else {
            showToast("规格应用失败")
            return
        }

        pushUndoSnapshot()
        let newCI = CIImage(cgImage: encoded.finalCG)
        sourceCIImage = newCI
        editState = ImageEditState()
        preAutoEnhanceAdjustments = nil
        hasBakedSpecApplied = true
        bakedFormatExtension = encoded.ext
        pendingManualStepNumber = nil
        selectedAnnotationID = nil
        nextStepNumber = 1
        loadedAdjustAssetsEntryID = nil
        loadedFilterAssetsEntryID = nil
        filterThumbnails = [:]
        lightScrubStrip = []
        colorScrubStrip = []
        bwScrubStrip = []
        histogramData = nil
        if let id = currentEntry?.id {
            savedEditStatesByEntryID[id] = nil
        }

        recomputePreview()
        refreshAdvancedEditAssetsIfNeeded()
        estimatedOutputByteCount = encoded.data.count
        estimatedOutputPixelSize = CGSize(width: encoded.finalCG.width, height: encoded.finalCG.height)
        estimatedOutputFormatLabel = encoded.ext.uppercased()
        fitRequestToken += 1
        showToast("已应用规格（\(encoded.finalCG.width) × \(encoded.finalCG.height) · \(encoded.ext.uppercased())）")
    }

    func syncNextStepNumberFromAnnotations() {
        let maxNum = editState.annotations.compactMap { $0.stepNumberAttributes?.number }.max() ?? 0
        nextStepNumber = maxNum + 1
    }

    func updateOutputSpec(_ mutate: (inout ImageOutputSpec) -> Void, recordUndo: Bool = false) {
        if recordUndo {
            pushUndoSnapshot()
        }
        mutate(&editState.outputSpec)
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
        }
        refreshOutputSpecEstimate()
    }

    func resetOutputSpec() {
        guard !editState.outputSpec.isDefault else { return }
        pushUndoSnapshot()
        editState.outputSpec = ImageOutputSpec()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
        }
        refreshOutputSpecEstimate(immediate: true)
        showToast("已恢复默认规格")
    }

    func refreshOutputSpecEstimate(immediate: Bool = false) {
        guard let source = sourceCIImage, !isCurrentVideo else {
            estimatedOutputByteCount = nil
            estimatedOutputPixelSize = .zero
            return
        }
        specEstimateRevision &+= 1
        let rev = specEstimateRevision
        let specSnapshot = editState.outputSpec
        let editSnapshot = editState
        let ext = bakedFormatExtension ?? currentEntry?.url?.pathExtension
        let defaultFmt = imageExportFormat
        let defaultQ = imageExportQuality

        specEstimateTask?.cancel()
        specEstimateTask = Task { @MainActor [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 140_000_000)
            }
            guard !Task.isCancelled, let self, self.specEstimateRevision == rev else { return }
            self.isEstimatingOutputSpec = true
            let result = await Task.detached(priority: .utility) { () -> ImagePipelineRenderer.EncodedSpecOutput? in
                guard let finalCG = ImagePipelineRenderer.shared.renderFinalCGImage(source: source, state: editSnapshot) else {
                    return nil
                }
                return ImagePipelineRenderer.shared.encodeWithOutputSpec(
                    cgImage: finalCG,
                    preferredExtension: ext,
                    defaultFormat: defaultFmt,
                    defaultQuality: defaultQ,
                    spec: specSnapshot
                )
            }.value
            guard !Task.isCancelled, self.specEstimateRevision == rev else { return }
            self.isEstimatingOutputSpec = false
            if let result {
                self.estimatedOutputByteCount = result.data.count
                self.estimatedOutputPixelSize = result.pixelSize
                self.estimatedOutputFormatLabel = result.fileExtension.uppercased()
            } else {
                self.estimatedOutputByteCount = nil
                self.estimatedOutputPixelSize = .zero
                self.estimatedOutputFormatLabel = ""
            }
        }
    }

    func setTextFontName(_ fontName: String) {
        textFontName = fontName
        updateSelectedTextAnnotation { _, fontSize, isBold, isItalic in
            (fontName, fontSize, isBold, isItalic)
        }
    }

    func setTextFontSize(_ size: CGFloat) {
        let clamped = min(max(size, 10), 120)
        textFontSize = clamped
        updateSelectedTextAnnotation { fontName, _, isBold, isItalic in
            (fontName, clamped, isBold, isItalic)
        }
    }

    func stepTextFontSize(delta: CGFloat) {
        let base = selectedAnnotation?.textAttributes?.fontSize ?? textFontSize
        setTextFontSize(base + delta)
    }

    func toggleTextBold() {
        applyRichTextFormatAction(.bold)
    }

    func toggleTextItalic() {
        applyRichTextFormatAction(.italic)
    }

    enum RichTextFormatAction {
        case bold
        case italic
        case underline
        case strikethrough
        case superscript
        case subscriptText
    }

    var hasActiveSyncedText: Bool {
        editingTextNormalizedOrigin != nil || (selectedAnnotation?.textAttributes != nil)
    }

    var syncedTextContent: String {
        if editingTextNormalizedOrigin != nil {
            return editingTextContent
        }
        return selectedAnnotation?.textAttributes?.text ?? ""
    }

    var syncedTextSpans: [TextStyleSpan] {
        if editingTextNormalizedOrigin != nil {
            return editingTextSpans
        }
        return selectedAnnotation?.textAttributes?.spans ?? []
    }

    func updateSyncedText(content: String, spans: [TextStyleSpan], recordUndo: Bool = false) {
        if editingTextNormalizedOrigin != nil {
            editingTextContent = content
            editingTextSpans = spans
            return
        }
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .text(let origin, _, let fontName, let fontSize, let isBold, let isItalic, _) = item.kind {
            item.kind = .text(
                origin: origin,
                text: content,
                fontName: fontName,
                fontSize: fontSize,
                isBold: isBold,
                isItalic: isItalic,
                spans: spans
            )
            updateAnnotation(item, recordUndo: recordUndo)
        }
    }

    func activeRichStyleFlags() -> (bold: Bool, italic: Bool, underline: Bool, strikethrough: Bool, script: TextScriptStyle) {
        if hasActiveSyncedText {
            let text = syncedTextContent
            let utf16Len = (text as NSString).length
            let spans = syncedTextSpans
            let baseBold = selectedAnnotation?.textAttributes?.isBold ?? textIsBold
            let baseItalic = selectedAnnotation?.textAttributes?.isItalic ?? textIsItalic
            if utf16Len > 0 {
                let probeIdx: Int
                if activeTextSelectionRange.location < utf16Len {
                    probeIdx = max(0, activeTextSelectionRange.location)
                } else {
                    probeIdx = max(0, utf16Len - 1)
                }
                if let span = spans.first(where: { probeIdx >= $0.location && probeIdx < ($0.location + $0.length) }) {
                    return (span.isBold, span.isItalic, span.isUnderline, span.isStrikethrough, span.script)
                }
            }
            return (baseBold, baseItalic, false, false, .normal)
        }
        return (textIsBold, textIsItalic, false, false, .normal)
    }

    func applyRichTextFormatAction(_ action: RichTextFormatAction) {
        guard hasActiveSyncedText else {
            if action == .bold { textIsBold.toggle() }
            if action == .italic { textIsItalic.toggle() }
            return
        }

        let currentText = syncedTextContent
        let currentSpans = syncedTextSpans
        let baseFontName = selectedAnnotation?.textAttributes?.fontName ?? textFontName
        let baseFontSize = selectedAnnotation?.textAttributes?.fontSize ?? textFontSize
        let baseBold = selectedAnnotation?.textAttributes?.isBold ?? textIsBold
        let baseItalic = selectedAnnotation?.textAttributes?.isItalic ?? textIsItalic

        let attr = AnnotationRenderer.buildAttributedString(
            text: currentText,
            familyName: baseFontName,
            pointSize: baseFontSize,
            baseBold: baseBold,
            baseItalic: baseItalic,
            spans: currentSpans,
            color: annotationColor.nsColor,
            shadow: nil
        )
        let fullLen = attr.length
        guard fullLen > 0 else {
            if action == .bold { textIsBold.toggle() }
            if action == .italic { textIsItalic.toggle() }
            return
        }

        let sel = activeTextSelectionRange
        let targetRange: NSRange = (sel.length > 0 && sel.location + sel.length <= fullLen)
            ? sel
            : NSRange(location: 0, length: fullLen)

        let existingAttrs = attr.attributes(at: targetRange.location, effectiveRange: nil)
        let curBold = (existingAttrs[AnnotationRenderer.richBoldKey] as? Bool) ?? baseBold
        let curItalic = (existingAttrs[AnnotationRenderer.richItalicKey] as? Bool) ?? baseItalic
        let curUnderline = ((existingAttrs[.underlineStyle] as? Int) ?? 0) != 0
        let curStrike = ((existingAttrs[.strikethroughStyle] as? Int) ?? 0) != 0
        let curScript = TextScriptStyle(rawValue: (existingAttrs[AnnotationRenderer.richScriptKey] as? Int) ?? 0) ?? .normal

        var workingSpans = AnnotationRenderer.extractStyleSpans(from: attr)
        if workingSpans.isEmpty {
            workingSpans = [TextStyleSpan(location: 0, length: fullLen, isBold: baseBold, isItalic: baseItalic)]
        }

        // 在 NSMutableAttributedString 上分段重写属性并提取规范 spans
        let mutable = AnnotationRenderer.buildAttributedString(
            text: currentText,
            familyName: baseFontName,
            pointSize: baseFontSize,
            baseBold: baseBold,
            baseItalic: baseItalic,
            spans: workingSpans,
            color: annotationColor.nsColor,
            shadow: nil
        )

        mutable.enumerateAttributes(in: targetRange, options: []) { attrs, subRange, _ in
            let sBold = (attrs[AnnotationRenderer.richBoldKey] as? Bool) ?? curBold
            let sItalic = (attrs[AnnotationRenderer.richItalicKey] as? Bool) ?? curItalic
            let sUnderline = ((attrs[.underlineStyle] as? Int) ?? 0) != 0
            let sStrike = ((attrs[.strikethroughStyle] as? Int) ?? 0) != 0
            let sScript = TextScriptStyle(rawValue: (attrs[AnnotationRenderer.richScriptKey] as? Int) ?? 0) ?? .normal

            var nextBold = sBold
            var nextItalic = sItalic
            var nextUnderline = sUnderline
            var nextStrike = sStrike
            var nextScript = sScript

            switch action {
            case .bold: nextBold = !curBold
            case .italic: nextItalic = !curItalic
            case .underline: nextUnderline = !curUnderline
            case .strikethrough: nextStrike = !curStrike
            case .superscript: nextScript = (curScript == .superscript) ? .normal : .superscript
            case .subscriptText: nextScript = (curScript == .subscriptText) ? .normal : .subscriptText
            }

            let fontPt = nextScript == .normal ? baseFontSize : max(8.0, baseFontSize * 0.68)
            let updatedFont = AnnotationRenderer.resolvedFont(
                familyName: baseFontName,
                size: fontPt,
                isBold: nextBold,
                isItalic: nextItalic
            )
            mutable.addAttribute(.font, value: updatedFont, range: subRange)
            mutable.addAttribute(AnnotationRenderer.richBoldKey, value: nextBold, range: subRange)
            mutable.addAttribute(AnnotationRenderer.richItalicKey, value: nextItalic, range: subRange)
            mutable.addAttribute(AnnotationRenderer.richScriptKey, value: nextScript.rawValue, range: subRange)
            if nextUnderline {
                mutable.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: subRange)
            } else {
                mutable.removeAttribute(.underlineStyle, range: subRange)
            }
            if nextStrike {
                mutable.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: subRange)
            } else {
                mutable.removeAttribute(.strikethroughStyle, range: subRange)
            }
        }

        let updatedSpans = AnnotationRenderer.extractStyleSpans(from: mutable)
        if targetRange.length == fullLen {
            if action == .bold { textIsBold = !curBold }
            if action == .italic { textIsItalic = !curItalic }
        }
        updateSyncedText(content: currentText, spans: updatedSpans, recordUndo: true)
    }

    private func updateSelectedTextAnnotation(
        _ mutate: (String, CGFloat, Bool, Bool) -> (String, CGFloat, Bool, Bool)
    ) {
        if let id = selectedAnnotationID,
           var item = editState.annotations.first(where: { $0.id == id }),
           case .text(let origin, let text, let fontName, let fontSize, let isBold, let isItalic, let spans) = item.kind {
            let (newName, newSize, newBold, newItalic) = mutate(fontName, fontSize, isBold, isItalic)
            item.kind = .text(
                origin: origin,
                text: text,
                fontName: newName,
                fontSize: newSize,
                isBold: newBold,
                isItalic: newItalic,
                spans: spans
            )
            updateAnnotation(item, recordUndo: true)
        }
    }

    func selectAnnotationTool(_ tool: AnnotationTool) {
        commitInlineTextIfNeeded()
        pendingManualStepNumber = nil
        if tool == .insertImage {
            promptInsertImageOverlay()
            return
        }
        if tool.isLineGroupTool {
            activeLineGroupTool = tool
        }
        if tool.isShapeGroupTool {
            activeShapeGroupTool = tool
        }
        if tool.isBrushGroupTool {
            activeBrushGroupTool = tool
        }
        isPenEraserActive = (tool == .eraser)
        if tool == .crop {
            resetDraftCropRect()
        }
        if tool != .select {
            selectedAnnotationID = nil
        }
        activeAnnotationTool = tool
    }

    func promptInsertImageOverlay() {
        guard hasImage else { return }
        activeInAppImagePickerMode = .annotationInsertImage
    }

    func insertImageOverlays(from urls: [URL]) {
        guard !urls.isEmpty else { return }
        var insertedCount = 0
        for (idx, url) in urls.enumerated() {
            let std = url.standardizedFileURL
            guard let source = CGImageSourceCreateWithURL(std as CFURL, nil),
                  let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: true] as CFDictionary) else {
                continue
            }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let orient = props?[kCGImagePropertyOrientation] as? UInt32 ?? 1
            let orientedCI = CIImage(cgImage: cg).oriented(forExifOrientation: Int32(orient))
            let finalCG = ImagePipelineRenderer.shared.createCGImage(from: orientedCI) ?? cg
            let stagger = CGFloat(idx % 6) * 0.035
            insertImageOverlay(cgImage: finalCG, offsetRatio: CGPoint(x: stagger, y: stagger), silent: true)
            insertedCount += 1
        }
        if insertedCount > 0 {
            showToast(insertedCount == 1 ? "已插入图片" : "已插入 \(insertedCount) 张图片")
        } else {
            showToast("无法读取要插入的图片")
        }
    }

    func insertImageOverlay(from url: URL) {
        insertImageOverlays(from: [url])
    }

    func insertImageOverlay(cgImage: CGImage, offsetRatio: CGPoint = .zero, silent: Bool = false) {
        guard let base = renderedBaseCGImage else { return }
        let baseAspect = CGFloat(max(1, base.width)) / CGFloat(max(1, base.height))
        let overAspect = CGFloat(max(1, cgImage.width)) / CGFloat(max(1, cgImage.height))
        var normW: CGFloat = 0.34
        var normH: CGFloat = normW * baseAspect / overAspect
        if normH > 0.48 {
            normH = 0.48
            normW = normH * overAspect / baseAspect
        }
        let maxX = max(0.04, 1.0 - min(0.92, normW) - 0.04)
        let maxY = max(0.04, 1.0 - min(0.92, normH) - 0.04)
        let rect = CGRect(
            x: min(maxX, max(0.04, 0.5 - normW * 0.5 + offsetRatio.x)),
            y: min(maxY, max(0.04, 0.5 - normH * 0.5 + offsetRatio.y)),
            width: min(0.92, normW),
            height: min(0.92, normH)
        )
        let item = AnnotationItem(
            kind: .imageOverlay(rect: rect, image: OverlayImageWrapper(cgImage: cgImage)),
            color: annotationColor,
            lineWidthRatio: annotationLineWidthRatio,
            opacity: annotationOpacity
        )
        addAnnotation(item)
        selectedAnnotationID = item.id
        activeAnnotationTool = .select
        if !silent {
            showToast("已插入图片")
        }
    }

    func setEraserWidth(_ width: CGFloat) {
        eraserWidthRatio = min(max(width, 0.003), 0.030)
    }

    func stepEraserWidth(delta: CGFloat) {
        setEraserWidth(eraserWidthRatio + delta)
    }

    private func flushPendingContinuousUndoIfNeeded() {
        if let pending = pendingContinuousUndoState {
            pendingContinuousUndoState = nil
            if pending.state != editState {
                undoStack.append(pending)
                if undoStack.count > 60 {
                    undoStack.removeFirst()
                }
                redoStack.removeAll()
            }
        }
    }

    private func makeUndoSnapshot() -> EditUndoSnapshot {
        EditUndoSnapshot(
            state: editState,
            preAutoEnhance: preAutoEnhanceAdjustments,
            sourceCIImage: isCollageMode ? nil : sourceCIImage,
            hasBakedSpec: hasBakedSpecApplied,
            bakedFormatExtension: bakedFormatExtension,
            collageItems: isCollageMode ? collageItems : nil,
            collageCanvasSize: isCollageMode ? collageCanvasSize : nil,
            activeCollageTemplate: isCollageMode ? activeCollageTemplate : nil
        )
    }

    func pushUndoSnapshot() {
        flushPendingContinuousUndoIfNeeded()
        undoStack.append(makeUndoSnapshot())
        if undoStack.count > 60 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }

    func undoAnnotation() {
        commitInlineTextIfNeeded()
        flushPendingContinuousUndoIfNeeded()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(makeUndoSnapshot())
        applyUndoRedoTarget(previous)
    }

    func redoAnnotation() {
        commitInlineTextIfNeeded()
        flushPendingContinuousUndoIfNeeded()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(makeUndoSnapshot())
        applyUndoRedoTarget(next)
    }

    private func applyUndoRedoTarget(_ snapshot: EditUndoSnapshot) {
        let target = snapshot.state
        let collageLayoutChanged = isCollageMode && (
            (snapshot.collageItems != nil && snapshot.collageItems != collageItems) ||
            (snapshot.collageCanvasSize != nil && snapshot.collageCanvasSize != collageCanvasSize)
        )
        let sourceChanged = collageLayoutChanged || (snapshot.sourceCIImage != nil && snapshot.sourceCIImage !== sourceCIImage)
        let geometryChanged =
            sourceChanged ||
            target.rotationQuarterTurns != editState.rotationQuarterTurns ||
            target.flipHorizontal != editState.flipHorizontal ||
            abs(target.freeRotationDegrees - editState.freeRotationDegrees) > 0.01 ||
            abs(target.horizontalPerspective - editState.horizontalPerspective) > 0.001 ||
            abs(target.verticalPerspective - editState.verticalPerspective) > 0.001 ||
            target.cropRect != editState.cropRect
        let renderChanged =
            sourceChanged ||
            geometryChanged ||
            target.adjustments != editState.adjustments ||
            target.filter != editState.filter

        if isCollageMode, let snapCollage = snapshot.collageItems, let snapSize = snapshot.collageCanvasSize {
            collageItems = snapCollage
            collageCanvasSize = snapSize
            activeCollageTemplate = snapshot.activeCollageTemplate
            if let sel = selectedCollageImageID, !collageItems.contains(where: { $0.id == sel }) {
                selectedCollageImageID = collageItems.first?.id
            }
        }
        if !isCollageMode, let snapSource = snapshot.sourceCIImage {
            sourceCIImage = snapSource
        }
        hasBakedSpecApplied = snapshot.hasBakedSpec
        bakedFormatExtension = snapshot.bakedFormatExtension
        editState = target
        preAutoEnhanceAdjustments = snapshot.preAutoEnhance
        pendingManualStepNumber = nil
        selectedAnnotationID = nil
        syncNextStepNumberFromAnnotations()
        if sourceChanged {
            loadedAdjustAssetsEntryID = nil
            loadedFilterAssetsEntryID = nil
        }
        if !isCollageMode, let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
        }
        if collageLayoutChanged {
            rebuildCollageCompositeCanvas(resetBaselineOriginal: true, fitCanvas: false)
        } else if renderChanged {
            recomputePreview()
        }
        if !collageLayoutChanged && sourceChanged && isAdvancedEditMode {
            refreshAdvancedEditAssetsIfNeeded()
        }
        if geometryChanged {
            fitRequestToken += 1
        }
        if isAdvancedEditMode && activeAdvancedTab == .resize {
            refreshOutputSpecEstimate(immediate: true)
        }
    }

    // MARK: - Continuous Adjustment & Filter Operations

    func handleContinuousEditChanged(isEditing: Bool) {
        if isEditing {
            if pendingContinuousUndoState == nil {
                pendingContinuousUndoState = makeUndoSnapshot()
            }
        } else if let initial = pendingContinuousUndoState {
            pendingContinuousUndoState = nil
            if initial.state != editState || initial.hasBakedSpec != hasBakedSpecApplied {
                undoStack.append(initial)
                if undoStack.count > 60 {
                    undoStack.removeFirst()
                }
                redoStack.removeAll()
                if !isCollageMode, let entry = currentEntry {
                    savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
                }
            }
        }
    }

    func applyAdjustmentMutation(_ mutate: (inout ColorAdjustments) -> Void, recordUndo: Bool = false) {
        guard hasImage else { return }
        if recordUndo {
            pushUndoSnapshot()
        }
        mutate(&editState.adjustments)
        recomputePreview()
        if !isCollageMode, let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
        }
    }

    func applyAutoEnhance() {
        guard let source = sourceCIImage else { return }
        pushUndoSnapshot()
        if editState.adjustments.isAutoEnhanced {
            var restored = preAutoEnhanceAdjustments ?? ColorAdjustments()
            restored.isAutoEnhanced = false
            editState.adjustments = restored
            preAutoEnhanceAdjustments = nil
            recomputePreview()
            if !isCollageMode, let entry = currentEntry {
                savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
            }
            if isAdvancedEditMode && activeAdvancedTab == .resize {
                refreshOutputSpecEstimate(immediate: true)
            }
            showToast("已取消自动增强")
        } else {
            preAutoEnhanceAdjustments = editState.adjustments
            var next = ImagePipelineRenderer.shared.computeAutoEnhanceAdjustments(
                from: source,
                preserving: editState.adjustments
            )
            next.isAutoEnhanced = true
            editState.adjustments = next
            recomputePreview()
            if !isCollageMode, let entry = currentEntry {
                savedEditStatesByEntryID[entry.id] = editState
            }
            if isAdvancedEditMode && activeAdvancedTab == .resize {
                refreshOutputSpecEstimate(immediate: true)
            }
            showToast("已应用自动增强")
        }
    }

    // MARK: - Apple Native Live Text & Vision OCR

    func clearLiveTextOCR() {
        ocrAnalysisTask?.cancel()
        ocrAnalysisTask = nil
        isPerformingOCR = false
        isLiveTextOCREnabled = false
        liveTextAnalysis = nil
        ocrExtractedText = ""
        ocrNormalizedTextBoxes = []
    }

    func clearLivePhoto() {
        if let reqID = livePhotoRequestID {
            ImageCacheService.shared.cancelLivePhotoRequest(reqID)
            livePhotoRequestID = nil
        }
        livePhotoTargetEntryID = nil
        if isPlayingLivePhoto { isPlayingLivePhoto = false }
        if currentLivePhoto != nil { currentLivePhoto = nil }
    }

    func loadLivePhotoIfNeeded(for entry: PhotoEntry) {
        clearLivePhoto()
        guard entry.isLivePhoto,
              !isGridMode,
              !isAnnotationMode,
              !isAdvancedEditMode,
              !isPDFStudioMode,
              !isCollageMode else {
            return
        }
        livePhotoTargetEntryID = entry.id
        ImageCacheService.shared.loadLivePhoto(
            for: entry,
            onRequestCreated: { [weak self] reqID in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.livePhotoTargetEntryID == entry.id && self.currentEntry?.id == entry.id {
                        self.livePhotoRequestID = reqID
                    } else {
                        ImageCacheService.shared.cancelLivePhotoRequest(reqID)
                    }
                }
            },
            completion: { [weak self] livePhoto, isFinal in
                Task { @MainActor [weak self] in
                    guard let self, self.livePhotoTargetEntryID == entry.id, self.currentEntry?.id == entry.id else { return }
                    if isFinal {
                        self.livePhotoRequestID = nil
                    }
                    if let livePhoto {
                        self.currentLivePhoto = livePhoto
                    }
                }
            }
        )
    }

    func toggleLiveTextOCR() {
        guard !isCurrentVideo, let cg = renderedBaseCGImage else { return }
        if isLiveTextOCREnabled {
            clearLiveTextOCR()
            return
        }
        clearLivePhoto()

        let targetEntryID = currentEntry?.id
        ocrAnalysisTask?.cancel()
        isLiveTextOCREnabled = true
        isPerformingOCR = true
        liveTextAnalysis = nil
        ocrExtractedText = ""
        ocrNormalizedTextBoxes = []

        ocrAnalysisTask = Task { @MainActor [weak self] in
            guard let self else { return }

            async let visionLayoutTask: NativeCaptureEngine.OCRTextLayoutResult? = try? await NativeCaptureEngine.recognizeTextLayout(in: cg)

            var resolvedAnalysis: ImageAnalysis?
            var resolvedText = ""

            if ImageAnalyzer.isSupported {
                let analyzer = ImageAnalyzer()
                var config = ImageAnalyzer.Configuration([.text, .machineReadableCode])
                config.locales = ["zh-Hans", "zh-Hant", "en-US"]
                if let analysis = try? await analyzer.analyze(cg, orientation: .up, configuration: config) {
                    resolvedAnalysis = analysis
                    resolvedText = analysis.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }

            let visionLayout = await visionLayoutTask
            if resolvedText.isEmpty, let layout = visionLayout {
                resolvedText = layout.text.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            guard !Task.isCancelled, self.currentEntry?.id == targetEntryID, self.isLiveTextOCREnabled else {
                self.isPerformingOCR = false
                return
            }

            self.isPerformingOCR = false
            self.liveTextAnalysis = resolvedAnalysis
            self.ocrExtractedText = resolvedText
            self.ocrNormalizedTextBoxes = visionLayout?.normalizedBoxes ?? []

            if resolvedText.isEmpty
                && self.ocrNormalizedTextBoxes.isEmpty
                && !(resolvedAnalysis?.hasResults(for: [.text, .machineReadableCode]) ?? false) {
                self.isLiveTextOCREnabled = false
            }
        }
    }

    func copyAllRecognizedOCRText() {
        let text = ocrExtractedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast("已复制识别文字（\(text.count) 字）")
    }

    func pinCurrentImageToScreen() {
        guard !isCurrentVideo else { return }
        let finalCG: CGImage? = {
            if let source = sourceCIImage {
                return ImagePipelineRenderer.shared.renderFinalCGImage(source: source, state: editState) ?? renderedBaseCGImage
            }
            return renderedBaseCGImage
        }()
        guard let cg = finalCG else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let url = currentEntry?.url
        QuickAccessManager.shared.pinImageToScreen(
            cgImage: cg,
            fileURL: url,
            scaleFactor: scale,
            sourceEntryID: currentEntry?.id
        )
        // 在 App 内点击钉图：仅关闭当前所属主窗口，绝不误关多窗口中的其他主窗口
        if let mainWin = AppWindowRegistry.shared.window(for: self)
            ?? NSApp.keyWindow
            ?? NSApp.windows.first(where: { $0.identifier?.rawValue == "LiteViewMainWindow" && $0.isVisible }) {
            mainWin.close()
        }
        DispatchQueue.main.async {
            QuickAccessManager.shared.ensurePinnedWindowsOnTopAndCursorsReady()
        }
    }

    func applyAutoForSection(_ section: AdjustmentSectionKind) {
        guard let source = sourceCIImage else { return }
        pushUndoSnapshot()
        editState.adjustments = ImagePipelineRenderer.shared.computeAutoAdjustSection(
            section,
            from: source,
            current: editState.adjustments
        )
        recomputePreview()
        if !isCollageMode, let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
        showToast("已应用「\(section.rawValue)」自动优化")
    }

    func resetAdjustmentsSection(_ section: AdjustmentSectionKind) {
        pushUndoSnapshot()
        switch section {
        case .light: editState.adjustments.resetLight()
        case .color: editState.adjustments.resetColor()
        case .blackAndWhite: editState.adjustments.resetBW()
        case .whiteBalance: editState.adjustments.resetWhiteBalance()
        case .curves: editState.adjustments.resetCurves()
        case .levels: editState.adjustments.resetLevels()
        case .definition: editState.adjustments.resetDefinition()
        case .selectiveColor: editState.adjustments.resetSelectiveColor()
        case .noiseReduction: editState.adjustments.resetNoiseReduction()
        case .sharpen: editState.adjustments.resetSharpen()
        case .vignette: editState.adjustments.resetVignette()
        }
        recomputePreview()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
        }
    }

    func handleCanvasSampledPixel(normPoint: CGPoint, pixelColor: RGBAColor) {
        guard let mode = activeSamplerMode else { return }
        activeSamplerMode = nil
        let r = Double(pixelColor.red)
        let g = Double(pixelColor.green)
        let b = Double(pixelColor.blue)
        let lum = max(0.02, min(0.98, 0.2126 * r + 0.7152 * g + 0.0722 * b))

        pushUndoSnapshot()
        switch mode {
        case .whiteBalanceGray:
            editState.adjustments.whiteBalanceEnabled = true
            editState.adjustments.whiteBalanceMode = .neutralGray
            editState.adjustments.wbWarmth = max(-1.0, min(1.0, (b - r) * 1.45))
            editState.adjustments.wbTint = max(-1.0, min(1.0, (0.5 * (r + b) - g) * 1.5))
            showToast("已按采样中性灰平衡色温")

        case .whiteBalanceSkin:
            editState.adjustments.whiteBalanceEnabled = true
            editState.adjustments.whiteBalanceMode = .skinTone
            // 目标肤色自然偏暖微红：R 略高于 G，G 高于 B
            let targetWarmth = max(-0.85, min(0.85, (b - r + 0.14) * 1.15))
            editState.adjustments.wbWarmth = targetWarmth
            editState.adjustments.wbTint = max(-0.7, min(0.7, (0.5 * (r + b) - g - 0.02) * 1.1))
            showToast("已按采样肤色调整白平衡")

        case .curveBlack:
            editState.adjustments.curvesEnabled = true
            var pts = editState.adjustments.curves.points(for: selectedCurveChannel)
            if !pts.isEmpty {
                pts[0] = CurveControlPoint(x: max(0.0, min(0.45, lum)), y: 0.0)
            }
            editState.adjustments.curves.setPoints(pts, for: selectedCurveChannel)

        case .curveWhite:
            editState.adjustments.curvesEnabled = true
            var pts = editState.adjustments.curves.points(for: selectedCurveChannel)
            if pts.count >= 2 {
                pts[pts.count - 1] = CurveControlPoint(x: max(0.55, min(1.0, lum)), y: 1.0)
            }
            editState.adjustments.curves.setPoints(pts, for: selectedCurveChannel)

        case .curveGray:
            editState.adjustments.curvesEnabled = true
            editState.adjustments.wbWarmth = max(-0.8, min(0.8, (b - r) * 1.25))
            editState.adjustments.whiteBalanceEnabled = true

        case .curvePoint(let ch):
            editState.adjustments.curvesEnabled = true
            let xVal: Double
            switch ch {
            case .rgb: xVal = lum
            case .red: xVal = r
            case .green: xVal = g
            case .blue: xVal = b
            }
            var pts = editState.adjustments.curves.points(for: ch)
            if !pts.contains(where: { abs($0.x - xVal) < 0.06 }) {
                pts.append(CurveControlPoint(x: xVal, y: min(1.0, max(0.0, xVal + 0.04))))
                editState.adjustments.curves.setPoints(pts, for: ch)
            }

        case .selectiveColor:
            let mx = max(r, max(g, b))
            let mn = min(r, min(g, b))
            let d = mx - mn
            var hueDeg = 0.0
            if d > 1e-4 {
                if mx == r { hueDeg = 60.0 * (((g - b) / d).truncatingRemainder(dividingBy: 6.0)) }
                else if mx == g { hueDeg = 60.0 * (((b - r) / d) + 2.0) }
                else { hueDeg = 60.0 * (((r - g) / d) + 4.0) }
                if hueDeg < 0 { hueDeg += 360.0 }
            }
            let closest = SelectiveColorTarget.allCases.min(by: { a, bTarget in
                var da = abs(hueDeg - a.centerHueDegrees); if da > 180 { da = 360 - da }
                var db = abs(hueDeg - bTarget.centerHueDegrees); if db > 180 { db = 360 - db }
                return da < db
            }) ?? .red
            selectedSelectiveColorTarget = closest
            editState.adjustments.selectiveColorEnabled = true
            showToast("已锁定「\(closest.title)」色彩范围")
        }
        recomputePreview()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
    }

    func resetAllAdjustments() {
        guard !editState.adjustments.isDefault else { return }
        pushUndoSnapshot()
        preAutoEnhanceAdjustments = nil
        editState.adjustments = ColorAdjustments()
        recomputePreview()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
        }
        showToast("已还原全部调整")
    }

    func setFilterPreset(_ preset: PhotoFilterPreset) {
        guard editState.filter.preset != preset else { return }
        pushUndoSnapshot()
        editState.filter.preset = preset
        if preset != .none && editState.filter.intensity < 0.05 {
            editState.filter.intensity = 1.0
        }
        recomputePreview()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
        }
    }

    func setFilterIntensity(_ intensity: Double) {
        editState.filter.intensity = max(0.0, min(1.0, intensity))
        recomputePreview()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
        }
    }

    /// 「复制」按钮：直接将当前编辑与标注后的结果图复制到剪贴板，界面保持原状不变
    func executeCopyEditedImage() {
        commitInlineTextIfNeeded()
        copyCurrentImageToPasteboard()
    }

    /// 「保存」按钮：按下后按设置执行并关闭标注或编辑模式回到查看模式
    func executeSaveButton() {
        commitInlineTextIfNeeded()
        if isCollageMode {
            saveCollageOutput(exitAfter: true)
            return
        }
        if swapSaveAndDoneBehavior {
            commitEditsToOriginalFile(exitAfter: true)
        } else {
            saveCopyAlongsideOriginal(exitAfter: true)
        }
    }

    /// 绿色「完成」按钮：按下后按设置执行并关闭标注或编辑模式回到查看模式
    func executeDoneButton() {
        commitInlineTextIfNeeded()
        if isCollageMode {
            saveCollageOutput(exitAfter: true)
            return
        }
        if swapSaveAndDoneBehavior {
            saveCopyAlongsideOriginal(exitAfter: true)
        } else {
            commitEditsToOriginalFile(exitAfter: true)
        }
    }

    private func encodeFinalImageData(
        _ cgImage: CGImage,
        preferredExtension ext: String,
        sourceURL: URL? = nil
    ) -> (data: Data, ext: String, finalCG: CGImage)? {
        if let specEncoded = ImagePipelineRenderer.shared.encodeWithOutputSpec(
            cgImage: cgImage,
            preferredExtension: ext,
            defaultFormat: imageExportFormat,
            defaultQuality: imageExportQuality,
            spec: editState.outputSpec,
            sourceURL: sourceURL ?? currentEntry?.url
        ) {
            let resized = ImagePipelineRenderer.shared.applyOutputSpecResize(to: cgImage, spec: editState.outputSpec)
            let actualCG: CGImage
            if CGSize(width: resized.width, height: resized.height) != specEncoded.pixelSize,
               let src = CGImageSourceCreateWithData(specEncoded.data as CFData, nil),
               let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                actualCG = decoded
            } else {
                actualCG = resized
            }
            return (specEncoded.data, specEncoded.fileExtension, actualCG)
        }
        guard let fallback = encodeImageData(cgImage, forFileExtension: ext) else { return nil }
        return (fallback.data, fallback.ext, cgImage)
    }

    private func encodeImageData(_ cgImage: CGImage, forFileExtension ext: String) -> (data: Data, ext: String)? {
        let lower = ext.lowercased()
        if lower == "heic" || lower == "heif" {
            let data = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
                if CGImageDestinationFinalize(dest) {
                    return (data as Data, lower)
                }
            }
        }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        if lower == "png" {
            guard let d = bitmap.representation(using: .png, properties: [:]) else { return nil }
            return (d, "png")
        } else if lower == "tiff" || lower == "tif" {
            guard let d = bitmap.representation(using: .tiff, properties: [:]) else { return nil }
            return (d, lower)
        } else {
            guard let d = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.94]) else { return nil }
            return (d, (lower == "jpeg" || lower == "jpg") ? lower : "jpg")
        }
    }

    /// 原图与编辑后图片一起放在当前目录
    private func saveCopyAlongsideOriginal(exitAfter: Bool) {
        guard let source = sourceCIImage,
              let finalCG = ImagePipelineRenderer.shared.renderFinalCGImage(source: source, state: editState) else {
            return
        }
        guard let entry = currentEntry, let originalURL = entry.url else {
            exportCurrentEditedImage()
            return
        }

        let dir = originalURL.deletingLastPathComponent()
        let stem = originalURL.deletingPathExtension().lastPathComponent
        let rawExt = (bakedFormatExtension ?? originalURL.pathExtension).lowercased()
        let fallbackExt = ["png", "jpg", "jpeg", "tiff", "tif", "heic", "heif"].contains(rawExt) ? rawExt : "png"

        guard let encoded = encodeFinalImageData(finalCG, preferredExtension: fallbackExt, sourceURL: originalURL) else {
            showToast("图像编码失败")
            return
        }
        let outExt = encoded.ext

        var candidate = dir.appendingPathComponent("\(stem)_已编辑.\(outExt)")
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem)_已编辑 \(counter).\(outExt)")
            counter += 1
        }

        do {
            try encoded.data.write(to: candidate, options: .atomic)
            let newEntry = ImageCacheService.shared.makePhotoEntry(for: candidate)
            let newCI = CIImage(cgImage: encoded.finalCG)
            ImageCacheService.shared.invalidateAllCaches(forEntryID: newEntry.id)
            ImageCacheService.shared.primeCachedCIImage(newCI, forEntryID: newEntry.id)
            let insertAt = min(currentIndex + 1, entries.count)
            entries.insert(newEntry, at: insertAt)
            if sidebarSelection == .captureHistory {
                captureHistoryRawEntries.insert(newEntry, at: 0)
            }
            if exitAfter {
                abandonEditsAndExit(toastMessage: nil)
            } else {
                sessionBaselineEditStates[entry.id] = editState
            }
            showToast("已并存至「\(candidate.lastPathComponent)」")
        } catch {
            showToast("保存失败：\(error.localizedDescription)")
        }
    }

    /// 将编辑内容写入本图；对 RAW / WebP / AVIF / GIF 等不可直接无损覆写格式自动保留原文件并另存 PNG 副本
    private func commitEditsToOriginalFile(exitAfter: Bool) {
        guard let source = sourceCIImage,
              let finalCG = ImagePipelineRenderer.shared.renderFinalCGImage(source: source, state: editState) else {
            return
        }

        if let entry = currentEntry, let targetURL = entry.url {
            let ext = targetURL.pathExtension.lowercased()
            let writableExts: Set<String> = ["png", "jpg", "jpeg", "tiff", "tif", "heic", "heif"]

            // 决策 A1：RAW / WebP / AVIF / 动态 GIF 等非直接覆写格式，保留原文件并在同目录保存不重名 PNG 副本
            if !writableExts.contains(ext) {
                let preferredExt = (bakedFormatExtension ?? "png").lowercased()
                let safeExt = writableExts.contains(preferredExt) ? preferredExt : "png"
                guard let encoded = encodeFinalImageData(finalCG, preferredExtension: safeExt, sourceURL: targetURL) else {
                    showToast("图像编码失败")
                    return
                }
                let dir = targetURL.deletingLastPathComponent()
                let stem = targetURL.deletingPathExtension().lastPathComponent
                var candidate = dir.appendingPathComponent("\(stem)_已编辑.\(encoded.ext)")
                var counter = 2
                while FileManager.default.fileExists(atPath: candidate.path) {
                    candidate = dir.appendingPathComponent("\(stem)_已编辑 \(counter).\(encoded.ext)")
                    counter += 1
                }
                do {
                    try encoded.data.write(to: candidate, options: .atomic)
                    let newEntry = ImageCacheService.shared.makePhotoEntry(for: candidate)
                    let newCI = CIImage(cgImage: encoded.finalCG)
                    ImageCacheService.shared.invalidateAllCaches(forEntryID: newEntry.id)
                    ImageCacheService.shared.primeCachedCIImage(newCI, forEntryID: newEntry.id)
                    let insertAt = min(currentIndex + 1, entries.count)
                    entries.insert(newEntry, at: insertAt)
                    if sidebarSelection == .captureHistory {
                        captureHistoryRawEntries.insert(newEntry, at: 0)
                    }
                    if exitAfter {
                        abandonEditsAndExit(toastMessage: nil)
                    } else {
                        sessionBaselineEditStates[entry.id] = editState
                    }
                    showToast("已保留原文件，并保存为副本「\(candidate.lastPathComponent)」")
                } catch {
                    showToast("保存副本失败：\(error.localizedDescription)")
                }
                return
            }

            let preferredExt = (bakedFormatExtension ?? ext).lowercased()
            let writeExt = writableExts.contains(preferredExt) ? preferredExt : "png"
            guard let encoded = encodeFinalImageData(finalCG, preferredExtension: writeExt, sourceURL: targetURL) else {
                showToast("图像编码失败")
                return
            }
            let sameFormatFamily: Bool = {
                let targetFamily = (ext == "jpeg") ? "jpg" : ((ext == "tif") ? "tiff" : ((ext == "heif") ? "heic" : ext))
                let encodedFamily = (encoded.ext == "jpeg") ? "jpg" : ((encoded.ext == "tif") ? "tiff" : ((encoded.ext == "heif") ? "heic" : encoded.ext))
                return targetFamily == encodedFamily
            }()
            let destURL: URL = sameFormatFamily
                ? targetURL
                : targetURL.deletingPathExtension().appendingPathExtension(encoded.ext).standardizedFileURL
            do {
                try encoded.data.write(to: destURL, options: .atomic)
                if destURL.standardizedFileURL != targetURL.standardizedFileURL {
                    try? FileManager.default.trashItem(at: targetURL, resultingItemURL: nil)
                }
                let updatedMeta = ImageCacheService.shared.makePhotoEntry(for: destURL)
                let newCI = CIImage(cgImage: encoded.finalCG)
                ImageCacheService.shared.invalidateAllCaches(forEntryID: entry.id)
                ImageCacheService.shared.invalidateAllCaches(forEntryID: updatedMeta.id)
                ImageCacheService.shared.primeCachedCIImage(newCI, forEntryID: updatedMeta.id)
                if favoriteIDs.contains(entry.id), updatedMeta.id != entry.id {
                    favoriteIDs.remove(entry.id)
                    favoriteIDs.insert(updatedMeta.id)
                }
                if selectedEntryIDs.contains(entry.id), updatedMeta.id != entry.id {
                    selectedEntryIDs.remove(entry.id)
                    selectedEntryIDs.insert(updatedMeta.id)
                }
                if let ordIdx = selectedEntryOrder.firstIndex(of: entry.id) {
                    selectedEntryOrder[ordIdx] = updatedMeta.id
                }
                if gridSelectedEntryID == entry.id {
                    gridSelectedEntryID = updatedMeta.id
                }
                if backgroundRestorableEntryID == entry.id {
                    backgroundRestorableEntryID = updatedMeta.id
                    backgroundRestorableEntryURL = destURL
                }
                sourceCIImage = newCI
                originalUnbakedSourceCIImage = newCI
                hasBakedSpecApplied = false
                bakedFormatExtension = nil
                renderedBaseCGImage = encoded.finalCG
                renderedEntryID = updatedMeta.id
                uneditedCGImageCache = encoded.finalCG
                uneditedCacheEntryID = updatedMeta.id
                editState = ImageEditState()
                undoStack.removeAll()
                redoStack.removeAll()
                pendingContinuousUndoState = nil
                preAutoEnhanceAdjustments = nil
                pendingManualStepNumber = nil
                nextStepNumber = 1
                savedEditStatesByEntryID.removeValue(forKey: entry.id)
                sessionBaselineEditStates.removeValue(forKey: entry.id)
                savedEditStatesByEntryID[updatedMeta.id] = nil
                sessionBaselineEditStates[updatedMeta.id] = ImageEditState()
                loadedAdjustAssetsEntryID = nil
                loadedFilterAssetsEntryID = nil
                if let idx = entries.firstIndex(where: { $0.id == entry.id }) {
                    entries[idx] = updatedMeta
                }
                if let rawIdx = captureHistoryRawEntries.firstIndex(where: { $0.id == entry.id }) {
                    captureHistoryRawEntries[rawIdx] = updatedMeta
                }
                if exitAfter {
                    sessionBaselineEditStates.removeValue(forKey: updatedMeta.id)
                    if isAnnotationMode { exitAnnotationMode() }
                    if isAdvancedEditMode { exitAdvancedEditMode() }
                } else {
                    refreshAdvancedEditAssetsIfNeeded()
                    if isAdvancedEditMode && activeAdvancedTab == .resize {
                        refreshOutputSpecEstimate(immediate: true)
                    }
                }
            } catch {
                showToast("写入原图失败：\(error.localizedDescription)")
            }
        } else {
            // 系统「照片」图库或内置演示图无本地可覆盖路径：改为弹出另存为对话框，确保编辑真正落盘而不静默丢失
            exportCurrentEditedImage()
        }
    }

    func handleCapturedVideoFrame(_ cgImage: CGImage) {
        switch videoFrameCaptureAction {
        case .openInEditor:
            openCapturedScreenshot(cgImage: cgImage, url: nil)
        case .saveAndQuickAccess:
            let prefs = CapturePreferences.shared
            let fmt = prefs.imageFormat
            let url = prefs.makeOutputURL(
                kind: .screenshot,
                ext: fmt.fileExtension,
                context: CaptureContext(appName: "PlaneVideo", windowTitle: nil, pixelWidth: cgImage.width, pixelHeight: cgImage.height)
            )
            let ok = NativeCaptureEngine.writeImageFile(cgImage, to: url, format: fmt, scaleFactor: 1.0, lossyQuality: prefs.jpegQuality)
            if ok {
                let record = CaptureRecord(
                    id: UUID(),
                    kind: .screenshot,
                    url: url,
                    thumbnailCGImage: cgImage,
                    fullCGImage: cgImage,
                    pixelWidth: cgImage.width,
                    pixelHeight: cgImage.height,
                    scaleFactor: 1.0,
                    durationSeconds: nil,
                    colorSpaceName: "Display Color",
                    capturedAt: Date()
                )
                QuickAccessManager.shared.presentCapture(record)
                showToast("已截取并保存「\(url.lastPathComponent)」")
            } else {
                openCapturedScreenshot(cgImage: cgImage, url: nil)
            }
        }
    }

    func exportCurrentEditedImage() {
        commitInlineTextIfNeeded()
        if isCurrentVideo, let srcURL = currentEntry?.url {
            let stem = srcURL.deletingPathExtension().lastPathComponent
            let ext = srcURL.pathExtension
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = "\(stem)-副本.\(ext)"
            let handleVideoSave: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
                guard resp == .OK, let dest = panel.url else { return }
                if dest.standardizedFileURL == srcURL.standardizedFileURL {
                    Task { @MainActor in
                        self?.showToast("已保留原视频「\(dest.lastPathComponent)」")
                    }
                    return
                }
                self?.showToast("正在另存视频…")
                Task.detached(priority: .userInitiated) { [weak self] in
                    let fm = FileManager.default
                    let tempStage = dest.deletingLastPathComponent()
                        .appendingPathComponent(".plane_video_copy_\(UUID().uuidString)_\(dest.lastPathComponent)")
                    do {
                        try fm.copyItem(at: srcURL, to: tempStage)
                        if fm.fileExists(atPath: dest.path) {
                            _ = try fm.replaceItemAt(dest, withItemAt: tempStage)
                        } else {
                            try fm.moveItem(at: tempStage, to: dest)
                        }
                        await MainActor.run { [weak self] in
                            self?.showToast("已另存至「\(dest.lastPathComponent)」")
                        }
                    } catch {
                        try? fm.removeItem(at: tempStage)
                        await MainActor.run { [weak self] in
                            self?.showToast("另存失败：\(error.localizedDescription)")
                        }
                    }
                }
            }
            if let window = AppWindowRegistry.shared.window(for: self) ?? NSApp.keyWindow {
                panel.beginSheetModal(for: window, completionHandler: handleVideoSave)
            } else {
                handleVideoSave(panel.runModal())
            }
            return
        }

        guard let source = sourceCIImage,
              let finalCG = ImagePipelineRenderer.shared.renderFinalCGImage(source: source, state: editState) else {
            return
        }
        let fmt = imageExportFormat
        let baseName: String = {
            if isCollageMode {
                let df = DateFormatter()
                df.dateFormat = "yyyyMMdd_HHmmss"
                return "拼图_\(df.string(from: Date()))"
            }
            return currentEntry.map { URL(fileURLWithPath: $0.title).deletingPathExtension().lastPathComponent } ?? "Plane-Edited"
        }()
        let specSnapshot = editState.outputSpec
        let origExt = bakedFormatExtension ?? currentEntry?.url?.pathExtension
        let currentURLSnapshot = isCollageMode ? nil : currentEntry?.url?.standardizedFileURL
        let currentEntryIDSnapshot = isCollageMode ? nil : currentEntry?.id
        let defaultExt: String = {
            switch specSnapshot.formatOption {
            case .matchOriginal:
                let cleanOrig = (origExt ?? "").lowercased()
                return ["png", "jpg", "jpeg", "heic", "tiff", "tif"].contains(cleanOrig) ? cleanOrig : fmt.fileExtension
            case .jpeg: return "jpg"
            case .png: return "png"
            case .heic: return "heic"
            case .tiff: return "tiff"
            }
        }()

        let panel = NSSavePanel()
        panel.allowedContentTypes = [fmt.utType, .jpeg, .png, .heic, .tiff]
        panel.nameFieldStringValue = isCollageMode ? "\(baseName).\(defaultExt)" : "\(baseName)-编辑.\(defaultExt)"
        panel.canCreateDirectories = true

        let quality = imageExportQuality
        let wasEditing = isAnnotationMode || isAdvancedEditMode
        let handleSave: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let chosenExt = url.pathExtension.lowercased()
            var customSpec = specSnapshot
            switch chosenExt {
            case "png": customSpec.formatOption = .png
            case "heic", "heif": customSpec.formatOption = .heic
            case "tiff", "tif": customSpec.formatOption = .tiff
            case "jpg", "jpeg": customSpec.formatOption = .jpeg
            default: break
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let encodedSpec = ImagePipelineRenderer.shared.encodeWithOutputSpec(
                    cgImage: finalCG,
                    preferredExtension: chosenExt,
                    defaultFormat: fmt,
                    defaultQuality: quality,
                    spec: customSpec
                )
                let ok: Bool
                if let encoded = encodedSpec {
                    ok = (try? encoded.data.write(to: url, options: .atomic)) != nil
                } else {
                    let chosenFormat: CaptureImageFormat = (chosenExt == "png") ? .png : ((chosenExt == "heic") ? .heic : .jpeg)
                    ok = NativeCaptureEngine.writeImageFile(finalCG, to: url, format: chosenFormat, scaleFactor: 1.0, lossyQuality: quality)
                }

                if ok {
                    let replacedCurrent = (currentURLSnapshot != nil && url.standardizedFileURL == currentURLSnapshot)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if replacedCurrent, let curID = currentEntryIDSnapshot {
                            let reloadedCI = ImageCacheService.shared.makePhotoEntry(for: url)
                            ImageCacheService.shared.invalidateAllCaches(forEntryID: curID)
                            let freshCI = ImageCacheService.shared.loadCIImage(for: reloadedCI) ?? CIImage(cgImage: finalCG)
                            ImageCacheService.shared.primeCachedCIImage(freshCI, forEntryID: curID)
                            self.sourceCIImage = freshCI
                            self.originalUnbakedSourceCIImage = freshCI
                            self.backgroundSourceBeforeRemoval = nil
                            self.cachedRemovedBG = nil
                            self.hasBakedSpecApplied = false
                            self.bakedFormatExtension = nil
                            self.loadedAdjustAssetsEntryID = nil
                            self.loadedFilterAssetsEntryID = nil
                            self.undoStack.removeAll()
                            self.redoStack.removeAll()
                            self.pendingContinuousUndoState = nil
                            self.preAutoEnhanceAdjustments = nil
                            self.uneditedCGImageCache = ImagePipelineRenderer.shared.createCGImage(from: freshCI)
                            self.uneditedCacheEntryID = curID
                            if let idx = self.entries.firstIndex(where: { $0.id == curID }) {
                                self.entries[idx] = reloadedCI
                            }
                            self.savedEditStatesByEntryID[curID] = nil
                            self.sessionBaselineEditStates.removeValue(forKey: curID)
                            self.editState = ImageEditState()
                            self.recomputePreview()
                        }
                        if wasEditing {
                            if replacedCurrent {
                                if self.isAnnotationMode { self.exitAnnotationMode() }
                                if self.isAdvancedEditMode { self.exitAdvancedEditMode() }
                            } else {
                                self.abandonEditsAndExit(toastMessage: nil)
                            }
                        }
                        self.showToast("已另存至「\(url.lastPathComponent)」")
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.showToast("保存文件失败")
                    }
                }
            }
        }
        if let window = AppWindowRegistry.shared.window(for: self) ?? NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handleSave)
        } else {
            handleSave(panel.runModal())
        }
    }

    // MARK: - 移动到目标文件夹 / 另存为 PDF（含高级多页选项）/ 打印

    func moveCurrentImageToFolder() {
        guard let current = currentEntry, let srcURL = current.url else {
            showToast("当前图像尚未关联本地文件")
            return
        }
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = false
        openPanel.canChooseDirectories = true
        openPanel.canCreateDirectories = true
        openPanel.allowsMultipleSelection = false
        openPanel.prompt = "移动到此处"
        openPanel.message = "选择「\(srcURL.lastPathComponent)」要移动到的目标文件夹"
        if let dir = currentFolderURL {
            openPanel.directoryURL = dir
        }

        let handleChoice: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let destFolder = openPanel.url else { return }
            let srcParent = srcURL.deletingLastPathComponent().standardizedFileURL
            if destFolder.standardizedFileURL == srcParent {
                self.showToast("图片已在目标文件夹中")
                return
            }

            let fm = FileManager.default
            var destURL = destFolder.appendingPathComponent(srcURL.lastPathComponent)
            var shouldReplaceExisting = false
            if fm.fileExists(atPath: destURL.path) {
                let alert = NSAlert()
                alert.messageText = "目标文件夹中已存在「\(srcURL.lastPathComponent)」"
                alert.informativeText = "请选择保留两个文件，还是替换目标位置中的现有文件。"
                alert.addButton(withTitle: "保留两者")
                alert.addButton(withTitle: "替换原文件")
                alert.addButton(withTitle: "取消")
                let choice = alert.runModal()
                if choice == .alertThirdButtonReturn {
                    return
                } else if choice == .alertSecondButtonReturn {
                    shouldReplaceExisting = true
                } else {
                    let stem = srcURL.deletingPathExtension().lastPathComponent
                    let ext = srcURL.pathExtension
                    var suffix = 2
                    while fm.fileExists(atPath: destURL.path) {
                        let name = ext.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(ext)"
                        destURL = destFolder.appendingPathComponent(name)
                        suffix += 1
                    }
                }
            }

            do {
                if shouldReplaceExisting {
                    // 安全原子替换：先备份目标文件，若移动失败自动回滚，成功后再把旧文件移入废纸篓
                    let backupURL = destFolder.appendingPathComponent(".plane_replace_backup_\(UUID().uuidString)_\(destURL.lastPathComponent)")
                    try fm.moveItem(at: destURL, to: backupURL)
                    do {
                        try fm.moveItem(at: srcURL, to: destURL)
                        try? fm.trashItem(at: backupURL, resultingItemURL: nil)
                    } catch {
                        try? fm.moveItem(at: backupURL, to: destURL)
                        throw error
                    }
                } else {
                    try fm.moveItem(at: srcURL, to: destURL)
                }
                let movedID = current.id
                self.savedEditStatesByEntryID.removeValue(forKey: movedID)
                self.sessionBaselineEditStates.removeValue(forKey: movedID)
                ImageCacheService.shared.invalidateAllCaches(forEntryID: movedID)
                self.entries.removeAll { $0.id == movedID }
                self.captureHistoryRawEntries.removeAll { $0.id == movedID }
                self.allPhotosLibraryEntries.removeAll { $0.id == movedID }
                self.selectedEntryIDs.remove(movedID)
                self.selectedEntryOrder.removeAll { $0 == movedID }
                self.favoriteIDs.remove(movedID)
                if self.backgroundRestorableEntryID == movedID {
                    self.backgroundRestorableEntryID = nil
                    self.backgroundRestorableEntryURL = nil
                }

                if self.entries.isEmpty {
                    self.colorPanelBridge?.detach()
                    self.clearLiveTextOCR()
                    self.clearLivePhoto()
                    self.videoPlayer.stopAndRelease()
                    self.isAnnotationMode = false
                    self.isAdvancedEditMode = false
                    self.isEditButtonHighlighted = false
                    self.editState = ImageEditState()
                    self.undoStack.removeAll()
                    self.redoStack.removeAll()
                    self.hasBakedSpecApplied = false
                    self.bakedFormatExtension = nil
                    self.sourceCIImage = nil
                    self.renderedBaseCGImage = nil
                    self.renderedEntryID = nil
                    self.gridSelectedEntryID = nil
                } else {
                    let safeIdx = min(self.currentIndex, self.entries.count - 1)
                    if self.isGridMode {
                        self.currentIndex = safeIdx
                        self.gridSelectedEntryID = self.entries[safeIdx].id
                    } else {
                        self.selectImage(at: safeIdx, savePreviousEdit: false)
                    }
                }
                self.showToast("已移动至「\(destFolder.lastPathComponent)」")
            } catch {
                self.showToast("移动失败：\(error.localizedDescription)")
            }
        }

        if let window = AppWindowRegistry.shared.window(for: self) ?? NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) {
            openPanel.beginSheetModal(for: window, completionHandler: handleChoice)
        } else {
            handleChoice(openPanel.runModal())
        }
    }

    func printCurrentImage() {
        commitInlineTextIfNeeded()
        guard let source = sourceCIImage,
              let finalCG = ImagePipelineRenderer.shared.renderFinalCGImage(source: source, state: editState) else {
            showToast("当前没有可打印的图像")
            return
        }
        let title = currentEntry?.title ?? "Plane-图像"
        var page = PDFStudioPage(sizePreset: .a4, orientation: finalCG.width > finalCG.height ? .landscape : .portrait, marginPt: 20, items: [])
        var item = PDFPlacedImageItem(title: title, sourceURL: currentEntry?.url, originalCGImage: finalCG)
        item.normalizedFrame = PDFStudioState.fittedNormalizedFrame(
            imageAspect: item.effectiveAspectRatio,
            pageSize: page.pageSizePoints,
            marginPt: page.marginPt
        )
        page.items = [item]
        if !PDFStudioExporter.printPages([page], jobTitle: title) {
            showToast("无法打开系统打印对话框")
        }
    }

    func saveCurrentImageAsPDF() {
        commitInlineTextIfNeeded()
        guard let source = sourceCIImage,
              let finalCG = ImagePipelineRenderer.shared.renderFinalCGImage(source: source, state: editState) else {
            showToast("当前没有可导出的图像")
            return
        }

        let baseName = currentEntry.map { URL(fileURLWithPath: $0.title).deletingPathExtension().lastPathComponent } ?? "Plane-图像"
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(baseName).pdf"
        panel.prompt = "存储 PDF"

        // 原生系统保存面板底部附加栏：纸张快速选择 + 「高级选项…」进入多页 PDF 排版编辑器
        var selectedQuickPreset: PDFPageSizePreset = .a4
        var selectedQuickOrientation: PDFPageOrientation = finalCG.width > finalCG.height ? .landscape : .portrait
        var wantsAdvancedStudio = false

        final class PDFQuickAccessoryHandler: NSObject {
            let onPresetChange: (Int) -> Void
            let onOpenAdvanced: () -> Void
            init(onPresetChange: @escaping (Int) -> Void, onOpenAdvanced: @escaping () -> Void) {
                self.onPresetChange = onPresetChange
                self.onOpenAdvanced = onOpenAdvanced
            }
            @objc func presetChanged(_ sender: NSPopUpButton) {
                onPresetChange(sender.indexOfSelectedItem)
            }
            @objc func openAdvancedClicked(_ sender: NSButton) {
                onOpenAdvanced()
            }
        }

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 54))
        let label = NSTextField(labelWithString: "页面规格：")
        label.font = .systemFont(ofSize: 12.5, weight: .medium)
        label.frame = NSRect(x: 12, y: 18, width: 68, height: 20)
        accessory.addSubview(label)

        let popup = NSPopUpButton(frame: NSRect(x: 82, y: 14, width: 178, height: 26), pullsDown: false)
        popup.addItems(withTitles: [
            "自适应图片尺寸（无边距）",
            "A4 纵向 (210×297mm)",
            "A4 横向 (297×210mm)",
            "US Letter 纵向"
        ])
        popup.selectItem(at: 0)
        selectedQuickPreset = .fitImage
        selectedQuickOrientation = .portrait
        accessory.addSubview(popup)

        let advButton = NSButton(title: "高级选项…", target: nil, action: nil)
        advButton.bezelStyle = .rounded
        advButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "高级选项")
        advButton.imagePosition = .imageLeading
        advButton.toolTip = "打开多页 PDF 高级排版模式：自定义页面尺寸、自由调整图片大小与位置、增加页面、插入多图、调整/滤镜/裁剪与打印"
        advButton.frame = NSRect(x: 274, y: 13, width: 174, height: 28)
        accessory.addSubview(advButton)

        let handler = PDFQuickAccessoryHandler(
            onPresetChange: { idx in
                switch idx {
                case 0:
                    selectedQuickPreset = .fitImage
                    selectedQuickOrientation = .portrait
                case 1:
                    selectedQuickPreset = .a4
                    selectedQuickOrientation = .portrait
                case 2:
                    selectedQuickPreset = .a4
                    selectedQuickOrientation = .landscape
                default:
                    selectedQuickPreset = .letter
                    selectedQuickOrientation = .portrait
                }
            },
            onOpenAdvanced: { [weak panel] in
                wantsAdvancedStudio = true
                panel?.cancel(nil)
            }
        )
        popup.target = handler
        popup.action = #selector(PDFQuickAccessoryHandler.presetChanged(_:))
        advButton.target = handler
        advButton.action = #selector(PDFQuickAccessoryHandler.openAdvancedClicked(_:))
        // 保持 handler 与 accessory 同生命周期
        objc_setAssociatedObject(accessory, "PlanePDFQuickAccessoryHandler", handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        panel.accessoryView = accessory

        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            if wantsAdvancedStudio {
                let targetPreset: PDFPageSizePreset = (selectedQuickPreset == .fitImage) ? .a4 : selectedQuickPreset
                self.enterPDFStudioMode(defaultPreset: targetPreset)
                return
            }
            guard response == .OK, let destURL = panel.url else { return }
            do {
                try PDFStudioExporter.writeSinglePagePDF(
                    cgImage: finalCG,
                    preset: selectedQuickPreset,
                    orientation: selectedQuickOrientation,
                    marginPt: selectedQuickPreset == .fitImage ? 0 : 28,
                    to: destURL
                )
                self.showToast("已保存 PDF「\(destURL.lastPathComponent)」")
            } catch {
                self.showToast("导出 PDF 失败：\(error.localizedDescription)")
            }
        }

        if let window = AppWindowRegistry.shared.window(for: self) ?? NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    func enterPDFStudioModeFromGridSelection(defaultPreset: PDFPageSizePreset = .a4) {
        let allSelected = displayedGridEntries.filter { selectedEntryIDs.contains($0.id) }
        let skippedVideos = allSelected.filter { $0.mediaKind != .image }.count
        let visibleImages = displayedGridEntries.filter { $0.mediaKind == .image }
        let byID = Dictionary(uniqueKeysWithValues: visibleImages.map { ($0.id, $0) })
        var orderedEntries: [PhotoEntry] = selectedEntryOrder.compactMap { byID[$0] }
        let included = Set(orderedEntries.map(\.id))
        for e in visibleImages where selectedEntryIDs.contains(e.id) && !included.contains(e.id) {
            orderedEntries.append(e)
        }

        guard !orderedEntries.isEmpty else {
            showToast(skippedVideos > 0 ? "高级 PDF 仅支持图片（已跳过视频）" : "请至少选择 1 张图片生成高级 PDF")
            return
        }

        showToast("正在载入 \(orderedEntries.count) 张图片到 PDF 工作台…")
        Task.detached(priority: .userInitiated) { [weak self] in
            var loadedImages: [(image: CGImage, title: String, sourceURL: URL?)] = []
            var failedCount = 0
            for entry in orderedEntries {
                let cg: CGImage? = {
                    if let url = entry.url, let capped = PDFStudioState.loadCGImage(from: url) {
                        return capped
                    }
                    if let ci = ImageCacheService.shared.loadCIImage(for: entry) {
                        return ImagePipelineRenderer.shared.createCGImage(from: ci)
                    }
                    return nil
                }()
                if let cg {
                    loadedImages.append((image: cg, title: entry.title, sourceURL: entry.url))
                } else {
                    failedCount += 1
                }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                guard !loadedImages.isEmpty else {
                    self.showToast("未能加载选中图片")
                    return
                }

                self.wasInGridBeforePDFStudio = self.isGridMode
                self.wasSidebarVisibleBeforePDFStudio = self.isSidebarVisible
                if self.isSidebarVisible {
                    self.isSidebarVisible = false
                }
                self.isPDFSelectionMode = false
                self.isCollageSelectionMode = false
                self.isMultiSelectMode = false
                self.selectedEntryIDs.removeAll()
                self.selectedEntryOrder.removeAll()
                self.isInfoExpanded = false
                self.isGridMode = false
                self.isAnnotationMode = false
                self.isAdvancedEditMode = false
                self.isCollageMode = false
                self.isEditButtonHighlighted = false
                self.clearLiveTextOCR()
                self.clearLivePhoto()

                let ctx = self.makeInAppImagePickerContext()
                let studio = PDFStudioState(
                    initialImages: loadedImages,
                    currentFolderURL: ctx.currentFolderURL,
                    folderImageEntries: self.entries,
                    pinnedFolderURLs: ctx.pinnedFolderURLs,
                    favoriteImageURLs: ctx.favoriteImageURLs,
                    captureHistoryRootURL: ctx.captureHistoryRootURL,
                    captureHistorySubfolders: ctx.captureHistorySubfolders,
                    isPhotosSidebarVisible: ctx.isPhotosSidebarVisible,
                    defaultPreset: defaultPreset
                )
                self.pdfStudioState = studio
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    self.isPDFStudioMode = true
                }
                let totalSkipped = skippedVideos + failedCount
                if totalSkipped > 0 {
                    self.showToast("已载入 \(loadedImages.count) 页（跳过 \(totalSkipped) 项视频或损坏文件）")
                }
            }
        }
    }

    func enterPDFStudioMode(defaultPreset: PDFPageSizePreset = .a4) {
        commitInlineTextIfNeeded()
        let baseCG: CGImage?
        let passedEditState: ImageEditState
        if editState.isBackgroundRemoved || hasBakedSpecApplied, let curSrc = sourceCIImage {
            baseCG = ImagePipelineRenderer.shared.createCGImage(from: curSrc)
            var cleanFlagState = editState
            cleanFlagState.isBackgroundRemoved = false
            passedEditState = cleanFlagState
        } else if let source = originalUnbakedSourceCIImage ?? sourceCIImage {
            baseCG = ImagePipelineRenderer.shared.createCGImage(from: source)
            passedEditState = editState
        } else {
            baseCG = nil
            passedEditState = editState
        }
        guard let baseCG else {
            showToast("请先打开一张图片再进入 PDF 排版模式")
            return
        }

        wasInGridBeforePDFStudio = false
        wasSidebarVisibleBeforePDFStudio = isSidebarVisible
        if isSidebarVisible {
            isSidebarVisible = false
        }
        isInfoExpanded = false
        isGridMode = false
        isAnnotationMode = false
        isAdvancedEditMode = false
        isCollageMode = false
        isEditButtonHighlighted = false
        clearLiveTextOCR()
        clearLivePhoto()

        let ctx = makeInAppImagePickerContext()
        let title = currentEntry?.title ?? "Plane-图像"
        let studio = PDFStudioState(
            initialImage: baseCG,
            title: title,
            sourceURL: currentEntry?.url,
            currentFolderURL: currentFolderURL,
            folderImageEntries: entries,
            pinnedFolderURLs: ctx.pinnedFolderURLs,
            favoriteImageURLs: ctx.favoriteImageURLs,
            captureHistoryRootURL: ctx.captureHistoryRootURL,
            captureHistorySubfolders: ctx.captureHistorySubfolders,
            isPhotosSidebarVisible: ctx.isPhotosSidebarVisible,
            initialEditState: passedEditState,
            defaultPreset: defaultPreset
        )
        pdfStudioState = studio
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            isPDFStudioMode = true
        }
    }

    func exitPDFStudioMode() {
        pdfStudioState?.detachColorPanelIfNeeded()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
            isPDFStudioMode = false
        }
        pdfStudioState = nil
        if wasInGridBeforePDFStudio {
            isGridMode = true
            wasInGridBeforePDFStudio = false
        }
        if wasSidebarVisibleBeforePDFStudio {
            isSidebarVisible = true
            wasSidebarVisibleBeforePDFStudio = false
        }
        LiteViewMemoryReclaimer.scheduleDeepReclaim()
    }

    func addAnnotation(_ item: AnnotationItem) {
        pushUndoSnapshot()
        editState.annotations.append(item)
        if !isCollageMode, let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
    }

    func updateAnnotation(_ item: AnnotationItem, recordUndo: Bool) {
        guard let idx = editState.annotations.firstIndex(where: { $0.id == item.id }) else { return }
        if recordUndo {
            pushUndoSnapshot()
        }
        editState.annotations[idx] = item
        if !isCollageMode, let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
    }

    func deleteAnnotation(id: UUID) {
        guard editState.annotations.contains(where: { $0.id == id }) else { return }
        pushUndoSnapshot()
        editState.annotations.removeAll { $0.id == id }
        if selectedAnnotationID == id {
            selectedAnnotationID = nil
        }
        syncNextStepNumberFromAnnotations()
        if !isCollageMode, let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
        }
    }

    func deleteSelectedAnnotation() {
        if let id = selectedAnnotationID {
            deleteAnnotation(id: id)
        } else if isCollageMode && selectedCollageImageID != nil {
            deleteSelectedCollageImage()
        }
    }

    func beginInlineTextEditing(at normalizedPoint: CGPoint, existingItem: AnnotationItem? = nil) {
        if let existing = existingItem, case .text(let origin, let text, let fontName, let fontSize, let isBold, let isItalic, let spans) = existing.kind {
            editingTextExistingID = existing.id
            editingTextContent = text
            editingTextSpans = spans
            editingTextNormalizedOrigin = origin
            activeTextSelectionRange = NSRange(location: (text as NSString).length, length: 0)
            annotationColor = existing.color
            textFontName = fontName
            textFontSize = fontSize
            textIsBold = isBold
            textIsItalic = isItalic
        } else {
            editingTextExistingID = nil
            editingTextContent = ""
            editingTextSpans = []
            editingTextNormalizedOrigin = normalizedPoint
            activeTextSelectionRange = NSRange(location: 0, length: 0)
        }
    }

    func commitInlineTextIfNeeded() {
        guard let origin = editingTextNormalizedOrigin else { return }
        let rawContent = editingTextContent
        let trimmedForEmptyCheck = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingID = editingTextExistingID
        let spansSnapshot = editingTextSpans

        editingTextNormalizedOrigin = nil
        editingTextContent = ""
        editingTextSpans = []
        editingTextExistingID = nil
        activeTextSelectionRange = NSRange(location: 0, length: 0)

        if let id = existingID {
            if trimmedForEmptyCheck.isEmpty {
                pushUndoSnapshot()
                editState.annotations.removeAll { $0.id == id }
            } else if var item = editState.annotations.first(where: { $0.id == id }) {
                let proposedKind: AnnotationKind = .text(
                    origin: origin,
                    text: rawContent,
                    fontName: textFontName,
                    fontSize: textFontSize,
                    isBold: textIsBold,
                    isItalic: textIsItalic,
                    spans: spansSnapshot
                )
                let changed = (item.kind != proposedKind || item.color != annotationColor)
                guard changed else { return }
                pushUndoSnapshot()
                item.kind = proposedKind
                item.color = annotationColor
                if let idx = editState.annotations.firstIndex(where: { $0.id == id }) {
                    editState.annotations[idx] = item
                }
            }
            if !isCollageMode, let entry = currentEntry {
                savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
            }
        } else if !trimmedForEmptyCheck.isEmpty {
            let item = AnnotationItem(
                kind: .text(
                    origin: origin,
                    text: rawContent,
                    fontName: textFontName,
                    fontSize: textFontSize,
                    isBold: textIsBold,
                    isItalic: textIsItalic,
                    spans: spansSnapshot
                ),
                color: annotationColor,
                lineWidthRatio: annotationLineWidthRatio,
                lineStyle: annotationLineStyle,
                opacity: 1.0
            )
            addAnnotation(item)
        }
    }

    func cancelInlineTextEditing() {
        editingTextNormalizedOrigin = nil
        editingTextContent = ""
        editingTextSpans = []
        editingTextExistingID = nil
        activeTextSelectionRange = NSRange(location: 0, length: 0)
    }

    func rotateLeft90() {
        guard hasImage else { return }
        clearLiveTextOCR()
        pushUndoSnapshot()
        editState.rotateLeft90()
        recomputePreview()
        fitRequestToken += 1
        if isAdvancedEditMode && activeAdvancedTab == .resize {
            refreshOutputSpecEstimate(immediate: true)
        }
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
    }

    func rotateRight90() {
        guard hasImage else { return }
        clearLiveTextOCR()
        pushUndoSnapshot()
        editState.rotateRight90()
        recomputePreview()
        fitRequestToken += 1
        if isAdvancedEditMode && activeAdvancedTab == .resize {
            refreshOutputSpecEstimate(immediate: true)
        }
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
    }

    func flipHorizontal() {
        guard hasImage else { return }
        clearLiveTextOCR()
        pushUndoSnapshot()
        editState.toggleFlipHorizontal()
        recomputePreview()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
    }

    func flipVertical() {
        guard hasImage else { return }
        clearLiveTextOCR()
        pushUndoSnapshot()
        editState.toggleFlipVertical()
        recomputePreview()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
    }

    func setFreeRotationDegrees(_ degrees: Double, recordUndo: Bool) {
        guard hasImage else { return }
        let clamped = max(-180.0, min(180.0, degrees))
        if recordUndo {
            pushUndoSnapshot()
        }
        editState.freeRotationDegrees = clamped
        recomputePreview()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
    }

    func setHorizontalPerspective(_ value: Double, recordUndo: Bool) {
        guard hasImage else { return }
        let clamped = max(-1.0, min(1.0, value))
        if recordUndo {
            pushUndoSnapshot()
        }
        editState.horizontalPerspective = clamped
        recomputePreview()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
    }

    func setVerticalPerspective(_ value: Double, recordUndo: Bool) {
        guard hasImage else { return }
        let clamped = max(-1.0, min(1.0, value))
        if recordUndo {
            pushUndoSnapshot()
        }
        editState.verticalPerspective = clamped
        recomputePreview()
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
    }

    func setCropAspectPreset(_ preset: CropAspectPreset) {
        cropAspectPreset = preset
        guard let rawRatio = preset.ratio, let cg = renderedBaseCGImage, cg.width > 0, cg.height > 0 else {
            return
        }
        let targetRatio = isCropAspectPortrait ? (1.0 / rawRatio) : rawRatio
        let imgAspect = CGFloat(cg.width) / CGFloat(cg.height)
        // 在归一化坐标系中，rectRatio = (w * imgW) / (h * imgH) = (w/h) * imgAspect
        let normRatio = targetRatio / imgAspect
        let center = CGPoint(x: draftCropRect.midX, y: draftCropRect.midY)
        var w = draftCropRect.width
        var h = w / normRatio
        if h > 0.92 {
            h = 0.92
            w = h * normRatio
        }
        if w > 0.92 {
            w = 0.92
            h = w / normRatio
        }
        let x = max(0.02, min(0.98 - w, center.x - w * 0.5))
        let y = max(0.02, min(0.98 - h, center.y - h * 0.5))
        draftCropRect = CGRect(x: x, y: y, width: w, height: h)
    }

    func toggleCropAspectOrientation() {
        isCropAspectPortrait.toggle()
        if cropAspectPreset != .free && cropAspectPreset != .square {
            setCropAspectPreset(cropAspectPreset)
        }
    }

    func resetDraftCropRect() {
        cropAspectPreset = .free
        draftCropRect = CGRect(x: 0.06, y: 0.06, width: 0.88, height: 0.88)
    }

    /// 裁剪与旋转重置按钮：同时重置裁剪框、比例预设、自由旋转角度、90°旋转、透视失真与镜像翻转
    func resetCropAndRotation() {
        guard hasImage else { return }
        let hasGeometryChange =
            editState.rotationQuarterTurns % 4 != 0 ||
            editState.flipHorizontal ||
            abs(editState.freeRotationDegrees) > 0.001 ||
            abs(editState.horizontalPerspective) > 0.001 ||
            abs(editState.verticalPerspective) > 0.001 ||
            editState.cropRect != nil

        if hasGeometryChange {
            pushUndoSnapshot()
            if editState.flipHorizontal {
                editState.toggleFlipHorizontal()
            }
            while editState.rotationQuarterTurns % 4 != 0 {
                editState.rotateRight90()
            }
            editState.resetCropAndPerspectiveKeepingAnnotations()
            recomputePreview()
            fitRequestToken += 1
            if isAdvancedEditMode && activeAdvancedTab == .resize {
                refreshOutputSpecEstimate(immediate: true)
            }
            if let entry = currentEntry {
                savedEditStatesByEntryID[entry.id] = editState.isClean ? nil : editState
            }
        }
        isCropAspectPortrait = false
        resetDraftCropRect()
    }

    func applyDraftCrop() {
        guard hasImage else { return }
        pushUndoSnapshot()
        editState.applySubCrop(draftCropRect)
        recomputePreview()
        fitRequestToken += 1
        if isAdvancedEditMode {
            resetDraftCropRect()
            if activeAdvancedTab == .resize {
                refreshOutputSpecEstimate(immediate: true)
            }
        } else {
            activeAnnotationTool = .pen
        }
        if let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = editState
        }
        showToast("已应用裁剪")
    }

    func resetAllEditsForCurrentImage() {
        guard isCurrentImageDirty else { return }
        pushUndoSnapshot()
        if let orig = originalUnbakedSourceCIImage {
            sourceCIImage = orig
        }
        backgroundSourceBeforeRemoval = nil
        cachedRemovedBG = nil
        hasBakedSpecApplied = false
        bakedFormatExtension = nil
        loadedAdjustAssetsEntryID = nil
        loadedFilterAssetsEntryID = nil
        preAutoEnhanceAdjustments = nil
        editState = ImageEditState()
        selectedAnnotationID = nil
        pendingManualStepNumber = nil
        nextStepNumber = 1
        recomputePreview()
        refreshAdvancedEditAssetsIfNeeded()
        refreshOutputSpecEstimate(immediate: true)
        fitRequestToken += 1
        if !isCollageMode, let entry = currentEntry {
            savedEditStatesByEntryID[entry.id] = nil
        }
        showToast("已还原全部编辑")
    }

    func recomputePreview() {
        guard let source = sourceCIImage else {
            renderedBaseCGImage = nil
            return
        }
        let baseCI = ImagePipelineRenderer.shared.renderBaseCIImage(source: source, state: editState)
        renderedBaseCGImage = ImagePipelineRenderer.shared.createCGImage(from: baseCI)
    }

    // MARK: - 视频编辑器（剪辑 / 运镜 / 变速 / 画布 / 导出）

    func enterVideoEditMode() {
        guard isCurrentVideo, let url = currentEntry?.url else {
            showToast("仅支持编辑本地视频文件")
            return
        }
        guard !isVideoEditMode else { return }

        let initialTime = videoPlayer.currentCMTime()
        let initialMuted = videoPlayer.isMuted
        videoPlayer.stopAndRelease()

        wasSidebarVisibleBeforeVideoEdit = isSidebarVisible
        if isSidebarVisible {
            isSidebarVisible = false
        }
        isInfoExpanded = false

        let editor = VideoEditorState(
            url: url,
            initialTime: initialTime.isNumeric ? initialTime : .zero,
            isMuted: initialMuted
        )
        editor.onCancelExport = { [weak self] in
            self?.cancelVideoExport()
        }
        videoEditorState = editor
        isVideoEditMode = true
    }

    func cancelVideoExport() {
        videoExportTask?.cancel()
        videoExportTask = nil
        videoEditorState?.isExporting = false
        videoEditorState?.exportProgress = 0
        showToast("已取消视频导出")
    }

    func abandonVideoEditsAndExit() {
        let hadUnsaved = videoEditorState?.hasUnsavedChanges ?? false
        exitVideoEditMode(reloadingURL: currentEntry?.url)
        if hadUnsaved {
            showToast("已放弃未保存更改")
        }
    }

    private func exitVideoEditMode(reloadingURL: URL?) {
        videoExportTask?.cancel()
        videoExportTask = nil
        videoEditorState?.cleanup()
        videoEditorState = nil
        isVideoEditMode = false
        if wasSidebarVisibleBeforeVideoEdit {
            isSidebarVisible = true
            wasSidebarVisibleBeforeVideoEdit = false
        }
        if let reloadURL = reloadingURL, isCurrentVideo {
            videoPlayer.load(url: reloadURL, autoPlay: videoAutoPlay)
        }
    }

    func resetAllEditsForCurrentVideo() {
        guard let editor = videoEditorState, editor.hasUnsavedChanges else { return }
        editor.resetAllEdits()
        showToast("已还原全部视频编辑")
    }

    func captureCurrentVideoEditorFrame() {
        guard let editor = videoEditorState else { return }
        Task { @MainActor [weak self] in
            guard let self, let cg = await editor.captureCurrentFrameCGImage() else { return }
            self.handleCapturedVideoFrame(cg)
        }
    }

    func executeVideoSaveButton() {
        if swapSaveAndDoneBehavior {
            commitVideoEditsToOriginalFile(exitAfter: true)
        } else {
            saveVideoCopyToFolder(exitAfter: true)
        }
    }

    func executeVideoDoneButton() {
        if swapSaveAndDoneBehavior {
            saveVideoCopyToFolder(exitAfter: true)
        } else {
            commitVideoEditsToOriginalFile(exitAfter: true)
        }
    }

    func exportVideoAsDialog() {
        guard let editor = videoEditorState, !editor.isExporting else { return }
        editor.pause()

        let stem = editor.sourceURL.deletingPathExtension().lastPathComponent
        let fmt = editor.exportSettings.format
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        if editor.isGIF {
            panel.allowedContentTypes = [.gif]
            panel.nameFieldStringValue = "\(stem)-编辑.gif"
        } else {
            panel.allowedContentTypes = [fmt.utType, .mpeg4Movie, .quickTimeMovie]
            panel.nameFieldStringValue = "\(stem)-编辑.\(fmt.fileExtension)"
        }

        let handle: (NSApplication.ModalResponse) -> Void = { [weak self, weak editor] resp in
            guard let self, let editor, resp == .OK, let targetURL = panel.url else { return }
            let ext = targetURL.pathExtension.lowercased()
            if !editor.isGIF {
                editor.exportSettings.format = (ext == "mov") ? .mov : .mp4
            }
            self.performVideoExport(editor: editor, destinationURL: targetURL, overwriteOriginal: false, exitAfter: false)
        }

        if let window = AppWindowRegistry.shared.window(for: self) ?? NSApp.keyWindow ?? NSApp.windows.first {
            panel.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(panel.runModal())
        }
    }

    func saveVideoCopyToFolder(exitAfter: Bool = false) {
        guard let editor = videoEditorState, !editor.isExporting else { return }
        editor.pause()
        performVideoExport(editor: editor, destinationURL: nil, overwriteOriginal: false, exitAfter: exitAfter)
    }

    func commitVideoEditsToOriginalFile(exitAfter: Bool) {
        guard let editor = videoEditorState, !editor.isExporting else { return }
        editor.pause()
        if !editor.hasUnsavedChanges {
            if exitAfter {
                exitVideoEditMode(reloadingURL: editor.sourceURL)
                showToast("已退出视频编辑")
            }
            return
        }
        performVideoExport(editor: editor, destinationURL: nil, overwriteOriginal: true, exitAfter: exitAfter)
    }

    private func performVideoExport(
        editor: VideoEditorState,
        destinationURL: URL?,
        overwriteOriginal: Bool,
        exitAfter: Bool
    ) {
        editor.isExporting = true
        editor.exportProgress = 0
        editor.exportStatusMessage = overwriteOriginal ? "正在渲染并保存到原视频..." : "正在渲染导出视频..."

        videoExportTask?.cancel()
        videoExportTask = Task { @MainActor [weak self, weak editor] in
            guard let self, let editor, !Task.isCancelled else { return }
            let snapshot = await editor.makeExportSnapshot()
            guard !Task.isCancelled, self.videoEditorState === editor else {
                editor.isExporting = false
                return
            }
            let progressBox: @Sendable (Float) -> Void = { [weak self, weak editor] p in
                Task { @MainActor [weak self, weak editor] in
                    guard let self, let editor, self.videoEditorState === editor else { return }
                    editor.exportProgress = p
                }
            }
            do {
                let outputURL: URL
                if let explicit = destinationURL {
                    try await VideoEditorExporter.export(snapshot: snapshot, to: explicit, progress: progressBox)
                    outputURL = explicit
                } else if overwriteOriginal {
                    outputURL = try await VideoEditorExporter.replaceOriginal(snapshot: snapshot, progress: progressBox)
                } else {
                    outputURL = try await VideoEditorExporter.saveAsCopy(snapshot: snapshot, progress: progressBox)
                }

                guard !Task.isCancelled, self.videoEditorState === editor else {
                    editor.isExporting = false
                    return
                }
                editor.isExporting = false
                editor.exportProgress = 1.0

                if overwriteOriginal {
                    let updatedMeta = ImageCacheService.shared.makePhotoEntry(for: outputURL)
                    if let current = self.currentEntry,
                       let idx = self.entries.firstIndex(where: { $0.id == current.id }) {
                        self.entries[idx] = updatedMeta
                        if let rawIdx = self.captureHistoryRawEntries.firstIndex(where: { $0.id == current.id }) {
                            self.captureHistoryRawEntries[rawIdx] = updatedMeta
                        }
                        if self.favoriteIDs.contains(current.id), updatedMeta.id != current.id {
                            self.favoriteIDs.remove(current.id)
                            self.favoriteIDs.insert(updatedMeta.id)
                        }
                        if self.selectedEntryIDs.contains(current.id), updatedMeta.id != current.id {
                            self.selectedEntryIDs.remove(current.id)
                            self.selectedEntryIDs.insert(updatedMeta.id)
                        }
                        if let ordIdx = self.selectedEntryOrder.firstIndex(of: current.id) {
                            self.selectedEntryOrder[ordIdx] = updatedMeta.id
                        }
                        if self.gridSelectedEntryID == current.id {
                            self.gridSelectedEntryID = updatedMeta.id
                        }
                        if self.backgroundRestorableEntryID == current.id {
                            self.backgroundRestorableEntryID = updatedMeta.id
                            self.backgroundRestorableEntryURL = outputURL
                        }
                        ImageCacheService.shared.invalidateAllCaches(forEntryID: current.id)
                    }
                    ImageCacheService.shared.invalidateAllCaches(forEntryID: updatedMeta.id)
                    if exitAfter {
                        self.exitVideoEditMode(reloadingURL: outputURL)
                    } else {
                        // 重新装载最新编辑后视频作为新基准（已把静音烧录，基准从未静音干净起点开始）
                        editor.cleanup()
                        let reloaded = VideoEditorState(url: outputURL, isMuted: false)
                        reloaded.onCancelExport = { [weak self] in
                            self?.cancelVideoExport()
                        }
                        self.videoEditorState = reloaded
                    }
                    self.showToast("已保存视频更改「\(outputURL.lastPathComponent)」")
                } else {
                    let sameFolder = outputURL.deletingLastPathComponent().standardizedFileURL == self.currentFolderURL?.standardizedFileURL
                    if sameFolder || destinationURL == nil {
                        let newEntry = ImageCacheService.shared.makePhotoEntry(for: outputURL)
                        if !self.entries.contains(where: { $0.url?.standardizedFileURL == outputURL.standardizedFileURL }) {
                            let insertAt = min(self.currentIndex + 1, self.entries.count)
                            self.entries.insert(newEntry, at: insertAt)
                        }
                        if self.sidebarSelection == .captureHistory,
                           !self.captureHistoryRawEntries.contains(where: { $0.id == newEntry.id }) {
                            self.captureHistoryRawEntries.insert(newEntry, at: 0)
                        }
                    }
                    if exitAfter {
                        self.exitVideoEditMode(reloadingURL: self.currentEntry?.url)
                    }
                    self.showToast("已导出视频「\(outputURL.lastPathComponent)」")
                }
            } catch is CancellationError {
                editor.isExporting = false
                editor.exportProgress = 0
            } catch {
                editor.isExporting = false
                if !Task.isCancelled {
                    self.showToast("视频导出失败：\(error.localizedDescription)")
                }
            }
        }
    }

    func showToast(_ message: String) {
        statusToast = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled {
                statusToast = nil
            }
        }
    }

    /// 打开 macOS 原生系统颜色面板（NSColorPanel），并将实时取色同步回当前标注工具
    func openSystemColorPanel() {
        let bridge = colorPanelBridge ?? SystemColorPanelBridge(viewModel: self)
        colorPanelBridge = bridge
        SystemColorPanelBridge.activeOwner = bridge
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = (selectedAnnotation?.color ?? annotationColor).nsColor
        panel.setTarget(bridge)
        panel.setAction(#selector(SystemColorPanelBridge.colorPanelChanged(_:)))
        panel.orderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
private final class SystemColorPanelBridge: NSObject {
    static weak var activeOwner: SystemColorPanelBridge?
    weak var viewModel: AppViewModel?
    private var settleTask: Task<Void, Never>?

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    @objc func colorPanelChanged(_ sender: NSColorPanel) {
        guard Self.activeOwner === self, let vm = viewModel, vm.isCanvasAnnotationInteractive else { return }
        vm.handleContinuousEditChanged(isEditing: true)
        vm.setAnnotationColor(RGBAColor(nsColor: sender.color), recordUndo: false)
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak vm] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            vm?.handleContinuousEditChanged(isEditing: false)
        }
    }

    func detach() {
        settleTask?.cancel()
        settleTask = nil
        viewModel?.handleContinuousEditChanged(isEditing: false)
        guard Self.activeOwner === self else { return }
        Self.activeOwner = nil
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }
}

extension AppViewModel: PictureAdjustmentHost {
    var hostAdjustments: ColorAdjustments { editState.adjustments }
    var hostFilter: FilterSettings { editState.filter }
    var supportsCanvasSampling: Bool { true }
}
