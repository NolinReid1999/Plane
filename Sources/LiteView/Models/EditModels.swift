import AppKit
import CoreGraphics
import CoreImage
import Foundation

/// 窗口整体背景材质（遵循 Apple 原生设计语言的「液态玻璃」与「纯色」）
enum WindowBackgroundStyle: String, CaseIterable, Identifiable {
    case liquidGlass = "液态玻璃"
    case solidColor = "纯色"

    init(fromStored stored: String) {
        if stored == "纯色" {
            self = .solidColor
        } else {
            self = .liquidGlass
        }
    }

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .liquidGlass: return "drop.halffull"
        case .solidColor: return "circle.lefthalf.filled"
        }
    }
}

/// 底部文件夹预览栏的两种视觉风格（可在设置中切换）
enum FilmstripStyle: String, CaseIterable, Identifiable {
    case applePhotos = "Mac / iPhone 风格"
    case windowsPhotos = "Windows 风格"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .applePhotos: return "rectangle.compress.vertical"
        case .windowsPhotos: return "squares.below.rectangle"
        }
    }
}

/// 鼠标滚轮在图片上的默认行为（可在设置中切换）
enum CanvasScrollBehavior: String, CaseIterable, Identifiable {
    case zoom = "缩放图片"
    case switchImage = "切换图片"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .zoom: return "plus.magnifyingglass"
        case .switchImage: return "photo.stack"
        }
    }
}

/// 网格视图中的显示形状
enum GalleryAspectMode: String, CaseIterable, Identifiable {
    case square = "正方形"
    case originalApple = "原图比例"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .square: return "正方形"
        case .originalApple: return "原图比例"
        }
    }

    var menuTitle: String {
        switch self {
        case .square: return "正方形网格"
        case .originalApple: return "原图比例"
        }
    }

    var iconName: String {
        switch self {
        case .square: return "square.grid.2x2"
        case .originalApple: return "photo.on.rectangle"
        }
    }
}

/// 网格/瀑布流视图排序方式（统一应用于系统「照片」图库及所有文件夹）
enum GallerySortOrder: String, CaseIterable, Identifiable {
    case nameAsc = "名称 (A → Z)"
    case nameDesc = "名称 (Z → A)"
    case dateDesc = "拍摄日期 (最新)"
    case dateAsc = "拍摄日期 (最早)"
    case sizeDesc = "文件大小 (从大到小)"

    var id: String { rawValue }
}

/// 网格视图的纵向排列流向与初始定位方向（统一应用于系统「照片」图库及所有文件夹）
enum GalleryLayoutDirection: String, CaseIterable, Identifiable {
    case topToBottom = "自上而下"
    case bottomToTop = "自下而上"

    var id: String { rawValue }

    var shortLabel: String { rawValue }

    var menuTitle: String {
        switch self {
        case .topToBottom: return "自上而下排列（从顶部开始）"
        case .bottomToTop: return "自下而上排列（从底部开始）"
        }
    }

    var iconName: String {
        switch self {
        case .topToBottom: return "arrow.down.to.line.compact"
        case .bottomToTop: return "arrow.up.to.line.compact"
        }
    }
}

/// 打开图片时的默认缩放模式
enum ImageOpenZoomMode: String, CaseIterable, Identifiable {
    case fitToWindow = "适应窗口"
    case fitFillSmallToo = "铺满窗口"
    case actualSize = "实际像素 (1:1)"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .fitToWindow: return "arrow.up.left.and.arrow.down.right"
        case .fitFillSmallToo: return "arrow.up.backward.and.arrow.down.forward.square"
        case .actualSize: return "1.magnifyingglass"
        }
    }
}

/// 「真实尺寸 / 1:1」的计算基准
enum ActualSizeScaleBasis: String, CaseIterable, Identifiable {
    case physicalPixel = "物理像素 1:1"
    case logicalPoint = "逻辑点 1px=1pt"

    var id: String { rawValue }
}

/// 视频截取当前画面后的处理方式
enum VideoFrameCaptureAction: String, CaseIterable, Identifiable {
    case openInEditor = "在 Plane 中打开编辑"
    case saveAndQuickAccess = "保存文件并弹出快览悬浮窗"

    var id: String { rawValue }
}

/// 左侧边栏当前激活的视图来源
enum SidebarSelection: Equatable {
    case favorites
    case photosLibrary
    case captureHistory
    case currentFolder
    case folder(URL)
}

/// 截屏历史记录筛选类别（全部、截屏、录屏）
enum CaptureHistoryFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case screenshot = "截屏"
    case recording = "录屏"

    var id: String { rawValue }
    var title: String { rawValue }

    var iconName: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .screenshot: return "camera.viewfinder"
        case .recording: return "video"
        }
    }
}

enum MediaKind: String, Equatable {
    case image
    case video
}

/// 单张图片或视频条目（包含顶部详情展开卡与瀑布流排序所需的完整元数据）
struct PhotoEntry: Identifiable, Equatable {
    let id: String
    let url: URL?
    let phAssetLocalIdentifier: String?
    let mediaKind: MediaKind
    let isLivePhoto: Bool
    let durationSeconds: Double?
    let isMetadataLoaded: Bool
    let title: String
    let dateString: String
    let captureDate: Date
    let fileSizeBytes: Int64
    let formatBadge: String
    let dimensionsString: String
    let fileSizeString: String
    let cameraModelString: String
    let lensAndExposureString: String
    let colorSpaceString: String
    let locationOrPathString: String
    let aspectRatio: CGFloat
    let demoPalette: [NSColor]?

    init(
        id: String,
        url: URL?,
        phAssetLocalIdentifier: String?,
        mediaKind: MediaKind = .image,
        isLivePhoto: Bool = false,
        durationSeconds: Double? = nil,
        isMetadataLoaded: Bool = true,
        title: String,
        dateString: String,
        captureDate: Date,
        fileSizeBytes: Int64,
        formatBadge: String,
        dimensionsString: String,
        fileSizeString: String,
        cameraModelString: String,
        lensAndExposureString: String,
        colorSpaceString: String,
        locationOrPathString: String,
        aspectRatio: CGFloat,
        demoPalette: [NSColor]?
    ) {
        self.id = id
        self.url = url
        self.phAssetLocalIdentifier = phAssetLocalIdentifier
        self.mediaKind = mediaKind
        self.isLivePhoto = isLivePhoto
        self.durationSeconds = durationSeconds
        self.isMetadataLoaded = isMetadataLoaded
        self.title = title
        self.dateString = dateString
        self.captureDate = captureDate
        self.fileSizeBytes = fileSizeBytes
        self.formatBadge = formatBadge
        self.dimensionsString = dimensionsString
        self.fileSizeString = fileSizeString
        self.cameraModelString = cameraModelString
        self.lensAndExposureString = lensAndExposureString
        self.colorSpaceString = colorSpaceString
        self.locationOrPathString = locationOrPathString
        self.aspectRatio = aspectRatio
        self.demoPalette = demoPalette
    }

    var durationString: String {
        guard let dur = durationSeconds, dur.isFinite, dur > 0 else { return "" }
        let total = Int(round(dur))
        let mins = total / 60
        let secs = total % 60
        let hours = mins / 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins % 60, secs)
        }
        return String(format: "%d:%02d", mins, secs)
    }

    static func == (lhs: PhotoEntry, rhs: PhotoEntry) -> Bool {
        lhs.id == rhs.id &&
        lhs.title == rhs.title &&
        lhs.url == rhs.url &&
        lhs.isMetadataLoaded == rhs.isMetadataLoaded &&
        lhs.dimensionsString == rhs.dimensionsString
    }

    func renamed(toTitle newTitle: String) -> PhotoEntry {
        PhotoEntry(
            id: id,
            url: url,
            phAssetLocalIdentifier: phAssetLocalIdentifier,
            mediaKind: mediaKind,
            isLivePhoto: isLivePhoto,
            durationSeconds: durationSeconds,
            isMetadataLoaded: isMetadataLoaded,
            title: newTitle,
            dateString: dateString,
            captureDate: captureDate,
            fileSizeBytes: fileSizeBytes,
            formatBadge: formatBadge,
            dimensionsString: dimensionsString,
            fileSizeString: fileSizeString,
            cameraModelString: cameraModelString,
            lensAndExposureString: lensAndExposureString,
            colorSpaceString: colorSpaceString,
            locationOrPathString: locationOrPathString,
            aspectRatio: aspectRatio,
            demoPalette: demoPalette
        )
    }

    func renamed(to newURL: URL) -> PhotoEntry {
        PhotoEntry(
            id: newURL.standardizedFileURL.path,
            url: newURL.standardizedFileURL,
            phAssetLocalIdentifier: phAssetLocalIdentifier,
            mediaKind: mediaKind,
            isLivePhoto: isLivePhoto,
            durationSeconds: durationSeconds,
            isMetadataLoaded: isMetadataLoaded,
            title: newURL.lastPathComponent,
            dateString: dateString,
            captureDate: captureDate,
            fileSizeBytes: fileSizeBytes,
            formatBadge: newURL.pathExtension.uppercased().isEmpty ? formatBadge : newURL.pathExtension.uppercased(),
            dimensionsString: dimensionsString,
            fileSizeString: fileSizeString,
            cameraModelString: cameraModelString,
            lensAndExposureString: lensAndExposureString,
            colorSpaceString: colorSpaceString,
            locationOrPathString: newURL.deletingLastPathComponent().path,
            aspectRatio: aspectRatio,
            demoPalette: demoPalette
        )
    }
}

