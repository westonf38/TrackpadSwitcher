// The window switcher: which windows to show, the thumbnail overlay, and
// bringing the chosen window to the front.

import Cocoa
import ApplicationServices
import ScreenCaptureKit

// MARK: - Windows

struct SwitcherWindow {
    let id: CGWindowID
    let pid: pid_t
    let title: String       // empty without Screen Recording permission
    let appName: String
    let appIcon: NSImage?

    var displayTitle: String { title.isEmpty ? appName : "\(appName) – \(title)" }
}

enum WindowList {
    /// Normal, visible windows of regular apps on the current desktop, front
    /// to back. Front-to-back stacking order is the order they were last used.
    static func onCurrentSpace() -> [SwitcherWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let me = ProcessInfo.processInfo.processIdentifier
        var result: [SwitcherWindow] = []

        for w in info {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  pid != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let boundsDict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width > 50, bounds.height > 50,
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular
            else { continue }
            result.append(SwitcherWindow(
                id: id,
                pid: pid,
                title: w[kCGWindowName as String] as? String ?? "",
                appName: app.localizedName ?? w[kCGWindowOwnerName as String] as? String ?? "",
                appIcon: app.icon))
        }
        return result
    }
}

enum WindowActivator {
    /// Private but long-stable call that maps an Accessibility window to its
    /// CGWindowID; looked up at runtime so a missing symbol can't break launch.
    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getWindow: GetWindowFn? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let sym = dlsym(rtldDefault, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(sym, to: GetWindowFn.self)
    }()

    /// Brings one specific window (not just its app) to the front.
    static func activate(_ window: SwitcherWindow) {
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if let axWindow = find(window, in: app) {
            AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
        }
        // Fallback in case the Accessibility calls are refused.
        NSRunningApplication(processIdentifier: window.pid)?.activate()
    }

    private static func find(_ window: SwitcherWindow, in app: AXUIElement) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
              let axWindows = ref as? [AXUIElement]
        else { return nil }

        if let getWindow {
            for w in axWindows {
                var id: CGWindowID = 0
                if getWindow(w, &id) == .success && id == window.id { return w }
            }
        }
        if !window.title.isEmpty {
            for w in axWindows {
                var title: CFTypeRef?
                if AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &title) == .success,
                   title as? String == window.title {
                    return w
                }
            }
        }
        return nil
    }
}

// MARK: - Thumbnails

/// Captures window thumbnails with ScreenCaptureKit (needs Screen Recording
/// permission). Keeps the last capture of each window so the switcher can show
/// something instantly while fresh thumbnails load.
final class ThumbnailProvider {
    private var cache: [CGWindowID: NSImage] = [:]

    func cached(_ id: CGWindowID) -> NSImage? { cache[id] }

    /// Calls `onImage` on the main thread as each thumbnail arrives.
    func capture(_ windows: [SwitcherWindow], maxSize: NSSize, scale: CGFloat,
                 onImage: @escaping (CGWindowID, NSImage) -> Void) {
        guard CGPreflightScreenCaptureAccess() else { return }
        let wanted = Set(windows.map(\.id))

        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            else { return }
            let targets = content.windows.filter { wanted.contains($0.windowID) }

            await withTaskGroup(of: (CGWindowID, NSImage)?.self) { group in
                for sc in targets {
                    group.addTask {
                        let frame = sc.frame
                        guard frame.width > 0, frame.height > 0 else { return nil }
                        let fit = min(maxSize.width / frame.width, maxSize.height / frame.height, 1)
                        let size = NSSize(width: frame.width * fit, height: frame.height * fit)

                        let config = SCStreamConfiguration()
                        config.width = max(1, Int(size.width * scale))
                        config.height = max(1, Int(size.height * scale))
                        config.showsCursor = false
                        config.ignoreShadowsSingleWindow = true

                        let filter = SCContentFilter(desktopIndependentWindow: sc)
                        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                        else { return nil }
                        return (sc.windowID, NSImage(cgImage: cg, size: size))
                    }
                }
                for await result in group {
                    guard let (id, image) = result else { continue }
                    await MainActor.run {
                        self.cache[id] = image
                        onImage(id, image)
                    }
                }
            }
        }
    }
}

// MARK: - Switcher overlay

final class SwitcherItemView: NSView {
    let windowID: CGWindowID
    private let thumbnailView = NSImageView()
    private let placeholderView = NSImageView()

    var isSelected = false {
        didSet {
            layer?.backgroundColor = isSelected ? NSColor.white.withAlphaComponent(0.18).cgColor : nil
            layer?.borderWidth = isSelected ? 3 : 0
        }
    }

