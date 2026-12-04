#!/usr/bin/env swift
import AppKit
import CoreGraphics
import CoreText
import Foundation

// Renders NeonBar Plan A (Element Neon "10 Ne") in crisp vector CoreGraphics
// and generates:
//   - build/NeonBar.iconset -> build/AppIcon.icns
//   - Assets/neonbar_icon_128.png
//   - build/neonbar_icon_preview_256.png

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func cgColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(colorSpace: colorSpace, components: [r, g, b, alpha])!
}

func roundedFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    if let desc = base.fontDescriptor.withDesign(.rounded),
       let rounded = NSFont(descriptor: desc, size: size) {
        return rounded
    }
    return base
}

func textPath(
    _ text: String,
    font: NSFont,
    kern: CGFloat
) -> (path: CGPath, bounds: CGRect, typographicWidth: CGFloat) {
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .kern: kern
    ]
    let attrString = NSAttributedString(string: text, attributes: attrs)
    let line = CTLineCreateWithAttributedString(attrString)
    let runs = CTLineGetGlyphRuns(line) as! [CTRun]
    let mutable = CGMutablePath()

    for run in runs {
        let runAttrs = CTRunGetAttributes(run) as NSDictionary
        let ctFont = runAttrs[kCTFontAttributeName as NSString] as! CTFont
        let count = CTRunGetGlyphCount(run)
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRangeMake(0, count), &glyphs)
        CTRunGetPositions(run, CFRangeMake(0, count), &positions)

        for i in 0..<count {
            if let glyphPath = CTFontCreatePathForGlyph(ctFont, glyphs[i], nil) {
                let transform = CGAffineTransform(translationX: positions[i].x, y: positions[i].y)
                mutable.addPath(glyphPath, transform: transform)
            }
        }
    }

    let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    return (mutable, mutable.boundingBoxOfPath, width)
}

