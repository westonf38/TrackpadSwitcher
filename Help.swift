// The setup guide: one page per macOS setting the switcher needs, each with
// numbered steps that match red numbered callouts on an illustration of the
// relevant System Settings screen.

import SwiftUI

enum HelpPage: Int, CaseIterable, Identifiable {
    case trackpadGesture, threeFingerDrag, accessibility, screenRecording, usage

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .trackpadGesture: "Move desktop switching to four fingers"
        case .threeFingerDrag: "Make sure three-finger drag is off"
        case .accessibility: "Allow Accessibility access"
        case .screenRecording: "Allow Screen Recording for thumbnails"
        case .usage: "Using the switcher"
        }
    }

    var sidebarTitle: String {
        switch self {
        case .trackpadGesture: "Trackpad gesture"
        case .threeFingerDrag: "Three-finger drag"
        case .accessibility: "Accessibility"
        case .screenRecording: "Screen Recording"
        case .usage: "How to use it"
        }
    }
}

final class HelpModel: ObservableObject {
    @Published var page: HelpPage = .trackpadGesture
}

struct HelpView: View {
    @ObservedObject var model: HelpModel
    @ObservedObject var status: SetupStatus
    let relaunch: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar
                Divider()
                ScrollView {
                    page(model.page)
                        .padding(28)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(model.page)   // start each page scrolled to the top
            }
            Divider()
            HStack {
                Button("Back") { move(-1) }
                    .disabled(model.page == HelpPage.allCases.first)
                Spacer()
                if model.page == HelpPage.allCases.last {
                    Button("Done") { close() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Next") { move(1) }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(12)
        }
        .frame(width: 920, height: 700)
    }

    private func move(_ delta: Int) {
        if let next = HelpPage(rawValue: model.page.rawValue + delta) { model.page = next }
    }

    private func isDone(_ page: HelpPage) -> Bool? {
        switch page {
        case .trackpadGesture: status.threeFingerSwipeFree
        case .threeFingerDrag: status.threeFingerDragOff
        case .accessibility: status.accessibility
        case .screenRecording: status.screenRecording
        case .usage: nil
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Setup Guide")
                .font(.headline)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            ForEach(HelpPage.allCases) { page in
                Button { model.page = page } label: {
                    HStack(spacing: 10) {
                        StepBadge(number: page.rawValue + 1, done: isDone(page) == true)
                        Text(page.sidebarTitle)
                        Spacer()
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .fill(model.page == page ? Color.accentColor.opacity(0.18) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(16)
        .frame(width: 220)
        .background(Color.primary.opacity(0.03))
    }

    // MARK: Pages

    @ViewBuilder
    private func page(_ page: HelpPage) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text(page.title).font(.title.weight(.semibold))
                Spacer()
                if let done = isDone(page) {
                    Label(done ? "Done" : "To do", systemImage: done ? "checkmark.circle.fill" : "circle.dashed")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(done ? .green : .orange)
                }
            }
            switch page {
            case .trackpadGesture: trackpadGesturePage
            case .threeFingerDrag: threeFingerDragPage
            case .accessibility: accessibilityPage
            case .screenRecording: screenRecordingPage
            case .usage: usagePage
            }
        }
    }

    private var trackpadGesturePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            Intro("macOS uses three-finger left and right swipes to switch desktops. Move that to four fingers so three-finger swipes are free for the switcher. Four-finger swipes will then switch desktops.")
            Steps([
                "Open **System Settings** and click **Trackpad** in the sidebar.",
                "Click the **More Gestures** tab.",
                "Next to **Swipe between full-screen applications**, choose **Swipe Left or Right with Four Fingers**.",
            ])
            Illustration { TrackpadGestureMock() }
            Button("Open Trackpad Settings") { SystemSettingsPane.trackpad.open() }
                .controlSize(.large)
        }
    }

    private var threeFingerDragPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            if status.threeFingerDragOff {
                Intro("Three-finger drag is already off on this Mac, so there's nothing to do here. If you turn it on later, the switcher will stop responding, because macOS treats three fingers on the trackpad as dragging.")
            } else {
                Intro("Three-finger drag is on. While it is, macOS treats three fingers on the trackpad as dragging, and the switcher never sees your swipe.")
            }
            Steps([
                "Open **System Settings**, click **Accessibility** in the sidebar, then click **Pointer Control**.",
                "Click the **Trackpad Options…** button.",
                "Set **Dragging style** to **Without Drag Lock**, or turn off **Use trackpad for dragging**. Anything except **Three Finger Drag** works.",
            ])
            Illustration { ThreeFingerDragMock() }
            Button("Open Pointer Control Settings") { SystemSettingsPane.pointerControl.open() }
                .controlSize(.large)
        }
    }

    private var accessibilityPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            Intro("This lets Trackpad Switcher bring the window you pick to the front.")
            Steps([
                "Open **System Settings**, click **Privacy & Security** in the sidebar, then click **Accessibility** on the right.",
                "Turn on the switch next to **TrackpadSwitcher**. Enter your password if asked.",
                "If TrackpadSwitcher isn't in the list, click **+**, choose **Applications → TrackpadSwitcher**, and click **Open**.",
            ])
            Illustration { PrivacyListMock(title: "Accessibility",
                                           description: "Allow the applications below to control your computer.") }
            Tip("Look under **Privacy & Security**. The **Accessibility** item near the top of the sidebar is a different page, for vision and hearing features.")
            Tip("Switch already on but windows don't switch? That happens after the app is updated. Select TrackpadSwitcher, click **−** to remove it, then add it again with **+**.")
            Button("Open Accessibility Settings") { SystemSettingsPane.accessibilityPrivacy.open() }
                .controlSize(.large)
        }
    }

    private var screenRecordingPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            Intro("Optional, but this is what gives the switcher live window thumbnails and titles. Without it you'll see app icons and names instead.")
            Steps([
                "Open **System Settings**, click **Privacy & Security** in the sidebar, then click **Screen & System Audio Recording** on the right.",
                "Turn on the switch next to **TrackpadSwitcher**. If it isn't in the list, click **+** and add it from **Applications**.",
                "Click **Quit & Reopen** below. macOS only applies this permission after the app restarts.",
            ])
            Illustration { PrivacyListMock(title: "Screen & System Audio Recording",
                                           description: "Allow the applications below to record the content of your screen and audio.") }
            Tip("macOS may occasionally ask whether TrackpadSwitcher can keep recording your screen. Choose **Allow** to keep thumbnails.")
            HStack {
                Button("Open Screen Recording Settings") { SystemSettingsPane.screenRecording.open() }
                Button("Quit & Reopen") { relaunch() }
            }
            .controlSize(.large)
        }
    }

    private var usagePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            Illustration { GestureIllustration() }
            Steps([
                "**Swipe sideways with three fingers** to open the switcher. It shows the windows on the current desktop, most recently used first. To include minimized windows too, turn on \"Include minimized and hidden windows\" in Settings.",
                "**Keep sliding** to move the highlight. It wraps around at either end.",
                "**Lift your fingers** to switch to the highlighted window.",
                "**To cancel**, slide back to the first thumbnail (your current window) before lifting, or put down a fourth finger.",
            ], numbered: false)
            Tip("Four-finger swipes still switch desktops.")
            Tip("To change swipe sensitivity or thumbnail size, click the Trackpad Switcher icon in the menu bar and choose **Settings…**, or open the app from your Applications folder.")
        }
    }
}

