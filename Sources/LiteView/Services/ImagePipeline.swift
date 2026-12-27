import AppKit
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import Photos
import UniformTypeIdentifiers
import Vision

enum SupportedImages {
    static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "tiff", "tif", "bmp", "avif", "dng", "cr2", "nef", "arw"
    ]

    static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "3gp", "mpg", "mpeg"
    ]

    static func isVideo(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if videoExtensions.contains(ext) {
            return true
        }
        if imageExtensions.contains(ext) || ext.isEmpty {
            return false
        }
        if let res = try? url.resourceValues(forKeys: [.contentTypeKey]),
           let type = res.contentType,
           type.conforms(to: .movie) {
            return true
        }
        return false
    }

    static func isSupported(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) || videoExtensions.contains(ext) {
            return true
        }
        guard !ext.isEmpty else { return false }
        if let res = try? url.resourceValues(forKeys: [.contentTypeKey]),
           let type = res.contentType,
           (type.conforms(to: .image) || type.conforms(to: .movie)) {
            return true
        }
        return false
    }
}

final class ImageCacheService {
    static let shared = ImageCacheService()

    private let imageCache = NSCache<NSString, CIImage>()
    private let thumbCache = NSCache<NSString, NSImage>()
    let thumbLoadQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.liteview.thumbLoadQueue"
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()

    private let formatterLock = NSLock()
    private let photosCacheLock = NSLock()

