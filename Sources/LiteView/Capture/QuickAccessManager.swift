//
//  QuickAccessManager.swift
//  LiteView
//
//  Snapzy-style bottom-right floating Quick Access preview stack & high-DPI
//  Pin-to-Screen floating windows. Clicking a screenshot opens in LiteView's
//  native viewer/editor; clicking a recording opens in LiteView's VideoPlayerView
//  or launches macOS 27 SCRecordingEditor.
//

import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum QuickAccessProcessingState: Equatable {
    case idle
    case processing(progress: Double)
    case failed
}

@MainActor
final class QuickAccessManager: ObservableObject {
    static let shared = QuickAccessManager()

    @Published private(set) var items: [CaptureRecord] = []
    @Published private(set) var recentHistory: [CaptureRecord] = []
    @Published private(set) var processingStates: [UUID: QuickAccessProcessingState] = [:]
    @Published var isMenuBarPopoverVisible: Bool = false

    var onOpenRecordInLiteView: ((CaptureRecord) -> Void)?
    var onOpenRecordInAnnotationMode: ((CaptureRecord) -> Void)?
    var onToggleFavoriteRecord: ((CaptureRecord) -> Bool)?
    var isRecordFavorited: ((CaptureRecord) -> Bool)?
    var onNotifyToast: ((String) -> Void)?

    private var stackPanel: NSPanel?
    private var stackHostingView: NSHostingView<QuickAccessStackView>?
    private var dismissTasks: [UUID: Task<Void, Never>] = [:]
    private var hoveredIDs: Set<UUID> = []
    private var pinWindows: [UUID: PinnedScreenshotWindow] = [:]

