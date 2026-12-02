// Draws the app icon: the menu bar's "rectangle.stack" symbol in white on a
// blue-to-purple rounded square. build.sh runs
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

        // The same "rectangle.stack" symbol as the menu bar icon, in white.
        let config = NSImage.SymbolConfiguration(pointSize: 440, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        guard let symbol = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        else { return }
        let size = symbol.size
        symbol.draw(in: NSRect(x: 512 - size.width / 2, y: 512 - size.height / 2,
                               width: size.width, height: size.height))
    }
}
