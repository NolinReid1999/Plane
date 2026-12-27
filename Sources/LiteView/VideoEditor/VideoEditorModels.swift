import AVFoundation
import AppKit
import CoreImage
import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 1. 编辑器右侧标签页

enum VideoEditorTab: String, CaseIterable, Identifiable {
    case edit = "剪辑"
    case zoom = "运镜"
    case audio = "音频"
    case canvas = "画布"
    case export = "导出"

    var id: String { rawValue }
}

enum VideoPictureEditTab: String, CaseIterable, Identifiable {
    case adjust = "调整"
    case filter = "滤镜"

    var id: String { rawValue }
}

// MARK: - 1b. 视频转场与音频特效模型

enum VideoTransitionStyle: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case fade = "淡入淡出"
    case dissolve = "叠化模糊"
    case slideLeft = "左滑推入"
    case slideRight = "右滑推入"
    case zoomPulse = "推进变焦"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .fade: return "circle.lefthalf.filled"
        case .dissolve: return "drop.triangle"
        case .slideLeft: return "arrow.left.square"
        case .slideRight: return "arrow.right.square"
        case .zoomPulse: return "plus.magnifyingglass"
        }
    }
}

struct VideoTransitionSegment: Identifiable, Equatable, Codable, Hashable, Sendable {
    let id: UUID
    var startTime: TimeInterval
    var duration: TimeInterval
    var style: VideoTransitionStyle
    var isEnabled: Bool

    static let minDuration: TimeInterval = 0.2
    static let maxDuration: TimeInterval = 2.0
    static let defaultDuration: TimeInterval = 0.6

    var endTime: TimeInterval { startTime + duration }

    init(
        id: UUID = UUID(),
        startTime: TimeInterval,
        duration: TimeInterval = defaultDuration,
        style: VideoTransitionStyle = .fade,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.startTime = max(0, startTime)
        self.duration = min(max(duration, Self.minDuration), Self.maxDuration)
        self.style = style
        self.isEnabled = isEnabled
    }

    func clamped(to timelineDuration: TimeInterval) -> VideoTransitionSegment {
        let dur = min(max(duration, Self.minDuration), Self.maxDuration)
        let maxStart = max(0, timelineDuration - Self.minDuration)
        let s = min(max(0, startTime), maxStart)
        let d = min(dur, max(Self.minDuration, timelineDuration - s))
        return VideoTransitionSegment(id: id, startTime: s, duration: d, style: style, isEnabled: isEnabled)
    }

    /// 给定当前时间点，返回转场强度 t ∈ [0, 1]（中点为 1，起止平滑 0→1→0）
    func envelope(at time: TimeInterval) -> Double {
        guard isEnabled, duration > 0.01, time >= startTime, time <= endTime else { return 0 }
        let u = min(max((time - startTime) / duration, 0), 1)
        return sin(u * .pi)
    }
}

enum AudioVoiceEffectPreset: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case original = "原声"
    case deepMale = "低沉男声"
    case brightFemale = "清亮女声"
    case cartoon = "趣味卡通"
    case robotic = "机械电子"

    var id: String { rawValue }

    var defaultPitchSemitones: Double {
        switch self {
        case .original: return 0.0
        case .deepMale: return -4.5
        case .brightFemale: return 4.5
        case .cartoon: return 7.5
        case .robotic: return -2.0
        }
    }

    var reverbWetMix: Float {
        self == .robotic ? 36.0 : 0.0
    }
}

struct VideoAudioTrackSettings: Equatable, Codable, Hashable, Sendable {
    var volume: Double = 1.0          // 0.0 ... 2.0
    var pitchSemitones: Double = 0.0  // -12.0 ... +12.0
    var voicePreset: AudioVoiceEffectPreset = .original
    var isMuted: Bool = false

    var hasPitchOrEffect: Bool {
        abs(pitchSemitones) > 0.05 || voicePreset != .original
    }

    var isDefault: Bool {
        abs(volume - 1.0) < 0.005 && !hasPitchOrEffect && !isMuted
    }
}

enum VideoAudioEditTarget: String, CaseIterable, Identifiable, Equatable, Sendable {
    case original = "原片音频"
    case backgroundMusic = "添加音频"

    var id: String { rawValue }
}

struct VideoBackgroundMusicTrack: Equatable, Codable, Hashable, Sendable {
    var url: URL
    var title: String
    var durationSeconds: TimeInterval
    var loop: Bool = true
    var settings: VideoAudioTrackSettings = .init()
}

// MARK: - 2. 通用几何与安全颜色模型

struct VideoEditorCodableColor: Equatable, Codable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(nsColor: NSColor) {
        let converted = nsColor.usingColorSpace(.sRGB) ?? nsColor
        self.red = Double(converted.redComponent)
        self.green = Double(converted.greenComponent)
        self.blue = Double(converted.blueComponent)
        self.alpha = Double(converted.alphaComponent)
    }

    var swiftUIColor: Color {
        Color(red: red, green: green, blue: blue, opacity: alpha)
    }

    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    static let presets: [(name: String, color: VideoEditorCodableColor)] = [
        ("深空黑", VideoEditorCodableColor(red: 0.07, green: 0.07, blue: 0.09)),
        ("石板灰", VideoEditorCodableColor(red: 0.16, green: 0.17, blue: 0.20)),
        ("月光白", VideoEditorCodableColor(red: 0.96, green: 0.96, blue: 0.97)),
        ("午夜蓝", VideoEditorCodableColor(red: 0.08, green: 0.15, blue: 0.30)),
        ("松石绿", VideoEditorCodableColor(red: 0.06, green: 0.24, blue: 0.22)),
        ("暖沙金", VideoEditorCodableColor(red: 0.91, green: 0.85, blue: 0.78)),
        ("霞光紫", VideoEditorCodableColor(red: 0.23, green: 0.14, blue: 0.36)),
        ("珊瑚橙", VideoEditorCodableColor(red: 0.85, green: 0.36, blue: 0.24))
    ]
}

