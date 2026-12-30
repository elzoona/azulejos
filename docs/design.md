# Design for a complete tiling manager

For a worked example, start with the [Swift walkthrough](swift-walkthrough.md).

These are the reasons behind Azulejos’s design. See [architecture](architecture.md) for implementation details and the [roadmap](roadmap.md) for progress and open checks.

**What matters most.** It has to work, stay simple and be good with several displays. When a feature needs complicated code or a hack, leave it to macOS and document the limit until there is a better way.

The Rust app is the source for macOS behavior. It is kept outside this repository in `~/git/spaceman`. Read the code and its [reported cases](https://github.com/anomalyco/spaceman/tree/be3ad967e62a3dee2e34f77c131dc6d9a55ddbfc/src/app/tests/reported) before writing the Swift version of a rule. Issue numbers such as #410 refer to its comments. Carry over the reason for a rule, not its code.

## Order of work

1. Qualify automatic tiling and the W3 Spaces behavior and the remembered places of W4 with P2 and T4.

Every write to a window goes through a [move batch](architecture.md#move-batches).

## Shortcuts

Arrows act on windows and letters move focus. The window keys come from Rectangle's recommended set, so an action keeps its keys. Commands that Rectangle does not have use ⌃⌥⌘. The [README](../README.md#shortcuts) lists all of them, and all can be changed.

Chosen on 2026-12-23 after comparing the defaults of others, read from their sources that day. GNOME is GNOME Shell without extensions. ⊞ is the Super key, and Alt is written as ⌥.

| Action | Rectangle, recommended | GNOME | Tiling managers | Here |
| --- | --- | --- | --- | --- |
| Focus in a direction | None | None. ⌥Tab switches | AeroSpace ⌥HJKL, Sway ⊞HJKL or arrows, Pop Shell ⊞HJKL or arrows, the Rust app ⌥HJKL | ⌃⌥⌘HJKL |
| Move in a direction | ⌃⌥ arrows, to half the screen | ⊞← and ⊞→, to half the screen | AeroSpace ⌥⇧HJKL, Sway ⊞⇧HJKL or arrows | ⌃⌥ arrows |
| Send to another display | ⌃⌥⌘← and ⌃⌥⌘→ | ⊞⇧ arrows | Pop Shell ⊞⇧← and ⊞⇧→ | ⌃⌥⌘← and ⌃⌥⌘→ |
| Fill the display | ⌃⌥↩ | ⊞↑ | Differs | ⌃⌥↩ |
| Larger, smaller | ⌃⌥= and ⌃⌥- | None | AeroSpace ⌥= and ⌥- | ⌃⌥= and ⌃⌥- |
| Switch workspace | None | ⌃⌥← and ⌃⌥→, ⊞PageUp and ⊞PageDown | Differs | macOS: ⌃← and ⌃→ |
| Move to another workspace | None | ⌃⌥⇧← and ⌃⌥⇧→, ⊞⇧PageUp and ⊞⇧PageDown | Differs | By hand, see [workspaces](#workspaces) |

- **⌃⌥⇧ with arrows is not used for focus.** Rectangle makes a window full height with ⌃⌥⇧↑, its older set also resizes with ⌃⌥⇧← and ⌃⌥⇧→, GNOME moves windows between workspaces with them, and macOS tiles windows with the same keys and Globe.
- **⌃⌥ arrows switch workspaces in GNOME** and move windows here. Rectangle's meaning wins, because this runs on a Mac.
- **⌃⌥HJKL without ⌘ is not used.** The clipboard manager Maccy can use ⌃⌥H, and Rectangle moves windows to the lower corners with ⌃⌥J and ⌃⌥K.
- **⌥HJKL without ⌃** types characters on many keyboards, also on the American one.
- **Focusing the next or previous window** has no default. ⌥Tab is left free for other apps that do this.

A new default must keep to arrows for windows and letters for focus, and avoid Rectangle's other ⌃⌥ letters and the shortcuts of macOS.

## Starting

Since the beta of 2026-12-24 Azulejos tiles all apps as soon as it is open, like other window managers. Before, it asked for the set of apps and for a confirmation that other managers are off. That fits a test, not daily use. The check for other managers is now made by the app. The old way stays in the Developer pane for tests with a few apps. Quitting still restores the original frames, because an app that rearranged everything should also undo it.

## Floats

A float is a window that is excluded from the layout. There is one such state. Pinned windows were removed on 2026-12-23. The name suggests a window fixed in place, and the only difference was that commands ignored it.

Since 2026-12-24 an app can be set to float. The rule decides about new windows and changes the open ones once. It does not hold on to them, so ⌃⌥⌘F still works for each window. Only small Apple apps float by default: Calculator, Digital Color Meter, Stickies and System Settings. Password managers and launchers are a matter of taste, so the user decides about them in Settings.

System Settings was added on 2026-12-26. It cannot be as wide as a tile, which left an empty strip on the display. As a tile it would also resize the other windows each time it opens and closes, and most people open it briefly.

Since the same day the neighbors of a tile take what its window cannot fill. So **Float** and **Tile** in Settings → Apps are the choice for such an app, and no other setting was added. A default that a version adds also applies to saved settings, once. It is written to `settings.json` at launch, because the file is the source of truth. Before, a saved list was never changed, so only new users would have had it.

Floats snap to edges like windows do in macOS and Rectangle. This is our own snapping. The one of macOS has a single switch for all windows, so with it on, macOS would also move the tiles.

The update window of Sparkle floats in every app since 2026-12-27. Only the name that Sparkle gives its window counts. Titles depend on the language, and a guess by size or buttons could float windows that should be tiled. Rules for single windows (U1) can use the same identifier.

The copy window of Finder floats since 2026-12-30, because it opens for a moment and would resize the tiles twice. It is known by its name in Finder alone. Each of these kinds has a row in Settings → Apps, so that nobody is bound to our choice. The file lists the kinds that are tiled, not those that float, so a new kind needs no second list like `knownFloats`.

## Empty places

Since 2026-12-24 a tile can also have a half or a quarter when nothing else is on the display. The tree then keeps the rest empty and the next window goes there. The alternative was to turn such a tile into a float, but then the next window would cover it.

The top edge gives the upper half, like every other edge gives its half. The middle was suggested as the anchor. It is the middle third of the top edge that fills the display, because the middle of the display itself already means swapping with the tile there.

## Layouts

Each display has its own layout, decided on 2026-12-23. Its Spaces share it, so there is one choice per display and nothing to set up for a new Space. A display without a choice follows the default. The layout shortcut targets the display with focus. The gap applies to every display.

**Main**, decided on 2026-12-25, keeps one window large, such as a browser beside a few terminals. The main window has 3/4 rather than half, because that was the wish. Its place belongs to the user: focus, new windows and other windows of the same app never change it. It is a rule for the split tree like the other layouts, not a second way to compute frames, so edits and recovery stay the same. Copying the layouts of AwesomeWM was considered and dropped. **Make Main** uses ⌃⌥⌘↩, which Rectangle leaves free and which is close to the ⌃⌥↩ for Fullscreen.

**Main apps**, decided on 2026-12-25, make a browser the main window without a command each time. The list decides only when a window opens, so it never works against Make Main. A share changed by hand is about this window for now and not a new setting, so the list keeps its number and applies it the next time. The range is 50% to 90%: below that it is not the main window, and above it the stack is of no use.

**Stacked**, decided on 2026-12-25, makes the window with focus as large as possible and leaves a strip of each other one to click. The windows never move when the focus changes. Giving the front window a place of its own was considered and dropped, because every click would then move several windows. So all have one size, and which corner of a window shows depends on what macOS has in front of it. See the [comparison](architecture.md#stacked-layout). The steps have no setting, and the limits of a sixth and of 10 points are choices, not measurements.

**Fullscreen**, decided on 2026-12-26, is a layout of the display. Before it was a switch beside the layout, one for each Space. A display could then say Dwindle while every window covered it, and the switch stayed on for windows that opened much later. Now there is one answer to how a display is arranged, and every place that shows the layout gives it. The price is that it holds for all Spaces of the display, like the other layouts. ⌃⌥↩ still goes back to the same tiles, because it is used for a short look at one window. Ending it when a window is dropped on the display was considered and dropped: a layout stays until the user chooses another one.

## Workspaces

Each display has one fixed workspace. A window never changes display on its own. It moves only when the user moves it, or while its display is disconnected, and then it returns. Opening or closing a window rearranges only the display it is on.

A new window opens on the display with focus. Decided on 2026-12-24, because iTerm2 often chose another display. It holds for every app, so that there is one rule. An app that remembers its display then opens where the user is. See [new windows](architecture.md#new-windows).

Directional focus, tile moves and window cycling can cross displays.

Shared workspaces that span all displays, like virtual desktops in GNOME, are macOS Spaces with "Displays have separate Spaces" turned off. This was chosen on 2026-12-23 to keep the manager simple. Azulejos has no workspace mode of its own, hides nothing and needs no parking. Separate Spaces stay on, because otherwise a fullscreen video turns the other displays black. That is the main setup to build and test for. The [Spaces implementation](architecture.md#spaces) tracks arrangements in both configurations. The automatic loop waits for detected transitions. P2 and T4 still need to verify that behavior on real displays.

Sending a window to another Space has no public API, so there is no command for it. The user drags the window in Mission Control. Private calls have stopped working in past releases. Holding the title bar while macOS switches Spaces moves the pointer and is not confirmed on macOS 27.

## Remembered places

The built part is in [architecture](architecture.md#remembered-places). The reasons:

- **The tree itself is kept, not a frame per window.** A window that returns to its leaf gets its split, share and neighbors back with no code of its own. It is the same thing as a minimized window.
- **One mechanism for all three restarts.** An app that exits, Azulejos that quits and a Mac that restarts all leave places that wait for a window.
- **A window that nothing is known about counts as new.** Decided on 2026-12-27. After a start it can be unknown whether a window is the next tab of one that closed. It is tiled like a new one, because a window that is ignored is not intuitive. The cost is that it may stand in one of our tiles, which is then saved as its original, so Stop leaves it there. Dropped were setting aside the whole app or only that window, a button for the user to decide, and giving it the original of the closed one, which could stack several windows in one place. The record now has the last place of each window, so the case is rare.
- **No titles.** Two windows of the same size can swap their places. That is the price of saving nothing private.
- **Limits of time and number.** The 60 s and 10 s come from the Rust app and the 50 places are a guess well below what a [worker thread can save](architecture.md#remembered-places). They were confirmed on 2026-12-24.

## Releases

Decided on 2026-12-29. Previews are disk images on GitHub Releases, not files in the repository, because Git keeps every version of a file for good. They are signed ad hoc, which is free and which Apple silicon needs at least. The cost is that macOS blocks the first launch, and that Accessibility access can be lost with each update. Signing them with the local certificate would only help with the second, and its private key would have to be stored on GitHub. Notarization solves both but needs a paid Apple account. It comes before Azulejos is offered to more people. The workflow only makes a draft, so nothing goes out before a person has tried it.

## Testing on real windows

Automated work uses fakes. Agents never start a session on real windows. Tests with everyday apps are done by hand, starting with a few apps included. See the [walkthrough](../README.md#test-real-windows).