    private let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy年M月d日 HH:mm"
        return df
    }()

    private let exifFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return df
    }()

    private let byteFormatter: ByteCountFormatter = {
        let bf = ByteCountFormatter()
        bf.allowedUnits = [.useKB, .useMB]
        bf.countStyle = .file
        return bf
    }()

    private func formatDate(_ date: Date) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return dateFormatter.string(from: date)
    }

    private func parseDisplayDate(_ str: String) -> Date? {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return dateFormatter.date(from: str)
    }

    private func parseExifDate(_ str: String) -> Date? {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return exifFormatter.date(from: str)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        return byteFormatter.string(fromByteCount: bytes)
    }

    private init() {
        imageCache.countLimit = 1
        thumbCache.countLimit = 64
    }

    /// 仅释放大图解码缓存（不影响多窗口下的网格缩略图队列）
    func clearImageDecodeCacheOnly() {
        imageCache.removeAllObjects()
    }

    /// 释放全部全尺寸图片与解码缓存，实现极低内存常驻后台
    func clearFullMemoryCaches() {
        thumbLoadQueue.cancelAllOperations()
        imageCache.removeAllObjects()
        thumbCache.removeAllObjects()
        photosCacheLock.lock()
        cachedPhotosLibraryEntries.removeAll()
        photosCacheLock.unlock()
        LiteViewMemoryReclaimer.reclaimNow()
    }

    // MARK: - Folder Scanning & Metadata

    func scanFolderEntries(for rawURL: URL) -> [PhotoEntry] {
        scanFolderEntriesFast(for: rawURL)
    }

    /// 极速分批目录扫描：仅枚举文件 URL 并构建轻量占位条目，不阻塞在全目录 EXIF / 视频头解析上
    func scanFolderEntriesFast(for rawURL: URL) -> [PhotoEntry] {
        let url = rawURL.standardizedFileURL
        _ = url.startAccessingSecurityScopedResource()

        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let folderURL: URL
        if exists && isDir.boolValue {
            folderURL = url
        } else {
            folderURL = url.deletingLastPathComponent()
        }

        _ = folderURL.startAccessingSecurityScopedResource()

        var mediaURLs = collectImagesInDirectory(folderURL)

        // 如果选中的是文件夹且顶层没有直接媒体，则递归向下最多 3 层扫描（跳过包目录）
        if mediaURLs.isEmpty, exists && isDir.boolValue {
            mediaURLs = collectImagesRecursively(in: folderURL, maxDepth: 3, limit: 600)
        }

        if mediaURLs.isEmpty && !isDir.boolValue && SupportedImages.isSupported(url) {
            mediaURLs = [url]
        }

        let sorted = mediaURLs.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }

        return sorted.map { makeFastStubEntry(for: $0) }
    }

    func makeFastStubEntry(for url: URL) -> PhotoEntry {
        let std = url.standardizedFileURL
        let isVid = SupportedImages.isVideo(std)
        let extBadge = std.pathExtension.uppercased().isEmpty ? (isVid ? "VID" : "IMG") : std.pathExtension.uppercased()
        let res = try? std.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
        let date = res?.creationDate ?? res?.contentModificationDate ?? Date.distantPast
        let dateText = date > Date.distantPast ? formatDate(date) : ""
        let bytes = Int64(res?.fileSize ?? 0)
        let sizeText = bytes > 0 ? formatBytes(bytes) : "—"

        return PhotoEntry(
            id: std.path,
            url: std,
            phAssetLocalIdentifier: nil,
            mediaKind: isVid ? .video : .image,
            durationSeconds: nil,
            isMetadataLoaded: false,
            title: std.lastPathComponent,
            dateString: dateText,
            captureDate: date,
            fileSizeBytes: bytes,
            formatBadge: extBadge,
            dimensionsString: isVid ? "视频文件" : "加载中…",
            fileSizeString: sizeText,
            cameraModelString: isVid ? "视频媒体" : "未知设备",
            lensAndExposureString: isVid ? "正在读取视频信息" : "无曝光参数",
            colorSpaceString: isVid ? "YUV / sRGB" : "sRGB",
            locationOrPathString: std.deletingLastPathComponent().path,
            aspectRatio: isVid ? (16.0 / 9.0) : (4.0 / 3.0),
            demoPalette: nil
        )
    }

    private func collectImagesInDirectory(_ dirURL: URL) -> [URL] {
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return contents.filter { SupportedImages.isSupported($0) }
    }

    private func collectImagesRecursively(in rootURL: URL, maxDepth: Int, limit: Int) -> [URL] {
        var collected: [URL] = []

        func walk(_ dir: URL, depth: Int) {
            guard depth <= maxDepth, collected.count < limit else { return }
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .contentTypeKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in contents {
                if collected.count >= limit { break }
                let res = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                let isDir = res?.isDirectory ?? false
                let isPkg = res?.isPackage ?? false
                if isDir {
                    if !isPkg {
                        walk(item, depth: depth + 1)
                    }
                } else if SupportedImages.isSupported(item) {
                    collected.append(item)
                }
            }
        }

        walk(rootURL, depth: 1)
        return collected
    }

    func makePhotoEntry(for url: URL) -> PhotoEntry {
        let std = url.standardizedFileURL
        let isVid = SupportedImages.isVideo(std)
        var dateText = ""
        var resolvedDate: Date?
        var width: Int = 0
        var height: Int = 0
        var aspect: CGFloat = isVid ? (16.0 / 9.0) : (4.0 / 3.0)
        var cameraModel = isVid ? "视频媒体" : "未知设备"
        var lensAndExposure = "无曝光参数"
        var colorSpace = isVid ? "Rec.709 / P3" : "sRGB"
        var durationSeconds: Double? = nil

        if isVid {
            final class VideoMetaBox: @unchecked Sendable {
                let lock = NSLock()
                var durationSeconds: Double?
                var width: Int = 0
                var height: Int = 0
                var aspect: CGFloat = 16.0 / 9.0
                var lensAndExposure: String = "无曝光参数"
            }
            let box = VideoMetaBox()
            let asset = AVURLAsset(url: std)
            let sema = DispatchSemaphore(value: 0)
            Task.detached(priority: .utility) {
                var dSec: Double?
                var w = 0
                var h = 0
                var asp: CGFloat = 16.0 / 9.0
                var lens = "无曝光参数"
                if let durTime = try? await asset.load(.duration) {
                    let dur = CMTimeGetSeconds(durTime)
                    if dur.isFinite && dur > 0 {
                        dSec = dur
                    }
                }
                if let track = (try? await asset.loadTracks(withMediaType: .video))?.first {
                    let natSize = (try? await track.load(.naturalSize)) ?? .zero
                    let prefTransform = (try? await track.load(.preferredTransform)) ?? .identity
                    let nat = natSize.applying(prefTransform)
                    w = Int(abs(round(nat.width)))
                    h = Int(abs(round(nat.height)))
                    if w > 0 && h > 0 {
                        asp = CGFloat(w) / CGFloat(h)
                    }
                    let fps = (try? await track.load(.nominalFrameRate)) ?? 0
                    let durStr = dSec.map { d -> String in
                        let tot = Int(round(d))
                        return String(format: "%d:%02d", tot / 60, tot % 60)
                    } ?? ""
                    var infoParts: [String] = []
                    if !durStr.isEmpty { infoParts.append("时长 \(durStr)") }
                    if fps > 1 { infoParts.append(String(format: "%.0f fps", fps)) }
                    if !infoParts.isEmpty {
                        lens = infoParts.joined(separator: "  ·  ")
                    }
                }
                box.lock.lock()
                box.durationSeconds = dSec
                box.width = w
                box.height = h
                box.aspect = asp
                box.lensAndExposure = lens
                box.lock.unlock()
                sema.signal()
            }
            _ = sema.wait(timeout: .now() + 2.0)
            box.lock.lock()
            durationSeconds = box.durationSeconds
            width = box.width
            height = box.height
            aspect = box.aspect
            lensAndExposure = box.lensAndExposure
            box.lock.unlock()
        } else if let source = CGImageSourceCreateWithURL(std as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [CFString: Any] {
            let rawW = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
            let rawH = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
            let orient = (props[kCGImagePropertyOrientation] as? Int) ?? 1
            if [5, 6, 7, 8].contains(orient) {
                width = rawH
                height = rawW
            } else {
                width = rawW
                height = rawH
            }
            if width > 0 && height > 0 {
                aspect = CGFloat(width) / CGFloat(height)
            }

            if let profile = props[kCGImagePropertyProfileName] as? String, !profile.isEmpty {
                colorSpace = profile
            } else if let csModel = props[kCGImagePropertyColorModel] as? String {
                colorSpace = csModel
            }

            if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                let make = (tiff[kCGImagePropertyTIFFMake] as? String) ?? ""
                let model = (tiff[kCGImagePropertyTIFFModel] as? String) ?? ""
                let combined = [make, model].filter { !$0.isEmpty }.joined(separator: " ")
                if !combined.isEmpty {
                    cameraModel = combined
                }
            }

            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                if let rawDate = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
                   let parsed = parseExifDate(rawDate) {
                    resolvedDate = parsed
                    dateText = formatDate(parsed)
                }

                var parts: [String] = []
                if let focal = exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Int {
                    parts.append("\(focal)mm")
                } else if let focalDouble = exif[kCGImagePropertyExifFocalLength] as? Double {
                    parts.append(String(format: "%.0fmm", focalDouble))
                }
                if let fNum = exif[kCGImagePropertyExifFNumber] as? Double {
                    parts.append(String(format: "ƒ/%.1f", fNum))
                }
                if let expTime = exif[kCGImagePropertyExifExposureTime] as? Double, expTime > 0 {
                    if expTime < 1.0 {
                        parts.append("1/\(max(1, Int(round(1.0 / expTime))))s")
                    } else {
                        parts.append(String(format: "%.1fs", expTime))
                    }
                }
                if let isoArr = exif[kCGImagePropertyExifISOSpeedRatings] as? [Int], let iso = isoArr.first {
                    parts.append("ISO \(iso)")
                }
                if !parts.isEmpty {
                    lensAndExposure = parts.joined(separator: "  ·  ")
                }
            }
        }

        let res = try? std.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
        if dateText.isEmpty {
            if let date = res?.creationDate ?? res?.contentModificationDate {
                resolvedDate = date
                dateText = formatDate(date)
            } else {
                dateText = "未知日期"
            }
        }

        let fileBytes = Int64(res?.fileSize ?? 0)
        let fileSizeText: String
        if fileBytes > 0 {
            fileSizeText = formatBytes(fileBytes)
        } else {
            fileSizeText = "—"
        }

        let mp = Double(width * height) / 1_000_000.0
        let dimText: String
        if width > 0 && height > 0 {
            if isVid {
                dimText = "\(width) × \(height)"
            } else if mp >= 0.1 {
                dimText = String(format: "%d × %d (%.1f MP)", width, height, mp)
            } else {
                dimText = "\(width) × \(height)"
            }
        } else {
            dimText = isVid ? "视频" : "未知尺寸"
        }

        let extBadge = std.pathExtension.uppercased().isEmpty ? (isVid ? "VID" : "IMG") : std.pathExtension.uppercased()

        return PhotoEntry(
            id: std.path,
            url: std,
            phAssetLocalIdentifier: nil,
            mediaKind: isVid ? .video : .image,
            durationSeconds: durationSeconds,
            isMetadataLoaded: true,
            title: std.lastPathComponent,
            dateString: dateText,
            captureDate: resolvedDate ?? Date.distantPast,
            fileSizeBytes: fileBytes,
            formatBadge: extBadge,
            dimensionsString: dimText,
            fileSizeString: fileSizeText,
            cameraModelString: cameraModel,
            lensAndExposureString: lensAndExposure,
            colorSpaceString: colorSpace,
            locationOrPathString: std.deletingLastPathComponent().path,
            aspectRatio: min(max(aspect, 0.25), 4.0),
            demoPalette: nil
        )
    }

    /// 获取指定文件夹的直接子文件夹列表（按自然名称排序，跳过隐藏目录与包目录）
    func directSubdirectories(of folderURL: URL) -> [URL] {
        let std = folderURL.standardizedFileURL
        _ = std.startAccessingSecurityScopedResource()
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: std,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return contents.filter { item in
            let res = try? item.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            return (res?.isDirectory ?? false) && !(res?.isPackage ?? false)
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    // MARK: - Built-in Demo Gallery

    func makeDemoEntries() -> [PhotoEntry] {
        let specs: [(String, String, String, Int, Int, String, String, String, [NSColor])] = [
            ("IMG_4821_山川晨雾.HEIC", "2026年10月14日 06:42", "HEIC", 4032, 3024, "3.8 MB", "Apple iPhone 16 Pro", "24mm  ·  ƒ/1.78  ·  1/420s  ·  ISO 64", [
                NSColor(calibratedRed: 0.10, green: 0.22, blue: 0.42, alpha: 1),
                NSColor(calibratedRed: 0.34, green: 0.48, blue: 0.68, alpha: 1),
                NSColor(calibratedRed: 0.88, green: 0.66, blue: 0.52, alpha: 1)
            ]),
            ("IMG_4822_海岸落日.HEIC", "2026年10月15日 17:58", "HEIC", 4032, 2268, "3.2 MB", "Apple iPhone 16 Pro", "48mm  ·  ƒ/1.78  ·  1/850s  ·  ISO 50", [
                NSColor(calibratedRed: 0.16, green: 0.14, blue: 0.36, alpha: 1),
                NSColor(calibratedRed: 0.72, green: 0.32, blue: 0.42, alpha: 1),
                NSColor(calibratedRed: 0.96, green: 0.68, blue: 0.32, alpha: 1)
            ]),
            ("IMG_4825_秋日林间人像.JPG", "2026年10月18日 15:20", "JPEG", 3024, 4032, "4.5 MB", "Sony ILCE-7RM5", "85mm  ·  ƒ/1.4  ·  1/1000s  ·  ISO 100", [
                NSColor(calibratedRed: 0.18, green: 0.28, blue: 0.22, alpha: 1),
                NSColor(calibratedRed: 0.56, green: 0.42, blue: 0.24, alpha: 1),
                NSColor(calibratedRed: 0.85, green: 0.68, blue: 0.38, alpha: 1)
            ]),
            ("IMG_4829_极光冰原.PNG", "2026年10月21日 23:14", "PNG", 3840, 2160, "8.6 MB", "Nikon Z8", "14mm  ·  ƒ/2.8  ·  4.0s  ·  ISO 1600", [
                NSColor(calibratedRed: 0.05, green: 0.15, blue: 0.26, alpha: 1),
                NSColor(calibratedRed: 0.12, green: 0.58, blue: 0.52, alpha: 1),
                NSColor(calibratedRed: 0.42, green: 0.85, blue: 0.68, alpha: 1)
            ]),
            ("IMG_4833_建筑几何.HEIC", "2026年10月26日 11:05", "HEIC", 3024, 3024, "2.4 MB", "Apple iPhone 16 Pro", "120mm  ·  ƒ/2.8  ·  1/1200s  ·  ISO 32", [
                NSColor(calibratedRed: 0.20, green: 0.24, blue: 0.30, alpha: 1),
                NSColor(calibratedRed: 0.45, green: 0.54, blue: 0.64, alpha: 1),
                NSColor(calibratedRed: 0.82, green: 0.86, blue: 0.90, alpha: 1)
            ]),
            ("IMG_4838_城市霓虹夜景.JPG", "2026年11月02日 21:36", "JPEG", 4032, 2688, "5.1 MB", "Leica Q3", "28mm  ·  ƒ/1.7  ·  1/125s  ·  ISO 400", [
                NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.22, alpha: 1),
                NSColor(calibratedRed: 0.48, green: 0.18, blue: 0.58, alpha: 1),
                NSColor(calibratedRed: 0.18, green: 0.68, blue: 0.88, alpha: 1)
            ]),
            ("IMG_4842_静物咖啡.HEIC", "2026年11月08日 10:15", "HEIC", 3024, 4032, "2.9 MB", "Apple iPhone 16 Pro", "35mm  ·  ƒ/1.78  ·  1/160s  ·  ISO 125", [
                NSColor(calibratedRed: 0.22, green: 0.16, blue: 0.14, alpha: 1),
                NSColor(calibratedRed: 0.52, green: 0.38, blue: 0.28, alpha: 1),
                NSColor(calibratedRed: 0.82, green: 0.72, blue: 0.62, alpha: 1)
            ]),
            ("IMG_4849_雪山全景.PNG", "2026年11月12日 08:50", "PNG", 5120, 2160, "9.4 MB", "Hasselblad X2D 100C", "38mm  ·  ƒ/4.0  ·  1/640s  ·  ISO 64", [
                NSColor(calibratedRed: 0.15, green: 0.28, blue: 0.48, alpha: 1),
                NSColor(calibratedRed: 0.48, green: 0.66, blue: 0.84, alpha: 1),
                NSColor(calibratedRed: 0.92, green: 0.95, blue: 0.98, alpha: 1)
            ]),
            ("IMG_4855_沙漠星轨.HEIC", "2026年11月16日 22:08", "HEIC", 4032, 3024, "4.1 MB", "Apple iPhone 16 Pro", "24mm  ·  ƒ/1.78  ·  10.0s  ·  ISO 800", [
                NSColor(calibratedRed: 0.09, green: 0.11, blue: 0.24, alpha: 1),
                NSColor(calibratedRed: 0.38, green: 0.26, blue: 0.48, alpha: 1),
                NSColor(calibratedRed: 0.78, green: 0.52, blue: 0.36, alpha: 1)
            ])
        ]

        return specs.enumerated().map { idx, item in
            let (title, dateStr, fmt, w, h, sizeStr, cam, lens, palette) = item
            let mp = Double(w * h) / 1_000_000.0
            let parsedDate = parseDisplayDate(dateStr) ?? Date().addingTimeInterval(TimeInterval(-idx * 86400))
            let approxBytes = Int64((Double(idx) + 2.4) * 1_048_576)
            return PhotoEntry(
                id: "demo_\(idx)",
                url: nil,
                phAssetLocalIdentifier: nil,
                title: title,
                dateString: dateStr,
                captureDate: parsedDate,
                fileSizeBytes: approxBytes,
                formatBadge: fmt,
                dimensionsString: String(format: "%d × %d (%.1f MP)", w, h, mp),
                fileSizeString: sizeStr,
                cameraModelString: cam,
                lensAndExposureString: lens,
                colorSpaceString: "Display P3",
                locationOrPathString: "内置精选图库 / 演示图集",
                aspectRatio: CGFloat(w) / CGFloat(h),
                demoPalette: palette
            )
        }
    }

    // MARK: - Loading Full Image & Thumbnail

    func primeCachedCIImage(_ ciImage: CIImage, forEntryID id: String) {
        imageCache.setObject(ciImage, forKey: id as NSString)
    }

    func invalidateThumbnail(forEntryID id: String) {
        thumbCache.removeObject(forKey: id as NSString)
    }

    func invalidateAllCaches(forEntryID id: String) {
        let key = id as NSString
        imageCache.removeObject(forKey: key)
        thumbCache.removeObject(forKey: key)
    }

    func renameCachedEntry(from oldID: String, to newID: String) {
        guard oldID != newID else { return }
        let oldKey = oldID as NSString
        let newKey = newID as NSString
        if let img = imageCache.object(forKey: oldKey) {
            imageCache.setObject(img, forKey: newKey)
            imageCache.removeObject(forKey: oldKey)
        }
        if let thumb = thumbCache.object(forKey: oldKey) {
            thumbCache.setObject(thumb, forKey: newKey)
            thumbCache.removeObject(forKey: oldKey)
        }
    }

    func loadCIImage(for entry: PhotoEntry) -> CIImage? {
        if entry.mediaKind == .video {
            return nil
        }
        let key = entry.id as NSString
        if let cached = imageCache.object(forKey: key) {
            return cached
        }

        if let url = entry.url {
            let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceShouldCacheImmediately: false
                  ] as CFDictionary) else {
                return nil
            }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let orientationRaw = props?[kCGImagePropertyOrientation] as? UInt32 ?? 1
            let normalized: CIImage
            if orientationRaw == 1 {
                normalized = CIImage(cgImage: cgImage)
            } else {
                let ciImage = CIImage(cgImage: cgImage).oriented(forExifOrientation: Int32(orientationRaw))
                normalized = ciImage.transformed(by: CGAffineTransform(
                    translationX: -ciImage.extent.origin.x,
                    y: -ciImage.extent.origin.y
                ))
            }
            imageCache.setObject(normalized, forKey: key)
            return normalized
        } else if let assetID = entry.phAssetLocalIdentifier {
            guard let ci = loadCIImageFromPhotosAsset(localIdentifier: assetID) else { return nil }
            imageCache.setObject(ci, forKey: key)
            return ci
        } else if let palette = entry.demoPalette {
            guard let cg = renderDemoCGImage(entry: entry, palette: palette, maxEdge: 1200) else { return nil }
            let ci = CIImage(cgImage: cg)
            imageCache.setObject(ci, forKey: key)
            return ci
        }
        return nil
    }

    func preload(entries: [PhotoEntry], around index: Int) {
        // 按需加载：不在后台提前预解码相邻的多张全尺寸大图，彻底杜绝无谓内存驻留
    }

    func cachedThumbnail(for entry: PhotoEntry) -> NSImage? {
        thumbCache.object(forKey: entry.id as NSString)
    }

    func loadThumbnail(for entry: PhotoEntry, maxPixelSize: CGFloat = 180) -> NSImage? {
        let key = entry.id as NSString
        if let cached = thumbCache.object(forKey: key) {
            return cached
        }

        return autoreleasepool { () -> NSImage? in
            if entry.mediaKind == .video, let url = entry.url {
                final class ThumbBox: @unchecked Sendable {
                    let lock = NSLock()
                    var cgImage: CGImage?
                }
                let box = ThumbBox()
                let asset = AVURLAsset(url: url)
                let gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: maxPixelSize * 1.5, height: maxPixelSize * 1.5)
                let time = CMTime(seconds: 0.2, preferredTimescale: 600)
                let sema = DispatchSemaphore(value: 0)
                gen.generateCGImageAsynchronously(for: time) { img, _, _ in
                    box.lock.lock()
                    box.cgImage = img
                    box.lock.unlock()
                    sema.signal()
                }
                _ = sema.wait(timeout: .now() + 2.0)
                box.lock.lock()
                var capturedCG = box.cgImage
                box.lock.unlock()
                if capturedCG == nil {
                    let zeroSema = DispatchSemaphore(value: 0)
                    gen.generateCGImageAsynchronously(for: .zero) { img, _, _ in
                        box.lock.lock()
                        box.cgImage = img
                        box.lock.unlock()
                        zeroSema.signal()
                    }
                    _ = zeroSema.wait(timeout: .now() + 1.5)
                    box.lock.lock()
                    capturedCG = box.cgImage
                    box.lock.unlock()
                }
                if let cgThumb = capturedCG {
                    let nsImage = NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
                    thumbCache.setObject(nsImage, forKey: key)
                    return nsImage
                }
                return nil
            }

            if let url = entry.url {
                let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
                guard let source = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceShouldCacheImmediately: false
                ]
                guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                    return nil
                }
                let nsImage = NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
                thumbCache.setObject(nsImage, forKey: key)
                return nsImage
            } else if let assetID = entry.phAssetLocalIdentifier {
                guard let nsImage = loadThumbnailFromPhotosAsset(localIdentifier: assetID, maxPixelSize: maxPixelSize) else {
                    return nil
                }
                thumbCache.setObject(nsImage, forKey: key)
                return nsImage
            } else if let palette = entry.demoPalette {
                guard let cg = renderDemoCGImage(entry: entry, palette: palette, maxEdge: maxPixelSize) else { return nil }
                let nsImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                thumbCache.setObject(nsImage, forKey: key)
                return nsImage
            }
            return nil
        }
    }

    // MARK: - 系统「照片」图库 (PhotoKit 极速秒开与内存缓存)

    private var cachedPhotosLibraryEntries: [PhotoEntry] = []

    func fetchSystemPhotosLibraryEntries(limit: Int = 5000, completion: @escaping (PHAuthorizationStatus, [PhotoEntry]) -> Void) {
        // 1. 如果已有内存缓存，立即返回缓存实现 0ms 极速秒开，并在后台静默对比变更，无变化时不重复刷新避免界面闪烁
        photosCacheLock.lock()
        let previousCache = cachedPhotosLibraryEntries
        photosCacheLock.unlock()
        let servedFromCache = !previousCache.isEmpty
        if servedFromCache {
            completion(.authorized, previousCache)
        }

        let handleAuthorized: () -> Void = { [weak self] in
            DispatchQueue.global(qos: servedFromCache ? .utility : .userInteractive).async { [weak self] in
                guard let self else { return }
                let opts = PHFetchOptions()
                opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                opts.fetchLimit = limit
                let result = PHAsset.fetchAssets(with: .image, options: opts)

                var entries: [PhotoEntry] = []
                entries.reserveCapacity(result.count)
                result.enumerateObjects { asset, _, _ in
                    entries.append(self.makePhotoEntry(from: asset))
                }
                let changed = !servedFromCache
                    || entries.count != previousCache.count
                    || entries.first?.id != previousCache.first?.id
                    || entries.last?.id != previousCache.last?.id
                self.photosCacheLock.lock()
                self.cachedPhotosLibraryEntries = entries
                self.photosCacheLock.unlock()
                if changed {
                    DispatchQueue.main.async {
                        completion(.authorized, entries)
                    }
                }
            }
        }

        let currentStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch currentStatus {
        case .authorized, .limited:
            handleAuthorized()
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                if status == .authorized || status == .limited {
                    handleAuthorized()
                } else {
                    DispatchQueue.main.async {
                        completion(status, [])
                    }
                }
            }
        default:
            DispatchQueue.main.async {
                completion(currentStatus, [])
            }
        }
    }

    private func makePhotoEntry(from asset: PHAsset) -> PhotoEntry {
        // 使用 PHAsset 内存字段极速构建，绝不调用极其缓慢的 PHAssetResource.assetResources(for:) IPC 调用
        let rawFilename = (asset.value(forKey: "filename") as? String) ?? "IMG_\(asset.localIdentifier.prefix(8)).JPG"
        let extBadge = URL(fileURLWithPath: rawFilename).pathExtension.uppercased()
        let date = asset.creationDate ?? asset.modificationDate ?? Date.distantPast
        let dateText = date > Date.distantPast ? formatDate(date) : "未知日期"
        let w = asset.pixelWidth
        let h = asset.pixelHeight
        let mp = Double(w * h) / 1_000_000.0
        let dimText = (w > 0 && h > 0)
            ? (mp >= 0.1 ? String(format: "%d × %d (%.1f MP)", w, h, mp) : "\(w) × \(h)")
            : "未知尺寸"

        return PhotoEntry(
            id: "ph_\(asset.localIdentifier)",
            url: nil,
            phAssetLocalIdentifier: asset.localIdentifier,
            mediaKind: asset.mediaType == .video ? .video : .image,
            isLivePhoto: asset.mediaType == .image && asset.mediaSubtypes.contains(.photoLive),
            durationSeconds: asset.duration,
            isMetadataLoaded: true,
            title: rawFilename,
            dateString: dateText,
            captureDate: date,
            fileSizeBytes: 0,
            formatBadge: extBadge.isEmpty ? "IMG" : extBadge,
            dimensionsString: dimText,
            fileSizeString: "系统图库",
            cameraModelString: "系统「照片」图库",
            lensAndExposureString: "PhotoKit 原生图库资源",
            colorSpaceString: "Display P3",
            locationOrPathString: "系统「照片」App 图库",
            aspectRatio: (w > 0 && h > 0) ? CGFloat(w) / CGFloat(h) : 4.0 / 3.0,
            demoPalette: nil
        )
    }

    private func loadCIImageFromPhotosAsset(localIdentifier: String) -> CIImage? {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = assets.firstObject else { return nil }

        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.isNetworkAccessAllowed = true
        opts.deliveryMode = .highQualityFormat

        var resultCI: CIImage?
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, orientation, _ in
            guard let data, let ci = CIImage(data: data) else { return }
            let oriented = ci.oriented(forExifOrientation: Int32(orientation.rawValue))
            resultCI = oriented.transformed(by: CGAffineTransform(
                translationX: -oriented.extent.origin.x,
                y: -oriented.extent.origin.y
            ))
        }
        if let resultCI { return resultCI }

        var fallbackImage: NSImage?
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: PHImageManagerMaximumSize,
            contentMode: .aspectFit,
            options: opts
        ) { img, _ in
            fallbackImage = img
        }
        if let img = fallbackImage,
           let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return CIImage(cgImage: cg)
        }
        return nil
    }

    private func loadThumbnailFromPhotosAsset(localIdentifier: String, maxPixelSize: CGFloat) -> NSImage? {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = assets.firstObject else { return nil }

        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.isNetworkAccessAllowed = true
        opts.deliveryMode = .highQualityFormat
        opts.resizeMode = .fast

        var resultImage: NSImage?
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: maxPixelSize, height: maxPixelSize),
            contentMode: .aspectFill,
            options: opts
        ) { img, _ in
            resultImage = img
        }
        return resultImage
    }

    private func renderDemoCGImage(entry: PhotoEntry, palette: [NSColor], maxEdge: CGFloat) -> CGImage? {
        let aspect = entry.aspectRatio
        let width: Int
        let height: Int
        if aspect >= 1.0 {
            width = Int(maxEdge)
            height = max(1, Int(maxEdge / aspect))
        } else {
            height = Int(maxEdge)
            width = max(1, Int(maxEdge * aspect))
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let cgColors = palette.map { $0.cgColor } as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: cgColors, locations: [0.0, 0.52, 1.0]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: CGFloat(height)),
                end: CGPoint(x: CGFloat(width), y: 0),
                options: []
            )
        }

        let w = CGFloat(width)
        let h = CGFloat(height)

        ctx.saveGState()
        let orbRadius = min(w, h) * 0.16
        let orbCenter = CGPoint(x: w * 0.72, y: h * 0.64)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.28).cgColor)
        ctx.fillEllipse(in: CGRect(
            x: orbCenter.x - orbRadius,
            y: orbCenter.y - orbRadius,
            width: orbRadius * 2,
            height: orbRadius * 2
        ))

        let backMountain = CGMutablePath()
        backMountain.move(to: CGPoint(x: 0, y: 0))
        backMountain.addLine(to: CGPoint(x: 0, y: h * 0.42))
        backMountain.addLine(to: CGPoint(x: w * 0.28, y: h * 0.58))
        backMountain.addLine(to: CGPoint(x: w * 0.56, y: h * 0.36))
        backMountain.addLine(to: CGPoint(x: w * 0.82, y: h * 0.52))
        backMountain.addLine(to: CGPoint(x: w, y: h * 0.38))
        backMountain.addLine(to: CGPoint(x: w, y: 0))
        backMountain.closeSubpath()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.22).cgColor)
        ctx.addPath(backMountain)
        ctx.fillPath()

        let frontMountain = CGMutablePath()
        frontMountain.move(to: CGPoint(x: 0, y: 0))
        frontMountain.addLine(to: CGPoint(x: 0, y: h * 0.25))
        frontMountain.addLine(to: CGPoint(x: w * 0.42, y: h * 0.44))
        frontMountain.addLine(to: CGPoint(x: w * 0.74, y: h * 0.24))
        frontMountain.addLine(to: CGPoint(x: w, y: h * 0.31))
        frontMountain.addLine(to: CGPoint(x: w, y: 0))
        frontMountain.closeSubpath()
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.36).cgColor)
        ctx.addPath(frontMountain)
        ctx.fillPath()
        ctx.restoreGState()

        return ctx.makeImage()
    }

    // MARK: - Apple 原生实况照片（PHLivePhoto）加载与取消

    /// 异步加载 PHLivePhoto（避免主线程同步 fetchAssets 阻塞，并回传是否降级与真实 requestID 以支持精准取消）
    func loadLivePhoto(
        for entry: PhotoEntry,
        targetSize: CGSize = CGSize(width: 1920, height: 1920),
        onRequestCreated: @escaping @Sendable (PHImageRequestID) -> Void = { _ in },
        completion: @escaping @Sendable (PHLivePhoto?, Bool) -> Void
    ) {
        guard entry.isLivePhoto, let localID = entry.phAssetLocalIdentifier else {
            DispatchQueue.main.async { completion(nil, true) }
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil)
            guard let asset = assets.firstObject else {
                DispatchQueue.main.async { completion(nil, true) }
                return
            }
            let opts = PHLivePhotoRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.isNetworkAccessAllowed = true
            let reqID = PHImageManager.default().requestLivePhoto(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: opts
            ) { livePhoto, info in
                if (info?[PHImageCancelledKey] as? Bool) == true { return }
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded && livePhoto == nil { return }
                DispatchQueue.main.async {
                    completion(livePhoto, !isDegraded)
                }
            }
            DispatchQueue.main.async {
                onRequestCreated(reqID)
            }
        }
    }

    func cancelLivePhotoRequest(_ requestID: PHImageRequestID) {
        PHImageManager.default().cancelImageRequest(requestID)
    }

    // MARK: - 原生拖拽导出（本地文件 / 系统「照片」图库 / 内存图像均支持直接拖到桌面、访达或其他 App）

    private static let dragTempDir: URL = {
        FileManager.default.temporaryDirectory.appendingPathComponent("PlaneDragExports", isDirectory: true)
    }()

    /// 清理超过 30 分钟的旧拖拽临时文件，防止 /tmp 无限累积
    static func pruneOldDragTempFiles() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dragTempDir, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) else { return }
        let cutoff = Date().addingTimeInterval(-1800)
        for u in urls {
            if let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d < cutoff {
                try? fm.removeItem(at: u)
            }
        }
    }

    private func isValidExportData(_ data: Data, mediaKind: MediaKind) -> Bool {
        guard !data.isEmpty else { return false }
        if mediaKind == .image {
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(src) > 0 else {
                return false
            }
        }
        return true
    }

    func exportEntryData(for entry: PhotoEntry, fallbackCGImage: CGImage? = nil) -> (data: Data, fileName: String, utType: UTType)? {
        if let url = entry.url, let data = try? Data(contentsOf: url) {
            guard isValidExportData(data, mediaKind: entry.mediaKind) else { return nil }
            let ext = url.pathExtension
            let ut = UTType(filenameExtension: ext) ?? .jpeg
            return (data, url.lastPathComponent, ut)
        }
        if let localID = entry.phAssetLocalIdentifier {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil)
            if let asset = assets.firstObject {
                let opts = PHImageRequestOptions()
                opts.isSynchronous = true
                opts.isNetworkAccessAllowed = true
                opts.deliveryMode = .highQualityFormat
                var outData: Data?
                var outUTI: String?
                PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, dataUTI, _, _ in
                    outData = data
                    outUTI = dataUTI
                }
                if let outData, isValidExportData(outData, mediaKind: entry.mediaKind) {
                    let ut = outUTI.flatMap { UTType($0) } ?? .jpeg
                    let preferredExt = ut.preferredFilenameExtension ?? "jpg"
                    let baseTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let stem = baseTitle.isEmpty ? "Photo" : (baseTitle as NSString).deletingPathExtension
                    let currentExt = (baseTitle as NSString).pathExtension.lowercased()
                    // 确保导出文件名扩展名与真实二进制 UTI 匹配，杜绝把 HEIC 写成 .jpg 或把 PNG 写成 .HEIC
                    let validExts = Set(ut.tags[.filenameExtension]?.map { $0.lowercased() } ?? [preferredExt.lowercased()])
                    let finalExt = (!currentExt.isEmpty && validExts.contains(currentExt)) ? currentExt : preferredExt
                    let fileName = "\(stem.isEmpty ? "Photo" : stem).\(finalExt)"
                    return (outData, fileName, ut)
                }
            }
        }
        let resolvedCG: CGImage? = fallbackCGImage ?? entry.demoPalette.flatMap {
            renderDemoCGImage(entry: entry, palette: $0, maxEdge: 1200)
        }
        if let cg = resolvedCG {
            let mutable = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(mutable, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cg, nil)
                if CGImageDestinationFinalize(dest) {
                    let out = mutable as Data
                    guard !out.isEmpty else { return nil }
                    let clean = entry.title.isEmpty ? "Plane_Image" : (entry.title as NSString).deletingPathExtension
                    return (out, "\(clean.isEmpty ? "Plane_Image" : clean).png", .png)
                }
            }
        }
        return nil
    }

    func makeDragItemProvider(for entry: PhotoEntry, fallbackCGImage: CGImage? = nil) -> NSItemProvider {
        if let url = entry.url, FileManager.default.fileExists(atPath: url.path) {
            let provider = NSItemProvider(object: url as NSURL)
            provider.suggestedName = url.deletingPathExtension().lastPathComponent
            return provider
        }
        let provider = NSItemProvider()
        let isDemo = (entry.phAssetLocalIdentifier == nil && entry.url == nil)
        let ext = (entry.title as NSString).pathExtension
        let targetType: UTType = isDemo ? .png : (UTType(filenameExtension: ext) ?? (entry.mediaKind == .video ? .mpeg4Movie : .jpeg))
        let stem = (entry.title as NSString).deletingPathExtension
        provider.suggestedName = stem.isEmpty ? "Plane_Image" : stem
        provider.registerFileRepresentation(forTypeIdentifier: targetType.identifier, fileOptions: [], visibility: .all) { completion in
            DispatchQueue.global(qos: .userInitiated).async {
                ImageCacheService.pruneOldDragTempFiles()
                if let exported = ImageCacheService.shared.exportEntryData(for: entry, fallbackCGImage: fallbackCGImage) {
                    let uniqueSubdir = ImageCacheService.dragTempDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try? FileManager.default.createDirectory(at: uniqueSubdir, withIntermediateDirectories: true)
                    let dst = uniqueSubdir.appendingPathComponent(exported.fileName)
                    do {
                        try exported.data.write(to: dst, options: .atomic)
                        completion(dst, false, nil)
                        return
                    } catch {
                        completion(nil, false, error)
                        return
                    }
                }
                completion(nil, false, nil)
            }
            return nil
        }
        return provider
    }
}