/// 橡皮擦类型（擦除像素 / 擦除整条笔画）
enum EraserMode: String, CaseIterable, Identifiable {
    case pixel = "擦除像素"
    case stroke = "擦除笔画"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .pixel: return "eraser"
        case .stroke: return "eraser.line.dashed"
        }
    }
}

/// 标注模式下的可用工具
enum WatermarkStyle: String, CaseIterable, Identifiable, Equatable, Sendable {
    case single = "单个"
    case diagonal = "对角线"
    case tiled = "平铺"

    var id: String { rawValue }
}

enum AnnotationTool: String, CaseIterable, Identifiable {
    case select
    case arrow
    case doubleArrow
    case line
    case curve
    case triangle
    case rectangle
    case circle
    case ellipse
    case star
    case watermark
    case spotlight
    case text
    case stepNumber
    case insertImage
    case pencil
    case pen
    case eraser
    case mosaic
    case crop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: return "选择与移动"
        case .arrow: return "单箭头"
        case .doubleArrow: return "双箭头"
        case .line: return "直线"
        case .curve: return "曲线"
        case .triangle: return "三角形"
        case .rectangle: return "方形"
        case .circle: return "圆形"
        case .ellipse: return "椭圆形"
        case .star: return "五角星形"
        case .watermark: return "水印"
        case .spotlight: return "聚光灯"
        case .text: return "文字批注"
        case .stepNumber: return "添加序号"
        case .insertImage: return "插入图片"
        case .pencil: return "铅笔"
        case .pen: return "圆珠笔"
        case .eraser: return "橡皮"
        case .mosaic: return "马赛克"
        case .crop: return "裁剪与旋转"
        }
    }

    var iconName: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .doubleArrow: return "arrow.up.left.and.arrow.down.right"
        case .line: return "line.diagonal"
        case .curve: return "point.topleft.down.curvedto.point.bottomright.up"
        case .triangle: return "triangle"
        case .rectangle: return "rectangle"
        case .circle: return "circle"
        case .ellipse: return "oval"
        case .star: return "star"
        case .watermark: return "seal"
        case .spotlight: return "camera.metering.spot"
        case .text: return "character.textbox"
        case .stepNumber: return "1.circle"
        case .insertImage: return "photo.badge.plus"
        case .pencil: return "pencil"
        case .pen: return "pencil.tip"
        case .eraser: return "eraser"
        case .mosaic: return "checkerboard.rectangle"
        case .crop: return "crop.rotate"
        }
    }

    var isLineGroupTool: Bool {
        switch self {
        case .arrow, .doubleArrow, .line, .curve:
            return true
        default:
            return false
        }
    }

    var isShapeGroupTool: Bool {
        switch self {
        case .triangle, .rectangle, .circle, .ellipse, .star:
            return true
        default:
            return false
        }
    }

    var isBrushGroupTool: Bool {
        switch self {
        case .pencil, .pen, .eraser:
            return true
        default:
            return false
        }
    }
}

/// 裁剪比例预设
enum CropAspectPreset: String, CaseIterable, Identifiable {
    case free = "自由"
    case square = "1:1"
    case ratio4x3 = "4:3"
    case ratio16x9 = "16:9"
    case ratio3x2 = "3:2"

    var id: String { rawValue }

    var ratio: CGFloat? {
        switch self {
        case .free: return nil
        case .square: return 1.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio16x9: return 16.0 / 9.0
        case .ratio3x2: return 3.0 / 2.0
        }
    }
}

/// 线条样式
enum AnnotationLineStyle: String, CaseIterable, Identifiable {
    case solid
    case dashed
    case dotted
    case dashDot

    var id: String { rawValue }

    var title: String {
        switch self {
        case .solid: return "实线"
        case .dashed: return "虚线"
        case .dotted: return "点线"
        case .dashDot: return "点划线"
        }
    }

    func dashLengths(lineWidth: CGFloat) -> [CGFloat] {
        let lw = max(1.5, lineWidth)
        switch self {
        case .solid: return []
        case .dashed: return [lw * 3.2, lw * 2.2]
        case .dotted: return [lw * 0.4, lw * 2.1]
        case .dashDot: return [lw * 4.0, lw * 1.8, lw * 0.6, lw * 1.8]
        }
    }
}

/// 马赛克类型
enum MosaicStyle: String, CaseIterable, Identifiable {
    case pixellate
    case gaussianBlur
    case hexagonal
    case crystallize

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pixellate: return "像素格"
        case .gaussianBlur: return "高斯模糊"
        case .hexagonal: return "蜂窝晶体"
        case .crystallize: return "晶格化"
        }
    }

    var iconName: String {
        switch self {
        case .pixellate: return "square.grid.3x3.fill"
        case .gaussianBlur: return "drop.halffull"
        case .hexagonal: return "hexagon"
        case .crystallize: return "circle.hexagongrid"
        }
    }
}

/// 可比较的 RGBA 颜色值，用于非破坏性标注模型
struct RGBAColor: Equatable {
    var red: CGFloat
    var green: CGFloat
    var blue: CGFloat
    var alpha: CGFloat = 1.0

    var cgColor: CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    func cgColor(withOpacity opacity: CGFloat) -> CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha * opacity)
    }

    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    func nsColor(withOpacity opacity: CGFloat) -> NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha * opacity)
    }

    init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(nsColor: NSColor) {
        let converted = nsColor.usingColorSpace(.sRGB) ?? nsColor
        self.red = converted.redComponent
        self.green = converted.greenComponent
        self.blue = converted.blueComponent
        self.alpha = converted.alphaComponent
    }

    init(hue: CGFloat, saturation: CGFloat, brightness: CGFloat, alpha: CGFloat = 1.0) {
        let ns = NSColor(calibratedHue: hue, saturation: saturation, brightness: brightness, alpha: alpha)
        self.init(nsColor: ns)
    }

    func isApproximatelyEqual(to other: RGBAColor, tolerance: CGFloat = 0.02) -> Bool {
        abs(red - other.red) <= tolerance &&
        abs(green - other.green) <= tolerance &&
        abs(blue - other.blue) <= tolerance &&
        abs(alpha - other.alpha) <= tolerance
    }

    static let defaultBlue = RGBAColor(red: 0.0, green: 0.48, blue: 1.0)

    /// 5 个常用颜色（含默认蓝色）
    static let commonFivePresets: [(name: String, color: RGBAColor)] = [
        ("蓝色", defaultBlue),
        ("红色", RGBAColor(red: 1.0, green: 0.23, blue: 0.19)),
        ("黄色", RGBAColor(red: 1.0, green: 0.80, blue: 0.0)),
        ("绿色", RGBAColor(red: 0.20, green: 0.78, blue: 0.35)),
        ("黑色", RGBAColor(red: 0.11, green: 0.11, blue: 0.12))
    ]

    /// macOS 原生标记颜色弹窗顶部 10 个常用色块
    static let nativeQuickStripPresets: [(name: String, color: RGBAColor)] = [
        ("红色", RGBAColor(red: 1.0, green: 0.23, blue: 0.19)),
        ("橙色", RGBAColor(red: 1.0, green: 0.58, blue: 0.0)),
        ("黄色", RGBAColor(red: 1.0, green: 0.80, blue: 0.0)),
        ("绿色", RGBAColor(red: 0.30, green: 0.85, blue: 0.39)),
        ("青色", RGBAColor(red: 0.20, green: 0.82, blue: 0.90)),
        ("蓝色", defaultBlue),
        ("洋红", RGBAColor(red: 0.98, green: 0.28, blue: 0.96)),
        ("紫色", RGBAColor(red: 0.62, green: 0.32, blue: 0.82)),
        ("白色", RGBAColor(red: 1.0, green: 1.0, blue: 1.0)),
        ("黑色", RGBAColor(red: 0.0, green: 0.0, blue: 0.0))
    ]

    /// macOS 原生色板 10 行 × 12 列矩阵（第 0 行为白到黑灰度，第 1~9 行为深色到柔和浅色调色矩阵）
    static let nativeColorMatrixRows: [[RGBAColor]] = {
        var rows: [[RGBAColor]] = []
        // Row 0: 12 级灰度（纯白 -> 纯黑）
        let grays = (0..<12).map { col -> RGBAColor in
            let lum = 1.0 - CGFloat(col) / 11.0
            return RGBAColor(red: lum, green: lum, blue: lum)
        }
        rows.append(grays)

        // 12 列色相：青 -> 蓝 -> 靛 -> 紫 -> 洋红 ->  crimson/红 -> 橙红 -> 橙 -> 金黄 -> 黄 -> 黄绿 -> 绿（与 macOS 原生色卡排布一致）
        let columnHues: [CGFloat] = [
            0.535, 0.595, 0.665, 0.755, 0.855, 0.965,
            0.025, 0.075, 0.115, 0.158, 0.235, 0.345
        ]
        // 9 行从深沉饱和色过渡到高明度马卡龙浅色
        let rowToneStops: [(sat: CGFloat, bri: CGFloat)] = [
            (0.95, 0.30),
            (0.96, 0.44),
            (0.97, 0.58),
            (0.98, 0.74),
            (0.96, 0.92),
            (0.76, 0.96),
            (0.56, 0.97),
            (0.38, 0.98),
            (0.20, 0.99)
        ]
        for tone in rowToneStops {
            rows.append(columnHues.map { h in
                RGBAColor(hue: h, saturation: tone.sat, brightness: tone.bri)
            })
        }
        return rows
    }()

    /// 悬停展开更多颜色面板（兼容旧引用）
    static let extendedPresets: [(name: String, color: RGBAColor)] = [
        ("深蓝", RGBAColor(red: 0.05, green: 0.28, blue: 0.78)),
        ("天蓝", RGBAColor(red: 0.20, green: 0.68, blue: 1.0)),
        ("青色", RGBAColor(red: 0.19, green: 0.69, blue: 0.78)),
        ("薄荷绿", RGBAColor(red: 0.0, green: 0.78, blue: 0.74)),
        ("橙色", RGBAColor(red: 1.0, green: 0.58, blue: 0.0)),
        ("珊瑚粉", RGBAColor(red: 1.0, green: 0.41, blue: 0.38)),
        ("洋红", RGBAColor(red: 1.0, green: 0.18, blue: 0.33)),
        ("紫色", RGBAColor(red: 0.69, green: 0.32, blue: 0.87)),
        ("靛蓝", RGBAColor(red: 0.35, green: 0.34, blue: 0.84)),
        ("棕色", RGBAColor(red: 0.64, green: 0.52, blue: 0.37)),
        ("白色", RGBAColor(red: 1.0, green: 1.0, blue: 1.0)),
        ("浅灰", RGBAColor(red: 0.68, green: 0.68, blue: 0.70))
    ]

    static let presets = commonFivePresets
}