struct VideoEditorGradientPreset: Equatable, Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var colors: [VideoEditorCodableColor]

    var swiftUIColors: [Color] {
        colors.map(\.swiftUIColor)
    }

    static let allPresets: [VideoEditorGradientPreset] = [
        VideoEditorGradientPreset(
            id: "aurora",
            name: "极光微芒",
            colors: [
                VideoEditorCodableColor(red: 0.09, green: 0.16, blue: 0.35),
                VideoEditorCodableColor(red: 0.12, green: 0.42, blue: 0.56),
                VideoEditorCodableColor(red: 0.26, green: 0.72, blue: 0.64)
            ]
        ),
        VideoEditorGradientPreset(
            id: "sunset",
            name: "日落余晖",
            colors: [
                VideoEditorCodableColor(red: 0.22, green: 0.12, blue: 0.35),
                VideoEditorCodableColor(red: 0.68, green: 0.24, blue: 0.38),
                VideoEditorCodableColor(red: 0.96, green: 0.54, blue: 0.31)
            ]
        ),
        VideoEditorGradientPreset(
            id: "macchiato",
            name: "丝绒拿铁",
            colors: [
                VideoEditorCodableColor(red: 0.18, green: 0.14, blue: 0.13),
                VideoEditorCodableColor(red: 0.43, green: 0.32, blue: 0.27),
                VideoEditorCodableColor(red: 0.76, green: 0.63, blue: 0.53)
            ]
        ),
        VideoEditorGradientPreset(
            id: "ocean",
            name: "深海蔚蓝",
            colors: [
                VideoEditorCodableColor(red: 0.04, green: 0.10, blue: 0.22),
                VideoEditorCodableColor(red: 0.08, green: 0.28, blue: 0.55),
                VideoEditorCodableColor(red: 0.22, green: 0.58, blue: 0.85)
            ]
        ),
        VideoEditorGradientPreset(
            id: "lavender",
            name: "暮色紫韵",
            colors: [
                VideoEditorCodableColor(red: 0.19, green: 0.16, blue: 0.36),
                VideoEditorCodableColor(red: 0.42, green: 0.31, blue: 0.68),
                VideoEditorCodableColor(red: 0.72, green: 0.56, blue: 0.89)
            ]
        ),
        VideoEditorGradientPreset(
            id: "sage",
            name: "雾林青苔",
            colors: [
                VideoEditorCodableColor(red: 0.10, green: 0.18, blue: 0.15),
                VideoEditorCodableColor(red: 0.24, green: 0.42, blue: 0.35),
                VideoEditorCodableColor(red: 0.56, green: 0.72, blue: 0.62)
            ]
        ),
        VideoEditorGradientPreset(
            id: "graphite",
            name: "石墨质感",
            colors: [
                VideoEditorCodableColor(red: 0.08, green: 0.09, blue: 0.11),
                VideoEditorCodableColor(red: 0.16, green: 0.18, blue: 0.22),
                VideoEditorCodableColor(red: 0.27, green: 0.30, blue: 0.35)
            ]
        ),
        VideoEditorGradientPreset(
            id: "peach",
            name: "蜜桃晨曦",
            colors: [
                VideoEditorCodableColor(red: 0.96, green: 0.82, blue: 0.78),
                VideoEditorCodableColor(red: 0.94, green: 0.64, blue: 0.62),
                VideoEditorCodableColor(red: 0.75, green: 0.52, blue: 0.76)
            ]
        )
    ]
}

enum VideoEditorBackgroundStyle: Equatable, Codable, Hashable, Sendable {
    case none
    case gradient(VideoEditorGradientPreset)
    case solidColor(VideoEditorCodableColor)
    case image(URL)
    case blurredImage(URL)

    var displayName: String {
        switch self {
        case .none: return "无背景"
        case .gradient(let preset): return "渐变 · \(preset.name)"
        case .solidColor: return "纯色画布"
        case .image: return "图片壁纸"
        case .blurredImage: return "模糊壁纸"
        }
    }

    var isWallpaper: Bool {
        switch self {
        case .image, .blurredImage: return true
        default: return false
        }
    }
}

enum VideoEditorImageAlignment: String, CaseIterable, Codable, Identifiable, Sendable {
    case topLeft, top, topRight
    case left, center, right
    case bottomLeft, bottom, bottomRight

    var id: String { rawValue }
}

enum VideoEditorAspectRatioOption: String, CaseIterable, Codable, Identifiable, Sendable {
    case auto = "原始比例"
    case ratio16x9 = "16:9 横屏"
    case ratio4x3 = "4:3 传统"
    case ratio1x1 = "1:1 方形"
    case ratio9x16 = "9:16 竖屏"

    var id: String { rawValue }

    var ratioValue: CGFloat? {
        switch self {
        case .auto: return nil
        case .ratio16x9: return 16.0 / 9.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio1x1: return 1.0
        case .ratio9x16: return 9.0 / 16.0
        }
    }

