# WindowPilot

**Switch windows by sight, not memory.**

WindowPilot is a native macOS window navigator for switching individual windows—not just apps. Open a visual grid, browse every window by app, hold a shortcut to move through a carousel, or keep an optional sidebar at the edge of the screen.

[Download the latest release](https://github.com/ethannortharc/WindowPilot/releases/latest) · macOS 13+ · Free and open source

![WindowPilot demonstrates Recent, All Windows, Carousel, and Sidebar](docs/windowpilot-demo.gif)

## Why WindowPilot?

`Cmd+Tab` stops at the app level. Search-based tools can reach deeper, but only after you remember enough of a window title to type it.

WindowPilot takes a recognition-first approach: show the windows themselves, then let you choose the one you recognize.

## Five ways to switch

| Mode | How to open it | Best for |
|---|---|---|
| **Recent** | Press `Option+Space` | See frequently and recently used windows as screenshot cards. Click a card or use the keyboard to switch. |
| **All Windows** | Open the navigator and select **All Windows** | Browse an App → Windows tree, filter by app or title, inspect the larger preview, then press Enter. |
| **Carousel** | Hold `Control+Option+Space` | Move through individual windows with the arrow keys and release the modifiers to switch. |
| **App overview** | Choose **Show Apps** from the menu bar icon; from then on, press `Control+Shift+Space` | See every window by desktop, spread over the screen, go to one, or open an app that is not running. |
| **Sidebar** | Choose **Show Sidebar** from the menu bar icon | Keep a mouse-friendly strip of recent or pinned windows at the right edge of the screen. |

The main navigator is a non-activating AppKit panel, so the app you are working in remains active while you browse.

## App overview

Every open window, in one box per desktop, with full-screen, minimized and hidden ones in boxes of their own. Everything keeps its place, so you can reach for it without reading. The arrow on a box goes to that desktop, and full-screen apps stay in full screen.

Start typing to find a window or open any app on this Mac; the line under the search field says what Return will do. Names work the way you type them: initials (`gc` for Google Chrome), pinyin (`weixin` or `wx` for 微信), and an app's name in any of your preferred languages.

The shortcut, and how much the desktop is darkened, can be changed in **Settings…**. Desktops without any window are not shown.

## Browser tabs

Turn on **Show Browser Tabs…** from the menu bar icon, then press `Shift+Option+Space`: every page open in Google Chrome is spread over your desktop in groups, with the desktop still visible behind. Click a page to go to it.

- **Find:** start typing; Return goes to the best match.
- **Put away:** the box icon on a group saves its pages and closes them. They wait in the bar at the bottom until you want them back. Tabs closed here can be reopened from **Recently closed**.
- **Ask AI (optional):** press **Sort** to group pages by what you are doing, or type a request such as “open the hotel page from yesterday” and press `Command+Return`. A page that is already open is switched to, not opened again. Nothing is closed until you confirm, and an address you did not type yourself is shown to you before it is opened.

AI is off until you turn it on in **Settings…**, where you also choose whose it is:

- **Claude Code**, if it is [installed](https://claude.com/claude-code) on this Mac, with its existing login
- **Claude API**, with your own key
- **OpenAI-Compatible API**: OpenAI, OpenRouter, DeepSeek and others with your own key, or a model on your own Mac or network (Ollama, LM Studio)

**Check** tries your choice on three made-up pages. Small local models may group poorly.

Chrome does not tell other apps which profile a tab belongs to, or which Chrome tab group it is in, so the overview cannot show either. Installed web apps have their own windows and Dock icons, so they are left out of the overview and never closed from it.

## Install

Download the signed and notarized DMG from [GitHub Releases](https://github.com/ethannortharc/WindowPilot/releases/latest).

On first launch, grant **Accessibility** permission in:

> System Settings → Privacy & Security → Accessibility

Accessibility is required to focus and raise windows. **Screen Recording is optional** and enables screenshot previews; WindowPilot still works with app icons and window titles when it is unavailable.

## Command-line interface

WindowPilot includes `windowpilot-cli` for scripts, terminals, launchers, and agent workflows. Install it from the menu bar icon with **Install CLI Tool…**.

```bash
# List individual windows
windowpilot-cli list

# Search and switch to the first match
windowpilot-cli switch "project overview"
windowpilot-cli "terminal"

# Return matching windows as JSON
windowpilot-cli search "safari"

# Focus an exact window or capture its screenshot
windowpilot-cli focus --id 257
windowpilot-cli capture 257 screenshot.png
```

Google Chrome tabs work the same way, which makes them available to coding agents too:

```bash
windowpilot-cli tabs                         # list, by group
windowpilot-cli tabs search "hotel" --json
windowpilot-cli tabs open github.com         # switches if it is already open
windowpilot-cli tabs put-away "Trip" <id> <id> --yes
windowpilot-cli tabs restore <set id>
```

Known mail and banking sites, the sites you hide in Settings, and incognito tabs are left out unless you add `--all`. `close` and `put-away` only list what they would close until you add `--yes`.

The CLI requires Accessibility permission for switching. Its `capture` command also requires Screen Recording permission.

## Full-screen windows and Spaces

WindowPilot enumerates normal, minimized, off-Space, and full-screen windows. Normal-window switches are direct. Full-screen transitions are constrained by macOS and may include a visible native animation.

When leaving a full-screen window, WindowPilot may need to take that window out of full-screen before focusing the destination. This is an operating-system limitation rather than a hidden instant switch.

## Privacy

- Window metadata and screenshot previews are processed locally.
- The app overview reads the names and icons of installed apps on this Mac. Nothing is stored or sent.
- Recent-window activity is session-only and is not persisted.
- Screenshot previews use a bounded in-memory cache.
- Optional Sidebar pins are stored locally in Application Support.
- Browser tabs are read from Google Chrome on this Mac, only while the feature is on. Site icons come from Chrome's local cache; nothing is downloaded.
- Pages you put away or close in the overview are stored in `~/Library/Application Support/WindowPilot/tabs.json`, readable only by you. Incognito tabs are never stored.
- If you let AI help, page titles and addresses without their query part are sent to the service you chose, and to no other, when it sorts or answers, and it may re-sort in the background when you open the overview. Incognito tabs, local files, the mail and banking sites WindowPilot knows, and the sites you list in Settings are not sent. No list knows every bank: add yours under **Hide From AI** if it is a small one. The AI has no tools and only returns suggestions.
- API keys are kept in your Keychain, one per address, and sent only to that address. Addresses outside your own network must use HTTPS.
- Screen Recording is not required when visual previews are not needed.

## Build from source

Requirements: Swift 5.9+ and macOS 13 or later.

```bash
git clone https://github.com/ethannortharc/WindowPilot.git
cd WindowPilot
swift build
swift test
.build/debug/WindowPilot
```

For an optimized build:

```bash
swift build -c release
```

## Architecture

| Layer | Responsibility |
|---|---|
| **AppKit UI** | Non-activating navigator, Recent grid, All Windows tree, carousel, sidebar, and preferences |
| **Core Graphics** | Fast window enumeration and optional screenshot capture |
| **Accessibility APIs** | Focus, raise, minimize, and close actions |
| **Apple Events** | Reading and switching Google Chrome tabs |
| **WindowPilotCore** | Search, ranking, pinning, caching, snapshots, and focus logic shared with the CLI |
| **Sparkle** | Signed in-app updates for release builds |

The `Sources/Core` target does not import AppKit, keeping the core logic independently testable.

## Contributing

Bug reports, focused pull requests, and feedback on the recognition-first interaction are welcome through [GitHub Issues](https://github.com/ethannortharc/WindowPilot/issues).

## License

[MIT](LICENSE) © 2026 Ethan H.B. Zhou