/// 文本上下角标样式
enum TextScriptStyle: Int, Equatable, Hashable {
    case normal = 0
    case superscript = 1
    case subscriptText = -1
}

/// 局部分段文本样式（支持选中部分文字进行粗体、斜体、下划线、删除线、上标、下标设置）
struct TextStyleSpan: Equatable {
    var location: Int
    var length: Int
    var isBold: Bool = false
    var isItalic: Bool = false
    var isUnderline: Bool = false
    var isStrikethrough: Bool = false
    var script: TextScriptStyle = .normal

    var range: NSRange {
        NSRange(location: location, length: length)
    }

    init(
        location: Int,
        length: Int,
        isBold: Bool = false,
        isItalic: Bool = false,
        isUnderline: Bool = false,
        isStrikethrough: Bool = false,
        script: TextScriptStyle = .normal
    ) {
        self.location = location
        self.length = length
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderline = isUnderline
        self.isStrikethrough = isStrikethrough
        self.script = script
    }
}

struct OverlayImageWrapper: Equatable {
    let id: UUID
    let cgImage: CGImage

    init(id: UUID = UUID(), cgImage: CGImage) {
        self.id = id
        self.cgImage = cgImage
    }

    static func == (lhs: OverlayImageWrapper, rhs: OverlayImageWrapper) -> Bool {
        lhs.id == rhs.id
    }
}

/// 序号标注常用视觉样式（4种，默认空心圆序号）
enum StepNumberStyle: String, CaseIterable, Identifiable {
    case outlinedCircle
    case filledCircle
    case outlinedRoundedSquare
    case roman

    var id: String { rawValue }

    var title: String {
        switch self {
        case .outlinedCircle: return "空心圆序号"
        case .filledCircle: return "实心圆序号"
        case .outlinedRoundedSquare: return "方形空心序号"
        case .roman: return "罗马数字序号"
        }
    }

    func formattedText(for number: Int) -> String {
        AnnotationItem.formatStepNumber(number, style: self)
    }
}

/// 标注内容类型（坐标全部采用当前画布图像 [0, 1] × [0, 1] 归一化左上角坐标系）
enum AnnotationKind: Equatable {
    case freehand(points: [CGPoint])
    case pencil(points: [CGPoint])
    case arrow(start: CGPoint, end: CGPoint)
    case doubleArrow(start: CGPoint, end: CGPoint)
    case line(start: CGPoint, end: CGPoint)
    case curve(start: CGPoint, control: CGPoint, end: CGPoint)
    case triangle(rect: CGRect, filled: Bool)
    case rectangle(rect: CGRect, filled: Bool)
    case ellipse(rect: CGRect, filled: Bool)
    case star(rect: CGRect, filled: Bool)
    case watermark(
        rect: CGRect,
        text: String,
        style: WatermarkStyle,
        fontName: String,
        sizeRatio: CGFloat,
        rotationDegrees: Double,
        density: CGFloat = 1.0
    )
    case spotlight(rect: CGRect, darkness: CGFloat, cornerRadiusRatio: CGFloat)
    case text(origin: CGPoint, text: String, fontName: String, fontSize: CGFloat, isBold: Bool, isItalic: Bool, spans: [TextStyleSpan] = [])
    case stepNumber(center: CGPoint, number: Int, style: StepNumberStyle, fontName: String, sizeRatio: CGFloat)
    case imageOverlay(rect: CGRect, image: OverlayImageWrapper)
    case mosaic(points: [CGPoint], rect: CGRect?, pixelScaleRatio: CGFloat, style: MosaicStyle)
    case eraserPixel(points: [CGPoint])
}

struct AnnotationItem: Identifiable, Equatable {
    var id: UUID = UUID()
    var kind: AnnotationKind
    var color: RGBAColor
    /// 线宽占图片短边的比例（确保不同分辨率图片下视觉粗细一致）
    var lineWidthRatio: CGFloat = 0.0055
    var lineStyle: AnnotationLineStyle = .solid
    var opacity: CGFloat = 1.0
    /// 旋转角度（度，围绕自身外接框中心顺时针旋转，适用于图形及贴图）
    var rotationDegrees: Double = 0.0
    /// 矩形圆角比例（0.0...0.5，相对于矩形短边）
    var cornerRadiusRatio: CGFloat = 0.0

    init(
        id: UUID = UUID(),
        kind: AnnotationKind,
        color: RGBAColor,
        lineWidthRatio: CGFloat = 0.0055,
        lineStyle: AnnotationLineStyle = .solid,
        opacity: CGFloat = 1.0,
        rotationDegrees: Double = 0.0,
        cornerRadiusRatio: CGFloat = 0.0
    ) {
        self.id = id
        if case .watermark(let rect, let text, .single, let fontName, let sizeRatio, let wmRot, let density) = kind,
           abs(wmRot) > 0.0001 {
            self.kind = .watermark(
                rect: rect,
                text: text,
                style: .single,
                fontName: fontName,
                sizeRatio: sizeRatio,
                rotationDegrees: 0.0,
                density: density
            )
            self.rotationDegrees = rotationDegrees + wmRot
        } else {
            self.kind = kind
            self.rotationDegrees = rotationDegrees
        }
        self.color = color
        self.lineWidthRatio = lineWidthRatio
        self.lineStyle = lineStyle
        self.opacity = opacity
        self.cornerRadiusRatio = cornerRadiusRatio
    }

    /// 单个水印统一以 `rotationDegrees` 为主（同时兼容旧项或样式切换后残余在 `kind` 内的角度）
    var effectiveShapeRotationDegrees: Double {
        if case .watermark(_, _, .single, _, _, let wmRot, _) = kind {
            return rotationDegrees + wmRot
        }
        return rotationDegrees
    }

    /// 画笔笔迹与马赛克不显示悬停范围框与删除按钮；画笔仅支持擦除/撤销，马赛克仅支持撤销
    var supportsHoverBoxAndDelete: Bool {
        switch kind {
        case .freehand, .pencil, .mosaic, .eraserPixel:
            return false
        case .arrow, .doubleArrow, .line, .curve, .triangle, .rectangle, .ellipse, .star, .watermark, .spotlight, .text, .stepNumber, .imageOverlay:
            return true
        }
    }

    /// 线条类（单箭头、双箭头、直线、曲线）支持在高级编辑下拖动首尾高亮点
    var isLineEndpointEditable: Bool {
        switch kind {
        case .arrow, .doubleArrow, .line, .curve:
            return true
        default:
            return false
        }
    }

    /// 图形与贴图类（支持旋转与多方向尺寸拖拽）
    var isResizableRotatableShape: Bool {
        switch kind {
        case .triangle, .rectangle, .ellipse, .star, .spotlight, .imageOverlay:
            return true
        case .watermark(_, _, let style, _, _, _, _):
            return style == .single
        default:
            return false
        }
    }

    var isSpotlight: Bool {
        if case .spotlight = kind { return true }
        return false
    }

