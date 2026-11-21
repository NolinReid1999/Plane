import AppKit
import CoreGraphics
import Foundation

// Usage: swift scripts/build_icons.swift [source_png] [resources_dir]
let args = CommandLine.arguments
let srcPath = args.count > 1 ? args[1] : "Resources/IconSource/AppIcon_Master.png"
let resourcesDir = args.count > 2 ? args[2] : "Resources"

guard let srcData = try? Data(contentsOf: URL(fileURLWithPath: srcPath)),
      let srcRep = NSBitmapImageRep(data: srcData),
      let srcCG = srcRep.cgImage else {
    fputs("Error: failed to load source icon PNG at \(srcPath)\n", stderr)
    exit(1)
}

let tmpIconset = FileManager.default.temporaryDirectory
    .appendingPathComponent("LiteView_AppIcon_\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: tmpIconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmpIconset) }

// 1. Render macOS HIG AppIcon (824x824 tile centered inside 1024x1024 with subtle Dock shadow)
func makeMasterAppIcon(size px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: px, height: px)

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let s = CGFloat(px)
    let tileSize = (s * (824.0 / 1024.0)).rounded()
    let tileOrigin = ((s - tileSize) * 0.5).rounded()
    let tileRect = CGRect(x: tileOrigin, y: tileOrigin, width: tileSize, height: tileSize)

    ctx.saveGState()
    let shadowBlur = max(1.0, s * 0.026)
    let shadowOffsetY = -max(0.5, s * 0.012)
    ctx.setShadow(
        offset: CGSize(width: 0, height: shadowOffsetY),
        blur: shadowBlur,
        color: NSColor(white: 0.0, alpha: 0.24).cgColor
    )
    ctx.draw(srcCG, in: tileRect)
    ctx.restoreGState()

    ctx.draw(srcCG, in: tileRect)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let iconSpecs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, dim) in iconSpecs {
    let rep = makeMasterAppIcon(size: dim)
    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: tmpIconset.appendingPathComponent(filename))
}

let icnsOut = URL(fileURLWithPath: resourcesDir).appendingPathComponent("AppIcon.icns").path
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tmpIconset.path, "-o", icnsOut]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("Error: iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
print("Wrote \(icnsOut)")

// 2. Extract monochrome gray MenuBarIconTemplate.png (128x128) for macOS template rendering
let w = srcRep.pixelsWide
let h = srcRep.pixelsHigh
let maskRep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: w,
    pixelsHigh: h,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

var minX = w, maxX = 0, minY = h, maxY = 0
for y in 0..<h {
    for x in 0..<w {
        let c = srcRep.colorAt(x: x, y: y)!
        let aSrc = c.alphaComponent
        if aSrc < 0.02 {
            maskRep.setColor(NSColor(calibratedRed: 0.29, green: 0.29, blue: 0.29, alpha: 0.0), atX: x, y: y)
            continue
        }
        let nonWhite = 1.0 - min(c.redComponent, c.greenComponent)
        let rawAlpha = (nonWhite - 0.03) / (0.56 - 0.03)
        let alpha = max(0.0, min(1.0, rawAlpha)) * aSrc
        if alpha > 0.05 {
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
        maskRep.setColor(NSColor(calibratedRed: 0.29, green: 0.29, blue: 0.29, alpha: alpha), atX: x, y: y)
    }
}

let cropRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
let croppedCG = maskRep.cgImage!.cropping(to: cropRect)!

func renderMenuBarIcon(canvasPx: Int, insetRatio: CGFloat = 0.06) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: canvasPx,
        pixelsHigh: canvasPx,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: canvasPx, height: canvasPx)
    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let s = CGFloat(canvasPx)
    let pad = s * insetRatio
    let avail = s - pad * 2
    let aspect = CGFloat(croppedCG.width) / CGFloat(croppedCG.height)
    let drawW = aspect >= 1.0 ? avail : avail * aspect
    let drawH = aspect >= 1.0 ? avail / aspect : avail
    let drawRect = CGRect(x: (s - drawW) * 0.5, y: (s - drawH) * 0.5, width: drawW, height: drawH)
    ctx.draw(croppedCG, in: drawRect)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let mbOut = URL(fileURLWithPath: resourcesDir).appendingPathComponent("MenuBarIconTemplate.png").path
let mb128 = renderMenuBarIcon(canvasPx: 128, insetRatio: 0.06)
try mb128.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: mbOut))
print("Wrote \(mbOut)")
