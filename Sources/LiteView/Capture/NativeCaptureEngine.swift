//
//  NativeCaptureEngine.swift
//  LiteView
//
//  macOS 26/27 native ScreenCaptureKit screenshot engine using SCScreenshotManager.captureScreenshot
//  with SCScreenshotConfiguration (.local display intent, full Retina scale, lossless Display P3),
//  pixel-exact frozen snapshot cropping, Vision OCR, and DPI-aware pasteboard writing.
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

// MARK: - Coordinate & Screen Helpers

extension NSScreen {
    var cgDisplayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map {
            CGDirectDisplayID($0.uint32Value)
        }
    }
}

enum CaptureGeometry {
    static var primaryScreenHeight: CGFloat {
        let mainID = CGMainDisplayID()
        if let main = NSScreen.screens.first(where: { $0.cgDisplayID == mainID }) {
            return main.frame.height
        }
        return NSScreen.screens.first?.frame.height ?? 900
    }

    /// Convert AppKit global rect (bottom-left origin) to Quartz global rect (top-left origin).
    static func quartzRect(fromAppKitGlobal appKitRect: CGRect) -> CGRect {
        CGRect(
            x: appKitRect.origin.x,
            y: primaryScreenHeight - appKitRect.maxY,
            width: appKitRect.width,
            height: appKitRect.height
        )
    }

    /// Convert Quartz global rect (top-left origin) to AppKit global rect (bottom-left origin).
    static func appKitRect(fromQuartzGlobal quartzRect: CGRect) -> CGRect {
        CGRect(
            x: quartzRect.origin.x,
            y: primaryScreenHeight - quartzRect.maxY,
            width: quartzRect.width,
            height: quartzRect.height
        )
    }

    static func pixelAlignedRect(_ rect: CGRect, scaleFactor: CGFloat, bounds: CGRect) -> CGRect {
        guard scaleFactor > 0 else { return rect.intersection(bounds) }
        let minX = floor(rect.minX * scaleFactor) / scaleFactor
        let minY = floor(rect.minY * scaleFactor) / scaleFactor
        let maxX = ceil(rect.maxX * scaleFactor) / scaleFactor
        let maxY = ceil(rect.maxY * scaleFactor) / scaleFactor
        return CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        ).intersection(bounds)
    }

    static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first(where: { $0.cgDisplayID == displayID })
    }

    static func screenContaining(appKitRect rect: CGRect) -> NSScreen? {
        var best: NSScreen?
        var bestArea: CGFloat = 0
        for screen in NSScreen.screens {
            let inter = screen.frame.intersection(rect)
            let area = inter.width * inter.height
            if area > bestArea {
                bestArea = area
                best = screen
            }
        }
        return best ?? NSScreen.main ?? NSScreen.screens.first
    }

    static func displayIDAtMouse() -> CGDirectDisplayID {
        let loc = NSEvent.mouseLocation
        if let hit = NSScreen.screens.first(where: { $0.frame.contains(loc) }),
           let id = hit.cgDisplayID {
            return id
        }
        return CGMainDisplayID()
    }
}

// MARK: - Frozen Display Snapshot

struct FrozenDisplaySnapshot: Sendable {
    let displayID: CGDirectDisplayID
    let screenFrameAppKit: CGRect
    let scaleFactor: CGFloat
    let image: CGImage

    var actualScaleFactor: CGFloat {
        guard screenFrameAppKit.width > 0, screenFrameAppKit.height > 0 else {
            return max(scaleFactor, 1)
        }
        let sx = CGFloat(image.width) / screenFrameAppKit.width
        let sy = CGFloat(image.height) / screenFrameAppKit.height
        return max(sx, sy, 1)
    }
}

// MARK: - Native Screenshot Engine

@MainActor
final class NativeCaptureEngine {
    static let shared = NativeCaptureEngine()

    private init() {}

    static var ownWindowNumbers: Set<Int> {
        Set(NSApp.windows.map(\.windowNumber))
    }

    static var pinnedWindowNumbers: Set<Int> {
        Set(NSApp.windows.filter { $0 is PinnedScreenshotWindow }.map(\.windowNumber))
    }