    var watermarkAttributes: (rect: CGRect, text: String, style: WatermarkStyle, fontName: String, sizeRatio: CGFloat, rotationDegrees: Double, density: CGFloat)? {
        if case .watermark(let rect, let text, let style, let fontName, let sizeRatio, let rotationDegrees, let density) = kind {
            return (rect, text, style, fontName, sizeRatio, rotationDegrees, density)
        }
        return nil
    }

    var spotlightAttributes: (rect: CGRect, darkness: CGFloat, cornerRadiusRatio: CGFloat)? {
        if case .spotlight(let rect, let darkness, let cornerRadiusRatio) = kind {
            return (rect, darkness, cornerRadiusRatio)
        }
        return nil
    }

    var isStepNumber: Bool {
        if case .stepNumber = kind { return true }
        return false
    }

    var stepNumberAttributes: (center: CGPoint, number: Int, style: StepNumberStyle, fontName: String, sizeRatio: CGFloat)? {
        if case .stepNumber(let center, let number, let style, let fontName, let sizeRatio) = kind {
            return (center, number, style, fontName, sizeRatio)
        }
        return nil
    }

    /// 将任意视图/规范化像素点绕矩形中心逆向旋转 `-rotationDegrees`，以便检测旋转后的图形碰撞
    static func unrotateNormalizedPoint(
        _ p: CGPoint,
        around center: CGPoint,
        degrees: Double,
        imageAspect: CGFloat
    ) -> CGPoint {
        guard abs(degrees) > 0.01, imageAspect > 0.001 else { return p }
        let rad = -CGFloat(degrees * .pi / 180.0)
        let dx = (p.x - center.x) * imageAspect
        let dy = p.y - center.y
        let cosA = cos(rad)
        let sinA = sin(rad)
        let rx = dx * cosA - dy * sinA
        let ry = dx * sinA + dy * cosA
        return CGPoint(x: center.x + rx / imageAspect, y: center.y + ry)
    }

    /// 仅画笔笔迹允许被橡皮擦除；直线、箭头、图形、文本、贴图、马赛克均不受橡皮影响
    var isErasableBrushStroke: Bool {
        switch kind {
        case .freehand, .pencil:
            return true
        default:
            return false
        }
    }

    /// 独立可擦除笔迹图层元素（画笔笔迹与像素橡皮擦），与其他矢量/文字/马赛克隔离
    var participatesInInkLayer: Bool {
        switch kind {
        case .freehand, .pencil, .eraserPixel:
            return true
        default:
            return false
        }
    }

    var isImageOverlay: Bool {
        if case .imageOverlay = kind { return true }
        return false
    }

    var imageOverlayRect: CGRect? {
        if case .imageOverlay(let rect, _) = kind { return rect }
        return nil
    }

    var isShapeFilled: Bool? {
        switch kind {
        case .triangle(_, let filled), .rectangle(_, let filled), .ellipse(_, let filled), .star(_, let filled):
            return filled
        default:
            return nil
        }
    }

    var textAttributes: (origin: CGPoint, text: String, fontName: String, fontSize: CGFloat, isBold: Bool, isItalic: Bool, spans: [TextStyleSpan])? {
        if case .text(let origin, let text, let fontName, let fontSize, let isBold, let isItalic, let spans) = kind {
            return (origin, text, fontName, fontSize, isBold, isItalic, spans)
        }
        return nil
    }

    /// 获取二次贝塞尔曲线在参数 t = 0.5 处的中点（用于弯折控制手柄）
    func curveMidpointNormalized() -> CGPoint? {
        guard case .curve(let start, let control, let end) = kind else { return nil }
        return CGPoint(
            x: 0.25 * start.x + 0.5 * control.x + 0.25 * end.x,
            y: 0.25 * start.y + 0.5 * control.y + 0.25 * end.y
        )
    }

    static func formatStepNumber(_ number: Int, style: StepNumberStyle) -> String {
        switch style {
        case .outlinedCircle, .filledCircle, .outlinedRoundedSquare:
            return "\(number)"
        case .roman:
            return formatRomanNumeral(number)
        }
    }

