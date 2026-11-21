import AppKit
import CoreGraphics
import Foundation

// Usage: swift scripts/make_dmg_bg.swift <version> <outDir>
let args = CommandLine.arguments
let version = args.count > 1 ? args[1] : "1.0.0"
let outDir = args.count > 2 ? args[2] : "/tmp/liteview_dmg_assets"
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

func renderBackground(scale: Int) -> NSBitmapImageRep {
    let ptW: CGFloat = 640
    let ptH: CGFloat = 400
    let pxW = Int(ptW) * scale
    let pxH = Int(ptH) * scale

    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pxW,
        pixelsHigh: pxH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: ptW, height: ptH)

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // Flip to top-left origin in logical points (matching Finder Iloc coordinates)
    ctx.translateBy(x: 0, y: ptH)
    ctx.scaleBy(x: 1, y: -1)

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    // 1. Clean light frosted gradient background
    let bgColors = [
        NSColor(calibratedRed: 0.985, green: 0.990, blue: 1.000, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.945, green: 0.958, blue: 0.985, alpha: 1.0).cgColor
    ] as CFArray
    let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: ptW, y: ptH), options: [])

    // 2. Subtle ambient brand glow
    let glow1 = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            NSColor(calibratedRed: 0.05, green: 0.42, blue: 1.0, alpha: 0.065).cgColor,
            NSColor(calibratedRed: 0.05, green: 0.42, blue: 1.0, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(glow1, startCenter: CGPoint(x: 140, y: 120), startRadius: 0, endCenter: CGPoint(x: 140, y: 120), endRadius: 270, options: [])

    let glow2 = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            NSColor(calibratedRed: 0.32, green: 0.28, blue: 0.98, alpha: 0.06).cgColor,
            NSColor(calibratedRed: 0.32, green: 0.28, blue: 0.98, alpha: 0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(glow2, startCenter: CGPoint(x: 500, y: 290), startRadius: 0, endCenter: CGPoint(x: 500, y: 290), endRadius: 270, options: [])

    // 3. Header: "LiteView" + version pill + subtitle
    let titleStr = NSAttributedString(string: "LiteView", attributes: [
        .font: NSFont.systemFont(ofSize: 22, weight: .bold),
        .foregroundColor: NSColor(calibratedRed: 0.11, green: 0.14, blue: 0.22, alpha: 1.0)
    ])
    let titleSize = titleStr.size()

    let badgeStr = NSAttributedString(string: version, attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
        .foregroundColor: NSColor(calibratedRed: 0.13, green: 0.38, blue: 0.96, alpha: 1.0)
    ])
    let badgeTextSize = badgeStr.size()
    let badgePadX: CGFloat = 8
    let badgeW = badgeTextSize.width + badgePadX * 2
    let badgeH: CGFloat = 21

    let headerGap: CGFloat = 8
    let totalHeaderW = titleSize.width + headerGap + badgeW
    let headerStartX = (ptW - totalHeaderW) * 0.5
    let headerY: CGFloat = 42

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    titleStr.draw(at: NSPoint(x: headerStartX, y: headerY))
    NSGraphicsContext.restoreGraphicsState()

    let badgeRect = CGRect(
        x: headerStartX + titleSize.width + headerGap,
        y: headerY + (titleSize.height - badgeH) * 0.5 + 1,
        width: badgeW,
        height: badgeH
    )
    let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: badgeH * 0.5, cornerHeight: badgeH * 0.5, transform: nil)
    ctx.setFillColor(NSColor(calibratedRed: 0.10, green: 0.42, blue: 1.0, alpha: 0.11).cgColor)
    ctx.addPath(badgePath)
    ctx.fillPath()
    ctx.setStrokeColor(NSColor(calibratedRed: 0.14, green: 0.40, blue: 0.98, alpha: 0.22).cgColor)
    ctx.setLineWidth(0.8)
    ctx.addPath(badgePath)
    ctx.strokePath()

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    badgeStr.draw(at: NSPoint(x: badgeRect.minX + badgePadX, y: badgeRect.minY + (badgeH - badgeTextSize.height) * 0.5 - 0.5))
    NSGraphicsContext.restoreGraphicsState()

    let subStr = NSAttributedString(string: "将 LiteView 拖移到「应用程序」以完成安装", attributes: [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
        .foregroundColor: NSColor(calibratedRed: 0.36, green: 0.41, blue: 0.50, alpha: 0.92)
    ])
    let subSize = subStr.size()
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    subStr.draw(at: NSPoint(x: (ptW - subSize.width) * 0.5, y: headerY + titleSize.height + 8))
    NSGraphicsContext.restoreGraphicsState()

    // 4. Left card & right dashed drop zone aligned to Iloc (176, 206) and (464, 206)
    let iconCenterY: CGFloat = 212
    let leftX: CGFloat = 176
    let rightX: CGFloat = 464
    let plateW: CGFloat = 148
    let plateH: CGFloat = 152

    let leftPlate = CGRect(x: leftX - plateW * 0.5, y: iconCenterY - plateH * 0.5 + 8, width: plateW, height: plateH)
    let leftPlatePath = CGPath(roundedRect: leftPlate, cornerWidth: 24, cornerHeight: 24, transform: nil)
    ctx.saveGState()
    ctx.setFillColor(NSColor(white: 1.0, alpha: 0.46).cgColor)
    ctx.addPath(leftPlatePath)
    ctx.fillPath()
    ctx.setStrokeColor(NSColor(calibratedRed: 0.14, green: 0.36, blue: 0.88, alpha: 0.10).cgColor)
    ctx.setLineWidth(1.0)
    ctx.addPath(leftPlatePath)
    ctx.strokePath()
    ctx.restoreGState()

    let rightPlate = CGRect(x: rightX - plateW * 0.5, y: iconCenterY - plateH * 0.5 + 8, width: plateW, height: plateH)
    let rightPlatePath = CGPath(roundedRect: rightPlate, cornerWidth: 24, cornerHeight: 24, transform: nil)
    ctx.saveGState()
    ctx.setFillColor(NSColor(calibratedRed: 0.12, green: 0.40, blue: 0.98, alpha: 0.035).cgColor)
    ctx.addPath(rightPlatePath)
    ctx.fillPath()
    ctx.setStrokeColor(NSColor(calibratedRed: 0.18, green: 0.38, blue: 0.92, alpha: 0.24).cgColor)
    ctx.setLineWidth(1.3)
    ctx.setLineDash(phase: 0, lengths: [6, 5])
    ctx.addPath(rightPlatePath)
    ctx.strokePath()
    ctx.restoreGState()

    // 5. Blue -> indigo gradient install arrow dead-centered at y = 206
    let arrowY: CGFloat = 206
    let arrowStartX: CGFloat = 276
    let arrowEndX: CGFloat = 364
    let headLen: CGFloat = 16
    let headHalfH: CGFloat = 14

    let arrowPath = CGMutablePath()
    arrowPath.move(to: CGPoint(x: arrowStartX, y: arrowY))
    arrowPath.addLine(to: CGPoint(x: arrowEndX - 3, y: arrowY))
    arrowPath.move(to: CGPoint(x: arrowEndX - headLen, y: arrowY - headHalfH))
    arrowPath.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
    arrowPath.addLine(to: CGPoint(x: arrowEndX - headLen, y: arrowY + headHalfH))

    let strokedArrow = arrowPath.copy(strokingWithWidth: 4.5, lineCap: .round, lineJoin: .round, miterLimit: 4)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 10, color: NSColor(calibratedRed: 0.10, green: 0.36, blue: 0.98, alpha: 0.22).cgColor)
    ctx.addPath(strokedArrow)
    ctx.clip()
    let arrowGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            NSColor(calibratedRed: 0.04, green: 0.44, blue: 1.0, alpha: 0.92).cgColor,
            NSColor(calibratedRed: 0.33, green: 0.27, blue: 0.98, alpha: 0.96).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(arrowGrad, start: CGPoint(x: arrowStartX, y: arrowY), end: CGPoint(x: arrowEndX, y: arrowY), options: [])
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

try renderBackground(scale: 1).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: "\(outDir)/bg_1x.png"))
try renderBackground(scale: 2).representation(using: .png, properties: [:])!
    .write(to: URL(fileURLWithPath: "\(outDir)/bg_2x.png"))
print("Generated bg_1x.png (640x400) and bg_2x.png (1280x800) for v\(version)")
