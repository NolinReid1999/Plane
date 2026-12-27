//
//  CollageEngine.swift
//  LiteView
//
//  Snapzy-inspired multi-image collage layout, magnetic edge snapping, and
//  high-resolution canvas compositor (layout & snapping logic adapted from
//  Snapzy's CombineImagesLayout & CombineSnapping, BSD 3-Clause, © 2026 Trong Duong Duc).
//

import AppKit
import CoreGraphics
import CoreImage
import Foundation

/// 拼图预设排列模板
enum CollageLayoutTemplate: String, CaseIterable, Identifiable {
    case horizontal = "全部水平排列"
    case vertical = "全部竖直排列"
    case autoCompact = "自动排列"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .horizontal: return "rectangle.split.3x1"
        case .vertical: return "rectangle.split.1x2"
        case .autoCompact: return "rectangle.3.group"
        }
    }

    var tooltip: String {
        switch self {
        case .horizontal: return "全部水平排列"
        case .vertical: return "全部竖直排列"
        case .autoCompact: return "自动排列（智能拼合使总长与总宽最小）"
        }
    }
}

/// 拼图画布中的单张图片图层（坐标系：左上角原点 Y 轴向下，画布像素单位）
struct CollageImageItem: Identifiable, Equatable {
    let id: UUID
    let sourceEntryID: String?
    let sourceURL: URL?
    let cgImage: CGImage
    let naturalSize: CGSize
    var frame: CGRect

    init(
        id: UUID = UUID(),
        sourceEntryID: String? = nil,
        sourceURL: URL? = nil,
        cgImage: CGImage,
        frame: CGRect? = nil
    ) {
        self.id = id
        self.sourceEntryID = sourceEntryID
        self.sourceURL = sourceURL
        self.cgImage = cgImage
        let sz = CGSize(width: max(1, CGFloat(cgImage.width)), height: max(1, CGFloat(cgImage.height)))
        self.naturalSize = sz
        self.frame = frame ?? CGRect(origin: .zero, size: sz)
    }

    var aspectRatio: CGFloat {
        naturalSize.width / max(1, naturalSize.height)
    }

    static func == (lhs: CollageImageItem, rhs: CollageImageItem) -> Bool {
        lhs.id == rhs.id && lhs.frame == rhs.frame && lhs.sourceEntryID == rhs.sourceEntryID
    }
}

/// 拖拽吸附时在画布上实时显示的对齐参考线（画布坐标）
struct CollageSnapGuide: Equatable {
    let start: CGPoint
    let end: CGPoint
}

struct CollageSnapResult: Equatable {
    let frame: CGRect
    let guides: [CollageSnapGuide]
}

// MARK: - Snapzy-Inspired Collage Layout Engine

enum CollageLayoutEngine {
    /// 避免超大原图拼合时内存爆炸，单边安全上限 6000px
    static let maxCompositeEdge: CGFloat = 6000

    /// 对所有拼图图层应用预设模板，返回归一化到 (0, 0) 原点的新布局和画布尺寸
    static func applyTemplate(
        _ template: CollageLayoutTemplate,
        items: [CollageImageItem],
        gap: CGFloat = 0
    ) -> (items: [CollageImageItem], canvasSize: CGSize) {
        guard !items.isEmpty else { return ([], .zero) }
        if items.count == 1 {
            var single = items[0]
            let sz = clampedSingleSize(single.naturalSize)
            single.frame = CGRect(origin: .zero, size: sz)
            return ([single], sz)
        }

        let safeGap = max(0, gap)
        let rows: [[Int]]
        switch template {
        case .horizontal:
            rows = [Array(0..<items.count)]
        case .vertical:
            rows = (0..<items.count).map { [$0] }
        case .autoCompact:
            rows = optimalCompactRows(for: items, gap: safeGap)
        }

        return layoutJustifiedRows(rows: rows, items: items, gap: safeGap)
    }

