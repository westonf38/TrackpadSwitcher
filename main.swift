// TrackpadSwitcher
// A three-finger horizontal swipe on the trackpad opens a window switcher
// showing thumbnails of the windows on the current desktop (Space), most
// recently used first. Keep sliding to move the highlight; lift your fingers
// to switch to the highlighted window. Four-finger gestures are left alone
// so macOS can keep using them to switch desktops.
//
// Lives in the menu bar. Opening the app again (from Applications, Spotlight
// or Launchpad) shows the settings window, which appears in the Dock while
// it's open.
//
// Build with ./build.sh (needs Xcode Command Line Tools: xcode-select --install)

import Cocoa
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var enabledMenuItem: NSMenuItem!
    private let switcher = SwitcherPanel()
    private var selection = 0
    private var multitouch: Multitouch?

    private let setupStatus = SetupStatus()
    private let helpModel = HelpModel()
    private var settingsWindow: NSWindow?
    private var helpWindow: NSWindow?
    private var previewHide: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setUpMainMenu()
        setUpStatusItem()

        // Ask macOS for both permissions up front; this also adds the app to
        // each list in System Settings so the user only has to flip a switch.
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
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

        if !AppSettings.hasCompletedSetup {
            showSettings()
            showHelp(setupStatus.firstUnfinishedPage)
        } else if CommandLine.arguments.contains("--show-settings") {
            showSettings()
        }
    }

    /// Opening the app while it's already running shows the settings window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    // MARK: Switching

    private func handle(_ gesture: SwitcherGesture) {
        switch gesture {
        case .began(let steps):
            previewHide?.cancel()
            guard AppSettings.enabled else { return }
            let windows = WindowList.onCurrentSpace()
            guard !windows.isEmpty else { return }
            selection = index(for: steps, count: windows.count)
            switcher.show(windows, selected: selection)
        case .moved(let steps):
            guard switcher.isVisible, !switcher.windows.isEmpty else { return }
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
        let s = AppSettings.reversed ? -steps : steps
        return (s % count + count) % count
    }

    /// Shows the switcher for a moment so the thumbnail size can be judged.
    /// Called repeatedly while the size slider moves.
    private func previewSwitcher() {
        let firstShow = !switcher.isVisible
        let windows = firstShow ? WindowList.onCurrentSpace() : switcher.windows
        guard !windows.isEmpty else { return }
        switcher.show(windows, selected: min(1, windows.count - 1), captureThumbnails: firstShow)

        previewHide?.cancel()
        let hide = DispatchWorkItem { [weak self] in self?.switcher.hide() }
        previewHide = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: hide)
    }

    // MARK: Windows

    @objc func showSettings() {
        if settingsWindow == nil {
            let actions = SettingsActions(
                showHelp: { [weak self] page in self?.showHelp(page) },
                preview: { [weak self] in self?.previewSwitcher() },
                relaunch: { [weak self] in self?.relaunch() })
            let window = NSWindow(contentViewController: NSHostingController(
                rootView: SettingsView(status: setupStatus, actions: actions, loginItem: LoginItem())))
            window.title = "Trackpad Switcher Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        present(settingsWindow!)
    }

    @objc func showSetupGuide() { showHelp(setupStatus.firstUnfinishedPage) }

    func showHelp(_ page: HelpPage) {
        helpModel.page = page
        if helpWindow == nil {
            let view = HelpView(model: helpModel, status: setupStatus,
                                relaunch: { [weak self] in self?.relaunch() },
                                close: { [weak self] in self?.helpWindow?.performClose(nil) })
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Trackpad Switcher Setup Guide"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            helpWindow = window
        }
        present(helpWindow!)
    }

    /// While a window is open the app shows in the Dock and app switcher like
    /// a normal app; it goes back to menu-bar-only once they're all closed.
    private func present(_ window: NSWindow) {
        setupStatus.startWatching()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        let othersOpen = [settingsWindow, helpWindow].contains { $0 != nil && $0 !== closing && $0!.isVisible }
        guard !othersOpen else { return }
        AppSettings.hasCompletedSetup = true
        setupStatus.stopWatching()
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }

    /// Screen Recording permission only takes effect after a restart.
    private func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\" --args --show-settings", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }

    // MARK: Menus

    private func setUpMainMenu() {
        let mainMenu = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Trackpad Switcher",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Trackpad Switcher", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Trackpad Switcher", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        mainMenu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        mainMenu.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windowMenu

        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(withTitle: "Setup Guide", action: #selector(showSetupGuide), keyEquivalent: "?").target = self
        mainMenu.addItem(withTitle: "Help", action: nil, keyEquivalent: "").submenu = helpMenu

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
        NSApp.helpMenu = helpMenu
    }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "Trackpad Switcher")
            image?.isTemplate = true
            button.image = image
        }

        let menu = NSMenu()
        menu.delegate = self
        enabledMenuItem = NSMenuItem(title: "Three-Finger Window Switcher", action: #selector(toggleEnabled), keyEquivalent: "")
        menu.addItem(enabledMenuItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Setup Guide…", action: #selector(showSetupGuide), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Rescan Trackpads", action: #selector(rescan), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
        statusItem.menu = menu
    }

    /// The switch can also be flipped in the settings window, so refresh
    /// its tick each time the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        enabledMenuItem.state = AppSettings.enabled ? .on : .off
    }

    @objc private func toggleEnabled() { AppSettings.enabled.toggle() }

    @objc private func rescan() { multitouch?.start() }
}

// MARK: - Entry point

// build.sh calls this to produce the icon before the app is bundled.
if let i = CommandLine.arguments.firstIndex(of: "--render-icon"), i + 1 < CommandLine.arguments.count {
    exit(AppIcon.writePNG(to: CommandLine.arguments[i + 1]) ? 0 : 1)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only until a window opens
app.run()
