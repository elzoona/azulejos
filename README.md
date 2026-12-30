# <img src="site/tile.svg" width="38" height="38" alt=""> Azulejos

Azulejos is a tiling window manager for the Mac, now in beta, and yes, it is _vibecoded_ (I have zero experience with Swift). As soon as it is open, it arranges the windows of all your apps so that they fill each display. Open a window and the others make room for it. Close one and they fill its place.

- Every display has its own [layout](#layouts), and every macOS Space keeps its own tiles.
- Move windows with the [keyboard](#shortcuts) or the [mouse](#mouse). Apps can also [float or be ignored](#apps-that-should-not-tile).
- Azulejos saves the size and position of a window before it moves it for the first time, and tries to put the window back when you stop or [quit](#when-you-quit). It never hides windows off screen.

It needs macOS 15 or later. It is written in Swift from scratch and inspired by some features of [Spaceman](https://github.com/anomalyco/spaceman). See the [history](#history).

## Install

### Download

The download is for Macs with Apple silicon. You can also [build it yourself](#build-it-yourself).

1. Get the `.dmg` from the [releases page](https://github.com/elzoona/azulejos/releases), open it and drag **Azulejos** to **Applications**. Do not open it inside the disk image.
2. Open it from Applications. macOS says that it could not check the app, because it is not notarized by Apple. Close that message.
3. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. The button is there for about an hour after you tried to open the app. Then go on with the [first launch](#first-launch).

Only do this with a file from that page. To compare it with its checksum, put the `.sha256` file beside it and run `shasum -a 256 -c Azulejos-*.dmg.sha256` in that folder.

**To update,** choose **Quit Azulejos** in its menu, replace the app in Applications and allow it under **Open Anyway** again. Your settings stay. Accessibility access can be lost with each update, even if its switch is still on. Then remove Azulejos from **System Settings → Privacy & Security → Accessibility** with the minus button, and allow it again.

### Build it yourself

This avoids the message about an app that could not be checked. You need the macOS Command Line Tools with Swift 6. In the folder of this repository, run

```sh
scripts/install
open -a Azulejos
```

This builds the app and puts it into `/Applications`. To update, choose **Quit Azulejos** in its menu and run it again. A build without a certificate can lose Accessibility access too. [Signing it](docs/building.md#keep-accessibility-permission-across-rebuilds) helps.

### First launch

1. Quit other window managers. Azulejos waits while AeroSpace, Amethyst, Spaceman or Spacegaucho runs, also if you open one later. Quit Rectangle too, because it uses the same shortcuts.
2. Allow **Azulejos** under Accessibility when macOS asks. It needs this to move windows. Tiling then starts by itself, now and whenever you open Azulejos.
3. Turn on **Open at login** in **Settings → General** if you want it.

There is no Dock icon and no window. Everything is in the menu bar. If the menu bar has no room for the icon, open Azulejos again to get its settings.

## Everyday use

Click the tile in the menu bar to see your windows. Click one to bring it forward, or click the button beside it to make its app float. The [menu](docs/user-guide.md#menu-bar) also changes layouts, opens the settings and stops tiling.

When you minimize or hide a window, the others fill its space until you show it again. Dialogs, panels and windows that cannot be resized are left alone.

### Layouts

Choose a layout for each display in the menu under **Layout** or in **Settings → Layout**. All Spaces of the display use it.

| Layout | What it does |
| --- | --- |
| Dwindle | A new window takes half of the tile with focus. This is the default |
| Columns | All windows side by side |
| Rows | All windows below each other |
| [Main](docs/user-guide.md#main) | One large window, such as a browser, with the others stacked beside it |
| [Stacked](docs/user-guide.md#stacked) | Large windows on top of each other. A part of each one shows, so you can click it |
| [Fullscreen](docs/user-guide.md#fullscreen) | Every window fills the display, and the one with focus is in front |

### Shortcuts

They work while tiling is on. Change, clear or reset each one in **Settings → Shortcuts**.

| Shortcut | Action |
| --- | --- |
| `⌃⌥` and an arrow | Move the window past its neighbor, then to the side of all others, then onto the next display |
| `⌃⌥⌘H` / `⌃⌥⌘J` / `⌃⌥⌘K` / `⌃⌥⌘L` | Focus the window to the left, below, above or to the right, also on the next display |
| `⌃⌥⌘←` / `⌃⌥⌘→` | Send the window to the previous or next display. Focus goes with it, the pointer stays |
| `⌃⌥=` / `⌃⌥-` | Make the window 50 points larger or smaller |
| `⌃⌥⌫` | Balance the split: the window and its neighbors there share the space evenly |
| `⌃⌥↩︎` | Give the display with focus the [Fullscreen](docs/user-guide.md#fullscreen) layout, or the one it had before that |
| `⌃⌥⌘↩︎` | Make the window the [main](docs/user-guide.md#main) one of its display |
| `⌃⌥⌘T` | Turn the outermost split of the display, for example from side by side to one above the other |
| `⌃⌥⌘F` | Float the window, which takes it out of the layout, or put it back |
| `⌃⌥⌘Space` | Switch the display with focus to the next layout. This arranges its windows again, on all its Spaces |
| `⌃⌥⌘=` / `⌃⌥⌘-` | Widen or narrow the gap between windows by 2 points, from 0 to 48 |
| `⌃⌥⌘R` | [Reload the settings file](docs/settings-file.md#edit-the-file) |
| `⌃⌥⌘⎋` | Stop tiling and put all windows back |

If one does not work, see [shortcut problems](docs/user-guide.md#shortcut-problems).

### Mouse

An outline shows where a window will go before you let go of it.

- Drag the edge of a tile to resize it.
- Drop a window in the middle of another one to swap them, or near one of its sides to put it there.
- Drop it on another display to move it there.
- Drag it to an edge of the display for half of it, to a corner for a quarter, or to the middle of the top for the Fullscreen layout.

macOS has two features that get in the way. Turn off tiling by dragging windows to screen edges, and dragging windows to the top of the screen to enter Mission Control. Both are in **System Settings → Desktop & Dock**. More about [dragging](docs/user-guide.md#mouse).

### Apps that should not tile

Add an app in **Settings → Apps** and choose one of these.

| Choice | What Azulejos does |
| --- | --- |
| **Tile** | Arranges its windows automatically |
| **Float** | Keeps the size and place you give its windows. Shortcuts still work, except for resizing |
| **Ignore** | Never touches its windows. Shortcuts can’t move, resize or float them either |

Calculator, Digital Color Meter, Stickies and System Settings float by default. So do the copy window of Finder and the window in which many apps offer an update. More about [apps](docs/user-guide.md#apps) and [floats](docs/user-guide.md#floats).

### When you quit

**Settings → General → When you quit Azulejos** has two choices. They also apply when you log out or restart the Mac.

- **Restore windows** is the default. Windows get their original size and position back.
- **Leave windows in place** keeps them in their tiles. Azulejos keeps the originals saved and goes on tiling the next time you open it, also after a crash.

**Stop Tiling** in the menu always restores the originals, also those from before you quit. So stop first if you want to use another window manager or remove Azulejos. If you move a window while Azulejos is closed, it goes back to where it was before it was tiled, not to where you moved it. If its app quits meanwhile, the original position is forgotten.

When you open an app again, or restart Azulejos or the Mac, windows [return to their tiles](docs/user-guide.md#after-a-restart).

## If a window does not come back

Azulejos can only put a window back while it can reach it. Show windows that are minimized, hidden, in fullscreen or on another Space. Then choose **Stop Tiling** in the menu. If **Settings → General** still lists windows to restore, click **Restore originals** there. The original positions stay saved until that works.

Do not delete `restore.json` in `~/.config/azulejos`, because it holds these positions. For the reason of a problem, choose **Settings → General → Show Log**. See [restoring windows](docs/user-guide.md#restoring-windows).

## Limits

- Workspaces are macOS Spaces. Azulejos adds none of its own, and there is no shortcut to send a window to another Space, because macOS offers no supported way. Drag it there in Mission Control.
- Leave **Displays have separate Spaces** on in **System Settings → Desktop & Dock**. Otherwise a fullscreen window turns your other displays black. See [Spaces and displays](docs/user-guide.md#spaces-and-displays).
- Other windows can cover a float, because macOS has no public way to keep it in front.

## More

| Page | What it has |
| --- | --- |
| [User guide](docs/user-guide.md) | Every feature in detail |
| [Settings file](docs/settings-file.md) | Edit or back up `settings.json` |
| [Build, sign and test](docs/building.md) | For your own builds, tests with real windows and releases |
| [Learn Swift by following a window](docs/swift-walkthrough.md) | A drag, a layout change and recovery, with real code and a fake desktop |
| [Architecture](docs/architecture.md), [design](docs/design.md), [macOS behavior](docs/macos-behavior.md), [roadmap](docs/roadmap.md) | How it works, why, what macOS does and what comes next |

## Development

Run `scripts/test` to build the Swift package and run its tests. CI runs `scripts/check` on pushes to `main` and on pull requests, except those that only change docs or the website. It also checks signing selection, formatting and local Git whitespace errors. See the [contributor guide](AGENTS.md).

## History

Azulejos began in December 2026 as a fork of [Spaceman](https://github.com/anomalyco/spaceman), the tiling window manager by Kit Langton and Anomaly, and started again from scratch in Swift on 2026-12-22. The code is written with AI agents. A person sets the direction, makes the product decisions and tests with real windows. Read the [whole story](docs/history.md).

## License

[MIT](LICENSE). The copyright notice of Kit Langton, Spaceman's author, is kept for the test cases and fixtures that come from Spaceman: the regression cases translated into Swift tests and the files in [Tests/Fixtures](Tests/Fixtures).