    /// 自动排列：寻找使整体画布「长 + 宽（周长）」最小且无多余留白的紧凑分行方案
    /// 数学原理：在固定总画面面积下，行高对齐的无隙拼合画布总宽 W、总高 H 满足
    /// W/H = 1 / Σ(1 / S_r)（S_r 为第 r 行各图宽高比之和）。枚举 / 动态规划寻找
    /// 最小化 (W + H) + 0.25 * max(W, H) + 缩放均衡惩罚的最优分行。
    private static func optimalCompactRows(for items: [CollageImageItem], gap: CGFloat) -> [[Int]] {
        let n = items.count
        let aspects: [CGFloat] = items.map { max(0.2, min(5.0, $0.aspectRatio)) }

        func scorePartition(_ rows: [[Int]]) -> CGFloat {
            guard !rows.isEmpty else { return .greatestFiniteMagnitude }
            var invSum: CGFloat = 0
            var rowAspects: [CGFloat] = []
            rowAspects.reserveCapacity(rows.count)
            for row in rows {
                let s = row.reduce(CGFloat(0)) { $0 + aspects[$1] }
                guard s > 0.001 else { return .greatestFiniteMagnitude }
                rowAspects.append(s)
                invSum += 1.0 / s
            }
            // 归一化到单位总面积 A = 1.0：总宽高比 R = 1 / invSum
            // W = sqrt(R), H = 1 / sqrt(R)
            let totalAspect = 1.0 / max(invSum, 0.0001)
            let w = sqrt(totalAspect)
            let h = 1.0 / max(w, 0.0001)

            // 核心目标：使长 + 宽最小，同时尽量压低最长边
            var score = (w + h) + 0.22 * max(w, h)

            // 轻微平衡各行高度差异，避免某张图被缩得过小或拉得过大
            let rowHeights = rowAspects.map { w / $0 }
            if let minH = rowHeights.min(), let maxH = rowHeights.max(), minH > 0.0001 {
                let ratio = maxH / minH
                if ratio > 1.6 {
                    score += (ratio - 1.6) * 0.14
                }
            }
            return score
        }

        // 当图片数量 <= 12 时，利用精准 DP 搜索全局最优分行（保留用户选择顺序）
        if n <= 12 {
            var bestRows: [[Int]] = [Array(0..<n)]
            var bestScore: CGFloat = scorePartition(bestRows)

            // 枚举所有有序连续分行（共 2^(n-1) 种，n<=12 最多 2048 种，耗时 < 0.3ms）
            let totalMasks = 1 << (n - 1)
            for mask in 0..<totalMasks {
                var rows: [[Int]] = []
                var currentRow: [Int] = [0]
                for i in 1..<n {
                    if (mask & (1 << (i - 1))) != 0 {
                        rows.append(currentRow)
                        currentRow = [i]
                    } else {
                        currentRow.append(i)
                    }
                }
                rows.append(currentRow)
                let s = scorePartition(rows)
                if s < bestScore {
                    bestScore = s
                    bestRows = rows
                }
            }
            return bestRows
        }

        // 当图片数量 > 12 时，采用目标行宽高比贪心均衡分行（O(N) 极速逼近正方形最小周长）
        let totalAspectSum = aspects.reduce(0, +)
        let targetRowAspect = max(1.0, sqrt(totalAspectSum))
        var rows: [[Int]] = []
        var curRow: [Int] = []
        var curSum: CGFloat = 0
        for i in 0..<n {
            let a = aspects[i]
            if !curRow.isEmpty && abs((curSum + a) - targetRowAspect) > abs(curSum - targetRowAspect) {
                rows.append(curRow)
                curRow = [i]
                curSum = a
            } else {
                curRow.append(i)
                curSum += a
            }
        }
        if !curRow.isEmpty {
            rows.append(curRow)
        }
        return rows
    }