    var correspondingDimensionPreset: ExportDimensionPreset? {
        switch self {
        case .auto: return nil
        case .ratio16x9: return .ratio16x9
        case .ratio4x3: return .ratio4x3
        case .ratio1x1: return .ratio1x1
        case .ratio9x16: return .ratio9x16
        }
    }
}

// MARK: - 3. 时间线片段与序列模型（无损剪辑 / 分割 / 重排 / 插入）

struct TimelineClip: Identifiable, Equatable, Codable, Hashable, Sendable {
    enum Source: Equatable, Codable, Hashable, Sendable {
        case primary
        case file(url: URL)

        var isPrimary: Bool {
            if case .primary = self { return true }
            return false
        }

        var url: URL? {
            if case .file(let url) = self { return url }
            return nil
        }
    }

    let id: UUID
    let source: Source
    let sourceDuration: Double
    var sourceStart: Double
    var sourceEnd: Double
    var slotStart: Double
    var slotEnd: Double

    static let minDuration: Double = 0.2

    var duration: Double {
        max(0, sourceEnd - sourceStart)
    }

    var slotDuration: Double {
        max(0, slotEnd - slotStart)
    }

    var isPrimary: Bool { source.isPrimary }
    var url: URL? { source.url }

    init(
        id: UUID = UUID(),
        source: Source,
        sourceDuration: Double,
        sourceStart: Double = 0,
        sourceEnd: Double? = nil,
        slotStart: Double? = nil,
        slotEnd: Double? = nil
    ) {
        self.id = id
        self.source = source
        self.sourceDuration = max(0, sourceDuration)
        let sStart = max(0, slotStart ?? 0)
        let sEnd = min(self.sourceDuration, slotEnd ?? self.sourceDuration)
        self.slotStart = sStart
        self.slotEnd = max(sStart, sEnd)
        let aStart = max(self.slotStart, sourceStart)
        let aEnd = min(self.slotEnd, sourceEnd ?? self.slotEnd)
        self.sourceStart = aStart
        self.sourceEnd = max(aStart, aEnd)
    }

    static func formattedDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0.0s" }
        if seconds < 60 {
            return String(format: "%.1fs", seconds)
        }
        let mins = Int(seconds) / 60
        let secs = seconds.truncatingRemainder(dividingBy: 60)
        return String(format: "%d:%04.1f", mins, secs)
    }
}

enum TimelineSequence {
    struct Placement: Identifiable, Equatable, Sendable {
        let index: Int
        let clip: TimelineClip
        let start: Double
        let activeStart: Double
        let activeEnd: Double
        let end: Double

        var id: UUID { clip.id }
        var duration: Double { max(0, end - start) }
        var activeDuration: Double { max(0, activeEnd - activeStart) }

        func sourceTime(at sequenceTime: Double) -> Double {
            let offset = sequenceTime - activeStart
            return max(clip.sourceStart, min(clip.sourceEnd, clip.sourceStart + offset))
        }

        func sequenceTime(atSource sourceTime: Double) -> Double {
            let clamped = max(clip.sourceStart, min(clip.sourceEnd, sourceTime))
            return activeStart + (clamped - clip.sourceStart)
        }
    }

    /// 结构轴布局（保留被裁剪掉的灰色过渡槽，防止邻居片段左右乱跳）
    static func layout(_ clips: [TimelineClip]) -> [Placement] {
        var result: [Placement] = []
        result.reserveCapacity(clips.count)
        var cursor: Double = 0
        for (idx, clip) in clips.enumerated() {
            let start = cursor
            let leadingTrim = max(0, clip.sourceStart - clip.slotStart)
            let activeStart = start + leadingTrim
            let activeEnd = activeStart + clip.duration
            let end = start + clip.slotDuration
            result.append(
                Placement(
                    index: idx,
                    clip: clip,
                    start: start,
                    activeStart: activeStart,
                    activeEnd: activeEnd,
                    end: end
                )
            )
            cursor = end
        }
        return result
    }

    /// 实际播放/导出轴布局（收紧闭合已裁剪的空白间隙）
    static func playableLayout(_ clips: [TimelineClip]) -> [Placement] {
        var result: [Placement] = []
        result.reserveCapacity(clips.count)
        var cursor: Double = 0
        for (idx, clip) in clips.enumerated() {
            let start = cursor
            let end = start + clip.duration
            result.append(
                Placement(
                    index: idx,
                    clip: clip,
                    start: start,
                    activeStart: start,
                    activeEnd: end,
                    end: end
                )
            )
            cursor = end
        }
        return result
    }

    static func duration(_ clips: [TimelineClip]) -> Double {
        clips.reduce(0) { $0 + $1.slotDuration }
    }

    static func playableDuration(_ clips: [TimelineClip]) -> Double {
        clips.reduce(0) { $0 + $1.duration }
    }

    static func placement(at sequenceTime: Double, in placements: [Placement]) -> Placement? {
        guard !placements.isEmpty else { return nil }
        for placement in placements where sequenceTime >= placement.start && sequenceTime < placement.end {
            return placement
        }
        if let last = placements.last, abs(sequenceTime - last.end) <= 0.0005 {
            return last
        }
        return placements.first
    }

