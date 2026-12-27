//
//  CaptureModelsAndSettings.swift
//  LiteView
//
//  macOS 26/27 Native Screen Capture & Recording configuration models, Snapzy-adapted
//  preferences, output naming templates, after-capture matrix, mouse highlight & keystroke
//  configs, microphone device discovery, permissions, and customizable Carbon hotkeys.
//
//  Interaction workflow and preference architecture adapted from Snapzy
//  (https://github.com/duongductrong/Snapzy, BSD 3-Clause License, Copyright (c) 2026 Trong Duong Duc).
//

import AppKit
import ApplicationServices
import AVFoundation
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Capture Formats & Recording Presets

enum CaptureImageFormat: String, CaseIterable, Identifiable, Sendable {
    case png
    case heic
    case jpeg

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .png: return "PNG (无损原生)"
        case .heic: return "HEIC (高效广色域)"
        case .jpeg: return "JPEG (紧凑高画质)"
        }
    }

    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .heic: return "heic"
        case .jpeg: return "jpg"
        }
    }

    var utType: UTType {
        switch self {
        case .png: return .png
        case .heic: return .heic
        case .jpeg: return .jpeg
        }
    }
}

enum AreaWindowHighlightStyle: String, CaseIterable, Identifiable, Sendable {
    case fullWindow
    case borderOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fullWindow: return "整窗亮起"
        case .borderOnly: return "仅亮边线"
        }
    }
}

enum RecordingContainerFormat: String, CaseIterable, Identifiable, Sendable {
    case mov
    case mp4

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mov: return "MOV (Apple 原生)"
        case .mp4: return "MP4 (通用兼容)"
        }
    }

    var avFileType: AVFileType {
        switch self {
        case .mov: return .mov
        case .mp4: return .mp4
        }
    }

    var fileExtension: String { rawValue }
}

enum RecordingQualityPreset: String, CaseIterable, Identifiable, Sendable {
    case high
    case medium
    case low

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .high: return "高画质"
        case .medium: return "均衡"
        case .low: return "紧凑"
        }
    }

    var bitsPerPixelPerFrame: Double {
        switch self {
        case .high: return 0.24
        case .medium: return 0.14
        case .low: return 0.08
        }
    }

    var minBitrate: Int {
        switch self {
        case .high: return 3_500_000
        case .medium: return 1_800_000
        case .low: return 1_000_000
        }
    }

    var maxBitrate: Int {
        switch self {
        case .high: return 60_000_000
        case .medium: return 35_000_000
        case .low: return 20_000_000
        }
    }

    var h264ProfileLevel: String {
        switch self {
        case .high: return AVVideoProfileLevelH264HighAutoLevel
        case .medium: return AVVideoProfileLevelH264MainAutoLevel
        case .low: return AVVideoProfileLevelH264BaselineAutoLevel
        }
    }
}

enum RecordingOutputMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case video
    case gif

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .video: return "视频"
        case .gif: return "GIF"
        }
    }

    var shortBadge: String {
        switch self {
        case .video: return "视频"
        case .gif: return "GIF"
        }
    }

    var iconName: String {
        switch self {
        case .video: return "video"
        case .gif: return "photo.on.rectangle"
        }
    }
}

enum RecordingCaptureMode: String, CaseIterable, Identifiable, Sendable {
    case area
    case fullscreen
    case application

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .area: return "区域"
        case .fullscreen: return "全屏"
        case .application: return "窗口"
        }
    }

    var iconName: String {
        switch self {
        case .area: return "rectangle.dashed"
        case .fullscreen: return "rectangle.inset.filled"
        case .application: return "macwindow"
        }
    }
}

enum RecordingMaxResolution: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case native
    case uhd4k
    case qhd1440
    case fhd1080
    case hd720
    case sd480

    var id: String { rawValue }

    var box: (width: Int, height: Int)? {
        switch self {
        case .auto, .native: return nil
        case .uhd4k: return (3840, 2160)
        case .qhd1440: return (2560, 1440)
        case .fhd1080: return (1920, 1080)
        case .hd720: return (1280, 720)
        case .sd480: return (854, 480)
        }
    }

    var displayName: String {
        switch self {
        case .auto: return "自动优化"
        case .native: return "原始像素 (无上限)"
        case .uhd4k: return "4K (3840×2160)"
        case .qhd1440: return "2K (2560×1440)"
        case .fhd1080: return "1080p Full HD"
        case .hd720: return "720p HD"
        case .sd480: return "480p SD"
        }
    }

    func clampedOutputSize(nativeWidth: Int, nativeHeight: Int, fps: Int) -> (width: Int, height: Int) {
        let w = max(2, nativeWidth)
        let h = max(2, nativeHeight)

        let targetBox: (width: Int, height: Int)?
        if self == .auto {
            // 60fps high-DPI ultrawide/5K caps smoothly at 4K box to avoid dropped frames
            targetBox = fps >= 60 ? (3840, 2160) : (4096, 2304)
        } else {
            targetBox = box
        }

        guard let cap = targetBox else {
            return (evenDimension(w), evenDimension(h))
        }
        if w <= cap.width && h <= cap.height {
            return (evenDimension(w), evenDimension(h))
        }
        let scale = min(Double(cap.width) / Double(w), Double(cap.height) / Double(h))
        let scaledW = max(2, Int((Double(w) * scale).rounded()))
        let scaledH = max(2, Int((Double(h) * scale).rounded()))
        return (evenDimension(scaledW), evenDimension(scaledH))
    }

    private func evenDimension(_ v: Int) -> Int {
        let clamped = max(2, v)
        return clamped % 2 == 0 ? clamped : clamped - 1
    }
}

enum ClipboardCopyPolicy: String, CaseIterable, Identifiable, Sendable {
    case fileAndImage
    case imageOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fileAndImage: return "文件 + 图像数据"
        case .imageOnly: return "仅图像像素数据"
        }
    }
}

enum MagnifierSizeOption: String, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    static let defaultValue: MagnifierSizeOption = .medium

    var id: String { rawValue }

    var previewSize: CGFloat {
        switch self {
        case .small: return 112
        case .medium: return 148
        case .large: return 188
        }
    }

    var displayName: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }
}

enum ColorPickerFormat: String, CaseIterable, Identifiable, Sendable {
    case hex
    case rgb
    case hsl
    case hsb
    case cmyk
    case oklch
    case swiftUI

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hex: return "HEX"
        case .rgb: return "RGB"
        case .hsl: return "HSL"
        case .hsb: return "HSB"
        case .cmyk: return "CMYK"
        case .oklch: return "OKLCH"
        case .swiftUI: return "SwiftUI"
        }
    }

    func formattedString(r: UInt8, g: UInt8, b: UInt8) -> String {
        switch self {
        case .hex:
            return String(format: "#%02X%02X%02X", r, g, b)
        case .rgb:
            return "rgb(\(r), \(g), \(b))"
        case .hsl:
            let (h, s, l) = Self.rgbToHSL(r: r, g: g, b: b)
            return "hsl(\(Int(h.rounded()) % 360), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
        case .hsb:
            let (h, s, v) = Self.rgbToHSB(r: r, g: g, b: b)
            return "hsb(\(Int(h.rounded()) % 360), \(Int((s * 100).rounded()))%, \(Int((v * 100).rounded()))%)"
        case .cmyk:
            let (c, m, y, k) = Self.rgbToCMYK(r: r, g: g, b: b)
            return "cmyk(\(Int((c * 100).rounded()))%, \(Int((m * 100).rounded()))%, \(Int((y * 100).rounded()))%, \(Int((k * 100).rounded()))%)"
        case .oklch:
            let (l, c, h) = Self.rgbToOKLCH(r: r, g: g, b: b)
            let hueStr = c < 0.0005 ? "0" : Self.trimDecimal(h, places: 1)
            return "oklch(\(Self.trimDecimal(l * 100, places: 1))% \(Self.trimDecimal(c, places: 3)) \(hueStr))"
        case .swiftUI:
            let rf = Self.trimDecimal(Double(r) / 255.0, places: 3)
            let gf = Self.trimDecimal(Double(g) / 255.0, places: 3)
            let bf = Self.trimDecimal(Double(b) / 255.0, places: 3)
            return "Color(red: \(rf), green: \(gf), blue: \(bf))"
        }
    }

    private static func trimDecimal(_ value: Double, places: Int) -> String {
        var str = String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value)
        if str.contains(".") {
            while str.hasSuffix("0") { str.removeLast() }
            if str.hasSuffix(".") { str.removeLast() }
        }
        return str == "-0" ? "0" : str
    }

    private static func hueDegrees(r: Double, g: Double, b: Double, maxV: Double, delta: Double) -> Double {
        guard delta > 0 else { return 0 }
        var hue: Double
        if maxV == r {
            hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
        } else if maxV == g {
            hue = (b - r) / delta + 2
        } else {
            hue = (r - g) / delta + 4
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        return hue
    }

    private static func rgbToHSL(r: UInt8, g: UInt8, b: UInt8) -> (Double, Double, Double) {
        let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255
        let maxV = max(rf, gf, bf), minV = min(rf, gf, bf)
        let d = maxV - minV
        let l = (maxV + minV) / 2
        guard d > 0 else { return (0, 0, l) }
        let s = d / (1 - abs(2 * l - 1))
        return (hueDegrees(r: rf, g: gf, b: bf, maxV: maxV, delta: d), s, l)
    }

    private static func rgbToHSB(r: UInt8, g: UInt8, b: UInt8) -> (Double, Double, Double) {
        let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255
        let maxV = max(rf, gf, bf), minV = min(rf, gf, bf)
        let d = maxV - minV
        let s = maxV > 0 ? d / maxV : 0
        return (hueDegrees(r: rf, g: gf, b: bf, maxV: maxV, delta: d), s, maxV)
    }

    private static func rgbToCMYK(r: UInt8, g: UInt8, b: UInt8) -> (Double, Double, Double, Double) {
        let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255
        let k = 1 - max(rf, gf, bf)
        guard k < 0.9999 else { return (0, 0, 0, 1) }
        return ((1 - rf - k) / (1 - k), (1 - gf - k) / (1 - k), (1 - bf - k) / (1 - k), k)
    }

    private static func rgbToOKLCH(r: UInt8, g: UInt8, b: UInt8) -> (Double, Double, Double) {
        func linearize(_ c: Double) -> Double {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        let lr = linearize(Double(r) / 255)
        let lg = linearize(Double(g) / 255)
        let lb = linearize(Double(b) / 255)

        let l_ = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m_ = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s_ = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)

        let L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let A = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let B = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_

        let C = hypot(A, B)
        var H = atan2(B, A) * 180.0 / .pi
        if H < 0 { H += 360 }
        return (L, C, H)
    }
}

enum ScreenRulerUnit: String, CaseIterable, Identifiable, Sendable {
    case points
    case pixels

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .points: return "逻辑点 (pt)"
        case .pixels: return "物理像素 (px)"
        }
    }
}

enum QuickAccessPosition: String, CaseIterable, Identifiable, Codable, Sendable {
    case bottomRight
    case bottomLeft
    case topRight
    case topLeft

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bottomRight: return "右下角"
        case .bottomLeft: return "左下角"
        case .topRight: return "右上角"
        case .topLeft: return "左上角"
        }
    }

    var isLeftSide: Bool { self == .topLeft || self == .bottomLeft }
    var isTopSide: Bool { self == .topLeft || self == .topRight }

    var stackAlignment: Alignment {
        switch self {
        case .bottomRight: return .bottomTrailing
        case .bottomLeft: return .bottomLeading
        case .topRight: return .topTrailing
        case .topLeft: return .topLeading
        }
    }

    var columnAlignment: HorizontalAlignment {
        isLeftSide ? .leading : .trailing
    }

    func panelFrame(size: CGSize, on screen: NSScreen, margin: CGFloat = 18) -> NSRect {
        let vf = screen.visibleFrame
        let x = isLeftSide ? (vf.minX + margin) : (vf.maxX - size.width - margin)
        let y = isTopSide ? (vf.maxY - size.height - margin) : (vf.minY + margin)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }
}

enum QuickAccessPinZoomMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case windowFollowsImage
    case fixedViewport

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .windowFollowsImage: return "随缩放调整窗口大小"
        case .fixedViewport: return "保持窗口固定（内部缩放）"
        }
    }
}

enum QuickAccessActionKind: String, CaseIterable, Identifiable, Sendable {
    case close = "close"
    case delete = "delete"
    case favorite = "favorite"
    case pin = "pin"
    case ocr = "ocr"
    case save = "save"
    case copy = "copy"
    case annotate = "annotate"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .close: return "关闭"
        case .delete: return "删除"
        case .favorite: return "收藏"
        case .pin: return "钉图"
        case .ocr: return "OCR"
        case .save: return "另存"
        case .copy: return "复制"
        case .annotate: return "编辑"
        }
    }

    var iconName: String {
        switch self {
        case .close: return "xmark"
        case .delete: return "trash"
        case .favorite: return "heart"
        case .pin: return "pin.fill"
        case .ocr: return "text.viewfinder"
        case .save: return "square.and.arrow.down"
        case .copy: return "doc.on.doc"
        case .annotate: return "pencil.tip.crop.circle"
        }
    }

    var isDestructive: Bool { self == .delete }
    var isAccent: Bool { self == .annotate }

    static let defaultOrder: [String] = ["close", "pin", "ocr", "delete", "favorite", "save", "copy", "annotate"]
    static let defaultEnabled: Set<String> = ["close", "pin", "ocr", "delete", "favorite", "save", "copy", "annotate"]
}

enum PinnedWindowActionKind: String, CaseIterable, Identifiable, Sendable {
    case zoomOut = "zoomOut"
    case zoomIn = "zoomIn"
    case opacity = "opacity"
    case copy = "copy"
    case save = "save"
    case open = "open"
    case delete = "delete"
    case close = "close"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .zoomOut: return "缩小"
        case .zoomIn: return "放大"
        case .opacity: return "半透明"
        case .copy: return "复制"
        case .save: return "另存"
        case .open: return "打开"
        case .delete: return "删除"
        case .close: return "关闭"
        }
    }

    var iconName: String {
        switch self {
        case .zoomOut: return "minus.magnifyingglass"
        case .zoomIn: return "plus.magnifyingglass"
        case .opacity: return "circle.lefthalf.filled"
        case .copy: return "doc.on.doc"
        case .save: return "square.and.arrow.down"
        case .open: return "arrow.up.forward.app"
        case .delete: return "trash"
        case .close: return "xmark"
        }
    }

    var isDestructive: Bool { self == .delete }

    static let defaultOrder: [String] = ["zoomOut", "zoomIn", "opacity", "copy", "save", "open", "delete", "close"]
    static let defaultEnabled: Set<String> = ["zoomOut", "zoomIn", "opacity", "copy", "save", "open", "delete", "close"]
}

enum RecordingCameraShape: String, CaseIterable, Identifiable, Sendable {
    case rectangle
    case square
    case circle

    var id: String { rawValue }

    static func fromStored(_ raw: String?) -> RecordingCameraShape {
        guard let raw else { return .circle }
        if raw == "roundedRect" { return .rectangle }
        return RecordingCameraShape(rawValue: raw) ?? .circle
    }

    var displayName: String {
        switch self {
        case .rectangle: return "矩形 (16:9)"
        case .square: return "正方形 (1:1)"
        case .circle: return "正圆 (1:1)"
        }
    }

    var aspectRatio: CGFloat {
        switch self {
        case .rectangle: return 16.0 / 9.0
        case .square, .circle: return 1.0
        }
    }

    func cornerRadius(for size: CGSize) -> CGFloat {
        switch self {
        case .circle:
            return min(size.width, size.height) * 0.5
        case .rectangle, .square:
            return 16
        }
    }
}

enum RecordingCameraSize: String, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    var id: String { rawValue }

    var diameter: CGFloat {
        switch self {
        case .small: return 128
        case .medium: return 176
        case .large: return 236
        }
    }

    var preferredWidthFraction: CGFloat {
        switch self {
        case .small: return 0.18
        case .medium: return 0.25
        case .large: return 0.34
        }
    }

    var minWidth: CGFloat {
        switch self {
        case .small: return 110
        case .medium: return 148
        case .large: return 196
        }
    }

    var maxWidth: CGFloat {
        switch self {
        case .small: return 176
        case .medium: return 260
        case .large: return 340
        }
    }

    func clampedSize(for shape: RecordingCameraShape, in recordingRect: CGRect, edgeInset: CGFloat = 24) -> CGSize {
        let aspect = shape.aspectRatio
        let availW = max(96, recordingRect.width - edgeInset * 2)
        let availH = max(96, recordingRect.height - edgeInset * 2)
        let targetW = min(maxWidth, max(minWidth, recordingRect.width * preferredWidthFraction))
        let maxWByBounds = min(availW, availH * aspect)
        let finalW = max(84, min(targetW, maxWByBounds))
        let finalH = finalW / aspect
        return CGSize(width: finalW.rounded(), height: finalH.rounded())
    }

    var displayName: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }
}