    /// Snapzy Justified-Rows 排布器（所有行等宽，同行图片等高，无缝拼接）
    private static func layoutJustifiedRows(
        rows: [[Int]],
        items: [CollageImageItem],
        gap: CGFloat
    ) -> (items: [CollageImageItem], canvasSize: CGSize) {
        guard !rows.isEmpty else { return (items, .zero) }

        // 参考总宽度：取首行按原图平均高度铺开的自然宽度，使清晰度接近原始像素
        let firstRow = rows[0]
        let refRowHeights = firstRow.map { items[$0].naturalSize.height }
        let baseRowHeight = max(240, min(2000, refRowHeights.reduce(0, +) / CGFloat(max(1, refRowHeights.count))))
        let firstRowAspect = firstRow.reduce(CGFloat(0)) { $0 + items[$1].aspectRatio }
        var contentWidth = baseRowHeight * firstRowAspect + gap * CGFloat(max(0, firstRow.count - 1))

        // 计算未限幅前的总高度
        func computeTotalHeight(forWidth W: CGFloat) -> CGFloat {
            var y: CGFloat = 0
            for row in rows {
                let rowAspect = max(0.01, row.reduce(CGFloat(0)) { $0 + items[$1].aspectRatio })
                let availW = max(1, W - gap * CGFloat(max(0, row.count - 1)))
                let h = availW / rowAspect
                y += h + gap
            }
            return max(1, y - gap)
        }

        let rawH = computeTotalHeight(forWidth: contentWidth)
        let maxSide = max(contentWidth, rawH)
        if maxSide > maxCompositeEdge {
            let shrink = maxCompositeEdge / maxSide
            contentWidth = max(1, (contentWidth * shrink).rounded())
        }

        let minRowH = max(1, min(16, (maxCompositeEdge / CGFloat(max(1, rows.count))).rounded(.down)))
        var updated = items
        var cursorY: CGFloat = 0
        for row in rows {
            let rowAspect = max(0.01, row.reduce(CGFloat(0)) { $0 + items[$1].aspectRatio })
            let gapCount = CGFloat(max(0, row.count - 1))
            let effectiveGap: CGFloat = gapCount > 0
                ? min(gap, max(0, (contentWidth - CGFloat(row.count)) / gapCount))
                : 0
            let availW = max(CGFloat(row.count), contentWidth - effectiveGap * gapCount)
            let exactRowHeight = availW / rowAspect
            let rowHeight = max(minRowH, exactRowHeight.rounded())
            let minRowItemAspect = row.map { items[$0].aspectRatio }.min() ?? 1.0
            let proportionalMinW = floor(availW * minRowItemAspect / rowAspect)
            let budgetMinW = floor(availW / CGFloat(max(1, row.count)))
            let minItemW = max(1, min(16, min(proportionalMinW, budgetMinW)))

            // 使用精确累计横坐标并保留剩余项最小预算，彻底避免多图宽行（含 >375 图）越界溢出或挤压
            var accumRatio: CGFloat = 0
            var cursorX: CGFloat = 0
            let targetRowEnd = max(CGFloat(row.count), contentWidth.rounded())
            for (colIdx, idx) in row.enumerated() {
                accumRatio += items[idx].aspectRatio
                let remainingAfter = row.count - 1 - colIdx
                let maxAllowedEndX = targetRowEnd - CGFloat(remainingAfter) * (minItemW + effectiveGap)
                let rawEndX: CGFloat
                if colIdx == row.count - 1 {
                    rawEndX = targetRowEnd
                } else {
                    rawEndX = (availW * (accumRatio / rowAspect) + effectiveGap * CGFloat(colIdx)).rounded()
                }
                let endX = max(cursorX + 1, min(maxAllowedEndX, max(cursorX + minItemW, rawEndX)))
                let width = max(1, endX - cursorX)
                updated[idx].frame = CGRect(x: cursorX, y: cursorY, width: width, height: rowHeight)
                cursorX += width + effectiveGap
            }
            cursorY += rowHeight + gap
        }

        return normalizeBounds(items: updated)
    }

    /// 保持宽高比的尺寸限幅（避免全景超宽/超长图在缩放或归一化时被单边硬钳位拉变形）
    static func aspectPreservingClampedSize(
        width: CGFloat,
        height: CGFloat,
        aspectRatio: CGFloat,
        minShortEdge: CGFloat = 16,
        maxLongEdge: CGFloat = maxCompositeEdge
    ) -> CGSize {
        let ar = max(0.01, aspectRatio)
        var w = max(1, width)
        var h = max(1, height)
        if ar >= 1 {
            h = max(minShortEdge, h)
            w = h * ar
            if w > maxLongEdge {
                w = maxLongEdge
                h = max(1, w / ar)
            }
        } else {
            w = max(minShortEdge, w)
            h = w / ar
            if h > maxLongEdge {
                h = maxLongEdge
                w = max(1, h * ar)
            }
        }
        return CGSize(width: max(1, w.rounded()), height: max(1, h.rounded()))
    }

