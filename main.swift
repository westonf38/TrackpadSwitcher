// TrackpadSwitcher
// A three-finger horizontal swipe on the trackpad opens a window switcher
// showing thumbnails of the windows on the current desktop (Space), most
// recently used first. Keep sliding to move the highlight; lift your fingers
// to switch to the highlighted window. Four-finger gestures are left alone
// so macOS can keep using them to switch desktops.
//
// Build with ./build.sh (needs Xcode Command Line Tools: xcode-select --install)

import Cocoa
import ApplicationServices
import ScreenCaptureKit
import ServiceManagement

// MARK: - Settings

/// Horizontal finger travel (as a fraction of trackpad width) that moves the
/// highlight by one window. The switcher opens after the first step.
/// Lower = more sensitive.
let stepWidth: Float = 0.06

/// Largest size of a window thumbnail in the switcher, in points.
let thumbnailSize = NSSize(width: 220, height: 140)

enum SwitcherGesture {
    /// `steps` is how many windows the fingers have travelled from where the
    /// swipe started: positive = right, negative = left.
    case began(steps: Int)
    case moved(steps: Int)
    case ended       // fingers lifted: switch to the highlighted window
    case cancelled   // a fourth finger landed: close without switching
}

// MARK: - Private MultitouchSupport bindings (loaded at runtime)
//
// macOS has no public API for raw trackpad touches from a background app,
// so this uses Apple's private MultitouchSupport framework (the same approach
// BetterTouchTool and Jitouch use). It only listens; it doesn't block or alter
// the touches the system sees.