// MARK: - Page building blocks

private struct Intro: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(.init(text)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct Steps: View {
    let steps: [String]
    var numbered = true
    init(_ steps: [String], numbered: Bool = true) {
        self.steps = steps
        self.numbered = numbered
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if numbered {
                        CalloutBadge(number: i + 1)
                    } else {
                        Image(systemName: "hand.point.right.fill").foregroundStyle(Color.accentColor)
                    }
                    Text(.init(step)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct Tip: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "lightbulb.fill").foregroundStyle(.yellow)
            Text(.init(text)).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.yellow.opacity(0.1)))
    }
}

private struct Illustration<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        content()
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
    }
}

private struct StepBadge: View {
    let number: Int
    let done: Bool
    var body: some View {
        ZStack {
            Circle().fill(done ? Color.green : Color.primary.opacity(0.12))
            if done {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            } else {
                Text("\(number)").font(.system(size: 11, weight: .semibold))
            }
        }
        .frame(width: 22, height: 22)
    }
}

/// Red numbered marker used both in the step lists and on illustrations.
struct CalloutBadge: View {
    let number: Int
    var body: some View {
        Text("\(number)")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(Circle().fill(Color.red))
    }
}

/// Outlines a control in red and tags it with its step number.
private struct Callout: ViewModifier {
    let number: Int?
    @ViewBuilder
    func body(content: Content) -> some View {
        if let number {
            content
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(Color.red, lineWidth: 2.5).padding(-3) }
                .overlay(alignment: .topLeading) { CalloutBadge(number: number).offset(x: -11, y: -11) }
        } else {
            content
        }
    }
}