enum KeystrokeOverlayPosition: String, CaseIterable, Identifiable, Sendable {
    case bottomCenter
    case bottomLeft
    case bottomRight
    case topCenter
    case topLeft
    case topRight

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bottomCenter: return "底部居中"
        case .bottomLeft: return "左下角"
        case .bottomRight: return "右下角"
        case .topCenter: return "顶部居中"
        case .topLeft: return "左上角"
        case .topRight: return "右上角"
        }
    }
}

// MARK: - After-Capture Matrix (Ported from Snapzy PreferencesManager)

enum AfterCaptureAction: String, CaseIterable, Codable, Identifiable {
    case showQuickAccess
    case copyFile
    case save
    case openAnnotate

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .showQuickAccess: return "显示快览悬浮窗"
        case .copyFile: return "自动复制到剪贴板"
        case .save: return "自动保存到目标目录"
        case .openAnnotate: return "直接进入 Plane 编辑 / 播放"
        }
    }

    var description: String {
        switch self {
        case .showQuickAccess: return "在屏幕角落弹出快捷预览卡片（悬停、拖拽、钉图）"
        case .copyFile: return "自动拷贝高清原始像素 / 媒体到系统剪贴板"
        case .save: return "自动写入所选导出目录（关闭时仅存在临时缓存供快览）"
        case .openAnnotate: return "捕获完成后自动唤醒 Plane 主界面直接处理"
        }
    }
}

enum CaptureType: String, CaseIterable, Codable {
    case screenshot
    case recording

    var displayName: String {
        switch self {
        case .screenshot: return "截图"
        case .recording: return "录屏"
        }
    }
}

// MARK: - Output Naming Engine (Ported from Snapzy CaptureOutputNaming)

struct CaptureContext: Equatable, Sendable {
    let appName: String?
    let windowTitle: String?
    let pixelWidth: Int?
    let pixelHeight: Int?

    static let empty = CaptureContext(appName: nil, windowTitle: nil, pixelWidth: nil, pixelHeight: nil)

    @MainActor
    static func fromFrontmostApp(pixelWidth: Int? = nil, pixelHeight: Int? = nil) -> CaptureContext {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else {
            return CaptureContext(appName: nil, windowTitle: nil, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        }
        return CaptureContext(
            appName: app.localizedName,
            windowTitle: nil,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
    }

    @MainActor
    static func fromTarget(_ target: WindowCaptureTarget, pixelWidth: Int? = nil, pixelHeight: Int? = nil) -> CaptureContext {
        CaptureContext(
            appName: target.ownerName.isEmpty ? nil : target.ownerName,
            windowTitle: target.title.isEmpty ? nil : target.title,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
    }
}

enum CaptureOutputKind: Sendable {
    case screenshot
    case recording

    var defaultTemplate: String {
        switch self {
        case .screenshot: return "Plane_{datetime}_{ms}"
        case .recording: return "Plane_Recording_{datetime}"
        }
    }

    var typeTokenValue: String {
        switch self {
        case .screenshot: return "screenshot"
        case .recording: return "recording"
        }
    }
}

enum CaptureOutputNaming {
    private static let invalidCharacters = CharacterSet(charactersIn: "\\:?%*|\"<>\n\r\t/")
    private static let knownExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "webp", "mov", "mp4", "gif"]
    static let availableTokens: [String] = [
        "{datetime}", "{date}", "{time}", "{ms}", "{app}", "{width}", "{height}", "{year}", "{month}", "{day}", "{timestamp}", "{type}"
    ]

    static func resolveBaseName(
        template: String,
        kind: CaptureOutputKind,
        date: Date = Date(),
        context: CaptureContext = .empty
    ) -> String {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeTemplate = trimmed.isEmpty ? kind.defaultTemplate : trimmed

        let wStr = context.pixelWidth.map(String.init) ?? ""
        let hStr = context.pixelHeight.map(String.init) ?? ""
        let appStr = context.appName ?? ""

        let replacements: [String: String] = [
            "{type}": kind.typeTokenValue,
            "{year}": formatDate(date, "yyyy"),
            "{yearShort}": formatDate(date, "yy"),
            "{yy}": formatDate(date, "yy"),
            "{month}": formatDate(date, "MM"),
            "{monthName}": formatDate(date, "MMMM"),
            "{monthShort}": formatDate(date, "MMM"),
            "{day}": formatDate(date, "dd"),
            "{date}": formatDate(date, "yyyy-MM-dd"),
            "{time}": formatDate(date, "HH.mm.ss"),
            "{datetime}": formatDate(date, "yyyy-MM-dd_HH.mm.ss"),
            "{ms}": formatDate(date, "SSS"),
            "{timestamp}": String(Int(date.timeIntervalSince1970)),
            "{app}": appStr,
            "{appName}": appStr,
            "{app_name}": appStr,
            "{width}": wStr,
            "{height}": hStr
        ]

        var resolved = activeTemplate
        for (token, val) in replacements {
            resolved = resolved.replacingOccurrences(of: token, with: val)
        }

        let sanitized = sanitizeComponent(resolved)
        if !sanitized.isEmpty {
            return sanitized
        }
        return fallbackBaseName(for: kind, date: date)
    }

    static func makeUniqueFileURL(in directory: URL, baseName: String, ext: String) -> URL {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var candidate = directory.appendingPathComponent("\(baseName).\(ext)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName)_\(suffix).\(ext)")
            suffix += 1
        }
        return candidate
    }

    static func sampleOutputName(template: String, kind: CaptureOutputKind, ext: String) -> String {
        let base = resolveBaseName(template: template, kind: kind)
        return "\(base).\(ext)"
    }

    private static func sanitizeComponent(_ value: String) -> String {
        var clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "" }
        clean = clean.components(separatedBy: invalidCharacters).joined(separator: "_")
        clean = clean.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        clean = clean.replacingOccurrences(of: "_{2,}", with: "_", options: .regularExpression)
        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: "._ "))

        let pathExt = (clean as NSString).pathExtension.lowercased()
        if knownExtensions.contains(pathExt) {
            clean = (clean as NSString).deletingPathExtension
        }
        return clean.trimmingCharacters(in: CharacterSet(charactersIn: "._ "))
    }

    private static func formatDate(_ date: Date, _ fmt: String) -> String {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = fmt
        return df.string(from: date)
    }

    private static func fallbackBaseName(for kind: CaptureOutputKind, date: Date) -> String {
        switch kind {
        case .screenshot:
            return "Plane_\(formatDate(date, "yyyy-MM-dd_HH.mm.ss"))"
        case .recording:
            return "Plane_Recording_\(formatDate(date, "yyyy-MM-dd_HH.mm.ss"))"
        }
    }
}

// MARK: - Microphone Device Discovery

struct RecordingMicrophoneDevice: Identifiable, Equatable, Sendable {
    static let systemDefaultID = "system-default"

    let id: String
    let name: String
    let isSystemDefault: Bool
    let isUnavailable: Bool

    var displayName: String {
        if isSystemDefault { return "跟随系统默认麦克风" }
        if isUnavailable { return "\(name)（当前未连接）" }
        return name
    }

    static var systemDefault: RecordingMicrophoneDevice {
        RecordingMicrophoneDevice(id: systemDefaultID, name: "系统默认", isSystemDefault: true, isUnavailable: false)
    }
}

enum RecordingMicrophoneDeviceProvider {
    static func availableDevices(selectedDeviceID: String? = nil) -> [RecordingMicrophoneDevice] {
        var devices = [RecordingMicrophoneDevice.systemDefault]
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        let sorted = session.devices.sorted {
            $0.localizedName.localizedCaseInsensitiveCompare($1.localizedName) == .orderedAscending
        }
        var seen = Set(devices.map(\.id))
        for dev in sorted where seen.insert(dev.uniqueID).inserted {
            devices.append(RecordingMicrophoneDevice(id: dev.uniqueID, name: dev.localizedName, isSystemDefault: false, isUnavailable: false))
        }
        if let selected = selectedDeviceID, !selected.isEmpty, selected != RecordingMicrophoneDevice.systemDefaultID, !seen.contains(selected) {
            devices.append(RecordingMicrophoneDevice(id: selected, name: "已选麦克风", isSystemDefault: false, isUnavailable: true))
        }
        return devices
    }

    static func preferredCaptureDeviceID(_ storedID: String?) -> String? {
        guard let storedID, !storedID.isEmpty, storedID != RecordingMicrophoneDevice.systemDefaultID else { return nil }
        let devs = availableDevices()
        return devs.first(where: { $0.id == storedID && !$0.isUnavailable })?.id
    }

    nonisolated static func captureDevice(matching storedID: String?) -> AVCaptureDevice? {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        )
        if let storedID, !storedID.isEmpty, storedID != RecordingMicrophoneDevice.systemDefaultID,
           let matched = session.devices.first(where: { $0.uniqueID == storedID }) {
            return matched
        }
        return AVCaptureDevice.default(for: .audio) ?? session.devices.first
    }
}

// MARK: - Captured Item Record

enum CapturedMediaKind: String, Sendable {
    case screenshot
    case scrollingScreenshot
    case videoRecording
}

struct CaptureRecord: Identifiable, Sendable {
    let id: UUID
    let kind: CapturedMediaKind
    let url: URL
    let thumbnailCGImage: CGImage?
    let fullCGImage: CGImage?
    let pixelWidth: Int
    let pixelHeight: Int
    let scaleFactor: CGFloat
    let durationSeconds: TimeInterval?
    let colorSpaceName: String
    let capturedAt: Date

    var isVideo: Bool { kind == .videoRecording }
}

// MARK: - Selection Target Models

struct WindowCaptureTarget: Equatable, Sendable {
    let windowID: CGWindowID
    let frameAppKit: CGRect
    let frameQuartz: CGRect
    let displayID: CGDirectDisplayID
    let ownerName: String
    let title: String
    let ownerPID: pid_t

    var displayLabel: String {
        let base = [ownerName, title].filter { !$0.isEmpty }.joined(separator: " · ")
        let size = "\(Int(frameAppKit.width)) × \(Int(frameAppKit.height))"
        return base.isEmpty ? size : "\(base)  (\(size))"
    }
}

enum OverlaySelectionPurpose: Sendable {
    case areaScreenshot
    case windowScreenshot
    case scrollingCapture
    case ocrCapture
    case areaRecording
    case windowRecording
}

enum OverlaySelectionOutcome: Sendable {
    case rect(CGRect, displayID: CGDirectDisplayID, includeWindowShadow: Bool?)
    case window(WindowCaptureTarget, includeWindowShadow: Bool)
    case display(CGDirectDisplayID, frameAppKit: CGRect)
}

// MARK: - Mouse Highlight Configuration

struct MouseHighlightSettings: Equatable, Codable, Sendable {
    var size: Double
    var animationDuration: Double
    var rippleCount: Int
    var opacity: Double
    var red: Double
    var green: Double
    var blue: Double

    static let `default` = MouseHighlightSettings(
        size: 50,
        animationDuration: 0.45,
        rippleCount: 2,
        opacity: 0.75,
        red: 0.08,
        green: 0.45,
        blue: 1.0
    )

    var nsColor: NSColor {
        NSColor(displayP3Red: red, green: green, blue: blue, alpha: 1.0)
    }

    var swiftUIColor: Color {
        Color(.displayP3, red: red, green: green, blue: blue, opacity: 1.0)
    }
}

/// LiteView 品牌图标与灰色单色菜单栏模板图标统一加载器
enum LiteViewBrandIcon {
    static let customMenuBarIconID = "liteview.appicon"

    static func appIconImage(maxPixelSize: Int = 256) -> NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") {
            let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            if let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) {
                let thumbOpts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
                    let pt = CGFloat(maxPixelSize) * 0.5
                    return NSImage(cgImage: cg, size: NSSize(width: pt, height: pt))
                }
            }
            if let img = NSImage(contentsOf: url) {
                return img
            }
        }
        return NSApp?.applicationIconImage
    }

    /// 返回由 App 图标提取的灰色单色模板图标（支持 macOS 浅色/深色菜单栏原生自适应着色）。
    /// 解码到无 ICC 配置文件的 DeviceGray 位图，避免 QuartzCore 为 18pt 模板图标触发 ~4 MB ColorSync 3D LUT 转换缓存。
    static func menuBarTemplateImage(pointSize: CGFloat = 18) -> NSImage? {
        guard let url = Bundle.main.url(forResource: "MenuBarIconTemplate", withExtension: "png") else {
            return nil
        }
        let targetPx = max(18, Int((pointSize * 2.0).rounded()))
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: targetPx,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary),
               let ctx = CGContext(
                   data: nil,
                   width: targetPx,
                   height: targetPx,
                   bitsPerComponent: 8,
                   bytesPerRow: 0,
                   space: nil,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)
               ) {
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetPx, height: targetPx))
                if let alphaCG = ctx.makeImage() {
                    let img = NSImage(cgImage: alphaCG, size: NSSize(width: pointSize, height: pointSize))
                    img.isTemplate = true
                    return img
                }
            }
        }
        guard let img = NSImage(contentsOf: url) else {
            return nil
        }
        img.size = NSSize(width: pointSize, height: pointSize)
        img.isTemplate = true
        return img
    }
}

enum MenuBarIndependentActionKind: String, CaseIterable, Identifiable {
    case captureHistory = "captureHistory"
    case openMain = "openMain"
    case openSettings = "openSettings"
    case openCollage = "openCollage"
    case checkUpdates = "checkUpdates"
    case quitApp = "quitApp"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .captureHistory: return "历史记录"
        case .openMain: return "打开 App 主界面"
        case .openSettings: return "打开设置"
        case .openCollage: return "打开拼图"
        case .checkUpdates: return "检查更新"
        case .quitApp: return "退出"
        }
    }

    var hint: String {
        switch self {
        case .captureHistory: return "打开捕获历史记录全部预览"
        case .openMain: return "默认打开截图历史记录"
        case .openSettings: return "默认打开关于信息页"
        case .openCollage: return "默认打开系统文件选择"
        case .checkUpdates: return "打开更新页并检查最新版本"
        case .quitApp: return "退出 Plane 应用"
        }
    }

    var iconName: String {
        switch self {
        case .captureHistory: return "clock.arrow.circlepath"
        case .openMain: return "photo.on.rectangle.angled"
        case .openSettings: return "gearshape"
        case .openCollage: return "rectangle.split.2x2"
        case .checkUpdates: return "arrow.triangle.2.circlepath"
        case .quitApp: return "power"
        }
    }

    var isDestructive: Bool {
        self == .quitApp
    }

    static let defaultOrder: [String] = [
        MenuBarIndependentActionKind.captureHistory.rawValue,
        MenuBarIndependentActionKind.openMain.rawValue,
        MenuBarIndependentActionKind.openCollage.rawValue,
        MenuBarIndependentActionKind.checkUpdates.rawValue,
        MenuBarIndependentActionKind.openSettings.rawValue,
        MenuBarIndependentActionKind.quitApp.rawValue
    ]

    static let defaultEnabled: Set<String> = Set(defaultOrder)
}

// MARK: - Capture Preferences

@MainActor
final class CapturePreferences: ObservableObject {
    static let shared = CapturePreferences()

    private enum Keys {
        static let imageFormat = "LiteView.capture.imageFormat"
        static let jpegQuality = "LiteView.capture.jpegQuality"
        static let clipboardPolicy = "LiteView.capture.clipboardPolicy"
        static let exportDirectoryPath = "LiteView.capture.exportDirectoryPath"
        static let captureHistorySourceFolderPaths = "LiteView.capture.captureHistorySourceFolderPaths"
        static let screenshotFileNameTemplate = "LiteView.capture.screenshotFileNameTemplate"
        static let recordingFileNameTemplate = "LiteView.capture.recordingFileNameTemplate"
        static let afterCaptureActions = "LiteView.capture.afterCaptureActions.v1"

        // Legacy sync keys preserved
        static let autoCopy = "LiteView.autoCopyScreenshot"
        static let autoSave = "LiteView.capture.autoSave"