    static var ownChromePanelNumbers: Set<Int> {
        Set(NSApp.windows.filter { ($0 is NSPanel) && !($0 is PinnedScreenshotWindow) }.map(\.windowNumber))
    }

    static func excludedOwnWindowNumbers(
        includeOwnApp: Bool,
        includePinnedWindows: Bool? = nil
    ) -> Set<Int> {
        let includePinned = includePinnedWindows ?? CapturePreferences.shared.includePinnedWindowsInCapture
        var excluded = includeOwnApp ? ownChromePanelNumbers : ownWindowNumbers
        if includePinned {
            excluded.subtract(pinnedWindowNumbers)
        } else {
            excluded.formUnion(pinnedWindowNumbers)
        }
        return excluded
    }

    /// 桌面图标（Finder 桌面层）与桌面小组件（通知中心进程的桌面层窗口）— 按设置在截图/录屏时排除
    static func desktopDecorationWindows(in content: SCShareableContent) -> [SCWindow] {
        let prefs = CapturePreferences.shared
        let hideIcons = prefs.hideDesktopIcons
        let hideWidgets = prefs.hideDesktopWidgets
        guard hideIcons || hideWidgets else { return [] }
        return content.windows.filter { win in
            guard win.windowLayer < 0 else { return false }
            let bundle = win.owningApplication?.bundleIdentifier ?? ""
            if bundle == "com.apple.finder" { return hideIcons }
            if bundle == "com.apple.notificationcenterui" { return hideWidgets }
            return false
        }
    }

    // MARK: - Frozen Display Snapshots (macOS 26/27 SCScreenshotManager)

    func captureAllDisplaySnapshots(
        excludingWindowIDs extraExcludedIDs: Set<CGWindowID> = [],
        showsCursor: Bool = false,
        includeOwnApp: Bool = false
    ) async throws -> [CGDirectDisplayID: FrozenDisplaySnapshot] {
        try await captureDisplaySnapshots(
            for: NSScreen.screens,
            excludingWindowIDs: extraExcludedIDs,
            showsCursor: showsCursor,
            includeOwnApp: includeOwnApp
        )
    }

    func captureDisplaySnapshots(
        for screens: [NSScreen],
        excludingWindowIDs extraExcludedIDs: Set<CGWindowID> = [],
        showsCursor: Bool = false,
        includeOwnApp: Bool = false
    ) async throws -> [CGDirectDisplayID: FrozenDisplaySnapshot] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownExcluded = Self.excludedOwnWindowNumbers(includeOwnApp: includeOwnApp)
        var excludedWindows = content.windows.filter { win in
            ownExcluded.contains(Int(win.windowID)) || extraExcludedIDs.contains(win.windowID)
        }
        excludedWindows.append(contentsOf: Self.desktopDecorationWindows(in: content))

        var result: [CGDirectDisplayID: FrozenDisplaySnapshot] = [:]
        for screen in screens {
            guard let displayID = screen.cgDisplayID,
                  let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                continue
            }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
            let scale = max(screen.backingScaleFactor, 1.0)
            let config = makeDisplayScreenshotConfiguration(screenFrame: screen.frame, scaleFactor: scale, showsCursor: showsCursor)