    static func activePlacement(at sequenceTime: Double, in placements: [Placement]) -> Placement? {
        for placement in placements where placement.activeEnd > placement.activeStart {
            if sequenceTime >= placement.activeStart && sequenceTime < placement.activeEnd {
                return placement
            }
        }
        for placement in placements.reversed() where placement.activeEnd > placement.activeStart {
            if abs(sequenceTime - placement.activeEnd) <= 0.0005 {
                return placement
            }
        }
        return nil
    }

    /// 将结构时间轴上的特效区间映射到实际可播放/导出区间（跳过被裁剪间隙）
    static func project(
        timelineRange: ClosedRange<Double>,
        from structural: [Placement],
        to playable: [Placement]
    ) -> [ClosedRange<Double>] {
        let lower = timelineRange.lowerBound
        let upper = timelineRange.upperBound
        guard upper > lower else { return [] }

        let playableByID = Dictionary(uniqueKeysWithValues: playable.map { ($0.clip.id, $0) })
        var rawRanges: [ClosedRange<Double>] = []

        for sPlacement in structural {
            guard sPlacement.activeEnd > sPlacement.activeStart else { continue }
            let overlapStart = max(lower, sPlacement.activeStart)
            let overlapEnd = min(upper, sPlacement.activeEnd)
            guard overlapEnd > overlapStart,
                  let pPlacement = playableByID[sPlacement.clip.id]
            else { continue }

            let offsetStart = overlapStart - sPlacement.activeStart
            let offsetEnd = overlapEnd - sPlacement.activeStart
            let mappedStart = pPlacement.start + offsetStart
            let mappedEnd = min(pPlacement.end, pPlacement.start + offsetEnd)
            if mappedEnd > mappedStart {
                rawRanges.append(mappedStart ... mappedEnd)
            }
        }

        // 合并首尾相接区间
        guard !rawRanges.isEmpty else { return [] }
        let sorted = rawRanges.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Double>] = [sorted[0]]
        for next in sorted.dropFirst() {
            let last = merged[merged.count - 1]
            if next.lowerBound <= last.upperBound + 0.0005 {
                merged[merged.count - 1] = last.lowerBound ... max(last.upperBound, next.upperBound)
            } else {
                merged.append(next)
            }
        }
        return merged
    }
}

// MARK: - 4. 运镜缩放模型

enum ZoomType: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case auto
    case manual

    var displayName: String {
        switch self {
        case .auto: return "智能跟随"
        case .manual: return "手动焦点"
        }
    }
}

struct ZoomSegment: Identifiable, Equatable, Codable, Hashable, Sendable {
    let id: UUID
    var startTime: TimeInterval
    var duration: TimeInterval
    var zoomLevel: CGFloat
    var zoomCenter: CGPoint
    var isEnabled: Bool
    var zoomType: ZoomType
    var followSpeed: Double
    var focusMargin: CGFloat

    static let defaultDuration: TimeInterval = 2.0
    static let minDuration: TimeInterval = 0.5
    static let defaultZoomLevel: CGFloat = 2.0
    static let minZoomLevel: CGFloat = 1.2
    static let maxZoomLevel: CGFloat = 4.0

    var endTime: TimeInterval {
        startTime + duration
    }

    var isAutoMode: Bool { zoomType == .auto }

    var formattedZoomLevel: String {
        String(format: "%.1fx", zoomLevel)
    }

    init(
        id: UUID = UUID(),
        startTime: TimeInterval,
        duration: TimeInterval = ZoomSegment.defaultDuration,
        zoomLevel: CGFloat = ZoomSegment.defaultZoomLevel,
        zoomCenter: CGPoint = CGPoint(x: 0.5, y: 0.5),
        isEnabled: Bool = true,
        zoomType: ZoomType = .manual,
        followSpeed: Double = AutoFocusSettings.defaultFollowSpeed,
        focusMargin: CGFloat = AutoFocusSettings.defaultFocusMargin
    ) {
        self.id = id
        self.startTime = startTime
        self.duration = max(Self.minDuration, duration)
        self.zoomLevel = max(Self.minZoomLevel, min(zoomLevel, Self.maxZoomLevel))
        self.zoomCenter = zoomCenter
        self.isEnabled = isEnabled
        self.zoomType = zoomType
        self.followSpeed = AutoFocusSettings.clampFollowSpeed(followSpeed)
        self.focusMargin = AutoFocusSettings.clampFocusMargin(focusMargin)
    }

    func contains(time: TimeInterval) -> Bool {
        time >= startTime && time <= endTime
    }

    func clamped(to videoDuration: TimeInterval) -> ZoomSegment {
        guard videoDuration > 0 else { return self }
        var copy = self
        copy.startTime = max(0, min(startTime, max(0, videoDuration - Self.minDuration)))
        copy.duration = max(Self.minDuration, min(duration, max(Self.minDuration, videoDuration - copy.startTime)))
        return copy
    }
}

// MARK: - 5. 变速（快放 / 慢放）模型与序列时间映射

struct SpeedSegment: Identifiable, Equatable, Codable, Hashable, Sendable {
    let id: UUID
    var startTime: TimeInterval
    var duration: TimeInterval
    var rate: Double
    var isEnabled: Bool

    static let defaultDuration: TimeInterval = 2.0
    static let defaultRate: Double = 2.0
    static let minDuration: TimeInterval = 0.25
    static let minRate: Double = 0.25
    static let maxRate: Double = 8.0
    static let presets: [Double] = [0.25, 0.5, 0.75, 1.5, 2.0, 4.0, 8.0]