        // Overlay & Screen Tools
        static let freezeScreenOnArea = "LiteView.capture.freezeScreenOnArea"
        static let showSelectionAreaOverlay = "LiteView.capture.showSelectionAreaOverlay"
        static let areaWindowHighlightStyle = "LiteView.capture.areaWindowHighlightStyle"
        static let includeWindowShadow = "LiteView.capture.includeWindowShadow"
        static let showCursorInScreenshot = "LiteView.capture.showCursorInScreenshot"
        static let includeOwnAppInCapture = "LiteView.capture.includeOwnAppInCapture"
        static let includePinnedWindowsInCapture = "LiteView.capture.includePinnedWindowsInCapture"
        static let playSound = "LiteView.capture.playSound"
        static let delaySeconds = "LiteView.capture.delaySeconds"
        static let scrollingCaptureShowHints = "LiteView.capture.scrollingCaptureShowHints"
        static let showMagnifierByDefault = "LiteView.capture.showMagnifierByDefault"
        static let reverseMagnifierZoomDirection = "LiteView.capture.reverseMagnifierZoomDirection"
        static let showMagnifierColorPanel = "LiteView.capture.showMagnifierColorPanel"
        static let magnifierSize = "LiteView.capture.magnifierSize"
        static let colorPickerFormat = "LiteView.capture.colorPickerFormat"
        static let screenRulerUnit = "LiteView.capture.screenRulerUnit"
        static let screenRulerEdgeTolerance = "LiteView.capture.screenRulerEdgeTolerance"

        static let lastAreaRect = "LiteView.capture.lastAreaRect"
        static let lastRecordingAreaRect = "LiteView.recording.lastAreaRect"

        // Quick Access
        static let quickAccessEnabled = "LiteView.quickAccess.enabled"
        static let quickAccessPosition = "LiteView.quickAccess.position"
        static let quickAccessOverlayScale = "LiteView.quickAccess.overlayScale"
        static let quickAccessAutoDismissEnabled = "LiteView.quickAccess.autoDismissEnabled"
        static let quickAccessAutoDismissDelay = "LiteView.quickAccess.autoDismissDelay"
        static let quickAccessPauseOnHover = "LiteView.quickAccess.pauseOnHover"
        static let quickAccessDragDropEnabled = "LiteView.quickAccess.dragDropEnabled"
        static let quickAccessOpenInFinderAfterSave = "LiteView.quickAccess.openInFinderAfterSave"
        static let quickAccessPinZoomMode = "LiteView.quickAccess.pinZoomMode"

        // Recording
        static let recordingFormat = "LiteView.recording.format"
        static let recordingQuality = "LiteView.recording.quality"
        static let recordingMaxResolution = "LiteView.recording.maxResolution"
        static let recordingFPS = "LiteView.recording.fps"
        static let recordingCountdownSeconds = "LiteView.recording.countdownSeconds"
        static let recordingSystemAudio = "LiteView.recording.systemAudio"
        static let recordingMicrophone = "LiteView.recording.microphone"
        static let recordingMicrophoneDeviceID = "LiteView.recording.microphoneDeviceID"
        static let recordingShowCursor = "LiteView.recording.showCursor"
        static let recordingRememberLastArea = "LiteView.recording.rememberLastArea"
        static let recordingShowTimeOnMenuBar = "LiteView.recording.showTimeOnMenuBar"
        static let recordingHighlightClicks = "LiteView.recording.highlightClicks"
        static let recordingShowKeystrokes = "LiteView.recording.showKeystrokes"
        static let keystrokeFontSize = "LiteView.recording.keystrokeFontSize"
        static let keystrokePosition = "LiteView.recording.keystrokePosition"
        static let keystrokeDisplayDuration = "LiteView.recording.keystrokeDisplayDuration"
        static let recordingCameraOverlay = "LiteView.recording.cameraOverlay"
        static let recordingCameraDeviceID = "LiteView.recording.cameraDeviceID"
        static let recordingCameraShape = "LiteView.recording.cameraShape"
        static let recordingCameraSize = "LiteView.recording.cameraSize"
        static let recordingCameraMirrored = "LiteView.recording.cameraMirrored"
        static let recordingOutputMode = "LiteView.recording.outputMode"
        static let recordingStudioMode = "LiteView.recording.studioMode"
        static let recordingHoverBarFrameOrigin = "LiteView.recording.hoverBarFrameOrigin"
        static let recordingUseNativeOutput = "LiteView.recording.useNativeSCRecordingOutput"
        static let mouseHighlightSettings = "LiteView.recording.mouseHighlight.v1"

        // Screenshot Annotation Completion Preferences
        static let screenshotAnnotateShowQuickAccessOnDone = "LiteView.capture.annotateShowQuickAccessOnDone"
        static let screenshotAnnotateCopyOnDone = "LiteView.capture.annotateCopyOnDone"

        // Shortcuts
        static let globalHotkeysEnabled = "LiteView.capture.globalHotkeysEnabled"
        static let customHotkeysData = "LiteView.capture.customHotkeys.v1"
        static let disabledHotkeys = "LiteView.capture.disabledHotkeys.v1"

        // Snapzy-aligned Extended Preferences
        static let launchAtLogin = "LiteView.general.launchAtLogin"
        static let showMenuBarIcon = "LiteView.general.showMenuBarIcon"
        static let appAppearanceMode = "LiteView.general.appAppearanceMode"
        static let updateChannel = "LiteView.general.updateChannel"
        static let autoCheckUpdates = "LiteView.general.autoCheckUpdates"
        static let autoDownloadUpdates = "LiteView.general.autoDownloadUpdates"

        static let includeOwnAppInRecording = "LiteView.capture.includeOwnAppInRecording"
        static let hideDesktopIcons = "LiteView.capture.hideDesktopIcons"
        static let hideDesktopWidgets = "LiteView.capture.hideDesktopWidgets"
        static let autoDetectWindowUnderCursor = "LiteView.capture.autoDetectWindowUnderCursor"
        static let autoDetectElementUnderCursor = "LiteView.capture.autoDetectElementUnderCursor"
        static let livePassthrough = "LiteView.capture.livePassthrough"
        static let backgroundCutoutAutoCrop = "LiteView.capture.backgroundCutoutAutoCrop"
        static let ocrSuccessNotification = "LiteView.capture.ocrSuccessNotification"
        static let ocrLinkDetection = "LiteView.capture.ocrLinkDetection"
        static let organizeByMonthSubfolder = "LiteView.capture.organizeByMonthSubfolder"

        static let quickAccessHideWhenMainOpen = "LiteView.quickAccess.hideWhenMainOpen"
        static let quickAccessTwoFingerSwipeDismiss = "LiteView.quickAccess.twoFingerSwipeDismiss"
        static let quickAccessAnimationStyle = "LiteView.quickAccess.animationStyle"
        static let quickAccessEnabledActions = "LiteView.quickAccess.enabledActions"
        static let quickAccessActionOrder = "LiteView.quickAccess.actionOrder"
        static let quickAccessHideButtonLabels = "LiteView.quickAccess.hideButtonLabels"
        static let pinnedWindowEnabledActions = "LiteView.pinnedWindow.enabledActions"
        static let pinnedWindowActionOrder = "LiteView.pinnedWindow.actionOrder"

        static let recordingDimNonSelectedArea = "LiteView.recording.dimNonSelectedArea"
        static let recordingHoverBarVisible = "LiteView.recording.hoverBarVisible"

        static let menuBarIconSymbol = "LiteView.menuBar.iconSymbol"
        static let menuBarShowMainEntry = "LiteView.menuBar.showMainEntry"
        static let menuBarShowScreenshotGroup = "LiteView.menuBar.showScreenshotGroup"
        static let menuBarShowRecordingGroup = "LiteView.menuBar.showRecordingGroup"
        static let menuBarShowToolsRow = "LiteView.menuBar.showToolsRow"
        static let menuBarShowRecentHistory = "LiteView.menuBar.showRecentHistory"
        static let menuBarCompactHistoryInBottomBar = "LiteView.menuBar.compactHistoryInBottomBar"
        static let menuBarShowQuickPrefs = "LiteView.menuBar.showQuickPrefs"
        static let menuBarShowHistoryEntryButton = "LiteView.menuBar.showHistoryEntryButton"
        static let menuBarIndependentEnabledActions = "LiteView.menuBar.independentEnabledActions"
        static let menuBarIndependentActionOrder = "LiteView.menuBar.independentActionOrder"

        static let enableInPlaceScreenshotAnnotation = "LiteView.capture.enableInPlaceScreenshotAnnotation"
        static let menuBarToolAreaScreenshot = "LiteView.menuBar.tool.areaScreenshot"
        static let menuBarToolAnnotatedScreenshot = "LiteView.menuBar.tool.annotatedScreenshot"
        static let menuBarToolActiveWindowScreenshot = "LiteView.menuBar.tool.activeWindowScreenshot"
        static let menuBarToolWindowScreenshot = "LiteView.menuBar.tool.windowScreenshot"
        static let menuBarToolFullscreenScreenshot = "LiteView.menuBar.tool.fullscreenScreenshot"
        static let menuBarToolTimedScreenshot = "LiteView.menuBar.tool.timedScreenshot"
        static let menuBarToolScrollingCapture = "LiteView.menuBar.tool.scrollingCapture"
        static let menuBarToolRepeatAreaScreenshot = "LiteView.menuBar.tool.repeatAreaScreenshot"
        static let menuBarToolOCR = "LiteView.menuBar.tool.ocr"
        static let menuBarToolColorPicker = "LiteView.menuBar.tool.colorPicker"
        static let menuBarToolScreenRuler = "LiteView.menuBar.tool.screenRuler"
        static let menuBarToolCollage = "LiteView.menuBar.tool.collage"
        static let menuBarToolAreaRecording = "LiteView.menuBar.tool.areaRecording"
        static let menuBarToolWindowRecording = "LiteView.menuBar.tool.windowRecording"
        static let menuBarToolFullscreenRecording = "LiteView.menuBar.tool.fullscreenRecording"

        static let urlSchemeEnabled = "LiteView.advanced.urlSchemeEnabled"
        static let diagnosticsEnabled = "LiteView.advanced.diagnosticsEnabled"
        static let diagnosticsRetentionDays = "LiteView.advanced.diagnosticsRetentionDays"
    }

    // MARK: - General & Output Naming

    @Published var imageFormat: CaptureImageFormat {
        didSet { UserDefaults.standard.set(imageFormat.rawValue, forKey: Keys.imageFormat) }
    }
    @Published var jpegQuality: Double {
        didSet { UserDefaults.standard.set(jpegQuality, forKey: Keys.jpegQuality) }
    }
    @Published var clipboardPolicy: ClipboardCopyPolicy {
        didSet { UserDefaults.standard.set(clipboardPolicy.rawValue, forKey: Keys.clipboardPolicy) }
    }
    @Published var exportDirectoryURL: URL {
        didSet { UserDefaults.standard.set(exportDirectoryURL.path, forKey: Keys.exportDirectoryPath) }
    }
    @Published var captureHistorySourceFolderPaths: [String] {
        didSet {
            UserDefaults.standard.set(captureHistorySourceFolderPaths, forKey: Keys.captureHistorySourceFolderPaths)
            NotificationCenter.default.post(name: Notification.Name("LiteViewCaptureHistorySourcesChanged"), object: nil)
        }
    }
    @Published var screenshotFileNameTemplate: String {
        didSet { UserDefaults.standard.set(screenshotFileNameTemplate, forKey: Keys.screenshotFileNameTemplate) }
    }
    @Published var recordingFileNameTemplate: String {
        didSet { UserDefaults.standard.set(recordingFileNameTemplate, forKey: Keys.recordingFileNameTemplate) }
    }
    @Published var afterCaptureActions: [AfterCaptureAction: [CaptureType: Bool]] = [:] {
        didSet { persistAfterCaptureMatrix() }
    }

    // Convenient computed proxies synced with AfterCapture matrix for backward compatibility
    var autoCopyScreenshot: Bool {
        get { isAfterCaptureEnabled(.copyFile, for: .screenshot) }
        set { setAfterCapture(.copyFile, for: .screenshot, enabled: newValue) }
    }
    var autoSaveToExportFolder: Bool {
        get { isAfterCaptureEnabled(.save, for: .screenshot) }
        set { setAfterCapture(.save, for: .screenshot, enabled: newValue) }
    }

    // MARK: - Screenshot Overlay, Magnifier & Tools

    @Published var freezeScreenOnArea: Bool {
        didSet { UserDefaults.standard.set(freezeScreenOnArea, forKey: Keys.freezeScreenOnArea) }
    }
    @Published var showSelectionAreaOverlay: Bool {
        didSet { UserDefaults.standard.set(showSelectionAreaOverlay, forKey: Keys.showSelectionAreaOverlay) }
    }
    @Published var areaWindowHighlightStyle: AreaWindowHighlightStyle {
        didSet { UserDefaults.standard.set(areaWindowHighlightStyle.rawValue, forKey: Keys.areaWindowHighlightStyle) }
    }
    @Published var includeWindowShadow: Bool {
        didSet { UserDefaults.standard.set(includeWindowShadow, forKey: Keys.includeWindowShadow) }
    }
    @Published var showCursorInScreenshot: Bool {
        didSet { UserDefaults.standard.set(showCursorInScreenshot, forKey: Keys.showCursorInScreenshot) }
    }
    @Published var includeOwnAppInCapture: Bool {
        didSet { UserDefaults.standard.set(includeOwnAppInCapture, forKey: Keys.includeOwnAppInCapture) }
    }
    @Published var includePinnedWindowsInCapture: Bool {
        didSet {
            UserDefaults.standard.set(includePinnedWindowsInCapture, forKey: Keys.includePinnedWindowsInCapture)
            Task { @MainActor in
                QuickAccessManager.shared.syncPinnedWindowsCaptureVisibility()
            }
        }
    }
    @Published var playCaptureSound: Bool {
        didSet { UserDefaults.standard.set(playCaptureSound, forKey: Keys.playSound) }
    }
    @Published var delaySeconds: Int {
        didSet { UserDefaults.standard.set(delaySeconds, forKey: Keys.delaySeconds) }
    }
    @Published var scrollingCaptureShowHints: Bool {
        didSet { UserDefaults.standard.set(scrollingCaptureShowHints, forKey: Keys.scrollingCaptureShowHints) }
    }
    @Published var showMagnifierByDefault: Bool {
        didSet { UserDefaults.standard.set(showMagnifierByDefault, forKey: Keys.showMagnifierByDefault) }
    }
    @Published var reverseMagnifierZoomDirection: Bool {
        didSet { UserDefaults.standard.set(reverseMagnifierZoomDirection, forKey: Keys.reverseMagnifierZoomDirection) }
    }
    @Published var showMagnifierColorPanel: Bool {
        didSet { UserDefaults.standard.set(showMagnifierColorPanel, forKey: Keys.showMagnifierColorPanel) }
    }
    @Published var magnifierSize: MagnifierSizeOption {
        didSet { UserDefaults.standard.set(magnifierSize.rawValue, forKey: Keys.magnifierSize) }
    }
    @Published var colorPickerFormat: ColorPickerFormat {
        didSet { UserDefaults.standard.set(colorPickerFormat.rawValue, forKey: Keys.colorPickerFormat) }
    }
    @Published var screenRulerUnit: ScreenRulerUnit {
        didSet { UserDefaults.standard.set(screenRulerUnit.rawValue, forKey: Keys.screenRulerUnit) }
    }
    @Published var screenRulerEdgeTolerance: Int {
        didSet { UserDefaults.standard.set(screenRulerEdgeTolerance, forKey: Keys.screenRulerEdgeTolerance) }
    }

    // MARK: - Quick Access Preferences

    @Published var quickAccessEnabled: Bool {
        didSet { UserDefaults.standard.set(quickAccessEnabled, forKey: Keys.quickAccessEnabled) }
    }
    @Published var quickAccessPosition: QuickAccessPosition {
        didSet { UserDefaults.standard.set(quickAccessPosition.rawValue, forKey: Keys.quickAccessPosition) }
    }
    @Published var quickAccessOverlayScale: Double {
        didSet { UserDefaults.standard.set(quickAccessOverlayScale, forKey: Keys.quickAccessOverlayScale) }
    }
    @Published var quickAccessAutoDismissEnabled: Bool {
        didSet { UserDefaults.standard.set(quickAccessAutoDismissEnabled, forKey: Keys.quickAccessAutoDismissEnabled) }
    }
    @Published var quickAccessAutoDismissDelay: Double {
        didSet { UserDefaults.standard.set(quickAccessAutoDismissDelay, forKey: Keys.quickAccessAutoDismissDelay) }
    }
    @Published var quickAccessPauseOnHover: Bool {
        didSet { UserDefaults.standard.set(quickAccessPauseOnHover, forKey: Keys.quickAccessPauseOnHover) }
    }
    @Published var quickAccessDragDropEnabled: Bool {
        didSet { UserDefaults.standard.set(quickAccessDragDropEnabled, forKey: Keys.quickAccessDragDropEnabled) }
    }
    @Published var quickAccessOpenInFinderAfterSave: Bool {
        didSet { UserDefaults.standard.set(quickAccessOpenInFinderAfterSave, forKey: Keys.quickAccessOpenInFinderAfterSave) }
    }
    @Published var quickAccessPinZoomMode: QuickAccessPinZoomMode {
        didSet { UserDefaults.standard.set(quickAccessPinZoomMode.rawValue, forKey: Keys.quickAccessPinZoomMode) }
    }

