// Yellow folder icons in the Windows colour scheme, drawn in code so they stay sharp at any
// size. Used for folders in the list and tree, and rendered into the app icon at build time.
import AppKit

enum FolderArt {
    private static var cache: [String: NSImage] = [:]

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    /// Folder icon for `url`: special folders (home, Desktop, Documents...) get a small glyph.
    static func icon(for url: URL, size: CGFloat = 16) -> NSImage {
        image(size: size, glyph: glyph(for: url))
    }

    static func image(size: CGFloat, glyph: String? = nil) -> NSImage {
        let key = "\(size)-\(glyph ?? "")"
        if let cached = cache[key] { return cached }
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            draw(in: rect, glyph: glyph)
            return true
        }
        cache[key] = img
        return img
    }

    private static func glyph(for url: URL) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        switch url.standardizedFileURL.path {
        case home: return "house.fill"
        case home + "/Desktop": return "menubar.dock.rectangle"
        case home + "/Documents": return "doc.text.fill"
        case home + "/Downloads": return "arrow.down"
        case home + "/Pictures": return "photo.fill"
        case home + "/Music": return "music.note"
        case home + "/Movies": return "film.fill"
        case home + "/Library/Mobile Documents/com~apple~CloudDocs": return "icloud.fill"
        case "/Applications": return "square.grid.2x2.fill"
        default: return nil
        }
    }

    /// Draws the folder into `r`: darker back with a tab, a sheet of paper, lighter front.
    static func draw(in r: NSRect, glyph: String?) {
        let w = r.width, h = r.height
        let x = r.minX + w * 0.06, bw = w * 0.88
        let y = r.minY + h * 0.14
        let radius = max(1, w * 0.06)

        // Back panel with the tab on the top left, as one outline.
        let x1 = x + bw, backTop = y + h * 0.64, tabTop = y + h * 0.72
        let back = NSBezierPath()
        back.move(to: NSPoint(x: x + radius, y: y))
        back.line(to: NSPoint(x: x1 - radius, y: y))
        back.curve(to: NSPoint(x: x1, y: y + radius), controlPoint1: NSPoint(x: x1, y: y), controlPoint2: NSPoint(x: x1, y: y))
        back.line(to: NSPoint(x: x1, y: backTop - radius))
        back.curve(to: NSPoint(x: x1 - radius, y: backTop), controlPoint1: NSPoint(x: x1, y: backTop),
                   controlPoint2: NSPoint(x: x1, y: backTop))
        back.line(to: NSPoint(x: x + bw * 0.44, y: backTop))
        back.line(to: NSPoint(x: x + bw * 0.36, y: tabTop))
        back.line(to: NSPoint(x: x + radius, y: tabTop))
        back.curve(to: NSPoint(x: x, y: tabTop - radius), controlPoint1: NSPoint(x: x, y: tabTop),
                   controlPoint2: NSPoint(x: x, y: tabTop))
        back.line(to: NSPoint(x: x, y: y + radius))
        back.curve(to: NSPoint(x: x + radius, y: y), controlPoint1: NSPoint(x: x, y: y), controlPoint2: NSPoint(x: x, y: y))
        back.close()
        NSGradient(starting: rgb(0xE9A825), ending: rgb(0xC98A12))?.draw(in: back, angle: -90)

        // A sheet of paper peeking out.
        let paper = NSBezierPath(roundedRect: NSRect(x: x + bw * 0.08, y: y + h * 0.12, width: bw * 0.84, height: h * 0.48),
                                 xRadius: radius * 0.6, yRadius: radius * 0.6)
        rgb(0xFFFFFF, 0.96).setFill()
        paper.fill()

        // Front panel.
        let frontRect = NSRect(x: x, y: y, width: bw, height: h * 0.5)
        let front = NSBezierPath(roundedRect: frontRect, xRadius: radius, yRadius: radius)
        NSGradient(starting: rgb(0xFFDC6E), ending: rgb(0xF5B82E))?.draw(in: front, angle: -90)
        if w >= 32 {                                                       // thin highlight on the top edge
            rgb(0xFFF1B8, 0.9).setStroke()
            let edge = NSBezierPath()
            edge.move(to: NSPoint(x: x + radius, y: frontRect.maxY - w * 0.006))
            edge.line(to: NSPoint(x: frontRect.maxX - radius, y: frontRect.maxY - w * 0.006))
            edge.lineWidth = max(1, w * 0.012)
            edge.stroke()
        }

        // Optional glyph for special folders.
        if let glyph, w >= 14 {
            let pt = h * 0.26
            let config = NSImage.SymbolConfiguration(pointSize: pt, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [rgb(0xA06A06)]))
            if let symbol = NSImage(systemSymbolName: glyph, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let s = symbol.size
                let scale = min(frontRect.width * 0.5 / s.width, frontRect.height * 0.62 / s.height, 1)
                let size = NSSize(width: s.width * scale, height: s.height * scale)
                symbol.draw(in: NSRect(x: frontRect.midX - size.width / 2, y: frontRect.midY - size.height / 2,
                                       width: size.width, height: size.height))
            }
        }
    }

    /// Writes an .iconset (16...1024 px) for `iconutil`; called by build.sh via --render-icon.
    static func renderIconset(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                // App icons keep a margin and a soft shadow, like other macOS icons.
                let inset = CGFloat(px) * 0.08
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
                shadow.shadowBlurRadius = CGFloat(px) * 0.02
                shadow.shadowOffset = NSSize(width: 0, height: -CGFloat(px) * 0.01)
                shadow.set()
                draw(in: NSRect(x: inset, y: inset, width: CGFloat(px) - 2 * inset, height: CGFloat(px) - 2 * inset),
                     glyph: nil)
                NSGraphicsContext.restoreGraphicsState()
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name))
            }
        }
    }
}