/// 用于单图画布将系统「照片」图库资源或内存图片直接拖出到桌面/访达/第三方 App 的原生 FilePromise 代理
/// 自持有至异步写入完成（防止 NSDraggingSession 结束瞬间释放弱引用 delegate 导致拖放失败）
final class PlanePhotoFilePromiseDelegate: NSObject, NSFilePromiseProviderDelegate {
    private static let activeLock = NSLock()
    private static var retainedDelegates: [ObjectIdentifier: PlanePhotoFilePromiseDelegate] = [:]

    private let entry: PhotoEntry
    private let fallbackCGImage: CGImage?
    private let resolvedFileName: String
    private let resolvedUTType: UTType
    private let workQueue = OperationQueue()

    init(entry: PhotoEntry, fallbackCGImage: CGImage?) {
        self.entry = entry
        self.fallbackCGImage = fallbackCGImage
        let isDemoOrMemory = (entry.url == nil && entry.phAssetLocalIdentifier == nil)
        if isDemoOrMemory {
            let base = entry.title.isEmpty ? "Plane_Image" : (entry.title as NSString).deletingPathExtension
            self.resolvedFileName = "\(base.isEmpty ? "Plane_Image" : base).png"
            self.resolvedUTType = .png
        } else {
            let ext = (entry.title as NSString).pathExtension
            if !entry.title.isEmpty && !ext.isEmpty {
                self.resolvedFileName = entry.title
                self.resolvedUTType = UTType(filenameExtension: ext) ?? .jpeg
            } else {
                let base = entry.title.isEmpty ? "Plane_Photo" : entry.title
                self.resolvedFileName = "\(base).jpg"
                self.resolvedUTType = .jpeg
            }
        }
        super.init()
        workQueue.maxConcurrentOperationCount = 1
    }

    var preferredFileTypeIdentifier: String { resolvedUTType.identifier }