    var endTime: TimeInterval { startTime + duration }

    var formattedRate: String {
        if abs(rate - rate.rounded()) < 0.01 {
            return String(format: "%.0fx", rate)
        }
        return String(format: "%.2gx", rate)
    }

    init(
        id: UUID = UUID(),
        startTime: TimeInterval,
        duration: TimeInterval = SpeedSegment.defaultDuration,
        rate: Double = SpeedSegment.defaultRate,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.startTime = startTime
        self.duration = max(Self.minDuration, duration)
        self.rate = Self.clampRate(rate)
        self.isEnabled = isEnabled
    }

    static func clampRate(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return max(minRate, min(value, maxRate))
    }

    func contains(time: TimeInterval) -> Bool {
        time >= startTime && time <= endTime
    }

    func clamped(to videoDuration: TimeInterval) -> SpeedSegment {
        guard videoDuration > 0 else { return self }
        var copy = self
        copy.startTime = max(0, min(startTime, max(0, videoDuration - Self.minDuration)))
        copy.duration = max(Self.minDuration, min(duration, max(Self.minDuration, videoDuration - copy.startTime)))
        return copy
    }
}

struct TimelineSequenceMap: Equatable, Sendable {
    struct Span: Equatable, Sendable {
        let seqStart: Double
        let seqEnd: Double
        let rate: Double
        let outStart: Double
        let outEnd: Double

        var seqDuration: Double { max(0, seqEnd - seqStart) }
        var scaledDuration: Double { max(0, outEnd - outStart) }
    }

    let spans: [Span]
    let playableDuration: Double
    let outputDuration: Double

    init(clips: [TimelineClip], speedSegments: [SpeedSegment]) {
        let structural = TimelineSequence.layout(clips)
        let playable = TimelineSequence.playableLayout(clips)
        let totalPlayable = TimelineSequence.playableDuration(clips)
        self.playableDuration = totalPlayable

        guard totalPlayable > 0 else {
            self.spans = []
            self.outputDuration = 0
            return
        }

        // 投影启用的非 1x 变速区到可播放序列轴
        var projected: [(range: ClosedRange<Double>, rate: Double)] = []
        for seg in speedSegments where seg.isEnabled && abs(seg.rate - 1.0) > 0.001 {
            let mapped = TimelineSequence.project(
                timelineRange: seg.startTime ... seg.endTime,
                from: structural,
                to: playable
            )
            for r in mapped {
                projected.append((r, seg.rate))
            }
        }
        projected.sort { $0.range.lowerBound < $1.range.lowerBound }

        var builtSpans: [Span] = []
        var seqCursor: Double = 0
        var outCursor: Double = 0

        for item in projected {
            let s = max(seqCursor, min(item.range.lowerBound, totalPlayable))
            let e = max(s, min(item.range.upperBound, totalPlayable))
            if s - seqCursor > 0.0005 {
                let d = s - seqCursor
                builtSpans.append(Span(seqStart: seqCursor, seqEnd: s, rate: 1.0, outStart: outCursor, outEnd: outCursor + d))
                outCursor += d
            }
            if e - s > 0.0005 {
                let d = (e - s) / item.rate
                builtSpans.append(Span(seqStart: s, seqEnd: e, rate: item.rate, outStart: outCursor, outEnd: outCursor + d))
                outCursor += d
            }
            seqCursor = max(seqCursor, e)
        }

        if totalPlayable - seqCursor > 0.0005 {
            let d = totalPlayable - seqCursor
            builtSpans.append(Span(seqStart: seqCursor, seqEnd: totalPlayable, rate: 1.0, outStart: outCursor, outEnd: outCursor + d))
            outCursor += d
        }

        self.spans = builtSpans
        self.outputDuration = outCursor
    }

    var isIdentity: Bool {
        spans.allSatisfy { abs($0.rate - 1.0) <= 0.001 }
    }

    func toOutput(_ sequenceTime: Double) -> Double {
        guard !spans.isEmpty else { return max(0, sequenceTime) }
        for span in spans where sequenceTime >= span.seqStart && sequenceTime <= span.seqEnd + 0.0001 {
            let local = max(0, min(span.seqDuration, sequenceTime - span.seqStart))
            return span.outStart + local / span.rate
        }
        if sequenceTime <= 0 { return 0 }
        return outputDuration
    }

    func toSequence(_ outputTime: Double) -> Double {
        guard !spans.isEmpty else { return max(0, outputTime) }
        for span in spans where outputTime >= span.outStart && outputTime <= span.outEnd + 0.0001 {
            let local = max(0, min(span.scaledDuration, outputTime - span.outStart))
            return span.seqStart + local * span.rate
        }
        if outputTime <= 0 { return 0 }
        return playableDuration
    }

    func rate(atSequence sequenceTime: Double) -> Double {
        for span in spans where sequenceTime >= span.seqStart && sequenceTime < span.seqEnd {
            return span.rate
        }
        return 1.0
    }
}

// MARK: - 6. 自动运镜鼠标轨迹支持模型

struct AutoFocusCameraSample: Equatable, Sendable {
    var time: TimeInterval
    var center: CGPoint
}

struct VideoEditorCameraState: Equatable, Sendable {
    var zoomLevel: CGFloat = 1.0
    var center: CGPoint = CGPoint(x: 0.5, y: 0.5)
    var activeSegmentID: UUID? = nil

    static let identity = VideoEditorCameraState()
}