typealias MTDeviceRef = UnsafeMutableRawPointer
typealias MTContactCallback = @convention(c) (MTDeviceRef?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32

private typealias MTDeviceCreateListFn = @convention(c) () -> UnsafeMutableRawPointer?
private typealias MTRegisterCallbackFn = @convention(c) (MTDeviceRef, MTContactCallback) -> Void
private typealias MTDeviceStartFn = @convention(c) (MTDeviceRef, Int32) -> Void
private typealias MTDeviceStopFn = @convention(c) (MTDeviceRef) -> Void

/// Layout of one touch record (96 bytes) as delivered by MultitouchSupport.
private enum TouchLayout {
    static let stride = 96
    static let stateOffset = 20      // Int32
    static let normXOffset = 32      // Float, 0 (left) ... 1 (right)
    static let normYOffset = 36      // Float, 0 (bottom) ... 1 (top)
    // Touch states: 3 = making contact, 4 = touching
    static let touchingStates: ClosedRange<Int32> = 3...4
}

/// C callback, called on a private framework thread for every touch frame.
let contactCallback: MTContactCallback = { _, touches, count, _, _ in
    GestureDetector.shared.process(touches: touches, count: Int(count))
    return 0
}

final class Multitouch {
    private static let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"

    private let createList: MTDeviceCreateListFn
    private let register: MTRegisterCallbackFn
    private let unregister: MTRegisterCallbackFn
    private let startDevice: MTDeviceStartFn
    private let stopDevice: MTDeviceStopFn
    private var devices: CFArray?

    init?() {
        guard let h = dlopen(Multitouch.path, RTLD_NOW),
              let c = dlsym(h, "MTDeviceCreateList"),
              let r = dlsym(h, "MTRegisterContactFrameCallback"),
              let u = dlsym(h, "MTUnregisterContactFrameCallback"),
              let s = dlsym(h, "MTDeviceStart"),
              let st = dlsym(h, "MTDeviceStop")
        else { return nil }
        createList = unsafeBitCast(c, to: MTDeviceCreateListFn.self)
        register = unsafeBitCast(r, to: MTRegisterCallbackFn.self)
        unregister = unsafeBitCast(u, to: MTRegisterCallbackFn.self)
        startDevice = unsafeBitCast(s, to: MTDeviceStartFn.self)
        stopDevice = unsafeBitCast(st, to: MTDeviceStopFn.self)
    }

    /// Starts listening on every trackpad currently connected
    /// (built-in and Magic Trackpad).
    func start() {
        stop()
        guard let raw = createList() else { return }
        let list = Unmanaged<CFArray>.fromOpaque(raw).takeUnretainedValue()
        devices = list
        forEachDevice(list) { dev in
            register(dev, contactCallback)
            startDevice(dev, 0)
        }
    }

    func stop() {
        guard let list = devices else { return }
        forEachDevice(list) { dev in
            unregister(dev, contactCallback)
            stopDevice(dev)
        }
        devices = nil
    }

    private func forEachDevice(_ list: CFArray, _ body: (MTDeviceRef) -> Void) {
        for i in 0..<CFArrayGetCount(list) {
            if let p = CFArrayGetValueAtIndex(list, i) {
                body(UnsafeMutableRawPointer(mutating: p))
            }
        }
    }
}

// MARK: - Gesture detection

/// Turns raw touch frames into switcher gestures: a three-finger horizontal
/// swipe begins it, sliding moves the highlight, lifting ends it.
/// Any touch sequence that reaches four fingers before the switcher opens is
/// ignored entirely, so desktop-switching swipes never open the switcher.
final class GestureDetector {
    static let shared = GestureDetector()

    /// Called on the main thread.
    var onGesture: ((SwitcherGesture) -> Void)?

    // Only touched from the framework's callback thread.
    private var ignoring = false    // ignore everything until all fingers lift
    private var tracking = false    // three fingers down, not yet a swipe
    private var active = false      // switcher is open
    private var startX: Float = 0
    private var startY: Float = 0
    private var lastSteps = 0

    func process(touches: UnsafeMutableRawPointer?, count: Int) {
        var fingers = 0
        var sumX: Float = 0, sumY: Float = 0

        if let base = touches {
            for i in 0..<count {
                let t = base.advanced(by: i * TouchLayout.stride)
                let state = t.load(fromByteOffset: TouchLayout.stateOffset, as: Int32.self)
                guard TouchLayout.touchingStates.contains(state) else { continue }
                fingers += 1
                sumX += t.load(fromByteOffset: TouchLayout.normXOffset, as: Float.self)
                sumY += t.load(fromByteOffset: TouchLayout.normYOffset, as: Float.self)
            }
        }

        if active {
            if fingers == 3 {
                let steps = Int((sumX / 3 - startX) / stepWidth)
                if steps != lastSteps {
                    lastSteps = steps
                    emit(.moved(steps: steps))
                }
                return
            }
            // Fingers lifted (or a fourth landed): close the switcher and
            // wait for every finger to leave before starting again.
            active = false
            ignoring = fingers > 0
            emit(fingers >= 4 ? .cancelled : .ended)
            return
        }

        // All fingers lifted: re-arm for the next gesture.
        if fingers == 0 {
            ignoring = false
            tracking = false
            return
        }

        if fingers >= 4 {
            ignoring = true
            tracking = false
            return
        }

        if ignoring { return }

        guard fingers == 3 else {
            tracking = false
            return
        }

        let x = sumX / 3, y = sumY / 3
        if !tracking {
            tracking = true
            startX = x
            startY = y
            return
        }

        let dx = x - startX, dy = y - startY
        let steps = Int(dx / stepWidth)
        if steps != 0 && abs(dx) > 2 * abs(dy) {
            active = true
            tracking = false
            lastSteps = steps
            emit(.began(steps: steps))
        } else if abs(dy) > stepWidth {
            ignoring = true   // vertical three-finger gesture; leave it alone
        }
    }

    private func emit(_ gesture: SwitcherGesture) {
        DispatchQueue.main.async { self.onGesture?(gesture) }
    }
}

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

    func show(_ windows: [SwitcherWindow], selected: Int) {
        self.windows = windows
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame

        // Lay items out in rows, shrinking them if they don't fit the screen.
        let pad: CGFloat = 20, gap: CGFloat = 12, inset: CGFloat = 8, labelHeight: CGFloat = 20
        let n = windows.count
        var scale: CGFloat = 1
        var thumb = thumbnailSize, itemSize = NSSize.zero
        var cols = 1, rows = 1
        while true {
            thumb = NSSize(width: thumbnailSize.width * scale, height: thumbnailSize.height * scale)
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

        thumbnails.capture(windows, maxSize: thumb, scale: screen.backingScaleFactor) { [weak self] id, image in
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

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let switcher = SwitcherPanel()
    private var selection = 0
    private var multitouch: Multitouch?
    private let defaults = UserDefaults.standard

    private var enabled: Bool {
        get { defaults.object(forKey: "enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "enabled") }
    }

    /// false: sliding right moves the highlight right.
    private var reversed: Bool {
        get { defaults.bool(forKey: "reversed") }
        set { defaults.set(newValue, forKey: "reversed") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setUpStatusItem()
        requestAccessibility()
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()   // for thumbnails and window titles
        }

        GestureDetector.shared.onGesture = { [weak self] gesture in
            self?.handle(gesture)
        }

        multitouch = Multitouch()
        if let mt = multitouch {
            mt.start()
        } else {
            let alert = NSAlert()
            alert.messageText = "Couldn't load the trackpad framework"
            alert.informativeText = "MultitouchSupport isn't available on this version of macOS, so gestures can't be detected."
            alert.runModal()
        }

        // Trackpads need re-registering after the Mac wakes from sleep.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.multitouch?.start() }
        }
    }

    // MARK: Switching

    private func handle(_ gesture: SwitcherGesture) {
        switch gesture {
        case .began(let steps):
            guard enabled else { return }
            let windows = WindowList.onCurrentSpace()
            guard !windows.isEmpty else { return }
            selection = index(for: steps, count: windows.count)
            switcher.show(windows, selected: selection)
        case .moved(let steps):
            guard switcher.isVisible else { return }
            selection = index(for: steps, count: switcher.windows.count)
            switcher.select(selection)
        case .ended:
            guard switcher.isVisible, selection < switcher.windows.count else { return }
            let target = switcher.windows[selection]
            switcher.hide()
            WindowActivator.activate(target)
        case .cancelled:
            switcher.hide()
        }
    }

    /// Index 0 is the current window, so a short swipe right highlights the
    /// previously used window and a short swipe left wraps to the oldest.
    private func index(for steps: Int, count: Int) -> Int {
        let s = reversed ? -steps : steps
        return (s % count + count) % count
    }

    // MARK: Menu

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "Trackpad Switcher")
            image?.isTemplate = true
            button.image = image
        }
        rebuildMenu()
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        let enabledItem = NSMenuItem(title: "Three-Finger Window Switcher", action: #selector(toggleEnabled), keyEquivalent: "")
        enabledItem.state = enabled ? .on : .off
        menu.addItem(enabledItem)

        let reverseItem = NSMenuItem(title: "Reverse Swipe Direction", action: #selector(toggleReversed), keyEquivalent: "")
        reverseItem.state = reversed ? .on : .off
        menu.addItem(reverseItem)

        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Rescan Trackpads", action: #selector(rescan), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Open Accessibility Settings…", action: #selector(openAccessibilitySettings), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Open Screen Recording Settings…", action: #selector(openScreenRecordingSettings), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
        statusItem.menu = menu
    }

    @objc private func toggleEnabled() { enabled.toggle(); rebuildMenu() }

    @objc private func toggleReversed() { reversed.toggle(); rebuildMenu() }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
        rebuildMenu()
    }

    @objc private func rescan() { multitouch?.start() }

    @objc private func openAccessibilitySettings() {
        openPrivacySettings("Privacy_Accessibility")
    }

    @objc private func openScreenRecordingSettings() {
        openPrivacySettings("Privacy_ScreenCapture")
    }

    private func openPrivacySettings(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
app.run()
