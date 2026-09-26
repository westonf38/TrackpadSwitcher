// Draws the app icon: a row of window thumbnails with the middle one
// highlighted, above three fingertips and a sideways arrow. build.sh runs
// `TrackpadSwitcher --render-icon <png>` to turn this into AppIcon.icns.

import Cocoa

enum AppIcon {
    static func writePNG(to path: String, pixels: Int = 1024) -> Bool {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return false }
        rep.size = NSSize(width: 1024, height: 1024)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw()
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// Draws into a 1024×1024 point canvas, following the macOS icon grid
    /// (an 824-point rounded square with 100 points of margin).
    private static func draw() {
        let body = NSRect(x: 100, y: 100, width: 824, height: 824)
        let bodyPath = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.shadowOffset = NSSize(width: 0, height: -12)
        shadow.shadowBlurRadius = 24
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.black.setFill()
        bodyPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGradient(starting: NSColor(srgbRed: 0.33, green: 0.58, blue: 1.0, alpha: 1),
                   ending: NSColor(srgbRed: 0.38, green: 0.25, blue: 0.86, alpha: 1))?
            .draw(in: bodyPath, angle: -90)

        // Switcher row: three thumbnails, middle one selected.
        let cardSize = NSSize(width: 196, height: 140)
        let gap: CGFloat = 40
        let rowWidth = cardSize.width * 3 + gap * 2
        let cardY: CGFloat = 520
        for i in 0..<3 {
            let rect = NSRect(x: 512 - rowWidth / 2 + CGFloat(i) * (cardSize.width + gap), y: cardY,
                              width: cardSize.width, height: cardSize.height)
            let selected = i == 1
            NSColor.white.withAlphaComponent(selected ? 1 : 0.45).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 22, yRadius: 22).fill()
            if selected {
                let ring = NSBezierPath(roundedRect: rect.insetBy(dx: -22, dy: -22), xRadius: 38, yRadius: 38)
                ring.lineWidth = 12
                NSColor.white.setStroke()
                ring.stroke()
            }
        }

        // Three fingertips.
        NSColor.white.withAlphaComponent(0.92).setFill()
        for dx in [-120.0, 0.0, 120.0] {
            NSBezierPath(ovalIn: NSRect(x: 512 + dx - 40, y: 330, width: 80, height: 80)).fill()
        }

        // Double-headed arrow.
        let arrow = NSBezierPath()
        arrow.lineWidth = 22
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        let y: CGFloat = 235, left: CGFloat = 322, right: CGFloat = 702, head: CGFloat = 44
        arrow.move(to: NSPoint(x: left, y: y)); arrow.line(to: NSPoint(x: right, y: y))
        arrow.move(to: NSPoint(x: left + head, y: y + head)); arrow.line(to: NSPoint(x: left, y: y))
        arrow.line(to: NSPoint(x: left + head, y: y - head))
        arrow.move(to: NSPoint(x: right - head, y: y + head)); arrow.line(to: NSPoint(x: right, y: y))
        arrow.line(to: NSPoint(x: right - head, y: y - head))
        NSColor.white.withAlphaComponent(0.75).setStroke()
        arrow.stroke()
    }
}
