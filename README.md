<p align="center"><img src="docs/icon.png" width="128" alt="Trackpad Switcher icon"></p>

<h1 align="center">Trackpad Switcher</h1>

<p align="center">A Windows-style window switcher for your Mac's trackpad.</p>

Swipe sideways with **three fingers** and a switcher appears with thumbnails of
the windows on your current desktop, most recently used first. Keep sliding to
move the highlight, then lift your fingers to jump to that window.
**Four-finger** swipes still switch desktops.

It lives in the menu bar. Open the app from your Applications folder at any
time to adjust it.

<p align="center"><img src="docs/settings.png" width="420" alt="Settings window with sliders for swipe sensitivity and thumbnail size"></p>

## Features

- Thumbnails of every open window on the current desktop, most recent first
- Optional: include minimized windows and windows of hidden apps (restored when picked)
- Slide to move through them; lift to switch; wraps around at either end
- Adjustable swipe sensitivity and thumbnail size, with a live preview
- Built-in, illustrated setup guide for every macOS setting it needs, with
  live ticks as each one is done
- Optional launch at login
- Works with the built-in trackpad and Magic Trackpad

## Requirements

- macOS 14 (Sonoma) or later, on an Apple Silicon or Intel Mac
- Apple's free Command Line Tools, to build it (see below)

## Install

The app isn't distributed as a download, because apps from unidentified
developers trigger macOS security warnings. Building it yourself takes about a
minute and avoids them.

1. **Install the Command Line Tools** (skip if you already have Xcode or
   have done this before). Open **Terminal** and run:

   ```sh
   xcode-select --install
   ```

   Click **Install** in the window that appears and wait for it to finish.

2. **Download and build** the app. In Terminal:

   ```sh
   git clone https://github.com/westonf38/TrackpadSwitcher.git
   cd TrackpadSwitcher
   ./build.sh
   ```

3. **Install and open it:**

   ```sh
   mv TrackpadSwitcher.app /Applications/
   open /Applications/TrackpadSwitcher.app
   ```

4. **Follow the setup guide** that opens. It walks you through each setting,
   with a picture of exactly what to click:

<p align="center"><img src="docs/setup-guide.png" width="700" alt="Setup guide page showing how to move desktop switching to four fingers"></p>

### What the setup guide covers

| Setting | Why |
| --- | --- |
| **Trackpad → More Gestures → Swipe between full-screen applications** set to *four fingers* | Frees three-finger swipes for the switcher; four fingers switch desktops instead |
| **Three-finger drag** off (Accessibility → Pointer Control → Trackpad Options) | Otherwise macOS treats three fingers as dragging |
| **Privacy & Security → Accessibility** access | Lets the app bring the chosen window to the front |
| **Privacy & Security → Screen & System Audio Recording** access (optional) | Needed for thumbnails and window titles; without it you see app icons |

You can reopen the guide any time with the **?** button in the settings
window, or from the menu bar icon → **Setup Guide…**.

## Using it

- **Swipe sideways with three fingers** to open the switcher.
- **Keep sliding** to move the highlight.
- **Lift your fingers** to switch to the highlighted window.
- **To cancel**, slide back to the first thumbnail (your current window), or
  put down a fourth finger.

To change swipe sensitivity or thumbnail size, open the app again from
Applications, or click the menu bar icon → **Settings…**.

## Updating

```sh
cd TrackpadSwitcher
git pull
./build.sh
pkill -x TrackpadSwitcher; rm -rf /Applications/TrackpadSwitcher.app
mv TrackpadSwitcher.app /Applications/ && open /Applications/TrackpadSwitcher.app
```

After an update macOS forgets the permissions, because each build has a new
code signature. If switching stops working, open **Privacy & Security →
Accessibility** (and **Screen & System Audio Recording**), select
TrackpadSwitcher, click **−** to remove it, then add it again with **+**.

## Troubleshooting

- **Nothing happens when I swipe.** Open the settings window and check the
  **Setup** section: everything should have a green tick. Also try the menu bar
  icon → **Rescan Trackpads**, e.g. after connecting a Magic Trackpad.
- **The switcher appears, but lifting my fingers doesn't switch windows.**
  Accessibility access is missing or stale; see *Updating* above.
- **I see app icons instead of thumbnails.** Allow Screen Recording, then use
  **Quit & Reopen** in the settings window.
- **Swipes also switch desktops.** Set *Swipe between full-screen
  applications* to four fingers (step 1 of the setup guide).

## How it works

macOS has no public API for reading raw trackpad touches from a background
app, so Trackpad Switcher listens through Apple's private
`MultitouchSupport` framework, the same approach used by BetterTouchTool and
Jitouch. It only listens and never blocks or changes the touches macOS sees.
Because the framework is private, a future macOS update could break gesture
detection.

| File | Contents |
| --- | --- |
| `Gestures.swift` | Trackpad input and three-finger swipe detection |
| `Switcher.swift` | Window list, thumbnail capture (ScreenCaptureKit) and the switcher overlay |
| `Settings.swift` | Stored settings, live setup checks and the settings window (SwiftUI) |
| `Help.swift` | The illustrated setup guide |
| `AppIcon.swift` | Draws the app icon at build time |
| `main.swift` | App startup, menus and windows |
| `build.sh` | Builds a universal app bundle with just the Command Line Tools |

## License

[MIT](LICENSE) © 2026 Weston Frame