    static func formatRomanNumeral(_ number: Int) -> String {
        if number <= 0 { return "0" }
        let unicodeOneToTwelve = ["Ⅰ", "Ⅱ", "Ⅲ", "Ⅳ", "Ⅴ", "Ⅵ", "Ⅶ", "Ⅷ", "Ⅸ", "Ⅹ", "Ⅺ", "Ⅻ"]
        if number <= unicodeOneToTwelve.count {
            return unicodeOneToTwelve[number - 1]
        }
        guard number <= 3999 else { return "\(number)" }
        let table: [(Int, String)] = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"),
            (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
            (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
        ]
        var remaining = number
        var out = ""
        for (value, symbol) in table {
            while remaining >= value {
                out += symbol
                remaining -= value
            }
        }
        return out
    }

    static func stepNumberExtentMultipliers(number: Int, style: StepNumberStyle) -> (w: CGFloat, h: CGFloat) {
        let label = formatStepNumber(number, style: style)
        switch style {
        case .roman:
            return (max(0.85, CGFloat(label.count) * 0.52), 0.90)
        case .outlinedCircle, .filledCircle, .outlinedRoundedSquare:
            if label.count >= 3 {
                return (1.0 + CGFloat(min(4, label.count - 2)) * 0.34, 1.0)
            }
            return (1.0, 1.0)
        }
    }

    /// 根据曲线期望中点 P_mid 反推二次贝塞尔控制点：control = 2 * P_mid - 0.5 * (start + end)
    static func curveControlPoint(start: CGPoint, end: CGPoint, desiredMidpoint: CGPoint) -> CGPoint {
        CGPoint(
            x: 2.0 * desiredMidpoint.x - 0.5 * (start.x + end.x),
            y: 2.0 * desiredMidpoint.y - 0.5 * (start.y + end.y)
        )
    }

    /// 判断归一化点是否命中该标注（用于悬停显示边框、移动与删除；支持旋转后的图形）
    func hitTest(normalizedPoint p: CGPoint, tolerance: CGFloat = 0.025, imageAspect: CGFloat = 1.0) -> Bool {
        switch kind {
        case .freehand(let points), .pencil(let points):
            guard !points.isEmpty else { return false }
            if points.count == 1 {
                return hypot(points[0].x - p.x, points[0].y - p.y) <= tolerance
            }
            for i in 1..<points.count {
                if Self.distanceFromPoint(p, toSegmentFrom: points[i - 1], to: points[i]) <= tolerance {
                    return true
                }
            }
            return false
        case .arrow(let start, let end), .doubleArrow(let start, let end), .line(let start, let end):
            return Self.distanceFromPoint(p, toSegmentFrom: start, to: end) <= tolerance
        case .curve(let start, let control, let end):
            // 采样二次贝塞尔曲线判断是否命中
            for i in 0...24 {
                let t = CGFloat(i) / 24.0
                let mt = 1.0 - t
                let bx = mt * mt * start.x + 2 * mt * t * control.x + t * t * end.x
                let by = mt * mt * start.y + 2 * mt * t * control.y + t * t * end.y
                if hypot(bx - p.x, by - p.y) <= tolerance { return true }
            }
            return false
        case .triangle(let rect, _), .rectangle(let rect, _), .ellipse(let rect, _), .star(let rect, _):
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let localP = Self.unrotateNormalizedPoint(p, around: center, degrees: rotationDegrees, imageAspect: imageAspect)
            let expanded = rect.insetBy(dx: -tolerance, dy: -tolerance)
            return expanded.contains(localP)
        case .spotlight(let rect, _, _):
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let localP = Self.unrotateNormalizedPoint(p, around: center, degrees: rotationDegrees, imageAspect: imageAspect)
            return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(localP)
        case .watermark(let rect, _, let style, _, _, _, _):
            if style == .single {
                let center = CGPoint(x: rect.midX, y: rect.midY)
                let localP = Self.unrotateNormalizedPoint(p, around: center, degrees: effectiveShapeRotationDegrees, imageAspect: imageAspect)
                return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(localP)
            }
            return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        case .text:
            let box = boundingBoxNormalized().insetBy(dx: -tolerance, dy: -tolerance)
            return box.contains(p)
        case .stepNumber(let center, let number, let style, _, let sizeRatio):
            let aspect = max(0.1, imageAspect)
            let mult = Self.stepNumberExtentMultipliers(number: number, style: style)
            let halfH = (aspect >= 1.0 ? sizeRatio : sizeRatio * aspect) * mult.h
            let halfW = (aspect >= 1.0 ? sizeRatio / aspect : sizeRatio) * mult.w
            let hitHalfW = max(0.018, halfW)
            let hitHalfH = max(0.018, halfH)
            return abs(p.x - center.x) <= hitHalfW + tolerance * 0.5 && abs(p.y - center.y) <= hitHalfH + tolerance * 0.5
        case .imageOverlay(let rect, _):
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let localP = Self.unrotateNormalizedPoint(p, around: center, degrees: rotationDegrees, imageAspect: imageAspect)
            return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(localP)
        case .mosaic(let points, let rect, _, _):
            if let r = rect, r.insetBy(dx: -tolerance, dy: -tolerance).contains(p) {
                return true
            }
            if points.count >= 2 {
                for i in 1..<points.count {
                    if Self.distanceFromPoint(p, toSegmentFrom: points[i - 1], to: points[i]) <= tolerance * 1.4 {
                        return true
                    }
                }
            }
            return points.contains { hypot($0.x - p.x, $0.y - p.y) <= tolerance * 1.4 }
        case .eraserPixel:
            return false
        }
    }

    func translated(by delta: CGSize) -> AnnotationItem {
        var copy = self
        switch kind {
        case .freehand(let points):
            copy.kind = .freehand(points: points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) })
        case .pencil(let points):
            copy.kind = .pencil(points: points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) })
        case .arrow(let start, let end):
            copy.kind = .arrow(
                start: CGPoint(x: start.x + delta.width, y: start.y + delta.height),
                end: CGPoint(x: end.x + delta.width, y: end.y + delta.height)
            )
        case .doubleArrow(let start, let end):
            copy.kind = .doubleArrow(
                start: CGPoint(x: start.x + delta.width, y: start.y + delta.height),
                end: CGPoint(x: end.x + delta.width, y: end.y + delta.height)
            )
        case .line(let start, let end):
            copy.kind = .line(
                start: CGPoint(x: start.x + delta.width, y: start.y + delta.height),
                end: CGPoint(x: end.x + delta.width, y: end.y + delta.height)
            )
        case .curve(let start, let control, let end):
            copy.kind = .curve(
                start: CGPoint(x: start.x + delta.width, y: start.y + delta.height),
                control: CGPoint(x: control.x + delta.width, y: control.y + delta.height),
                end: CGPoint(x: end.x + delta.width, y: end.y + delta.height)
            )
        case .triangle(let rect, let filled):
            copy.kind = .triangle(rect: rect.offsetBy(dx: delta.width, dy: delta.height), filled: filled)
        case .rectangle(let rect, let filled):
            copy.kind = .rectangle(rect: rect.offsetBy(dx: delta.width, dy: delta.height), filled: filled)
        case .ellipse(let rect, let filled):
            copy.kind = .ellipse(rect: rect.offsetBy(dx: delta.width, dy: delta.height), filled: filled)
        case .star(let rect, let filled):
            copy.kind = .star(rect: rect.offsetBy(dx: delta.width, dy: delta.height), filled: filled)
        case .watermark(let rect, let text, let style, let fontName, let sizeRatio, let rot, let density):
            let moved = style == .single ? rect.offsetBy(dx: delta.width, dy: delta.height) : rect
            copy.kind = .watermark(rect: moved, text: text, style: style, fontName: fontName, sizeRatio: sizeRatio, rotationDegrees: rot, density: density)
        case .spotlight(let rect, let darkness, let cornerRadiusRatio):
            copy.kind = .spotlight(rect: rect.offsetBy(dx: delta.width, dy: delta.height), darkness: darkness, cornerRadiusRatio: cornerRadiusRatio)
        case .text(let origin, let text, let fontName, let fontSize, let isBold, let isItalic, let spans):
            copy.kind = .text(
                origin: CGPoint(x: origin.x + delta.width, y: origin.y + delta.height),
                text: text,
                fontName: fontName,
                fontSize: fontSize,
                isBold: isBold,
                isItalic: isItalic,
                spans: spans
            )
        case .stepNumber(let center, let number, let style, let fontName, let sizeRatio):
            copy.kind = .stepNumber(
                center: CGPoint(x: center.x + delta.width, y: center.y + delta.height),
                number: number,
                style: style,
                fontName: fontName,
                sizeRatio: sizeRatio
            )
        case .imageOverlay(let rect, let image):
            copy.kind = .imageOverlay(rect: rect.offsetBy(dx: delta.width, dy: delta.height), image: image)
        case .mosaic(let points, let rect, let scale, let style):
            copy.kind = .mosaic(
                points: points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) },
                rect: rect?.offsetBy(dx: delta.width, dy: delta.height),
                pixelScaleRatio: scale,
                style: style
            )
        case .eraserPixel(let points):
            copy.kind = .eraserPixel(points: points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) })
        }
        return copy
    }

    func transformed(_ transform: (CGPoint) -> CGPoint, flipRotation: Bool = false, visualScale: CGFloat = 1.0) -> AnnotationItem {
        var copy = self
        if flipRotation && copy.isResizableRotatableShape {
            copy.rotationDegrees = -copy.rotationDegrees
        }
        if abs(visualScale - 1.0) > 0.001 {
            copy.lineWidthRatio = min(0.04, max(0.0015, copy.lineWidthRatio * visualScale))
        }
        switch kind {
        case .freehand(let points):
            copy.kind = .freehand(points: points.map(transform))
        case .pencil(let points):
            copy.kind = .pencil(points: points.map(transform))
        case .arrow(let start, let end):
            copy.kind = .arrow(start: transform(start), end: transform(end))
        case .doubleArrow(let start, let end):
            copy.kind = .doubleArrow(start: transform(start), end: transform(end))
        case .line(let start, let end):
            copy.kind = .line(start: transform(start), end: transform(end))
        case .curve(let start, let control, let end):
            copy.kind = .curve(start: transform(start), control: transform(control), end: transform(end))
        case .triangle(let rect, let filled):
            copy.kind = .triangle(rect: Self.transformRect(rect, transform), filled: filled)
        case .rectangle(let rect, let filled):
            copy.kind = .rectangle(rect: Self.transformRect(rect, transform), filled: filled)
        case .ellipse(let rect, let filled):
            copy.kind = .ellipse(rect: Self.transformRect(rect, transform), filled: filled)
        case .star(let rect, let filled):
            copy.kind = .star(rect: Self.transformRect(rect, transform), filled: filled)
        case .watermark(let rect, let text, let style, let fontName, let sizeRatio, let rot, let density):
            let nextRect = style == .single ? Self.transformRect(rect, transform) : rect
            let nextRot = flipRotation ? -rot : rot
            let nextSizeRatio = abs(visualScale - 1.0) > 0.001
                ? min(0.20, max(0.010, sizeRatio * visualScale))
                : sizeRatio
            copy.kind = .watermark(
                rect: nextRect,
                text: text,
                style: style,
                fontName: fontName,
                sizeRatio: nextSizeRatio,
                rotationDegrees: nextRot,
                density: density
            )
        case .spotlight(let rect, let darkness, let cornerRadiusRatio):
            copy.kind = .spotlight(rect: Self.transformRect(rect, transform), darkness: darkness, cornerRadiusRatio: cornerRadiusRatio)
        case .text(let origin, let text, let fontName, let fontSize, let isBold, let isItalic, let spans):
            let box = boundingBoxNormalized()
            let p0 = transform(.zero)
            let px = transform(CGPoint(x: 1, y: 0))
            let isQuarterTurnRotation = abs(px.y - p0.y) > 0.5
            let safeOrigin: CGPoint
            if flipRotation {
                let flipped = Self.transformRect(box, transform)
                safeOrigin = CGPoint(
                    x: min(max(0.0, flipped.minX), max(0.0, 1.0 - min(box.width, 0.96))),
                    y: min(max(0.0, flipped.minY), max(0.0, 1.0 - min(box.height, 0.96)))
                )
            } else if isQuarterTurnRotation {
                let newCenter = transform(CGPoint(x: box.midX, y: box.midY))
                safeOrigin = CGPoint(
                    x: min(max(0.0, newCenter.x - box.width * 0.5), max(0.0, 1.0 - min(box.width, 0.96))),
                    y: min(max(0.0, newCenter.y - box.height * 0.5), max(0.0, 1.0 - min(box.height, 0.96)))
                )
            } else {
                safeOrigin = transform(origin)
            }
            let scaledFont = min(140, max(9, fontSize * visualScale))
            copy.kind = .text(
                origin: safeOrigin,
                text: text,
                fontName: fontName,
                fontSize: scaledFont,
                isBold: isBold,
                isItalic: isItalic,
                spans: spans
            )
        case .stepNumber(let center, let number, let style, let fontName, let sizeRatio):
            copy.kind = .stepNumber(
                center: transform(center),
                number: number,
                style: style,
                fontName: fontName,
                sizeRatio: min(0.12, max(0.012, sizeRatio * visualScale))
            )
        case .imageOverlay(let rect, let image):
            copy.kind = .imageOverlay(rect: Self.transformRect(rect, transform), image: image)
        case .mosaic(let points, let rect, let scale, let style):
            copy.kind = .mosaic(
                points: points.map(transform),
                rect: rect.map { Self.transformRect($0, transform) },
                pixelScaleRatio: min(0.08, max(0.008, scale * visualScale)),
                style: style
            )
        case .eraserPixel(let points):
            copy.kind = .eraserPixel(points: points.map(transform))
        }
        return copy
    }

    func boundingBoxNormalized() -> CGRect {
        switch kind {
        case .freehand(let points), .pencil(let points):
            return Self.boundingRect(for: points)
        case .arrow(let start, let end), .doubleArrow(let start, let end), .line(let start, let end):
            return Self.boundingRect(for: [start, end])
        case .curve(let start, let control, let end):
            var minX = min(start.x, end.x)
            var maxX = max(start.x, end.x)
            var minY = min(start.y, end.y)
            var maxY = max(start.y, end.y)
            for i in 1..<24 {
                let t = CGFloat(i) / 24.0
                let mt = 1.0 - t
                let bx = mt * mt * start.x + 2 * mt * t * control.x + t * t * end.x
                let by = mt * mt * start.y + 2 * mt * t * control.y + t * t * end.y
                minX = min(minX, bx)
                maxX = max(maxX, bx)
                minY = min(minY, by)
                maxY = max(maxY, by)
            }
            return CGRect(
                x: minX,
                y: minY,
                width: max(0.001, maxX - minX),
                height: max(0.001, maxY - minY)
            )
        case .triangle(let rect, _), .rectangle(let rect, _), .ellipse(let rect, _), .star(let rect, _), .spotlight(let rect, _, _), .watermark(let rect, _, _, _, _, _, _), .imageOverlay(let rect, _):
            return rect
        case .text(let origin, let text, _, let fontSize, _, _, _):
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let maxLineChars = max(2, lines.map { $0.count }.max() ?? 2)
            let ratio = max(0.022, fontSize / 650.0)
            let w = max(0.06, CGFloat(maxLineChars) * ratio * 0.72)
            let h = max(0.035, CGFloat(max(1, lines.count)) * ratio * 1.35)
            return CGRect(x: origin.x, y: origin.y, width: w, height: h)
        case .stepNumber(let center, let number, let style, _, let sizeRatio):
            let mult = Self.stepNumberExtentMultipliers(number: number, style: style)
            let r = max(0.024, sizeRatio)
            let rw = r * mult.w
            let rh = r * mult.h
            return CGRect(x: center.x - rw, y: center.y - rh, width: rw * 2, height: rh * 2)
        case .mosaic(let points, let rect, _, _):
            if let r = rect { return r }
            return Self.boundingRect(for: points)
        case .eraserPixel(let points):
            return Self.boundingRect(for: points)
        }
    }

    static func transformRect(_ rect: CGRect, _ transform: (CGPoint) -> CGPoint) -> CGRect {
        let p1 = transform(CGPoint(x: rect.minX, y: rect.minY))
        let p2 = transform(CGPoint(x: rect.maxX, y: rect.maxY))
        return CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }

    private static func boundingRect(for points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for pt in points.dropFirst() {
            minX = min(minX, pt.x)
            maxX = max(maxX, pt.x)
            minY = min(minY, pt.y)
            maxY = max(maxY, pt.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentFrom a: CGPoint, to b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq < 1e-8 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let proj = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - proj.x, p.y - proj.y)
    }
}