    // MARK: - Recording & Overlays Preferences

    @Published var recordingFormat: RecordingContainerFormat {
        didSet { UserDefaults.standard.set(recordingFormat.rawValue, forKey: Keys.recordingFormat) }
    }
    @Published var recordingQuality: RecordingQualityPreset {
        didSet { UserDefaults.standard.set(recordingQuality.rawValue, forKey: Keys.recordingQuality) }
    }
    @Published var recordingMaxResolution: RecordingMaxResolution {
        didSet { UserDefaults.standard.set(recordingMaxResolution.rawValue, forKey: Keys.recordingMaxResolution) }
    }
    @Published var recordingFPS: Int {
        didSet { UserDefaults.standard.set(recordingFPS, forKey: Keys.recordingFPS) }
    }
    @Published var recordingCountdownSeconds: Int {
        didSet { UserDefaults.standard.set(recordingCountdownSeconds, forKey: Keys.recordingCountdownSeconds) }
    }
    @Published var recordingSystemAudio: Bool {
        didSet { UserDefaults.standard.set(recordingSystemAudio, forKey: Keys.recordingSystemAudio) }
    }
    @Published var recordingMicrophone: Bool {
        didSet { UserDefaults.standard.set(recordingMicrophone, forKey: Keys.recordingMicrophone) }
    }
    @Published var recordingMicrophoneDeviceID: String {
        didSet { UserDefaults.standard.set(recordingMicrophoneDeviceID, forKey: Keys.recordingMicrophoneDeviceID) }
    }
    @Published var recordingShowCursor: Bool {
        didSet { UserDefaults.standard.set(recordingShowCursor, forKey: Keys.recordingShowCursor) }
    }
    @Published var recordingRememberLastArea: Bool {
        didSet { UserDefaults.standard.set(recordingRememberLastArea, forKey: Keys.recordingRememberLastArea) }
    }
    @Published var recordingShowTimeOnMenuBar: Bool {
        didSet { UserDefaults.standard.set(recordingShowTimeOnMenuBar, forKey: Keys.recordingShowTimeOnMenuBar) }
    }
    @Published var recordingHighlightClicks: Bool {
        didSet { UserDefaults.standard.set(recordingHighlightClicks, forKey: Keys.recordingHighlightClicks) }
    }
    @Published var mouseHighlight: MouseHighlightSettings {
        didSet {
            if let data = try? JSONEncoder().encode(mouseHighlight) {
                UserDefaults.standard.set(data, forKey: Keys.mouseHighlightSettings)
            }
        }
    }
    @Published var recordingShowKeystrokes: Bool {
        didSet {
            UserDefaults.standard.set(recordingShowKeystrokes, forKey: Keys.recordingShowKeystrokes)
            if recordingShowKeystrokes && !oldValue && NSApp != nil {
                DispatchQueue.main.async {
                    CapturePermissionHelper.requestKeystrokeAccessIfNeeded(showGuideAlert: true)
                }
            }
        }
    }
    @Published var keystrokeFontSize: Double {
        didSet { UserDefaults.standard.set(keystrokeFontSize, forKey: Keys.keystrokeFontSize) }
    }
    @Published var keystrokePosition: KeystrokeOverlayPosition {
        didSet { UserDefaults.standard.set(keystrokePosition.rawValue, forKey: Keys.keystrokePosition) }
    }
    @Published var keystrokeDisplayDuration: Double {
        didSet { UserDefaults.standard.set(keystrokeDisplayDuration, forKey: Keys.keystrokeDisplayDuration) }
    }
    @Published var recordingCameraOverlay: Bool {
        didSet { UserDefaults.standard.set(recordingCameraOverlay, forKey: Keys.recordingCameraOverlay) }
    }
    @Published var recordingCameraDeviceID: String {
        didSet { UserDefaults.standard.set(recordingCameraDeviceID, forKey: Keys.recordingCameraDeviceID) }
    }
    @Published var recordingCameraShape: RecordingCameraShape {
        didSet { UserDefaults.standard.set(recordingCameraShape.rawValue, forKey: Keys.recordingCameraShape) }
    }
    @Published var recordingCameraSize: RecordingCameraSize {
        didSet { UserDefaults.standard.set(recordingCameraSize.rawValue, forKey: Keys.recordingCameraSize) }
    }
    @Published var recordingCameraMirrored: Bool {
        didSet { UserDefaults.standard.set(recordingCameraMirrored, forKey: Keys.recordingCameraMirrored) }
    }
    @Published var recordingOutputMode: RecordingOutputMode {
        didSet { UserDefaults.standard.set(recordingOutputMode.rawValue, forKey: Keys.recordingOutputMode) }
    }
    @Published var recordingStudioMode: Bool {
        didSet { UserDefaults.standard.set(recordingStudioMode, forKey: Keys.recordingStudioMode) }
    }
    @Published var recordingHoverBarFrameOrigin: String {
        didSet { UserDefaults.standard.set(recordingHoverBarFrameOrigin, forKey: Keys.recordingHoverBarFrameOrigin) }
    }
    @Published var recordingUseNativeOutput: Bool {
        didSet { UserDefaults.standard.set(recordingUseNativeOutput, forKey: Keys.recordingUseNativeOutput) }
    }
    @Published var screenshotAnnotateShowQuickAccessOnDone: Bool {
        didSet { UserDefaults.standard.set(screenshotAnnotateShowQuickAccessOnDone, forKey: Keys.screenshotAnnotateShowQuickAccessOnDone) }
    }
    @Published var screenshotAnnotateCopyOnDone: Bool {
        didSet { UserDefaults.standard.set(screenshotAnnotateCopyOnDone, forKey: Keys.screenshotAnnotateCopyOnDone) }
    }

    // MARK: - Shortcuts Preferences

    @Published var globalHotkeysEnabled: Bool {
        didSet {
            UserDefaults.standard.set(globalHotkeysEnabled, forKey: Keys.globalHotkeysEnabled)
            GlobalCaptureHotkeyManager.shared.setEnabled(globalHotkeysEnabled)
        }
    }
    @Published private(set) var customHotkeys: [String: ShortcutConfig?] = [:]
    @Published private(set) var disabledHotkeyRawIDs: Set<UInt32> = []

    // MARK: - Extended Snapzy-aligned General / Capture / MenuBar / Advanced Settings

    @Published private(set) var launchAtLoginRequiresApproval: Bool = false
    @Published private(set) var launchAtLoginLastError: String? = nil
    private var isSyncingLaunchAtLogin = false

