// The window switcher: which windows to show, the thumbnail overlay, and
// bringing the chosen window to the front.

import Cocoa
import ApplicationServices
import ScreenCaptureKit

// MARK: - Windows

struct SwitcherWindow {
    enum State {
        case visible
        case minimized
        case hidden       // its app is hidden (Cmd-H)
    }

    let id: CGWindowID
    let pid: pid_t
    let title: String       // empty for visible windows without Screen Recording permission
    let appName: String
    let appIcon: NSImage?
    var state: State = .visible

    var displayTitle: String { title.isEmpty ? appName : "\(appName) – \(title)" }
}

enum WindowList {
    /// The windows the switcher shows: the visible ones on the current
    /// desktop, then (if the setting is on) minimized windows and windows of
    /// hidden apps.
    static func forSwitcher() -> [SwitcherWindow] {
        let visible = onCurrentSpace()
        guard AppSettings.includeMinimized else { return visible }
        let shown = Set(visible.map(\.id))
        return visible + minimizedAndHidden().filter { !shown.contains($0.id) }
    }

    /// Minimized windows and windows of hidden apps, found through the
    /// Accessibility API since they aren't on screen. Most recently used first,
    /// as far as the window server's stacking order tells.
    static func minimizedAndHidden() -> [SwitcherWindow] {
        guard AXIsProcessTrusted() else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        var result: [SwitcherWindow] = []

        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && app.processIdentifier != me {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            // Don't let one unresponsive app stall the switcher.
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &ref) == .success,
                  let axWindows = ref as? [AXUIElement]
            else { continue }

            for w in axWindows {
                AXUIElementSetMessagingTimeout(w, 0.25)
                let subrole = AX.string(w, kAXSubroleAttribute)
                let minimized = AX.bool(w, kAXMinimizedAttribute)
                // Some apps' windows report themselves as dialogs while minimized,
                // so accept either for minimized windows.
                let isStandard = subrole == kAXStandardWindowSubrole as String
                let isMinimizedDialog = minimized && subrole == kAXDialogSubrole as String
                guard isStandard || isMinimizedDialog,
                      minimized || app.isHidden,
                      let id = WindowActivator.windowID(of: w)
                else { continue }
                result.append(SwitcherWindow(
                    id: id,
                    pid: app.processIdentifier,
                    title: AX.string(w, kAXTitleAttribute) ?? "",
                    appName: app.localizedName ?? "",
                    appIcon: app.icon,
                    state: minimized ? .minimized : .hidden))
            }
        }

        let stacking = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var position: [CGWindowID: Int] = [:]
        for (i, w) in stacking.enumerated() {
            if let id = w[kCGWindowNumber as String] as? CGWindowID, position[id] == nil { position[id] = i }
        }
        return result.sorted { (position[$0.id] ?? .max) < (position[$1.id] ?? .max) }
    }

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

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let getWindow else { return nil }
        var id: CGWindowID = 0
        return getWindow(element, &id) == .success && id != 0 ? id : nil
    }

    /// Brings one specific window (not just its app) to the front, restoring
    /// it first if it's minimized or its app is hidden.
    static func activate(_ window: SwitcherWindow) {
        let running = NSRunningApplication(processIdentifier: window.pid)
        if running?.isHidden == true { running?.unhide() }

        let app = AXUIElementCreateApplication(window.pid)
        let axWindow = find(window, in: app)
        if let axWindow, window.state == .minimized {
            AXUIElementSetAttributeValue(axWindow, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if let axWindow {
            AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
        }
        // Fallback in case the Accessibility calls are refused.
        running?.activate()
    }

    private static func find(_ window: SwitcherWindow, in app: AXUIElement) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
              let axWindows = ref as? [AXUIElement]
        else { return nil }

        if let match = axWindows.first(where: { windowID(of: $0) == window.id }) {
            return match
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

/// Small helpers for reading Accessibility attributes.
enum AX {
    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return false }
        return (ref as? Bool) ?? false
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

        // Minimized and hidden windows show the app icon with a tag saying why.
        if window.state != .visible {
            let tag = NSTextField(labelWithString: window.state == .minimized ? "Minimized" : "Hidden")
            tag.font = .systemFont(ofSize: 10, weight: .semibold)
            tag.textColor = .white
            tag.alignment = .center
            tag.wantsLayer = true
            tag.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
            tag.layer?.cornerRadius = 4
            let tagSize = NSSize(width: tag.intrinsicContentSize.width + 10, height: tag.intrinsicContentSize.height + 2)
            tag.frame = NSRect(x: thumbFrame.maxX - tagSize.width - 4, y: thumbFrame.maxY - tagSize.height - 4,
                               width: tagSize.width, height: tagSize.height)
            addSubview(tag)
        }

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
            // Minimized and hidden windows always show their app icon.
            if window.state == .visible, let image = thumbnails.cached(window.id) { view.setThumbnail(image) }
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
        thumbnails.capture(windows.filter { $0.state == .visible }, maxSize: captureSize, scale: screen.backingScaleFactor) { [weak self] id, image in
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