/// 高级编辑右侧功能区顶部主功能标签（标注 / 调整 / 滤镜 / 裁剪 / 规格）
enum AdvancedEditTab: String, CaseIterable, Identifiable {
    case markup = "标注"
    case adjust = "调整"
    case filter = "滤镜"
    case crop = "裁剪"
    case resize = "规格"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .markup: return "pencil.tip.crop.circle"
        case .adjust: return "slider.horizontal.3"
        case .filter: return "camera.filters"
        case .crop: return "crop.rotate"
        case .resize: return "doc.zipper"
        }
    }
}

/// 图片输出格式选项（用于「规格」压缩与导出控制）
enum ImageOutputFormatOption: String, CaseIterable, Identifiable {
    case matchOriginal = "原图"
    case jpeg = "JPEG"
    case png = "PNG"
    case heic = "HEIC"
    case tiff = "TIFF"

    var id: String { rawValue }
}

/// 像素尺寸调整模式
enum ImageResizeMode: String, CaseIterable, Identifiable {
    case original = "原尺寸"
    case percentage = "按比例"
    case longestEdgePreset = "长边预设"
    case custom = "自定义"

    var id: String { rawValue }
}

/// 像素放大 / 重采样算法
enum ImageScaleAlgorithm: String, CaseIterable, Identifiable {
    case lanczos = "标准 Lanczos"
    case superResolution = "超清细节增强"

    var id: String { rawValue }
}

/// 文件压缩方式
enum ImageCompressionMode: String, CaseIterable, Identifiable {
    case quality = "按画质滑块"
    case targetFileSize = "限制目标体积"

    var id: String { rawValue }
}

/// 第 5 标签页「规格」：统一管理图片像素放大/缩小、超分细节增强、格式转换与体积压缩
struct ImageOutputSpec: Equatable {
    var resizeMode: ImageResizeMode = .original
    /// 缩放百分比（0.1 ... 4.0，例如 0.5 = 50%，2.0 = 200% 放大）
    var scalePercentage: Double = 1.0
    /// 常用长边限制预设（例如 3840 / 2560 / 1920 / 1200 / 512）
    var longestEdgeTarget: Int = 1920
    /// 自定义输出像素宽高（0 表示沿用原尺寸计算）
    var customWidth: Int = 0
    var customHeight: Int = 0
    var lockAspectRatio: Bool = true
    var scaleAlgorithm: ImageScaleAlgorithm = .superResolution
    var formatOption: ImageOutputFormatOption = .matchOriginal
    var compressionMode: ImageCompressionMode = .quality
    var hasCustomQuality: Bool = false
    var quality: Double = 0.92
    var targetMaxKilobytes: Int = 500
    var stripMetadata: Bool = false

    var isDefault: Bool {
        resizeMode == .original &&
        formatOption == .matchOriginal &&
        compressionMode == .quality &&
        !hasCustomQuality &&
        !stripMetadata
    }

    func resolvedPixelSize(from sourceWidth: Int, height sourceHeight: Int) -> (width: Int, height: Int) {
        let srcW = max(1, sourceWidth)
        let srcH = max(1, sourceHeight)
        switch resizeMode {
        case .original:
            return (srcW, srcH)
        case .percentage:
            let factor = max(0.1, min(4.0, scalePercentage))
            return (max(1, Int((Double(srcW) * factor).rounded())), max(1, Int((Double(srcH) * factor).rounded())))
        case .longestEdgePreset:
            let targetLong = max(32, longestEdgeTarget)
            let curLong = max(srcW, srcH)
            let ratio = Double(targetLong) / Double(curLong)
            return (max(1, Int((Double(srcW) * ratio).rounded())), max(1, Int((Double(srcH) * ratio).rounded())))
        case .custom:
            let w = customWidth > 0 ? max(1, min(16384, customWidth)) : srcW
            let h = customHeight > 0 ? max(1, min(16384, customHeight)) : srcH
            return (w, h)
        }
    }
}

/// Mac 相册风格滤镜预设
enum PhotoFilterPreset: String, CaseIterable, Identifiable, Sendable {
    case none = "原片"
    case vivid = "鲜明"
    case vividWarm = "鲜暖色"
    case vividCool = "鲜冷色"
    case dramatic = "反差色"
    case dramaticWarm = "反差暖色"
    case dramaticCool = "反差冷色"
    case mono = "单色"
    case silvertone = "银色调"
    case noir = "黑白"
    case fade = "流年"
    case chrome = "铬黄"
    case process = "冲印"
    case transfer = "岁月"

    var id: String { rawValue }
}

struct FilterSettings: Equatable, Sendable {
    var preset: PhotoFilterPreset = .none
    var intensity: Double = 1.0

    var isDefault: Bool {
        preset == .none || intensity <= 0.001
    }
}

enum AdjustmentSectionKind: String, CaseIterable, Identifiable {
    case light = "光效"
    case color = "颜色"
    case blackAndWhite = "黑白"
    case whiteBalance = "白平衡"
    case curves = "曲线"
    case levels = "色阶"
    case definition = "清晰度"
    case selectiveColor = "可选颜色"
    case noiseReduction = "噪点消除"
    case sharpen = "锐化"
    case vignette = "晕影"

    var id: String { rawValue }
}

enum WhiteBalanceMode: String, CaseIterable, Identifiable, Sendable {
    case neutralGray = "中性灰色"
    case skinTone = "肤色"
    case temperatureTint = "色温与色调"

    var id: String { rawValue }
}

enum AdjustChannel: String, CaseIterable, Identifiable, Sendable {
    case rgb = "RGB"
    case red = "红"
    case green = "绿"
    case blue = "蓝"

    var id: String { rawValue }
}

struct CurveControlPoint: Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var x: Double
    var y: Double

    static func == (lhs: CurveControlPoint, rhs: CurveControlPoint) -> Bool {
        abs(lhs.x - rhs.x) < 1e-5 && abs(lhs.y - rhs.y) < 1e-5
    }
}

struct CurvesSettings: Equatable, Sendable {
    static let defaultPoints: [CurveControlPoint] = [
        CurveControlPoint(x: 0.0, y: 0.0),
        CurveControlPoint(x: 1.0, y: 1.0)
    ]

    var rgbPoints: [CurveControlPoint] = defaultPoints
    var redPoints: [CurveControlPoint] = defaultPoints
    var greenPoints: [CurveControlPoint] = defaultPoints
    var bluePoints: [CurveControlPoint] = defaultPoints

    func points(for channel: AdjustChannel) -> [CurveControlPoint] {
        switch channel {
        case .rgb: return rgbPoints
        case .red: return redPoints
        case .green: return greenPoints
        case .blue: return bluePoints
        }
    }