    @Published var launchAtLogin: Bool {
        didSet {
            guard !isSyncingLaunchAtLogin, oldValue != launchAtLogin else { return }
            if #available(macOS 13.0, *) {
                launchAtLoginLastError = nil
                do {
                    let current = SMAppService.mainApp.status
                    if launchAtLogin {
                        if current != .enabled {
                            try SMAppService.mainApp.register()
                        }
                    } else {
                        if current == .enabled || current == .requiresApproval {
                            try SMAppService.mainApp.unregister()
                        }
                    }
                    let updated = SMAppService.mainApp.status
                    launchAtLoginRequiresApproval = (updated == .requiresApproval)
                    let effective = (updated == .enabled || updated == .requiresApproval)
                    if launchAtLogin != effective {
                        isSyncingLaunchAtLogin = true
                        launchAtLogin = effective
                        isSyncingLaunchAtLogin = false
                    }
                    UserDefaults.standard.set(effective, forKey: Keys.launchAtLogin)
                } catch {
                    print("Plane: SMAppService toggle error: \(error)")
                    launchAtLoginLastError = error.localizedDescription
                    let updated = SMAppService.mainApp.status
                    launchAtLoginRequiresApproval = (updated == .requiresApproval)
                    let actual = (updated == .enabled || updated == .requiresApproval)
                    if launchAtLogin != actual {
                        isSyncingLaunchAtLogin = true
                        launchAtLogin = actual
                        isSyncingLaunchAtLogin = false
                    }
                    UserDefaults.standard.set(actual, forKey: Keys.launchAtLogin)
                }
            } else {
                UserDefaults.standard.set(launchAtLogin, forKey: Keys.launchAtLogin)
            }
        }
    }
    @Published var showMenuBarIcon: Bool {
        didSet {
            guard oldValue != showMenuBarIcon else { return }
            UserDefaults.standard.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon)
            MenuBarController.shared.setStatusItemVisible(showMenuBarIcon)
        }
    }
    @Published var appAppearanceMode: String {
        didSet {
            UserDefaults.standard.set(appAppearanceMode, forKey: Keys.appAppearanceMode)
            applyAppAppearance()
        }
    }
    @Published var updateChannel: String {
        didSet { UserDefaults.standard.set(updateChannel, forKey: Keys.updateChannel) }
    }
    @Published var autoCheckUpdates: Bool {
        didSet { UserDefaults.standard.set(autoCheckUpdates, forKey: Keys.autoCheckUpdates) }
    }
    @Published var autoDownloadUpdates: Bool {
        didSet { UserDefaults.standard.set(autoDownloadUpdates, forKey: Keys.autoDownloadUpdates) }
    }

    @Published var includeOwnAppInRecording: Bool {
        didSet { UserDefaults.standard.set(includeOwnAppInRecording, forKey: Keys.includeOwnAppInRecording) }
    }
    @Published var hideDesktopIcons: Bool {
        didSet { UserDefaults.standard.set(hideDesktopIcons, forKey: Keys.hideDesktopIcons) }
    }
    @Published var hideDesktopWidgets: Bool {
        didSet { UserDefaults.standard.set(hideDesktopWidgets, forKey: Keys.hideDesktopWidgets) }
    }
    @Published var autoDetectWindowUnderCursor: Bool {
        didSet {
            UserDefaults.standard.set(autoDetectWindowUnderCursor, forKey: Keys.autoDetectWindowUnderCursor)
            if !autoDetectWindowUnderCursor { autoDetectElementUnderCursor = false }
        }
    }
    @Published var autoDetectElementUnderCursor: Bool {
        didSet { UserDefaults.standard.set(autoDetectElementUnderCursor, forKey: Keys.autoDetectElementUnderCursor) }
    }
    @Published var livePassthrough: Bool {
        didSet { UserDefaults.standard.set(livePassthrough, forKey: Keys.livePassthrough) }
    }
    @Published var backgroundCutoutAutoCrop: Bool {
        didSet { UserDefaults.standard.set(backgroundCutoutAutoCrop, forKey: Keys.backgroundCutoutAutoCrop) }
    }
    @Published var ocrSuccessNotification: Bool {
        didSet { UserDefaults.standard.set(ocrSuccessNotification, forKey: Keys.ocrSuccessNotification) }
    }
    @Published var ocrLinkDetection: Bool {
        didSet { UserDefaults.standard.set(ocrLinkDetection, forKey: Keys.ocrLinkDetection) }
    }
    @Published var organizeByMonthSubfolder: Bool {
        didSet { UserDefaults.standard.set(organizeByMonthSubfolder, forKey: Keys.organizeByMonthSubfolder) }
    }

    @Published var quickAccessHideWhenMainOpen: Bool {
        didSet { UserDefaults.standard.set(quickAccessHideWhenMainOpen, forKey: Keys.quickAccessHideWhenMainOpen) }
    }
    @Published var quickAccessTwoFingerSwipeDismiss: Bool {
        didSet { UserDefaults.standard.set(quickAccessTwoFingerSwipeDismiss, forKey: Keys.quickAccessTwoFingerSwipeDismiss) }
    }
    @Published var quickAccessAnimationStyle: String {
        didSet { UserDefaults.standard.set(quickAccessAnimationStyle, forKey: Keys.quickAccessAnimationStyle) }
    }
    @Published var quickAccessEnabledActions: Set<String> {
        didSet { UserDefaults.standard.set(Array(quickAccessEnabledActions), forKey: Keys.quickAccessEnabledActions) }
    }
    @Published var quickAccessActionOrder: [String] {
        didSet { UserDefaults.standard.set(quickAccessActionOrder, forKey: Keys.quickAccessActionOrder) }
    }
    @Published var quickAccessHideButtonLabels: Bool {
        didSet { UserDefaults.standard.set(quickAccessHideButtonLabels, forKey: Keys.quickAccessHideButtonLabels) }
    }

    var orderedEnabledQuickAccessActions: [QuickAccessActionKind] {
        quickAccessActionOrder.compactMap { id in
            guard quickAccessEnabledActions.contains(id) else { return nil }
            return QuickAccessActionKind(rawValue: id)
        }
    }

    func moveQuickAccessAction(_ id: String, offset: Int) {
        guard let idx = quickAccessActionOrder.firstIndex(of: id) else { return }
        let target = idx + offset
        guard target >= 0, target < quickAccessActionOrder.count else { return }
        quickAccessActionOrder.swapAt(idx, target)
    }

    @Published var pinnedWindowEnabledActions: Set<String> {
        didSet { UserDefaults.standard.set(Array(pinnedWindowEnabledActions), forKey: Keys.pinnedWindowEnabledActions) }
    }
    @Published var pinnedWindowActionOrder: [String] {
        didSet { UserDefaults.standard.set(pinnedWindowActionOrder, forKey: Keys.pinnedWindowActionOrder) }
    }

    var orderedEnabledPinnedWindowActions: [PinnedWindowActionKind] {
        pinnedWindowActionOrder.compactMap { id in
            guard pinnedWindowEnabledActions.contains(id) else { return nil }
            return PinnedWindowActionKind(rawValue: id)
        }
    }

    func movePinnedWindowAction(_ id: String, offset: Int) {
        guard let idx = pinnedWindowActionOrder.firstIndex(of: id) else { return }
        let target = idx + offset
        guard target >= 0, target < pinnedWindowActionOrder.count else { return }
        pinnedWindowActionOrder.swapAt(idx, target)
    }

    @Published var recordingDimNonSelectedArea: Bool {
        didSet { UserDefaults.standard.set(recordingDimNonSelectedArea, forKey: Keys.recordingDimNonSelectedArea) }
    }
    @Published var recordingHoverBarVisible: Bool {
        didSet { UserDefaults.standard.set(recordingHoverBarVisible, forKey: Keys.recordingHoverBarVisible) }
    }

    @Published var menuBarIconSymbol: String {
        didSet {
            UserDefaults.standard.set(menuBarIconSymbol, forKey: Keys.menuBarIconSymbol)
            MenuBarController.shared.refreshStatusItemIcon()
        }
    }
    @Published var menuBarShowMainEntry: Bool {
        didSet { UserDefaults.standard.set(menuBarShowMainEntry, forKey: Keys.menuBarShowMainEntry) }
    }
    @Published var menuBarShowScreenshotGroup: Bool {
        didSet { UserDefaults.standard.set(menuBarShowScreenshotGroup, forKey: Keys.menuBarShowScreenshotGroup) }
    }
    @Published var menuBarShowRecordingGroup: Bool {
        didSet { UserDefaults.standard.set(menuBarShowRecordingGroup, forKey: Keys.menuBarShowRecordingGroup) }
    }
    @Published var menuBarShowToolsRow: Bool {
        didSet { UserDefaults.standard.set(menuBarShowToolsRow, forKey: Keys.menuBarShowToolsRow) }
    }
    @Published var menuBarShowRecentHistory: Bool {
        didSet { UserDefaults.standard.set(menuBarShowRecentHistory, forKey: Keys.menuBarShowRecentHistory) }
    }
    @Published var menuBarCompactHistoryInBottomBar: Bool {
        didSet { UserDefaults.standard.set(menuBarCompactHistoryInBottomBar, forKey: Keys.menuBarCompactHistoryInBottomBar) }
    }
    @Published var menuBarShowQuickPrefs: Bool {
        didSet { UserDefaults.standard.set(menuBarShowQuickPrefs, forKey: Keys.menuBarShowQuickPrefs) }
    }
    @Published var menuBarShowHistoryEntryButton: Bool {
        didSet { UserDefaults.standard.set(menuBarShowHistoryEntryButton, forKey: Keys.menuBarShowHistoryEntryButton) }
    }
    @Published var menuBarIndependentEnabledActions: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(menuBarIndependentEnabledActions), forKey: Keys.menuBarIndependentEnabledActions)
        }
    }
    @Published var menuBarIndependentActionOrder: [String] {
        didSet {
            UserDefaults.standard.set(menuBarIndependentActionOrder, forKey: Keys.menuBarIndependentActionOrder)
        }
    }

    /// 底部独立按钮栏当前展示与可排序的项（当开启「收起横向缩略图并放入下方按钮栏」时纳入「历史记录」按钮）
    var activeMenuBarBottomActionOrder: [String] {
        menuBarIndependentActionOrder.filter { id in
            if id == MenuBarIndependentActionKind.captureHistory.rawValue {
                return menuBarShowRecentHistory && menuBarCompactHistoryInBottomBar
            }
            return true
        }
    }

    var orderedEnabledMenuBarIndependentActions: [MenuBarIndependentActionKind] {
        activeMenuBarBottomActionOrder.compactMap { id in
            guard menuBarIndependentEnabledActions.contains(id) else { return nil }
            return MenuBarIndependentActionKind(rawValue: id)
        }
    }

    func moveMenuBarIndependentAction(_ id: String, offset: Int) {
        let visible = activeMenuBarBottomActionOrder
        guard let visibleIdx = visible.firstIndex(of: id) else { return }
        let targetVisibleIdx = visibleIdx + offset
        guard targetVisibleIdx >= 0 && targetVisibleIdx < visible.count else { return }
        let neighborID = visible[targetVisibleIdx]
        guard let idxA = menuBarIndependentActionOrder.firstIndex(of: id),
              let idxB = menuBarIndependentActionOrder.firstIndex(of: neighborID) else { return }
        var copy = menuBarIndependentActionOrder
        copy.swapAt(idxA, idxB)
        menuBarIndependentActionOrder = copy
    }

    @Published var enableInPlaceScreenshotAnnotation: Bool {
        didSet { UserDefaults.standard.set(enableInPlaceScreenshotAnnotation, forKey: Keys.enableInPlaceScreenshotAnnotation) }
    }
    @Published var menuBarToolAreaScreenshot: Bool {
        didSet { UserDefaults.standard.set(menuBarToolAreaScreenshot, forKey: Keys.menuBarToolAreaScreenshot) }
    }
    @Published var menuBarToolAnnotatedScreenshot: Bool {
        didSet { UserDefaults.standard.set(menuBarToolAnnotatedScreenshot, forKey: Keys.menuBarToolAnnotatedScreenshot) }
    }
    @Published var menuBarToolActiveWindowScreenshot: Bool {
        didSet { UserDefaults.standard.set(menuBarToolActiveWindowScreenshot, forKey: Keys.menuBarToolActiveWindowScreenshot) }
    }
    @Published var menuBarToolWindowScreenshot: Bool {
        didSet { UserDefaults.standard.set(menuBarToolWindowScreenshot, forKey: Keys.menuBarToolWindowScreenshot) }
    }
    @Published var menuBarToolFullscreenScreenshot: Bool {
        didSet { UserDefaults.standard.set(menuBarToolFullscreenScreenshot, forKey: Keys.menuBarToolFullscreenScreenshot) }
    }
    @Published var menuBarToolTimedScreenshot: Bool {
        didSet { UserDefaults.standard.set(menuBarToolTimedScreenshot, forKey: Keys.menuBarToolTimedScreenshot) }
    }
    @Published var menuBarToolScrollingCapture: Bool {
        didSet { UserDefaults.standard.set(menuBarToolScrollingCapture, forKey: Keys.menuBarToolScrollingCapture) }
    }
    @Published var menuBarToolRepeatAreaScreenshot: Bool {
        didSet { UserDefaults.standard.set(menuBarToolRepeatAreaScreenshot, forKey: Keys.menuBarToolRepeatAreaScreenshot) }
    }
    @Published var menuBarToolOCR: Bool {
        didSet { UserDefaults.standard.set(menuBarToolOCR, forKey: Keys.menuBarToolOCR) }
    }
    @Published var menuBarToolColorPicker: Bool {
        didSet { UserDefaults.standard.set(menuBarToolColorPicker, forKey: Keys.menuBarToolColorPicker) }
    }
    @Published var menuBarToolScreenRuler: Bool {
        didSet { UserDefaults.standard.set(menuBarToolScreenRuler, forKey: Keys.menuBarToolScreenRuler) }
    }
    @Published var menuBarToolCollage: Bool {
        didSet { UserDefaults.standard.set(menuBarToolCollage, forKey: Keys.menuBarToolCollage) }
    }
    @Published var menuBarToolAreaRecording: Bool {
        didSet { UserDefaults.standard.set(menuBarToolAreaRecording, forKey: Keys.menuBarToolAreaRecording) }
    }
    @Published var menuBarToolWindowRecording: Bool {
        didSet { UserDefaults.standard.set(menuBarToolWindowRecording, forKey: Keys.menuBarToolWindowRecording) }
    }
    @Published var menuBarToolFullscreenRecording: Bool {
        didSet { UserDefaults.standard.set(menuBarToolFullscreenRecording, forKey: Keys.menuBarToolFullscreenRecording) }
    }

    @Published var urlSchemeEnabled: Bool {
        didSet { UserDefaults.standard.set(urlSchemeEnabled, forKey: Keys.urlSchemeEnabled) }
    }
    @Published var diagnosticsEnabled: Bool {
        didSet { UserDefaults.standard.set(diagnosticsEnabled, forKey: Keys.diagnosticsEnabled) }
    }
    @Published var diagnosticsRetentionDays: Int {
        didSet { UserDefaults.standard.set(diagnosticsRetentionDays, forKey: Keys.diagnosticsRetentionDays) }
    }

    // MARK: - Init

    private init() {
        let d = UserDefaults.standard

        imageFormat = CaptureImageFormat(rawValue: d.string(forKey: Keys.imageFormat) ?? "") ?? .png
        jpegQuality = (d.object(forKey: Keys.jpegQuality) as? Double).map { min(max($0, 0.5), 1.0) } ?? 0.92
        clipboardPolicy = ClipboardCopyPolicy(rawValue: d.string(forKey: Keys.clipboardPolicy) ?? "") ?? .fileAndImage

        if let savedPath = d.string(forKey: Keys.exportDirectoryPath), !savedPath.isEmpty {
            exportDirectoryURL = URL(fileURLWithPath: savedPath, isDirectory: true)
        } else {
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
            exportDirectoryURL = desktop
        }

        captureHistorySourceFolderPaths = d.stringArray(forKey: Keys.captureHistorySourceFolderPaths) ?? []

        screenshotFileNameTemplate = d.string(forKey: Keys.screenshotFileNameTemplate) ?? CaptureOutputKind.screenshot.defaultTemplate
        recordingFileNameTemplate = d.string(forKey: Keys.recordingFileNameTemplate) ?? CaptureOutputKind.recording.defaultTemplate

        freezeScreenOnArea = d.object(forKey: Keys.freezeScreenOnArea) as? Bool ?? true
        showSelectionAreaOverlay = d.object(forKey: Keys.showSelectionAreaOverlay) as? Bool ?? true
        areaWindowHighlightStyle = AreaWindowHighlightStyle(rawValue: d.string(forKey: Keys.areaWindowHighlightStyle) ?? "") ?? .borderOnly
        includeWindowShadow = d.object(forKey: Keys.includeWindowShadow) as? Bool ?? true
        showCursorInScreenshot = d.object(forKey: Keys.showCursorInScreenshot) as? Bool ?? false
        includeOwnAppInCapture = d.object(forKey: Keys.includeOwnAppInCapture) as? Bool ?? false
        includePinnedWindowsInCapture = d.object(forKey: Keys.includePinnedWindowsInCapture) as? Bool ?? true
        playCaptureSound = d.object(forKey: Keys.playSound) as? Bool ?? true
        delaySeconds = d.object(forKey: Keys.delaySeconds) as? Int ?? 3
        scrollingCaptureShowHints = d.object(forKey: Keys.scrollingCaptureShowHints) as? Bool ?? true
        showMagnifierByDefault = d.object(forKey: Keys.showMagnifierByDefault) as? Bool ?? false
        reverseMagnifierZoomDirection = d.object(forKey: Keys.reverseMagnifierZoomDirection) as? Bool ?? false
        showMagnifierColorPanel = d.object(forKey: Keys.showMagnifierColorPanel) as? Bool ?? false
        magnifierSize = MagnifierSizeOption(rawValue: d.string(forKey: Keys.magnifierSize) ?? "") ?? .defaultValue
        colorPickerFormat = ColorPickerFormat(rawValue: d.string(forKey: Keys.colorPickerFormat) ?? "") ?? .hex
        screenRulerUnit = ScreenRulerUnit(rawValue: d.string(forKey: Keys.screenRulerUnit) ?? "") ?? .points
        screenRulerEdgeTolerance = (d.object(forKey: Keys.screenRulerEdgeTolerance) as? Int).map { min(max($0, 1), 24) } ?? 6

        quickAccessEnabled = d.object(forKey: Keys.quickAccessEnabled) as? Bool ?? true
        quickAccessPosition = QuickAccessPosition(rawValue: d.string(forKey: Keys.quickAccessPosition) ?? "") ?? .bottomRight
        quickAccessOverlayScale = (d.object(forKey: Keys.quickAccessOverlayScale) as? Double).map { min(max($0, 0.75), 1.35) } ?? 0.9
        quickAccessAutoDismissEnabled = d.object(forKey: Keys.quickAccessAutoDismissEnabled) as? Bool ?? true
        quickAccessAutoDismissDelay = (d.object(forKey: Keys.quickAccessAutoDismissDelay) as? Double).map { min(max($0, 3.0), 30.0) } ?? 8.0
        quickAccessPauseOnHover = d.object(forKey: Keys.quickAccessPauseOnHover) as? Bool ?? true
        quickAccessDragDropEnabled = d.object(forKey: Keys.quickAccessDragDropEnabled) as? Bool ?? true
        quickAccessOpenInFinderAfterSave = d.object(forKey: Keys.quickAccessOpenInFinderAfterSave) as? Bool ?? false
        quickAccessPinZoomMode = QuickAccessPinZoomMode(rawValue: d.string(forKey: Keys.quickAccessPinZoomMode) ?? "") ?? .windowFollowsImage

        recordingFormat = RecordingContainerFormat(rawValue: d.string(forKey: Keys.recordingFormat) ?? "") ?? .mov
        recordingQuality = RecordingQualityPreset(rawValue: d.string(forKey: Keys.recordingQuality) ?? "") ?? .high
        recordingMaxResolution = RecordingMaxResolution(rawValue: d.string(forKey: Keys.recordingMaxResolution) ?? "") ?? .auto
        let savedFPS = d.integer(forKey: Keys.recordingFPS)
        recordingFPS = savedFPS == 60 ? 60 : 30
        recordingCountdownSeconds = d.object(forKey: Keys.recordingCountdownSeconds) as? Int ?? 3
        recordingSystemAudio = d.object(forKey: Keys.recordingSystemAudio) as? Bool ?? true
        recordingMicrophone = d.object(forKey: Keys.recordingMicrophone) as? Bool ?? false
        recordingMicrophoneDeviceID = d.string(forKey: Keys.recordingMicrophoneDeviceID) ?? RecordingMicrophoneDevice.systemDefaultID
        recordingShowCursor = d.object(forKey: Keys.recordingShowCursor) as? Bool ?? true
        recordingRememberLastArea = d.object(forKey: Keys.recordingRememberLastArea) as? Bool ?? true
        recordingShowTimeOnMenuBar = d.object(forKey: Keys.recordingShowTimeOnMenuBar) as? Bool ?? true
        recordingHighlightClicks = d.object(forKey: Keys.recordingHighlightClicks) as? Bool ?? true

        if let data = d.data(forKey: Keys.mouseHighlightSettings),
           let decoded = try? JSONDecoder().decode(MouseHighlightSettings.self, from: data) {
            mouseHighlight = decoded
        } else {
            mouseHighlight = .default
        }

        recordingShowKeystrokes = d.object(forKey: Keys.recordingShowKeystrokes) as? Bool ?? false
        keystrokeFontSize = (d.object(forKey: Keys.keystrokeFontSize) as? Double).map { min(max($0, 12), 32) } ?? 16
        keystrokePosition = KeystrokeOverlayPosition(rawValue: d.string(forKey: Keys.keystrokePosition) ?? "") ?? .bottomCenter
        keystrokeDisplayDuration = (d.object(forKey: Keys.keystrokeDisplayDuration) as? Double).map { min(max($0, 0.5), 5.0) } ?? 1.5

        recordingCameraOverlay = d.object(forKey: Keys.recordingCameraOverlay) as? Bool ?? false
        recordingCameraDeviceID = d.string(forKey: Keys.recordingCameraDeviceID) ?? "system-default"
        recordingCameraShape = RecordingCameraShape.fromStored(d.string(forKey: Keys.recordingCameraShape))
        recordingCameraSize = RecordingCameraSize(rawValue: d.string(forKey: Keys.recordingCameraSize) ?? "") ?? .medium
        recordingCameraMirrored = d.object(forKey: Keys.recordingCameraMirrored) as? Bool ?? false
        recordingOutputMode = RecordingOutputMode(rawValue: d.string(forKey: Keys.recordingOutputMode) ?? "") ?? .video
        recordingStudioMode = d.object(forKey: Keys.recordingStudioMode) as? Bool ?? false
        recordingHoverBarFrameOrigin = d.string(forKey: Keys.recordingHoverBarFrameOrigin) ?? ""
        recordingUseNativeOutput = false
        screenshotAnnotateShowQuickAccessOnDone = d.object(forKey: Keys.screenshotAnnotateShowQuickAccessOnDone) as? Bool ?? true
        screenshotAnnotateCopyOnDone = d.object(forKey: Keys.screenshotAnnotateCopyOnDone) as? Bool ?? true

        globalHotkeysEnabled = d.object(forKey: Keys.globalHotkeysEnabled) as? Bool ?? true

        if #available(macOS 13.0, *) {
            let status = SMAppService.mainApp.status
            launchAtLogin = (status == .enabled || status == .requiresApproval)
            launchAtLoginRequiresApproval = (status == .requiresApproval)
        } else {
            launchAtLogin = d.object(forKey: Keys.launchAtLogin) as? Bool ?? false
            launchAtLoginRequiresApproval = false
        }
        showMenuBarIcon = d.object(forKey: Keys.showMenuBarIcon) as? Bool ?? true
        appAppearanceMode = d.string(forKey: Keys.appAppearanceMode) ?? "system"
        updateChannel = d.string(forKey: Keys.updateChannel) ?? "stable"
        autoCheckUpdates = d.object(forKey: Keys.autoCheckUpdates) as? Bool ?? true
        autoDownloadUpdates = d.object(forKey: Keys.autoDownloadUpdates) as? Bool ?? true

        includeOwnAppInRecording = d.object(forKey: Keys.includeOwnAppInRecording) as? Bool ?? false
        hideDesktopIcons = d.object(forKey: Keys.hideDesktopIcons) as? Bool ?? false
        hideDesktopWidgets = d.object(forKey: Keys.hideDesktopWidgets) as? Bool ?? false
        autoDetectWindowUnderCursor = d.object(forKey: Keys.autoDetectWindowUnderCursor) as? Bool ?? true
        autoDetectElementUnderCursor = d.object(forKey: Keys.autoDetectElementUnderCursor) as? Bool ?? false
        livePassthrough = d.object(forKey: Keys.livePassthrough) as? Bool ?? false
        backgroundCutoutAutoCrop = d.object(forKey: Keys.backgroundCutoutAutoCrop) as? Bool ?? true
        ocrSuccessNotification = d.object(forKey: Keys.ocrSuccessNotification) as? Bool ?? true
        ocrLinkDetection = d.object(forKey: Keys.ocrLinkDetection) as? Bool ?? true
        organizeByMonthSubfolder = d.object(forKey: Keys.organizeByMonthSubfolder) as? Bool ?? true

        quickAccessHideWhenMainOpen = d.object(forKey: Keys.quickAccessHideWhenMainOpen) as? Bool ?? false
        quickAccessTwoFingerSwipeDismiss = d.object(forKey: Keys.quickAccessTwoFingerSwipeDismiss) as? Bool ?? true
        quickAccessAnimationStyle = d.string(forKey: Keys.quickAccessAnimationStyle) ?? "slide"
        if let savedActions = d.stringArray(forKey: Keys.quickAccessEnabledActions) {
            quickAccessEnabledActions = Set(savedActions)
        } else {
            quickAccessEnabledActions = QuickAccessActionKind.defaultEnabled
        }
        if let savedOrder = d.stringArray(forKey: Keys.quickAccessActionOrder) {
            var sanitized = savedOrder.filter { QuickAccessActionKind(rawValue: $0) != nil }
            for id in QuickAccessActionKind.defaultOrder where !sanitized.contains(id) {
                sanitized.append(id)
            }
            quickAccessActionOrder = sanitized
        } else {
            quickAccessActionOrder = QuickAccessActionKind.defaultOrder
        }
        quickAccessHideButtonLabels = d.object(forKey: Keys.quickAccessHideButtonLabels) as? Bool ?? false

        if let savedPinActions = d.stringArray(forKey: Keys.pinnedWindowEnabledActions) {
            var actions = Set(savedPinActions)
            if !d.bool(forKey: "LiteView.pinnedWindow.migratedExtraActionsV1") {
                actions.formUnion(["copy", "save", "open", "delete"])
                d.set(true, forKey: "LiteView.pinnedWindow.migratedExtraActionsV1")
                d.set(Array(actions), forKey: Keys.pinnedWindowEnabledActions)
            }
            pinnedWindowEnabledActions = actions
        } else {
            pinnedWindowEnabledActions = PinnedWindowActionKind.defaultEnabled
            d.set(true, forKey: "LiteView.pinnedWindow.migratedExtraActionsV1")
        }
        if let savedPinOrder = d.stringArray(forKey: Keys.pinnedWindowActionOrder) {
            var sanitized = savedPinOrder.filter { PinnedWindowActionKind(rawValue: $0) != nil }
            let missing = PinnedWindowActionKind.defaultOrder.filter { !sanitized.contains($0) }
            if !missing.isEmpty {
                if let closeIdx = sanitized.firstIndex(of: "close") {
                    sanitized.insert(contentsOf: missing, at: closeIdx)
                } else {
                    sanitized.append(contentsOf: missing)
                }
            }
            pinnedWindowActionOrder = sanitized
        } else {
            pinnedWindowActionOrder = PinnedWindowActionKind.defaultOrder
        }

        recordingDimNonSelectedArea = d.object(forKey: Keys.recordingDimNonSelectedArea) as? Bool ?? true
        recordingHoverBarVisible = d.object(forKey: Keys.recordingHoverBarVisible) as? Bool ?? true

        let migratedBrandIconKey = "LiteView.menuBar.migratedToBrandIconV1"
        if !d.bool(forKey: migratedBrandIconKey) {
            d.set(true, forKey: migratedBrandIconKey)
            d.set(LiteViewBrandIcon.customMenuBarIconID, forKey: Keys.menuBarIconSymbol)
            menuBarIconSymbol = LiteViewBrandIcon.customMenuBarIconID
        } else {
            menuBarIconSymbol = d.string(forKey: Keys.menuBarIconSymbol) ?? LiteViewBrandIcon.customMenuBarIconID
        }
        menuBarShowMainEntry = d.object(forKey: Keys.menuBarShowMainEntry) as? Bool ?? true
        menuBarShowScreenshotGroup = d.object(forKey: Keys.menuBarShowScreenshotGroup) as? Bool ?? true
        menuBarShowRecordingGroup = d.object(forKey: Keys.menuBarShowRecordingGroup) as? Bool ?? true
        menuBarShowToolsRow = d.object(forKey: Keys.menuBarShowToolsRow) as? Bool ?? true
        menuBarShowRecentHistory = d.object(forKey: Keys.menuBarShowRecentHistory) as? Bool ?? true
        menuBarCompactHistoryInBottomBar = d.object(forKey: Keys.menuBarCompactHistoryInBottomBar) as? Bool ?? false
        menuBarShowQuickPrefs = d.object(forKey: Keys.menuBarShowQuickPrefs) as? Bool ?? true
        let initialShowHistoryBtn = d.object(forKey: Keys.menuBarShowHistoryEntryButton) as? Bool ?? true
        menuBarShowHistoryEntryButton = initialShowHistoryBtn
        if let savedMenuBarActions = d.stringArray(forKey: Keys.menuBarIndependentEnabledActions) {
            var set = Set(savedMenuBarActions)
            let hadOrder = d.stringArray(forKey: Keys.menuBarIndependentActionOrder) ?? []
            if !hadOrder.contains(MenuBarIndependentActionKind.captureHistory.rawValue) && initialShowHistoryBtn {
                set.insert(MenuBarIndependentActionKind.captureHistory.rawValue)
            }
            menuBarIndependentEnabledActions = set
        } else {
            menuBarIndependentEnabledActions = MenuBarIndependentActionKind.defaultEnabled
        }
        if let savedMenuBarOrder = d.stringArray(forKey: Keys.menuBarIndependentActionOrder) {
            var sanitized = savedMenuBarOrder.filter { MenuBarIndependentActionKind(rawValue: $0) != nil }
            for id in MenuBarIndependentActionKind.defaultOrder where !sanitized.contains(id) {
                if id == MenuBarIndependentActionKind.captureHistory.rawValue {
                    sanitized.insert(id, at: 0)
                } else {
                    sanitized.append(id)
                }
            }
            menuBarIndependentActionOrder = sanitized
        } else {
            menuBarIndependentActionOrder = MenuBarIndependentActionKind.defaultOrder
        }

        enableInPlaceScreenshotAnnotation = d.object(forKey: Keys.enableInPlaceScreenshotAnnotation) as? Bool ?? false
        menuBarToolAreaScreenshot = d.object(forKey: Keys.menuBarToolAreaScreenshot) as? Bool ?? true
        menuBarToolAnnotatedScreenshot = d.object(forKey: Keys.menuBarToolAnnotatedScreenshot) as? Bool ?? true
        menuBarToolActiveWindowScreenshot = d.object(forKey: Keys.menuBarToolActiveWindowScreenshot) as? Bool ?? true
        menuBarToolWindowScreenshot = d.object(forKey: Keys.menuBarToolWindowScreenshot) as? Bool ?? true
        menuBarToolFullscreenScreenshot = d.object(forKey: Keys.menuBarToolFullscreenScreenshot) as? Bool ?? true
        menuBarToolTimedScreenshot = d.object(forKey: Keys.menuBarToolTimedScreenshot) as? Bool ?? true
        menuBarToolScrollingCapture = d.object(forKey: Keys.menuBarToolScrollingCapture) as? Bool ?? true
        menuBarToolRepeatAreaScreenshot = d.object(forKey: Keys.menuBarToolRepeatAreaScreenshot) as? Bool ?? true
        menuBarToolOCR = d.object(forKey: Keys.menuBarToolOCR) as? Bool ?? true
        menuBarToolColorPicker = d.object(forKey: Keys.menuBarToolColorPicker) as? Bool ?? true
        menuBarToolScreenRuler = d.object(forKey: Keys.menuBarToolScreenRuler) as? Bool ?? true
        menuBarToolCollage = d.object(forKey: Keys.menuBarToolCollage) as? Bool ?? true
        menuBarToolAreaRecording = d.object(forKey: Keys.menuBarToolAreaRecording) as? Bool ?? true
        menuBarToolWindowRecording = d.object(forKey: Keys.menuBarToolWindowRecording) as? Bool ?? true
        menuBarToolFullscreenRecording = d.object(forKey: Keys.menuBarToolFullscreenRecording) as? Bool ?? true

        urlSchemeEnabled = d.object(forKey: Keys.urlSchemeEnabled) as? Bool ?? true
        diagnosticsEnabled = d.object(forKey: Keys.diagnosticsEnabled) as? Bool ?? true
        diagnosticsRetentionDays = (d.object(forKey: Keys.diagnosticsRetentionDays) as? Int).map { min(max($0, 1), 30) } ?? 7

        loadAfterCaptureMatrix()
        loadHotkeyOverrides()
        applyAppAppearance()
    }

    func applyAppAppearance() {
        guard let app = NSApp else { return }
        switch appAppearanceMode {
        case "light":
            app.appearance = NSAppearance(named: .aqua)
        case "dark":
            app.appearance = NSAppearance(named: .darkAqua)
        default:
            app.appearance = nil
        }
    }

    func resetMenuBarDefaults() {
        showMenuBarIcon = true
        menuBarIconSymbol = LiteViewBrandIcon.customMenuBarIconID
        recordingShowTimeOnMenuBar = true
        menuBarShowMainEntry = true
        menuBarShowScreenshotGroup = true
        menuBarShowRecordingGroup = true
        menuBarShowToolsRow = true
        menuBarShowRecentHistory = true
        menuBarCompactHistoryInBottomBar = false
        menuBarShowQuickPrefs = true
        menuBarShowHistoryEntryButton = true
        menuBarIndependentEnabledActions = MenuBarIndependentActionKind.defaultEnabled
        menuBarIndependentActionOrder = MenuBarIndependentActionKind.defaultOrder
        menuBarToolAreaScreenshot = true
        menuBarToolAnnotatedScreenshot = true
        menuBarToolActiveWindowScreenshot = true
        menuBarToolWindowScreenshot = true
        menuBarToolFullscreenScreenshot = true
        menuBarToolTimedScreenshot = true
        menuBarToolScrollingCapture = true
        menuBarToolRepeatAreaScreenshot = true
        menuBarToolOCR = true
        menuBarToolColorPicker = true
        menuBarToolScreenRuler = true
        menuBarToolCollage = true
        menuBarToolAreaRecording = true
        menuBarToolWindowRecording = true
        menuBarToolFullscreenRecording = true
    }

    func resetQuickAccessActionDefaults() {
        quickAccessEnabledActions = QuickAccessActionKind.defaultEnabled
        quickAccessActionOrder = QuickAccessActionKind.defaultOrder
        quickAccessHideButtonLabels = false
    }

    func resetPinnedWindowActionDefaults() {
        pinnedWindowEnabledActions = PinnedWindowActionKind.defaultEnabled
        pinnedWindowActionOrder = PinnedWindowActionKind.defaultOrder
    }

    func exportConfiguration(to url: URL) throws {
        let all = UserDefaults.standard.dictionaryRepresentation().filter { $0.key.hasPrefix("LiteView.") }
        let data = try PropertyListSerialization.data(fromPropertyList: all, format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
    }

    static let preferencesDidReloadNotification = Notification.Name("LiteView.CapturePreferencesDidReload")

    private static let machineSpecificConfigKeys: Set<String> = [
        "LiteView.captureHistoryURLs",
        Keys.exportDirectoryPath,
        Keys.lastAreaRect,
        Keys.lastRecordingAreaRect,
        Keys.captureHistorySourceFolderPaths,
        Keys.recordingHoverBarFrameOrigin,
        Keys.recordingCameraDeviceID,
        Keys.recordingMicrophoneDeviceID
    ]

    private static func isValidImportedPlistValue(_ value: Any) -> Bool {
        switch value {
        case is Bool, is Int, is Double, is Float, is String, is Data, is Date:
            return true
        case let arr as [Any]:
            return arr.allSatisfy { isValidImportedPlistValue($0) }
        case let dict as [String: Any]:
            return dict.values.allSatisfy { isValidImportedPlistValue($0) }
        default:
            return false
        }
    }

    func importConfiguration(from url: URL) throws {
        let data = try Data(contentsOf: url)
        guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw NSError(domain: "LiteViewConfig", code: 1, userInfo: [NSLocalizedDescriptionKey: "无效的配置文件格式"])
        }
        let d = UserDefaults.standard
        for (k, v) in plist where k.hasPrefix("LiteView.") {
            guard !Self.machineSpecificConfigKeys.contains(k) else { continue }
            guard Self.isValidImportedPlistValue(v) else { continue }
            d.set(v, forKey: k)
        }
        reloadFromUserDefaults()
        NotificationCenter.default.post(name: Self.preferencesDidReloadNotification, object: self)
    }

    func reloadFromUserDefaults() {
        let d = UserDefaults.standard

        imageFormat = CaptureImageFormat(rawValue: d.string(forKey: Keys.imageFormat) ?? "") ?? .png
        jpegQuality = (d.object(forKey: Keys.jpegQuality) as? Double).map { min(max($0, 0.5), 1.0) } ?? 0.92
        clipboardPolicy = ClipboardCopyPolicy(rawValue: d.string(forKey: Keys.clipboardPolicy) ?? "") ?? .fileAndImage
        screenshotFileNameTemplate = d.string(forKey: Keys.screenshotFileNameTemplate) ?? CaptureOutputKind.screenshot.defaultTemplate
        recordingFileNameTemplate = d.string(forKey: Keys.recordingFileNameTemplate) ?? CaptureOutputKind.recording.defaultTemplate

        freezeScreenOnArea = d.object(forKey: Keys.freezeScreenOnArea) as? Bool ?? true
        showSelectionAreaOverlay = d.object(forKey: Keys.showSelectionAreaOverlay) as? Bool ?? true
        areaWindowHighlightStyle = AreaWindowHighlightStyle(rawValue: d.string(forKey: Keys.areaWindowHighlightStyle) ?? "") ?? .borderOnly
        includeWindowShadow = d.object(forKey: Keys.includeWindowShadow) as? Bool ?? true
        showCursorInScreenshot = d.object(forKey: Keys.showCursorInScreenshot) as? Bool ?? false
        includeOwnAppInCapture = d.object(forKey: Keys.includeOwnAppInCapture) as? Bool ?? false
        includePinnedWindowsInCapture = d.object(forKey: Keys.includePinnedWindowsInCapture) as? Bool ?? true
        playCaptureSound = d.object(forKey: Keys.playSound) as? Bool ?? true
        delaySeconds = d.object(forKey: Keys.delaySeconds) as? Int ?? 3
        scrollingCaptureShowHints = d.object(forKey: Keys.scrollingCaptureShowHints) as? Bool ?? true
        showMagnifierByDefault = d.object(forKey: Keys.showMagnifierByDefault) as? Bool ?? false
        reverseMagnifierZoomDirection = d.object(forKey: Keys.reverseMagnifierZoomDirection) as? Bool ?? false
        showMagnifierColorPanel = d.object(forKey: Keys.showMagnifierColorPanel) as? Bool ?? false
        magnifierSize = MagnifierSizeOption(rawValue: d.string(forKey: Keys.magnifierSize) ?? "") ?? .defaultValue
        colorPickerFormat = ColorPickerFormat(rawValue: d.string(forKey: Keys.colorPickerFormat) ?? "") ?? .hex
        screenRulerUnit = ScreenRulerUnit(rawValue: d.string(forKey: Keys.screenRulerUnit) ?? "") ?? .points
        screenRulerEdgeTolerance = (d.object(forKey: Keys.screenRulerEdgeTolerance) as? Int).map { min(max($0, 1), 24) } ?? 6

        quickAccessEnabled = d.object(forKey: Keys.quickAccessEnabled) as? Bool ?? true
        quickAccessPosition = QuickAccessPosition(rawValue: d.string(forKey: Keys.quickAccessPosition) ?? "") ?? .bottomRight
        quickAccessOverlayScale = (d.object(forKey: Keys.quickAccessOverlayScale) as? Double).map { min(max($0, 0.75), 1.35) } ?? 0.9
        quickAccessAutoDismissEnabled = d.object(forKey: Keys.quickAccessAutoDismissEnabled) as? Bool ?? true
        quickAccessAutoDismissDelay = (d.object(forKey: Keys.quickAccessAutoDismissDelay) as? Double).map { min(max($0, 3.0), 30.0) } ?? 8.0
        quickAccessPauseOnHover = d.object(forKey: Keys.quickAccessPauseOnHover) as? Bool ?? true
        quickAccessDragDropEnabled = d.object(forKey: Keys.quickAccessDragDropEnabled) as? Bool ?? true
        quickAccessOpenInFinderAfterSave = d.object(forKey: Keys.quickAccessOpenInFinderAfterSave) as? Bool ?? false
        quickAccessPinZoomMode = QuickAccessPinZoomMode(rawValue: d.string(forKey: Keys.quickAccessPinZoomMode) ?? "") ?? .windowFollowsImage
        quickAccessHideWhenMainOpen = d.object(forKey: Keys.quickAccessHideWhenMainOpen) as? Bool ?? false
        quickAccessTwoFingerSwipeDismiss = d.object(forKey: Keys.quickAccessTwoFingerSwipeDismiss) as? Bool ?? true
        quickAccessAnimationStyle = d.string(forKey: Keys.quickAccessAnimationStyle) ?? "slide"
        if let savedActions = d.stringArray(forKey: Keys.quickAccessEnabledActions) {
            quickAccessEnabledActions = Set(savedActions)
        }
        if let savedOrder = d.stringArray(forKey: Keys.quickAccessActionOrder) {
            var sanitized = savedOrder.filter { QuickAccessActionKind(rawValue: $0) != nil }
            for id in QuickAccessActionKind.defaultOrder where !sanitized.contains(id) {
                sanitized.append(id)
            }
            quickAccessActionOrder = sanitized
        }
        quickAccessHideButtonLabels = d.object(forKey: Keys.quickAccessHideButtonLabels) as? Bool ?? false
        if let savedPinActions = d.stringArray(forKey: Keys.pinnedWindowEnabledActions) {
            pinnedWindowEnabledActions = Set(savedPinActions)
        }
        if let savedPinOrder = d.stringArray(forKey: Keys.pinnedWindowActionOrder) {
            var sanitized = savedPinOrder.filter { PinnedWindowActionKind(rawValue: $0) != nil }
            for id in PinnedWindowActionKind.defaultOrder where !sanitized.contains(id) {
                sanitized.append(id)
            }
            pinnedWindowActionOrder = sanitized
        }

        recordingFormat = RecordingContainerFormat(rawValue: d.string(forKey: Keys.recordingFormat) ?? "") ?? .mov
        recordingQuality = RecordingQualityPreset(rawValue: d.string(forKey: Keys.recordingQuality) ?? "") ?? .high
        recordingMaxResolution = RecordingMaxResolution(rawValue: d.string(forKey: Keys.recordingMaxResolution) ?? "") ?? .auto
        let savedFPS = d.integer(forKey: Keys.recordingFPS)
        recordingFPS = savedFPS == 60 ? 60 : 30
        recordingCountdownSeconds = d.object(forKey: Keys.recordingCountdownSeconds) as? Int ?? 3
        recordingSystemAudio = d.object(forKey: Keys.recordingSystemAudio) as? Bool ?? true
        recordingMicrophone = d.object(forKey: Keys.recordingMicrophone) as? Bool ?? false
        recordingShowCursor = d.object(forKey: Keys.recordingShowCursor) as? Bool ?? true
        recordingRememberLastArea = d.object(forKey: Keys.recordingRememberLastArea) as? Bool ?? true
        recordingShowTimeOnMenuBar = d.object(forKey: Keys.recordingShowTimeOnMenuBar) as? Bool ?? true
        recordingHighlightClicks = d.object(forKey: Keys.recordingHighlightClicks) as? Bool ?? true
        if let data = d.data(forKey: Keys.mouseHighlightSettings),
           let decoded = try? JSONDecoder().decode(MouseHighlightSettings.self, from: data) {
            mouseHighlight = decoded
        }
        recordingShowKeystrokes = d.object(forKey: Keys.recordingShowKeystrokes) as? Bool ?? false
        keystrokeFontSize = (d.object(forKey: Keys.keystrokeFontSize) as? Double).map { min(max($0, 12), 32) } ?? 16
        keystrokePosition = KeystrokeOverlayPosition(rawValue: d.string(forKey: Keys.keystrokePosition) ?? "") ?? .bottomCenter
        keystrokeDisplayDuration = (d.object(forKey: Keys.keystrokeDisplayDuration) as? Double).map { min(max($0, 0.5), 5.0) } ?? 1.5
        recordingCameraOverlay = d.object(forKey: Keys.recordingCameraOverlay) as? Bool ?? false
        recordingCameraShape = RecordingCameraShape.fromStored(d.string(forKey: Keys.recordingCameraShape))
        recordingCameraSize = RecordingCameraSize(rawValue: d.string(forKey: Keys.recordingCameraSize) ?? "") ?? .medium
        recordingCameraMirrored = d.object(forKey: Keys.recordingCameraMirrored) as? Bool ?? false
        recordingOutputMode = RecordingOutputMode(rawValue: d.string(forKey: Keys.recordingOutputMode) ?? "") ?? .video
        recordingStudioMode = d.object(forKey: Keys.recordingStudioMode) as? Bool ?? false
        recordingDimNonSelectedArea = d.object(forKey: Keys.recordingDimNonSelectedArea) as? Bool ?? true
        recordingHoverBarVisible = d.object(forKey: Keys.recordingHoverBarVisible) as? Bool ?? true

        screenshotAnnotateShowQuickAccessOnDone = d.object(forKey: Keys.screenshotAnnotateShowQuickAccessOnDone) as? Bool ?? true
        screenshotAnnotateCopyOnDone = d.object(forKey: Keys.screenshotAnnotateCopyOnDone) as? Bool ?? true
        globalHotkeysEnabled = d.object(forKey: Keys.globalHotkeysEnabled) as? Bool ?? true

        showMenuBarIcon = d.object(forKey: Keys.showMenuBarIcon) as? Bool ?? true
        appAppearanceMode = d.string(forKey: Keys.appAppearanceMode) ?? "system"
        updateChannel = d.string(forKey: Keys.updateChannel) ?? "stable"
        autoCheckUpdates = d.object(forKey: Keys.autoCheckUpdates) as? Bool ?? true
        autoDownloadUpdates = d.object(forKey: Keys.autoDownloadUpdates) as? Bool ?? true
        includeOwnAppInRecording = d.object(forKey: Keys.includeOwnAppInRecording) as? Bool ?? false
        hideDesktopIcons = d.object(forKey: Keys.hideDesktopIcons) as? Bool ?? false
        hideDesktopWidgets = d.object(forKey: Keys.hideDesktopWidgets) as? Bool ?? false
        autoDetectWindowUnderCursor = d.object(forKey: Keys.autoDetectWindowUnderCursor) as? Bool ?? true
        autoDetectElementUnderCursor = d.object(forKey: Keys.autoDetectElementUnderCursor) as? Bool ?? false
        livePassthrough = d.object(forKey: Keys.livePassthrough) as? Bool ?? false
        backgroundCutoutAutoCrop = d.object(forKey: Keys.backgroundCutoutAutoCrop) as? Bool ?? true
        ocrSuccessNotification = d.object(forKey: Keys.ocrSuccessNotification) as? Bool ?? true
        ocrLinkDetection = d.object(forKey: Keys.ocrLinkDetection) as? Bool ?? true
        organizeByMonthSubfolder = d.object(forKey: Keys.organizeByMonthSubfolder) as? Bool ?? true

        menuBarIconSymbol = d.string(forKey: Keys.menuBarIconSymbol) ?? LiteViewBrandIcon.customMenuBarIconID
        menuBarShowMainEntry = d.object(forKey: Keys.menuBarShowMainEntry) as? Bool ?? true
        menuBarShowScreenshotGroup = d.object(forKey: Keys.menuBarShowScreenshotGroup) as? Bool ?? true
        menuBarShowRecordingGroup = d.object(forKey: Keys.menuBarShowRecordingGroup) as? Bool ?? true
        menuBarShowToolsRow = d.object(forKey: Keys.menuBarShowToolsRow) as? Bool ?? true
        menuBarShowRecentHistory = d.object(forKey: Keys.menuBarShowRecentHistory) as? Bool ?? true
        menuBarCompactHistoryInBottomBar = d.object(forKey: Keys.menuBarCompactHistoryInBottomBar) as? Bool ?? false
        menuBarShowQuickPrefs = d.object(forKey: Keys.menuBarShowQuickPrefs) as? Bool ?? true
        menuBarShowHistoryEntryButton = d.object(forKey: Keys.menuBarShowHistoryEntryButton) as? Bool ?? true
        if let savedMenuBarActions = d.stringArray(forKey: Keys.menuBarIndependentEnabledActions) {
            menuBarIndependentEnabledActions = Set(savedMenuBarActions)
        }
        if let savedMenuBarOrder = d.stringArray(forKey: Keys.menuBarIndependentActionOrder) {
            var sanitized = savedMenuBarOrder.filter { MenuBarIndependentActionKind(rawValue: $0) != nil }
            for id in MenuBarIndependentActionKind.defaultOrder where !sanitized.contains(id) {
                sanitized.append(id)
            }
            menuBarIndependentActionOrder = sanitized
        }

        enableInPlaceScreenshotAnnotation = d.object(forKey: Keys.enableInPlaceScreenshotAnnotation) as? Bool ?? false
        menuBarToolAreaScreenshot = d.object(forKey: Keys.menuBarToolAreaScreenshot) as? Bool ?? true
        menuBarToolAnnotatedScreenshot = d.object(forKey: Keys.menuBarToolAnnotatedScreenshot) as? Bool ?? true
        menuBarToolActiveWindowScreenshot = d.object(forKey: Keys.menuBarToolActiveWindowScreenshot) as? Bool ?? true
        menuBarToolWindowScreenshot = d.object(forKey: Keys.menuBarToolWindowScreenshot) as? Bool ?? true
        menuBarToolFullscreenScreenshot = d.object(forKey: Keys.menuBarToolFullscreenScreenshot) as? Bool ?? true
        menuBarToolTimedScreenshot = d.object(forKey: Keys.menuBarToolTimedScreenshot) as? Bool ?? true
        menuBarToolScrollingCapture = d.object(forKey: Keys.menuBarToolScrollingCapture) as? Bool ?? true
        menuBarToolRepeatAreaScreenshot = d.object(forKey: Keys.menuBarToolRepeatAreaScreenshot) as? Bool ?? true
        menuBarToolOCR = d.object(forKey: Keys.menuBarToolOCR) as? Bool ?? true
        menuBarToolColorPicker = d.object(forKey: Keys.menuBarToolColorPicker) as? Bool ?? true
        menuBarToolScreenRuler = d.object(forKey: Keys.menuBarToolScreenRuler) as? Bool ?? true
        menuBarToolCollage = d.object(forKey: Keys.menuBarToolCollage) as? Bool ?? true
        menuBarToolAreaRecording = d.object(forKey: Keys.menuBarToolAreaRecording) as? Bool ?? true
        menuBarToolWindowRecording = d.object(forKey: Keys.menuBarToolWindowRecording) as? Bool ?? true
        menuBarToolFullscreenRecording = d.object(forKey: Keys.menuBarToolFullscreenRecording) as? Bool ?? true

        urlSchemeEnabled = d.object(forKey: Keys.urlSchemeEnabled) as? Bool ?? true
        diagnosticsEnabled = d.object(forKey: Keys.diagnosticsEnabled) as? Bool ?? true
        diagnosticsRetentionDays = (d.object(forKey: Keys.diagnosticsRetentionDays) as? Int).map { min(max($0, 1), 30) } ?? 7

        loadAfterCaptureMatrix()
        loadHotkeyOverrides()
        applyAppAppearance()
        GlobalCaptureHotkeyManager.shared.setEnabled(globalHotkeysEnabled)
    }

    func restoreAllCaptureDefaults() {
        resetNamingDefaults()
        resetMouseHighlightDefaults()
        resetKeystrokeDefaults()
        resetAllHotkeysToDefault()
        resetMenuBarDefaults()
        resetQuickAccessActionDefaults()
        resetPinnedWindowActionDefaults()
        imageFormat = .png
        jpegQuality = 0.92
        clipboardPolicy = .fileAndImage
        freezeScreenOnArea = true
        showSelectionAreaOverlay = true
        areaWindowHighlightStyle = .borderOnly
        includeWindowShadow = true
        showCursorInScreenshot = false
        includeOwnAppInCapture = false
        includePinnedWindowsInCapture = true
        includeOwnAppInRecording = false
        hideDesktopIcons = false
        hideDesktopWidgets = false
        autoDetectWindowUnderCursor = true
        autoDetectElementUnderCursor = false
        livePassthrough = false
        backgroundCutoutAutoCrop = true
        ocrSuccessNotification = true
        ocrLinkDetection = true
        organizeByMonthSubfolder = true
        playCaptureSound = true
        delaySeconds = 3
        scrollingCaptureShowHints = true
        showMagnifierByDefault = false
        reverseMagnifierZoomDirection = false
        showMagnifierColorPanel = false
        magnifierSize = .medium
        colorPickerFormat = .hex
        screenRulerUnit = .points
        screenRulerEdgeTolerance = 6
        quickAccessEnabled = true
        quickAccessPosition = .bottomRight
        quickAccessOverlayScale = 0.9
        quickAccessAutoDismissEnabled = true
        quickAccessAutoDismissDelay = 8.0
        quickAccessPauseOnHover = true
        quickAccessDragDropEnabled = true
        quickAccessOpenInFinderAfterSave = false
        quickAccessPinZoomMode = .windowFollowsImage
        quickAccessHideWhenMainOpen = false
        quickAccessTwoFingerSwipeDismiss = true
        quickAccessAnimationStyle = "slide"
        recordingFormat = .mov
        recordingQuality = .high
        recordingMaxResolution = .auto
        recordingFPS = 30
        recordingCountdownSeconds = 3
        recordingSystemAudio = true
        recordingMicrophone = false
        recordingMicrophoneDeviceID = RecordingMicrophoneDevice.systemDefaultID
        recordingShowCursor = true
        recordingDimNonSelectedArea = true
        recordingHoverBarVisible = true
        recordingRememberLastArea = true
        recordingShowTimeOnMenuBar = true
        recordingHighlightClicks = true
        recordingShowKeystrokes = false
        recordingCameraOverlay = false
        recordingCameraDeviceID = "system-default"
        recordingCameraShape = .circle
        recordingCameraSize = .medium
        recordingCameraMirrored = false
        recordingOutputMode = .video
        recordingStudioMode = false
        recordingHoverBarFrameOrigin = ""
        recordingUseNativeOutput = false
        screenshotAnnotateShowQuickAccessOnDone = true
        screenshotAnnotateCopyOnDone = true
        globalHotkeysEnabled = true
        UserDefaults.standard.removeObject(forKey: Keys.afterCaptureActions)
        afterCaptureActions = [:]
        loadAfterCaptureMatrix()
    }

    // MARK: - After Capture Matrix Logic

    private func defaultAfterCapture(_ action: AfterCaptureAction, for type: CaptureType) -> Bool {
        switch action {
        case .showQuickAccess, .copyFile:
            return true
        case .save:
            return UserDefaults.standard.object(forKey: Keys.autoSave) as? Bool ?? true
        case .openAnnotate:
            return false
        }
    }

    func isAfterCaptureEnabled(_ action: AfterCaptureAction, for type: CaptureType) -> Bool {
        if action == .openAnnotate && type == .recording {
            // Also supported: opens recorded video directly in LiteView Player
            return afterCaptureActions[action]?[type] ?? false
        }
        return afterCaptureActions[action]?[type] ?? defaultAfterCapture(action, for: type)
    }

    func setAfterCapture(_ action: AfterCaptureAction, for type: CaptureType, enabled: Bool) {
        var inner = afterCaptureActions[action] ?? [:]
        inner[type] = enabled
        afterCaptureActions[action] = inner
    }

    private func loadAfterCaptureMatrix() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Keys.afterCaptureActions),
           let decoded = try? JSONDecoder().decode([String: [String: Bool]].self, from: data) {
            var loaded: [AfterCaptureAction: [CaptureType: Bool]] = [:]
            for (actionKey, inner) in decoded {
                guard let action = AfterCaptureAction(rawValue: actionKey) else { continue }
                var typed: [CaptureType: Bool] = [:]
                for (typeKey, val) in inner {
                    if let t = CaptureType(rawValue: typeKey) {
                        typed[t] = val
                    }
                }
                loaded[action] = typed
            }
            afterCaptureActions = loaded
            return
        }

        // Seed defaults preserving any legacy toggles
        let legacyCopy = d.object(forKey: Keys.autoCopy) as? Bool ?? true
        let legacySave = d.object(forKey: Keys.autoSave) as? Bool ?? true
        afterCaptureActions = [
            .showQuickAccess: [.screenshot: true, .recording: true],
            .copyFile: [.screenshot: legacyCopy, .recording: false],
            .save: [.screenshot: legacySave, .recording: true],
            .openAnnotate: [.screenshot: false, .recording: false]
        ]
    }

    private func persistAfterCaptureMatrix() {
        var serializable: [String: [String: Bool]] = [:]
        for (action, inner) in afterCaptureActions {
            var dict: [String: Bool] = [:]
            for (type, enabled) in inner {
                dict[type.rawValue] = enabled
            }
            serializable[action.rawValue] = dict
        }
        if let data = try? JSONEncoder().encode(serializable) {
            UserDefaults.standard.set(data, forKey: Keys.afterCaptureActions)
        }
    }

    // MARK: - Save Directories & Naming

    func saveDirectoryURL(for captureType: CaptureType) -> URL {
        let fm = FileManager.default
        var target: URL
        if isAfterCaptureEnabled(.save, for: captureType) {
            target = exportDirectoryURL
            if organizeByMonthSubfolder {
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM"
                let monthStr = formatter.string(from: Date())
                target = target.appendingPathComponent(monthStr, isDirectory: true)
            }
        } else {
            let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            target = support.appendingPathComponent("Plane/Captures", isDirectory: true)
        }
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    var activeSaveDirectoryURL: URL {
        saveDirectoryURL(for: .screenshot)
    }

    func makeOutputURL(
        kind: CaptureOutputKind,
        ext: String,
        context: CaptureContext = .empty
    ) -> URL {
        let captureType: CaptureType = (kind == .recording) ? .recording : .screenshot
        let dir = saveDirectoryURL(for: captureType)
        let template = (kind == .recording) ? recordingFileNameTemplate : screenshotFileNameTemplate
        let baseName = CaptureOutputNaming.resolveBaseName(template: template, kind: kind, context: context)
        let fileURL = CaptureOutputNaming.makeUniqueFileURL(in: dir, baseName: baseName, ext: ext)
        return fileURL
    }

    func recordCaptureHistoryURL(_ url: URL) {
        var existing = UserDefaults.standard.stringArray(forKey: "LiteView.captureHistoryURLs") ?? []
        let path = url.standardizedFileURL.path
        if !existing.contains(path) {
            existing.insert(path, at: 0)
            if existing.count > 500 {
                existing.removeLast(existing.count - 500)
            }
            UserDefaults.standard.set(existing, forKey: "LiteView.captureHistoryURLs")
        }
    }

    func chooseExportDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = exportDirectoryURL
        panel.prompt = "设为导出目录"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            guard FileManager.default.isWritableFile(atPath: url.path) else {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "目标目录无写入权限"
                alert.informativeText = "所选文件夹「\(url.lastPathComponent)」不可写入，请选择其他具有写入权限的目录。"
                alert.addButton(withTitle: "好")
                alert.runModal()
                return
            }
            exportDirectoryURL = url
        }
    }

    func addCaptureHistorySourceFolder(_ url: URL) {
        let path = url.standardizedFileURL.path
        if !captureHistorySourceFolderPaths.contains(path) && path != exportDirectoryURL.standardizedFileURL.path {
            captureHistorySourceFolderPaths.append(path)
        }
    }

    func removeCaptureHistorySourceFolder(at index: Int) {
        guard captureHistorySourceFolderPaths.indices.contains(index) else { return }
        captureHistorySourceFolderPaths.remove(at: index)
    }

    func removeCaptureHistorySourceFolder(path: String) {
        captureHistorySourceFolderPaths.removeAll { $0 == path }
    }

    // MARK: - Last Selected Areas

    func saveLastAreaRect(_ rect: CGRect) {
        let dict: [String: Double] = [
            "x": rect.origin.x, "y": rect.origin.y,
            "w": rect.size.width, "h": rect.size.height
        ]
        UserDefaults.standard.set(dict, forKey: Keys.lastAreaRect)
    }

    func loadLastAreaRect() -> CGRect? {
        loadRect(forKey: Keys.lastAreaRect)
    }

    func saveLastRecordingAreaRect(_ rect: CGRect) {
        let dict: [String: Double] = [
            "x": rect.origin.x, "y": rect.origin.y,
            "w": rect.size.width, "h": rect.size.height
        ]
        UserDefaults.standard.set(dict, forKey: Keys.lastRecordingAreaRect)
    }

    func loadLastRecordingAreaRect() -> CGRect? {
        loadRect(forKey: Keys.lastRecordingAreaRect)
    }

    private func loadRect(forKey key: String) -> CGRect? {
        guard let dict = UserDefaults.standard.dictionary(forKey: key) as? [String: Double],
              let x = dict["x"], let y = dict["y"],
              let w = dict["w"], let h = dict["h"],
              w >= 8, h >= 8 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Reset Helpers

    func resetNamingDefaults() {
        screenshotFileNameTemplate = CaptureOutputKind.screenshot.defaultTemplate
        recordingFileNameTemplate = CaptureOutputKind.recording.defaultTemplate
    }

    func resetMouseHighlightDefaults() {
        mouseHighlight = .default
    }

    func resetKeystrokeDefaults() {
        keystrokeFontSize = 16
        keystrokePosition = .bottomCenter
        keystrokeDisplayDuration = 1.5
    }

    // MARK: - Custom Hotkeys Storage

    func effectiveShortcut(for action: GlobalCaptureHotkeyAction) -> ShortcutConfig? {
        let key = String(action.rawValue)
        if let override = customHotkeys[key] {
            return override // may be nil if cleared
        }
        return action.defaultShortcut
    }

    func isHotkeyEnabled(_ action: GlobalCaptureHotkeyAction) -> Bool {
        !disabledHotkeyRawIDs.contains(action.rawValue)
    }

    func setHotkeyEnabled(_ enabled: Bool, for action: GlobalCaptureHotkeyAction) {
        if enabled {
            disabledHotkeyRawIDs.remove(action.rawValue)
        } else {
            disabledHotkeyRawIDs.insert(action.rawValue)
        }
        persistHotkeyOverrides()
        GlobalCaptureHotkeyManager.shared.reloadHotkeys()
    }

    func setCustomShortcut(_ config: ShortcutConfig?, for action: GlobalCaptureHotkeyAction) {
        let key = String(action.rawValue)
        if config == action.defaultShortcut {
            customHotkeys.removeValue(forKey: key)
        } else {
            customHotkeys[key] = config
        }
        persistHotkeyOverrides()
        GlobalCaptureHotkeyManager.shared.reloadHotkeys()
    }

    func resetAllHotkeysToDefault() {
        customHotkeys.removeAll()
        disabledHotkeyRawIDs.removeAll()
        persistHotkeyOverrides()
        GlobalCaptureHotkeyManager.shared.reloadHotkeys()
    }

    private func loadHotkeyOverrides() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: Keys.customHotkeysData),
           let decoded = try? JSONDecoder().decode([String: ShortcutConfig?].self, from: data) {
            customHotkeys = decoded
        }
        if let disabledArr = d.array(forKey: Keys.disabledHotkeys) as? [UInt32] {
            disabledHotkeyRawIDs = Set(disabledArr)
        }
    }

    private func persistHotkeyOverrides() {
        let d = UserDefaults.standard
        if let data = try? JSONEncoder().encode(customHotkeys) {
            d.set(data, forKey: Keys.customHotkeysData)
        }
        d.set(Array(disabledHotkeyRawIDs), forKey: Keys.disabledHotkeys)
    }

    // MARK: - Sound Feedback

    func playShutterSoundIfEnabled() {
        guard playCaptureSound else { return }
        if let photoSound = NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif", byReference: true) {
            photoSound.play()
        } else if let tink = NSSound(named: "Tink") {
            tink.play()
        }
    }
}