    func retainUntilDelivery() {
        let key = ObjectIdentifier(self)
        Self.activeLock.lock()
        Self.retainedDelegates[key] = self
        Self.activeLock.unlock()
        // 兜底 60 秒后自动释放（例如用户拖拽取消未落入任何接收目标时）
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60.0) { [weak self] in
            guard let self else { return }
            self.releaseSelf()
        }
    }

    private func releaseSelf() {
        let key = ObjectIdentifier(self)
        Self.activeLock.lock()
        Self.retainedDelegates.removeValue(forKey: key)
        Self.activeLock.unlock()
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        resolvedFileName
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        defer { releaseSelf() }
        if let exported = ImageCacheService.shared.exportEntryData(for: entry, fallbackCGImage: fallbackCGImage) {
            do {
                let targetExt = url.pathExtension.lowercased()
                let exportedExt = (exported.fileName as NSString).pathExtension.lowercased()
                if !targetExt.isEmpty, targetExt != exportedExt,
                   let cg = fallbackCGImage ?? (CGImageSourceCreateWithData(exported.data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }),
                   let targetUT = UTType(filenameExtension: targetExt) {
                    let mutable = NSMutableData()
                    if let dest = CGImageDestinationCreateWithData(mutable, targetUT.identifier as CFString, 1, nil) {
                        CGImageDestinationAddImage(dest, cg, nil)
                        if CGImageDestinationFinalize(dest) {
                            try (mutable as Data).write(to: url, options: .atomic)
                            completionHandler(nil)
                            return
                        }
                    }
                }
                try exported.data.write(to: url, options: .atomic)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        } else {
            completionHandler(NSError(domain: "com.nolin.Plane.drag", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法导出该图片"]))
        }
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        workQueue
    }
}

final class ImagePipelineRenderer {
    static let shared = ImagePipelineRenderer()
    private let contextLock = NSLock()
    private var _context: CIContext?

    private var context: CIContext {
        contextLock.lock()
        defer { contextLock.unlock() }
        if let existing = _context {
            return existing
        }
        let created: CIContext
        if let device = MTLCreateSystemDefaultDevice() {
            created = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        } else {
            created = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])
        }
        _context = created
        return created
    }

    private init() {}

    /// 后台常驻时释放 GPU / CIContext 中间缓存以压低内存占用
    func clearCaches() {
        contextLock.lock()
        let old = _context
        _context = nil
        contextLock.unlock()
        old?.clearCaches()
        LiteViewMemoryReclaimer.reclaimNow()
    }

    func removeBackground(from source: CIImage, autoCrop: Bool? = nil) -> CIImage? {
        let normalized = normalizeOrigin(source)
        guard let cg = createCGImage(from: normalized) else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        do {
            try handler.perform([request])
            guard let observation = request.results?.first,
                  !observation.allInstances.isEmpty else {
                return nil
            }
            let maskBuffer = try observation.generateScaledMaskForImage(
                forInstances: observation.allInstances,
                from: handler
            )

            // Calculate bounding box for auto-crop if requested
            var boundingBox: CGRect? = nil
            CVPixelBufferLockBaseAddress(maskBuffer, .readOnly)
            if let basePtr = CVPixelBufferGetBaseAddress(maskBuffer) {
                let width = CVPixelBufferGetWidth(maskBuffer)
                let height = CVPixelBufferGetHeight(maskBuffer)
                let bpr = CVPixelBufferGetBytesPerRow(maskBuffer)
                var minX = width, maxX = 0, minY = height, maxY = 0
                let u8Ptr = basePtr.assumingMemoryBound(to: UInt8.self)
                for y in 0..<height {
                    let row = u8Ptr.advanced(by: y * bpr)
                    for x in 0..<width {
                        if row[x] > 20 {
                            if x < minX { minX = x }
                            if x > maxX { maxX = x }
                            if y < minY { minY = y }
                            if y > maxY { maxY = y }
                        }
                    }
                }
                if minX <= maxX && minY <= maxY {
                    let scaleX = normalized.extent.width / CGFloat(max(1, width))
                    let scaleY = normalized.extent.height / CGFloat(max(1, height))
                    let cropX = CGFloat(minX) * scaleX
                    let cropW = CGFloat(maxX - minX + 1) * scaleX
                    let cropY = normalized.extent.height - (CGFloat(maxY + 1) * scaleY)
                    let cropH = CGFloat(maxY - minY + 1) * scaleY
                    boundingBox = CGRect(
                        x: max(0, cropX),
                        y: max(0, cropY),
                        width: min(normalized.extent.width - cropX, cropW),
                        height: min(normalized.extent.height - cropY, cropH)
                    )
                }
            }
            CVPixelBufferUnlockBaseAddress(maskBuffer, .readOnly)

            let maskCI = normalizeOrigin(CIImage(cvPixelBuffer: maskBuffer))
            let scaledMask: CIImage
            if abs(maskCI.extent.width - normalized.extent.width) > 1
                || abs(maskCI.extent.height - normalized.extent.height) > 1 {
                let sx = normalized.extent.width / max(1, maskCI.extent.width)
                let sy = normalized.extent.height / max(1, maskCI.extent.height)
                scaledMask = maskCI.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            } else {
                scaledMask = maskCI
            }
            guard let blend = CIFilter(name: "CIBlendWithMask") else { return nil }
            blend.setValue(normalized, forKey: kCIInputImageKey)
            blend.setValue(CIImage.clear.cropped(to: normalized.extent), forKey: kCIInputBackgroundImageKey)
            blend.setValue(scaledMask, forKey: kCIInputMaskImageKey)
            guard let output = blend.outputImage?.cropped(to: normalized.extent) else { return nil }

            let shouldCrop = autoCrop ?? ((UserDefaults.standard.object(forKey: "LiteView.capture.backgroundCutoutAutoCrop") as? Bool) ?? true)
            if shouldCrop, let box = boundingBox, box.width > 4, box.height > 4 {
                let cropped = output.cropped(to: box)
                return normalizeOrigin(cropped)
            }
            return output
        } catch {
            return nil
        }
    }

    func renderBaseCIImage(source: CIImage, state: ImageEditState) -> CIImage {
        var image = source

        let turns = ((state.rotationQuarterTurns % 4) + 4) % 4
        if turns > 0 {
            let orientation: CGImagePropertyOrientation
            switch turns {
            case 1: orientation = .right
            case 2: orientation = .down
            case 3: orientation = .left
            default: orientation = .up
            }
            image = image.oriented(orientation)
            image = normalizeOrigin(image)
        }

        if state.flipHorizontal {
            image = image.oriented(.upMirrored)
            image = normalizeOrigin(image)
        }

        if abs(state.freeRotationDegrees) > 0.01 {
            let ext = image.extent
            let cx = ext.midX
            let cy = ext.midY
            let rad = -CGFloat(state.freeRotationDegrees * .pi / 180.0)
            let rot = CGAffineTransform(translationX: cx, y: cy)
                .rotated(by: rad)
                .translatedBy(x: -cx, y: -cy)
            image = image.transformed(by: rot)
            image = normalizeOrigin(image)
        }

        if abs(state.horizontalPerspective) > 0.001 || abs(state.verticalPerspective) > 0.001 {
            let ext = image.extent
            let w = ext.width
            let h = ext.height
            let hShift = CGFloat(state.horizontalPerspective) * 0.20 * h
            let vShift = CGFloat(state.verticalPerspective) * 0.20 * w

            var tl = CGPoint(x: 0, y: h)
            var tr = CGPoint(x: w, y: h)
            var bl = CGPoint(x: 0, y: 0)
            var br = CGPoint(x: w, y: 0)

            if vShift > 0 {
                tl.x += vShift
                tr.x -= vShift
            } else if vShift < 0 {
                bl.x += -vShift
                br.x -= -vShift
            }

            if hShift > 0 {
                tr.y -= hShift
                br.y += hShift
            } else if hShift < 0 {
                tl.y -= -hShift
                bl.y += -hShift
            }

            let perspective = CIFilter.perspectiveTransform()
            perspective.inputImage = image
            perspective.topLeft = tl
            perspective.topRight = tr
            perspective.bottomLeft = bl
            perspective.bottomRight = br
            if let out = perspective.outputImage {
                image = out.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
                image = normalizeOrigin(image)
            }
        }

        if let crop = state.cropRect {
            let ext = image.extent
            let x = max(0, min(ext.width - 2, crop.minX * ext.width))
            let maxY = max(0.02, min(1.0, crop.maxY))
            let minY = max(0.0, min(maxY - 0.02, crop.minY))
            // 将左上角归一化坐标转换为 CoreImage 左下角坐标系
            let ciY = (1.0 - maxY) * ext.height
            let w = max(2, min(ext.width - x, crop.width * ext.width))
            let h = max(2, min(ext.height - ciY, (maxY - minY) * ext.height))
            image = image.cropped(to: CGRect(x: x, y: ciY, width: w, height: h))
            image = normalizeOrigin(image)
        }

        if !state.adjustments.isDefault {
            image = applyColorAdjustments(state.adjustments, to: image)
        }

        if !state.filter.isDefault {
            image = applyFilterPreset(state.filter.preset, intensity: state.filter.intensity, to: image)
        }

        return image
    }

    // MARK: - Mac 相册风格完整调色管线（11 大调整模块：光效/颜色/黑白/白平衡/曲线/色阶/清晰度/可选颜色/噪点消除/锐化/晕影）

    func applyColorAdjustments(_ adj: ColorAdjustments, to input: CIImage) -> CIImage {
        let ext = input.extent
        guard !ext.isEmpty else { return input }
        var image = input

        // 1. 光效（总体 lightMaster + 7 项详细选项）
        if adj.lightEnabled && !adj.isLightDefault {
            let effBrilliance = max(-1.2, min(1.2, adj.brilliance + adj.lightMaster * 0.45))
            let effExposure = max(-2.5, min(2.5, adj.exposure + adj.lightMaster * 0.62))
            let effShadows = max(-1.2, min(1.2, adj.shadows + adj.lightMaster * 0.32))
            let effHighlights = max(-1.2, min(1.2, adj.highlights - adj.lightMaster * 0.12))
            let effBrightness = max(-1.0, min(1.0, adj.brightness + adj.lightMaster * 0.14))
            let effContrast = max(0.35, min(1.75, 1.0 + (adj.contrast + adj.lightMaster * 0.14) * 0.55))
            let effBlackPoint = max(-1.0, min(1.0, adj.blackPoint - adj.lightMaster * 0.10))

            if abs(effExposure) > 0.001 {
                let filter = CIFilter.exposureAdjust()
                filter.inputImage = image
                filter.ev = Float(effExposure)
                if let out = filter.outputImage { image = out }
            }

            let combinedShadowLift = effShadows + effBrilliance * 0.35
            let combinedHighlightRecover = effHighlights - effBrilliance * 0.25
            if combinedShadowLift > 0.001 || combinedHighlightRecover < -0.001 {
                let hs = CIFilter.highlightShadowAdjust()
                hs.inputImage = image
                hs.shadowAmount = Float(max(0.0, min(1.0, combinedShadowLift)))
                hs.highlightAmount = Float(max(0.0, min(1.0, 1.0 + min(0.0, combinedHighlightRecover) * 0.85)))
                if let out = hs.outputImage { image = out }
            }

            if abs(effBlackPoint) > 0.001 || combinedHighlightRecover > 0.001 || combinedShadowLift < -0.001 || abs(effBrilliance) > 0.001 {
                let tone = CIFilter.toneCurve()
                tone.inputImage = image
                let blackX = CGFloat(max(0.0, min(0.30, effBlackPoint * 0.24)))
                let blackY = CGFloat(max(0.0, min(0.22, -min(0.0, effBlackPoint) * 0.18)))
                let p1Y = max(blackY + 0.02, min(0.46, 0.25 + min(0, combinedShadowLift) * 0.12 - effBrilliance * 0.02))
                let p2Y = max(0.25, min(0.75, 0.50 + effBrilliance * 0.05))
                let p3Y = max(0.54, min(0.98, 0.75 + max(0, combinedHighlightRecover) * 0.12 + effBrilliance * 0.03))
                tone.point0 = CGPoint(x: blackX, y: blackY)
                tone.point1 = CGPoint(x: max(blackX + 0.06, 0.25), y: p1Y)
                tone.point2 = CGPoint(x: 0.50, y: p2Y)
                tone.point3 = CGPoint(x: 0.75, y: p3Y)
                tone.point4 = CGPoint(x: 1.0, y: 1.0)
                if let out = tone.outputImage { image = out }
            }

            if abs(effBrightness) > 0.001 || abs(effContrast - 1.0) > 0.001 {
                let cc = CIFilter.colorControls()
                cc.inputImage = image
                cc.brightness = Float(effBrightness * 0.35 + effBrilliance * 0.04)
                cc.contrast = Float(effContrast + effBrilliance * 0.12)
                cc.saturation = 1.0
                if let out = cc.outputImage { image = out }
            }
        }

        // 2. 颜色（总体 colorMaster + 饱和度 / 自然饱和度 / 色偏）
        if adj.colorEnabled && !adj.isColorDefault {
            let effSat = max(0.0, min(2.2, 1.0 + adj.saturation + adj.colorMaster * 0.65))
            let effVib = max(-1.2, min(1.5, adj.vibrance + adj.colorMaster * 0.45))

            if abs(effSat - 1.0) > 0.001 {
                let cc = CIFilter.colorControls()
                cc.inputImage = image
                cc.saturation = Float(effSat)
                if let out = cc.outputImage { image = out }
            }
            if abs(effVib) > 0.001 {
                let vib = CIFilter.vibrance()
                vib.inputImage = image
                vib.amount = Float(effVib * 1.35)
                if let out = vib.outputImage { image = out }
            }
            if abs(adj.colorCast) > 0.001 {
                let temp = CIFilter.temperatureAndTint()
                temp.inputImage = image
                temp.neutral = CIVector(x: 6500, y: 0)
                temp.targetNeutral = CIVector(x: CGFloat(6500.0 - adj.colorCast * 1400.0), y: CGFloat(adj.colorCast * 55.0))
                if let out = temp.outputImage { image = out }
            }
        }

        // 3. 白平衡（中性灰色 / 肤色 / 色温与色调）
        if adj.whiteBalanceEnabled && (abs(adj.wbWarmth) > 0.001 || abs(adj.wbTint) > 0.001) {
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = image
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(
                x: CGFloat(6500.0 - adj.wbWarmth * 2800.0),
                y: CGFloat(adj.wbTint * 75.0)
            )
            if let out = temp.outputImage { image = out }
        }

        // 4. 色阶 + 曲线（通过独立通道单调样条 LUT 经 3D ColorCube GPU 精确映射 RGB / R / G / B）
        let needLevels = adj.levelsEnabled && !adj.levels.isDefault
        let needCurves = adj.curvesEnabled && !adj.curves.isDefault
        if needLevels || needCurves {
            image = applyLevelsAndCurves(
                levels: needLevels ? adj.levels : nil,
                curves: needCurves ? adj.curves : nil,
                to: image
            )
        }

        // 5. 可选颜色（红 / 黄 / 绿 / 青 / 蓝 / 洋红 6 通道独立色调/饱和度/亮度/范围）
        if adj.selectiveColorEnabled && !adj.selectiveColor.isDefault {
            image = applySelectiveColor(adj.selectiveColor, to: image)
        }

        // 6. 黑白（总体 bwMaster + 强度 / 中性 / 色调 / 颗粒）
        if adj.bwEnabled {
            let effIntensity = max(0.0, min(1.0, adj.bwIntensity + adj.bwMaster * 0.45))
            let effNeutrals = max(-1.0, min(1.0, adj.bwNeutrals + adj.bwMaster * 0.25))
            let effTone = max(-1.0, min(1.0, adj.bwTone + adj.bwMaster * 0.30))

            let mono = CIFilter.colorControls()
            mono.inputImage = image
            mono.saturation = 0.0
            mono.brightness = Float(effNeutrals * 0.22)
            mono.contrast = Float(max(0.45, 1.0 + (effIntensity - 0.5) * 0.45 + effTone * 0.38))
            if let monoOut = mono.outputImage {
                if effTone > 0.01 {
                    let warmSilver = CIFilter.colorMonochrome()
                    warmSilver.inputImage = monoOut
                    warmSilver.color = CIColor(red: 0.56, green: 0.53, blue: 0.48)
                    warmSilver.intensity = Float(min(0.45, effTone * 0.42))
                    image = warmSilver.outputImage ?? monoOut
                } else if effTone < -0.01 {
                    let coolSilver = CIFilter.colorMonochrome()
                    coolSilver.inputImage = monoOut
                    coolSilver.color = CIColor(red: 0.46, green: 0.51, blue: 0.58)
                    coolSilver.intensity = Float(min(0.45, -effTone * 0.42))
                    image = coolSilver.outputImage ?? monoOut
                } else {
                    image = monoOut
                }
            }
            if adj.bwGrain > 0.005, let rawNoise = CIFilter.randomGenerator().outputImage {
                let grainScale = max(1.0, min(ext.width, ext.height) / 1080.0)
                let scaledNoise = grainScale > 1.01
                    ? rawNoise.transformed(by: CGAffineTransform(scaleX: grainScale, y: grainScale))
                    : rawNoise
                let noiseBase = scaledNoise.cropped(to: ext)
                let grayMatrix = CIFilter.colorMatrix()
                grayMatrix.inputImage = noiseBase
                let amt = CGFloat(adj.bwGrain * 0.18)
                grayMatrix.rVector = CIVector(x: amt, y: 0, z: 0, w: 0)
                grayMatrix.gVector = CIVector(x: amt, y: 0, z: 0, w: 0)
                grayMatrix.bVector = CIVector(x: amt, y: 0, z: 0, w: 0)
                grayMatrix.biasVector = CIVector(x: 0.5 - amt * 0.5, y: 0.5 - amt * 0.5, z: 0.5 - amt * 0.5, w: 1)
                if let grain = grayMatrix.outputImage {
                    let overlay = CIFilter.softLightBlendMode()
                    overlay.inputImage = grain
                    overlay.backgroundImage = image
                    if let out = overlay.outputImage?.cropped(to: ext) {
                        image = out
                    }
                }
            }
        }

        // 7. 噪点消除
        if adj.noiseReductionEnabled && adj.noiseReduction > 0.001 {
            let nr = CIFilter.noiseReduction()
            nr.inputImage = image.clampedToExtent()
            nr.noiseLevel = Float(adj.noiseReduction * 0.05)
            nr.sharpness = Float(max(0.08, 0.45 - adj.noiseReduction * 0.25))
            if let out = nr.outputImage?.cropped(to: ext) { image = out }
        }

        // 8. 清晰度
        if adj.definitionEnabled && adj.definition > 0.001 {
            let clarity = CIFilter.unsharpMask()
            clarity.inputImage = image.clampedToExtent()
            clarity.radius = Float(max(10.0, min(ext.width, ext.height) * 0.024))
            clarity.intensity = Float(adj.definition * 0.95)
            if let out = clarity.outputImage?.cropped(to: ext) { image = out }
        }

        // 9. 锐化（强度 / 边缘 / 衰减）
        if adj.sharpenEnabled && adj.sharpenIntensity > 0.001 {
            let dimScale = max(0.5, min(4.0, Double(min(ext.width, ext.height)) / 1080.0))
            let radius = Float((0.6 + adj.sharpenEdges * 2.8) * dimScale)
            let intensityFactor = Float(adj.sharpenIntensity * (1.2 + (1.0 - adj.sharpenFalloff) * 0.9))
            let um = CIFilter.unsharpMask()
            um.inputImage = image.clampedToExtent()
            um.radius = radius
            um.intensity = intensityFactor
            if let out = um.outputImage?.cropped(to: ext) {
                image = out
            }
        }

        // 10. 晕影（强度 / 半径 / 柔和度）
        if adj.vignetteEnabled && abs(adj.vignetteIntensity) > 0.001 {
            let radial = CIFilter.radialGradient()
            radial.center = CGPoint(x: ext.midX, y: ext.midY)
            let halfDiag = Float(hypot(ext.width, ext.height) * 0.5)
            let innerRadius = max(2.0, halfDiag * Float(0.22 + adj.vignetteRadius * 0.62))
            let transitionSpan = max(8.0, halfDiag * Float(0.18 + adj.vignetteSoftness * 0.65))
            radial.radius0 = innerRadius
            radial.radius1 = innerRadius + transitionSpan

            let edgeColor: CIColor = adj.vignetteIntensity < 0
                ? CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(min(0.92, -adj.vignetteIntensity * 0.85)))
                : CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(min(0.88, adj.vignetteIntensity * 0.80)))
            radial.color0 = CIColor(red: edgeColor.red, green: edgeColor.green, blue: edgeColor.blue, alpha: 0)
            radial.color1 = edgeColor
            if let mask = radial.outputImage?.cropped(to: ext) {
                let comp = CIFilter.sourceOverCompositing()
                comp.inputImage = mask
                comp.backgroundImage = image
                if let out = comp.outputImage?.cropped(to: ext) { image = out }
            }
        }

        return image.cropped(to: ext)
    }

    // MARK: - 曲线 / 色阶 / 可选颜色 GPU ColorCube 管线

    private func buildChannelCurveLUT(
        levels: ChannelLevels?,
        masterLevels: ChannelLevels?,
        channelCurve: [CurveControlPoint]?,
        masterCurve: [CurveControlPoint]?
    ) -> [Float] {
        var lut = [Float](repeating: 0, count: 256)
        let chanTable = channelCurve.map { evaluateSplineTable($0) }
        let masterTable = masterCurve.map { evaluateSplineTable($0) }

        func applyLevels(_ v: Double, _ lvl: ChannelLevels) -> Double {
            let b = max(0.0, min(0.94, lvl.black))
            let w = max(b + 0.04, min(1.0, lvl.white))
            var x = (v - b) / (w - b)
            x = max(0.0, min(1.0, x))
            // midtone (0.10...0.90, 0.50 -> gamma = 1.0)
            let m = max(0.08, min(0.92, lvl.midtone))
            let gamma = log(0.5) / log(m)
            return pow(x, gamma)
        }

        func sampleTable(_ table: [Double], at x: Double) -> Double {
            let scaled = max(0.0, min(255.0, x * 255.0))
            let idx = Int(scaled)
            let frac = scaled - Double(idx)
            let a = table[min(255, idx)]
            let b = table[min(255, idx + 1)]
            return a + (b - a) * frac
        }

        for i in 0..<256 {
            var v = Double(i) / 255.0
            if let lv = levels, !lv.isDefault { v = applyLevels(v, lv) }
            if let ml = masterLevels, !ml.isDefault { v = applyLevels(v, ml) }
            if let ct = chanTable { v = sampleTable(ct, at: v) }
            if let mt = masterTable { v = sampleTable(mt, at: v) }
            lut[i] = Float(max(0.0, min(1.0, v)))
        }
        return lut
    }

    /// Fritsch-Carlson 单调三次 Hermite 插值，生成平滑不振铃的 256 级色调曲线表
    func evaluateSplineTable(_ rawPoints: [CurveControlPoint]) -> [Double] {
        let pts = rawPoints.sorted { $0.x < $1.x }
        guard pts.count >= 2 else {
            return (0..<256).map { Double($0) / 255.0 }
        }
        if pts.count == 2 {
            let p0 = pts[0], p1 = pts[1]
            return (0..<256).map { i in
                let x = Double(i) / 255.0
                if x <= p0.x { return max(0, min(1, p0.y)) }
                if x >= p1.x { return max(0, min(1, p1.y)) }
                let t = (x - p0.x) / max(1e-5, p1.x - p0.x)
                return max(0, min(1, p0.y + t * (p1.y - p0.y)))
            }
        }

        let n = pts.count
        var secants = [Double](repeating: 0, count: n - 1)
        var dx = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            dx[i] = max(1e-4, pts[i + 1].x - pts[i].x)
            secants[i] = (pts[i + 1].y - pts[i].y) / dx[i]
        }
        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = secants[0]
        tangents[n - 1] = secants[n - 2]
        for i in 1..<(n - 1) {
            if secants[i - 1] * secants[i] <= 0 {
                tangents[i] = 0
            } else {
                tangents[i] = 0.5 * (secants[i - 1] + secants[i])
            }
        }
        for i in 0..<(n - 1) {
            if abs(secants[i]) < 1e-6 {
                tangents[i] = 0
                tangents[i + 1] = 0
            } else {
                let a = tangents[i] / secants[i]
                let b = tangents[i + 1] / secants[i]
                let norm = hypot(a, b)
                if norm > 3.0 {
                    let s = 3.0 / norm
                    tangents[i] = s * a * secants[i]
                    tangents[i + 1] = s * b * secants[i]
                }
            }
        }

        return (0..<256).map { i in
            let x = Double(i) / 255.0
            if x <= pts[0].x { return max(0, min(1, pts[0].y)) }
            if x >= pts[n - 1].x { return max(0, min(1, pts[n - 1].y)) }
            var seg = 0
            for k in 0..<(n - 1) where x >= pts[k].x {
                seg = k
            }
            let h = dx[seg]
            let t = (x - pts[seg].x) / h
            let t2 = t * t
            let t3 = t2 * t
            let h00 = 2 * t3 - 3 * t2 + 1
            let h10 = t3 - 2 * t2 + t
            let h01 = -2 * t3 + 3 * t2
            let h11 = t3 - t2
            let y = h00 * pts[seg].y + h10 * h * tangents[seg] + h01 * pts[seg + 1].y + h11 * h * tangents[seg + 1]
            return max(0.0, min(1.0, y))
        }
    }

    private func applyLevelsAndCurves(levels: LevelsSettings?, curves: CurvesSettings?, to input: CIImage) -> CIImage {
        let lutR = buildChannelCurveLUT(
            levels: levels?.red,
            masterLevels: levels?.rgb,
            channelCurve: curves.flatMap { CurvesSettings.isChannelDefault($0.redPoints) ? nil : $0.redPoints },
            masterCurve: curves.flatMap { CurvesSettings.isChannelDefault($0.rgbPoints) ? nil : $0.rgbPoints }
        )
        let lutG = buildChannelCurveLUT(
            levels: levels?.green,
            masterLevels: levels?.rgb,
            channelCurve: curves.flatMap { CurvesSettings.isChannelDefault($0.greenPoints) ? nil : $0.greenPoints },
            masterCurve: curves.flatMap { CurvesSettings.isChannelDefault($0.rgbPoints) ? nil : $0.rgbPoints }
        )
        let lutB = buildChannelCurveLUT(
            levels: levels?.blue,
            masterLevels: levels?.rgb,
            channelCurve: curves.flatMap { CurvesSettings.isChannelDefault($0.bluePoints) ? nil : $0.bluePoints },
            masterCurve: curves.flatMap { CurvesSettings.isChannelDefault($0.rgbPoints) ? nil : $0.rgbPoints }
        )

        let dim = 32
        var cube = [Float](repeating: 0, count: dim * dim * dim * 4)
        let denom = Float(dim - 1)
        func sample(_ lut: [Float], _ t: Float) -> Float {
            let scaled = max(0, min(255, t * 255.0))
            let i0 = Int(scaled)
            let frac = scaled - Float(i0)
            let v0 = lut[min(255, i0)]
            let v1 = lut[min(255, i0 + 1)]
            return v0 + (v1 - v0) * frac
        }

        var idx = 0
        for b in 0..<dim {
            let fb = sample(lutB, Float(b) / denom)
            for g in 0..<dim {
                let fg = sample(lutG, Float(g) / denom)
                for r in 0..<dim {
                    cube[idx] = sample(lutR, Float(r) / denom)
                    cube[idx + 1] = fg
                    cube[idx + 2] = fb
                    cube[idx + 3] = 1.0
                    idx += 4
                }
            }
        }
        let data = cube.withUnsafeBufferPointer { Data(buffer: $0) }
        let filter = CIFilter.colorCube()
        filter.inputImage = input
        filter.cubeDimension = Float(dim)
        filter.cubeData = data
        return (filter.outputImage ?? input).cropped(to: input.extent)
    }

    private func applySelectiveColor(_ sc: SelectiveColorSettings, to input: CIImage) -> CIImage {
        let dim = 32
        var cube = [Float](repeating: 0, count: dim * dim * dim * 4)
        let denom = Float(dim - 1)

        var idx = 0
        for bIdx in 0..<dim {
            let bVal = Double(bIdx) / Double(denom)
            for gIdx in 0..<dim {
                let gVal = Double(gIdx) / Double(denom)
                for rIdx in 0..<dim {
                    let rVal = Double(rIdx) / Double(denom)
                    let (hDeg, sVal, lVal) = rgbToHSL(r: rVal, g: gVal, b: bVal)
                    var outR = rVal, outG = gVal, outB = bVal
                    if sVal > 0.04 {
                        var deltaH = 0.0
                        var deltaS = 0.0
                        var deltaL = 0.0
                        for target in SelectiveColorTarget.allCases {
                            let band = sc[target]
                            if band.isDefault { continue }
                            var diff = abs(hDeg - target.centerHueDegrees)
                            if diff > 180 { diff = 360 - diff }
                            let halfWidth = 28.0 + 46.0 * band.range
                            if diff < halfWidth {
                                let t = 1.0 - (diff / halfWidth)
                                let smoothWeight = t * t * (3.0 - 2.0 * t) * min(1.0, sVal * 3.0)
                                deltaH += band.hue * 36.0 * smoothWeight
                                deltaS += band.saturation * smoothWeight
                                deltaL += band.luminance * 0.45 * smoothWeight
                            }
                        }
                        if abs(deltaH) > 0.01 || abs(deltaS) > 0.001 || abs(deltaL) > 0.001 {
                            var nh = (hDeg + deltaH).truncatingRemainder(dividingBy: 360.0)
                            if nh < 0 { nh += 360.0 }
                            let ns = max(0.0, min(1.0, sVal * (1.0 + deltaS)))
                            let nl = max(0.0, min(1.0, lVal + deltaL * (0.25 + 0.75 * lVal * (1.0 - lVal))))
                            (outR, outG, outB) = hslToRGB(hDeg: nh, s: ns, l: nl)
                        }
                    }
                    cube[idx] = Float(outR)
                    cube[idx + 1] = Float(outG)
                    cube[idx + 2] = Float(outB)
                    cube[idx + 3] = 1.0
                    idx += 4
                }
            }
        }
        let data = cube.withUnsafeBufferPointer { Data(buffer: $0) }
        let filter = CIFilter.colorCube()
        filter.inputImage = input
        filter.cubeDimension = Float(dim)
        filter.cubeData = data
        return (filter.outputImage ?? input).cropped(to: input.extent)
    }

    private func rgbToHSL(r: Double, g: Double, b: Double) -> (Double, Double, Double) {
        let mx = max(r, max(g, b))
        let mn = min(r, min(g, b))
        let d = mx - mn
        let l = 0.5 * (mx + mn)
        guard d > 1e-6 else { return (0, 0, l) }
        let s = d / (1.0 - abs(2.0 * l - 1.0) + 1e-9)
        var h: Double
        if mx == r {
            h = 60.0 * (((g - b) / d).truncatingRemainder(dividingBy: 6.0))
        } else if mx == g {
            h = 60.0 * (((b - r) / d) + 2.0)
        } else {
            h = 60.0 * (((r - g) / d) + 4.0)
        }
        if h < 0 { h += 360.0 }
        return (h, max(0, min(1, s)), l)
    }

    private func hslToRGB(hDeg: Double, s: Double, l: Double) -> (Double, Double, Double) {
        let c = (1.0 - abs(2.0 * l - 1.0)) * s
        let x = c * (1.0 - abs((hDeg / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = l - c * 0.5
        let (r1, g1, b1): (Double, Double, Double)
        switch hDeg {
        case 0..<60: (r1, g1, b1) = (c, x, 0)
        case 60..<120: (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return (max(0, min(1, r1 + m)), max(0, min(1, g1 + m)), max(0, min(1, b1 + m)))
    }

    // MARK: - 直方图统计与总体调整预览条 / 分区「自动」计算

    func computeHistogram(from source: CIImage) -> HistogramData? {
        let ext = source.extent
        guard ext.width > 2, ext.height > 2 else { return nil }
        let sampleSide = 80
        let scaled = normalizeOrigin(
            source.transformed(by: CGAffineTransform(scaleX: CGFloat(sampleSide) / ext.width, y: CGFloat(sampleSide) / ext.height))
        )
        guard let cg = context.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: sampleSide, height: sampleSide)) else {
            return nil
        }
        var pixels = [UInt8](repeating: 0, count: sampleSide * sampleSide * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleSide,
            height: sampleSide,
            bitsPerComponent: 8,
            bytesPerRow: sampleSide * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sampleSide, height: sampleSide))

        let bins = 64
        var rBins = [Double](repeating: 0, count: bins)
        var gBins = [Double](repeating: 0, count: bins)
        var bBins = [Double](repeating: 0, count: bins)
        var lBins = [Double](repeating: 0, count: bins)

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Int(pixels[i]) * (bins - 1) / 255
            let g = Int(pixels[i + 1]) * (bins - 1) / 255
            let b = Int(pixels[i + 2]) * (bins - 1) / 255
            let lum = Int((0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1]) + 0.0722 * Double(pixels[i + 2])) * Double(bins - 1) / 255.0)
            rBins[min(bins - 1, r)] += 1
            gBins[min(bins - 1, g)] += 1
            bBins[min(bins - 1, b)] += 1
            lBins[max(0, min(bins - 1, lum))] += 1
        }
        let maxVal = max(1.0, max(rBins.max() ?? 1, max(gBins.max() ?? 1, max(bBins.max() ?? 1, lBins.max() ?? 1))))
        return HistogramData(
            red: rBins.map { $0 / maxVal },
            green: gBins.map { $0 / maxVal },
            blue: bBins.map { $0 / maxVal },
            luminance: lBins.map { $0 / maxVal }
        )
    }

    func generateMasterScrubStrips(from source: CIImage) -> (light: [CGImage], color: [CGImage], bw: [CGImage]) {
        let ext = source.extent
        guard ext.width > 4, ext.height > 4 else { return ([], [], []) }
        let thumbW: CGFloat = 56
        let thumbH: CGFloat = 44
        let scale = max(thumbW / ext.width, thumbH / ext.height)
        let scaled = normalizeOrigin(source.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
        let cropX = max(0, (scaled.extent.width - thumbW) * 0.5)
        let cropY = max(0, (scaled.extent.height - thumbH) * 0.5)
        let mini = normalizeOrigin(scaled.cropped(to: CGRect(x: cropX, y: cropY, width: thumbW, height: thumbH)))

        let signedStops: [Double] = [-0.85, -0.42, 0.0, 0.42, 0.85]
        var lightImgs: [CGImage] = []
        var colorImgs: [CGImage] = []
        var bwImgs: [CGImage] = []

        for s in signedStops {
            var lAdj = ColorAdjustments()
            lAdj.lightMaster = s
            let lOut = applyColorAdjustments(lAdj, to: mini)
            if let cg = context.createCGImage(lOut, from: mini.extent) { lightImgs.append(cg) }

            var cAdj = ColorAdjustments()
            cAdj.colorMaster = s
            let cOut = applyColorAdjustments(cAdj, to: mini)
            if let cg = context.createCGImage(cOut, from: mini.extent) { colorImgs.append(cg) }

            var bwAdj = ColorAdjustments()
            bwAdj.bwEnabled = true
            bwAdj.bwMaster = s
            let bwOut = applyColorAdjustments(bwAdj, to: mini)
            if let cg = context.createCGImage(bwOut, from: mini.extent) { bwImgs.append(cg) }
        }
        return (lightImgs, colorImgs, bwImgs)
    }

    func computeAutoAdjustSection(_ section: AdjustmentSectionKind, from source: CIImage, current: ColorAdjustments) -> ColorAdjustments {
        var next = current
        let ext = source.extent
        guard ext.width > 4, ext.height > 4 else { return next }

        let stats = sampleRGBStats(from: source)

        switch section {
        case .light:
            next.lightEnabled = true
            next.exposure = max(-0.85, min(0.85, (0.48 - stats.meanLum) * 1.35))
            next.brilliance = 0.28
            next.contrast = stats.dynamicRange < 0.58 ? min(0.45, (0.66 - stats.dynamicRange) * 0.75) : 0.14
            next.shadows = stats.p05 < 0.08 ? 0.26 : 0.08
            next.highlights = stats.p95 > 0.90 ? -0.24 : 0.0
            next.blackPoint = stats.p05 > 0.14 ? min(0.28, (stats.p05 - 0.06) * 0.8) : 0.0

        case .color:
            next.colorEnabled = true
            next.vibrance = stats.meanSat < 0.35 ? 0.32 : 0.16
            next.saturation = stats.meanSat < 0.25 ? 0.14 : 0.05

        case .blackAndWhite:
            next.bwEnabled = true
            next.bwIntensity = 0.58
            next.bwNeutrals = 0.05
            next.bwTone = 0.08

        case .whiteBalance:
            next.whiteBalanceEnabled = true
            // 灰世界启发式平衡色温与色调
            let rgDiff = stats.meanR - stats.meanB
            let gSkew = stats.meanG - 0.5 * (stats.meanR + stats.meanB)
            next.wbWarmth = max(-0.45, min(0.45, -rgDiff * 1.15))
            next.wbTint = max(-0.35, min(0.35, gSkew * 1.10))

        case .levels:
            next.levelsEnabled = true
            next.levels.rgb.black = max(0.0, min(0.35, stats.p05 * 0.85))
            next.levels.rgb.white = min(1.0, max(0.65, stats.p95 + 0.02))
            next.levels.rgb.midtone = stats.meanLum < 0.42 ? 0.44 : (stats.meanLum > 0.58 ? 0.56 : 0.50)

        case .curves:
            next.curvesEnabled = true
            let shadowLift = stats.p05 < 0.10 ? 0.04 : -0.02
            next.curves.rgbPoints = [
                CurveControlPoint(x: 0.0, y: 0.0),
                CurveControlPoint(x: 0.25, y: max(0.05, min(0.40, 0.25 + shadowLift))),
                CurveControlPoint(x: 0.75, y: max(0.60, min(0.95, 0.78))),
                CurveControlPoint(x: 1.0, y: 1.0)
            ]

        case .definition:
            next.definitionEnabled = true
            next.definition = 0.28

        case .noiseReduction:
            next.noiseReductionEnabled = true
            next.noiseReduction = 0.22

        case .sharpen:
            next.sharpenEnabled = true
            next.sharpenIntensity = 0.32
            next.sharpenEdges = 0.24
            next.sharpenFalloff = 0.65

        case .vignette:
            next.vignetteEnabled = true
            next.vignetteIntensity = -0.22
            next.vignetteRadius = 0.52
            next.vignetteSoftness = 0.45

        case .selectiveColor:
            next.selectiveColorEnabled = true
        }
        return next
    }

    private func sampleRGBStats(from source: CIImage) -> (meanLum: Double, meanR: Double, meanG: Double, meanB: Double, p05: Double, p95: Double, meanSat: Double, dynamicRange: Double) {
        let ext = source.extent
        let sampleW = 48
        let sampleH = 48
        let scaled = normalizeOrigin(
            source.transformed(by: CGAffineTransform(scaleX: CGFloat(sampleW) / ext.width, y: CGFloat(sampleH) / ext.height))
        )
        guard let cg = context.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: sampleW, height: sampleH)) else {
            return (0.5, 0.5, 0.5, 0.5, 0.05, 0.95, 0.3, 0.9)
        }
        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (0.5, 0.5, 0.5, 0.5, 0.05, 0.95, 0.3, 0.9)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        var lumas: [Double] = []
        var rSum = 0.0, gSum = 0.0, bSum = 0.0, satSum = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255.0
            let g = Double(pixels[i + 1]) / 255.0
            let b = Double(pixels[i + 2]) / 255.0
            rSum += r; gSum += g; bSum += b
            lumas.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
            let mx = max(r, max(g, b))
            let mn = min(r, min(g, b))
            satSum += (mx > 0.01 ? (mx - mn) / mx : 0.0)
        }
        lumas.sort()
        let count = max(1, lumas.count)
        let p05 = lumas[min(count - 1, Int(Double(count) * 0.05))]
        let p95 = lumas[min(count - 1, Int(Double(count) * 0.95))]
        return (
            lumas.reduce(0, +) / Double(count),
            rSum / Double(count),
            gSum / Double(count),
            bSum / Double(count),
            p05,
            p95,
            satSum / Double(count),
            p95 - p05
        )
    }

    /// 智能图像统计分析（总体自动增强）
    func computeAutoEnhanceAdjustments(from source: CIImage, preserving current: ColorAdjustments) -> ColorAdjustments {
        var next = computeAutoAdjustSection(.light, from: source, current: current)
        next = computeAutoAdjustSection(.color, from: source, current: next)
        return next
    }

    /// Mac 相册预设滤镜渲染（支持 0...1 强度无级平滑融合）
    func applyFilterPreset(_ preset: PhotoFilterPreset, intensity: Double, to input: CIImage) -> CIImage {
        let strength = max(0.0, min(1.0, intensity))
        guard preset != .none, strength > 0.001 else { return input }

        let baseExtent = input.extent
        func makeFiltered() -> CIImage {
            switch preset {
            case .none:
                return input
            case .vivid:
                var img = input
                let vib = CIFilter.vibrance()
                vib.inputImage = img
                vib.amount = 0.65
                img = vib.outputImage ?? img
                let cc = CIFilter.colorControls()
                cc.inputImage = img
                cc.saturation = 1.24
                cc.contrast = 1.12
                return cc.outputImage ?? img
            case .vividWarm:
                let base = applyFilterPreset(.vivid, intensity: 1.0, to: input)
                let tt = CIFilter.temperatureAndTint()
                tt.inputImage = base
                tt.neutral = CIVector(x: 6500, y: 0)
                tt.targetNeutral = CIVector(x: 5600, y: -4)
                return tt.outputImage ?? base
            case .vividCool:
                let base = applyFilterPreset(.vivid, intensity: 1.0, to: input)
                let tt = CIFilter.temperatureAndTint()
                tt.inputImage = base
                tt.neutral = CIVector(x: 6500, y: 0)
                tt.targetNeutral = CIVector(x: 7600, y: 4)
                return tt.outputImage ?? base
            case .dramatic:
                let hs = CIFilter.highlightShadowAdjust()
                hs.inputImage = input
                hs.shadowAmount = -0.22
                hs.highlightAmount = 0.84
                let cc = CIFilter.colorControls()
                cc.inputImage = hs.outputImage ?? input
                cc.saturation = 0.72
                cc.contrast = 1.28
                cc.brightness = -0.04
                return cc.outputImage ?? input
            case .dramaticWarm:
                let base = applyFilterPreset(.dramatic, intensity: 1.0, to: input)
                let tt = CIFilter.temperatureAndTint()
                tt.inputImage = base
                tt.neutral = CIVector(x: 6500, y: 0)
                tt.targetNeutral = CIVector(x: 5750, y: -3)
                return tt.outputImage ?? base
            case .dramaticCool:
                let base = applyFilterPreset(.dramatic, intensity: 1.0, to: input)
                let tt = CIFilter.temperatureAndTint()
                tt.inputImage = base
                tt.neutral = CIVector(x: 6500, y: 0)
                tt.targetNeutral = CIVector(x: 7650, y: 3)
                return tt.outputImage ?? base
            case .mono:
                let f = CIFilter.photoEffectMono()
                f.inputImage = input
                return f.outputImage ?? input
            case .silvertone:
                let f = CIFilter.photoEffectMono()
                f.inputImage = input
                let cc = CIFilter.colorControls()
                cc.inputImage = f.outputImage ?? input
                cc.contrast = 1.15
                cc.brightness = 0.04
                return cc.outputImage ?? input
            case .noir:
                let f = CIFilter.photoEffectNoir()
                f.inputImage = input
                return f.outputImage ?? input
            case .fade:
                let f = CIFilter.photoEffectFade()
                f.inputImage = input
                return f.outputImage ?? input
            case .chrome:
                let f = CIFilter.photoEffectChrome()
                f.inputImage = input
                return f.outputImage ?? input
            case .process:
                let f = CIFilter.photoEffectProcess()
                f.inputImage = input
                return f.outputImage ?? input
            case .transfer:
                let f = CIFilter.photoEffectTransfer()
                f.inputImage = input
                return f.outputImage ?? input
            }
        }

        let filtered = makeFiltered().cropped(to: baseExtent)
        if strength >= 0.999 {
            return filtered
        }
        let blend = CIFilter.dissolveTransition()
        blend.inputImage = input
        blend.targetImage = filtered
        blend.time = Float(strength)
        return blend.outputImage?.cropped(to: baseExtent) ?? filtered
    }

    func generateFilterThumbnails(from source: CIImage) -> [PhotoFilterPreset: CGImage] {
        let ext = source.extent
        guard ext.width > 4, ext.height > 4 else { return [:] }
        let side: CGFloat = 112
        let scale = max(side / ext.width, side / ext.height)
        let scaled = normalizeOrigin(source.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
        let cropX = max(0, (scaled.extent.width - side) * 0.5)
        let cropY = max(0, (scaled.extent.height - side) * 0.5)
        let square = normalizeOrigin(scaled.cropped(to: CGRect(x: cropX, y: cropY, width: side, height: side)))

        var result: [PhotoFilterPreset: CGImage] = [:]
        for preset in PhotoFilterPreset.allCases {
            let rendered = applyFilterPreset(preset, intensity: 1.0, to: square)
            if let cg = context.createCGImage(rendered, from: square.extent) {
                result[preset] = cg
            }
        }
        return result
    }

    func createCGImage(from ciImage: CIImage) -> CGImage? {
        if let direct = ciImage.cgImage {
            return direct
        }
        let ctx = context
        let cg = ctx.createCGImage(ciImage, from: ciImage.extent)
        contextLock.lock()
        _context?.clearCaches()
        contextLock.unlock()
        return cg
    }

    /// 生成整张图的马赛克/模糊底图，用于实时画笔/选区打码
    func createMosaicCGImage(
        from cgImage: CGImage,
        pixelScaleRatio: CGFloat = 0.024,
        style: MosaicStyle = .pixellate
    ) -> CGImage? {
        let ci = CIImage(cgImage: cgImage)
        let minDim = CGFloat(min(cgImage.width, cgImage.height))
        let scale = max(6.0, minDim * pixelScaleRatio)

        let clamped = ci.clampedToExtent()
        let outputImage: CIImage?
        switch style {
        case .pixellate:
            let filter = CIFilter.pixellate()
            filter.inputImage = clamped
            filter.scale = Float(scale)
            filter.center = CGPoint(x: ci.extent.midX, y: ci.extent.midY)
            outputImage = filter.outputImage
        case .gaussianBlur:
            let filter = CIFilter.gaussianBlur()
            filter.inputImage = clamped
            filter.radius = Float(scale * 0.9)
            outputImage = filter.outputImage
        case .hexagonal:
            let filter = CIFilter.hexagonalPixellate()
            filter.inputImage = clamped
            filter.scale = Float(scale * 1.15)
            filter.center = CGPoint(x: ci.extent.midX, y: ci.extent.midY)
            outputImage = filter.outputImage
        case .crystallize:
            let filter = CIFilter.crystallize()
            filter.inputImage = clamped
            filter.radius = Float(scale * 1.15)
            filter.center = CGPoint(x: ci.extent.midX, y: ci.extent.midY)
            outputImage = filter.outputImage
        }

        guard let output = outputImage?.cropped(to: ci.extent) else { return nil }
        return context.createCGImage(output, from: ci.extent)
    }

    /// 合成最终包含旋转、裁剪与全部矢量/马赛克标注的 CGImage（用于分享、复制与导出）
    func renderFinalCGImage(source: CIImage, state: ImageEditState) -> CGImage? {
        let baseCI = renderBaseCIImage(source: source, state: state)
        guard let baseCG = createCGImage(from: baseCI) else { return nil }
        if state.annotations.isEmpty {
            return baseCG
        }

        let w = baseCG.width
        let h = baseCG.height
        let fallbackCS = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let cs: CGColorSpace = {
            if let space = baseCG.colorSpace, space.model == .rgb, space.supportsOutput {
                return space
            }
            return fallbackCS
        }()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) ?? CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: fallbackCS,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return baseCG
        }

        let targetRect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(baseCG, in: targetRect)

        // 翻转坐标系为左上角原点，与 CanvasNSView 保持 100% 一致的标注绘制逻辑
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        struct MosaicKey: Hashable {
            let style: MosaicStyle
            let scaleBucket: Int
        }
        var mosaicCache: [MosaicKey: CGImage] = [:]
        for item in state.annotations {
            if case .mosaic(_, _, let scaleRatio, let style) = item.kind {
                let key = MosaicKey(style: style, scaleBucket: Int((scaleRatio * 1000).rounded()))
                if mosaicCache[key] == nil,
                   let img = createMosaicCGImage(from: baseCG, pixelScaleRatio: scaleRatio, style: style) {
                    mosaicCache[key] = img
                }
            }
        }

        // 1. 底层图像遮罩：马赛克仅可通过撤销移除，不受橡皮影响
        for item in state.annotations {
            if case .mosaic(_, _, let scaleRatio, let style) = item.kind {
                let key = MosaicKey(style: style, scaleBucket: Int((scaleRatio * 1000).rounded()))
                AnnotationRenderer.draw(
                    item: item,
                    in: ctx,
                    imageDrawRect: targetRect,
                    pixelatedCGImage: mosaicCache[key],
                    isSelected: false
                )
            }
        }

        // 2. 独立笔迹透明层：仅放置画笔笔迹与像素橡皮擦，确保橡皮擦绝不会误擦直线/图形/文字
        ctx.beginTransparencyLayer(in: targetRect, auxiliaryInfo: nil)
        for item in state.annotations where item.participatesInInkLayer {
            AnnotationRenderer.draw(
                item: item,
                in: ctx,
                imageDrawRect: targetRect,
                pixelatedCGImage: nil,
                isSelected: false
            )
        }
        ctx.endTransparencyLayer()

        // 2.5 聚光灯统一暗幕层（使多个聚光区同时保持高亮不叠加变暗，且不遮挡后续标注）
        AnnotationRenderer.drawSpotlightVeil(
            items: state.annotations,
            in: ctx,
            imageDrawRect: targetRect
        )

        // 3. 矢量线条、图形、水印与文本层（独立于橡皮擦层）
        for item in state.annotations {
            if case .mosaic = item.kind { continue }
            if case .spotlight = item.kind { continue }
            if item.participatesInInkLayer { continue }
            AnnotationRenderer.draw(
                item: item,
                in: ctx,
                imageDrawRect: targetRect,
                pixelatedCGImage: nil,
                isSelected: false
            )
        }
        ctx.restoreGState()

        return ctx.makeImage() ?? baseCG
    }

    struct EncodedSpecOutput {
        let data: Data
        let utTypeIdentifier: String
        let fileExtension: String
        let pixelSize: CGSize
        let appliedQuality: Double?
    }

    /// 按「规格」设定执行像素放大 / 超分细节重建或等比缩放
    func applyOutputSpecResize(to cgImage: CGImage, spec: ImageOutputSpec) -> CGImage {
        let target = spec.resolvedPixelSize(from: cgImage.width, height: cgImage.height)
        guard target.width != cgImage.width || target.height != cgImage.height else {
            return cgImage
        }
        return resizeCGImage(cgImage, targetWidth: target.width, targetHeight: target.height, algorithm: spec.scaleAlgorithm) ?? cgImage
    }

    func resizeCGImage(
        _ cgImage: CGImage,
        targetWidth: Int,
        targetHeight: Int,
        algorithm: ImageScaleAlgorithm
    ) -> CGImage? {
        let srcW = max(1, cgImage.width)
        let srcH = max(1, cgImage.height)
        let dstW = max(1, min(16384, targetWidth))
        let dstH = max(1, min(16384, targetHeight))
        if srcW == dstW && srcH == dstH { return cgImage }

        var ci = CIImage(cgImage: cgImage)
        let scaleY = Double(dstH) / Double(srcH)
        let aspectRatio = (Double(dstW) / Double(dstH)) / (Double(srcW) / Double(srcH))
        let upscaleFactor = max(Double(dstW) / Double(srcW), Double(dstH) / Double(srcH))

        // 放大时在超清模式下先微弱去噪块再 Lanczos 重采样 + 边缘自适应锐化重建
        if upscaleFactor > 1.05 && algorithm == .superResolution {
            if let nr = CIFilter(name: "CINoiseReduction") {
                nr.setValue(ci, forKey: kCIInputImageKey)
                nr.setValue(0.015, forKey: "inputNoiseLevel")
                nr.setValue(0.35, forKey: "inputSharpness")
                if let out = nr.outputImage?.cropped(to: ci.extent) {
                    ci = out
                }
            }
        }

        if let lanczos = CIFilter(name: "CILanczosScaleTransform") {
            lanczos.setValue(ci, forKey: kCIInputImageKey)
            lanczos.setValue(scaleY, forKey: kCIInputScaleKey)
            lanczos.setValue(aspectRatio, forKey: kCIInputAspectRatioKey)
            if let scaled = lanczos.outputImage {
                ci = normalizeOrigin(scaled)
            }
        } else {
            let sx = CGFloat(dstW) / CGFloat(srcW)
            let sy = CGFloat(dstH) / CGFloat(srcH)
            ci = normalizeOrigin(ci.transformed(by: CGAffineTransform(scaleX: sx, y: sy)))
        }

        let targetExtent = CGRect(x: 0, y: 0, width: dstW, height: dstH)
        if upscaleFactor > 1.05 && algorithm == .superResolution {
            let strength = min(1.15, max(0.30, (upscaleFactor - 1.0) * 0.45 + 0.30))
            if let sharpen = CIFilter(name: "CIUnsharpMask") {
                sharpen.setValue(ci, forKey: kCIInputImageKey)
                sharpen.setValue(1.35, forKey: kCIInputRadiusKey)
                sharpen.setValue(strength, forKey: kCIInputIntensityKey)
                if let out = sharpen.outputImage?.cropped(to: targetExtent) {
                    ci = out
                }
            }
        }

        if let cs = cgImage.colorSpace, cs.model == .rgb, cs.supportsOutput,
           let preserved = context.createCGImage(ci, from: targetExtent, format: .RGBA8, colorSpace: cs) {
            return preserved
        }
        return context.createCGImage(ci, from: targetExtent)
    }

    private func extractPreservedMetadata(from sourceURL: URL?) -> [CFString: Any]? {
        guard let sourceURL,
              let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let rawProps = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            return nil
        }
        var kept: [CFString: Any] = [:]
        if let exif = rawProps[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            var mutableExif = exif
            mutableExif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            mutableExif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
            kept[kCGImagePropertyExifDictionary] = mutableExif
        }
        if let gps = rawProps[kCGImagePropertyGPSDictionary] {
            kept[kCGImagePropertyGPSDictionary] = gps
        }
        if let tiff = rawProps[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            var mutableTiff = tiff
            mutableTiff[kCGImagePropertyTIFFOrientation] = 1
            kept[kCGImagePropertyTIFFDictionary] = mutableTiff
        }
        if let iptc = rawProps[kCGImagePropertyIPTCDictionary] {
            kept[kCGImagePropertyIPTCDictionary] = iptc
        }
        kept[kCGImagePropertyOrientation] = 1
        return kept
    }

    /// 成熟编码与压缩管线：支持画质控制、元数据保留/移除与二分法目标体积压缩（自动按需协同缩放像素确保不超过目标 KB）
    func encodeWithOutputSpec(
        cgImage: CGImage,
        preferredExtension: String?,
        defaultFormat: CaptureImageFormat,
        defaultQuality: Double,
        spec: ImageOutputSpec,
        sourceURL: URL? = nil
    ) -> EncodedSpecOutput? {
        let resolvedFormat = resolveFormatDescriptor(
            preferredExtension: preferredExtension,
            defaultFormat: defaultFormat,
            specFormat: spec.formatOption
        )
        let resizedCG = applyOutputSpecResize(to: cgImage, spec: spec)
        let preservedMetadata: [CFString: Any]? = spec.stripMetadata ? nil : extractPreservedMetadata(from: sourceURL)

        if spec.compressionMode == .quality {
            let q = spec.hasCustomQuality ? spec.quality : defaultQuality
            let encoded = encodeData(
                from: resizedCG,
                utTypeIdentifier: resolvedFormat.utTypeIdentifier,
                quality: q,
                stripMetadata: spec.stripMetadata,
                preservedMetadata: preservedMetadata
            )
            guard let data = encoded else { return nil }
            return EncodedSpecOutput(
                data: data,
                utTypeIdentifier: resolvedFormat.utTypeIdentifier,
                fileExtension: resolvedFormat.fileExtension,
                pixelSize: CGSize(width: resizedCG.width, height: resizedCG.height),
                appliedQuality: resolvedFormat.isLossy ? q : nil
            )
        }

        // 目标体积上限模式
        let targetBytes = max(10 * 1024, spec.targetMaxKilobytes * 1024)
        var workingCG = resizedCG
        var bestFallbackOutput: EncodedSpecOutput?

        for _ in 0..<5 {
            if resolvedFormat.isLossy {
                // 先测试最高合理画质 0.95
                if let highData = encodeData(from: workingCG, utTypeIdentifier: resolvedFormat.utTypeIdentifier, quality: 0.95, stripMetadata: spec.stripMetadata, preservedMetadata: preservedMetadata) {
                    let candidate = EncodedSpecOutput(
                        data: highData,
                        utTypeIdentifier: resolvedFormat.utTypeIdentifier,
                        fileExtension: resolvedFormat.fileExtension,
                        pixelSize: CGSize(width: workingCG.width, height: workingCG.height),
                        appliedQuality: 0.95
                    )
                    bestFallbackOutput = candidate
                    if highData.count <= targetBytes {
                        return candidate
                    }
                }

                // 在 0.14 ... 0.95 之间二分搜索最高满足体积上限的压缩质量
                var low: Double = 0.14
                var high: Double = 0.95
                var bestData: Data?
                var bestQ: Double = low

                for _ in 0..<7 {
                    let mid = (low + high) * 0.5
                    guard let attempt = encodeData(from: workingCG, utTypeIdentifier: resolvedFormat.utTypeIdentifier, quality: mid, stripMetadata: spec.stripMetadata, preservedMetadata: preservedMetadata) else {
                        break
                    }
                    if attempt.count <= targetBytes {
                        bestData = attempt
                        bestQ = mid
                        low = mid
                    } else {
                        high = mid
                    }
                }

                if let found = bestData {
                    return EncodedSpecOutput(
                        data: found,
                        utTypeIdentifier: resolvedFormat.utTypeIdentifier,
                        fileExtension: resolvedFormat.fileExtension,
                        pixelSize: CGSize(width: workingCG.width, height: workingCG.height),
                        appliedQuality: bestQ
                    )
                }

                // 即使最低质量仍超出上限，估算需要的边长缩放比继续缩小画幅（绝不反向拉伸细长边）
                let floorData = encodeData(from: workingCG, utTypeIdentifier: resolvedFormat.utTypeIdentifier, quality: 0.14, stripMetadata: spec.stripMetadata, preservedMetadata: preservedMetadata)
                if let floorData {
                    bestFallbackOutput = EncodedSpecOutput(
                        data: floorData,
                        utTypeIdentifier: resolvedFormat.utTypeIdentifier,
                        fileExtension: resolvedFormat.fileExtension,
                        pixelSize: CGSize(width: workingCG.width, height: workingCG.height),
                        appliedQuality: 0.14
                    )
                }
                let curCount = max(1, floorData?.count ?? targetBytes * 2)
                let linearScale = max(0.35, min(0.86, sqrt(Double(targetBytes) / Double(curCount)) * 0.94))
                let minAllowedW = min(workingCG.width, 32)
                let minAllowedH = min(workingCG.height, 32)
                let nextW = max(minAllowedW, Int((Double(workingCG.width) * linearScale).rounded()))
                let nextH = max(minAllowedH, Int((Double(workingCG.height) * linearScale).rounded()))
                guard nextW < workingCG.width || nextH < workingCG.height,
                      let nextCG = resizeCGImage(workingCG, targetWidth: nextW, targetHeight: nextH, algorithm: .lanczos) else {
                    break
                }
                workingCG = nextCG
            } else {
                // PNG / TIFF 无损格式：只能通过等比缩减像素尺寸来控制文件体积
                guard let curData = encodeData(from: workingCG, utTypeIdentifier: resolvedFormat.utTypeIdentifier, quality: 1.0, stripMetadata: spec.stripMetadata, preservedMetadata: preservedMetadata) else {
                    break
                }
                let currentOutput = EncodedSpecOutput(
                    data: curData,
                    utTypeIdentifier: resolvedFormat.utTypeIdentifier,
                    fileExtension: resolvedFormat.fileExtension,
                    pixelSize: CGSize(width: workingCG.width, height: workingCG.height),
                    appliedQuality: nil
                )
                bestFallbackOutput = currentOutput
                if curData.count <= targetBytes {
                    return currentOutput
                }
                let linearScale = max(0.35, min(0.85, sqrt(Double(targetBytes) / Double(curData.count)) * 0.92))
                let minAllowedW = min(workingCG.width, 32)
                let minAllowedH = min(workingCG.height, 32)
                let nextW = max(minAllowedW, Int((Double(workingCG.width) * linearScale).rounded()))
                let nextH = max(minAllowedH, Int((Double(workingCG.height) * linearScale).rounded()))
                guard nextW < workingCG.width || nextH < workingCG.height,
                      let nextCG = resizeCGImage(workingCG, targetWidth: nextW, targetHeight: nextH, algorithm: .lanczos) else {
                    break
                }
                workingCG = nextCG
            }
        }
        if resolvedFormat.isLossy,
           let lastData = encodeData(from: workingCG, utTypeIdentifier: resolvedFormat.utTypeIdentifier, quality: 0.14, stripMetadata: spec.stripMetadata, preservedMetadata: preservedMetadata) {
            let finalOut = EncodedSpecOutput(
                data: lastData,
                utTypeIdentifier: resolvedFormat.utTypeIdentifier,
                fileExtension: resolvedFormat.fileExtension,
                pixelSize: CGSize(width: workingCG.width, height: workingCG.height),
                appliedQuality: 0.14
            )
            if bestFallbackOutput == nil || lastData.count < (bestFallbackOutput?.data.count ?? .max) {
                return finalOut
            }
        } else if !resolvedFormat.isLossy,
                  let lastData = encodeData(from: workingCG, utTypeIdentifier: resolvedFormat.utTypeIdentifier, quality: 1.0, stripMetadata: spec.stripMetadata, preservedMetadata: preservedMetadata) {
            let finalOut = EncodedSpecOutput(
                data: lastData,
                utTypeIdentifier: resolvedFormat.utTypeIdentifier,
                fileExtension: resolvedFormat.fileExtension,
                pixelSize: CGSize(width: workingCG.width, height: workingCG.height),
                appliedQuality: nil
            )
            if bestFallbackOutput == nil || lastData.count < (bestFallbackOutput?.data.count ?? .max) {
                return finalOut
            }
        }
        return bestFallbackOutput
    }

    private func resolveFormatDescriptor(
        preferredExtension: String?,
        defaultFormat: CaptureImageFormat,
        specFormat: ImageOutputFormatOption
    ) -> (utTypeIdentifier: String, fileExtension: String, isLossy: Bool) {
        switch specFormat {
        case .jpeg:
            return (UTType.jpeg.identifier, "jpg", true)
        case .png:
            return (UTType.png.identifier, "png", false)
        case .heic:
            return (UTType.heic.identifier, "heic", true)
        case .tiff:
            return (UTType.tiff.identifier, "tiff", false)
        case .matchOriginal:
            let ext = (preferredExtension ?? "").lowercased()
            if ext == "png" { return (UTType.png.identifier, "png", false) }
            if ext == "heic" || ext == "heif" { return (UTType.heic.identifier, "heic", true) }
            if ext == "tiff" || ext == "tif" { return (UTType.tiff.identifier, "tiff", false) }
            if ext == "jpg" || ext == "jpeg" { return (UTType.jpeg.identifier, "jpg", true) }
            switch defaultFormat {
            case .png: return (UTType.png.identifier, "png", false)
            case .heic: return (UTType.heic.identifier, "heic", true)
            case .jpeg: return (UTType.jpeg.identifier, "jpg", true)
            }
        }
    }

    private func encodeData(
        from cgImage: CGImage,
        utTypeIdentifier: String,
        quality: Double,
        stripMetadata: Bool,
        preservedMetadata: [CFString: Any]? = nil
    ) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, utTypeIdentifier as CFString, 1, nil) else {
            return nil
        }
        var props: [CFString: Any] = [:]
        if !stripMetadata, let preservedMetadata {
            for (k, v) in preservedMetadata {
                props[k] = v
            }
        }
        if utTypeIdentifier == UTType.jpeg.identifier || utTypeIdentifier == UTType.heic.identifier {
            props[kCGImageDestinationLossyCompressionQuality] = min(max(quality, 0.1), 1.0)
        }
        if stripMetadata {
            props[kCGImagePropertyExifDictionary] = [:]
            props[kCGImagePropertyGPSDictionary] = [:]
            props[kCGImagePropertyTIFFDictionary] = [:]
            props[kCGImagePropertyIPTCDictionary] = [:]
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private func normalizeOrigin(_ image: CIImage) -> CIImage {
        let ext = image.extent
        if ext.origin == .zero { return image }
        return image.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
    }
}