    /// 将所有拼图图层整体平移使左上角对齐 (0, 0)，并计算紧贴画布尺寸
    static func normalizeBounds(items: [CollageImageItem]) -> (items: [CollageImageItem], canvasSize: CGSize) {
        guard !items.isEmpty else { return ([], .zero) }
        var union = items[0].frame
        for it in items.dropFirst() {
            union = union.union(it.frame)
        }
        let shiftX = -union.minX
        let shiftY = -union.minY
        var result = items
        for i in result.indices {
            let minX = (result[i].frame.minX + shiftX).rounded()
            let minY = (result[i].frame.minY + shiftY).rounded()
            let maxX = (result[i].frame.maxX + shiftX).rounded()
            let maxY = (result[i].frame.maxY + shiftY).rounded()
            result[i].frame = CGRect(
                x: minX,
                y: minY,
                width: max(1, maxX - minX),
                height: max(1, maxY - minY)
            )
        }
        var finalUnion = result[0].frame
        for it in result.dropFirst() {
            finalUnion = finalUnion.union(it.frame)
        }
        let maxSide = max(finalUnion.maxX, finalUnion.maxY)
        if maxSide > maxCompositeEdge {
            let scale = maxCompositeEdge / maxSide
            for i in result.indices {
                let minX = (result[i].frame.minX * scale).rounded()
                let minY = (result[i].frame.minY * scale).rounded()
                let maxX = (result[i].frame.maxX * scale).rounded()
                let maxY = (result[i].frame.maxY * scale).rounded()
                result[i].frame = CGRect(
                    x: minX,
                    y: minY,
                    width: max(1, maxX - minX),
                    height: max(1, maxY - minY)
                )
            }
            finalUnion = result[0].frame
            for it in result.dropFirst() {
                finalUnion = finalUnion.union(it.frame)
            }
        }
        let canvasW = max(1, min(maxCompositeEdge, finalUnion.maxX.rounded()))
        let canvasH = max(1, min(maxCompositeEdge, finalUnion.maxY.rounded()))
        return (result, CGSize(width: canvasW, height: canvasH))
    }

    /// 新添加图片时自动贴在现有画布右侧，匹配合理高度
    static func appendItems(
        _ newItems: [CollageImageItem],
        to existing: [CollageImageItem],
        gap: CGFloat = 0
    ) -> (items: [CollageImageItem], canvasSize: CGSize) {
        guard !newItems.isEmpty else { return normalizeBounds(items: existing) }
        guard !existing.isEmpty else {
            return applyTemplate(.autoCompact, items: newItems, gap: gap)
        }
        var union = existing[0].frame
        for it in existing.dropFirst() {
            union = union.union(it.frame)
        }
        let targetH = max(120, min(union.height, existing.last?.frame.height ?? union.height))
        var cursorX = union.maxX + max(0, gap)
        var combined = existing
        for var item in newItems {
            let w = max(1, (targetH * item.aspectRatio).rounded())
            item.frame = CGRect(x: cursorX, y: union.minY, width: w, height: max(1, targetH.rounded()))
            combined.append(item)
            cursorX += w + max(0, gap)
        }
        return normalizeBounds(items: combined)
    }

    private static func clampedSingleSize(_ size: CGSize) -> CGSize {
        let safeW = max(1, size.width)
        let safeH = max(1, size.height)
        let maxSide = max(safeW, safeH)
        if maxSide > maxCompositeEdge {
            let s = maxCompositeEdge / maxSide
            return CGSize(width: max(1, (safeW * s).rounded()), height: max(1, (safeH * s).rounded()))
        }
        let minSide = min(safeW, safeH)
        if minSide < 16 {
            let upScale = min(16.0 / minSide, maxCompositeEdge / maxSide)
            return CGSize(width: max(1, (safeW * upScale).rounded()), height: max(1, (safeH * upScale).rounded()))
        }
        return CGSize(width: safeW.rounded(), height: safeH.rounded())
    }
}

// MARK: - Snapzy-Style Magnetic Edge Snapping Engine