func renderNeonBarIcon(pixelSize: Int) -> CGImage {
    let size = CGFloat(pixelSize)
    let s = size / 120.0

    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x * s, y: size - y * s)
    }

    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x * s, y: size - (y + h) * s, width: w * s, height: h * s)
    }

    let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // 1. Base rounded rect clip + diagonal obsidian-purple gradient
    let outerRect = rect(4, 4, 112, 112)
    let outerPath = CGPath(roundedRect: outerRect, cornerWidth: 26 * s, cornerHeight: 26 * s, transform: nil)

    ctx.saveGState()
    ctx.addPath(outerPath)
    ctx.clip()

    let bgGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [cgColor(0x2B1242), cgColor(0x170B26), cgColor(0x0F071A)] as CFArray,
        locations: [0.0, 0.52, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: pt(4, 4),
        end: pt(116, 116),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // 2. Top-right ambient pink-purple radial glow
    let glowCenter = pt(4 + 112 * 0.76, 4 + 112 * 0.22)
    let glowGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [cgColor(0xF472B6, alpha: 0.34), cgColor(0xA855F7, alpha: 0.10), cgColor(0xA855F7, alpha: 0.0)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawRadialGradient(
        glowGrad,
        startCenter: glowCenter,
        startRadius: 0,
        endCenter: glowCenter,
        endRadius: 112 * 0.68 * s,
        options: [.drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // 3. Delicate gradient rim stroke
    let rimRect = rect(5, 5, 110, 110)
    let rimPath = CGPath(roundedRect: rimRect, cornerWidth: 25 * s, cornerHeight: 25 * s, transform: nil)
    ctx.saveGState()
    ctx.addPath(rimPath)
    ctx.setLineWidth(1.6 * s)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let rimGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [cgColor(0xF9A8D4, alpha: 0.55), cgColor(0xC084FC, alpha: 0.25), cgColor(0x818CF8, alpha: 0.45)] as CFArray,
        locations: [0.0, 0.50, 1.0]
    )!
    ctx.drawLinearGradient(rimGrad, start: pt(5, 5), end: pt(115, 115), options: [])
    ctx.restoreGState()

    // 4. Atomic number "10" top-left
    let numFont = roundedFont(size: 14.5 * s, weight: .bold)
    let numInfo = textPath("10", font: numFont, kern: 0.4 * s)
    ctx.saveGState()
    ctx.translateBy(x: 18 * s, y: size - 29.5 * s)
    ctx.addPath(numInfo.path)
    ctx.setFillColor(cgColor(0xE9D5FF, alpha: 0.84))
    ctx.fillPath()
    ctx.restoreGState()

    // 5. Four-point sparkle top-right
    let sparkle = CGMutablePath()
    let spPts: [(CGFloat, CGFloat)] = [
        (96, 19), (97.8, 24.2), (103, 26), (97.8, 27.8),
        (96, 33), (94.2, 27.8), (89, 26), (94.2, 24.2)
    ]
    sparkle.move(to: pt(spPts[0].0, spPts[0].1))
    for p in spPts.dropFirst() {
        sparkle.addLine(to: pt(p.0, p.1))
    }
    sparkle.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 2.5 * s, color: cgColor(0xF472B6, alpha: 0.55))
    ctx.addPath(sparkle)
    ctx.setFillColor(cgColor(0xF9A8D4, alpha: 0.90))
    ctx.fillPath()
    ctx.restoreGState()

    // 6. Central Element "Ne" with soft neon glow + sakura-to-indigo gradient
    let neFont = roundedFont(size: 47 * s, weight: .heavy)
    let neInfo = textPath("Ne", font: neFont, kern: -1.5 * s)
    let neOffsetX = (size - neInfo.bounds.width) / 2.0 - neInfo.bounds.minX
    let neBaselineY = size - 75 * s

    var neTransform = CGAffineTransform(translationX: neOffsetX, y: neBaselineY)
    let positionedNePath = neInfo.path.copy(using: &neTransform)!
    let neBox = positionedNePath.boundingBoxOfPath

    // Soft neon bloom behind "Ne"
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 5.5 * s, color: cgColor(0xF472B6, alpha: 0.45))
    ctx.addPath(positionedNePath)
    ctx.setFillColor(cgColor(0xC084FC, alpha: 0.40))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 2.8 * s, color: cgColor(0xE879F9, alpha: 0.42))
    ctx.addPath(positionedNePath)
    ctx.setFillColor(cgColor(0xF472B6, alpha: 0.35))
    ctx.fillPath()
    ctx.restoreGState()

    // Crisp gradient fill for "Ne"
    ctx.saveGState()
    ctx.addPath(positionedNePath)
    ctx.clip()
    let neGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [cgColor(0xFBCFE8), cgColor(0xF472B6), cgColor(0xC084FC), cgColor(0x818CF8)] as CFArray,
        locations: [0.0, 0.38, 0.75, 1.0]
    )!
    ctx.drawLinearGradient(
        neGrad,
        start: CGPoint(x: neBox.minX, y: neBox.maxY),
        end: CGPoint(x: neBox.maxX, y: neBox.minY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // 7. Bottom Neon Progress Bar (track + 75% glowing fill + bright tip)
    let trackRect = rect(20, 92, 80, 8)
    let trackPath = CGPath(roundedRect: trackRect, cornerWidth: 4 * s, cornerHeight: 4 * s, transform: nil)
    ctx.saveGState()
    ctx.addPath(trackPath)
    ctx.setFillColor(cgColor(0xFFFFFF, alpha: 0.11))
    ctx.fillPath()
    ctx.restoreGState()

    let fillRect = rect(20, 92, 60, 8)
    let fillPath = CGPath(roundedRect: fillRect, cornerWidth: 4 * s, cornerHeight: 4 * s, transform: nil)

    // Progress bar glow
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 4.5 * s, color: cgColor(0xE879F9, alpha: 0.60))
    ctx.addPath(fillPath)
    ctx.setFillColor(cgColor(0xC084FC, alpha: 0.55))
    ctx.fillPath()
    ctx.restoreGState()

    // Progress bar gradient fill
    ctx.saveGState()
    ctx.addPath(fillPath)
    ctx.clip()
    let barGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [cgColor(0xF472B6), cgColor(0xC084FC), cgColor(0x818CF8)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        barGrad,
        start: CGPoint(x: fillRect.minX, y: fillRect.midY),
        end: CGPoint(x: fillRect.maxX, y: fillRect.midY),
        options: []
    )
    ctx.restoreGState()

    // Luminous tip dot
    let dotCenter = pt(78.5, 96)
    let dotR = 2.2 * s
    let dotRect = CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 3.0 * s, color: cgColor(0xFDF4FF, alpha: 0.90))
    ctx.setFillColor(cgColor(0xFDF4FF, alpha: 0.95))
    ctx.fillEllipse(in: dotRect)
    ctx.restoreGState()

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "GenerateIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
}

let args = CommandLine.arguments
let projectDir: URL
if args.count >= 2 {
    projectDir = URL(fileURLWithPath: args[1], isDirectory: true)
} else {
    let scriptURL = URL(fileURLWithPath: args[0]).standardizedFileURL
    projectDir = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
}

let buildDir = projectDir.appendingPathComponent("build", isDirectory: true)
let assetsDir = projectDir.appendingPathComponent("Assets", isDirectory: true)
let iconsetDir = buildDir.appendingPathComponent("NeonBar.iconset", isDirectory: true)
let icnsURL = buildDir.appendingPathComponent("AppIcon.icns")

let fm = FileManager.default
try? fm.removeItem(at: iconsetDir)
try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

// Standard macOS iconset sizes (16..512 @1x & @2x -> up to 1024x1024)
let iconsetEntries: [(String, Int)] = [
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

var renderedCache: [Int: CGImage] = [:]
func imageFor(size: Int) -> CGImage {
    if let cached = renderedCache[size] { return cached }
    let img = renderNeonBarIcon(pixelSize: size)
    renderedCache[size] = img
    return img
}

for (filename, px) in iconsetEntries {
    try savePNG(imageFor(size: px), to: iconsetDir.appendingPathComponent(filename))
}

// Save popover brand icon (128x128) and preview image (256x256)
try savePNG(imageFor(size: 128), to: assetsDir.appendingPathComponent("neonbar_icon_128.png"))
try savePNG(imageFor(size: 256), to: buildDir.appendingPathComponent("neonbar_icon_preview_256.png"))

// Package into AppIcon.icns via iconutil
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetDir.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()

guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}

print("Generated AppIcon.icns (\(icnsURL.path)), neonbar_icon_128.png, and neonbar_icon_preview_256.png")
