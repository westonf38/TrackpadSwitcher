// User settings, live checks of the macOS setup the switcher depends on,
// and the settings window.

import SwiftUI
import ApplicationServices
import ServiceManagement

// MARK: - Stored settings

/// Stored in UserDefaults. The settings window binds to the same keys with
/// @AppStorage, so changes apply to the very next swipe.
enum AppSettings {
    enum Key {
        static let enabled = "enabled"
        static let reversed = "reversed"
        static let stepWidth = "stepWidth"
        static let thumbnailWidth = "thumbnailWidth"
        static let includeMinimized = "includeMinimized"
        static let hasCompletedSetup = "hasCompletedSetup"
    }

    /// Finger travel per window, as a fraction of trackpad width.
    /// Smaller = more sensitive.
    static let stepWidthRange = 0.03...0.12
    static let defaultStepWidth = 0.06

    static let thumbnailWidthRange = 120.0...360.0
    static let defaultThumbnailWidth = 220.0
    static let thumbnailAspect = 140.0 / 220.0

    private static var defaults: UserDefaults { .standard }

    static var enabled: Bool {
        get { defaults.object(forKey: Key.enabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enabled) }
    }

    /// false: sliding right moves the highlight right.
    static var reversed: Bool { defaults.bool(forKey: Key.reversed) }

    /// Safe to read from the trackpad callback thread.
    static var stepWidth: Float {
        Float(defaults.object(forKey: Key.stepWidth) as? Double ?? defaultStepWidth)
    }

    /// Also list minimized windows and windows of hidden apps.
    static var includeMinimized: Bool { defaults.bool(forKey: Key.includeMinimized) }

    static var thumbnailSize: NSSize {
        let width = defaults.object(forKey: Key.thumbnailWidth) as? Double ?? defaultThumbnailWidth
        return NSSize(width: width, height: width * thumbnailAspect)
    }

    static var hasCompletedSetup: Bool {
        get { defaults.bool(forKey: Key.hasCompletedSetup) }
        set { defaults.set(newValue, forKey: Key.hasCompletedSetup) }
    }
}

// MARK: - System Settings

enum SystemSettingsPane {
    case trackpad, accessibilityPrivacy, screenRecording, pointerControl

