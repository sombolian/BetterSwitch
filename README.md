<p align="center"><img src="Assets/AppIcon.png" width="112" alt="BetterSwitch icon"></p>
<h1 align="center">BetterSwitch</h1>
<p align="center"><b>Windows-style Alt+Tab for the Mac, on ⌘Tab.</b><br>Switch between windows, not just apps. Every window has its own picture.</p>
<p align="center"><a href="https://github.com/sombolian/BetterSwitch/releases/latest"><img src="docs/images/download.svg" height="44" alt="Download BetterSwitch for Mac"></a></p>
<p align="center"><sub>Free and open source · macOS 14 or later · Apple silicon</sub></p>

![Animation: Command and Tab open the switcher with pictures of six windows, Tab steps through them, and letting go brings the chosen window forward](docs/images/switch.gif)

Tap **⌘Tab** to go back to the last window. Hold **⌘** to see them all, press **Tab** until the right one is outlined, and let go.

- **Every window by itself.** Three browser windows are three pictures, not one icon.
- **Nothing gets lost.** Minimized windows and windows on other Spaces are there too, in the order you last used them.
- **Keyboard or mouse.** Use the arrow keys, or point and click.
- **Tidy up on the way.** Close, minimize, hide or quit [without leaving the switcher](#close-and-minimize-windows-from-the-switcher).
- **⌘Tab by default,** or ⌥Tab, where Alt is on a Windows keyboard. **⌘&#96;** shows only the windows of the app you’re in.

## Close and minimize windows from the switcher

Keep holding **⌘** and press a letter. The window goes, the others move up, and you carry on.

![Animation: in the open switcher one window is closed with W, one is minimized with M and one app is quit with Q](docs/images/tidy.gif)

| While you hold ⌘ | |
| --- | --- |
| **Tab**, **⇧Tab** | Next, previous |
| **← → ↑ ↓** | Move around |
| **W** | Close the window |
| **M** | Minimize it, or bring it back |
| **H** | Hide the app, or show it again |
| **Q**, or the power button | Quit the app |
| **Esc** | Never mind |

## Many windows at once

The pictures get smaller so that more of them fit. Minimized windows are dimmed. When even the smallest size isn’t enough, the list scrolls.

![Thirty windows in the switcher at once](docs/images/many.png)

## Install

**With one line in Terminal.** It downloads the latest release, puts it in Applications and opens it. [The script](install.sh) is short, so you can read it first.

```sh
curl -fsSL https://raw.githubusercontent.com/sombolian/BetterSwitch/main/install.sh | bash
```

**By hand.**

1. Download **BetterSwitch.zip** from the [latest release](https://github.com/sombolian/BetterSwitch/releases/latest), unzip it and drag **BetterSwitch** to Applications.
2. Open it. macOS says **“BetterSwitch” Not Opened**. Click **Done**.
3. Open **System Settings › Privacy & Security**, scroll down to the line about BetterSwitch and click **Open Anyway**. Enter your password and open it. The button is there for about an hour after step 2.

You only do this once per version. macOS asks because the app isn’t notarized: that takes a paid Apple developer account, so Apple hasn’t checked this download. If you’d rather not trust it, [build it yourself](#build-from-source). The Terminal line skips the question, because macOS only asks about files that came through a browser or a similar app.

If you use AltTab or another switcher, quit it first. Two apps can’t share ⌘Tab.

## Permissions

| Permission | What for |
| --- | --- |
| Accessibility | Answering ⌘Tab and bringing windows forward |
| Screen Recording | The pictures of your windows |

After an update macOS wants both of them again, because BetterSwitch has no paid Apple certificate. Click **Allow** in the app and it starts over by itself.

<details>
<summary><b>macOS 27.3 or later: where Accessibility went</b></summary>
<br>

macOS 27.3 calls this permission **System & App Protection Override**, and you add the app there yourself. **Allow** in BetterSwitch opens the page and shows these steps:

1. Under **System Settings › Privacy & Security**, open **System & App Protection Override** and click **+**.
2. Choose BetterSwitch. Not listed? Click **Choose App** and pick it in Applications.
3. Click **Override System Protections**. *Choose Apps* covers just a few, and ⌘Tab needs them all.
4. Confirm the warnings every app gets, then enter your password.

Apps you allowed before updating keep their access. On macOS 27.0 to 27.2 the page is called *Device Control and Data Access*. BetterSwitch was tested on macOS 27.2; the steps for 27.3 come from Apple and from other developers.
</details>

## Privacy

Nothing leaves your Mac. BetterSwitch makes no network connections. The pictures stay in memory and are dropped ten minutes after you last switched. It takes over its shortcut, and other keys only while the switcher is open.

## Settings

Open BetterSwitch again to change the shortcut or the preview size, to show only this display or this Space, or to leave some apps out. There is no menu bar icon.

![The settings window](docs/images/settings.png)

## Questions

### How do I get Windows Alt+Tab on a Mac?

Install BetterSwitch and allow its two permissions. ⌘Tab then switches windows the way Alt+Tab does. Choose ⌥Tab in the settings if you want the Alt key itself.

### Can ⌘Tab switch between windows of the same app?

Yes. Each window is its own item. ⌘&#96; shows only the current app’s windows.

### How is it different from AltTab?

[AltTab](https://alt-tab.app) has been around since 2018, is notarized by Apple, runs on Intel Macs and has many more options, some of them in a paid version. BetterSwitch has seven settings, uses ⌘Tab from the start and follows Windows 11.

| | BetterSwitch | AltTab | macOS ⌘Tab |
| --- | --- | --- | --- |
| Switches between | Windows | Windows | Apps |
| Window pictures | Yes | Yes | No |
| Search by typing | No | Paid version | No |
| Notarized by Apple | No | Yes | Part of macOS |
| Runs on | macOS 14+, Apple silicon | macOS 12+, Apple silicon and Intel | |
| Source | MIT | GPL-3.0 | Closed |

### Why do I sometimes see the normal macOS switcher?

While a password field protects your typing, macOS answers ⌘Tab itself.

### How do I uninstall it?

Turn off *Open at login*, quit BetterSwitch with the power button in its settings, and move it to the Trash. macOS has its ⌘Tab back at once.

## Build from source

You need Xcode 26 or later. There are no packages to fetch.

```sh
git clone https://github.com/sombolian/BetterSwitch.git
cd BetterSwitch
./build.sh --install
```

`./build.sh` alone leaves the app in `build/`, and `./test.sh` runs the tests.

Every new build needs its permissions again. `KEEP_PERMISSIONS=1 ./build.sh --install` keeps them, but then any program on your Mac that claims to be BetterSwitch could use them too.

## More for the Mac

[BetterSnap](https://github.com/sombolian/BetterSnap) (snipping tool that copies text in 18 languages) · [BetterPreview](https://github.com/sombolian/BetterPreview) (window previews on Apple’s Dock) · [BetterDock](https://github.com/sombolian/BetterDock) (a Dock with one icon per app, widgets, and a live card that shows your music, timers and what just happened) · [LidAwake](https://github.com/sombolian/lidawake-mac) (keep a closed MacBook awake)

## License

[MIT](LICENSE). Not related to Betterswitch from betterswitch.app. Mac, macOS and Finder are trademarks of Apple Inc. Windows is a trademark of Microsoft. BetterSwitch is an independent app, not made or endorsed by either.