    private init() {
        let nc = NotificationCenter.default
        let winEvents: [Notification.Name] = [
            NSWindow.didBecomeMainNotification,
            NSWindow.didResignMainNotification,
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification
        ]
        for evt in winEvents {
            nc.addObserver(forName: evt, object: nil, queue: .main) { [weak self] notif in
                guard let self else { return }
                if let win = notif.object as? NSWindow,
                   win.identifier?.rawValue == "LiteViewMainWindow" {
                    let isClosing = (notif.name == NSWindow.willCloseNotification)
                    Task { @MainActor [weak self] in
                        self?.refreshPositionAndScaleIfVisible()
                        if isClosing {
                            DispatchQueue.main.async { [weak self] in
                                self?.ensurePinnedWindowsOnTopAndCursorsReady()
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                                self?.ensurePinnedWindowsOnTopAndCursorsReady()
                            }
                        }
                    }
                }
            }
        }
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.ensurePinnedWindowsOnTopAndCursorsReady()
            }
        }
        // 菜单栏历史缩略图按需在展开菜单栏时加载，开机/纯后台静默常驻时不主动扫描磁盘与解码缩略图，最大化降低常驻内存
    }

    /// 预热或补齐菜单栏最近 10 条 180px 极轻量缩略图（常驻内存 <0.8MB，点击菜单栏立即可用）
    func hydrateRecentHistoryOnDemand() {
        let needsHydration = recentHistory.isEmpty || recentHistory.contains { $0.thumbnailCGImage == nil }
        guard needsHydration else { return }
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            var candidateURLs: [URL] = []

            if let stored = UserDefaults.standard.stringArray(forKey: "LiteView.captureHistoryURLs") {
                for path in stored {
                    let u = URL(fileURLWithPath: path).standardizedFileURL
                    if fm.fileExists(atPath: u.path) && SupportedImages.isSupported(u) {
                        candidateURLs.append(u)
                    }
                }
            }

            if candidateURLs.count < 8 {
                let (exportDir, extraPaths) = await MainActor.run {
                    (CapturePreferences.shared.exportDirectoryURL.standardizedFileURL,
                     CapturePreferences.shared.captureHistorySourceFolderPaths)
                }
                let genericNames: Set<String> = ["desktop", "downloads", "documents", "pictures", "movies"]
                let homePath = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
                let isGenericExportDir = exportDir.path == homePath || (
                    exportDir.deletingLastPathComponent().path == homePath &&
                    genericNames.contains(exportDir.lastPathComponent.lowercased())
                )
                let passesGenericFilter: (URL) -> Bool = { u in
                    guard isGenericExportDir else { return true }
                    let n = u.lastPathComponent.lowercased()
                    return n.hasPrefix("plane") || n.hasPrefix("liteview") || n.hasPrefix("screenshot") || n.hasPrefix("截屏") || n.hasPrefix("录屏")
                }
                if let files = try? fm.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
                    let valid = files.filter { SupportedImages.isSupported($0) && passesGenericFilter($0) }
                    candidateURLs.append(contentsOf: valid)
                }
                let isMonthSubfolderName: (String) -> Bool = { name in
                    guard name.count == 7 else { return false }
                    let chars = Array(name)
                    return chars[4] == "-" && chars[0...3].allSatisfy(\.isNumber) && chars[5...6].allSatisfy(\.isNumber)
                }
                if let subdirs = try? fm.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                    for sub in subdirs {
                        if isGenericExportDir && !isMonthSubfolderName(sub.lastPathComponent) {
                            continue
                        }
                        var isDir: ObjCBool = false
                        if fm.fileExists(atPath: sub.path, isDirectory: &isDir), isDir.boolValue,
                           let subFiles = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
                            candidateURLs.append(contentsOf: subFiles.filter { SupportedImages.isSupported($0) && passesGenericFilter($0) })
                        }
                    }
                }
                for folderPath in extraPaths {
                    let dir = URL(fileURLWithPath: folderPath).standardizedFileURL
                    if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
                        candidateURLs.append(contentsOf: files.filter { SupportedImages.isSupported($0) })
                    }
                }
            }

            var seen = Set<String>()
            var unique: [URL] = []
            for u in candidateURLs {
                let p = u.path
                if seen.insert(p).inserted {
                    unique.append(u)
                }
            }

            let sorted = unique.compactMap { u -> (URL, Date)? in
                let res = try? u.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
                let d = res?.contentModificationDate ?? res?.creationDate ?? Date.distantPast
                return (u, d)
            }.sorted { $0.1 > $1.1 }.map(\.0)

            let topURLs = Array(sorted.prefix(10))

            var records: [CaptureRecord] = []
            for u in topURLs {
                let isVid = SupportedImages.isVideo(u)
                let kind: CapturedMediaKind = isVid ? .videoRecording : .screenshot
                var thumb: CGImage?
                var dur: TimeInterval?
                if isVid {
                    let vMeta = await Self.generateVideoThumbnail(url: u, maxDimension: 180)
                    thumb = vMeta.cgImage
                    dur = vMeta.duration
                } else {
                    thumb = Self.loadStaticThumbnailCGImage(from: u, maxPixelSize: 180)
                }
                let rec = CaptureRecord(
                    id: UUID(),
                    kind: kind,
                    url: u,
                    thumbnailCGImage: thumb,
                    fullCGImage: nil,
                    pixelWidth: thumb?.width ?? 320,
                    pixelHeight: thumb?.height ?? 180,
                    scaleFactor: 2.0,
                    durationSeconds: dur,
                    colorSpaceName: "Display P3",
                    capturedAt: (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                )
                records.append(rec)
            }

            let finalRecords = records
            await MainActor.run {
                guard self.isMenuBarPopoverVisible else { return }
                if self.recentHistory.isEmpty || self.recentHistory.contains(where: { $0.thumbnailCGImage == nil }) {
                    self.recentHistory = finalRecords
                }
            }
        }
    }

    /// 仅剥离可能残余的全尺寸大图（菜单打开态下保留 180px 缩略图）
    func releaseRecentHistoryThumbnails() {
        let hasFull = recentHistory.contains { $0.fullCGImage != nil }
        if hasFull {
            recentHistory = recentHistory.map { rec in
                CaptureRecord(
                    id: rec.id,
                    kind: rec.kind,
                    url: rec.url,
                    thumbnailCGImage: rec.thumbnailCGImage,
                    fullCGImage: nil,
                    pixelWidth: rec.pixelWidth,
                    pixelHeight: rec.pixelHeight,
                    scaleFactor: rec.scaleFactor,
                    durationSeconds: rec.durationSeconds,
                    colorSpaceName: rec.colorSpaceName,
                    capturedAt: rec.capturedAt
                )
            }
        }
    }

    /// 后台闲置时彻底释放最近历史记录中的缩略图 CGImage（保留 URL 与元数据），下次展开菜单栏时按需秒级重建
    func releaseRecentHistoryThumbnailsForIdle() {
        guard !isMenuBarPopoverVisible else {
            releaseRecentHistoryThumbnails()
            return
        }
        let hasAnyImage = recentHistory.contains { $0.thumbnailCGImage != nil || $0.fullCGImage != nil }
        if hasAnyImage {
            recentHistory = recentHistory.map { rec in
                CaptureRecord(
                    id: rec.id,
                    kind: rec.kind,
                    url: rec.url,
                    thumbnailCGImage: nil,
                    fullCGImage: nil,
                    pixelWidth: rec.pixelWidth,
                    pixelHeight: rec.pixelHeight,
                    scaleFactor: rec.scaleFactor,
                    durationSeconds: rec.durationSeconds,
                    colorSpaceName: rec.colorSpaceName,
                    capturedAt: rec.capturedAt
                )
            }
        }
    }

    func trimMemoryForBackground() {
        if items.isEmpty {
            stackHostingView = nil
            stackPanel?.contentView?.layer?.contents = nil
            stackPanel?.contentView = nil
            stackPanel?.close()
            stackPanel = nil
        }
        releaseRecentHistoryThumbnailsForIdle()
        ensurePinnedWindowsOnTopAndCursorsReady()
    }

    /// 主窗口关闭或 App 切入后台后，刷新全部置顶钉图窗口层级与 8 向边界缩放光标追踪区
    func ensurePinnedWindowsOnTopAndCursorsReady() {
        PinnedWindowCursorSupport.setBackgroundCursorAllowed(!pinWindows.isEmpty)
        syncPinnedWindowsCaptureVisibility()
        guard !pinWindows.isEmpty else { return }
        for win in pinWindows.values {
            win.orderFrontRegardless()
            win.refreshEdgeCursorTracking()
        }
    }

    func syncPinnedWindowsCaptureVisibility() {
        let sharing: NSWindow.SharingType = CapturePreferences.shared.includePinnedWindowsInCapture ? .readOnly : .none
        for win in pinWindows.values {
            win.sharingType = sharing
        }
    }

    func recordHistoryOnly(_ record: CaptureRecord) {
        CapturePreferences.shared.recordCaptureHistoryURL(record.url)
        let compactThumb = Self.downsampleCGImage(record.thumbnailCGImage ?? record.fullCGImage, maxPixelSize: 180)
        let historyCopy = CaptureRecord(
            id: record.id,
            kind: record.kind,
            url: record.url,
            thumbnailCGImage: compactThumb,
            fullCGImage: nil,
            pixelWidth: record.pixelWidth,
            pixelHeight: record.pixelHeight,
            scaleFactor: record.scaleFactor,
            durationSeconds: record.durationSeconds,
            colorSpaceName: record.colorSpaceName,
            capturedAt: record.capturedAt
        )
        recentHistory.removeAll { $0.url.standardizedFileURL == record.url.standardizedFileURL }
        recentHistory.insert(historyCopy, at: 0)
        if recentHistory.count > 10 {
            recentHistory.removeLast(recentHistory.count - 10)
        }
    }

    @discardableResult
    func presentCapture(_ record: CaptureRecord) -> UUID {
        recordHistoryOnly(record)

        let prefs = CapturePreferences.shared
        guard prefs.quickAccessEnabled else {
            LiteViewMemoryReclaimer.reclaimNow()
            return record.id
        }

        let cardThumb = Self.downsampleCGImage(record.thumbnailCGImage ?? record.fullCGImage, maxPixelSize: 520)
        let cardRecord = CaptureRecord(
            id: record.id,
            kind: record.kind,
            url: record.url,
            thumbnailCGImage: cardThumb,
            fullCGImage: nil,
            pixelWidth: record.pixelWidth,
            pixelHeight: record.pixelHeight,
            scaleFactor: record.scaleFactor,
            durationSeconds: record.durationSeconds,
            colorSpaceName: record.colorSpaceName,
            capturedAt: record.capturedAt
        )
        items.insert(cardRecord, at: 0)
        if items.count > 4 {
            let overflow = items.removeLast()
            dismissTasks[overflow.id]?.cancel()
            dismissTasks[overflow.id] = nil
            processingStates.removeValue(forKey: overflow.id)
        }

        refreshStackPanel()
        scheduleAutoDismiss(for: record.id)
        return record.id
    }

    func updateProcessingState(id: UUID, state: QuickAccessProcessingState) {
        processingStates[id] = state
        if case .processing = state {
            dismissTasks[id]?.cancel()
            dismissTasks[id] = nil
        } else if items.contains(where: { $0.id == id }) {
            scheduleAutoDismiss(for: id)
        }
    }

    func updateItemURL(
        id: UUID,
        newURL: URL,
        newThumbnail: CGImage?,
        newKind: CapturedMediaKind? = nil
    ) {
        CapturePreferences.shared.recordCaptureHistoryURL(newURL)
        if let idx = items.firstIndex(where: { $0.id == id }) {
            let old = items[idx]
            let resolvedKind = newKind ?? old.kind
            let safeThumb = Self.downsampleCGImage(newThumbnail ?? old.thumbnailCGImage, maxPixelSize: 520)
            let updated = CaptureRecord(
                id: old.id,
                kind: resolvedKind,
                url: newURL,
                thumbnailCGImage: safeThumb,
                fullCGImage: nil,
                pixelWidth: newThumbnail?.width ?? old.pixelWidth,
                pixelHeight: newThumbnail?.height ?? old.pixelHeight,
                scaleFactor: old.scaleFactor,
                durationSeconds: old.durationSeconds,
                colorSpaceName: old.colorSpaceName,
                capturedAt: old.capturedAt
            )
            items[idx] = updated
        }
        if let rIdx = recentHistory.firstIndex(where: { $0.id == id }) {
            let old = recentHistory[rIdx]
            let resolvedKind = newKind ?? old.kind
            recentHistory[rIdx] = CaptureRecord(
                id: old.id,
                kind: resolvedKind,
                url: newURL,
                thumbnailCGImage: newThumbnail ?? old.thumbnailCGImage,
                fullCGImage: nil,
                pixelWidth: newThumbnail?.width ?? old.pixelWidth,
                pixelHeight: newThumbnail?.height ?? old.pixelHeight,
                scaleFactor: old.scaleFactor,
                durationSeconds: old.durationSeconds,
                colorSpaceName: old.colorSpaceName,
                capturedAt: old.capturedAt
            )
        }
        refreshStackPanel()
    }

    func dismissCard(id: UUID) {
        dismissTasks[id]?.cancel()
        dismissTasks[id] = nil
        hoveredIDs.remove(id)
        processingStates.removeValue(forKey: id)
        items.removeAll { $0.id == id }
        refreshStackPanel()
    }

    func deleteCardAndFile(id: UUID) {
        if let rec = items.first(where: { $0.id == id }) {
            if FileManager.default.fileExists(atPath: rec.url.path) {
                var trashed: NSURL?
                try? FileManager.default.trashItem(at: rec.url, resultingItemURL: &trashed)
            }
            recentHistory.removeAll { $0.id == id || $0.url.standardizedFileURL == rec.url.standardizedFileURL }
        }
        dismissCard(id: id)
    }

    func copyToPasteboard(_ record: CaptureRecord) {
        if record.isVideo {
            let pb = NSPasteboard.general
            pb.clearContents()
            _ = pb.writeObjects([record.url as NSURL])
            onNotifyToast?("已复制视频文件到剪贴板")
        } else if let cg = record.fullCGImage ?? loadCGImage(from: record.url) {
            let fmt = CaptureImageFormat(rawValue: record.url.pathExtension.lowercased()) ?? .png
            let prefs = CapturePreferences.shared
            NativeCaptureEngine.copyScreenshotToPasteboard(
                cgImage: cg,
                fileURL: record.url,
                format: fmt,
                scaleFactor: record.scaleFactor,
                policy: prefs.clipboardPolicy,
                lossyQuality: prefs.jpegQuality
            )
            onNotifyToast?("已复制高清截图到剪贴板")
        }
    }

    private func isSameFileOnDisk(_ lhs: URL, _ rhs: URL) -> Bool {
        let lStd = lhs.resolvingSymlinksInPath().standardizedFileURL
        let rStd = rhs.resolvingSymlinksInPath().standardizedFileURL
        if lStd == rStd { return true }
        if let lID = (try? lhs.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier,
           let rID = (try? rhs.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier,
           lID.isEqual(rID) {
            return true
        }
        return false
    }

    func saveToExportDirectory(_ record: CaptureRecord) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = record.url.lastPathComponent
        var destDir = CapturePreferences.shared.exportDirectoryURL
        if CapturePreferences.shared.organizeByMonthSubfolder {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM"
            let monthSub = formatter.string(from: Date())
            destDir = destDir.appendingPathComponent(monthSub, isDirectory: true)
            try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        }
        panel.directoryURL = destDir
        panel.canCreateDirectories = true
        let prevPolicy = NSApp.activationPolicy()
        if prevPolicy != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        let response = panel.runModal()
        if prevPolicy != .regular {
            LiquidGlassWindowConfigurator.hideDockIfNoVisibleStandardWindows()
        }
        if response == .OK, let dest = panel.url {
            if isSameFileOnDisk(dest, record.url) {
                CapturePreferences.shared.recordCaptureHistoryURL(dest)
                onNotifyToast?("已保存：\(dest.lastPathComponent)")
                if CapturePreferences.shared.quickAccessOpenInFinderAfterSave {
                    NSWorkspace.shared.activateFileViewerSelecting([dest])
                }
                return
            }
            let fm = FileManager.default
            let stagingName = ".plane-save-\(UUID().uuidString).\(dest.pathExtension.isEmpty ? "tmp" : dest.pathExtension)"
            let stagingURL = dest.deletingLastPathComponent().appendingPathComponent(stagingName)
            do {
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: record.url, to: stagingURL)
                if fm.fileExists(atPath: dest.path) {
                    _ = try fm.replaceItemAt(dest, withItemAt: stagingURL)
                } else {
                    try fm.moveItem(at: stagingURL, to: dest)
                }
                CapturePreferences.shared.recordCaptureHistoryURL(dest)
                onNotifyToast?("已保存：\(dest.lastPathComponent)")
                if CapturePreferences.shared.quickAccessOpenInFinderAfterSave {
                    NSWorkspace.shared.activateFileViewerSelecting([dest])
                }
            } catch {
                try? fm.removeItem(at: stagingURL)
                onNotifyToast?("保存失败：\(error.localizedDescription)")
            }
        }
    }

    func pinToScreen(_ record: CaptureRecord) {
        guard !record.isVideo,
              let cg = record.fullCGImage ?? loadCGImage(from: record.url) else {
            return
        }
        pinImageToScreen(id: record.id, cgImage: cg, fileURL: record.url, scaleFactor: record.scaleFactor)
        dismissCard(id: record.id)
    }

    func pinImageToScreen(id: UUID = UUID(), cgImage: CGImage, fileURL: URL?, scaleFactor: CGFloat = 2.0, sourceEntryID: String? = nil, preferredRect: CGRect? = nil) {
        pinWindows[id]?.close()
        let prefs = CapturePreferences.shared
        // 钉图浮窗自身带圆角与原生系统阴影：若来源是带透明阴影留白的窗口截图，自动裁掉透明阴影留白紧贴窗口本体
        let pinCGImage = NativeCaptureEngine.trimWindowShadowHaloForPinning(from: cgImage)
        let hasExistingSourceFile = fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let suggestedFilename = fileURL?.lastPathComponent
            ?? (CaptureOutputNaming.resolveBaseName(template: prefs.screenshotFileNameTemplate, kind: .screenshot) + "." + prefs.imageFormat.fileExtension)
        let resolvedURL = fileURL ?? prefs.exportDirectoryURL.appendingPathComponent(suggestedFilename)
        let win = PinnedScreenshotWindow(
            cgImage: pinCGImage,
            scaleFactor: scaleFactor,
            fileURL: resolvedURL,
            hasBackedFile: hasExistingSourceFile,
            preferredRect: preferredRect,
            onCopy: { [weak self] in
                let p = CapturePreferences.shared
                let fileExistsOnDisk = hasExistingSourceFile && FileManager.default.fileExists(atPath: resolvedURL.path)
                NativeCaptureEngine.copyScreenshotToPasteboard(
                    cgImage: pinCGImage,
                    fileURL: resolvedURL,
                    format: p.imageFormat,
                    scaleFactor: scaleFactor,
                    policy: fileExistsOnDisk ? p.clipboardPolicy : .imageOnly,
                    lossyQuality: p.jpegQuality
                )
                self?.onNotifyToast?("已复制高清图像到剪贴板")
            },
            onSave: { [weak self] in
                let p = CapturePreferences.shared
                let fmt = p.imageFormat
                let panel = NSSavePanel()
                panel.allowedContentTypes = [fmt.utType, .png, .jpeg, .heic]
                var destDir = p.exportDirectoryURL
                if p.organizeByMonthSubfolder {
                    let df = DateFormatter()
                    df.dateFormat = "yyyy-MM"
                    destDir = destDir.appendingPathComponent(df.string(from: Date()), isDirectory: true)
                    try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
                }
                panel.directoryURL = destDir
                panel.nameFieldStringValue = suggestedFilename
                panel.canCreateDirectories = true
                let prevPolicy = NSApp.activationPolicy()
                if prevPolicy != .regular {
                    NSApp.setActivationPolicy(.regular)
                }
                NSApp.activate(ignoringOtherApps: true)
                let resp = panel.runModal()
                if prevPolicy != .regular {
                    LiquidGlassWindowConfigurator.hideDockIfNoVisibleStandardWindows()
                }
                if resp == .OK, let dest = panel.url {
                    let ext = dest.pathExtension.lowercased()
                    let chosenFmt: CaptureImageFormat = (ext == "jpg" || ext == "jpeg") ? .jpeg : ((ext == "heic" || ext == "heif") ? .heic : ((ext == "png") ? .png : fmt))
                    let ok = NativeCaptureEngine.writeImageFile(
                        pinCGImage,
                        to: dest,
                        format: chosenFmt,
                        scaleFactor: scaleFactor,
                        lossyQuality: p.jpegQuality
                    )
                    if ok {
                        p.recordCaptureHistoryURL(dest)
                        self?.onNotifyToast?("已另存至「\(dest.lastPathComponent)」")
                        if p.quickAccessOpenInFinderAfterSave {
                            NSWorkspace.shared.activateFileViewerSelecting([dest])
                        }
                    } else {
                        self?.onNotifyToast?("保存失败")
                    }
                }
            },
            onOpen: { [weak self] in
                guard let self else { return }
                let colorSpaceName = (cgImage.colorSpace?.name as String?) ?? "Display P3"
                let effectiveURL = (hasExistingSourceFile && FileManager.default.fileExists(atPath: resolvedURL.path)) ? resolvedURL : nil
                let record = CaptureRecord(
                    id: id,
                    kind: .screenshot,
                    url: effectiveURL ?? resolvedURL,
                    thumbnailCGImage: cgImage,
                    fullCGImage: cgImage,
                    pixelWidth: cgImage.width,
                    pixelHeight: cgImage.height,
                    scaleFactor: scaleFactor,
                    durationSeconds: nil,
                    colorSpaceName: colorSpaceName,
                    capturedAt: Date()
                )
                // 先关闭当前钉图窗口，再打开 LiteView 主界面展示该图片
                self.pinWindows[id]?.close()
                if let sourceEntryID,
                   let vm = CaptureWorkflowCoordinator.shared.appViewModel,
                   vm.currentEntry?.id == sourceEntryID {
                    // 源自 App 内钉图且主界面原图上下文仍在：直接恢复主界面及完整目录/相册上下文
                    CaptureWorkflowCoordinator.shared.onOpenMainWindow?()
                } else if effectiveURL == nil {
                    CaptureWorkflowCoordinator.shared.onOpenMainWindow?()
                    CaptureWorkflowCoordinator.shared.appViewModel?.collapseSidebarForFloatingOpen()
                    CaptureWorkflowCoordinator.shared.appViewModel?.openCapturedScreenshot(cgImage: cgImage, url: nil)
                } else {
                    self.onOpenRecordInLiteView?(record)
                }
            },
            onDelete: { [weak self] in
                guard let self else { return }
                if hasExistingSourceFile && FileManager.default.fileExists(atPath: resolvedURL.path) {
                    var trashed: NSURL?
                    try? FileManager.default.trashItem(at: resolvedURL, resultingItemURL: &trashed)
                    self.recentHistory.removeAll { $0.id == id || $0.url.standardizedFileURL == resolvedURL.standardizedFileURL }
                    self.items.removeAll { $0.id == id || $0.url.standardizedFileURL == resolvedURL.standardizedFileURL }
                } else {
                    self.recentHistory.removeAll { $0.id == id }
                    self.items.removeAll { $0.id == id }
                }
                self.refreshStackPanel()
                self.pinWindows[id]?.close()
                self.onNotifyToast?("已删除钉图")
            },
            onClose: { [weak self] in
                guard let self else { return }
                self.pinWindows.removeValue(forKey: id)
                if self.pinWindows.isEmpty {
                    PinnedWindowCursorSupport.setBackgroundCursorAllowed(false)
                }
            }
        )
        pinWindows[id] = win
        PinnedWindowCursorSupport.setBackgroundCursorAllowed(true)
        win.orderFrontRegardless()
        win.refreshEdgeCursorTracking()
    }

    func openInRecordingEditor(_ record: CaptureRecord) {
        guard record.isVideo else { return }
        if #available(macOS 27.0, *) {
            Task { @MainActor in
                let host = NSApp.keyWindow ?? stackPanel ?? NSApp.windows.first
                await NativeRecordingCoordinator.presentNativeEditor(for: record.url, from: host)
            }
        }
    }

    // MARK: - Hover & Dismiss Timer

    fileprivate func setHover(_ hovering: Bool, for id: UUID) {
        if hovering {
            hoveredIDs.insert(id)
            if CapturePreferences.shared.quickAccessPauseOnHover {
                dismissTasks[id]?.cancel()
                dismissTasks[id] = nil
            }
        } else {
            hoveredIDs.remove(id)
            if items.contains(where: { $0.id == id }) {
                scheduleAutoDismiss(for: id)
            }
        }
    }

    private func scheduleAutoDismiss(for id: UUID) {
        dismissTasks[id]?.cancel()
        dismissTasks[id] = nil
        if case .processing = processingStates[id] { return }
        let prefs = CapturePreferences.shared
        guard prefs.quickAccessAutoDismissEnabled else { return }
        let delaySecs = max(2.0, prefs.quickAccessAutoDismissDelay)
        dismissTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySecs * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            if case .processing = self.processingStates[id] { return }
            if CapturePreferences.shared.quickAccessPauseOnHover && self.hoveredIDs.contains(id) {
                return
            }
            self.dismissCard(id: id)
        }
    }

    func refreshPositionAndScaleIfVisible() {
        if !items.isEmpty {
            refreshStackPanel()
        }
    }

    private func refreshStackPanel() {
        if items.isEmpty {
            stackHostingView = nil
            stackPanel?.contentView?.layer?.contents = nil
            stackPanel?.contentView = nil
            stackPanel?.setFrame(NSRect(x: 0, y: 0, width: 1, height: 1), display: false)
            stackPanel?.orderOut(nil)
            stackPanel?.close()
            stackPanel = nil
            releaseRecentHistoryThumbnails()
            let isMainWindowOpen = NSApp.windows.contains { win in
                win.identifier?.rawValue == "LiteViewMainWindow" && win.isVisible && !win.isMiniaturized
            }
            if !isMainWindowOpen {
                ImageCacheService.shared.clearFullMemoryCaches()
            }
            ImagePipelineRenderer.shared.clearCaches()
            CATransaction.flush()
            LiteViewMemoryReclaimer.scheduleDeepReclaim()
            return
        }

        let prefs = CapturePreferences.shared
        if prefs.quickAccessHideWhenMainOpen {
            let isMainWindowOpen = NSApp.windows.contains { win in
                win.identifier?.rawValue == "LiteViewMainWindow" && win.isVisible && !win.isMiniaturized
            }
            if isMainWindowOpen {
                stackPanel?.orderOut(nil)
                return
            }
        }

        let uiScale = CGFloat(min(max(prefs.quickAccessOverlayScale, 0.75), 1.35))
        let cardW: CGFloat = (244 * uiScale).rounded() + 16
        let estHeight = CGFloat(items.count) * (174 * uiScale) + CGFloat(max(0, items.count - 1)) * 10 + 16
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main ?? NSScreen.screens.first
        let fallbackFrame = NSRect(x: 0, y: 0, width: 1280, height: 800)
        let frame: NSRect
        if let screen {
            frame = prefs.quickAccessPosition.panelFrame(size: CGSize(width: cardW, height: estHeight), on: screen)
        } else {
            frame = NSRect(x: fallbackFrame.maxX - cardW - 18, y: fallbackFrame.minY + 18, width: cardW, height: estHeight)
        }

        if stackPanel == nil {
            let p = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.isReleasedWhenClosed = false
            p.hidesOnDeactivate = false
            p.sharingType = .none
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
            let hosting = NSHostingView(rootView: QuickAccessStackView(manager: self))
            hosting.sizingOptions = []
            hosting.frame = container.bounds
            hosting.autoresizingMask = [.width, .height]
            container.addSubview(hosting)
            p.contentView = container

            stackPanel = p
            stackHostingView = hosting
        } else {
            stackPanel?.setFrame(frame, display: true)
        }

        stackPanel?.orderFrontRegardless()
    }

    func loadCGImage(from url: URL) -> CGImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else { return nil }
        let imgOpts: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false
        ]
        return CGImageSourceCreateImageAtIndex(src, 0, imgOpts as CFDictionary)
    }

    func loadThumbnailCGImage(from url: URL, maxPixelSize: Int = 180) -> CGImage? {
        Self.loadStaticThumbnailCGImage(from: url, maxPixelSize: maxPixelSize)
    }

    nonisolated static func loadStaticThumbnailCGImage(from url: URL, maxPixelSize: Int = 180) -> CGImage? {
        autoreleasepool {
            let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else { return nil }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
        }
    }

    static func downsampleCGImage(_ cg: CGImage?, maxPixelSize: Int) -> CGImage? {
        guard let cg else { return nil }
        let maxSide = max(cg.width, cg.height)
        guard maxSide > maxPixelSize, maxPixelSize > 0 else { return cg }
        let scale = CGFloat(maxPixelSize) / CGFloat(maxSide)
        let targetW = max(1, Int((CGFloat(cg.width) * scale).rounded()))
        let targetH = max(1, Int((CGFloat(cg.height) * scale).rounded()))
        let cs = cg.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return cg }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? cg
    }

    static func generateVideoThumbnail(url: URL, maxDimension: CGFloat = 360) async -> (cgImage: CGImage?, duration: TimeInterval?) {
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        let cg = try? await generator.image(at: .zero).image
        return (cg, duration)
    }
}

