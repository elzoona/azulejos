# User guide

Every feature of Azulejos in detail. The [README](../README.md) has the installation, the table of [shortcuts](../README.md#shortcuts) and what happens [when you quit](../README.md#when-you-quit).

- [Tiling](#tiling)
- [Settings](#settings)
- [Menu bar](#menu-bar)
- Layouts: [Main](#main), [Stacked](#stacked) and [Fullscreen](#fullscreen)
- [Apps](#apps) and [floats](#floats)
- [Mouse](#mouse) and [shortcut problems](#shortcut-problems)
- [Spaces and displays](#spaces-and-displays)
- [After a restart](#after-a-restart)
- [Restoring windows](#restoring-windows) and the [log](#log)

## Tiling

Tiling starts when you open Azulejos. It runs until you stop it, quit, or an error ends it.

- A new window normally goes beside the tile with focus.
- When a window is minimized, hidden or in fullscreen, the others fill its space. It returns to its place when you show it.
- When a display is disconnected, its tiles move to another one. They return with it.
- Dialogs, panels and windows that cannot be resized are left alone. So are new windows whose top edge is off every display.
- A window that needs more space than its tile gets it from the others.
- Tiling pauses while the Mac or its displays sleep and while the screen is locked.
- An app that does not answer keeps its place. Azulejos tries it again, less and less often. If moving its windows fails three times in a row, Azulejos tries to put them back and leaves the app alone until you open it again, or turn it off and on in **Settings → Developer**. The [log](#log) has the reason.

If you turn off Accessibility access, tiling stops and the original positions stay saved. Allow access again, and Azulejos restores the windows and goes on.

## Settings

Open **Settings…** from the menu bar.

| Tab | What it has |
| --- | --- |
| **General** | Tiling on and off, windows to restore, opening at login, what happens [when you quit](../README.md#when-you-quit), what the [menu](#menu-bar) shows and the [log](#log) |
| **Layout** | The layout of each display, the default layout, the gap, the [main apps](#main-apps) and the [settings file](settings-file.md) |
| **Apps** | Which [apps](#apps) float or are ignored |
| **Shortcuts** | The keys of every command |
| **Developer** | Where windows would go, without moving them. It can also start with a few apps only, for [tests](building.md#test-real-windows) |

You can also [edit and back up](settings-file.md) the settings as a file.

## Menu bar

Click the [tile](../Sources/Azulejos/MenuTile.svg) in the menu bar to see each display with its layout and windows, floats included. Click a window to bring it forward. A checkmark shows which one has focus. There is none if the focus is elsewhere.

**The button at the end of a row** makes the app float, or tiles it again. It is lit while the window floats.

- It does the same as [Settings → Apps](#apps): the choice lasts, the app appears in that list, and all its windows follow. To float a single window for now, use `⌃⌥⌘F`.
- If a window differs from its app, the button changes only that window. The same goes for the few apps that have no bundle identifier, the name by which macOS knows an app.
- It brings nothing forward and leaves the menu open. It is there only while tiling is on.
- With the keyboard, choose a row with `↑` and `↓`. Then press `Space` for the button or `↩︎` to bring the window forward.

**Settings → General → Windows in the menu** has three choices: **With float buttons**, **Names only** and **Hidden**. The displays with their layouts and all other items stay in all three.

Titles are shortened to 36 characters. If a window has no usable title, the row shows the name of its app, with a number if needed. A click does nothing if the window closed or changed tabs meanwhile. Open the menu again and choose the new one.

| Item | What it does |
| --- | --- |
| **Stop Tiling** | Turns the shortcuts off and puts the windows back |
| **Start Tiling** | Goes on with the saved [places](#after-a-restart) |
| **Waiting to Tile…** | Appears while something keeps tiling from starting. Opens the reason |
| **Review Recovery…** | Appears while windows wait to be [restored](#restoring-windows) |
| **Layout** | Changes the layout of a display or the default |
| **Window Commands** | Acts on the window that had focus before you opened the menu |
| **Reload Settings** | Reads the [settings file](settings-file.md#edit-the-file) after you edited it, also while tiling is off |
| **Quit Azulejos** | Puts the windows back first, unless you want them [left in place](../README.md#when-you-quit) |

## Main

The **Main** layout gives one window three quarters of the display and stacks the others in the rest. On a portrait display the main window is on top and the others are in a row below. For example, a browser keeps its width while terminals come and go beside it.

- When you choose Main, the window with focus becomes the main one. It stays that when you focus another.
- New windows always join the stack, also another window of the same app. The only exception is the first window of a [main app](#main-apps).
- To change which window is main, focus one and press `⌃⌥⌘↩︎`, or choose **Make Main** in the menu under **Window Commands → Move Window**. The two change places.
- Resize the main window with the mouse or with `⌃⌥=` and `⌃⌥-`. It keeps that share, also when it was alone for a while. It gives up some of it only while the stack has a window that cannot be small enough.
- When you close the main window, the first of the stack gets its place. While it is minimized, that one fills in.

### Main apps

Under **Settings → Layout → Main Apps** you can list apps and give each a share, for example Firefox with 75%.

- The first window that a listed app opens on a display with the Main layout becomes the main one, unless the main window is already from a listed app. Each Space counts for itself. When tiling starts, windows that are open then count as new.
- Further windows of that app always join the stack.
- If the app with the main window quits, an open window of a listed app becomes main and stays that when the other app returns.
- You go first: **Make Main** and choosing the Main layout still make the focused window main. If the listed app then quits and returns, its window goes back to its place in the stack.
- The main window has the share from the list while its app is listed. If you resize it, your size stays until a window of another app becomes main. The list does not change. The next time it has the share from the list again. Other windows have the share they had before.
- Changing a share in the list applies at once. Adding an app moves no open window. Use Make Main, or open the app again.
- An app that floats or is ignored has no tile and cannot be main. Settings says so in its row.

## Stacked

The **Stacked** layout puts the windows of a display on top of each other. The one with focus is in front and nearly as large as the display. The others are behind it, each a little further right and down than the one before it, so that a part of each shows.

- Click the part that shows to bring a window to the front, or use the focus shortcuts. Nothing moves or changes size then, because all windows have the same size already.
- The buttons to close, minimize and zoom work in windows behind too. Click beside them.
- New windows go to the last place. `⌃⌥←` and `⌃⌥↑` move a window one place back, `⌃⌥→` and `⌃⌥↓` one further. At the ends they lead to the next display. `⌃⌥⌘H`, `⌃⌥⌘J`, `⌃⌥⌘K` and `⌃⌥⌘L` move the focus the same way.
- Sizes, Balance, Turn and Make Main do nothing here, and the log says why. A window that you drag or resize goes back to its place, unless you take it to another display or to the middle of the top edge for the [Fullscreen](#fullscreen) layout.
- The gap applies to the edges of the display.

**How much shows.** macOS decides which of the windows behind is further in front. A window always shows its top right and bottom left corner, and usually a whole strip at the top and the left, or at the bottom and the right.

- The steps between windows are 28 points, about a title bar. With many windows they get smaller, so that all of them together take at most a sixth of the width and the height. No step is below 10 points.
- Windows that find no place then share the last one, where only the front one shows. The commands **Focus Next Window** and **Focus Previous Window** still reach them.
- On a display with 1424 by 799 points for windows, two windows have 1396 by 771 each, five have 1312 by 687 and twelve have 1193 by 667. From the 15th on they share the last place.
- If a window needs more than five sixths of the display, all windows get that size and the steps get smaller. A window that stays smaller than the others can be hidden completely while one before it is in front.

## Fullscreen

With the **Fullscreen** layout every window of a display covers all of it, up to the gap. The one with focus is in front. Choose it like any other layout, press `⌃⌥↩︎`, or drag a window to the middle of the top edge. It is not the fullscreen mode of macOS, which gives a window a Space of its own.

- It holds for all Spaces of the display, and for windows that open there or that you take there. It stays until you choose another layout, also when all windows close or after a restart.
- `⌃⌥↩︎` again goes back to the layout before, with the same tiles and sizes. New windows get their tiles there in the meantime. If you choose a different layout instead, that arranges the windows anew.
- Taking a window to another edge or a corner also goes back, and that window gets this part of the display.
- The focus shortcuts go through the windows. Sizes, Balance, Turn and Make Main do nothing here, and the log says why.

## Apps

Azulejos tiles every app except those in **Settings → Apps**. **Add App** adds one, running or not, and it floats until you choose something else. The button beside an app removes it, so it is tiled again.

The three choices are **Tile**, **Float** and **Ignore**, as the [README](../README.md#apps-that-should-not-tile) describes. The apps that [float by default](#floats) have their own list there, where you can tile them too. The copy window of Finder and update windows are there as well, with **Tile** and **Float** only.

- You can change this while tiling runs. An app that you set to **Ignore** gets its original sizes and positions back first. If that fails for a window, its original stays saved.
- While an ignored app is in front, the focus shortcuts lead back to a tile. The layout and gap shortcuts still change the tiles.

You can also turn this around, so that only apps set to **Tile** or **Float** are managed. That is `newApps` in the [settings file](settings-file.md), and **Include none** in **Developer** does it too. **Settings → Apps** then says so and offers **Tile All Other Apps**, which keeps the apps you set to **Ignore**.

## Floats

A float leaves the layout and stays where you put it, at any size. It belongs to the display its center is on. If that display is disconnected, the float moves to another one and returns later. macOS has no public way to keep another app's window above all others, so a float can be covered.

**A single window:** `⌃⌥⌘F` floats it or tiles it again.

**All windows of an app:** choose **Float** in **Settings → Apps** or use its button in the [menu](#menu-bar). This changes its open windows once and applies to those it opens later. You can still tile or float a single one with `⌃⌥⌘F`. Apps without a bundle identifier cannot be set to float.

**These float by default:**

- **Calculator, Digital Color Meter, Stickies and System Settings.** Calculator cannot be resized at all, so it only floats. The shortcuts still take it to other displays. System Settings has a fixed width and could not fill a tile. If you tile it or another app like that, its neighbors take the space it leaves. Alone on a display it leaves the rest empty. Windows above or below it get the same width.
- **The copy window of Finder.** It shows the progress of a copy and asks whether to replace a file that already exists.
- **The window in which an app offers an update.** This works for apps that use Sparkle, such as iTerm2.

The last two float while their app stays tiled. `⌃⌥⌘F` tiles a single one. To tile all of a kind, choose **Tile** for it in **Settings → Apps** under **Float by default**. This also changes those that are open. They still float if the app itself is set to float.

**Snapping:** drag a float to an edge of any display, with the same [targets](#mouse) as a tile. It stays a float and the tiles do not change. Drag it away and it gets its previous size back unless you resized it meanwhile. While you drag, an outline shows the result. There is none where the float stays as you drop it.

## Mouse

- Drag the edge of a tile to resize the split.
- Drop a tile in the middle of another one to swap them, or near one of its sides to put it there.
- Drop it on another display to move it there. The center of the window decides, not the pointer.
- Any other move snaps back when you let go.

An outline shows where the window will go. In the [Stacked](#stacked) layout tiles have no sides, sizes or parts of the display, so there only other displays and the middle of the top count.

At the edge of a display, the pointer decides where a tile or float goes. The top includes the menu bar.

| Let go at | Target |
| --- | --- |
| The left or right edge | That half |
| The bottom edge | The lower half |
| The top edge or the menu bar | The upper half |
| The middle third of the top | The whole display, with the [Fullscreen](#fullscreen) layout. Take it to another edge or press `⌃⌥↩︎` to go back to the layout before |
| A corner | That quarter |

The other tiles share the rest. If there are not enough of them, the rest stays empty and the next window goes there. You can also drop a tile on an empty place or move it there with `⌃⌥` and an arrow.

A window that is alone on its display fills it, unless you take it to an edge or a corner. To let it fill the display again, take it to the middle of the top. An empty place closes when all tiles beside it close, or when you choose another layout.

**Turn off the snapping of macOS.** In **System Settings → Desktop & Dock**, turn off tiling by dragging windows to screen edges, or macOS also moves the window. It has one switch for all windows, so it cannot be on for floats only. Turn off dragging windows to the top of the screen to enter Mission Control there too.

## Shortcut problems

**Settings → Shortcuts** says why a shortcut does not work. The others keep working, and you can always stop tiling from the menu.

- **Another app has the same shortcut.** macOS can accept that. Then both apps act on it, and neither can tell. So quit Rectangle and other window managers.
- **macOS has it.** The tab shows a note, and the shortcut may still work. You can turn the one of macOS off in System Settings under **Keyboard → Keyboard Shortcuts**.
- **VoiceOver** uses `⌃⌥` by default. Choose other keys for it or here.
- **Your keyboard has the key elsewhere.** Shortcuts follow your keyboard layout. On a German keyboard `=` is `⇧0`, so press `⌃⌥⇧0`.
- **You need it for typing.** A shortcut that types something on your keyboard, such as `⌥L` for @, is not taken.
- **A password is being typed.** macOS can then withhold keys from other apps. The menu says so until that ends.

Dwindle, Columns, Rows, Main and Stacked can also have a shortcut each, and so can focusing the previous or next window. They have none by default.

## Spaces and displays

Workspaces are macOS Spaces. Azulejos adds none of its own.

| **Displays have separate Spaces**, in System Settings under Desktop & Dock, Mission Control | Result |
| --- | --- |
| On, the macOS default and recommended | Each display has its own Spaces and switches alone. A fullscreen video on one display leaves the others usable |
| Off | A Space covers all displays and they switch together, like virtual desktops in GNOME. A fullscreen window on one display turns the others black |

Log out and in again after changing it.

- **Moving a window to another Space:** drag it in Mission Control. There is no shortcut for this, because macOS offers no supported way for one app to move another app's window between Spaces.
- **Each Space has its own tiles.** They stay as they are while you are on another one. Tiling waits while you switch Spaces or have Mission Control open. Let the desktop settle before you stop or restore. To notice Spaces, Azulejos relies on [private macOS calls](architecture.md#spaces).
- **Windows assigned to all desktops** are not tiled if macOS reports them on several Spaces. To [restore](#restoring-windows) one, assign it to one visible desktop first.

## After a restart

When you quit an app and open it again, its windows return to their display, tile and size, or float where they did. The same happens when Azulejos or the Mac restarts.

- Windows are told apart by size and position, because titles are not saved. Two windows of one app can swap places.
- A window that you close while its app goes on running is forgotten.
- An app has a minute to open its windows again. One that you open later is new.
- A window returns to a desktop only while that desktop is shown. macOS decides on which one it opens.
- Apps you ignore are forgotten.

Azulejos keeps these places in `places.json`, see [other files](settings-file.md#other-files).

## Restoring windows

Azulejos saves the original size and position of each window before it moves it. It restores them when you stop, and when you quit unless you [chose otherwise](../README.md#when-you-quit). A window that it cannot restore keeps its original saved, and **Settings → General** shows how many wait. Once such a window can be reached, stop tiling and click **Restore originals** there.

| Why a window waits | What to do |
| --- | --- |
| It is minimized, hidden or in fullscreen | Show it |
| It is on another Space, or a fullscreen window covers its display | Go to its Space or end fullscreen. Azulejos then tries again by itself. If windows remain, show them and restore |
| Its display is missing | Connect the display again |
| The screen is locked or the desktop is changing | Unlock the Mac and let the desktop settle |
| You closed it, but its app keeps it | Show it again, or quit the app and click **Clear exited apps** |
| Its app answered too late | The window can still move after you stop. Restore once it did, even if the app rounded its size. Azulejos may put it back into its last tile first and keeps the original saved |
| It does not move at all | It can stay in the list until you close it or quit its app. Save your work before that |

A window that was taller than its display allows now comes back a little shorter. The log says so.

**After a crash or if you quit too early.** Open Azulejos again. It waits until the Mac is unlocked and the desktop is settled, tries once to restore the windows of the last time and then starts tiling. If you chose **Leave windows in place**, it goes on tiling without restoring them first. Windows it could not reach keep their originals and are tiled when you show them. Stopping puts them back. Originals of apps that quit meanwhile are dropped.

If a window closed while tiling was off and Azulejos cannot tell what took its place, it tiles the others like new windows. One of them may then stay in its old tile when you stop.

**The recovery file.** The originals are in `~/.config/azulejos/restore.json`. Never delete or replace it while windows wait to be restored.

- If it is damaged or was written by a newer version, Azulejos says which, leaves it unchanged and moves nothing.
- If it disappears while tiling, Azulejos writes it again from memory and stops to restore the windows. If another record is in its place, Azulejos leaves that alone and restores nothing.

[Recovery and limitations](architecture.md#recovery-and-limitations) has the details.

## Log

Choose **Settings → General → Show Log**, or press `⇧⌘L` while a window of Azulejos is in front. To report a problem, click **Copy latest error**.

- Errors name the app when it is known. If a window did not end up where it should, the error has the wanted and the actual size and position.
- If a request to an app failed, the error names the request and the error code of macOS. A window number is only its position in that reading.
- The log has the latest 200 events, newest first. Use **Errors only**, select text or copy a single entry. **Copy all** also copies the rows that are hidden. **Clear** empties it.
- It is kept in memory until you quit, also when you close its window. Azulejos writes no log file.
