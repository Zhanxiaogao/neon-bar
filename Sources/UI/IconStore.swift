import AppKit

@MainActor
final class IconStore {
    static let shared = IconStore()

    private var svgCache: [String: NSImage] = [:]
    private var rasterCache: [String: NSImage] = [:]

    private init() {}

    func appBrandIcon(size: NSSize) -> NSImage {
        productIcon(named: "neonbar_icon_128.png", size: size)
    }

    func agyGlyph(size: NSSize) -> NSImage {
        productIcon(named: "agy_glyph_128.png", size: size)
    }

    func productIcon(named filename: String, size: NSSize, hexColor: String = "#F472B6") -> NSImage {
        if filename.lowercased().hasSuffix(".svg") {
            let baseName = String(filename.dropLast(4))
            return svg(named: baseName, hexColor: hexColor, pointSize: max(size.width, size.height))
        }

        let cleanName: String
        let ext: String
        if let dot = filename.lastIndex(of: ".") {
            cleanName = String(filename[..<dot])
            ext = String(filename[filename.index(after: dot)...])
        } else {
            cleanName = filename
            ext = "png"
        }

        let cacheKey = "\(cleanName).\(ext)"
        if rasterCache[cacheKey] == nil {
            if let url = resourceURL(name: cleanName, ext: ext, subdirectory: nil),
               let img = NSImage(contentsOf: url) {
                rasterCache[cacheKey] = img
            } else {
                AppLogger.shared.warn("Missing raster icon resource: \(cacheKey)")
            }
        }

        guard let base = rasterCache[cacheKey]?.copy() as? NSImage else {
            return NSImage(size: size)
        }
        base.isTemplate = false
        base.size = size
        return base
    }

    func svg(named name: String, hexColor: String, pointSize: CGFloat) -> NSImage {
        let key = "\(name)|\(hexColor)|\(pointSize)"
        if let cached = svgCache[key] {
            return cached
        }

        let targetSize = NSSize(width: pointSize, height: pointSize)
        guard let url = resourceURL(name: name, ext: "svg", subdirectory: "svgs"),
              let raw = try? String(contentsOf: url, encoding: .utf8) else {
            AppLogger.shared.warn("Missing SVG icon resource: \(name).svg")
            return NSImage(size: targetSize)
        }

        var patched = raw.replacingOccurrences(of: "currentColor", with: hexColor)
        if !patched.contains("fill=") {
            patched = patched.replacingOccurrences(of: "<svg ", with: "<svg fill=\"\(hexColor)\" ")
        }

        guard let data = patched.data(using: .utf8),
              let vectorImage = NSImage(data: data) else {
            AppLogger.shared.warn("Failed to decode SVG icon: \(name).svg")
            return NSImage(size: targetSize)
        }

        // Rasterize crisply at 2x Retina into an NSImage so Touch Bar and AppKit layers never blur or clip
        let scale: CGFloat = 2.0
        let pixelW = max(1, Int(ceil(pointSize * scale)))
        let pixelH = max(1, Int(ceil(pointSize * scale)))

        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) {
            rep.size = targetSize
            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                ctx.imageInterpolation = .high
                NSGraphicsContext.current = ctx
                vectorImage.draw(
                    in: NSRect(origin: .zero, size: targetSize),
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1.0
                )
            }
            NSGraphicsContext.restoreGraphicsState()

            let finalImg = NSImage(size: targetSize)
            finalImg.addRepresentation(rep)
            finalImg.isTemplate = false
            svgCache[key] = finalImg
            return finalImg
        }

        vectorImage.size = targetSize
        vectorImage.isTemplate = false
        svgCache[key] = vectorImage
        return vectorImage
    }

    private func resourceURL(name: String, ext: String, subdirectory: String?) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subdirectory) {
            return url
        }
        // Fallback for non-bundled runs during development
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let candidate = subdirectory != nil
            ? cwd.appendingPathComponent("Assets/\(subdirectory!)/\(name).\(ext)")
            : cwd.appendingPathComponent("Assets/\(name).\(ext)")
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        return nil
    }
}