// MARK: - Permissions Helper

@MainActor
enum CapturePermissionHelper {
    static func isScreenCaptureDeniedError(_ error: Error) -> Bool {
        let nsErr = error as NSError
        if nsErr.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" && nsErr.code == -3801 {
            return true
        }
        let desc = nsErr.localizedDescription.lowercased()
        return desc.contains("tcc") || desc.contains("3801")
    }

    @discardableResult
    static func handleCaptureError(_ error: Error, prefix: String, showToast: ((String) -> Void)?) -> Bool {
        if isScreenCaptureDeniedError(error) {
            _ = CGRequestScreenCaptureAccess()
            showScreenRecordingPermissionGuide()
            return true
        }
        showToast?("\(prefix)：\(error.localizedDescription)")
        return false
    }

    static func showScreenRecordingPermissionGuide() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "需要刷新「录屏与系统音频录制」权限"
        alert.informativeText = """
        系统拒绝了当前 Plane 版本的录屏访问（错误 -3801）。

        • 若列表中还没有 Plane：点击左下角「+」选择「应用程序/Plane.app」并开启开关；
        • 若列表中已显示 Plane 为开启状态却仍弹窗：请先选中 Plane 点「-」删除旧记录，再点「+」重新添加「应用程序/Plane.app」即可生效。
        """
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "在访达中定位 Plane")
        alert.addButton(withTitle: "取消")

        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        } else if resp == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        }
    }

    static func ensureMicrophoneAccessIfNeeded() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized: return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            return false
        }
    }

    static func ensureCameraAccessIfNeeded() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized: return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        default:
            return false
        }
    }

    static var hasGlobalKeystrokeAccess: Bool {
        AXIsProcessTrusted() || CGPreflightListenEventAccess()
    }

    private static var hasPromptedKeystrokeGuideThisLaunch = false

    @MainActor
    @discardableResult
    static func requestKeystrokeAccessIfNeeded(showGuideAlert: Bool, forceAlert: Bool = false) -> Bool {
        if hasGlobalKeystrokeAccess { return true }
        // 1. 主动向系统发起「输入监控」与「辅助功能」原生弹窗请求（首次使用会自动弹出系统权限框）
        _ = CGRequestListenEventAccess()
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        if trusted || CGPreflightListenEventAccess() {
            return true
        }

        // 2. 若系统因曾存在旧签名记录而静默跳过弹窗，则展示清晰引导并提供一键直达系统设置
        guard showGuideAlert && (forceAlert || !hasPromptedKeystrokeGuideThisLaunch) else { return false }
        hasPromptedKeystrokeGuideThisLaunch = true

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "需要「输入监控 / 辅助功能」权限以显示按键 HUD"
        alert.informativeText = """
        录屏时要在所有应用中实时显示键盘按键 HUD，需要授权 Plane 监听全局键盘输入。

        请在打开的「系统设置 → 隐私与安全性」中勾选 Plane（若列表已有旧勾选，请先关闭再重新勾选或删掉重加）。
        """
        alert.addButton(withTitle: "打开输入监控设置")
        alert.addButton(withTitle: "打开辅助功能设置")
        alert.addButton(withTitle: "稍后")

        let resp = alert.runModal()
        if resp == .alertFirstButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                NSWorkspace.shared.open(url)
            }
        } else if resp == .alertSecondButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
        return false
    }
}