/// 矢量标注与马赛克的统一 CoreGraphics 绘制器（左上角原点坐标系）
enum AnnotationRenderer {
    static let syntheticItalicObliqueness: CGFloat = 0.24

    static func fontHasNativeItalic(_ font: NSFont) -> Bool {
        if NSFontManager.shared.traits(of: font).contains(.italicFontMask) {
            return true
        }
        if font.fontDescriptor.symbolicTraits.contains(.italic) {
            return true
        }
        let matrix = CTFontGetMatrix(font as CTFont)
        return abs(matrix.c) > 0.05
    }

    /// 使用 CoreText 仿射错切矩阵构造真实斜体字体：
    /// 同时兼容 TextKit 2 NSTextView、NSTextField 与翻转 CGContext 导出，并确保 PingFang SC / 系统默认等中文字体 100% 产生真实倾斜
    static func makeSlantedFont(_ base: NSFont, shear: CGFloat = syntheticItalicObliqueness) -> NSFont {
        var ctm = CGAffineTransform(a: 1, b: 0, c: shear, d: 1, tx: 0, ty: 0)
        return CTFontCreateCopyWithAttributes(base as CTFont, base.pointSize, &ctm, nil) as NSFont
    }

    static func resolvedFont(familyName: String, size: CGFloat, isBold: Bool, isItalic: Bool) -> NSFont {
        var boldTraits: NSFontTraitMask = []
        if isBold { boldTraits.insert(.boldFontMask) }

        let uprightBase: NSFont
        if familyName == ".AppleSystemUIFont" || familyName == "系统默认" || familyName.isEmpty {
            uprightBase = NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
        } else {
            let weight = isBold ? 9 : 5
            if let font = NSFontManager.shared.font(withFamily: familyName, traits: boldTraits, weight: weight, size: size) {
                uprightBase = font
            } else if let plain = NSFont(name: familyName, size: size) {
                uprightBase = isBold ? NSFontManager.shared.convert(plain, toHaveTrait: .boldFontMask) : plain
            } else {
                uprightBase = NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
            }
        }

        guard isItalic else { return uprightBase }
        // 统一使用 CoreText 错切矩阵，彻底解决中文字体（PingFang/黑体/系统默认回退）无斜体字形及 TextKit 2 忽略 .obliqueness 的问题
        return makeSlantedFont(uprightBase, shear: syntheticItalicObliqueness)
    }

