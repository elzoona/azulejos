# <img src="site/tile.svg" width="38" height="38" alt=""> Azulejos

Azulejos is a Swift 6 window manager for macOS 15 and later, now in beta, and yes, it is _vibecoded_ (I have zero experience with Swift). It tiles the windows of all apps on every display as soon as it is open. You can set an app to float or be ignored. When you stop, it attempts to restore the original frames. Quitting does the same unless you [choose otherwise](#when-you-quit). Each display keeps a separate arrangement for each macOS Space. Azulejos never parks windows offscreen.

It is written from scratch and inspired by some features of [Spaceman](https://github.com/anomalyco/spaceman). See the [history](#history).

[Learn Swift by following a window](docs/swift-walkthrough.md) walks through a drag, a layout change and recovery using real code and a fake desktop.

## Install

### Download

Previews for Apple silicon Macs are on the [releases page](https://github.com/elzoona/azulejos/releases). If it is empty, there is none yet, so [build it yourself](#build-it-yourself).

1. Open the `.dmg` and drag **Azulejos** to **Applications**. Do not open it inside the disk image.
2. Open it from Applications. macOS says that it could not check the app, because it is not notarized by Apple. Close that message.
3. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. The button is there for about an hour after you tried to open the app. Then go on with the [first launch](#first-launch).

Only do this with a file from that page. To compare it with its checksum, put the `.sha256` file beside it and run `shasum -a 256 -c Azulejos-*.dmg.sha256` in that folder.

To update, choose **Quit Azulejos** in its menu, then replace the app in Applications and allow it under **Open Anyway** again. Accessibility access can be lost with each update, even if its switch is still on. Then remove Azulejos from **System Settings → Privacy & Security → Accessibility** with the minus button, and allow it again. Your settings stay.

### Build it yourself

This avoids the message about an app that could not be checked. Use the macOS Command Line Tools with Swift 6. From the repository root, run

```sh
scripts/install
open -a Azulejos
```

This builds the app and puts it into `/Applications`. To update, choose **Quit Azulejos** in its menu and run it again. `scripts/build` only builds, into `.build/app`.

### First launch

1. Quit other window managers. Azulejos waits while AeroSpace, Amethyst, Spaceman or Spacegaucho runs. If one starts later, tiling waits until it exits. Quit Rectangle too, because it uses the same shortcuts.
2. Allow **Azulejos** under Accessibility when macOS asks. Tiling starts by itself then, and at every later launch.
3. Turn on **Open at login** in **Settings → General** if you want it.

There is no Dock icon and no window. Everything is in the [menu bar](#menu-bar). If the menu bar has no room for the icon, open Azulejos again to get its settings.

## Settings

Open **Settings…** from the menu bar. **General** turns tiling on and off, restores windows, opens the log, says what happens [when you quit](#when-you-quit) and chooses what the [menu](#menu-bar) shows of your windows. **Layout** has the layout of each display and the gap. **Apps** lists the [exceptions](#apps). **Shortcuts** changes the keys. **Developer** shows where windows would go without moving them, and can start with a few apps only.

Everything is saved in `~/.config/azulejos/settings.json`, created on first launch. Earlier previews kept their files in Application Support, in `Azulejos Swift Preview` or `Spacegaucho Swift Preview`. They are moved on the first launch of this one. The file holds:

| Key | Value |
| --- | --- |
| `version` | 1 |
| `layout` | The default layout: `dwindle`, `columns`, `rows`, [`main`](#main), [`stacked`](#stacked) or [`fullscreen`](#fullscreen). Displays without one of their own use it, also those you connect later |
| `layouts` | The layout of each display you chose one for, by the UUID that macOS gives the display. Choose them in the window, the menu bar or Settings. It is kept while a display is disconnected |
| `beforeFullscreen` | What the displays with the [`fullscreen`](#fullscreen) layout had before, by the same UUIDs, and the default layout before it under `default`. `⌃⌥↩︎` goes back to it |
| `gap` | 0 to 48 points between tiles and around the edges, default 8 |
| `newApps` | Whether apps you did not decide about are tiled. True by default. If false, they are [ignored](#apps) |
| `included`, `excluded` | Bundle identifiers of the apps you decided to manage or to ignore |
| `floating` | Bundle identifiers of all apps that [float](#floats). If the key is missing, those are Calculator, Digital Color Meter, Stickies and System Settings |
| `knownFloats` | The apps that floated by default when the file was saved. A default that a later version adds is not listed here. Azulejos then adds it to both lists in this file when it starts, unless the app is in `included` or `excluded`. To tile one of the defaults, remove it from `floating` and leave it here. If the key is missing, those are Calculator, Digital Color Meter and Stickies |
| `tiledWindows` | The [windows that float by default](#floats) and that you tile instead: `finderCopy`, `appUpdate` or both. If the key is missing, all of them float |
| `shortcuts` | The shortcuts you changed, such as `"float": "control+option+k"`. Empty text turns one off |
| `menuWindows` | What the [menu](#menu-bar) shows of your windows: `floats`, `names` or `hidden`. If the key is missing or wrong, it is `floats` |
| `whenQuitting` | What happens to your windows [when you quit](#when-you-quit): `restore` or `leave`. If the key is missing or wrong, it is `restore` |
| `mainApps` | The [main apps](#main-apps) by bundle identifier with their percent, such as `"org.mozilla.firefox": 75` |

Files of earlier previews lack some of these keys and still load. A shortcut entry that cannot be read is reported and costs only that shortcut. The same goes for an entry of `mainApps` that is no whole number from 50 to 90. So does a wrong `menuWindows` or `whenQuitting`, or an unknown word in `tiledWindows`. The log names each mistake. Versions before the Main layout do not know `main`, and those before the Stacked layout do not know `stacked`. Those before 2026-12-26 do not know `fullscreen`. They treat a file that has a layout they do not know as invalid. Before you go back to one, choose another layout for every display and as the default. The Rust app's configuration is never read.

### Edit the file

Change the file in any editor, save it, then choose **Reload Settings** in the [menu](#menu-bar) or press `⌃⌥⌘R` while tiling is on. This has the same effect as making the changes in the settings window. Windows of apps that you ignore now get their original frames back, a new float rule changes the open windows once, also one in `tiledWindows`, and the shortcuts are registered again. A key that you removed has its default. Reloading a file without changes moves nothing.

Azulejos reads the file only when it opens and when you reload it. Any change in the settings window, the menu or by a layout or gap shortcut writes the whole file, with everything that is in force. If you edited the file and did not reload it, Azulejos leaves it as it is. The log says so, and **Settings → Layout → Settings file** shows a warning. Changes you make in Azulejos then count but are not saved, and the file replaces them once you reload. Reloading itself never writes the file. A change that was not carried out yet when you reload, such as a layout shortcut that waits, is dropped.

| File | What a reload does |
| --- | --- |
| Invalid or unreadable | Keeps the settings in force, goes on tiling and leaves the file as it is. The log says what is wrong, with the line if it is not JSON, and **Settings → Layout → Settings file** shows a warning. Until you repair the file and reload, changes you make in Azulejos count but are not saved. The repaired file then replaces them |
| Missing | Keeps the settings in force, so apps you ignore stay ignored. The next change saves them in a new file |

If the file is already invalid when Azulejos opens, tiling stays off, so excluded apps stay safe. It can still restore saved windows. Tiling starts once you repair the file and reload. If you delete the file instead, a reload uses the defaults.

### Main

The **Main** layout gives one window three quarters of the display and stacks the others in the rest. On a portrait display the main window is on top and the others are in a row below. For example, a browser keeps its width while terminals come and go beside it.

- When you choose Main, the window with focus becomes the main one. It stays that when you focus another.
- New windows always join the stack, also another window of the same app. The only exception is the first window of a [main app](#main-apps).
- To change which window is main, focus one and press `⌃⌥⌘↩︎`, or choose **Make Main** in the menu under **Window Commands → Move Window**. The two change places.
- Resize the main window with the pointer or with `⌃⌥=` and `⌃⌥-`. It keeps that share, also when it was alone for a while. Only a window that cannot be narrow enough for the stack takes more, for as long as it is there.
- When you close the main window, the first of the stack gets its place. While it is minimized, that one fills in.

#### Main apps

Under **Settings → Layout → Main Apps** you can list apps and give each a share, for example Firefox with 75%.

- The first window that a listed app opens on a display with the Main layout becomes the main one, unless the main window is already from a listed app. Each Space counts for itself. When tiling starts, windows that are open then count as new.
- Further windows of that app always join the stack.
- If the app with the main window quits, an open window of a listed app becomes main and stays that when the other app returns.
- You go first: **Make Main** and choosing the Main layout still make the focused window main. If the listed app then quits and returns, its window goes back to its place in the stack.
- The main window has the share from the list while its app is listed. If you resize it, your size stays until a window of another app becomes main. The list does not change. The next time it has the share from the list again. Other windows have the share they had before.
- Changing a share in the list applies at once. Adding an app moves no open window. Use Make Main, or open the app again.
- An app that floats or is ignored has no tile and cannot be main. Settings says so in its row.

### Stacked

The **Stacked** layout puts the windows of a display on top of each other. The one with focus is in front and nearly as large as the display. The others are behind it, each a little further right and down than the one before it, so that a part of each shows.

- Click the part that shows to bring a window to the front, or use the focus shortcuts. Nothing moves or changes size then. All windows have the same size already.
- On a display with 1424 by 799 points for windows, two windows have 1396 by 771 each, five have 1312 by 687 and twelve have 1193 by 667.
- The steps between windows are 28 points, about a title bar. With many windows they get smaller, so that all of them together take at most a sixth of the width and the height. No step is below 10 points. Windows that find no place then share the last one, where only the front one shows. On this display that starts with the 15th. Focus Next Window and Focus Previous Window still reach them.
- macOS decides which of the windows behind is further in front. A window always shows its top right and bottom left corner, and usually a whole strip at the top and the left, or at the bottom and the right.
- The buttons to close, minimize and zoom work in windows behind too. Click beside them.
- New windows go to the last place. `⌃⌥←` and `⌃⌥↑` move a window one place back, `⌃⌥→` and `⌃⌥↓` one further. At the ends they lead to the next display. `⌃⌥⌘H`, `⌃⌥⌘J`, `⌃⌥⌘K` and `⌃⌥⌘L` move the focus the same way.
- Sizes, Balance, Turn and Make Main do nothing here, and the log says why. A window that you drag or resize goes back to its place, unless you take it to another display or to the middle of the top edge for the [Fullscreen](#fullscreen) layout.
- The gap applies to the edges of the display.
- If a window needs more than five sixths of the display, all windows get that size and the steps get smaller. A window that stays smaller than the others can be hidden completely while one before it is in front.

### Fullscreen

With the **Fullscreen** layout every window of a display covers all of it, up to the gap. The one with focus is in front. Choose it like any other layout, press `⌃⌥↩︎`, or drag a window to the middle of the top edge. It is not the fullscreen mode of macOS, which gives a window a Space of its own.

- It holds for all Spaces of the display, and for windows that open there or that you take there. It stays until you choose another layout, also when all windows close or after a restart.
- `⌃⌥↩︎` again goes back to the layout before, with the same tiles and sizes. So does taking a window to another edge or a corner, which then gets that part. Behind Fullscreen new windows get tiles too. If you go on to a different layout, that arranges the windows anew.
- Focus and Focus next go through the windows. Sizes, Balance, Turn and Make Main do nothing here, and the log says why.
- The menu, **Settings → Layout** and `settings.json` all show it. Until 2026-12-26 it was a switch beside the layout, which the settings did not show. The update turns it off everywhere.

### Apps

Azulejos tiles every app except those in **Settings → Apps**. **Add App** adds one, running or not, and it floats until you choose something else. The button beside an app removes it, so it is tiled again. Calculator, Digital Color Meter, Stickies and System Settings float by default. They have their own list, where you can tile them too. The [copy window of Finder and update windows](#floats) are there as well, with **Tile** and **Float** only.

| Choice | What Azulejos does |
| --- | --- |
| **Tile** | Arranges its windows automatically |
| **Float** | Keeps the size and place you give its windows. Shortcuts still work, except for resizing. See [floats](#floats) |
| **Ignore** | Never touches its windows. Shortcuts can’t move, resize or float them either |

While an ignored app is in front, the focus shortcuts lead back to a tile. The layout and gap shortcuts still change the tiles. An app that you set to **Ignore** while it is tiled gets its original frames back first.

If `newApps` is `false`, it is the other way around: only apps set to **Tile** or **Float** are managed. The pane says so and offers **Tile All Other Apps**, which keeps the apps you set to **Ignore**. **Include none** in **Developer** also sets it to `false`.

### Back up the settings

With [chezmoi](https://www.chezmoi.io), run `chezmoi add ~/.config/azulejos/settings.json`. If the file is a link, Azulejos writes to its target and keeps the link. After you apply a changed file, choose [Reload Settings](#edit-the-file). Until then Azulejos saves no changes of its own. The keys in `layouts` name displays, so those of another Mac have no effect.

Add only this file. The others in the folder belong to this Mac and change while you work. `restore.json` has the original frames of windows that are tiled now. If an old copy replaces it, those are lost.

### Other files

Beside the settings, `places.json` remembers where windows belong, see [after a restart](#after-a-restart). It holds bundle identifiers, display and desktop UUIDs, sizes and positions, and no window titles or document paths. To forget all places, quit Azulejos and delete the file. If it is damaged or from a newer version, Azulejos logs an error, starts without it and leaves it unchanged.

## Inspect a failure

A move that times out can arrive after Stop. Retry restoration in General once the window moves, even if the app rounded its size. Azulejos can put the previous tile back while keeping the original saved. If the window stays at its original frame or the previous tile, recovery can remain pending until the window closes or the app exits. Save your work before closing it.

Choose **Settings → General → Show Log**, or press `⇧⌘L` while a window of Azulejos is in front. Choose **Copy latest error**. Errors name the app when it is known. If a window did not end up where it should, the error gives the wanted and the actual size and position. A failed Accessibility call includes its operation, attribute where applicable, symbolic error and numeric code. The window number is its position in that observation.

The Activity Log keeps the latest 200 events in memory, newest first. Use **Errors only**, select text, copy an individual entry, or choose **Copy all** for the complete history including hidden rows. **Clear** removes the history. Closing the log preserves entries until you quit. No log file is written.

## Keep Accessibility permission across rebuilds

### Local certificate without full Xcode

For a local trial, use a self-signed code-signing identity named `Azulejos Local` in your login Keychain. Save only its uppercase 40-character certificate fingerprint in `~/.config/azulejos/signing-identity`. The build looks up this exact identity with `security find-identity -p codesigning` and checks the signed bundle against the fingerprint and app identifier. A missing or mismatched pin stops the build. An explicit `AZULEJOS_SIGNING_IDENTITY` override takes precedence. Certificates named `Azulejos Preview Local` or `Spacegaucho Preview Local` still work, and so do fingerprint files in `~/.config/azulejos-preview` or `~/.config/spacegaucho-preview`. Remove the fingerprint file to resume automatic Apple Development selection.

Run `scripts/build`. If macOS prompts, authorize codesign to use the new key in Keychain. No system-wide certificate trust change is required by the build script. This is for local experiments only. The certificate may be listed as untrusted and omitted from the valid-only identity list. Signatures alone do not establish that macOS will retain Accessibility access.

After restoring any active session, grant the signed app Accessibility access. Run `scripts/check-accessibility` before and after rebuilding with a code change. This launches a separate instance through macOS Launch Services, checks its own authorization without prompting, and exits without opening windows or starting a session. Exit status 0 means granted and 1 means denied. Only two granted results across distinct builds confirm retention. Compare the designated requirement from `codesign -dr - ".build/app/Azulejos.app"` across builds. A stable requirement should identify the app and certificate independently of the build hash.

### Apple Development

Install [Xcode](https://apps.apple.com/app/xcode/id497799835) and open **Xcode → Settings → Apple Accounts** (called **Accounts** in some versions). Sign in, select your team, then choose **Manage Certificates… → + → Apple Development**. A [Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account) can be used for local testing. Keep the private key in your login keychain.

Run `security find-identity -v -p codesigning` to verify that Apple Development appears. Quit Azulejos after restoring windows, then run `scripts/build` again. The script selects a single valid Apple Development identity automatically. If prompted by Keychain, allow codesign to use your key. Grant Accessibility to the signed app once. Using the same identity and bundle ID should let macOS recognize subsequent builds. Test Windows remains ad hoc signed.

With multiple identities, set `AZULEJOS_SIGNING_IDENTITY` to the 40-character fingerprint printed for the intended identity before running the script. Without an identity the script warns and uses ad hoc signing for an unsigned or ad hoc app. It refuses to downgrade an existing certificate-signed app automatically. Set the variable to `-` to explicitly request ad hoc signing, which may require granting Accessibility again after changes.

## Test real windows

Use an isolated desktop with disposable windows. For the sample app, run `open ".build/app/Test Windows.app"`. It opens three windows, and `⌘N` adds one. Keep them open until you verify restoration.

1. Pause or quit every other window manager, including the installed Rust app, Spacegaucho. Confirm parked windows have been restored. Quit Rectangle in particular. The default shortcuts use the same keys, and macOS can give both apps a key without telling either.
2. Open Azulejos and turn off **Tile windows** in **Settings → General** right away. Allow it under Accessibility if needed. For repeated builds, see [signing](#keep-accessibility-permission-across-rebuilds).
3. In **Settings → Developer**, click **Include none**, then turn on two or three apps. The list shows how many windows of each will be tiled. Excluded apps are not read. **Include none** also turns off **Also tile apps that are opened later**.
4. Click **Preview** if windows changed since. The diagram shows where they will go. Open the Azulejos menu, choose a window and verify it comes forward without moving or resizing.
5. Confirm **Other window managers are off** and click **Start with these apps**. The windows of the listed apps are moved and resized now. If the set of included processes changed meanwhile, the list is shown again and needs another confirmation.
6. Float an app with the button of its window in the menu. It should appear in **Settings → Apps**. Nothing should come forward, and the menu should stay open. Click its title and check that it comes forward and the menu closes. Click a tile outside the menu, on another display if available, then reopen the menu. Only that tile should have a checkmark. Focus an excluded app and verify that the checkmark disappears.
7. Try several Spaces. Switch between them, drag a window to another one in Mission Control and play a video in fullscreen on one display. Each Space should keep its tiles, and nothing should move during a change.
8. Click **Stop and restore** and check that every window is back, also those on other Spaces once you go there. Then choose **Include all**.

Compare positions and sizes with the originals. Restoration accepts up to one point less height. If the original is taller than the current usable area, Azulejos also accepts a shorter window that reaches the maximum usable height within one point. It logs that adjustment and removes the saved original. See [restoration](docs/architecture.md#restoration).

After an interruption, open Azulejos again. Startup waits for an unlocked desktop with a connected display and no detected Space transition or overview. It tries once to restore the windows of the last session and then starts tiling. Windows it could not reach, such as those on another desktop, keep their saved originals and are tiled when you show them. Stopping then puts them back. To restore them without tiling, stop, show them and choose **Restore originals** in **Settings → General**. Entries of apps that have exited are removed. If the recovery file is damaged or was written by a newer version, Azulejos says which, leaves the file unchanged and moves nothing. Keep the recovery file intact while any windows need restoration. See [recovery and limitations](docs/architecture.md).

## Automatic tiling and shortcuts

Tiling starts when you open Azulejos and runs until you stop, quit or encounter a session-ending error. New tiles normally go beside the focused tile. The manager responds to window, display and app changes and also checks every few seconds. When a window is minimized, hidden or in fullscreen, the others fill its space. It returns to its place when you show it. When a display is disconnected its tiles move to another one, and they return with it. Dialogs, panels and windows that cannot be resized are left alone. Tiling pauses while the Mac or its displays sleep and while the screen is locked.

You can turn apps on and off while tiling runs. Turning one off attempts to restore its windows. Unresolved originals stay saved. An app that does not answer keeps its place and is tried again, less and less often. If moving its windows fails three times in a row, the manager attempts restoration and leaves the app alone until you turn it off and on or relaunch it. Open **Log** for the reason. An app that needs more space than its tile gets it from the others.

If you turn off Accessibility access, tiling stops and the original frames stay saved. Allow access again, and Azulejos restores the windows and goes on.

### Menu bar

Click the [monochrome tile](Sources/Azulejos/MenuTile.svg) in the menu bar to see each display’s layout and managed windows, including floats. Click a window to bring it forward. A checkmark shows which listed window has focus. If none has focus, no row is checked.

The button at the end of a row sets its app to float, or tiles it again. This is the same as in [Settings → Apps](#apps): it lasts, the app appears in that list, and all its windows follow. The button is lit while the window floats. It brings nothing forward and leaves the menu open. To float a single window for now, use `⌃⌥⌘F`. The button of a window that differs from its app changes only that window, and so does that of an app without a bundle identifier. It is there only while tiling is on. With the keyboard, choose a row with `↑` and `↓`, then press `Space` for the button or `↩︎` to bring the window forward.

**Settings → General → Windows in the menu** has three choices: **With float buttons**, **Names only** and **Hidden**. The displays with their layouts and all other items stay in all three.

Rows show app icons and window titles shortened to 36 characters. A missing, blank or path-like title falls back to the app name and a number when needed. If the selected window closes or changes tabs, the click is ignored. Open the menu again and choose the new window.

Use **Layout** to change the layout of a display or the default. **Window Commands** acts on the window that had focus before you opened the menu. Use **Settings…** for everything else or **Review Recovery…** to resolve pending originals. **Reload Settings** reads a [file you edited](#edit-the-file), also while tiling is off. **Quit Azulejos** attempts to restore the windows before the app exits, unless you want them [left in place](#when-you-quit).

**Stop Tiling** releases the shortcuts and attempts restoration. **Start Tiling** goes on with the saved [places](#after-a-restart). **Waiting to Tile…** appears while something keeps it from starting, and opens the reason.

### When you quit

**Settings → General → When you quit Azulejos** has two choices. They also apply when you log out or restart the Mac.

- **Restore windows** is the default. Windows get their original size and position back.
- **Leave windows in place** keeps them in their tiles. Their originals stay saved, and the next time you open Azulejos it goes on tiling without moving them back first. This also applies after a crash.

**Stop Tiling** always restores the originals, also those from before you quit. So stop first if you want to use another window manager or remove Azulejos. A window that you move while Azulejos is closed gets the original from before it was tiled, not the place you moved it to. If its app quits meanwhile, its original is dropped.

### After a restart

When you quit an app and open it again, its windows return to their display, tile and size, or float where they did. The same happens when Azulejos or the Mac restarts.

- Windows are told apart by size and position, because titles are not saved. Two windows of one app can swap places.
- A window that you close while its app goes on running is forgotten.
- An app has a minute to open its windows again. One that you open later is new.
- A window returns to a desktop only while that desktop is shown. macOS decides on which one it opens.
- Apps you exclude are forgotten.

### Shortcuts

Shortcuts work only during automatic tiling. Change, clear or reset each one in **Settings → Shortcuts**.

| Shortcut | Action |
| --- | --- |
| `⌃⌥` and an arrow | Move the tile past its neighbor, then to the side of all others, then onto the next display |
| `⌃⌥⌘H` / `⌃⌥⌘J` / `⌃⌥⌘K` / `⌃⌥⌘L` | Focus the window to the left, below, above or to the right, also on the next display |
| `⌃⌥⌘←` / `⌃⌥⌘→` | Send the window to the previous or next display. Focus goes with it, the pointer stays |
| `⌃⌥=` / `⌃⌥-` | Make the tile 50 points larger or smaller |
| `⌃⌥⌫` | Balance the split |
| `⌃⌥↩︎` | Give the display with focus the [Fullscreen](#fullscreen) layout, or the one it had before that |
| `⌃⌥⌘↩︎` | Make the window the [main](#main) one of its display |
| `⌃⌥⌘T` | Turn the outermost split of the display |
| `⌃⌥⌘F` | Float the window, which takes it out of the layout, or put it back |
| `⌃⌥⌘Space` | Switch the display with focus between dwindle, columns, rows, main, stacked and fullscreen. This arranges its windows again, on all its Spaces |
| `⌃⌥⌘=` / `⌃⌥⌘-` | Widen or narrow the gap by 2 points, from 0 to 48 |
| `⌃⌥⌘R` | [Reload the settings file](#edit-the-file) |
| `⌃⌥⌘⎋` | Stop and restore original frames |

Dwindle, columns, rows, main and stacked can also have a shortcut each, and so can focusing the previous or next window. They have none by default.

Character keys follow your keyboard layout. On a German keyboard `=` is `⇧0`, so press `⌃⌥⇧0`. A shortcut that you need for typing on the current layout, such as `⌥L` for @, is not taken. The Shortcuts pane says why a shortcut does not work. The others keep working. You can still pause from the menu bar or stop from the window.

- **Quit Rectangle and other window managers.** macOS can accept a shortcut that another app also has. Then both apps act on it, and neither can tell.
- macOS may list a shortcut as its own. The pane shows that as a note, and the shortcut may still work. You can turn the one of macOS off in System Settings under **Keyboard → Keyboard Shortcuts**.
- VoiceOver uses `⌃⌥` by default. Choose other keys for it or here.
- While a password is typed, macOS can withhold keys from other apps. The menu bar item says so until that ends.

### Floats

A float leaves the layout and stays where you put it, at any size. It belongs to the display its center is on. If that display is disconnected, the float moves to another one and returns later. macOS has no public way to keep another app's window above all others, so a float can be covered.

Calculator, Digital Color Meter, Stickies and System Settings float by default. System Settings has a fixed width and could not fill a tile. If you tile it or another app like that, its neighbors take the space it leaves. Alone on a display it leaves the rest empty. Windows above or below it get the same width. Calculator cannot be resized at all, so it only floats. The shortcuts still take it to other displays. Set any other app to float in **Settings → Apps** or with its button in the [menu](#menu-bar). This changes its open windows once and applies to those it opens later. You can still tile or float a single one with `⌃⌥⌘F`. Apps without a bundle identifier cannot be set to float.

Two kinds of windows float by default while their app stays tiled:

- **The copy window of Finder.** It shows the progress of a copy and asks whether to replace a file that already exists.
- **The window in which an app offers an update.** This works for apps that use Sparkle, such as iTerm2.

`⌃⌥⌘F` tiles a single one. To tile all of a kind, choose **Tile** for it in **Settings → Apps** under **Float by default**. This also changes those that are open. They still float if the app itself is set to float.

Drag a float to an edge of any display to snap it there. It uses the same edge and corner targets as a tile. It stays a float and the tiles do not change. Drag it away and it gets its previous size back unless you resized it meanwhile. An outline shows the result while you drag, and there is none where the float stays as you drop it.

### Pointer

Drag the edge of a tile to resize the split. Drop a tile in the middle of another one to swap them, or near one of its sides to put it there. Drop it on another display to move it there. The center of the dragged window decides there, not the pointer. In the [Stacked](#stacked) layout tiles have no sides, sizes or parts of the display, so there only other displays and the middle of the top count. Any other move snaps back when you release the button. An outline shows where the window will go when you release the button. On macOS 15 and later, turn off tiling by dragging to a screen edge in System Settings under **Desktop & Dock**, or macOS also moves the window. It has one switch for all windows, so it cannot be on for floats only. Turn off dragging windows to the top of the screen to enter Mission Control there too.

At a display edge, the last pointer position sampled with the button down decides where a tile or float goes. The top includes the menu bar.

| Release the pointer at | Target |
| --- | --- |
| The left or right edge | That half |
| The bottom edge | The lower half |
| The top edge or the menu bar | The upper half |
| The middle third of the top | The whole display, with the [Fullscreen](#fullscreen) layout. Take it to another edge or press `⌃⌥↩︎` to go back to the layout before |
| A corner | That quarter |

The other tiles share the rest. If there are not enough of them, the rest stays empty and the next window goes there. You can also drop a tile on an empty place or move it there with `⌃⌥` and an arrow. When all tiles beside an empty place close, it closes too. To let a lone tile fill the display again, take it to the middle of the top. Choosing another layout also removes empty places.

A window that is alone on its display fills it, unless you take it to an edge or a corner.

Azulejos leaves new windows alone if their top edge is off every display. If the recovery file disappears while tiling, Azulejos uses its in-memory copy to rebuild the file and stops for restoration. A conflicting record blocks recovery. If the screen is locked or the desktop is changing, originals stay saved. Unlock the Mac and let the desktop settle before retrying restoration.

Minimized, hidden and fullscreen windows are not moved when you stop. Their original frames stay saved. Show them and click **Restore originals**. Some apps keep a window after you close it. Its frame stays saved too, so show it again, or quit the app and use **Clear exited apps**. Automatic tiling does not resume at launch.

## Workspaces and displays

Workspaces are macOS Spaces. Azulejos adds none of its own.

| In System Settings, Desktop & Dock, Mission Control | Result |
| --- | --- |
| **Displays have separate Spaces** on, the macOS default and recommended | Each display has its own Spaces and switches alone. A fullscreen video on one display leaves the others usable |
| **Displays have separate Spaces** off | A Space covers all displays and they switch together, like virtual desktops in GNOME. A fullscreen window on one display turns the others black. Log out and in again after changing it |

- **Moving a window to another Space:** drag it in Mission Control. There is no shortcut for this, because macOS offers no supported way for one app to move another app's window between Spaces.
- **Each Space has its own tiles.** They stay as they are while you are on another one. Automatic tiling waits when it detects a Space transition or Mission Control. Wait for the desktop to settle before stopping or restoring. Space detection relies on [private macOS calls](docs/architecture.md#spaces).
- **Stopping:** windows on another Space cannot be restored until you go there. The app shows the pending count. When it recognizes a Space or fullscreen display as the blocker, it retries after a Space change. If entries remain, show the windows and choose **Restore originals**. If you quit first, the next launch tiles again and keeps their saved originals. If a window closed while tiling was off and Azulejos cannot tell what took its place, it tiles the others like new windows. One of them may then stay in its old tile when you stop.
- **Windows assigned to all desktops** are skipped for tiling when macOS reports multiple Space memberships. Restoration keeps the saved frame until you assign the window to one visible desktop and retry. If the display that held the original title bar is missing, reconnect it before retrying.

## Development

Run `scripts/test` to build the Swift package and run its tests. CI runs `scripts/check` on pushes to `main` and on pull requests, except those that only change docs or the website. It also checks signing selection, formatting and local Git whitespace errors. See the [contributor guide](AGENTS.md).

### Make a release

`scripts/dmg` builds the disk image and its checksum into `.build/dmg`, and publishes nothing. It signs ad hoc, also on a Mac with a certificate. Your installed app is not touched.

1. Change `VERSION` and merge that into `main`.
2. Tag that commit and push the tag, for example `git tag v0.1.0 && git push origin v0.1.0`. The tag must be `v` and the version.
3. The [release workflow](.github/workflows/release.yml) runs the checks, builds the image, starts the app from it on macOS 15 and makes a draft release. If it fails, nothing is drafted.
4. Download the image from the draft in a browser, so that macOS treats it as a download. Install it, try it and edit the notes. Then publish the draft.

## History

Azulejos began in December 2026 as a fork of [Spaceman](https://github.com/anomalyco/spaceman), the tiling window manager by Kit Langton and Anomaly, written in Rust with the Rune UI framework. The fork was first called Spacecowboy, then Spacegaucho. The Swift app kept that name until it became Azulejos on 2026-12-24. It added a mode with one workspace per display and commands to move a window between displays, because it was meant for a desk with several monitors.

Those changes raised the question of whether to keep the fork or start over. Rune's main strength is running on many platforms, which an app only for macOS does not need, and the goal was a window manager with its own direction. So on 2026-12-22 the project started again in Swift with AppKit and SwiftUI. The first piece was a small window tracker that had to pass one of Spaceman's own test cases: a Ghostty tab that changes its window ID and must keep its place.

What came from Spaceman is mostly knowledge. It had already found out how macOS and apps misbehave, and its regression cases were translated into Swift tests. Some features carried over as ideas:

- Tiles that stay in place when a native tab changes
- Dwindle and columns layouts, floats and the Fullscreen layout
- Original frames that are saved before anything moves, so that windows come back even after a crash

The rest follows a few choices made along the way:

- **It has to work and stay simple.** When a feature needs a hack, it is left to macOS and the limit is documented.
- **Several displays come first.** A window leaves its display only when you move it or the display is disconnected.
- **Workspaces are macOS Spaces.** Spaceman has numbered workspaces and parks hidden windows off screen. A version of that was modeled in Swift and dropped before it reached the app.
- **Keys and snapping feel like Rectangle.** Arrows move windows, HJKL moves focus and everything can be changed.

The Swift code is written with AI agents, OpenAI's Codex and Anthropic's Claude Code, both run through T3 Code. Codex built the tracker and the first preview. Claude Code has done most of the work since. A person sets the direction, makes the product decisions and tests with real windows. What those tests teach is recorded in [macOS behavior](docs/macos-behavior.md), and the reasons for each choice in [design](docs/design.md).

The Rust fork is no longer part of this repository. On 2026-12-24 it was also removed from the Git history, which now begins with the Swift app. Its settings, recovery state and installation are separate from those of the Swift app.

## License

[MIT](LICENSE). The copyright notice of Kit Langton, Spaceman's author, is kept for the test cases and fixtures that come from Spaceman: the regression cases translated into Swift tests and the files in [Tests/Fixtures](Tests/Fixtures).