// MARK: - Shortcut Config & Conflict Checker (Ported from Snapzy)

struct ShortcutConfig: Equatable, Codable, Sendable {
    let keyCode: UInt32
    let modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(from event: NSEvent) {
        guard event.type == .keyDown, event.keyCode != UInt16(kVK_Escape) else { return nil }
        var mods: UInt32 = 0
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        guard mods != 0 else { return nil }
        self.keyCode = UInt32(event.keyCode)
        self.modifiers = mods
    }

    var displayParts: [String] {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        parts.append(Self.keyCodeDisplayString(keyCode))
        return parts
    }

    var displayString: String {
        displayParts.joined()
    }

    static func keyCodeDisplayString(_ keyCode: UInt32) -> String {
        let map: [Int: String] = [
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
            kVK_ANSI_8: "8", kVK_ANSI_9: "9",
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
            kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
            kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
            kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
            kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
            kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
            kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
            kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
            kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
            kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
            kVK_ANSI_Slash: "/", kVK_ANSI_Period: ".", kVK_ANSI_Comma: ","
        ]
        return map[Int(keyCode)] ?? "Key\(keyCode)"
    }
}

enum GlobalCaptureHotkeyAction: UInt32, CaseIterable, Identifiable {
    case areaScreenshot = 1
    case fullscreenScreenshot = 2
    case windowScreenshot = 3
    case scrollingCapture = 4
    case areaRecording = 5
    case ocrCapture = 6
    case colorPicker = 7
    case repeatLastArea = 8
    case screenRuler = 9
    case annotatedScreenshot = 10
    case activeWindowScreenshot = 11
    case fullscreenRecording = 12