    init(window: SwitcherWindow, frame: NSRect, thumbSize: NSSize, labelHeight: CGFloat, inset: CGFloat) {
        windowID = window.id
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderColor = NSColor.controlAccentColor.cgColor

        let thumbFrame = NSRect(x: inset, y: inset * 2 + labelHeight,
                                width: thumbSize.width, height: thumbSize.height)
        thumbnailView.frame = thumbFrame
        thumbnailView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(thumbnailView)

        // Large app icon shown until the thumbnail arrives (or instead of it,
        // without Screen Recording permission).
        let iconSide = min(64, thumbSize.height * 0.6)
        placeholderView.frame = NSRect(x: thumbFrame.midX - iconSide / 2, y: thumbFrame.midY - iconSide / 2,
                                       width: iconSide, height: iconSide)
        placeholderView.image = window.appIcon
        placeholderView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(placeholderView)

        let icon = NSImageView(frame: NSRect(x: inset, y: inset, width: labelHeight, height: labelHeight))
        icon.image = window.appIcon
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(icon)

        let label = NSTextField(labelWithString: window.displayTitle)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        let labelX = inset + labelHeight + 6
        let textHeight = label.intrinsicContentSize.height
        label.frame = NSRect(x: labelX, y: inset + (labelHeight - textHeight) / 2,
                             width: frame.width - labelX - inset, height: textHeight)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setThumbnail(_ image: NSImage) {
        thumbnailView.image = image
        placeholderView.isHidden = true
    }
}

final class SwitcherPanel {
    private let panel: NSPanel
    private let thumbnails = ThumbnailProvider()
    private var itemViews: [SwitcherItemView] = []
    private(set) var windows: [SwitcherWindow] = []

    var isVisible: Bool { panel.isVisible }

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
    }

    /// `captureThumbnails: false` reuses cached thumbnails only; the settings
    /// preview uses it to redraw cheaply while a slider is being dragged.
    func show(_ windows: [SwitcherWindow], selected: Int, captureThumbnails: Bool = true) {
        self.windows = windows
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame

        // Lay items out in rows, shrinking them if they don't fit the screen.
        let pad: CGFloat = 20, gap: CGFloat = 12, inset: CGFloat = 8, labelHeight: CGFloat = 20
        let n = windows.count
        let preferred = AppSettings.thumbnailSize
        var scale: CGFloat = 1
        var thumb = preferred, itemSize = NSSize.zero
        var cols = 1, rows = 1
        while true {
            thumb = NSSize(width: preferred.width * scale, height: preferred.height * scale)
            itemSize = NSSize(width: thumb.width + inset * 2, height: thumb.height + labelHeight + inset * 3)
            cols = max(1, min(n, Int((visible.width * 0.9 - pad * 2 + gap) / (itemSize.width + gap))))
            rows = (n + cols - 1) / cols
            let height = CGFloat(rows) * (itemSize.height + gap) - gap + pad * 2
            if height <= visible.height * 0.9 || scale < 0.3 { break }
            scale *= 0.85
        }
        let size = NSSize(width: CGFloat(cols) * (itemSize.width + gap) - gap + pad * 2,
                          height: CGFloat(rows) * (itemSize.height + gap) - gap + pad * 2)

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 18
        background.layer?.masksToBounds = true

        itemViews = windows.enumerated().map { i, window in
            let row = i / cols, col = i % cols
            // Centre a partly filled last row.
            let inRow = row == rows - 1 ? n - row * cols : cols
            let rowOffset = CGFloat(cols - inRow) * (itemSize.width + gap) / 2
            let origin = NSPoint(x: pad + rowOffset + CGFloat(col) * (itemSize.width + gap),
                                 y: size.height - pad - CGFloat(row + 1) * itemSize.height - CGFloat(row) * gap)
            let view = SwitcherItemView(window: window, frame: NSRect(origin: origin, size: itemSize),
                                        thumbSize: thumb, labelHeight: labelHeight, inset: inset)
            if let image = thumbnails.cached(window.id) { view.setThumbnail(image) }
            background.addSubview(view)
            return view
        }

        panel.contentView = background
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                              width: size.width, height: size.height), display: true)
        select(selected)
        panel.orderFrontRegardless()

        guard captureThumbnails else { return }
        // Capture at the largest size the slider allows so resizing in
        // settings never has to upscale a cached thumbnail.
        let captureSize = NSSize(width: max(thumb.width, AppSettings.thumbnailWidthRange.upperBound),
                                 height: max(thumb.height, AppSettings.thumbnailWidthRange.upperBound * AppSettings.thumbnailAspect))
        thumbnails.capture(windows, maxSize: captureSize, scale: screen.backingScaleFactor) { [weak self] id, image in
            self?.itemViews.first { $0.windowID == id }?.setThumbnail(image)
        }
    }

    func select(_ index: Int) {
        for (i, view) in itemViews.enumerated() { view.isSelected = i == index }
    }

    func hide() {
        panel.orderOut(nil)
        panel.contentView = nil
        itemViews = []
        windows = []
    }
}
