// TrackpadSwitcher
// Three-finger horizontal swipe on the trackpad cycles through the apps that
// have windows on the current desktop (Space). Four-finger gestures are left
// alone so macOS can keep using them to switch desktops.
//
// Build with ./build.sh (needs Xcode Command Line Tools: xcode-select --install)

import Cocoa
import ApplicationServices
import ServiceManagement

// MARK: - Settings

/// How far (as a fraction of trackpad width) the three fingers must travel
/// horizontally before a swipe counts. Lower = more sensitive.
let swipeThreshold: Float = 0.10

enum SwipeDirection { case left, right }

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

/// Turns raw touch frames into "three-finger swipe left/right" events.
/// Any touch sequence that ever reaches four fingers is ignored entirely,
/// so desktop-switching swipes never trigger an app switch.
final class GestureDetector {
    static let shared = GestureDetector()

    /// Called on the main thread.
    var onSwipe: ((SwipeDirection) -> Void)?

    // Only touched from the framework's callback thread.
    private var cancelled = false   // saw 4+ fingers or a vertical swipe
    private var fired = false       // already fired for this touch sequence
    private var tracking = false
    private var startX: Float = 0
    private var startY: Float = 0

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

        // All fingers lifted: re-arm for the next gesture.
        if fingers == 0 {
            cancelled = false
            fired = false
            tracking = false
            return
        }

        if fingers >= 4 {
            cancelled = true
            tracking = false
            return
        }

        if cancelled || fired { return }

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
        if abs(dx) > swipeThreshold && abs(dx) > 2 * abs(dy) {
            fired = true
            let dir: SwipeDirection = dx < 0 ? .left : .right
            DispatchQueue.main.async { self.onSwipe?(dir) }
        } else if abs(dy) > swipeThreshold {
            cancelled = true   // vertical three-finger gesture; leave it alone
        }
    }
}

// MARK: - App switching

final class AppSwitcher {
    /// Apps with windows on the current desktop, in a stable carousel order.
    private var cycle: [pid_t] = []
    private var index = 0
    private var lastSwitch = Date.distantPast

    /// false: swipe left = next app, swipe right = previous app.
    var reversed = false

    func handle(_ direction: SwipeDirection) {
        var step = direction == .left ? 1 : -1
        if reversed { step = -step }

        let visible = appsOnCurrentSpace()
        guard !visible.isEmpty else { return }

        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // Right after our own switch, macOS may not have updated the
        // frontmost app yet, so don't treat that as the user changing focus.
        let recentlyOurs = Date().timeIntervalSince(lastSwitch) < 1.0
        let membershipChanged = Set(visible) != Set(cycle)
        let focusChangedElsewhere = !recentlyOurs && (index >= cycle.count || cycle[index] != front)

        if cycle.isEmpty || membershipChanged || focusChangedElsewhere {
            // Rebuild the carousel from the current front-to-back order.
            cycle = visible
            if let f = front, let i = cycle.firstIndex(of: f) {
                index = i
            } else {
                index = step > 0 ? cycle.count - 1 : 0
            }
        }

        index = ((index + step) % cycle.count + cycle.count) % cycle.count
        activate(cycle[index])
    }

    /// Regular apps with at least one normal, visible window on the current
    /// desktop, ordered front to back.
    private func appsOnCurrentSpace() -> [pid_t] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let me = ProcessInfo.processInfo.processIdentifier
        var seen = Set<pid_t>()
        var result: [pid_t] = []

        for w in info {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  pid != me, !seen.contains(pid),
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let boundsDict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width > 50, bounds.height > 50,
                  NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
            else { continue }
            seen.insert(pid)
            result.append(pid)
        }
        return result
    }

    private func activate(_ pid: pid_t) {
        lastSwitch = Date()
        let app = AXUIElementCreateApplication(pid)

        // Raise the app's main window, then make the app frontmost.
        var windowRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &windowRef) == .success,
           let window = windowRef {
            AXUIElementPerformAction(window as! AXUIElement, kAXRaiseAction as CFString)
        }
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)

        // Fallback in case the Accessibility call is refused.
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
    }
}

// MARK: - Menu bar app

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let switcher = AppSwitcher()
    private var multitouch: Multitouch?
    private let defaults = UserDefaults.standard

    private var enabled: Bool {
        get { defaults.object(forKey: "enabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "enabled") }
    }

    private var reversed: Bool {
        get { defaults.bool(forKey: "reversed") }
        set { defaults.set(newValue, forKey: "reversed"); switcher.reversed = newValue }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        switcher.reversed = reversed
        setUpStatusItem()
        requestAccessibility()

        GestureDetector.shared.onSwipe = { [weak self] dir in
            guard let self, self.enabled else { return }
            self.switcher.handle(dir)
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

        let enabledItem = NSMenuItem(title: "Three-Finger App Switching", action: #selector(toggleEnabled), keyEquivalent: "")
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
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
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