// MARK: - Quick Access Stack SwiftUI Views

private struct QuickAccessStackView: View {
    @ObservedObject var manager: QuickAccessManager
    @ObservedObject private var prefs = CapturePreferences.shared

    private var cardTransition: AnyTransition {
        switch prefs.quickAccessAnimationStyle {
        case "fade":
            return .opacity
        case "scale":
            return .scale(scale: 0.82).combined(with: .opacity)
        default:
            let edge: Edge = prefs.quickAccessPosition.isLeftSide ? .leading : .trailing
            return .move(edge: edge).combined(with: .opacity)
        }
    }

    var body: some View {
        let ordered = prefs.quickAccessPosition.isTopSide ? Array(manager.items.reversed()) : manager.items
        VStack(alignment: prefs.quickAccessPosition.columnAlignment, spacing: 10) {
            if !prefs.quickAccessPosition.isTopSide {
                Spacer(minLength: 0)
            }
            ForEach(ordered) { record in
                QuickAccessCardView(record: record, manager: manager, prefs: prefs)
                    .transition(cardTransition)
            }
            if prefs.quickAccessPosition.isTopSide {
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: prefs.quickAccessPosition.stackAlignment)
    }
}

/// 快速预览浮窗与设置页实时预览共享的统一两行叠层按钮排版（保证设置预览与实际浮窗 100% 同步）
struct QuickAccessOverlayButtonsView: View {
    let actions: [QuickAccessActionKind]
    let hideLabels: Bool
    let uiScale: CGFloat
    var isFavorited: Bool = false
    var isVideo: Bool = false
    let onTrigger: (QuickAccessActionKind) -> Void