enum CollageSnappingEngine {
    /// 解析拖拽图层的边缘自动吸附（支持相邻边紧贴 + 同侧/居中对齐 + 生成实时参考线）
    static func resolveSnap(
        draggedFrame: CGRect,
        otherFrames: [CGRect],
        gap: CGFloat = 0,
        tolerance: CGFloat
    ) -> CollageSnapResult {
        guard !otherFrames.isEmpty, tolerance > 0 else {
            return CollageSnapResult(frame: draggedFrame, guides: [])
        }

        let safeGap = max(0, gap)

        var bestX: (newMinX: CGFloat, dist: CGFloat, guideX: CGFloat, otherRect: CGRect)?
        var bestY: (newMinY: CGFloat, dist: CGFloat, guideY: CGFloat, otherRect: CGRect)?

        for other in otherFrames {
            // X 轴候选吸附：左贴右、右贴左、左对齐、右对齐、水平中线对齐
            let xCandidates: [(newMinX: CGFloat, guideX: CGFloat)] = [
                (other.maxX + safeGap, other.maxX),
                (other.minX - safeGap - draggedFrame.width, other.minX),
                (other.minX, other.minX),
                (other.maxX - draggedFrame.width, other.maxX),
                (other.midX - draggedFrame.width * 0.5, other.midX)
            ]
            for cand in xCandidates {
                let d = abs(draggedFrame.minX - cand.newMinX)
                if d <= tolerance {
                    if bestX == nil || d < bestX!.dist {
                        bestX = (cand.newMinX, d, cand.guideX, other)
                    }
                }
            }

            // Y 轴候选吸附：上贴下、下贴上、顶对齐、底对齐、垂直中线对齐
            let yCandidates: [(newMinY: CGFloat, guideY: CGFloat)] = [
                (other.maxY + safeGap, other.maxY),
                (other.minY - safeGap - draggedFrame.height, other.minY),
                (other.minY, other.minY),
                (other.maxY - draggedFrame.height, other.maxY),
                (other.midY - draggedFrame.height * 0.5, other.midY)
            ]
            for cand in yCandidates {
                let d = abs(draggedFrame.minY - cand.newMinY)
                if d <= tolerance {
                    if bestY == nil || d < bestY!.dist {
                        bestY = (cand.newMinY, d, cand.guideY, other)
                    }
                }
            }
        }

        var snapped = draggedFrame
        var guides: [CollageSnapGuide] = []

        if let bx = bestX {
            snapped.origin.x = bx.newMinX.rounded()
        }
        if let by = bestY {
            snapped.origin.y = by.newMinY.rounded()
        }

        if let bx = bestX {
            let minY = min(snapped.minY, bx.otherRect.minY) - 12
            let maxY = max(snapped.maxY, bx.otherRect.maxY) + 12
            guides.append(CollageSnapGuide(
                start: CGPoint(x: bx.guideX, y: minY),
                end: CGPoint(x: bx.guideX, y: maxY)
            ))
        }
        if let by = bestY {
            let minX = min(snapped.minX, by.otherRect.minX) - 12
            let maxX = max(snapped.maxX, by.otherRect.maxX) + 12
            guides.append(CollageSnapGuide(
                start: CGPoint(x: minX, y: by.guideY),
                end: CGPoint(x: maxX, y: by.guideY)
            ))
        }

        return CollageSnapResult(frame: snapped, guides: guides)
    }
}

// MARK: - High-Resolution Collage Compositor

enum CollageCompositor {
    /// 将所有拼图图层按当前坐标合成为高清 CGImage（供高级编辑全部调色/滤镜/裁剪/标注/导出管线作为统一画布使用）
    static func composite(items: [CollageImageItem], canvasSize: CGSize) -> CGImage? {
        let w = max(1, Int(canvasSize.width.rounded()))
        let h = max(1, Int(canvasSize.height.rounded()))
        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))

        // CoreGraphics 原点在左下角；item.frame 使用左上角原点 Y-down，因此转换 Y = h - frame.maxY
        let totalH = CGFloat(h)
        for item in items {
            let drawRect = CGRect(
                x: item.frame.minX,
                y: totalH - item.frame.maxY,
                width: item.frame.width,
                height: item.frame.height
            )
            ctx.draw(item.cgImage, in: drawRect)
        }
        return ctx.makeImage()
    }
}