enum AutoFocusSettings {
    static let minZoomLevel: CGFloat = 1.1
    static let maxZoomLevel: CGFloat = 4.0
    static let defaultFollowSpeed: Double = 6.0
    static let minFollowSpeed: Double = 1.5
    static let maxFollowSpeed: Double = 14.0
    static let defaultFocusMargin: CGFloat = 0.16
    static let minFocusMargin: CGFloat = 0.0
    static let maxFocusMargin: CGFloat = 0.35

    static func clampFollowSpeed(_ value: Double) -> Double {
        max(minFollowSpeed, min(maxFollowSpeed, value))
    }

    static func clampFocusMargin(_ value: CGFloat) -> CGFloat {
        max(minFocusMargin, min(maxFocusMargin, value))
    }
}

struct RecordingMouseSampleLite: Codable, Equatable, Sendable {
    let time: TimeInterval
    let normalizedX: Double
    let normalizedY: Double
    let isMouseDown: Bool?
}

struct RecordingMetadataLite: Codable, Equatable, Sendable {
    let mouseSamples: [RecordingMouseSampleLite]
    let sourceSize: CGSize?

    static func loadSidecar(for url: URL) -> RecordingMetadataLite? {
        let base = url.deletingPathExtension()
        let sidecar = base.appendingPathExtension("snapzy-meta.json")
        guard FileManager.default.fileExists(atPath: sidecar.path),
              let data = try? Data(contentsOf: sidecar)
        else { return nil }
        return try? JSONDecoder().decode(RecordingMetadataLite.self, from: data)
    }
}

// MARK: - 7. 导出格式、音频轨道与画布布局模型

enum VideoEditorExportFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case mp4 = "MP4"
    case mov = "MOV"

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .mp4: return "mp4"
        case .mov: return "mov"
        }
    }

    var avFileType: AVFileType {
        switch self {
        case .mp4: return .mp4
        case .mov: return .mov
        }
    }

    var utType: UTType {
        switch self {
        case .mp4: return .mpeg4Movie
        case .mov: return .quickTimeMovie
        }
    }
}

enum ExportQuality: String, CaseIterable, Identifiable, Codable, Sendable {
    case high = "高画质"
    case balanced = "均衡"
    case compact = "紧凑"

    var id: String { rawValue }

    var exportPreset: String {
        switch self {
        case .high: return AVAssetExportPresetHighestQuality
        case .balanced: return AVAssetExportPreset1920x1080
        case .compact: return AVAssetExportPresetMediumQuality
        }
    }

    var bitrateMultiplier: CGFloat {
        switch self {
        case .high: return 1.0
        case .balanced: return 0.65
        case .compact: return 0.35
        }
    }
}

enum AudioExportMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case keep = "保留原声"
    case mute = "静音"
    case custom = "自定义音量"

    var id: String { rawValue }
}

enum VideoEditorAudioTrackRole: Hashable, Codable, Identifiable, Sendable {
    case systemAudio
    case microphone
    case track(index: Int)

    var id: String {
        switch self {
        case .systemAudio: return "system"
        case .microphone: return "mic"
        case .track(let i): return "track-\(i)"
        }
    }

    var title: String {
        switch self {
        case .systemAudio: return "系统音频"
        case .microphone: return "麦克风"
        case .track(let i): return "音轨 \(i + 1)"
        }
    }

    static func roles(forAudioTrackCount count: Int) -> [VideoEditorAudioTrackRole] {
        guard count > 0 else { return [] }
        if count == 2 { return [.systemAudio, .microphone] }
        return (0 ..< count).map { .track(index: $0) }
    }
}

enum ExportDimensionPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case original = "原始尺寸"
    case percent90 = "90%"
    case percent75 = "75%"
    case percent50 = "50%"
    case percent25 = "25%"
    case ratio16x9 = "16:9 横屏"
    case ratio4x3 = "4:3 传统"
    case ratio1x1 = "1:1 方形"
    case ratio9x16 = "9:16 竖屏"
    case custom = "自定义"

    var id: String { rawValue }

    static var percentagePresets: [ExportDimensionPreset] {
        [.original, .percent90, .percent75, .percent50, .percent25]
    }

    static var aspectPresets: [ExportDimensionPreset] {
        [.ratio16x9, .ratio4x3, .ratio1x1, .ratio9x16]
    }

    var scaleFactor: CGFloat? {
        switch self {
        case .original: return 1.0
        case .percent90: return 0.9
        case .percent75: return 0.75
        case .percent50: return 0.5
        case .percent25: return 0.25
        default: return nil
        }
    }

    var targetAspectRatio: CGFloat? {
        switch self {
        case .ratio16x9: return 16.0 / 9.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio1x1: return 1.0
        case .ratio9x16: return 9.0 / 16.0
        default: return nil
        }
    }
}

struct ExportSettings: Equatable, Codable, Sendable {
    var format: VideoEditorExportFormat = .mp4
    var quality: ExportQuality = .high
    var audioMode: AudioExportMode = .keep
    var systemVolume: Float = 1.0
    var micVolume: Float = 1.0
    var dimensionPreset: ExportDimensionPreset = .original
    var customWidth: Int = 1920
    var customHeight: Int = 1080

    var shouldIncludeAudio: Bool {
        audioMode != .mute
    }