    private var showLabels: Bool {
        actions.count <= 4 && !hideLabels
    }

    private var topRowActions: [QuickAccessActionKind] {
        let topCount = (actions.count + 1) / 2
        return Array(actions.prefix(topCount))
    }

    private var bottomRowActions: [QuickAccessActionKind] {
        let topCount = (actions.count + 1) / 2
        return Array(actions.dropFirst(topCount))
    }

    var body: some View {
        VStack(spacing: 0) {
            if !topRowActions.isEmpty {
                actionRow(topRowActions)
            }

            // 中间留出宽敞的透明拖拽区，方便鼠标直接按住图片拖拽分享
            Spacer(minLength: max(40, 52 * uiScale))
                .allowsHitTesting(false)

            if !bottomRowActions.isEmpty {
                actionRow(bottomRowActions)
            }
        }
        .padding(.horizontal, 8 * uiScale)
        .padding(.vertical, 8 * uiScale)
    }

    @ViewBuilder
    private func actionRow(_ rowActions: [QuickAccessActionKind]) -> some View {
        HStack(spacing: 6 * uiScale) {
            ForEach(rowActions) { action in
                if showLabels {
                    labeledButton(for: action)
                } else {
                    iconOnlyButton(for: action)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func resolvedIcon(for action: QuickAccessActionKind) -> String {
        if action == .favorite && isFavorited {
            return "heart.fill"
        }
        if action == .annotate && isVideo {
            return "play.fill"
        }
        return action.iconName
    }

    private func resolvedTitle(for action: QuickAccessActionKind) -> String {
        if action == .annotate && isVideo {
            return "播放"
        }
        return action.title
    }

    private func buttonFill(for action: QuickAccessActionKind) -> Color {
        if action.isAccent {
            return Color.accentColor.opacity(0.92)
        }
        if action == .favorite && isFavorited {
            return Color.pink.opacity(0.88)
        }
        if action.isDestructive {
            return Color.red.opacity(0.80)
        }
        return Color.black.opacity(0.68)
    }

    private func labeledButton(for action: QuickAccessActionKind) -> some View {
        Button {
            onTrigger(action)
        } label: {
            HStack(spacing: 4 * uiScale) {
                Image(systemName: resolvedIcon(for: action))
                    .font(.system(size: max(10, 11 * uiScale), weight: .semibold))
                Text(resolvedTitle(for: action))
                    .font(.system(size: max(10, 11 * uiScale), weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 9 * uiScale)
            .frame(height: max(22, 26 * uiScale))
            .background(
                Capsule()
                    .fill(buttonFill(for: action))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.6)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(resolvedTitle(for: action))
    }

    private func iconOnlyButton(for action: QuickAccessActionKind) -> some View {
        let side = max(24, 28 * uiScale)
        return Button {
            onTrigger(action)
        } label: {
            Image(systemName: resolvedIcon(for: action))
                .font(.system(size: max(10.5, 12 * uiScale), weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: side, height: side)
                .background(
                    Circle()
                        .fill(buttonFill(for: action))
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.6)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(resolvedTitle(for: action))
    }
}

private struct QuickAccessCardView: View {
    let record: CaptureRecord
    @ObservedObject var manager: QuickAccessManager
    @ObservedObject var prefs: CapturePreferences

    @State private var isHovered = false
    @State private var isFavorited = false
    @State private var swipeOffsetX: CGFloat = 0

    private var uiScale: CGFloat {
        CGFloat(min(max(prefs.quickAccessOverlayScale, 0.75), 1.35))
    }

    private var cardWidth: CGFloat {
        (244 * uiScale).rounded()
    }

    private var previewNSImage: NSImage? {
        guard let cg = record.thumbnailCGImage ?? record.fullCGImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        let ptSize = NSSize(
            width: CGFloat(cg.width) / max(record.scaleFactor, 1),
            height: CGFloat(cg.height) / max(record.scaleFactor, 1)
        )
        rep.size = ptSize
        let img = NSImage(size: ptSize)
        img.addRepresentation(rep)
        return img
    }

    private var thumbHeight: CGFloat {
        let aspect = max(0.85, min(1.85, CGFloat(record.pixelWidth) / CGFloat(max(1, record.pixelHeight))))
        return max(128 * uiScale, min(168 * uiScale, cardWidth / aspect))
    }

    private var visibleActions: [QuickAccessActionKind] {
        prefs.orderedEnabledQuickAccessActions.filter { action in
            if record.isVideo && (action == .pin || action == .ocr) {
                return false
            }
            return true
        }
    }

    var body: some View {
        ZStack {
            if let img = previewNSImage {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: cardWidth, height: thumbHeight)
                    .clipped()
            } else {
                ZStack {
                    Color.black.opacity(0.35)
                    Image(systemName: record.isVideo ? "video.fill" : "photo")
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .frame(width: cardWidth, height: thumbHeight)
            }

            let procState = manager.processingStates[record.id] ?? .idle

            if case .processing(let progress) = procState {
                ZStack {
                    Color.black.opacity(0.58)
                    VStack(spacing: 7) {
                        ProgressView(value: progress, total: 1.0)
                            .progressViewStyle(.linear)
                            .tint(.white)
                            .frame(width: max(110, cardWidth * 0.62))
                        Text("正在处理 \(Int((progress * 100).rounded()))%")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12)
                }
                .frame(width: cardWidth, height: thumbHeight)
            } else if case .failed = procState {
                ZStack {
                    Color.black.opacity(0.62)
                    Label("转换失败，已保留原视频", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 10)
                }
                .frame(width: cardWidth, height: thumbHeight)
            } else if isHovered {
                Color.black.opacity(0.28)
                    .frame(width: cardWidth, height: thumbHeight)
                    .allowsHitTesting(false)

                QuickAccessOverlayButtonsView(
                    actions: visibleActions,
                    hideLabels: prefs.quickAccessHideButtonLabels,
                    uiScale: uiScale,
                    isFavorited: isFavorited,
                    isVideo: record.isVideo
                ) { action in
                    performAction(action)
                }
                .frame(width: cardWidth, height: thumbHeight)
            } else {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        let isGif = record.url.pathExtension.lowercased() == "gif"
                        let labelText: String = {
                            if isGif { return "GIF" }
                            if record.isVideo {
                                return String(format: "%02d:%02d", Int(record.durationSeconds ?? 0) / 60, Int(record.durationSeconds ?? 0) % 60)
                            }
                            return "\(record.pixelWidth)×\(record.pixelHeight)"
                        }()
                        Text(labelText)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(isGif ? Color.orange.opacity(0.85) : Color.black.opacity(0.65)))
                            .padding(7)
                    }
                }
                .frame(width: cardWidth, height: thumbHeight)
                .allowsHitTesting(false)
            }
        }
        .frame(width: cardWidth, height: thumbHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            manager.onOpenRecordInLiteView?(record)
            manager.dismissCard(id: record.id)
        }
        .onDrag {
            guard prefs.quickAccessDragDropEnabled else { return NSItemProvider() }
            return NSItemProvider(contentsOf: record.url) ?? NSItemProvider()
        }
        .offset(x: swipeOffsetX)
        .background(
            QuickAccessTwoFingerSwipeBridge(
                isEnabled: prefs.quickAccessTwoFingerSwipeDismiss,
                onOffsetChanged: { offset in
                    swipeOffsetX = offset
                },
                onDismiss: { direction in
                    withAnimation(.easeOut(duration: 0.18)) {
                        swipeOffsetX = direction > 0 ? 320 : -320
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                        manager.dismissCard(id: record.id)
                    }
                },
                onCancel: {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                        swipeOffsetX = 0
                    }
                }
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        .onAppear {
            isFavorited = manager.isRecordFavorited?(record) ?? false
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
            manager.setHover(hovering, for: record.id)
        }
    }

    private func performAction(_ action: QuickAccessActionKind) {
        switch action {
        case .close:
            manager.dismissCard(id: record.id)
        case .delete:
            manager.deleteCardAndFile(id: record.id)
        case .favorite:
            isFavorited = manager.onToggleFavoriteRecord?(record) ?? !isFavorited
        case .pin:
            manager.pinToScreen(record)
        case .ocr:
            if let cg = record.fullCGImage ?? manager.loadCGImage(from: record.url) {
                Task {
                    do {
                        let recognized = try await NativeCaptureEngine.recognizeText(in: cg)
                        let trimmed = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(trimmed, forType: .string)
                            manager.onNotifyToast?("已复制识别文字（\(trimmed.count) 字）")
                        } else {
                            manager.onNotifyToast?("未识别到文字")
                        }
                    } catch {
                        manager.onNotifyToast?("OCR 识别失败：\(error.localizedDescription)")
                    }
                }
            } else {
                manager.onNotifyToast?("无法读取原图进行 OCR 识别")
            }
        case .save:
            manager.saveToExportDirectory(record)
        case .copy:
            manager.copyToPasteboard(record)
            manager.dismissCard(id: record.id)
        case .annotate:
            manager.onOpenRecordInAnnotationMode?(record)
            manager.dismissCard(id: record.id)
        }
    }
}

/// 监听双指触控板水平滑动（scrollWheel with hasPreciseScrollingDeltas），与左键 .onDrag 拖拽分享完全解耦无冲突
private struct QuickAccessTwoFingerSwipeBridge: NSViewRepresentable {
    let isEnabled: Bool
    let onOffsetChanged: (CGFloat) -> Void
    let onDismiss: (CGFloat) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            onOffsetChanged: onOffsetChanged,
            onDismiss: onDismiss,
            onCancel: onCancel
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onOffsetChanged = onOffsetChanged
        context.coordinator.onDismiss = onDismiss
        context.coordinator.onCancel = onCancel
        context.coordinator.attach(to: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        var isEnabled: Bool
        var onOffsetChanged: (CGFloat) -> Void
        var onDismiss: (CGFloat) -> Void
        var onCancel: () -> Void

        private weak var hostView: NSView?
        private var scrollMonitor: Any?
        private var isTrackingHorizontal = false
        private var accumulatedX: CGFloat = 0
        private var didTriggerDismiss = false

        init(
            isEnabled: Bool,
            onOffsetChanged: @escaping (CGFloat) -> Void,
            onDismiss: @escaping (CGFloat) -> Void,
            onCancel: @escaping () -> Void
        ) {
            self.isEnabled = isEnabled
            self.onOffsetChanged = onOffsetChanged
            self.onDismiss = onDismiss
            self.onCancel = onCancel
        }

        deinit {
            if let m = scrollMonitor {
                NSEvent.removeMonitor(m)
            }
        }

        func attach(to view: NSView) {
            hostView = view
            guard scrollMonitor == nil else { return }
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return MainActor.assumeIsolated {
                    self.handleScroll(event)
                }
            }
        }

        func detach() {
            if let m = scrollMonitor {
                NSEvent.removeMonitor(m)
                scrollMonitor = nil
            }
            hostView = nil
        }

        private func handleScroll(_ event: NSEvent) -> NSEvent? {
            guard isEnabled,
                  let view = hostView,
                  let win = view.window,
                  event.window === win,
                  event.hasPreciseScrollingDeltas else {
                return event
            }

            let localPt = view.convert(event.locationInWindow, from: nil)
            if !isTrackingHorizontal && !view.bounds.contains(localPt) {
                return event
            }

            // 忽略惯性阶段，防止已弹回或已关闭后再次抖动
            if !event.momentumPhase.isEmpty {
                return isTrackingHorizontal ? nil : event
            }

            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY

            if event.phase == .began {
                didTriggerDismiss = false
                accumulatedX = 0
                isTrackingHorizontal = abs(dx) > abs(dy) && abs(dx) > 0.5
                if isTrackingHorizontal {
                    accumulatedX += dx
                    onOffsetChanged(accumulatedX)
                    return nil
                }
                return event
            }

            if event.phase == .changed || event.phase == .mayBegin {
                if !isTrackingHorizontal && abs(dx) > abs(dy) * 1.15 && abs(dx) > 1.0 {
                    isTrackingHorizontal = true
                    didTriggerDismiss = false
                    accumulatedX = 0
                }
                if isTrackingHorizontal && !didTriggerDismiss {
                    accumulatedX += dx
                    onOffsetChanged(accumulatedX)
                    return nil
                }
                return event
            }

            if event.phase == .ended || event.phase == .cancelled {
                guard isTrackingHorizontal else { return event }
                let finalOffset = accumulatedX
                isTrackingHorizontal = false
                accumulatedX = 0
                if !didTriggerDismiss {
                    if abs(finalOffset) > 60 {
                        didTriggerDismiss = true
                        onDismiss(finalOffset > 0 ? 1 : -1)
                    } else {
                        onCancel()
                    }
                }
                return nil
            }

            return event
        }
    }
}

// MARK: - Pin-to-Screen Floating High-DPI Window

fileprivate enum PinnedWindowResizeZone: Equatable {
    case none
    case left, right, top, bottom
    case topLeft, topRight, bottomLeft, bottomRight

    var cursor: NSCursor {
        switch self {
        case .none:
            return .arrow
        case .left:
            return NSCursor.frameResize(position: .left, directions: [.inward, .outward])
        case .right:
            return NSCursor.frameResize(position: .right, directions: [.inward, .outward])
        case .top:
            return NSCursor.frameResize(position: .top, directions: [.inward, .outward])
        case .bottom:
            return NSCursor.frameResize(position: .bottom, directions: [.inward, .outward])
        case .topLeft:
            return NSCursor.frameResize(position: .topLeft, directions: [.inward, .outward])
        case .topRight:
            return NSCursor.frameResize(position: .topRight, directions: [.inward, .outward])
        case .bottomLeft:
            return NSCursor.frameResize(position: .bottomLeft, directions: [.inward, .outward])
        case .bottomRight:
            return NSCursor.frameResize(position: .bottomRight, directions: [.inward, .outward])
        }
    }
}

@MainActor
fileprivate final class PinnedWindowState: ObservableObject {
    @Published var zoomFactor: CGFloat = 1.0
    @Published var isHovered: Bool = false
    @Published var isLockedOpacity: Bool = false
    @Published var isFreeResized: Bool = false

    var zoomPercent: Int {
        Int((zoomFactor * 100).rounded())
    }
}

/// 标记钉图浮窗内的交互按钮区域，确保点击按钮不会触发窗口拖动或缩放
final class PinWindowActionExclusionNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct PinWindowActionExclusionMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> PinWindowActionExclusionNSView {
        PinWindowActionExclusionNSView(frame: .zero)
    }

    func updateNSView(_ nsView: PinWindowActionExclusionNSView, context: Context) {}
}

/// 钉图浮窗与「设置 → 快速预览浮窗」实时预览共用的顶部操作栏
struct PinnedWindowActionBarView: View {
    let actions: [PinnedWindowActionKind]
    var zoomPercent: Int = 100
    var isHalfOpacity: Bool = false
    var showZoomBadge: Bool = true
    let onTrigger: (PinnedWindowActionKind) -> Void

    var body: some View {
        HStack(spacing: 5) {
            if showZoomBadge {
                Text("\(zoomPercent)%")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Capsule().fill(Color.black.opacity(0.68)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
            }

            ForEach(actions) { action in
                Button {
                    onTrigger(action)
                } label: {
                    Image(systemName: action.iconName)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(
                            action == .opacity && isHalfOpacity
                                ? Color.accentColor
                                : (action == .delete ? Color(red: 1.0, green: 0.45, blue: 0.42) : Color.white)
                        )
                        .frame(width: 24, height: 24)
                        .background(
                            Circle().fill(
                                action == .close
                                    ? Color.red.opacity(0.82)
                                    : (action == .delete ? Color.red.opacity(0.28) : Color.black.opacity(0.68))
                            )
                        )
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(action.title)
            }
        }
        .background(PinWindowActionExclusionMarker())
    }
}

/// 允许置顶钉图浮窗在主界面关闭、App 切入后台 Accessory 模式（NSApp.isActive == false）时，
/// 仍能在鼠标直接悬停于本浮窗边界上时实时切换 8 向缩放光标与手型拖拽光标（仅在存在钉图窗口期间开启，全部关闭后自动还原）
private enum PinnedWindowCursorSupport {
    private typealias MainConnFn = @convention(c) () -> Int32
    private typealias SetPropFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> CGError

    private static var lastAllowed: Bool = false

    static func setBackgroundCursorAllowed(_ allowed: Bool) {
        guard allowed != lastAllowed else { return }
        lastAllowed = allowed
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY) else { return }
        guard let fnConn = dlsym(handle, "CGSMainConnectionID") ?? dlsym(handle, "_CGSDefaultConnection"),
              let fnProp = dlsym(handle, "CGSSetConnectionProperty") else { return }
        let getConn = unsafeBitCast(fnConn, to: MainConnFn.self)
        let setProp = unsafeBitCast(fnProp, to: SetPropFn.self)
        let cid = getConn()
        _ = setProp(cid, cid, "SetsCursorInBackground" as CFString, allowed ? kCFBooleanTrue : kCFBooleanFalse)
    }
}

/// 钉图浮窗容器视图：注册 8 向边界/四角 .activeAlways 追踪区与系统 CursorRect，
/// 配合 SetsCursorInBackground，即使主窗口关闭、App 切入后台 Accessory 模式（NSApp.isActive == false），鼠标移到钉图边缘仍稳定切换为系统缩放光标
private final class PinnedScreenshotContainerView: NSView {
    weak var ownerPanel: PinnedScreenshotWindow?
    private let edgeThreshold: CGFloat = 10
    private let cornerThreshold: CGFloat = 16
    private var edgeTrackingAreas: [NSTrackingArea] = []

    override func layout() {
        super.layout()
        rebuildEdgeTrackingAreas()
        window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rebuildEdgeTrackingAreas()
    }

    func rebuildEdgeTrackingAreas() {
        for area in edgeTrackingAreas {
            removeTrackingArea(area)
        }
        edgeTrackingAreas.removeAll()

        let w = bounds.width
        let h = bounds.height
        guard w > 32, h > 32 else { return }

        let edgeOpts: NSTrackingArea.Options = [.cursorUpdate, .mouseEnteredAndExited, .mouseMoved, .activeAlways]
        let edgeRects: [(NSRect, PinnedWindowResizeZone)] = computeEdgeRects(width: w, height: h)
        for (rect, zone) in edgeRects where rect.width > 0.5 && rect.height > 0.5 {
            let area = NSTrackingArea(rect: rect, options: edgeOpts, owner: self, userInfo: ["zone": zone])
            addTrackingArea(area)
            edgeTrackingAreas.append(area)
        }

        // 内部区域与 8 向边界追踪区严格不重叠，确保边界 <-> 内部切换时必定触发 cursorUpdate
        let interiorRect = bounds.insetBy(dx: edgeThreshold, dy: edgeThreshold)
        if interiorRect.width > 4 && interiorRect.height > 4 {
            let interiorArea = NSTrackingArea(
                rect: interiorRect,
                options: edgeOpts,
                owner: self,
                userInfo: ["zone": PinnedWindowResizeZone.none]
            )
            addTrackingArea(interiorArea)
            edgeTrackingAreas.append(interiorArea)
        }

        // 整体区域仅监听移入/移出与移动（不含 cursorUpdate，避免与边界/内部区冲突）
        let hoverArea = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(hoverArea)
        edgeTrackingAreas.append(hoverArea)
    }

    private func computeEdgeRects(width w: CGFloat, height h: CGFloat) -> [(NSRect, PinnedWindowResizeZone)] {
        let c = min(cornerThreshold, min(w, h) * 0.35)
        let e = min(edgeThreshold, min(w, h) * 0.25)
        return [
            (NSRect(x: 0, y: h - c, width: c, height: c), .topLeft),
            (NSRect(x: w - c, y: h - c, width: c, height: c), .topRight),
            (NSRect(x: 0, y: 0, width: c, height: c), .bottomLeft),
            (NSRect(x: w - c, y: 0, width: c, height: c), .bottomRight),
            (NSRect(x: 0, y: c, width: e, height: max(0, h - c * 2)), .left),
            (NSRect(x: w - e, y: c, width: e, height: max(0, h - c * 2)), .right),
            (NSRect(x: c, y: h - e, width: max(0, w - c * 2), height: e), .top),
            (NSRect(x: c, y: 0, width: max(0, w - c * 2), height: e), .bottom)
        ]
    }

    override func resetCursorRects() {
        discardCursorRects()
        let w = bounds.width
        let h = bounds.height
        guard w > 32, h > 32 else { return }
        for (rect, zone) in computeEdgeRects(width: w, height: h) where rect.width > 0.5 && rect.height > 0.5 {
            addCursorRect(rect, cursor: zone.cursor)
        }
        let interior = bounds.insetBy(dx: edgeThreshold, dy: edgeThreshold)
        if interior.width > 4 && interior.height > 4 {
            addCursorRect(interior, cursor: .openHand)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if let ownerPanel {
            ownerPanel.updateHoverAndCursor(atScreenPoint: NSEvent.mouseLocation)
        } else {
            super.cursorUpdate(with: event)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        ownerPanel?.updateHoverAndCursor(atScreenPoint: NSEvent.mouseLocation)
    }

    override func mouseEntered(with event: NSEvent) {
        ownerPanel?.updateHoverAndCursor(atScreenPoint: NSEvent.mouseLocation)
    }

    override func mouseExited(with event: NSEvent) {
        ownerPanel?.updateHoverAndCursor(atScreenPoint: NSEvent.mouseLocation)
    }
}

@MainActor
final class PinnedScreenshotWindow: NSPanel, NSWindowDelegate {
    private enum GestureMode {
        case idle
        case dragging(startMouseScreen: NSPoint, startOrigin: NSPoint, movedDistance: CGFloat)
        case resizing(zone: PinnedWindowResizeZone, startMouseScreen: NSPoint, startFrame: NSRect)
    }

    private let cgImage: CGImage
    private let fileURLRef: URL
    private let hasBackedFile: Bool
    private let isExtremeAspect: Bool
    private let baseLogicalSize: CGSize
    private let imageAspect: CGFloat
    private let onCopyCallback: () -> Void
    private let onSaveCallback: () -> Void
    private let onOpenCallback: () -> Void
    private let onDeleteCallback: () -> Void
    private let onCloseCallback: () -> Void
    private let pinState = PinnedWindowState()
    private weak var containerView: PinnedScreenshotContainerView?

    private let edgeThreshold: CGFloat = 10
    private let cornerThreshold: CGFloat = 16
    private let minWindowSize = NSSize(width: 100, height: 70)

    private var gestureMode: GestureMode = .idle
    private var lastHoverInside: Bool = false
    private var activeGestureLocalMonitor: Any?
    private var activeGestureGlobalMonitor: Any?
    private var hoverLocalMonitor: Any?
    private var hoverGlobalMonitor: Any?
    private var localKeyMonitor: Any?

    private var minZoomFactor: CGFloat {
        let byW = minWindowSize.width / max(1, baseLogicalSize.width)
        let byH = minWindowSize.height / max(1, baseLogicalSize.height)
        return max(0.25, max(byW, byH))
    }

    init(
        cgImage: CGImage,
        scaleFactor: CGFloat,
        fileURL: URL,
        hasBackedFile: Bool = true,
        preferredRect: CGRect? = nil,
        onCopy: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onOpen: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.cgImage = cgImage
        self.fileURLRef = fileURL
        self.hasBackedFile = hasBackedFile
        let scale = max(scaleFactor, 1.0)
        let logical = CGSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        let rawAspect = logical.width / max(1, logical.height)
        let extremeAspect = rawAspect < 0.15 || rawAspect > 6.5
        self.isExtremeAspect = extremeAspect
        let aspect = max(0.02, rawAspect)
        let targetScreen: NSScreen? = {
            if let preferredRect, preferredRect.width >= 40, preferredRect.height >= 40 {
                return CaptureGeometry.screenContaining(appKitRect: preferredRect)
            }
            return NSScreen.main ?? NSScreen.screens.first
        }()
        let vf = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let fit = min(1.0, min((vf.width * 0.72) / max(1, logical.width), (vf.height * 0.72) / max(1, logical.height)))
        var initW = logical.width * fit
        var initH = logical.height * fit
        var clampedToViewport = false
        // 严格保持原图纵横比满足最小尺寸，但对超长滚动截图设置安全上限并用 .fit 展示避免静默裁切
        if initW < 140 {
            initW = 140
            let naturalH = initW / aspect
            if naturalH > vf.height * 0.85 {
                initH = vf.height * 0.85
                clampedToViewport = true
            } else {
                initH = naturalH
            }
        }
        if initH < 90 {
            initH = 90
            let naturalW = initH * aspect
            if naturalW > vf.width * 0.85 {
                initW = vf.width * 0.85
                clampedToViewport = true
            } else {
                initW = naturalW
            }
        }
        let initialSize = CGSize(width: initW.rounded(), height: initH.rounded())
        self.baseLogicalSize = initialSize
        self.imageAspect = clampedToViewport ? max(0.05, initialSize.width / max(1, initialSize.height)) : aspect
        self.onCopyCallback = onCopy
        self.onSaveCallback = onSave
        self.onOpenCallback = onOpen
        self.onDeleteCallback = onDelete
        self.onCloseCallback = onClose

        let origin: NSPoint
        if let preferredRect, preferredRect.width >= 40, preferredRect.height >= 40 {
            let screenVF = (CaptureGeometry.screenContaining(appKitRect: preferredRect)?.visibleFrame) ?? vf
            let x = max(screenVF.minX, min(screenVF.maxX - initialSize.width, preferredRect.midX - initialSize.width * 0.5)).rounded()
            let y = max(screenVF.minY, min(screenVF.maxY - initialSize.height, preferredRect.midY - initialSize.height * 0.5)).rounded()
            origin = NSPoint(x: x, y: y)
        } else {
            origin = NSPoint(x: (vf.midX - initialSize.width * 0.5).rounded(), y: (vf.midY - initialSize.height * 0.5).rounded())
        }
        super.init(
            contentRect: NSRect(origin: origin, size: initialSize),
            // 纯无边框浮窗 + SetsCursorInBackground + 8 向 .activeAlways 追踪区：
            // 无系统标题栏/圆角遮挡，同时在主界面关闭、App 切入后台 Accessory 模式时仍 100% 实时切换 8 向边界缩放光标
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        delegate = self
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        sharingType = CapturePreferences.shared.includePinnedWindowsInCapture ? .readOnly : .none
        isMovable = false
        isMovableByWindowBackground = false
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = false
        minSize = minWindowSize
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = logical
        let nsImage = NSImage(size: logical)
        nsImage.addRepresentation(rep)

        let container = PinnedScreenshotContainerView(frame: NSRect(origin: .zero, size: initialSize))
        container.ownerPanel = self
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        self.containerView = container

        let rootView = PinnedScreenshotContentView(
            nsImage: nsImage,
            isExtremeAspect: extremeAspect || clampedToViewport,
            state: pinState,
            onZoomDelta: { [weak self] delta in
                self?.adjustZoom(by: delta)
            },
            onResetSize: { [weak self] in
                self?.resetToOriginalSize()
            },
            onToggleOpacity: { [weak self] in
                self?.toggleHalfOpacity()
            },
            onCopy: onCopy,
            onSave: onSave,
            onOpen: onOpen,
            onDelete: onDelete,
            onClose: { [weak self] in
                self?.close()
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        contentView = container
        hideSystemChromeButtons()
        container.rebuildEdgeTrackingAreas()
        invalidateCursorRects(for: container)

        installPersistentMonitors()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // 禁止系统在靠近菜单栏或屏幕边缘时强行吸附/回弹窗口尺寸，确保缩放全程线性无跳变
        frameRect
    }

    private func hideSystemChromeButtons() {
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        if let themeFrame = contentView?.superview {
            for sub in themeFrame.subviews where sub !== contentView {
                if NSStringFromClass(type(of: sub)).contains("Titlebar") {
                    sub.isHidden = true
                }
            }
        }
    }

    func refreshEdgeCursorTracking() {
        hideSystemChromeButtons()
        guard let containerView else { return }
        containerView.rebuildEdgeTrackingAreas()
        invalidateCursorRects(for: containerView)
        updateHoverAndCursor(atScreenPoint: NSEvent.mouseLocation)
    }

    override func close() {
        endActiveGesture()
        removePersistentMonitors()
        if lastHoverInside {
            lastHoverInside = false
            NSCursor.arrow.set()
        }
        containerView?.ownerPanel = nil
        containerView = nil
        contentView?.layer?.contents = nil
        contentView = nil
        super.close()
        onCloseCallback()
        CATransaction.flush()
        LiteViewMemoryReclaimer.reclaimNow()
    }

    // MARK: - NSWindowDelegate (Native Exterior Edge Resizing)

    private var maxWindowDimensions: CGSize {
        let scrFrame = (screen ?? CaptureGeometry.screenContaining(appKitRect: frame) ?? NSScreen.main ?? NSScreen.screens.first)?.frame
            ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        return CGSize(
            width: max(scrFrame.width * 2.0, 4000),
            height: max(scrFrame.height * 2.0, 4000)
        )
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let maxDims = maxWindowDimensions
        let clampedW = min(maxDims.width, max(minWindowSize.width, frameSize.width))
        let clampedH = min(maxDims.height, max(minWindowSize.height, frameSize.height))
        let prefs = CapturePreferences.shared
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        if prefs.quickAccessPinZoomMode == .windowFollowsImage && !optionHeld {
            let dw = abs(clampedW - frame.width)
            let dh = abs(clampedH - frame.height)
            if dw >= dh {
                let h = min(maxDims.height, max(minWindowSize.height, clampedW / imageAspect))
                return NSSize(width: min(maxDims.width, h * imageAspect), height: h)
            } else {
                let w = min(maxDims.width, max(minWindowSize.width, clampedH * imageAspect))
                return NSSize(width: w, height: min(maxDims.height, w / imageAspect))
            }
        }
        return NSSize(width: clampedW, height: clampedH)
    }

    func windowDidResize(_ notification: Notification) {
        hideSystemChromeButtons()
        syncZoomFactorFromFrame(frame.size)
        containerView?.rebuildEdgeTrackingAreas()
        if let containerView {
            invalidateCursorRects(for: containerView)
        }
        invalidateShadow()
    }

    // MARK: - Window-Level Event Ownership (Drag Anywhere + 8-Direction Edge/Corner Resize)

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if handleLeftMouseDown(event) {
                return
            }
            super.sendEvent(event)

        case .leftMouseDragged:
            if handleActiveGestureDrag(screenPoint: NSEvent.mouseLocation) {
                return
            }
            super.sendEvent(event)

        case .leftMouseUp:
            if handleActiveGestureMouseUp(clickCount: event.clickCount) {
                return
            }
            super.sendEvent(event)

        case .rightMouseDown:
            presentContextMenu(with: event)
            return

        case .mouseMoved:
            updateHoverAndCursor(atScreenPoint: NSEvent.mouseLocation)
            super.sendEvent(event)

        case .scrollWheel:
            let delta = event.scrollingDeltaY
            if abs(delta) > 0.05 {
                let factor: CGFloat
                if event.hasPreciseScrollingDeltas {
                    // 触控板 / 妙控鼠标平滑指数缩放，避免线性加减在 100%~80% 区间产生步进突变
                    let clampedDelta = max(-30, min(30, delta))
                    factor = pow(2.0, clampedDelta * 0.0045)
                } else {
                    factor = delta > 0 ? 1.06 : (1.0 / 1.06)
                }
                applyZoomFactor(pinState.zoomFactor * factor)
                return
            }
            super.sendEvent(event)

        case .magnify:
            if abs(event.magnification) > 0.001 {
                applyZoomFactor(pinState.zoomFactor * (1.0 + event.magnification))
                return
            }
            super.sendEvent(event)

        case .keyDown:
            if event.keyCode == 53 {
                close()
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }

    private func handleLeftMouseDown(_ event: NSEvent) -> Bool {
        endActiveGesture()

        let winPt = event.locationInWindow
        // 1. 悬停按钮区域交由 SwiftUI Button 正常响应点击（无需先激活 App 即可单击即中）
        if isOverInteractiveControl(windowPoint: winPt) {
            if !isKeyWindow {
                makeKey()
            }
            return false
        }

        let mouseScreen = NSEvent.mouseLocation
        let zone = detectResizeZone(atWindowPoint: winPt)
        if zone != .none {
            gestureMode = .resizing(zone: zone, startMouseScreen: mouseScreen, startFrame: frame)
            zone.cursor.set()
            installActiveGestureMonitors()
            return true
        }

        // 2. 任意图片位置按下即启动 1:1 跟手拖拽
        gestureMode = .dragging(startMouseScreen: mouseScreen, startOrigin: frame.origin, movedDistance: 0)
        NSCursor.closedHand.set()
        installActiveGestureMonitors()
        return true
    }

    @discardableResult
    private func handleActiveGestureDrag(screenPoint: NSPoint) -> Bool {
        guard case .idle = gestureMode else {
            // 若鼠标左键已松开（例如跨显示器丢事件），立即结束手势
            if NSEvent.pressedMouseButtons & 0x1 == 0 {
                endActiveGesture()
                return false
            }
            switch gestureMode {
            case .idle:
                return false
            case .dragging(let startMouse, let startOrigin, let prevDist):
                let dx = screenPoint.x - startMouse.x
                let dy = screenPoint.y - startMouse.y
                let dist = max(prevDist, hypot(dx, dy))
                gestureMode = .dragging(startMouseScreen: startMouse, startOrigin: startOrigin, movedDistance: dist)
                setFrameOrigin(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
                NSCursor.closedHand.set()
                return true

            case .resizing(let zone, let startMouse, let startFrame):
                let newFrame = computeResizedFrame(
                    zone: zone,
                    startFrame: startFrame,
                    dx: screenPoint.x - startMouse.x,
                    dy: screenPoint.y - startMouse.y
                )
                setFrame(newFrame, display: true)
                syncZoomFactorFromFrame(newFrame.size)
                zone.cursor.set()
                return true
            }
        }
        return false
    }

    @discardableResult
    private func handleActiveGestureMouseUp(clickCount: Int) -> Bool {
        let mode = gestureMode
        guard case .idle = mode else {
            endActiveGesture()
            if case .dragging(_, _, let dist) = mode, dist < 3.5, clickCount == 2 {
                resetToOriginalSize()
            }
            updateHoverAndCursor(atScreenPoint: NSEvent.mouseLocation)
            return true
        }
        return false
    }

    private func installActiveGestureMonitors() {
        removeActiveGestureMonitors()
        let mask: NSEvent.EventTypeMask = [.leftMouseDragged, .leftMouseUp]

        activeGestureLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                switch event.type {
                case .leftMouseDragged:
                    return self.handleActiveGestureDrag(screenPoint: NSEvent.mouseLocation)
                case .leftMouseUp:
                    return self.handleActiveGestureMouseUp(clickCount: event.clickCount)
                default:
                    return false
                }
            }
            return handled ? nil : event
        }

        activeGestureGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let eventType = event.type
            let clicks = event.clickCount
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch eventType {
                case .leftMouseDragged:
                    _ = self.handleActiveGestureDrag(screenPoint: NSEvent.mouseLocation)
                case .leftMouseUp:
                    _ = self.handleActiveGestureMouseUp(clickCount: clicks)
                default:
                    break
                }
            }
        }
    }

    private func removeActiveGestureMonitors() {
        if let m = activeGestureLocalMonitor {
            NSEvent.removeMonitor(m)
            activeGestureLocalMonitor = nil
        }
        if let m = activeGestureGlobalMonitor {
            NSEvent.removeMonitor(m)
            activeGestureGlobalMonitor = nil
        }
    }

    private func endActiveGesture() {
        gestureMode = .idle
        removeActiveGestureMonitors()
    }

    private func installPersistentMonitors() {
        removePersistentMonitors()

        hoverLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseEntered, .mouseExited]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.updateHoverAndCursor(atScreenPoint: NSEvent.mouseLocation)
            }
            return event
        }

        hoverGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateHoverAndCursor(atScreenPoint: NSEvent.mouseLocation)
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.keyCode == 53 else { return false }
                // 任何其他窗口或 NSPanel（截图蒙层/录屏工具栏/取色器/标尺/颜色面板等）作为 keyWindow 时绝不截胡 ESC
                if self.isKeyWindow {
                    self.close()
                    return true
                }
                if NSApp.keyWindow == nil && self.frame.contains(NSEvent.mouseLocation) {
                    self.close()
                    return true
                }
                return false
            }
            return handled ? nil : event
        }
    }

    private func removePersistentMonitors() {
        if let m = hoverLocalMonitor { NSEvent.removeMonitor(m); hoverLocalMonitor = nil }
        if let m = hoverGlobalMonitor { NSEvent.removeMonitor(m); hoverGlobalMonitor = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
    }

    fileprivate func updateHoverAndCursor(atScreenPoint screenPoint: NSPoint) {
        if case .idle = gestureMode {} else { return }

        let topWinNum = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        let inside = frame.contains(screenPoint) && (topWinNum == windowNumber)
        if pinState.isHovered != inside {
            withAnimation(.easeInOut(duration: 0.14)) {
                pinState.isHovered = inside
            }
        }

        if inside {
            lastHoverInside = true
            let winPt = NSPoint(x: screenPoint.x - frame.origin.x, y: screenPoint.y - frame.origin.y)
            if isOverInteractiveControl(windowPoint: winPt) {
                NSCursor.arrow.set()
            } else {
                let zone = detectResizeZone(atWindowPoint: winPt)
                if zone != .none {
                    zone.cursor.set()
                } else {
                    NSCursor.openHand.set()
                }
            }
        } else if lastHoverInside {
            lastHoverInside = false
            NSCursor.arrow.set()
        }
    }

    private func detectResizeZone(atWindowPoint pt: NSPoint) -> PinnedWindowResizeZone {
        let w = frame.width
        let h = frame.height
        guard w > 32, h > 32 else { return .none }

        let nearLeft = pt.x <= cornerThreshold
        let nearRight = pt.x >= w - cornerThreshold
        let nearBottom = pt.y <= cornerThreshold
        let nearTop = pt.y >= h - cornerThreshold

        if nearTop && nearLeft { return .topLeft }
        if nearTop && nearRight { return .topRight }
        if nearBottom && nearLeft { return .bottomLeft }
        if nearBottom && nearRight { return .bottomRight }

        if pt.x <= edgeThreshold { return .left }
        if pt.x >= w - edgeThreshold { return .right }
        if pt.y <= edgeThreshold { return .bottom }
        if pt.y >= h - edgeThreshold { return .top }

        return .none
    }

    private func computeResizedFrame(
        zone: PinnedWindowResizeZone,
        startFrame start: NSRect,
        dx: CGFloat,
        dy: CGFloat
    ) -> NSRect {
        let minW = minWindowSize.width
        let minH = minWindowSize.height
        let maxDims = maxWindowDimensions
        let maxW = maxDims.width
        let maxH = maxDims.height
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        let lockAspect = (CapturePreferences.shared.quickAccessPinZoomMode == .windowFollowsImage) && !optionHeld

        var newMinX = start.minX
        var newMaxX = start.maxX
        var newMinY = start.minY
        var newMaxY = start.maxY

        switch zone {
        case .left, .topLeft, .bottomLeft:
            newMinX = max(start.maxX - maxW, min(start.maxX - minW, start.minX + dx))
        case .right, .topRight, .bottomRight:
            newMaxX = min(start.minX + maxW, max(start.minX + minW, start.maxX + dx))
        default:
            break
        }

        switch zone {
        case .bottom, .bottomLeft, .bottomRight:
            newMinY = max(start.maxY - maxH, min(start.maxY - minH, start.minY + dy))
        case .top, .topLeft, .topRight:
            newMaxY = min(start.minY + maxH, max(start.minY + minH, start.maxY + dy))
        default:
            break
        }

        var targetW = min(maxW, max(minW, newMaxX - newMinX))
        var targetH = min(maxH, max(minH, newMaxY - newMinY))

        if lockAspect {
            let aspect = imageAspect
            let minScaleFromStart = max(minW / max(1, start.width), minH / max(1, start.height))
            let maxScaleByDims = min(maxW / max(1, start.width), maxH / max(1, start.height))
            let maxScaleFromStart = max(minScaleFromStart, min(maxScaleByDims, 5.0 * baseLogicalSize.width / max(1, start.width)))

            // 四角拖拽采用连续对角线向量投影，彻底消除传统 |dx| vs |dy| 分支切换在 100%~80% 产生的跳变！
            let rawW = max(1, newMaxX - newMinX)
            let rawH = max(1, newMaxY - newMinY)
            let denom = max(1, start.width * start.width + start.height * start.height)
            let projectedScale = min(maxScaleFromStart, max(minScaleFromStart, (rawW * start.width + rawH * start.height) / denom))

            switch zone {
            case .left:
                let s = min(maxScaleFromStart, max(minScaleFromStart, targetW / max(1, start.width)))
                targetW = start.width * s
                targetH = targetW / aspect
                newMinX = start.maxX - targetW
                newMinY = start.midY - targetH * 0.5
            case .right:
                let s = min(maxScaleFromStart, max(minScaleFromStart, targetW / max(1, start.width)))
                targetW = start.width * s
                targetH = targetW / aspect
                newMinX = start.minX
                newMinY = start.midY - targetH * 0.5
            case .top:
                let s = min(maxScaleFromStart, max(minScaleFromStart, targetH / max(1, start.height)))
                targetH = start.height * s
                targetW = targetH * aspect
                newMinX = start.midX - targetW * 0.5
                newMinY = start.minY
            case .bottom:
                let s = min(maxScaleFromStart, max(minScaleFromStart, targetH / max(1, start.height)))
                targetH = start.height * s
                targetW = targetH * aspect
                newMinX = start.midX - targetW * 0.5
                newMinY = start.maxY - targetH
            case .topLeft:
                targetW = start.width * projectedScale
                targetH = targetW / aspect
                newMinX = start.maxX - targetW
                newMinY = start.minY
            case .topRight:
                targetW = start.width * projectedScale
                targetH = targetW / aspect
                newMinX = start.minX
                newMinY = start.minY
            case .bottomLeft:
                targetW = start.width * projectedScale
                targetH = targetW / aspect
                newMinX = start.maxX - targetW
                newMinY = start.maxY - targetH
            case .bottomRight:
                targetW = start.width * projectedScale
                targetH = targetW / aspect
                newMinX = start.minX
                newMinY = start.maxY - targetH
            case .none:
                break
            }
            pinState.isFreeResized = false
            return NSRect(x: newMinX, y: newMinY, width: targetW, height: targetH)
        } else {
            pinState.isFreeResized = true
            return NSRect(x: newMinX, y: newMinY, width: targetW, height: targetH)
        }
    }

    private func isOverInteractiveControl(windowPoint: NSPoint) -> Bool {
        guard let contentView else { return false }
        let ptInContent = contentView.convert(windowPoint, from: nil)
        var stack: [NSView] = [contentView]
        while let v = stack.popLast() {
            if !v.isHidden && v.alphaValue > 0.01 {
                if v is PinWindowActionExclusionNSView {
                    let rect = v.convert(v.bounds, to: contentView).insetBy(dx: -3, dy: -3)
                    if rect.contains(ptInContent) {
                        return true
                    }
                }
                stack.append(contentsOf: v.subviews)
            }
        }
        return false
    }

    // MARK: - Actions & Zoom

    private func syncZoomFactorFromFrame(_ size: CGSize) {
        guard baseLogicalSize.width > 1 else { return }
        if CapturePreferences.shared.quickAccessPinZoomMode == .windowFollowsImage {
            pinState.zoomFactor = max(minZoomFactor, min(5.0, size.width / baseLogicalSize.width))
        }
    }

    private func adjustZoom(by delta: CGFloat) {
        applyZoomFactor(pinState.zoomFactor + delta)
    }

    private func applyZoomFactor(_ targetFactor: CGFloat) {
        let next = max(minZoomFactor, min(5.0, targetFactor))
        guard abs(next - pinState.zoomFactor) > 0.0005 else { return }
        pinState.zoomFactor = next
        if CapturePreferences.shared.quickAccessPinZoomMode == .windowFollowsImage {
            let newW = baseLogicalSize.width * next
            let newH = newW / imageAspect
            let cur = frame
            let newFrame = NSRect(
                x: cur.midX - newW * 0.5,
                y: cur.midY - newH * 0.5,
                width: newW,
                height: newH
            )
            pinState.isFreeResized = false
            setFrame(newFrame, display: true)
            invalidateShadow()
        }
    }

    private func resetToOriginalSize() {
        pinState.zoomFactor = 1.0
        pinState.isFreeResized = false
        let cur = frame
        let newFrame = NSRect(
            x: cur.midX - baseLogicalSize.width * 0.5,
            y: cur.midY - baseLogicalSize.height * 0.5,
            width: baseLogicalSize.width,
            height: baseLogicalSize.height
        )
        setFrame(newFrame, display: true)
        invalidateShadow()
    }

    private func toggleHalfOpacity() {
        pinState.isLockedOpacity.toggle()
        alphaValue = pinState.isLockedOpacity ? 0.55 : 1.0
    }

    private func presentContextMenu(with event: NSEvent) {
        guard let contentView else { return }
        let menu = NSMenu()
        let copyItem = NSMenuItem(title: "复制图片", action: #selector(contextCopyImage), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        let saveItem = NSMenuItem(title: "另存为…", action: #selector(contextSaveImage), keyEquivalent: "")
        saveItem.target = self
        menu.addItem(saveItem)

        let openItem = NSMenuItem(title: "在 Plane 中打开", action: #selector(contextOpenImage), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let resetItem = NSMenuItem(title: "重置大小 (100%)", action: #selector(contextResetSize), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        let opacityItem = NSMenuItem(
            title: pinState.isLockedOpacity ? "恢复不透明 (100%)" : "切换半透明对比 (55%)",
            action: #selector(contextToggleOpacity),
            keyEquivalent: ""
        )
        opacityItem.target = self
        menu.addItem(opacityItem)

        if hasBackedFile && FileManager.default.fileExists(atPath: fileURLRef.path) {
            menu.addItem(.separator())
            let finderItem = NSMenuItem(title: "在访达中显示", action: #selector(contextRevealInFinder), keyEquivalent: "")
            finderItem.target = self
            menu.addItem(finderItem)
        }

        menu.addItem(.separator())
        let deleteItem = NSMenuItem(title: "删除并关闭钉图", action: #selector(contextDeleteImage), keyEquivalent: "")
        deleteItem.target = self
        menu.addItem(deleteItem)

        let closeItem = NSMenuItem(title: "关闭钉图 (ESC)", action: #selector(contextCloseWindow), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        NSMenu.popUpContextMenu(menu, with: event, for: contentView)
    }

    @objc private func contextCopyImage() { onCopyCallback() }
    @objc private func contextSaveImage() { onSaveCallback() }
    @objc private func contextOpenImage() { onOpenCallback() }
    @objc private func contextDeleteImage() { onDeleteCallback() }
    @objc private func contextResetSize() { resetToOriginalSize() }
    @objc private func contextToggleOpacity() { toggleHalfOpacity() }
    @objc private func contextRevealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([fileURLRef])
    }
    @objc private func contextCloseWindow() { close() }
}

private struct PinnedScreenshotContentView: View {
    let nsImage: NSImage
    let isExtremeAspect: Bool
    @ObservedObject var state: PinnedWindowState
    let onZoomDelta: (CGFloat) -> Void
    let onResetSize: () -> Void
    let onToggleOpacity: () -> Void
    let onCopy: () -> Void
    let onSave: () -> Void
    let onOpen: () -> Void
    let onDelete: () -> Void
    let onClose: () -> Void

    @ObservedObject private var prefs = CapturePreferences.shared

    var body: some View {
        let enabledActions = prefs.orderedEnabledPinnedWindowActions
        let isFixedViewport = prefs.quickAccessPinZoomMode == .fixedViewport
        let scale = isFixedViewport ? state.zoomFactor : 1.0
        let useFitMode = isFixedViewport || state.isFreeResized || isExtremeAspect

        ZStack(alignment: .topTrailing) {
            if useFitMode {
                Color.black.opacity(0.86)
            }

            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: useFitMode ? .fit : .fill)
                .scaleEffect(scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .allowsHitTesting(false)

            if state.isHovered && !enabledActions.isEmpty {
                PinnedWindowActionBarView(
                    actions: enabledActions,
                    zoomPercent: state.zoomPercent,
                    isHalfOpacity: state.isLockedOpacity,
                    showZoomBadge: true
                ) { action in
                    triggerPinnedAction(action)
                }
                .padding(.top, 12)
                .padding(.trailing, 12)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(state.isHovered ? 0.42 : 0.24), lineWidth: 1)
                .allowsHitTesting(false)
        )
    }

    private func triggerPinnedAction(_ action: PinnedWindowActionKind) {
        switch action {
        case .zoomOut:
            onZoomDelta(-0.15)
        case .zoomIn:
            onZoomDelta(0.15)
        case .opacity:
            onToggleOpacity()
        case .copy:
            onCopy()
        case .save:
            onSave()
        case .open:
            onOpen()
        case .delete:
            onDelete()
        case .close:
            onClose()
        }
    }
}