    var id: UInt32 { rawValue }

    var title: String {
        switch self {
        case .areaScreenshot: return "区域截图"
        case .annotatedScreenshot: return "截图标注"
        case .activeWindowScreenshot: return "当前窗口截图"
        case .fullscreenScreenshot: return "全屏截图"
        case .windowScreenshot: return "窗口截图"
        case .scrollingCapture: return "滚动长截图"
        case .areaRecording: return "区域/窗口录屏"
        case .fullscreenRecording: return "全屏录制"
        case .ocrCapture: return "OCR 屏幕识字"
        case .colorPicker: return "屏幕取色"
        case .repeatLastArea: return "重复上次区域"
        case .screenRuler: return "屏幕边缘标尺"
        }
    }

    var defaultShortcut: ShortcutConfig {
        switch self {
        case .areaScreenshot: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(cmdKey | optionKey))
        case .fullscreenScreenshot: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_2), modifiers: UInt32(cmdKey | optionKey))
        case .windowScreenshot: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(cmdKey | optionKey))
        case .scrollingCapture: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | optionKey))
        case .areaRecording: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_5), modifiers: UInt32(cmdKey | optionKey))
        case .fullscreenRecording: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_6), modifiers: UInt32(cmdKey | optionKey))
        case .annotatedScreenshot: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey | optionKey))
        case .activeWindowScreenshot: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(cmdKey | optionKey))
        case .ocrCapture: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_O), modifiers: UInt32(cmdKey | optionKey))
        case .colorPicker: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey | optionKey))
        case .repeatLastArea: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(cmdKey | optionKey))
        case .screenRuler: return ShortcutConfig(keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(cmdKey | optionKey))
        }
    }

    var keyCode: UInt32 { defaultShortcut.keyCode }
    var modifiers: UInt32 { defaultShortcut.modifiers }

    @MainActor
    var shortcutLabel: String {
        guard CapturePreferences.shared.isHotkeyEnabled(self),
              let cfg = CapturePreferences.shared.effectiveShortcut(for: self) else {
            return ""
        }
        return cfg.displayString
    }
}

enum SystemScreenshotConflictChecker {
    private static let symbolicDefaults: [(id: Int, name: String, shortcut: ShortcutConfig)] = [
        (30, "macOS 系统全屏截图 (⌘⇧3)", ShortcutConfig(keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(cmdKey | shiftKey))),
        (31, "macOS 复制全屏截图 (⌃⌘⇧3)", ShortcutConfig(keyCode: UInt32(kVK_ANSI_3), modifiers: UInt32(controlKey | cmdKey | shiftKey))),
        (28, "macOS 系统区域截图 (⌘⇧4)", ShortcutConfig(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | shiftKey))),
        (29, "macOS 复制区域截图 (⌃⌘⇧4)", ShortcutConfig(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(controlKey | cmdKey | shiftKey))),
        (184, "macOS 系统截屏与录制 (⌘⇧5)", ShortcutConfig(keyCode: UInt32(kVK_ANSI_5), modifiers: UInt32(cmdKey | shiftKey)))
    ]

    static func systemConflictName(for config: ShortcutConfig) -> String? {
        let hotkeys = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
            .dictionary(forKey: "AppleSymbolicHotKeys") as? [String: [String: Any]]

        for item in symbolicDefaults {
            if let hotkeys,
               let entry = hotkeys[String(item.id)],
               let enabled = entry["enabled"] as? Bool,
               !enabled {
                continue
            }
            if config == item.shortcut {
                return item.name
            }
        }
        return nil
    }
}

@MainActor
final class GlobalCaptureHotkeyManager: ObservableObject {
    static let shared = GlobalCaptureHotkeyManager()

    @Published private(set) var failedHotkeyActions: Set<GlobalCaptureHotkeyAction> = []

    var onTrigger: ((GlobalCaptureHotkeyAction) -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var isRegistered = false
    private var suppressionDepth = 0

    private init() {}

    func setEnabled(_ enabled: Bool) {
        if enabled && suppressionDepth == 0 {
            reloadHotkeys()
        } else {
            unregisterAll()
        }
    }

    func beginTemporarySuppression() {
        suppressionDepth += 1
        unregisterAll()
    }

    func endTemporarySuppression() {
        suppressionDepth = max(0, suppressionDepth - 1)
        if suppressionDepth == 0 && CapturePreferences.shared.globalHotkeysEnabled {
            reloadHotkeys()
        }
    }

    func reloadHotkeys() {
        unregisterAll()
        guard CapturePreferences.shared.globalHotkeysEnabled, suppressionDepth == 0 else { return }
        registerAll()
    }

    func registerAll() {
        guard !isRegistered else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == 0x4C564350 else { // 'LVCP'
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<GlobalCaptureHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                if let action = GlobalCaptureHotkeyAction(rawValue: hotKeyID.id) {
                    Task { @MainActor in
                        manager.onTrigger?(action)
                    }
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
        var failed: Set<GlobalCaptureHotkeyAction> = []
        guard status == noErr else {
            let prefs = CapturePreferences.shared
            for action in GlobalCaptureHotkeyAction.allCases where prefs.isHotkeyEnabled(action) && prefs.effectiveShortcut(for: action) != nil {
                failed.insert(action)
            }
            failedHotkeyActions = failed
            return
        }

        let prefs = CapturePreferences.shared
        for action in GlobalCaptureHotkeyAction.allCases {
            guard prefs.isHotkeyEnabled(action),
                  let shortcut = prefs.effectiveShortcut(for: action) else { continue }
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: 0x4C564350, id: action.rawValue)
            let reg = RegisterEventHotKey(
                shortcut.keyCode,
                shortcut.modifiers,
                hkID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if reg == noErr, let ref {
                hotKeyRefs.append(ref)
            } else {
                failed.insert(action)
            }
        }
        failedHotkeyActions = failed
        isRegistered = true
    }

    func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        failedHotkeyActions.removeAll()
        isRegistered = false
    }
}