    static func draw(
        item: AnnotationItem,
        in ctx: CGContext,
        imageDrawRect drawRect: CGRect,
        pixelatedCGImage: CGImage?,
        isSelected: Bool
    ) {
        guard drawRect.width > 1, drawRect.height > 1 else { return }
        let minEdge = min(drawRect.width, drawRect.height)
        let lineWidth = max(0.8, item.lineWidthRatio * minEdge)
        let effectiveCGColor = item.color.cgColor(withOpacity: item.opacity)
        let dashLengths = item.lineStyle.dashLengths(lineWidth: lineWidth)

        func applyLineDash() {
            if dashLengths.isEmpty {
                ctx.setLineDash(phase: 0, lengths: [])
            } else {
                ctx.setLineDash(phase: 0, lengths: dashLengths)
            }
        }

        func pt(_ norm: CGPoint) -> CGPoint {
            CGPoint(
                x: drawRect.origin.x + norm.x * drawRect.width,
                y: drawRect.origin.y + norm.y * drawRect.height
            )
        }

        func rect(_ normRect: CGRect) -> CGRect {
            CGRect(
                x: drawRect.origin.x + normRect.origin.x * drawRect.width,
                y: drawRect.origin.y + normRect.origin.y * drawRect.height,
                width: normRect.width * drawRect.width,
                height: normRect.height * drawRect.height
            )
        }

        ctx.saveGState()
        ctx.clip(to: drawRect)

        switch item.kind {
        case .freehand(let points):
            guard points.count >= 2 else { break }
            ctx.setStrokeColor(effectiveCGColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            applyLineDash()
            let path = CGMutablePath()
            path.move(to: pt(points[0]))
            for i in 1..<points.count {
                let prev = pt(points[i - 1])
                let curr = pt(points[i])
                let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
                path.addQuadCurve(to: mid, control: prev)
            }
            if let last = points.last {
                path.addLine(to: pt(last))
            }
            ctx.addPath(path)
            ctx.strokePath()

        case .pencil(let points):
            guard points.count >= 2 else { break }
            // 铅笔质感：稍细、微颗粒半透明直连线
            ctx.setStrokeColor(item.color.cgColor(withOpacity: item.opacity * 0.88))
            ctx.setLineWidth(max(1.2, lineWidth * 0.72))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            applyLineDash()
            let path = CGMutablePath()
            path.move(to: pt(points[0]))
            for p in points.dropFirst() {
                path.addLine(to: pt(p))
            }
            ctx.addPath(path)
            ctx.strokePath()

        case .line(let start, let end):
            ctx.setStrokeColor(effectiveCGColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            applyLineDash()
            ctx.move(to: pt(start))
            ctx.addLine(to: pt(end))
            ctx.strokePath()

        case .curve(let start, let control, let end):
            ctx.setStrokeColor(effectiveCGColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            applyLineDash()
            let path = CGMutablePath()
            path.move(to: pt(start))
            path.addQuadCurve(to: pt(end), control: pt(control))
            ctx.addPath(path)
            ctx.strokePath()

        case .arrow(let start, let end):
            let p1 = pt(start)
            let p2 = pt(end)
            let angle = atan2(p2.y - p1.y, p2.x - p1.x)
            let headLen = max(4.0, lineWidth * 4.2)
            let headAngle: CGFloat = .pi / 6.2
            let shaftEnd = CGPoint(
                x: p2.x - cos(angle) * (headLen * 0.55),
                y: p2.y - sin(angle) * (headLen * 0.55)
            )
            ctx.setStrokeColor(effectiveCGColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            applyLineDash()
            ctx.move(to: p1)
            ctx.addLine(to: shaftEnd)
            ctx.strokePath()

            drawArrowHead(in: ctx, tip: p2, angle: angle, headLen: headLen, headAngle: headAngle, color: effectiveCGColor)

        case .doubleArrow(let start, let end):
            let p1 = pt(start)
            let p2 = pt(end)
            let angle = atan2(p2.y - p1.y, p2.x - p1.x)
            let headLen = max(4.0, lineWidth * 4.2)
            let headAngle: CGFloat = .pi / 6.2
            let shaftStart = CGPoint(
                x: p1.x + cos(angle) * (headLen * 0.55),
                y: p1.y + sin(angle) * (headLen * 0.55)
            )
            let shaftEnd = CGPoint(
                x: p2.x - cos(angle) * (headLen * 0.55),
                y: p2.y - sin(angle) * (headLen * 0.55)
            )
            ctx.setStrokeColor(effectiveCGColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            applyLineDash()
            ctx.move(to: shaftStart)
            ctx.addLine(to: shaftEnd)
            ctx.strokePath()

            drawArrowHead(in: ctx, tip: p2, angle: angle, headLen: headLen, headAngle: headAngle, color: effectiveCGColor)
            drawArrowHead(in: ctx, tip: p1, angle: angle + .pi, headLen: headLen, headAngle: headAngle, color: effectiveCGColor)

        case .triangle(let normRect, let filled):
            let r = rect(normRect)
            ctx.saveGState()
            applyAnnotationRotation(in: ctx, rect: r, degrees: item.rotationDegrees)
            let tri = CGMutablePath()
            tri.move(to: CGPoint(x: r.midX, y: r.minY))
            tri.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            tri.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            tri.closeSubpath()
            ctx.setLineWidth(lineWidth)
            ctx.setLineJoin(.round)
            if filled {
                ctx.setFillColor(effectiveCGColor)
                ctx.addPath(tri)
                ctx.fillPath()
            } else {
                applyLineDash()
                ctx.setStrokeColor(effectiveCGColor)
                ctx.addPath(tri)
                ctx.strokePath()
            }
            ctx.restoreGState()

        case .rectangle(let normRect, let filled):
            let r = rect(normRect)
            let cr = max(0, min(item.cornerRadiusRatio, 0.5)) * min(r.width, r.height)
            ctx.saveGState()
            applyAnnotationRotation(in: ctx, rect: r, degrees: item.rotationDegrees)
            ctx.setLineWidth(lineWidth)
            ctx.setLineJoin(.round)
            if cr > 0.5 {
                let path = CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil)
                if filled {
                    ctx.setFillColor(effectiveCGColor)
                    ctx.addPath(path)
                    ctx.fillPath()
                } else {
                    applyLineDash()
                    ctx.setStrokeColor(effectiveCGColor)
                    ctx.addPath(path)
                    ctx.strokePath()
                }
            } else {
                if filled {
                    ctx.setFillColor(effectiveCGColor)
                    ctx.fill(r)
                } else {
                    applyLineDash()
                    ctx.setStrokeColor(effectiveCGColor)
                    ctx.stroke(r)
                }
            }
            ctx.restoreGState()

        case .ellipse(let normRect, let filled):
            let r = rect(normRect)
            ctx.saveGState()
            applyAnnotationRotation(in: ctx, rect: r, degrees: item.rotationDegrees)
            ctx.setLineWidth(lineWidth)
            if filled {
                ctx.setFillColor(effectiveCGColor)
                ctx.fillEllipse(in: r)
            } else {
                applyLineDash()
                ctx.setStrokeColor(effectiveCGColor)
                ctx.strokeEllipse(in: r)
            }
            ctx.restoreGState()

        case .star(let normRect, let filled):
            let r = rect(normRect)
            ctx.saveGState()
            applyAnnotationRotation(in: ctx, rect: r, degrees: item.rotationDegrees)
            let starPath = makeStarPath(in: r)
            ctx.setLineWidth(lineWidth)
            ctx.setLineJoin(.round)
            if filled {
                ctx.setFillColor(effectiveCGColor)
                ctx.addPath(starPath)
                ctx.fillPath()
            } else {
                applyLineDash()
                ctx.setStrokeColor(effectiveCGColor)
                ctx.addPath(starPath)
                ctx.strokePath()
            }
            ctx.restoreGState()

        case .watermark(let normRect, let text, let style, let fontName, let sizeRatio, let rotationDegrees, let density):
            let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanText.isEmpty else { break }
            let boxRect = rect(normRect)
            let baseSize = max(2.0, sizeRatio * minEdge)
            let weight: NSFont.Weight = style == .diagonal ? .bold : .semibold
            let font = NSFont(name: fontName, size: baseSize)
                ?? NSFont.systemFont(ofSize: baseSize, weight: weight)
            let wmNSColor = NSColor(cgColor: effectiveCGColor)
                ?? item.color.nsColor.withAlphaComponent(item.color.alpha * item.opacity)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: wmNSColor
            ]
            let attrStr = NSAttributedString(string: cleanText, attributes: attrs)
            let textSize = attrStr.size()
            guard textSize.width > 1, textSize.height > 1 else { break }

            ctx.saveGState()
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)

            switch style {
            case .single:
                let totalDeg = item.effectiveShapeRotationDegrees
                applyAnnotationRotation(in: ctx, rect: boxRect, degrees: totalDeg)
                let drawOrigin = CGPoint(
                    x: boxRect.midX - textSize.width * 0.5,
                    y: boxRect.midY - textSize.height * 0.5
                )
                attrStr.draw(at: drawOrigin)

            case .diagonal:
                let scaleFactor = min(
                    max(0.8, (drawRect.width * 0.72) / textSize.width),
                    max(0.8, (drawRect.height * 0.25) / textSize.height)
                )
                let diagSize = max(2.0, baseSize * scaleFactor)
                let diagFont = NSFont(name: fontName, size: diagSize)
                    ?? NSFont.systemFont(ofSize: diagSize, weight: .bold)
                let diagAttr = NSAttributedString(string: cleanText, attributes: [
                    .font: diagFont,
                    .foregroundColor: wmNSColor
                ])
                let dSize = diagAttr.size()
                ctx.clip(to: drawRect)
                applyAnnotationRotation(in: ctx, rect: drawRect, degrees: rotationDegrees)
                diagAttr.draw(at: CGPoint(x: drawRect.midX - dSize.width * 0.5, y: drawRect.midY - dSize.height * 0.5))

            case .tiled:
                ctx.clip(to: drawRect)
                let center = CGPoint(x: drawRect.midX, y: drawRect.midY)
                ctx.translateBy(x: center.x, y: center.y)
                ctx.rotate(by: CGFloat(rotationDegrees * .pi / 180.0))
                let diag = hypot(drawRect.width, drawRect.height) * 0.75
                let clampedDensity = max(0.4, min(2.2, density))
                let spacingScale = 1.0 / clampedDensity
                let baseGapX = max(2.0, baseSize * 1.4) * spacingScale
                let baseGapY = max(2.0, baseSize * 1.6) * spacingScale
                let minGap = max(2.0, baseSize * 0.35)
                let stepX = max(textSize.width + baseGapX, textSize.width + minGap)
                let stepY = max(textSize.height + baseGapY, textSize.height + minGap)
                var row = 0
                var y = -diag
                while y <= diag {
                    let rowOffset = (row % 2 == 0) ? 0.0 : stepX * 0.5
                    var x = -diag - stepX
                    while x <= diag + stepX {
                        attrStr.draw(at: CGPoint(x: x + rowOffset, y: y))
                        x += stepX
                    }
                    y += stepY
                    row += 1
                }
            }

            NSGraphicsContext.restoreGraphicsState()
            ctx.restoreGState()

        case .spotlight:
            // 由 drawSpotlightVeil 统一绘制背景压暗与亮窗镂空
            break

        case .text(let origin, let text, let fontName, let fontSize, let isBold, let isItalic, let spans):
            guard !text.isEmpty else { break }
            let viewOrigin = pt(origin)
            let font = resolvedTextFont(
                familyName: fontName,
                fontSize: fontSize,
                isBold: isBold,
                isItalic: isItalic,
                in: drawRect
            )
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35 * item.opacity)
            shadow.shadowBlurRadius = max(2, font.pointSize * 0.12)
            shadow.shadowOffset = NSSize(width: 0, height: -1)

            let attrStr = buildAttributedString(
                text: text,
                familyName: fontName,
                pointSize: font.pointSize,
                baseBold: isBold,
                baseItalic: isItalic,
                spans: spans,
                color: item.color.nsColor(withOpacity: item.opacity),
                shadow: shadow
            )
            NSGraphicsContext.saveGraphicsState()
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.current = nsCtx
            attrStr.draw(at: viewOrigin)
            NSGraphicsContext.restoreGraphicsState()

        case .stepNumber(let center, let number, let style, let fontName, let sizeRatio):
            let c = pt(center)
            let radius = max(5.0, sizeRatio * minEdge)
            let mult = AnnotationItem.stepNumberExtentMultipliers(number: number, style: style)
            let halfW = radius * mult.w
            let halfH = radius * mult.h
            let box = CGRect(x: c.x - halfW, y: c.y - halfH, width: halfW * 2.0, height: halfH * 2.0)

            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: max(3, radius * 0.25), color: NSColor.black.withAlphaComponent(0.32 * item.opacity).cgColor)

            switch style {
            case .filledCircle:
                ctx.setFillColor(effectiveCGColor)
                if halfW > halfH + 0.5 {
                    let pill = CGPath(roundedRect: box, cornerWidth: halfH, cornerHeight: halfH, transform: nil)
                    ctx.addPath(pill)
                    ctx.fillPath()
                } else {
                    ctx.fillEllipse(in: box)
                }
            case .outlinedCircle:
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.92 * item.opacity).cgColor)
                let strokeW = max(1.2, radius * 0.16)
                if halfW > halfH + 0.5 {
                    let pill = CGPath(roundedRect: box, cornerWidth: halfH, cornerHeight: halfH, transform: nil)
                    ctx.addPath(pill)
                    ctx.fillPath()
                    ctx.restoreGState()
                    ctx.saveGState()
                    ctx.setStrokeColor(effectiveCGColor)
                    ctx.setLineWidth(strokeW)
                    let inset = box.insetBy(dx: strokeW * 0.5, dy: strokeW * 0.5)
                    ctx.addPath(CGPath(roundedRect: inset, cornerWidth: inset.height * 0.5, cornerHeight: inset.height * 0.5, transform: nil))
                    ctx.strokePath()
                } else {
                    ctx.fillEllipse(in: box)
                    ctx.restoreGState()
                    ctx.saveGState()
                    ctx.setStrokeColor(effectiveCGColor)
                    ctx.setLineWidth(strokeW)
                    ctx.strokeEllipse(in: box.insetBy(dx: radius * 0.08, dy: radius * 0.08))
                }
            case .outlinedRoundedSquare:
                let cornerR = min(halfH, radius) * 0.38
                let rr = CGPath(roundedRect: box, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.92 * item.opacity).cgColor)
                ctx.addPath(rr)
                ctx.fillPath()
                ctx.restoreGState()
                ctx.saveGState()
                let strokeW = max(1.2, radius * 0.16)
                ctx.setStrokeColor(effectiveCGColor)
                ctx.setLineWidth(strokeW)
                let insetRect = box.insetBy(dx: strokeW * 0.5, dy: strokeW * 0.5)
                let innerR = max(2, cornerR - strokeW * 0.4)
                ctx.addPath(CGPath(roundedRect: insetRect, cornerWidth: innerR, cornerHeight: innerR, transform: nil))
                ctx.strokePath()
            case .roman:
                break
            }
            ctx.restoreGState()

            let label = AnnotationItem.formatStepNumber(number, style: style)
            let charCount = label.count
            let digitFontSize: CGFloat
            if style == .roman {
                digitFontSize = max(6.0, radius * (charCount >= 4 ? 0.96 : (charCount >= 2 ? 1.12 : 1.30)))
            } else {
                digitFontSize = max(5.0, radius * (charCount >= 3 ? 0.84 : (charCount == 2 ? 0.94 : 1.12)))
            }
            let numFont = resolvedFont(familyName: fontName, size: digitFontSize, isBold: true, isItalic: false)
            let luminance = 0.299 * item.color.red + 0.587 * item.color.green + 0.114 * item.color.blue
            let textColor: NSColor
            switch style {
            case .filledCircle:
                textColor = (luminance > 0.76 ? NSColor.black : NSColor.white).withAlphaComponent(item.opacity)
            case .outlinedCircle, .outlinedRoundedSquare, .roman:
                textColor = item.color.nsColor(withOpacity: item.opacity)
            }
            let shadowAttr: NSShadow? = style == .roman ? {
                let s = NSShadow()
                s.shadowColor = NSColor.black.withAlphaComponent(0.42 * item.opacity)
                s.shadowOffset = NSSize(width: 0, height: -1)
                s.shadowBlurRadius = max(2, radius * 0.18)
                return s
            }() : nil
            var attrs: [NSAttributedString.Key: Any] = [
                .font: numFont,
                .foregroundColor: textColor
            ]
            if let shadowAttr {
                attrs[.shadow] = shadowAttr
            }
            let attr = NSAttributedString(string: label, attributes: attrs)
            let textSize = attr.size()
            let drawOrigin = CGPoint(
                x: box.midX - textSize.width * 0.5,
                y: box.midY - textSize.height * 0.5
            )
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            attr.draw(at: drawOrigin)
            NSGraphicsContext.restoreGraphicsState()

        case .imageOverlay(let normRect, let wrapper):
            let targetRect = rect(normRect)
            ctx.saveGState()
            applyAnnotationRotation(in: ctx, rect: targetRect, degrees: item.rotationDegrees)
            ctx.setAlpha(item.opacity)
            ctx.translateBy(x: targetRect.origin.x, y: targetRect.origin.y + targetRect.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(wrapper.cgImage, in: CGRect(origin: .zero, size: targetRect.size))
            ctx.restoreGState()

        case .mosaic(let points, let normRect, _, _):
            let brushWidth = max(4.0, item.lineWidthRatio * 4.8 * minEdge)
            let clipPath = CGMutablePath()
            if let nr = normRect {
                clipPath.addRect(rect(nr))
            }
            if points.count >= 2 {
                let strokePath = CGMutablePath()
                strokePath.move(to: pt(points[0]))
                for p in points.dropFirst() {
                    strokePath.addLine(to: pt(p))
                }
                let stroked = strokePath.copy(
                    strokingWithWidth: brushWidth,
                    lineCap: .round,
                    lineJoin: .round,
                    miterLimit: 4
                )
                clipPath.addPath(stroked)
            } else if let p = points.first {
                let vp = pt(p)
                clipPath.addEllipse(in: CGRect(
                    x: vp.x - brushWidth * 0.5,
                    y: vp.y - brushWidth * 0.5,
                    width: brushWidth,
                    height: brushWidth
                ))
            }

            if !clipPath.isEmpty {
                ctx.addPath(clipPath)
                ctx.clip()
                if let pix = pixelatedCGImage {
                    ctx.saveGState()
                    ctx.translateBy(x: drawRect.origin.x, y: drawRect.origin.y + drawRect.height)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.interpolationQuality = .none
                    ctx.draw(pix, in: CGRect(origin: .zero, size: drawRect.size))
                    ctx.restoreGState()
                } else {
                    ctx.setFillColor(NSColor.gray.withAlphaComponent(0.55).cgColor)
                    ctx.fill(drawRect)
                }
            }

        case .eraserPixel(let points):
            guard !points.isEmpty else { break }
            let eraserWidth = max(3.0, item.lineWidthRatio * 3.2 * minEdge)
            ctx.setBlendMode(.clear)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setLineWidth(eraserWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if points.count == 1 {
                let vp = pt(points[0])
                ctx.fillEllipse(in: CGRect(
                    x: vp.x - eraserWidth * 0.5,
                    y: vp.y - eraserWidth * 0.5,
                    width: eraserWidth,
                    height: eraserWidth
                ))
            } else {
                let path = CGMutablePath()
                path.move(to: pt(points[0]))
                for p in points.dropFirst() {
                    path.addLine(to: pt(p))
                }
                ctx.addPath(path)
                ctx.strokePath()
            }
        }

        ctx.restoreGState()

        if isSelected {
            let box = annotationViewBox(for: item, in: drawRect)
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            ctx.stroke(box)
            ctx.restoreGState()
        }
    }

    /// 统一绘制所有聚光灯（暗化环境 + 各圆角/旋转镂空窗口 100% 保持原图亮度）
    static func drawSpotlightVeil(
        items: [AnnotationItem],
        in ctx: CGContext,
        imageDrawRect drawRect: CGRect
    ) {
        let spotlights = items.filter { $0.isSpotlight }
        guard !spotlights.isEmpty, drawRect.width > 1, drawRect.height > 1 else { return }

        var maxDarkness: CGFloat = 0.0
        for item in spotlights {
            if case .spotlight(_, let darkness, _) = item.kind {
                maxDarkness = max(maxDarkness, min(max(darkness, 0.10), 0.92))
            }
        }
        guard maxDarkness > 0.01 else { return }

        ctx.saveGState()
        ctx.beginTransparencyLayer(in: drawRect, auxiliaryInfo: nil)
        ctx.setFillColor(NSColor.black.withAlphaComponent(maxDarkness).cgColor)
        ctx.fill(drawRect)

        ctx.setBlendMode(.clear)
        for item in spotlights {
            guard case .spotlight(let normRect, _, let cornerRatio) = item.kind else { continue }
            let r = CGRect(
                x: drawRect.origin.x + normRect.origin.x * drawRect.width,
                y: drawRect.origin.y + normRect.origin.y * drawRect.height,
                width: normRect.width * drawRect.width,
                height: normRect.height * drawRect.height
            )
            guard r.width > 1, r.height > 1 else { continue }
            let cr = max(0, min(cornerRatio, 0.5)) * min(r.width, r.height)
            ctx.saveGState()
            applyAnnotationRotation(in: ctx, rect: r, degrees: item.rotationDegrees)
            let path = CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.setBlendMode(.normal)
        ctx.endTransparencyLayer()

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(1.0)
        for item in spotlights {
            guard case .spotlight(let normRect, _, let cornerRatio) = item.kind else { continue }
            let r = CGRect(
                x: drawRect.origin.x + normRect.origin.x * drawRect.width,
                y: drawRect.origin.y + normRect.origin.y * drawRect.height,
                width: normRect.width * drawRect.width,
                height: normRect.height * drawRect.height
            )
            guard r.width > 1, r.height > 1 else { continue }
            let cr = max(0, min(cornerRatio, 0.5)) * min(r.width, r.height)
            ctx.saveGState()
            applyAnnotationRotation(in: ctx, rect: r, degrees: item.rotationDegrees)
            let path = CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    static let richBoldKey = NSAttributedString.Key("LiteViewRichBold")
    static let richItalicKey = NSAttributedString.Key("LiteViewRichItalic")
    static let richScriptKey = NSAttributedString.Key("LiteViewRichScript")

    static func buildAttributedString(
        text: String,
        familyName: String,
        pointSize: CGFloat,
        baseBold: Bool,
        baseItalic: Bool,
        spans: [TextStyleSpan],
        color: NSColor,
        shadow: NSShadow?
    ) -> NSMutableAttributedString {
        let baseFont = resolvedFont(familyName: familyName, size: pointSize, isBold: baseBold, isItalic: baseItalic)
        var baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: color,
            richBoldKey: baseBold,
            richItalicKey: baseItalic,
            richScriptKey: TextScriptStyle.normal.rawValue
        ]
        if let shadow {
            baseAttrs[.shadow] = shadow
        }

        let result = NSMutableAttributedString(string: text, attributes: baseAttrs)
        let fullLen = result.length
        guard fullLen > 0 else { return result }

        for span in spans {
            let loc = max(0, min(fullLen, span.location))
            let len = max(0, min(fullLen - loc, span.length))
            guard len > 0 else { continue }
            let r = NSRange(location: loc, length: len)

            let fontSizeForSpan = span.script == .normal ? pointSize : max(3.0, pointSize * 0.68)
            let spanFont = resolvedFont(
                familyName: familyName,
                size: fontSizeForSpan,
                isBold: span.isBold,
                isItalic: span.isItalic
            )
            result.addAttribute(.font, value: spanFont, range: r)
            result.addAttribute(richBoldKey, value: span.isBold, range: r)
            result.addAttribute(richItalicKey, value: span.isItalic, range: r)
            result.addAttribute(richScriptKey, value: span.script.rawValue, range: r)
            result.removeAttribute(.obliqueness, range: r)

            if span.isUnderline {
                result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            }
            if span.isStrikethrough {
                result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            }
            switch span.script {
            case .normal:
                result.removeAttribute(.baselineOffset, range: r)
            case .superscript:
                result.addAttribute(.baselineOffset, value: pointSize * 0.34, range: r)
            case .subscriptText:
                result.addAttribute(.baselineOffset, value: -pointSize * 0.20, range: r)
            }
        }
        return result
    }

    static func extractStyleSpans(from attributed: NSAttributedString) -> [TextStyleSpan] {
        let len = attributed.length
        guard len > 0 else { return [] }
        var spans: [TextStyleSpan] = []
        attributed.enumerateAttributes(in: NSRange(location: 0, length: len), options: []) { attrs, range, _ in
            let bold = (attrs[richBoldKey] as? Bool) ?? {
                if let f = attrs[.font] as? NSFont {
                    return NSFontManager.shared.traits(of: f).contains(.boldFontMask)
                }
                return false
            }()
            let obliq = (attrs[.obliqueness] as? CGFloat) ?? CGFloat((attrs[.obliqueness] as? Double) ?? 0)
            let italic = (attrs[richItalicKey] as? Bool) ?? {
                if obliq > 0.05 { return true }
                if let f = attrs[.font] as? NSFont {
                    return fontHasNativeItalic(f)
                }
                return false
            }()
            let underline = ((attrs[.underlineStyle] as? Int) ?? 0) != 0
            let strike = ((attrs[.strikethroughStyle] as? Int) ?? 0) != 0
            let scriptRaw = (attrs[richScriptKey] as? Int) ?? 0
            let script = TextScriptStyle(rawValue: scriptRaw) ?? .normal
            spans.append(TextStyleSpan(
                location: range.location,
                length: range.length,
                isBold: bold,
                isItalic: italic,
                isUnderline: underline,
                isStrikethrough: strike,
                script: script
            ))
        }
        return spans
    }

    static func resolvedTextFont(
        familyName: String,
        fontSize: CGFloat,
        isBold: Bool,
        isItalic: Bool,
        in drawRect: CGRect
    ) -> NSFont {
        let minEdge = min(drawRect.width, drawRect.height)
        let scaledFontSize = max(5.0, fontSize * (minEdge / 650.0))
        return resolvedFont(familyName: familyName, size: scaledFontSize, isBold: isBold, isItalic: isItalic)
    }

    static func textViewSize(
        text: String,
        fontName: String,
        fontSize: CGFloat,
        isBold: Bool,
        isItalic: Bool,
        spans: [TextStyleSpan] = [],
        in drawRect: CGRect
    ) -> CGSize {
        let font = resolvedTextFont(
            familyName: fontName,
            fontSize: fontSize,
            isBold: isBold,
            isItalic: isItalic,
            in: drawRect
        )
        let sample = text.isEmpty ? " " : text
        let attrStr = buildAttributedString(
            text: sample,
            familyName: fontName,
            pointSize: font.pointSize,
            baseBold: isBold,
            baseItalic: isItalic,
            spans: text.isEmpty ? [] : spans,
            color: .white,
            shadow: nil
        )
        let measured = attrStr.boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let lm = NSLayoutManager()
        let singleLineHeight = ceil(lm.defaultLineHeight(for: font))
        let extraTrailingLine: CGFloat = text.hasSuffix("\n") ? singleLineHeight : 0
        let hasItalic = isItalic || spans.contains(where: { $0.isItalic })
        let italicPad: CGFloat = hasItalic ? ceil(font.pointSize * 0.25) : 0
        return CGSize(
            width: max(20.0, ceil(measured.width) + italicPad),
            height: max(singleLineHeight, ceil(measured.height) + extraTrailingLine)
        )
    }

    static func annotationViewBox(for item: AnnotationItem, in drawRect: CGRect) -> CGRect {
        if case .imageOverlay(let normRect, _) = item.kind {
            return CGRect(
                x: drawRect.origin.x + normRect.origin.x * drawRect.width,
                y: drawRect.origin.y + normRect.origin.y * drawRect.height,
                width: normRect.width * drawRect.width,
                height: normRect.height * drawRect.height
            )
        }
        if case .stepNumber(let center, let number, let style, _, let sizeRatio) = item.kind {
            let minEdge = min(drawRect.width, drawRect.height)
            let r = max(5.0, sizeRatio * minEdge)
            let mult = AnnotationItem.stepNumberExtentMultipliers(number: number, style: style)
            let halfW = r * mult.w
            let halfH = r * mult.h
            let cx = drawRect.origin.x + center.x * drawRect.width
            let cy = drawRect.origin.y + center.y * drawRect.height
            return CGRect(x: cx - halfW - 4, y: cy - halfH - 4, width: (halfW + 4) * 2.0, height: (halfH + 4) * 2.0)
        }
        if case .triangle(let normRect, _) = item.kind {
            return CGRect(x: drawRect.origin.x + normRect.origin.x * drawRect.width, y: drawRect.origin.y + normRect.origin.y * drawRect.height, width: normRect.width * drawRect.width, height: normRect.height * drawRect.height)
        }
        if case .rectangle(let normRect, _) = item.kind {
            return CGRect(x: drawRect.origin.x + normRect.origin.x * drawRect.width, y: drawRect.origin.y + normRect.origin.y * drawRect.height, width: normRect.width * drawRect.width, height: normRect.height * drawRect.height)
        }
        if case .ellipse(let normRect, _) = item.kind {
            return CGRect(x: drawRect.origin.x + normRect.origin.x * drawRect.width, y: drawRect.origin.y + normRect.origin.y * drawRect.height, width: normRect.width * drawRect.width, height: normRect.height * drawRect.height)
        }
        if case .star(let normRect, _) = item.kind {
            return CGRect(x: drawRect.origin.x + normRect.origin.x * drawRect.width, y: drawRect.origin.y + normRect.origin.y * drawRect.height, width: normRect.width * drawRect.width, height: normRect.height * drawRect.height)
        }
        if case .spotlight(let normRect, _, _) = item.kind {
            return CGRect(x: drawRect.origin.x + normRect.origin.x * drawRect.width, y: drawRect.origin.y + normRect.origin.y * drawRect.height, width: normRect.width * drawRect.width, height: normRect.height * drawRect.height)
        }
        if case .watermark(let normRect, _, let style, _, _, _, _) = item.kind {
            if style == .single {
                return CGRect(x: drawRect.origin.x + normRect.origin.x * drawRect.width, y: drawRect.origin.y + normRect.origin.y * drawRect.height, width: normRect.width * drawRect.width, height: normRect.height * drawRect.height)
            }
            return drawRect.insetBy(dx: 28, dy: 28)
        }
        if case .text(let origin, let text, let fontName, let fontSize, let isBold, let isItalic, let spans) = item.kind {
            let textSize = textViewSize(
                text: text,
                fontName: fontName,
                fontSize: fontSize,
                isBold: isBold,
                isItalic: isItalic,
                spans: spans,
                in: drawRect
            )
            let raw = CGRect(
                x: drawRect.origin.x + origin.x * drawRect.width,
                y: drawRect.origin.y + origin.y * drawRect.height,
                width: textSize.width,
                height: textSize.height
            )
            return raw.insetBy(dx: -6.0, dy: -3.0)
        }

        let norm = item.boundingBoxNormalized()
        let raw = CGRect(
            x: drawRect.origin.x + norm.origin.x * drawRect.width,
            y: drawRect.origin.y + norm.origin.y * drawRect.height,
            width: norm.width * drawRect.width,
            height: norm.height * drawRect.height
        )
        let padX = max(8.0, (28.0 - raw.width) * 0.5)
        let padY = max(8.0, (28.0 - raw.height) * 0.5)
        return raw.insetBy(dx: -padX, dy: -padY)
    }

    static func deleteBadgeRect(forViewBox box: CGRect) -> CGRect {
        let size: CGFloat = 20
        return CGRect(x: box.maxX + 4, y: box.minY - size - 4, width: size, height: size)
    }

    static func drawDeleteBadge(in ctx: CGContext, badgeRect: CGRect, isHovered: Bool) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 4, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        ctx.setFillColor((isHovered ? NSColor.systemRed : NSColor.white.withAlphaComponent(0.95)).cgColor)
        ctx.fillEllipse(in: badgeRect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(NSColor.systemRed.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(0.8)
        ctx.strokeEllipse(in: badgeRect)
        ctx.restoreGState()

        if let trashImg = NSImage(systemSymbolName: "trash.fill", accessibilityDescription: "删除")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)) {
            let tinted = NSImage(size: trashImg.size, flipped: false) { rect in
                trashImg.draw(in: rect)
                (isHovered ? NSColor.white : NSColor.systemRed).set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let iconW: CGFloat = 11
            let iconH: CGFloat = 11
            let iconRect = CGRect(
                x: badgeRect.midX - iconW * 0.5,
                y: badgeRect.midY - iconH * 0.5,
                width: iconW,
                height: iconH
            )
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            tinted.draw(in: iconRect)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func applyAnnotationRotation(in ctx: CGContext, rect: CGRect, degrees: Double) {
        guard abs(degrees) > 0.01 else { return }
        let rad = CGFloat(degrees * .pi / 180.0)
        ctx.translateBy(x: rect.midX, y: rect.midY)
        ctx.rotate(by: rad)
        ctx.translateBy(x: -rect.midX, y: -rect.midY)
    }

    private static func drawArrowHead(
        in ctx: CGContext,
        tip: CGPoint,
        angle: CGFloat,
        headLen: CGFloat,
        headAngle: CGFloat,
        color: CGColor
    ) {
        let wing1 = CGPoint(
            x: tip.x - cos(angle - headAngle) * headLen,
            y: tip.y - sin(angle - headAngle) * headLen
        )
        let wing2 = CGPoint(
            x: tip.x - cos(angle + headAngle) * headLen,
            y: tip.y - sin(angle + headAngle) * headLen
        )
        ctx.setLineDash(phase: 0, lengths: [])
        let arrowHead = CGMutablePath()
        arrowHead.move(to: tip)
        arrowHead.addLine(to: wing1)
        arrowHead.addLine(to: wing2)
        arrowHead.closeSubpath()
        ctx.setFillColor(color)
        ctx.addPath(arrowHead)
        ctx.fillPath()
    }

    private static func makeStarPath(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let rx = max(2, rect.width * 0.5)
        let ry = max(2, rect.height * 0.5)
        let innerRatio: CGFloat = 0.40
        for i in 0..<10 {
            let angle = -CGFloat.pi / 2.0 + CGFloat(i) * (.pi / 5.0)
            let rScale = (i % 2 == 0) ? 1.0 : innerRatio
            let pt = CGPoint(
                x: center.x + cos(angle) * rx * rScale,
                y: center.y + sin(angle) * ry * rScale
            )
            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        path.closeSubpath()
        return path
    }
}