    func effectiveVolume(for role: VideoEditorAudioTrackRole) -> Float {
        switch audioMode {
        case .keep: return 1.0
        case .mute: return 0.0
        case .custom:
            switch role {
            case .systemAudio: return systemVolume
            case .microphone: return micVolume
            case .track(let index):
                return index == 0 ? systemVolume : micVolume
            }
        }
    }

    func exportSize(from naturalSize: CGSize) -> CGSize {
        let safeCustomW = max(16, min(7680, customWidth))
        let safeCustomH = max(16, min(7680, customHeight))
        guard naturalSize.width > 0, naturalSize.height > 0 else {
            return Self.evenDimensions(CGSize(width: CGFloat(safeCustomW), height: CGFloat(safeCustomH)))
        }

        let target: CGSize
        switch dimensionPreset {
        case .original:
            target = naturalSize
        case .percent90, .percent75, .percent50, .percent25:
            let factor = dimensionPreset.scaleFactor ?? 1.0
            target = CGSize(width: naturalSize.width * factor, height: naturalSize.height * factor)
        case .ratio16x9, .ratio4x3, .ratio1x1, .ratio9x16:
            let ratio = dimensionPreset.targetAspectRatio ?? (naturalSize.width / naturalSize.height)
            let maxDim = max(naturalSize.width, naturalSize.height)
            let minDim = min(naturalSize.width, naturalSize.height)
            if abs(ratio - 1.0) < 0.001 {
                target = CGSize(width: minDim, height: minDim)
            } else if ratio > 1.0 {
                target = CGSize(width: maxDim, height: maxDim / ratio)
            } else {
                target = CGSize(width: maxDim * ratio, height: maxDim)
            }
        case .custom:
            target = CGSize(width: CGFloat(safeCustomW), height: CGFloat(safeCustomH))
        }

        return Self.evenDimensions(target)
    }

    static func evenDimensions(_ size: CGSize) -> CGSize {
        let w = max(2, Int(size.width.rounded()) & ~1)
        let h = max(2, Int(size.height.rounded()) & ~1)
        return CGSize(width: w, height: h)
    }
}

enum VideoEditorExportLayout {
    static func aspectFitRect(sourceSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard sourceSize.width > 0, sourceSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scale = min(containerSize.width / sourceSize.width, containerSize.height / sourceSize.height)
        let fittedW = sourceSize.width * scale
        let fittedH = sourceSize.height * scale
        return CGRect(
            x: (containerSize.width - fittedW) * 0.5,
            y: (containerSize.height - fittedH) * 0.5,
            width: fittedW,
            height: fittedH
        )
    }

    static func canvasSize(
        exportSize: CGSize,
        backgroundStyle: VideoEditorBackgroundStyle,
        padding: CGFloat
    ) -> CGSize {
        guard backgroundStyle != .none || padding > 0.5 else {
            return ExportSettings.evenDimensions(exportSize)
        }
        return ExportSettings.evenDimensions(
            CGSize(
                width: exportSize.width + padding * 2,
                height: exportSize.height + padding * 2
            )
        )
    }
}

// MARK: - 8. 时间轴视口缩放/平移状态

@MainActor
final class VideoEditorTimelineViewport: ObservableObject {
    @Published var zoomLevel: CGFloat = 1.0
    @Published var scrollOffset: CGFloat = 0
    @Published var viewportWidth: CGFloat = 640
    @Published var durationSeconds: TimeInterval = 0

    static let minZoom: CGFloat = 1.0
    static let maxZoom: CGFloat = 12.0

    var contentWidth: CGFloat {
        max(viewportWidth, viewportWidth * zoomLevel)
    }

    var maxScrollOffset: CGFloat {
        max(0, contentWidth - viewportWidth)
    }

    var canZoomIn: Bool { zoomLevel < Self.maxZoom - 0.01 }
    var canZoomOut: Bool { zoomLevel > Self.minZoom + 0.01 }

    func x(for time: TimeInterval) -> CGFloat {
        guard durationSeconds > 0 else { return 0 }
        let clamped = max(0, min(time, durationSeconds))
        return CGFloat(clamped / durationSeconds) * contentWidth
    }

    func time(for contentX: CGFloat) -> TimeInterval {
        guard contentWidth > 0, durationSeconds > 0 else { return 0 }
        let clamped = max(0, min(contentX, contentWidth))
        return TimeInterval(clamped / contentWidth) * durationSeconds
    }

    func clampScroll() {
        scrollOffset = max(0, min(scrollOffset, maxScrollOffset))
    }

    func resetZoom() {
        zoomLevel = Self.minZoom
        scrollOffset = 0
    }

    func setZoom(
        _ targetZoom: CGFloat,
        keepingTimeAtViewportX anchorTime: TimeInterval,
        anchorViewportX: CGFloat
    ) {
        let clampedZoom = max(Self.minZoom, min(Self.maxZoom, targetZoom))
        zoomLevel = clampedZoom
        let newContentX = x(for: anchorTime)
        scrollOffset = newContentX - anchorViewportX
        clampScroll()
    }

    func zoom(by factor: CGFloat, anchorTime: TimeInterval, anchorViewportX: CGFloat) {
        setZoom(zoomLevel * factor, keepingTimeAtViewportX: anchorTime, anchorViewportX: anchorViewportX)
    }

    func pan(byContentDeltaX dx: CGFloat, contentDeltaY dy: CGFloat) {
        let dominant = abs(dx) >= abs(dy) ? dx : dy
        scrollOffset -= dominant
        clampScroll()
    }