    mutating func setPoints(_ pts: [CurveControlPoint], for channel: AdjustChannel) {
        let sorted = pts.sorted { $0.x < $1.x }
        switch channel {
        case .rgb: rgbPoints = sorted
        case .red: redPoints = sorted
        case .green: greenPoints = sorted
        case .blue: bluePoints = sorted
        }
    }

    static func isChannelDefault(_ pts: [CurveControlPoint]) -> Bool {
        guard pts.count == 2 else { return false }
        return abs(pts[0].x) < 0.002 && abs(pts[0].y) < 0.002 &&
               abs(pts[1].x - 1.0) < 0.002 && abs(pts[1].y - 1.0) < 0.002
    }

    var isDefault: Bool {
        Self.isChannelDefault(rgbPoints) &&
        Self.isChannelDefault(redPoints) &&
        Self.isChannelDefault(greenPoints) &&
        Self.isChannelDefault(bluePoints)
    }
}

struct ChannelLevels: Equatable, Sendable {
    var black: Double = 0.0       // 0.0 ... 0.90
    var midtone: Double = 0.50    // 0.10 ... 0.90 (gamma control, 0.50 = 1.0)
    var white: Double = 1.0       // 0.10 ... 1.0

    var isDefault: Bool {
        abs(black) < 0.002 && abs(midtone - 0.50) < 0.002 && abs(white - 1.0) < 0.002
    }
}

struct LevelsSettings: Equatable, Sendable {
    var rgb = ChannelLevels()
    var red = ChannelLevels()
    var green = ChannelLevels()
    var blue = ChannelLevels()

    func levels(for channel: AdjustChannel) -> ChannelLevels {
        switch channel {
        case .rgb: return rgb
        case .red: return red
        case .green: return green
        case .blue: return blue
        }
    }

    mutating func setLevels(_ value: ChannelLevels, for channel: AdjustChannel) {
        switch channel {
        case .rgb: rgb = value
        case .red: red = value
        case .green: green = value
        case .blue: blue = value
        }
    }

    var isDefault: Bool {
        rgb.isDefault && red.isDefault && green.isDefault && blue.isDefault
    }
}

enum SelectiveColorTarget: Int, CaseIterable, Identifiable {
    case red = 0
    case yellow = 1
    case green = 2
    case cyan = 3
    case blue = 4
    case magenta = 5

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .red: return "红"
        case .yellow: return "黄"
        case .green: return "绿"
        case .cyan: return "青"
        case .blue: return "蓝"
        case .magenta: return "洋红"
        }
    }

    var centerHueDegrees: Double {
        Double(rawValue) * 60.0
    }

    var swatchColor: NSColor {
        NSColor(calibratedHue: CGFloat(centerHueDegrees / 360.0), saturation: 0.88, brightness: 0.95, alpha: 1.0)
    }
}

struct SelectiveColorBand: Equatable, Sendable {
    var hue: Double = 0.0        // -1.0 ... 1.0 (±60°)
    var saturation: Double = 0.0 // -1.0 ... 1.0
    var luminance: Double = 0.0  // -1.0 ... 1.0
    var range: Double = 1.0      // 0.15 ... 1.0

    var isDefault: Bool {
        abs(hue) < 0.002 && abs(saturation) < 0.002 && abs(luminance) < 0.002
    }
}

struct SelectiveColorSettings: Equatable, Sendable {
    var bands: [SelectiveColorBand] = Array(repeating: SelectiveColorBand(), count: 6)

    subscript(target: SelectiveColorTarget) -> SelectiveColorBand {
        get { bands[target.rawValue] }
        set { bands[target.rawValue] = newValue }
    }

    var isDefault: Bool {
        bands.allSatisfy { $0.isDefault }
    }
}

enum CanvasSamplerMode: Equatable {
    case whiteBalanceGray
    case whiteBalanceSkin
    case curveBlack
    case curveGray
    case curveWhite
    case curvePoint(AdjustChannel)
    case selectiveColor
}

struct HistogramData: Equatable, Sendable {
    let red: [Double]
    let green: [Double]
    let blue: [Double]
    let luminance: [Double]
}

/// 图像与视频剪辑共享的「调整 / 滤镜」宿主协议（消除跨视图重复实现）
@MainActor
protocol PictureAdjustmentHost: AnyObject {
    var hostAdjustments: ColorAdjustments { get }
    var hostFilter: FilterSettings { get }
    var filterThumbnails: [PhotoFilterPreset: CGImage] { get }
    var lightScrubStrip: [CGImage] { get }
    var colorScrubStrip: [CGImage] { get }
    var bwScrubStrip: [CGImage] { get }
    var histogramData: HistogramData? { get }
    var activeSamplerMode: CanvasSamplerMode? { get set }
    var selectedCurveChannel: AdjustChannel { get set }
    var selectedLevelsChannel: AdjustChannel { get set }
    var selectedSelectiveColorTarget: SelectiveColorTarget { get set }
    var supportsCanvasSampling: Bool { get }

    func resetAllAdjustments()
    func resetAdjustmentsSection(_ section: AdjustmentSectionKind)
    func applyAutoForSection(_ section: AdjustmentSectionKind)
    func applyAdjustmentMutation(_ mutate: (inout ColorAdjustments) -> Void, recordUndo: Bool)
    func handleContinuousEditChanged(isEditing: Bool)
    func setFilterPreset(_ preset: PhotoFilterPreset)
    func setFilterIntensity(_ intensity: Double)
}

struct ColorAdjustments: Equatable, Sendable {
    var isAutoEnhanced: Bool = false

    // 1. 光效 (Light)：总体滑块 + 7 项详细滑块
    var lightEnabled: Bool = true
    var lightMaster: Double = 0.0     // -1.0 ... 1.0
    var brilliance: Double = 0.0      // -1.0 ... 1.0
    var exposure: Double = 0.0        // -2.0 ... 2.0
    var highlights: Double = 0.0      // -1.0 ... 1.0
    var shadows: Double = 0.0         // -1.0 ... 1.0
    var brightness: Double = 0.0      // -1.0 ... 1.0
    var contrast: Double = 0.0        // -1.0 ... 1.0（以 0 为中性，内部映射到 0.45...1.55）
    var blackPoint: Double = 0.0      // -1.0 ... 1.0（内部主压暗黑点）

    // 2. 颜色 (Color)：总体滑块 + 详细滑块
    var colorEnabled: Bool = true
    var colorMaster: Double = 0.0     // -1.0 ... 1.0
    var saturation: Double = 0.0      // -1.0 ... 1.0（以 0 为中性，内部映射到 0.0...2.0）
    var vibrance: Double = 0.0        // -1.0 ... 1.0
    var colorCast: Double = 0.0       // -1.0 ... 1.0

    // 3. 黑白 (Black & White)：总体滑块 + 4 项详细滑块
    var bwEnabled: Bool = false
    var bwMaster: Double = 0.0        // -1.0 ... 1.0
    var bwIntensity: Double = 0.5     // 0.0 ... 1.0
    var bwNeutrals: Double = 0.0      // -1.0 ... 1.0
    var bwTone: Double = 0.0          // -1.0 ... 1.0
    var bwGrain: Double = 0.0         // 0.0 ... 1.0

    // 4. 白平衡 (White Balance)
    var whiteBalanceEnabled: Bool = false
    var whiteBalanceMode: WhiteBalanceMode = .neutralGray
    var wbWarmth: Double = 0.0        // -1.0 ... 1.0 (色温)
    var wbTint: Double = 0.0          // -1.0 ... 1.0 (色调/灰偏)

    // 5. 曲线 (Curves)
    var curvesEnabled: Bool = false
    var curves = CurvesSettings()

    // 6. 色阶 (Levels)
    var levelsEnabled: Bool = false
    var levels = LevelsSettings()

    // 7. 清晰度 (Definition)
    var definitionEnabled: Bool = false
    var definition: Double = 0.0      // 0.0 ... 1.0

    // 8. 可选颜色 (Selective Color)
    var selectiveColorEnabled: Bool = false
    var selectiveColor = SelectiveColorSettings()

    // 9. 噪点消除 (Noise Reduction)
    var noiseReductionEnabled: Bool = false
    var noiseReduction: Double = 0.0  // 0.0 ... 1.0

    // 10. 锐化 (Sharpen)：强度 / 边缘 / 衰减
    var sharpenEnabled: Bool = false
    var sharpenIntensity: Double = 0.0 // 0.0 ... 1.0
    var sharpenEdges: Double = 0.22    // 0.0 ... 1.0
    var sharpenFalloff: Double = 0.69  // 0.0 ... 1.0

    // 11. 晕影 (Vignette)：强度 / 半径 / 柔和度
    var vignetteEnabled: Bool = false
    var vignetteIntensity: Double = 0.0 // -1.0 ... 1.0
    var vignetteRadius: Double = 0.50   // 0.0 ... 1.0
    var vignetteSoftness: Double = 0.00 // 0.0 ... 1.0