private extension View {
    func callout(_ number: Int?) -> some View { modifier(Callout(number: number)) }
}

// MARK: - System Settings illustrations

private enum MockSidebarItem: CaseIterable, Identifiable {
    case general, appearance, accessibility, privacy, desktopDock, displays, keyboard, trackpad
    var id: Self { self }

    var name: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .accessibility: "Accessibility"
        case .privacy: "Privacy & Security"
        case .desktopDock: "Desktop & Dock"
        case .displays: "Displays"
        case .keyboard: "Keyboard"
        case .trackpad: "Trackpad"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .appearance: "circle.lefthalf.filled"
        case .accessibility: "accessibility"
        case .privacy: "hand.raised.fill"
        case .desktopDock: "dock.rectangle"
        case .displays: "sun.max.fill"
        case .keyboard: "keyboard.fill"
        case .trackpad: "hand.point.up.left.fill"
        }
    }

    var color: Color {
        switch self {
        case .general, .keyboard, .trackpad: .gray
        case .appearance, .desktopDock: .black
        case .accessibility, .privacy, .displays: .blue
        }
    }
}

/// A simplified System Settings window: sidebar on the left, a page on the right.
private struct MockSystemSettings<Content: View>: View {
    let selected: MockSidebarItem
    var sidebarCallout: Int? = nil
    let title: String
    var showsBack = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 10, height: 10) }
                }
                .padding(.bottom, 10)
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                    Text("Search")
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                .padding(.bottom, 8)
                ForEach(MockSidebarItem.allCases) { item in
                    let isSelected = item == selected
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(item.color)
                            .frame(width: 18, height: 18)
                            .overlay(Image(systemName: item.symbol)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white))
                        Text(item.name)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .foregroundStyle(isSelected ? .white : .primary)
                    .background(RoundedRectangle(cornerRadius: 6).fill(isSelected ? Color.accentColor : .clear))
                    .callout(isSelected ? sidebarCallout : nil)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(width: 180)
            .background(Color.primary.opacity(0.04))

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    if showsBack { Image(systemName: "chevron.left").foregroundStyle(.secondary) }
                    Text(title).font(.system(size: 13, weight: .semibold))
                }
                content()
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11.5))
        .frame(width: 600, height: 330)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.15)))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

private struct MockGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(spacing: 0) { content() }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08)))
    }
}

private struct MockRow<Trailing: View>: View {
    let label: String
    var icon: NSImage? = nil
    @ViewBuilder let trailing: () -> Trailing
    var body: some View {
        HStack(spacing: 8) {
            if let icon { Image(nsImage: icon).resizable().frame(width: 18, height: 18) }
            Text(label)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }
}

private struct MockToggle: View {
    let on: Bool
    var body: some View {
        Capsule()
            .fill(on ? Color.accentColor : Color.primary.opacity(0.2))
            .frame(width: 26, height: 15)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white).padding(1.5).shadow(radius: 0.5)
            }
    }
}