    func targetScrollToKeepVisible(contentX: CGFloat, margin: CGFloat) -> CGFloat? {
        guard viewportWidth > 0, maxScrollOffset > 0 else { return nil }
        if contentX < scrollOffset + margin {
            return max(0, contentX - margin)
        } else if contentX > scrollOffset + viewportWidth - margin {
            return min(maxScrollOffset, contentX - viewportWidth + margin)
        }
        return nil
    }

    static func scrollZoomFactor(deltaY: CGFloat, hasPreciseScrollingDeltas: Bool) -> CGFloat? {
        guard deltaY != 0 else { return nil }
        let step = hasPreciseScrollingDeltas ? deltaY * 0.008 : deltaY * 0.08
        return max(0.75, min(1.35, 1.0 + step))
    }
}

// MARK: - 9. 撤销 / 重做动作与导出快照

enum EditorAction: Equatable {
    case trimStart(old: CMTime, new: CMTime)
    case trimEnd(old: CMTime, new: CMTime)
    case addZoom(segment: ZoomSegment)
    case removeZoom(segment: ZoomSegment)
    case updateZoom(old: ZoomSegment, new: ZoomSegment)
    case addSpeed(segment: SpeedSegment)
    case removeSpeed(segment: SpeedSegment)
    case updateSpeed(old: SpeedSegment, new: SpeedSegment)
    case toggleMute(oldMuted: Bool, newMuted: Bool, oldAudioMode: AudioExportMode, newAudioMode: AudioExportMode)
    case updateZoomTransitionDuration(old: TimeInterval, new: TimeInterval)
    case updateBackground(
        oldStyle: VideoEditorBackgroundStyle, newStyle: VideoEditorBackgroundStyle,
        oldPadding: CGFloat, newPadding: CGFloat,
        oldShadow: CGFloat, newShadow: CGFloat,
        oldCorner: CGFloat, newCorner: CGFloat,
        oldAlignment: VideoEditorImageAlignment, newAlignment: VideoEditorImageAlignment,
        oldAspectRatio: VideoEditorAspectRatioOption, newAspectRatio: VideoEditorAspectRatioOption
    )
    case addClip(clip: TimelineClip, index: Int)
    case removeClip(clip: TimelineClip, index: Int)
    case updateClip(old: TimelineClip, new: TimelineClip)
    case moveClip(id: UUID, fromIndex: Int, toIndex: Int)
    case splitClip(original: TimelineClip, index: Int, first: TimelineClip, second: TimelineClip)
    case mergeSplitClip(original: TimelineClip, index: Int, first: TimelineClip, second: TimelineClip)
    case addTransition(segment: VideoTransitionSegment)
    case removeTransition(segment: VideoTransitionSegment)
    case updateTransition(old: VideoTransitionSegment, new: VideoTransitionSegment)
}

struct VideoEditorExportSnapshot: Sendable {
    let sourceURL: URL
    let assetURL: URL
    let clips: [TimelineClip]
    let zoomSegments: [ZoomSegment]
    let transitions: [VideoTransitionSegment]
    let speedSegments: [SpeedSegment]
    let autoFocusPaths: [UUID: [AutoFocusCameraSample]]
    let zoomTransitionDuration: TimeInterval
    let backgroundStyle: VideoEditorBackgroundStyle
    let backgroundPadding: CGFloat
    let backgroundShadowIntensity: CGFloat
    let backgroundCornerRadius: CGFloat
    let backgroundAlignment: VideoEditorImageAlignment
    let naturalSize: CGSize
    let duration: CMTime
    let exportSettings: ExportSettings
    let audioTrackRoles: [VideoEditorAudioTrackRole]
    let originalAudioSettings: VideoAudioTrackSettings
    let backgroundMusic: VideoBackgroundMusicTrack?
    let colorAdjustments: ColorAdjustments
    let filterSettings: FilterSettings

    var fileExtension: String {
        exportSettings.format.fileExtension
    }

    var isGIF: Bool {
        sourceURL.pathExtension.lowercased() == "gif"
    }

    var primaryClips: [TimelineClip] {
        clips.filter(\.isPrimary)
    }

    var trimStart: CMTime {
        let start = primaryClips.map(\.sourceStart).min() ?? 0
        return CMTime(seconds: start, preferredTimescale: 600)
    }

    var trimEnd: CMTime {
        let end = primaryClips.map(\.sourceEnd).max() ?? CMTimeGetSeconds(duration)
        return CMTime(seconds: end, preferredTimescale: 600)
    }

    var hasSequenceEdits: Bool {
        clips.count > 1 || clips.contains { !$0.isPrimary }
    }

    var hasInsertedClips: Bool {
        clips.contains { !$0.isPrimary }
    }

    var hasSpeedSegments: Bool {
        speedSegments.contains { $0.isEnabled && abs($0.rate - 1.0) > 0.001 }
    }

    var placements: [TimelineSequence.Placement] {
        TimelineSequence.layout(clips)
    }

    var playbackPlacements: [TimelineSequence.Placement] {
        TimelineSequence.playableLayout(clips)
    }

    var sequenceMap: TimelineSequenceMap {
        TimelineSequenceMap(clips: clips, speedSegments: speedSegments)
    }

    func projectToPlaybackSequence(timelineRange: ClosedRange<TimeInterval>) -> [ClosedRange<TimeInterval>] {
        TimelineSequence.project(
            timelineRange: timelineRange,
            from: placements,
            to: playbackPlacements
        )
    }
}