    func open() {
        let path: String
        switch self {
        case .trackpad: path = "com.apple.Trackpad-Settings.extension"
        case .accessibilityPrivacy: path = "com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"
        case .screenRecording: path = "com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture"
        case .pointerControl: path = "com.apple.Accessibility-Settings.extension?PointerControl"
        }
        if let url = URL(string: "x-apple.systempreferences:\(path)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Watches the macOS settings the switcher depends on, re-checking every
/// second while a settings or help window is open so ticks appear as soon as
/// the user flips a switch in System Settings.
final class SetupStatus: ObservableObject {
    /// macOS isn't using three-finger left/right swipes for desktops.
    @Published private(set) var threeFingerSwipeFree = false
    @Published private(set) var threeFingerDragOff = false
    @Published private(set) var accessibility = false
    @Published private(set) var screenRecording = false

    private var timer: Timer?

    var requiredDone: Bool { threeFingerSwipeFree && threeFingerDragOff && accessibility }
    var allDone: Bool { requiredDone && screenRecording }

    init() { refresh() }

    func startWatching() {
        refresh()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let swipeFree = !trackpadSetting("TrackpadThreeFingerHorizSwipeGesture", equals: 2)
        let dragOff = !trackpadSetting("TrackpadThreeFingerDrag", equals: 1)
        let ax = AXIsProcessTrusted()
        // macOS only reports a new Screen Recording grant after a relaunch.
        let sr = CGPreflightScreenCaptureAccess()
        if swipeFree != threeFingerSwipeFree { threeFingerSwipeFree = swipeFree }
        if dragOff != threeFingerDragOff { threeFingerDragOff = dragOff }
        if ax != accessibility { accessibility = ax }
        if sr != screenRecording { screenRecording = sr }
    }

    /// Built-in and Bluetooth trackpads keep separate copies of each setting;
    /// true if either has `key` set to `value`.
    private func trackpadSetting(_ key: String, equals value: Int) -> Bool {
        ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"].contains { domain in
            CFPreferencesAppSynchronize(domain as CFString)
            return (CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? Int) == value
        }
    }
}

// MARK: - Settings window

struct SettingsActions {
    var showHelp: (HelpPage) -> Void
    var preview: () -> Void
    var relaunch: () -> Void
}

struct SettingsView: View {
    @ObservedObject var status: SetupStatus
    let actions: SettingsActions

    @AppStorage(AppSettings.Key.enabled) private var enabled = true
    @AppStorage(AppSettings.Key.reversed) private var reversed = false
    @AppStorage(AppSettings.Key.stepWidth) private var stepWidth = AppSettings.defaultStepWidth
    @AppStorage(AppSettings.Key.thumbnailWidth) private var thumbnailWidth = AppSettings.defaultThumbnailWidth
    @AppStorage(AppSettings.Key.includeMinimized) private var includeMinimized = false
    @ObservedObject var loginItem: LoginItem

    /// 0 (least sensitive) ... 1 (most sensitive), mapped onto stepWidth.
    private var sensitivity: Binding<Double> {
        let range = AppSettings.stepWidthRange
        return Binding(
            get: { (range.upperBound - stepWidth) / (range.upperBound - range.lowerBound) },
            set: { stepWidth = range.upperBound - $0 * (range.upperBound - range.lowerBound) })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Form {
                Section {
                    Toggle("Three-finger window switcher", isOn: $enabled)
                    Toggle("Launch at login", isOn: Binding(get: { loginItem.enabled }, set: { loginItem.set($0) }))
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Swipe sensitivity")
                        Slider(value: sensitivity, in: 0...1) {
                            EmptyView()
                        } minimumValueLabel: {
                            Text("Low")
                        } maximumValueLabel: {
                            Text("High")
                        }
                        Text("Slide about \(Int((stepWidth * 100).rounded()))% of the trackpad's width to move to the next window.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Toggle("Reverse swipe direction", isOn: $reversed)
                } header: {
                    Text("Swipe")
                }

                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Include minimized and hidden windows", isOn: $includeMinimized)
                        Text("Also lists windows you've minimized to the Dock and windows of hidden apps, after the visible ones. Picking one restores it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Windows")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Thumbnail size")
                        Slider(value: $thumbnailWidth, in: AppSettings.thumbnailWidthRange, step: 10) {
                            EmptyView()
                        } minimumValueLabel: {
                            Image(systemName: "photo").imageScale(.small)
                        } maximumValueLabel: {
                            Image(systemName: "photo").imageScale(.large)
                        }
                        .onChange(of: thumbnailWidth) { _, _ in actions.preview() }
                        Text("\(Int(thumbnailWidth)) × \(Int(thumbnailWidth * AppSettings.thumbnailAspect)) points. Thumbnails shrink automatically if they don't all fit on screen.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Spacer()
                        Button("Preview Switcher") { actions.preview() }
                    }
                } header: {
                    Text("Thumbnails")
                }

                Section {
                    StatusRow(ok: status.threeFingerSwipeFree,
                              title: "Four-finger swipe switches desktops",
                              detail: "macOS is using three-finger swipes, so they'd switch desktops too.",
                              page: .trackpadGesture, actions: actions)
                    StatusRow(ok: status.threeFingerDragOff,
                              title: "Three-finger drag is off",
                              detail: "Three-finger drag stops the switcher from seeing swipes.",
                              page: .threeFingerDrag, actions: actions)
                    StatusRow(ok: status.accessibility,
                              title: "Accessibility access",
                              detail: "Needed to bring the chosen window to the front.",
                              page: .accessibility, actions: actions)
                    StatusRow(ok: status.screenRecording,
                              title: "Screen Recording access",
                              detail: "Optional. Needed for thumbnails and window titles. Quit & Reopen after allowing it.",
                              page: .screenRecording, actions: actions,
                              extra: AnyView(Button("Quit & Reopen") { actions.relaunch() }))
                } header: {
                    Text("Setup")
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 500, height: 760)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text("Trackpad Switcher").font(.title2.weight(.semibold))
                Label(status.requiredDone ? "Ready. Swipe with three fingers to switch windows."
                                          : "A few macOS settings still need changing.",
                      systemImage: status.requiredDone ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(status.requiredDone ? .green : .orange)
            }
            Spacer()
            HelpLink { actions.showHelp(status.firstUnfinishedPage) }
                .help("Setup guide")
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 4)
    }

}

/// The "Launch at login" switch. (Plain SwiftUI @State needs a compiler
/// plugin that only ships with full Xcode, so this keeps build.sh working
/// with just the Command Line Tools.)
final class LoginItem: ObservableObject {
    @Published private(set) var enabled = SMAppService.mainApp.status == .enabled

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSAlert(error: error).runModal()
        }
        enabled = SMAppService.mainApp.status == .enabled
    }
}

private struct StatusRow: View {
    let ok: Bool
    let title: String
    let detail: String
    let page: HelpPage
    let actions: SettingsActions
    var extra: AnyView? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !ok {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !ok {
                if let extra { extra }
                Button("Show Me") { actions.showHelp(page) }
            }
        }
    }
}

extension SetupStatus {
    var firstUnfinishedPage: HelpPage {
        if !threeFingerSwipeFree { return .trackpadGesture }
        if !threeFingerDragOff { return .threeFingerDrag }
        if !accessibility { return .accessibility }
        if !screenRecording { return .screenRecording }
        return .usage
    }
}