private struct MockPopup: View {
    let text: String
    var body: some View {
        HStack(spacing: 4) {
            Text(text).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
        }
        .fixedSize()
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
    }
}

private struct MockButton: View {
    let text: String
    var body: some View {
        Text(text)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
    }
}

private struct TrackpadGestureMock: View {
    var body: some View {
        MockSystemSettings(selected: .trackpad, sidebarCallout: 1, title: "Trackpad") {
            HStack(spacing: 0) {
                ForEach(["Point & Click", "Scroll & Zoom", "More Gestures"], id: \.self) { tab in
                    let isSelected = tab == "More Gestures"
                    Text(tab)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(isSelected ? Color.primary.opacity(0.14) : .clear))
                        .callout(isSelected ? 2 : nil)
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)

            MockGroup {
                MockRow(label: "Swipe between pages") { MockPopup(text: "Scroll Left or Right with Two Fingers") }
                Divider()
                MockRow(label: "Swipe between full-screen applications") {
                    MockPopup(text: "Swipe Left or Right with Four Fingers").callout(3)
                }
                Divider()
                MockRow(label: "Notification Center") { MockToggle(on: true) }
                Divider()
                MockRow(label: "Mission Control") { MockPopup(text: "Swipe Up with Four Fingers") }
            }
        }
    }
}

private struct ThreeFingerDragMock: View {
    var body: some View {
        MockSystemSettings(selected: .accessibility, sidebarCallout: 1, title: "Pointer Control", showsBack: true) {
            ZStack(alignment: .top) {
                MockGroup {
                    MockRow(label: "Double-click speed") { Capsule().fill(Color.primary.opacity(0.15)).frame(width: 110, height: 4) }
                    Divider()
                    MockRow(label: "Spring-loading") { MockToggle(on: true) }
                    Divider()
                    MockRow(label: "Trackpad") { MockButton(text: "Trackpad Options…").callout(2) }
                }
                // The sheet Trackpad Options… opens.
                VStack(alignment: .leading, spacing: 0) {
                    MockRow(label: "Use trackpad for dragging") { MockToggle(on: true) }
                    Divider()
                    MockRow(label: "Dragging style") { MockPopup(text: "Without Drag Lock").callout(3) }
                    HStack { Spacer(); MockButton(text: "OK") }.padding(8)
                }
                .frame(width: 330)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.15)))
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                .offset(y: 118)
            }
        }
    }
}

private struct PrivacyListMock: View {
    let title: String
    let description: String

    private var terminalIcon: NSImage {
        NSWorkspace.shared.icon(forFile: "/System/Applications/Utilities/Terminal.app")
    }

    var body: some View {
        MockSystemSettings(selected: .privacy, sidebarCallout: 1, title: title, showsBack: true) {
            Text(description).foregroundStyle(.secondary)
            MockGroup {
                MockRow(label: "Terminal", icon: terminalIcon) { MockToggle(on: false) }
                Divider()
                MockRow(label: "TrackpadSwitcher", icon: NSApp.applicationIconImage) { MockToggle(on: true).callout(2) }
                Divider()
                HStack(spacing: 14) {
                    Image(systemName: "plus").padding(3).callout(3)
                    Image(systemName: "minus")
                    Spacer()
                }
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            }
        }
    }
}

private struct GestureIllustration: View {
    var body: some View {
        HStack(spacing: 32) {
            ZStack {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.primary.opacity(0.07))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.primary.opacity(0.15)))
                    .frame(width: 220, height: 150)
                HStack(spacing: 14) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle().fill(Color.accentColor.opacity(0.85)).frame(width: 26, height: 26)
                    }
                }
                .offset(y: -10)
                Image(systemName: "arrow.left.and.right")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .offset(y: 36)
            }
            Image(systemName: "arrow.right").font(.title).foregroundStyle(.tertiary)
            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.white.opacity(0.28))
                        .frame(width: 60, height: 40)
                        .padding(4)
                        .overlay(RoundedRectangle(cornerRadius: 7)
                            .stroke(i == 1 ? Color.accentColor : .clear, lineWidth: 2.5))
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.75)))
        }
    }
}