            let output = try await SCScreenshotManager.captureScreenshot(
                contentFilter: filter,
                configuration: config
            )
            guard let cgImage = output.sdrImage ?? output.hdrImage else { continue }
            result[displayID] = FrozenDisplaySnapshot(
                displayID: displayID,
                screenFrameAppKit: screen.frame,
                scaleFactor: scale,
                image: cgImage
            )
        }
        return result
    }

    func captureDisplayImage(
        screen: NSScreen,
        showsCursor: Bool,
        includeOwnApp: Bool = false,
        extraExcludedWindowIDs: Set<CGWindowID> = []
    ) async throws -> (image: CGImage, scaleFactor: CGFloat) {
        guard let displayID = screen.cgDisplayID else {
            throw NSError(domain: "LiteView.Capture", code: -1, userInfo: [NSLocalizedDescriptionKey: "未找到可用显示器"])
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw NSError(domain: "LiteView.Capture", code: -2, userInfo: [NSLocalizedDescriptionKey: "未找到 ScreenCaptureKit 显示器"])
        }

        let ownExcluded = Self.excludedOwnWindowNumbers(includeOwnApp: includeOwnApp)
        var excludedWindows = content.windows.filter { win in
            ownExcluded.contains(Int(win.windowID)) || extraExcludedWindowIDs.contains(win.windowID)
        }
        excludedWindows.append(contentsOf: Self.desktopDecorationWindows(in: content))
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
        let scale = max(screen.backingScaleFactor, 1.0)
        let config = makeDisplayScreenshotConfiguration(screenFrame: screen.frame, scaleFactor: scale, showsCursor: showsCursor)

        let output = try await SCScreenshotManager.captureScreenshot(
            contentFilter: filter,
            configuration: config
        )
        guard let cg = output.sdrImage ?? output.hdrImage else {
            throw NSError(domain: "LiteView.Capture", code: -3, userInfo: [NSLocalizedDescriptionKey: "系统截图未返回有效图像"])
        }
        let actualScale = max(CGFloat(cg.width) / max(1, screen.frame.width), scale)
        return (cg, actualScale)
    }

    // MARK: - Live Area Capture via macOS 26/27 SCScreenshotManager.captureScreenshot(rect:)

    func captureAreaLive(
        appKitRect: CGRect,
        showsCursor: Bool
    ) async throws -> (image: CGImage, scaleFactor: CGFloat) {
        let primaryScreen = CaptureGeometry.screenContaining(appKitRect: appKitRect)
        let scale = max(primaryScreen?.backingScaleFactor ?? 2.0, 1.0)
        let alignedAppKit = CaptureGeometry.pixelAlignedRect(
            appKitRect,
            scaleFactor: scale,
            bounds: NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
        )
        let prefs = CapturePreferences.shared
        // 若用户配置了隐藏自身窗口、桌面图标或桌面小组件，仅捕获选区命中的目标显示器快照并精准裁切，避免全屏多显示器无谓全分辨率截屏
        let needsWindowFiltering = !prefs.includeOwnAppInCapture || prefs.hideDesktopIcons || prefs.hideDesktopWidgets
        if needsWindowFiltering, let screen = primaryScreen, let displayID = screen.cgDisplayID {
            let intersectingScreens = NSScreen.screens.filter { $0.frame.intersects(alignedAppKit) }
            let targetScreens = intersectingScreens.isEmpty ? [screen] : intersectingScreens
            let snapshots = try await captureDisplaySnapshots(
                for: targetScreens,
                showsCursor: showsCursor,
                includeOwnApp: prefs.includeOwnAppInCapture
            )
            if let cropped = Self.cropFrozenSnapshots(snapshots, appKitRect: alignedAppKit, primaryDisplayID: displayID) {
                return cropped
            }
        }

        let quartzRect = CaptureGeometry.quartzRect(fromAppKitGlobal: alignedAppKit)

        let config = SCScreenshotConfiguration()
        config.displayIntent = .local
        config.dynamicRange = .sdr
        config.showsCursor = showsCursor
        config.includeChildWindows = true
        // Explicit native pixel output avoids nominal 1x fallback on mixed/scaled setups
        config.width = max(1, Int((alignedAppKit.width * scale).rounded()))
        config.height = max(1, Int((alignedAppKit.height * scale).rounded()))

        let output = try await SCScreenshotManager.captureScreenshot(
            rect: quartzRect,
            configuration: config
        )
        guard let cg = output.sdrImage ?? output.hdrImage else {
            throw NSError(domain: "LiteView.Capture", code: -4, userInfo: [NSLocalizedDescriptionKey: "区域截图失败"])
        }
        let actualScale = max(CGFloat(cg.width) / max(1, alignedAppKit.width), 1.0)
        return (cg, actualScale)
    }

    // MARK: - Lossless Pixel-Exact Frozen Area Crop (Zero Sharpen / Zero DeviceRGB)

    nonisolated static func cropFrozenSnapshots(
        _ snapshots: [CGDirectDisplayID: FrozenDisplaySnapshot],
        appKitRect requestedRect: CGRect,
        primaryDisplayID: CGDirectDisplayID
    ) -> (image: CGImage, scaleFactor: CGFloat)? {
        let intersecting = snapshots.values.filter { $0.screenFrameAppKit.intersects(requestedRect) }
        guard !intersecting.isEmpty else { return nil }

        // Single-display fast & exact slice: CGImage.cropping(to:) directly without redrawing!
        if intersecting.count == 1, let snap = intersecting.first {
            let scale = snap.actualScaleFactor
            let screenBounds = CGRect(origin: .zero, size: snap.screenFrameAppKit.size)
            let localRect = CGRect(
                x: requestedRect.minX - snap.screenFrameAppKit.minX,
                y: requestedRect.minY - snap.screenFrameAppKit.minY,
                width: requestedRect.width,
                height: requestedRect.height
            ).intersection(screenBounds)
            guard !localRect.isEmpty else { return nil }

            let aligned = CaptureGeometry.pixelAlignedRect(localRect, scaleFactor: scale, bounds: screenBounds)
            let flippedY = snap.screenFrameAppKit.height - aligned.maxY
            let pixelCrop = CGRect(
                x: (aligned.minX * scale).rounded(),
                y: (flippedY * scale).rounded(),
                width: max(1, (aligned.width * scale).rounded()),
                height: max(1, (aligned.height * scale).rounded())
            ).intersection(CGRect(x: 0, y: 0, width: snap.image.width, height: snap.image.height))

            guard !pixelCrop.isEmpty, let cropped = snap.image.cropping(to: pixelCrop) else {
                return nil
            }
            // CGImage.cropping(to:) 默认会共享并强持有整屏 30MB+ 原始 CGDataProvider；
            // 当选区小于整屏 85% 时，将其拷贝到紧凑独立位图缓冲区，使整屏快照在截图结束瞬间 100% 释放
            let fullPixels = snap.image.width * snap.image.height
            let cropPixels = cropped.width * cropped.height
            if cropPixels < Int(Double(fullPixels) * 0.85),
               let cs = cropped.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3),
               let ctx = CGContext(
                   data: nil,
                   width: cropped.width,
                   height: cropped.height,
                   bitsPerComponent: 8,
                   bytesPerRow: 0,
                   space: cs,
                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
               ) {
                ctx.interpolationQuality = .none
                ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
                if let standalone = ctx.makeImage() {
                    return (standalone, scale)
                }
            }
            return (cropped, scale)
        }

        // Multi-display composite: keep highest scaleFactor & source P3/ICC colorSpace
        let outputScale = intersecting.map(\.actualScaleFactor).max() ?? 2.0
        let totalBounds = intersecting.reduce(CGRect.null) { $0.union($1.screenFrameAppKit) }
        let selectionRect = CaptureGeometry.pixelAlignedRect(
            requestedRect.intersection(totalBounds),
            scaleFactor: outputScale,
            bounds: totalBounds
        )
        guard !selectionRect.isEmpty else { return nil }

        let outW = max(1, Int((selectionRect.width * outputScale).rounded()))
        let outH = max(1, Int((selectionRect.height * outputScale).rounded()))

        let primaryColorSpace = snapshots[primaryDisplayID]?.image.colorSpace
            ?? intersecting.compactMap(\.image.colorSpace).first
            ?? CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpace(name: CGColorSpace.sRGB)!

        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: primaryColorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.clear(CGRect(x: 0, y: 0, width: outW, height: outH))

        for snap in intersecting {
            let sScale = snap.actualScaleFactor
            let inter = selectionRect.intersection(snap.screenFrameAppKit)
            guard !inter.isEmpty else { continue }
            let localRect = CGRect(
                x: inter.minX - snap.screenFrameAppKit.minX,
                y: inter.minY - snap.screenFrameAppKit.minY,
                width: inter.width,
                height: inter.height
            )
            let flippedY = snap.screenFrameAppKit.height - localRect.maxY
            let srcCrop = CGRect(
                x: (localRect.minX * sScale).rounded(),
                y: (flippedY * sScale).rounded(),
                width: max(1, (localRect.width * sScale).rounded()),
                height: max(1, (localRect.height * sScale).rounded())
            ).intersection(CGRect(x: 0, y: 0, width: snap.image.width, height: snap.image.height))
            guard !srcCrop.isEmpty, let piece = snap.image.cropping(to: srcCrop) else { continue }

            let destRect = CGRect(
                x: (inter.minX - selectionRect.minX) * outputScale,
                y: (inter.minY - selectionRect.minY) * outputScale,
                width: inter.width * outputScale,
                height: inter.height * outputScale
            ).integral

            let sameDensity = abs(outputScale - sScale) < 0.01
            ctx.interpolationQuality = sameDensity ? .none : .high
            ctx.draw(piece, in: destRect)
        }

        guard let combined = ctx.makeImage() else { return nil }
        return (combined, outputScale)
    }

    // MARK: - Independent Window Capture (Native Resolution + Unshrunk Shadow)

    func enumerateCapturableWindows(excludingOwnApp: Bool = true) async throws -> [WindowCaptureTarget] {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let includePinned = CapturePreferences.shared.includePinnedWindowsInCapture
        let pinnedIDs = Self.pinnedWindowNumbers
        let ownExcluded = Self.excludedOwnWindowNumbers(includeOwnApp: !excludingOwnApp, includePinnedWindows: includePinned)
        let shareableByID = Dictionary(uniqueKeysWithValues: content.windows.map { ($0.windowID, $0) })

        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var targets: [WindowCaptureTarget] = []
        var seen = Set<CGWindowID>()
        for info in rawList {
            guard let num = info[kCGWindowNumber as String] as? NSNumber else { continue }
            let windowID = CGWindowID(num.uint32Value)
            guard seen.insert(windowID).inserted else { continue }
            if ownExcluded.contains(Int(windowID)) { continue }

            let isPinnedWindow = includePinned && pinnedIDs.contains(Int(windowID))
            let scWin = shareableByID[windowID]
            let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? scWin?.owningApplication?.processID ?? 0
            if excludingOwnApp && ownerPID == ownPID && !isPinnedWindow { continue }

            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? scWin?.windowLayer ?? 0
            guard layer == 0 || layer == 25 || isPinnedWindow else { continue } // Normal windows + menu popovers + pinned windows

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzBounds = CGRect(dictionaryRepresentation: boundsDict)?.standardized,
                  quartzBounds.width >= 32, quartzBounds.height >= 32 else {
                continue
            }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.01 else { continue }

            let ownerName = (info[kCGWindowOwnerName as String] as? String)
                ?? scWin?.owningApplication?.applicationName
                ?? ""
            let lowerOwner = ownerName.lowercased()
            if ["window server", "dock"].contains(lowerOwner) { continue }

            let appKitBounds = CaptureGeometry.appKitRect(fromQuartzGlobal: quartzBounds)
            let screen = CaptureGeometry.screenContaining(appKitRect: appKitBounds)
            guard let displayID = screen?.cgDisplayID else { continue }

            let title = (info[kCGWindowName as String] as? String) ?? scWin?.title ?? ""
            targets.append(
                WindowCaptureTarget(
                    windowID: windowID,
                    frameAppKit: appKitBounds,
                    frameQuartz: quartzBounds,
                    displayID: displayID,
                    ownerName: ownerName,
                    title: title,
                    ownerPID: ownerPID
                )
            )
        }
        return targets
    }

    func captureWindow(
        target: WindowCaptureTarget,
        includeShadow: Bool,
        showsCursor: Bool
    ) async throws -> (image: CGImage, scaleFactor: CGFloat) {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let screen = CaptureGeometry.screen(for: target.displayID) ?? CaptureGeometry.screenContaining(appKitRect: target.frameAppKit)
        let expectedScale = max(screen?.backingScaleFactor ?? 2.0, 1.0)

        if let scWin = content.windows.first(where: { $0.windowID == target.windowID }) {
            let filter = SCContentFilter(desktopIndependentWindow: scWin)
            let config = SCScreenshotConfiguration()
            // Native macOS 26/27 window capture: keep width=0, height=0 so ScreenCaptureKit
            // delivers 1:1 Retina window + full drop shadow with ZERO shrink-to-fit distortion!
            config.width = 0
            config.height = 0
            config.ignoreShadows = !includeShadow
            config.ignoreClipping = false
            config.includeChildWindows = true
            config.showsCursor = showsCursor
            config.displayIntent = .local
            config.dynamicRange = .sdr

            if let output = try? await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config),
               let cg = output.sdrImage ?? output.hdrImage {
                let logicalW = max(1, filter.contentRect.width > 0 ? filter.contentRect.width : scWin.frame.width)
                let logicalH = max(1, filter.contentRect.height > 0 ? filter.contentRect.height : scWin.frame.height)
                let minExpectedW = logicalW * expectedScale * 0.96
                let minExpectedH = logicalH * expectedScale * 0.96
                if CGFloat(cg.width) >= minExpectedW && CGFloat(cg.height) >= minExpectedH {
                    let finalImage = includeShadow
                        ? Self.trimExcessTransparentShadowPadding(from: cg, keepPaddingPx: Int((4 * expectedScale).rounded()))
                        : cg
                    return (finalImage, expectedScale)
                }
            }
        }

        // Strict fallback: pixel-aligned display rect capture at native Retina scale
        return try await captureAreaLive(appKitRect: target.frameAppKit, showsCursor: showsCursor)
    }

    /// 普通窗口截图包含原生阴影时：裁掉 ScreenCaptureKit 四周多余的极低透明度废边（alpha <= 3），保留紧凑完整的原生柔和阴影
    nonisolated static func trimExcessTransparentShadowPadding(from cgImage: CGImage, keepPaddingPx: Int = 8) -> CGImage {
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 32, h >= 32 else { return cgImage }
        let alphaInfo = cgImage.alphaInfo
        if alphaInfo == .none || alphaInfo == .noneSkipFirst || alphaInfo == .noneSkipLast {
            return cgImage
        }

        let bytesPerRow = w * 4
        var buffer = [UInt8](repeating: 0, count: h * bytesPerRow)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &buffer,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return cgImage
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        var minX = w
        var maxX = -1
        var minY = h
        var maxY = -1
        let threshold: UInt8 = 4
        for y in 0..<h {
            let rowStart = y * bytesPerRow
            for x in 0..<w {
                if buffer[rowStart + x * 4 + 3] >= threshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX > minX, maxY > minY else { return cgImage }

        let cropMinX = max(0, minX - keepPaddingPx)
        let cropMinY = max(0, minY - keepPaddingPx)
        let cropMaxX = min(w - 1, maxX + keepPaddingPx)
        let cropMaxY = min(h - 1, maxY + keepPaddingPx)
        let cropRect = CGRect(
            x: cropMinX,
            y: cropMinY,
            width: cropMaxX - cropMinX + 1,
            height: cropMaxY - cropMinY + 1
        )
        if cropRect.width >= CGFloat(w - 6) && cropRect.height >= CGFloat(h - 6) {
            return cgImage
        }
        guard let cropped = cgImage.cropping(to: cropRect) else { return cgImage }
        return makeStandaloneCGImage(from: cropped) ?? cropped
    }

    /// 钉图浮窗专用：若图片是带四周透明阴影留白的窗口截图，自动紧贴不透明窗口实体裁切，避免钉图外框线悬空在透明阴影外圈
    nonisolated static func trimWindowShadowHaloForPinning(from cgImage: CGImage) -> CGImage {
        let w = cgImage.width
        let h = cgImage.height
        guard w >= 80, h >= 60 else { return cgImage }
        let alphaInfo = cgImage.alphaInfo
        if alphaInfo == .none || alphaInfo == .noneSkipFirst || alphaInfo == .noneSkipLast {
            return cgImage
        }

        let bytesPerRow = w * 4
        var buffer = [UInt8](repeating: 0, count: h * bytesPerRow)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &buffer,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return cgImage
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        @inline(__always) func alphaAt(_ x: Int, _ y: Int) -> UInt8 {
            buffer[y * bytesPerRow + x * 4 + 3]
        }

        for x in stride(from: 0, to: w, by: max(1, w / 64)) {
            if alphaAt(x, 0) >= 220 || alphaAt(x, h - 1) >= 220 { return cgImage }
        }
        for y in stride(from: 0, to: h, by: max(1, h / 64)) {
            if alphaAt(0, y) >= 220 || alphaAt(w - 1, y) >= 220 { return cgImage }
        }

        var minX = w
        var maxX = -1
        var minY = h
        var maxY = -1
        for y in 0..<h {
            let rowStart = y * bytesPerRow
            for x in 0..<w {
                if buffer[rowStart + x * 4 + 3] >= 245 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX - minX >= 60, maxY - minY >= 40 else { return cgImage }

        let leftInset = minX
        let rightInset = (w - 1) - maxX
        let topInset = minY
        let bottomInset = (h - 1) - maxY
        guard leftInset >= 4, rightInset >= 4, topInset >= 4, bottomInset >= 4 else { return cgImage }

        let bw = maxX - minX + 1
        let bh = maxY - minY + 1
        let cornerSkipX = max(8, Int(Double(bw) * 0.14))
        let cornerSkipY = max(8, Int(Double(bh) * 0.14))
        let probeIn = 3
        let topY = min(maxY, minY + probeIn)
        let botY = max(minY, maxY - probeIn)
        let leftX = min(maxX, minX + probeIn)
        let rightX = max(minX, maxX - probeIn)

        var sampled = 0
        var opaqueHits = 0
        if minX + cornerSkipX < maxX - cornerSkipX {
            for x in stride(from: minX + cornerSkipX, through: maxX - cornerSkipX, by: max(1, bw / 48)) {
                sampled += 2
                if alphaAt(x, topY) >= 235 { opaqueHits += 1 }
                if alphaAt(x, botY) >= 235 { opaqueHits += 1 }
            }
        }
        if minY + cornerSkipY < maxY - cornerSkipY {
            for y in stride(from: minY + cornerSkipY, through: maxY - cornerSkipY, by: max(1, bh / 48)) {
                sampled += 2
                if alphaAt(leftX, y) >= 235 { opaqueHits += 1 }
                if alphaAt(rightX, y) >= 235 { opaqueHits += 1 }
            }
        }
        guard sampled > 0, Double(opaqueHits) / Double(sampled) >= 0.82 else { return cgImage }

        let cropRect = CGRect(x: minX, y: minY, width: bw, height: bh)
        guard let cropped = cgImage.cropping(to: cropRect) else { return cgImage }
        return makeStandaloneCGImage(from: cropped) ?? cropped
    }

    private nonisolated static func makeStandaloneCGImage(from cropped: CGImage) -> CGImage? {
        guard let cs = cropped.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: cropped.width,
                height: cropped.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
        return ctx.makeImage()
    }

    // MARK: - Vision OCR

    struct OCRTextLayoutResult: Sendable {
        let text: String
        /// 归一化到 [0, 1] 的顶部坐标系矩形（y=0 为图顶，可直接映射至 AppKit 翻转视图）
        let normalizedBoxes: [CGRect]
    }

    nonisolated static func recognizeTextLayout(in cgImage: CGImage) async throws -> OCRTextLayoutResult {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])
            var lines: [String] = []
            var boxes: [CGRect] = []
            for obs in request.results ?? [] {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let str = candidate.string
                if !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append(str)
                    let b = obs.boundingBox
                    let flipped = CGRect(
                        x: max(0, min(1, b.origin.x)),
                        y: max(0, min(1, 1.0 - b.origin.y - b.size.height)),
                        width: min(1, max(0, b.size.width)),
                        height: min(1, max(0, b.size.height))
                    )
                    if flipped.width > 0.001, flipped.height > 0.001 {
                        boxes.append(flipped)
                    }
                }
            }
            return OCRTextLayoutResult(text: lines.joined(separator: "\n"), normalizedBoxes: boxes)
        }.value
    }

    nonisolated static func recognizeText(in cgImage: CGImage) async throws -> String {
        try await recognizeTextLayout(in: cgImage).text
    }

    // MARK: - Save & DPI-Accurate Clipboard Export

    nonisolated static func writeImageFile(
        _ cgImage: CGImage,
        to url: URL,
        format: CaptureImageFormat,
        scaleFactor: CGFloat,
        lossyQuality: Double = 0.92
    ) -> Bool {
        let ok: Bool = autoreleasepool {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, format.utType.identifier as CFString, 1, nil) else {
                return false
            }
            let dpi = max(Double(scaleFactor), 1.0) * 72.0
            var props: [CFString: Any] = [
                kCGImagePropertyDPIWidth: dpi,
                kCGImagePropertyDPIHeight: dpi
            ]
            switch format {
            case .png:
                let ppm = Int((dpi / 0.0254).rounded())
                props[kCGImagePropertyPNGDictionary] = [
                    kCGImagePropertyPNGXPixelsPerMeter: ppm,
                    kCGImagePropertyPNGYPixelsPerMeter: ppm
                ] as CFDictionary
            case .heic, .jpeg:
                props[kCGImageDestinationLossyCompressionQuality] = min(max(lossyQuality, 0.3), 1.0)
            }
            CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
            return CGImageDestinationFinalize(dest)
        }
        LiteViewMemoryReclaimer.reclaimNow()
        return ok
    }

    static func copyScreenshotToPasteboard(
        cgImage: CGImage,
        fileURL: URL,
        format: CaptureImageFormat,
        scaleFactor: CGFloat,
        policy: ClipboardCopyPolicy,
        lossyQuality: Double = 0.92
    ) {
        autoreleasepool {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()

            let encodedData = encodedPasteboardData(cgImage: cgImage, format: format, scaleFactor: scaleFactor, lossyQuality: lossyQuality)
            let encodedType = NSPasteboard.PasteboardType(format.utType.identifier)

            if policy == .fileAndImage {
                _ = pasteboard.writeObjects([fileURL as NSURL])
                var extraTypes: [NSPasteboard.PasteboardType] = [encodedType]
                if format != .png {
                    extraTypes.insert(.png, at: 0)
                }
                pasteboard.addTypes(extraTypes, owner: nil)
                if format != .png, let pngData = encodedPasteboardData(cgImage: cgImage, format: .png, scaleFactor: scaleFactor, lossyQuality: lossyQuality) {
                    pasteboard.setData(pngData, forType: .png)
                }
                if let encodedData {
                    pasteboard.setData(encodedData, forType: encodedType)
                }
            } else {
                var itemTypes: [NSPasteboard.PasteboardType] = [.png]
                if format != .png {
                    itemTypes.append(encodedType)
                }
                pasteboard.declareTypes(itemTypes, owner: nil)
                if format == .png {
                    if let encodedData {
                        pasteboard.setData(encodedData, forType: .png)
                    }
                } else {
                    if let pngData = encodedPasteboardData(cgImage: cgImage, format: .png, scaleFactor: scaleFactor, lossyQuality: lossyQuality) {
                        pasteboard.setData(pngData, forType: .png)
                    }
                    if let encodedData {
                        pasteboard.setData(encodedData, forType: encodedType)
                    }
                }
            }
        }
        LiteViewMemoryReclaimer.reclaimNow()
    }

    private nonisolated static func encodedPasteboardData(
        cgImage: CGImage,
        format: CaptureImageFormat,
        scaleFactor: CGFloat,
        lossyQuality: Double = 0.92
    ) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, format.utType.identifier as CFString, 1, nil) else {
            return nil
        }
        let dpi = max(Double(scaleFactor), 1.0) * 72.0
        var props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi
        ]
        if format == .png {
            let ppm = Int((dpi / 0.0254).rounded())
            props[kCGImagePropertyPNGDictionary] = [
                kCGImagePropertyPNGXPixelsPerMeter: ppm,
                kCGImagePropertyPNGYPixelsPerMeter: ppm
            ] as CFDictionary
        } else {
            props[kCGImageDestinationLossyCompressionQuality] = min(max(lossyQuality, 0.3), 1.0)
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private func makeDisplayScreenshotConfiguration(
        screenFrame: CGRect,
        scaleFactor: CGFloat,
        showsCursor: Bool
    ) -> SCScreenshotConfiguration {
        let config = SCScreenshotConfiguration()
        config.width = max(1, Int((screenFrame.width * scaleFactor).rounded()))
        config.height = max(1, Int((screenFrame.height * scaleFactor).rounded()))
        config.showsCursor = showsCursor
        config.includeChildWindows = true
        config.displayIntent = .local
        config.dynamicRange = .sdr
        return config
    }
}