    var isLightDefault: Bool {
        abs(lightMaster) < 0.001 &&
        abs(brilliance) < 0.001 &&
        abs(exposure) < 0.001 &&
        abs(highlights) < 0.001 &&
        abs(shadows) < 0.001 &&
        abs(brightness) < 0.001 &&
        abs(contrast) < 0.001 &&
        abs(blackPoint) < 0.001
    }

    var isColorDefault: Bool {
        abs(colorMaster) < 0.001 &&
        abs(saturation) < 0.001 &&
        abs(vibrance) < 0.001 &&
        abs(colorCast) < 0.001
    }

    var isBWDefault: Bool {
        !bwEnabled &&
        abs(bwMaster) < 0.001 &&
        abs(bwIntensity - 0.5) < 0.001 &&
        abs(bwNeutrals) < 0.001 &&
        abs(bwTone) < 0.001 &&
        abs(bwGrain) < 0.001
    }

    var isWhiteBalanceDefault: Bool {
        !whiteBalanceEnabled && abs(wbWarmth) < 0.001 && abs(wbTint) < 0.001
    }

    var isCurvesDefault: Bool {
        !curvesEnabled && curves.isDefault
    }

    var isLevelsDefault: Bool {
        !levelsEnabled && levels.isDefault
    }

    var isDefinitionDefault: Bool {
        !definitionEnabled && abs(definition) < 0.001
    }

    var isSelectiveColorDefault: Bool {
        !selectiveColorEnabled && selectiveColor.isDefault
    }

    var isNoiseReductionDefault: Bool {
        !noiseReductionEnabled && abs(noiseReduction) < 0.001
    }

    var isSharpenDefault: Bool {
        !sharpenEnabled && abs(sharpenIntensity) < 0.001 && abs(sharpenEdges - 0.22) < 0.001 && abs(sharpenFalloff - 0.69) < 0.001
    }

    var isVignetteDefault: Bool {
        !vignetteEnabled && abs(vignetteIntensity) < 0.001 && abs(vignetteRadius - 0.50) < 0.001 && abs(vignetteSoftness) < 0.001
    }

    var isDefault: Bool {
        !isAutoEnhanced &&
        isLightDefault &&
        isColorDefault &&
        isBWDefault &&
        isWhiteBalanceDefault &&
        isCurvesDefault &&
        isLevelsDefault &&
        isDefinitionDefault &&
        isSelectiveColorDefault &&
        isNoiseReductionDefault &&
        isSharpenDefault &&
        isVignetteDefault
    }

    mutating func resetLight() {
        lightEnabled = true
        lightMaster = 0.0
        brilliance = 0.0
        exposure = 0.0
        highlights = 0.0
        shadows = 0.0
        brightness = 0.0
        contrast = 0.0
        blackPoint = 0.0
    }

    mutating func resetColor() {
        colorEnabled = true
        colorMaster = 0.0
        saturation = 0.0
        vibrance = 0.0
        colorCast = 0.0
    }

    mutating func resetBW() {
        bwEnabled = false
        bwMaster = 0.0
        bwIntensity = 0.5
        bwNeutrals = 0.0
        bwTone = 0.0
        bwGrain = 0.0
    }

    mutating func resetWhiteBalance() {
        whiteBalanceEnabled = false
        wbWarmth = 0.0
        wbTint = 0.0
    }

    mutating func resetCurves() {
        curvesEnabled = false
        curves = CurvesSettings()
    }

    mutating func resetLevels() {
        levelsEnabled = false
        levels = LevelsSettings()
    }

    mutating func resetDefinition() {
        definitionEnabled = false
        definition = 0.0
    }

    mutating func resetSelectiveColor() {
        selectiveColorEnabled = false
        selectiveColor = SelectiveColorSettings()
    }

    mutating func resetNoiseReduction() {
        noiseReductionEnabled = false
        noiseReduction = 0.0
    }

    mutating func resetSharpen() {
        sharpenEnabled = false
        sharpenIntensity = 0.0
        sharpenEdges = 0.22
        sharpenFalloff = 0.69
    }

    mutating func resetVignette() {
        vignetteEnabled = false
        vignetteIntensity = 0.0
        vignetteRadius = 0.50
        vignetteSoftness = 0.00
    }
}

struct ImageEditState: Equatable {
    /// 顺时针 90° 旋转次数（0..3），在水平翻转之前应用
    var rotationQuarterTurns: Int = 0
    /// 是否沿旋转后的当前水平轴镜像翻转
    var flipHorizontal: Bool = false
    /// 自由旋转角度（度，-180...180）
    var freeRotationDegrees: Double = 0.0
    /// 左右梯形失真纠正（-1.0...1.0）
    var horizontalPerspective: Double = 0.0
    /// 上下梯形失真纠正（-1.0...1.0）
    var verticalPerspective: Double = 0.0
    /// 归一化裁剪矩形 [0,1]×[0,1]（左上角坐标系）
    var cropRect: CGRect? = nil
    var adjustments: ColorAdjustments = ColorAdjustments()
    var filter: FilterSettings = FilterSettings()
    var annotations: [AnnotationItem] = []
    var outputSpec: ImageOutputSpec = ImageOutputSpec()
    var isBackgroundRemoved: Bool = false

    var isClean: Bool {
        rotationQuarterTurns % 4 == 0 &&
        !flipHorizontal &&
        abs(freeRotationDegrees) < 0.01 &&
        abs(horizontalPerspective) < 0.001 &&
        abs(verticalPerspective) < 0.001 &&
        cropRect == nil &&
        adjustments.isDefault &&
        filter.isDefault &&
        annotations.isEmpty &&
        outputSpec.isDefault &&
        !isBackgroundRemoved
    }

    mutating func rotateLeft90() {
        rotationQuarterTurns = (rotationQuarterTurns + (flipHorizontal ? 1 : 3)) % 4
        let transform: (CGPoint) -> CGPoint = { CGPoint(x: $0.y, y: 1.0 - $0.x) }
        if let crop = cropRect {
            cropRect = AnnotationItem.transformRect(crop, transform)
        }
        annotations = annotations.map { $0.transformed(transform) }
    }

    mutating func rotateRight90() {
        rotationQuarterTurns = (rotationQuarterTurns + (flipHorizontal ? 3 : 1)) % 4
        let transform: (CGPoint) -> CGPoint = { CGPoint(x: 1.0 - $0.y, y: $0.x) }
        if let crop = cropRect {
            cropRect = AnnotationItem.transformRect(crop, transform)
        }
        annotations = annotations.map { $0.transformed(transform) }
    }

    mutating func toggleFlipHorizontal() {
        flipHorizontal.toggle()
        freeRotationDegrees = -freeRotationDegrees
        horizontalPerspective = -horizontalPerspective
        let transform: (CGPoint) -> CGPoint = { CGPoint(x: 1.0 - $0.x, y: $0.y) }
        if let crop = cropRect {
            cropRect = AnnotationItem.transformRect(crop, transform)
        }
        annotations = annotations.map { $0.transformed(transform, flipRotation: true) }
    }

    mutating func toggleFlipVertical() {
        rotationQuarterTurns = (rotationQuarterTurns + 2) % 4
        flipHorizontal.toggle()
        freeRotationDegrees = -freeRotationDegrees
        verticalPerspective = -verticalPerspective
        let transform: (CGPoint) -> CGPoint = { CGPoint(x: $0.x, y: 1.0 - $0.y) }
        if let crop = cropRect {
            cropRect = AnnotationItem.transformRect(crop, transform)
        }
        annotations = annotations.map { $0.transformed(transform, flipRotation: true) }
    }

    mutating func applySubCrop(_ subCrop: CGRect) {
        let clamped = CGRect(
            x: max(0, min(0.98, subCrop.minX)),
            y: max(0, min(0.98, subCrop.minY)),
            width: max(0.02, min(1.0 - max(0, subCrop.minX), subCrop.width)),
            height: max(0.02, min(1.0 - max(0, subCrop.minY), subCrop.height))
        )
        let current = cropRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        cropRect = CGRect(
            x: current.minX + clamped.minX * current.width,
            y: current.minY + clamped.minY * current.height,
            width: clamped.width * current.width,
            height: clamped.height * current.height
        )
        let cropScale = min(3.5, max(0.5, 1.0 / sqrt(clamped.width * clamped.height)))
        let remap: (CGPoint) -> CGPoint = { pt in
            CGPoint(
                x: (pt.x - clamped.minX) / clamped.width,
                y: (pt.y - clamped.minY) / clamped.height
            )
        }
        annotations = annotations.map { $0.transformed(remap, visualScale: cropScale) }
    }

    mutating func resetCropAndPerspectiveKeepingAnnotations() {
        if let crop = cropRect {
            let unmapScale = min(2.0, max(0.28, sqrt(crop.width * crop.height)))
            let unmap: (CGPoint) -> CGPoint = { pt in
                CGPoint(
                    x: crop.minX + pt.x * crop.width,
                    y: crop.minY + pt.y * crop.height
                )
            }
            annotations = annotations.map { $0.transformed(unmap, visualScale: unmapScale) }
            cropRect = nil
        }
        freeRotationDegrees = 0.0
        horizontalPerspective = 0.0
        verticalPerspective = 0.0
    }
}
