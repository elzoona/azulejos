# Azulejos architecture

New to the code? [Follow a window through the Swift implementation](swift-walkthrough.md), then use this page as a reference.

The root Swift package has two products. AzulejosCore provides the deterministic tracker, layouts, the automatic session and move batches with an injectable recovery journal. Azulejos hosts the AppKit lifecycle and SwiftUI controls. The disposable Test Windows app is built separately by `scripts/build`. Neither app depends on the Rust reference.

The app icon and website share [one ceramic tile](../site/tile.svg). [BuildIcon.swift](../Tools/BuildIcon.swift) renders ten PNGs for the bundle’s Azulejos.icns and the build exports the largest as `.build/app/Azulejos.png`. The 18-point menu template uses the [four open petals and corner dots](../Sources/Azulejos/MenuTile.svg) on a transparent background, copied as a SwiftPM resource and into the signed app’s `Contents/Resources`.

## Snapshot and layout

Previews read every included app, one after another, on a background worker. The preview skips AX snapshots of excluded apps. The system window list can still contain their metadata. Releasing an app or restoring saved originals can require another AX connection. The host takes its display snapshot on the main actor and converts visible frames to Accessibility coordinates using the primary screen's upper edge. AX objects stay within one synchronous worker operation. [Excluded windows](#excluded-windows) lists which windows are eligible. The adapter dynamically resolves the private `_AXUIElementGetWindow` symbol and fails closed when unavailable.

Process identity combines PID and launch time. An app without a [launch date](macos-behavior.md#quitting-and-launching-apps), such as Finder, gets the time at which the kernel started its process. The [Ghostty replay](../Tests/Fixtures/ghostty-tab-replacement.json) exercises a physical ID change within one slot. A unique missing slot can transfer to a unique focused candidate at matching geometry when tab matching is enabled and the old window is not reported onscreen. Even after the slot settles, a surface still at the same frame cannot donate its original to a new neighbor. If releasing an app fails, its unresolved slots wait outside the layout. The next complete read after re-enrollment reconciles those identities before inserting new windows. Incomplete observations do not advance retirement. The fourth complete miss retires a missing slot. During automatic tiling a miss counts only when its read starts at least 400 ms after the last counted one ended, so frequent reads cannot shorten this period. This slow way is for windows that are still on screen, or when the window server does not answer. See [closed windows](#closed-windows) for the usual one. An explicit process termination retires its slots immediately. The host takes snapshots on demand or in a serialized loop during automatic tiling.

A new window that appears exactly on a managed one waits 400 ms, because an app can list both tabs for a moment while it changes them. If the managed window leaves, the new one is its tab. If both stay, it gets its own slot. This also delays a real new window that opens at the same frame.

### Closed windows

A read also asks the window server which windows of the app are on screen, and where. If a missing window is still on screen, the app has only left it out, and it takes four misses. If it is gone or off screen, a second read that starts at least 75 ms after the first one ended confirms it, and its neighbors fill the space. It takes 300 ms if the app has another window off screen at the same corner that is not managed, because that can be a tab about to take its place. The loop repeats the read by itself without waiting for the settle period.

If the app lists no window at all, the list says less, because its windows can also be on another Space:

| What the window server says of the last window | Effect |
| --- | --- |
| It does not exist any more | Confirmed after 75 ms, as above |
| It exists, off screen and on no Space | Confirmed after 300 ms. With another window of the app off screen at the same corner, which can be its next tab, it takes four misses |
| Anything else, such as still on screen, on a Space that no display names, or no answer about Spaces | The slot stays. The app is read every 75 ms for a second, and then only by the usual events and polls |

A closed window fades out after its notification arrived, so the first read often still finds it on screen. Without the closer look nothing asked for another read, and the neighbors waited for the next poll, 2 to 5 s later. If the app kept the closed window, they waited until it opened another one (B35).

From the close to the last write, simulated with reads and writes that take no time. A rest of up to 200 ms, or 400 ms after a write, can come first if a pass has just ended:

| Situation | Time |
| --- | --- |
| The window is gone at the first read | 50 ms until the burst of events ends, then 75 ms |
| It takes 200 ms to leave the screen | 275 ms |
| The same for the last window of an app, which keeps it | 500 ms |
| The notification is lost | Up to the next poll, 2 s with 8 apps and 5 s with 20 |
| The neighbor does not answer | Its next [retry](#observation-loop), 400 ms later and then twice as long each time, up to 30 s |

Clicking the close button delays passes only until 100 ms after the button is released. See `ClosingTests.swift`, `theNeighborFillsTheSpaceSoonAfterTheClose`.

A window ID that returns within the settle period of the same process launch is treated as the same window. macOS offers nothing to tell a reused ID from a window that was briefly missing. After a confirmed close the ID gets a new slot. A saved original under that ID is kept, because a returning window is far more likely than a reused ID. A different launch never inherits slots.

## Excluded windows

`Exclusion.classify` checks AX attributes and window level. The adapter also filters by Space. The adapter reads the attributes and reports every window it can identify as eligible with a frame or excluded with a reason. During observation, a failed required window read fails the app snapshot. Focus is optional. Panels without a distinct ID can be skipped. During restoration, the adapter tolerates individual read failures so other windows can still be restored.

| Reason | Source | Siblings |
| --- | --- | --- |
| Hidden | `AXHidden` on the app. Covers all its windows, listed or not | Fill at once |
| Minimized | `AXMinimized` | Fill at once |
| Fullscreen | `AXFullScreen` | Fill at once |
| On another Space | The window server names a Space that no display shows | Stay on that Space |
| On every Space | The window server names several | Fill at once |
| Auxiliary | Any subrole except a standard window, or a known nonzero window level | Stay |
| Modal | `AXModal` | Stay |
| Fixed | Position or size cannot be set. One that can only be moved [can float](#floats) | Stay |

A window that was never managed gets no slot, so dialogs do not disturb the tiles. A managed window that becomes excluded keeps its slot, home display and first original. Its tree position normally survives unless a later edit displaces it. For the last three reasons (auxiliary, modal and fixed) it is still visible in its tile, so siblings filling that space would cover it.

The slot lasts as long as the window does, with no time limit. If the window then leaves every list, the usual settle period confirms the close. Accessibility lists only the current Space, so the adapter also asks the window server which windows exist (`CGWindowListCopyWindowInfo`, IDs, owners and levels only). It includes background tabs and closed windows that an app keeps, so it cannot prove a window is open. It is used in two cases: a hidden, minimized or fullscreen window, or one on another Space, that is not listed is kept, and when no eligible window is listed at all, a slot counts a miss only if its window is on no Space, see [closed windows](#closed-windows). Without the private calls for Spaces, a window that an app keeps after closing it can still hold an unseen slot until another window appears.

Excluded windows are omitted from tiling. Before a write the adapter rechecks AX eligibility using the window level from the snapshot. It checks both the observed and fresh Space membership, including for rollback and restoration. If a window becomes excluded during a pass, the writes to its app in that pass are undone and the app is read again soon. Restoration retains entries for exclusions the backend reports. Even a bound window waits if it belongs to multiple Spaces, a fullscreen Space or a desktop that is not showing. It never unminimizes a window or leaves fullscreen. The Activity Log records a count per reason.

Known limits: a tab selected while its group is fullscreen returns as a new tile at the end. Browser popups that present themselves as standard windows are tiled until there are app rules (U1).

A window outside every display that was never managed is ignored, because apps keep helper windows there.

## Layout

`Arrangement` keeps one requested [Tiling](../Sources/AzulejosCore/Tiling.swift) for each `Home`, which is one desktop of one display. A Tiling is a [split tree](../Sources/AzulejosCore/LayoutTree.swift) of slot IDs with learned minimum and maximum sizes beside it. The tree works with slot IDs and geometry. [Snap](../Sources/AzulejosCore/Snap.swift) represents empty places with negative leaf IDs. They participate in sizing and gaps but produce no window writes. It normally retains tiled slots when windows are minimized, a different Space is shown or the display is disconnected. Floats and slots displaced by an [edit](#edits) stay outside the tree.

What is on screen is derived from the requested trees and never written back. Slots that are set aside are left out. Slots whose home display is away follow the tiles of another display. So a window that returns finds its place, and a display that returns finds its tree. A slot's home is the display with the greatest overlap when the slot is new, unless it is a [new window](#new-windows) that follows the focus. macOS can give a reconnected display another ID, so the host maps display UUIDs to the first ID it saw.

On its display, a new window fills an [empty place](#snapping) if there is one. Otherwise it goes beside the tile that had focus last there. If the new window itself has the focus, the one before it counts. Dwindle is the default. The [Main layout](#main-layout) differs.

### New windows

A new window goes to the display that had the focus before it, whichever app that was in. [Opening](../Sources/AzulejosCore/Opening.swift) decides this once, when the window is first seen, and a discarded pass keeps the decision. The window behind the new one in the front to back order of the window server is the one that had the focus. This also works for apps that are not managed, and none of them is read. Windows of apps without a Dock icon and those under 100 points do not count.

These stay on the display where they open:

| Window | Reason |
| --- | --- |
| Of an app that does not have the keyboard | The user is doing something else |
| There when tiling starts or when its app is included | It is not new |
| Shown again after it was minimized, in fullscreen or on another Space | It is not new |
| One of several in the first read of an app that was launched meanwhile | The app restores what it had |
| Under the pointer less than 3 s after the button was down | A tab that was dragged out stays where it is dropped. The app needs time to open the window and to answer |
| Opened with no other window on screen, or while the display with focus shows a fullscreen window | There is no display to follow, or it would be covered |

A [remembered place](#remembered-places) comes before all of this. The Activity Log names the display and the reason for every new window.

Each display has its own layout, which all its Spaces share, or follows the default. Changing it rebuilds the trees of that display in their current order and leaves the others alone. `LayoutSettings` keeps the choices by `Display.key`, the UUID that macOS gives a display, since its ID can change. A display that is away keeps its trees. If its layout changed meanwhile, they are rebuilt when it returns. Its guests elsewhere follow the layout of the display they are on. A layout shortcut is about the display with focus, which only a pass knows. The pass reports the display in `Report.resolved`, and the host then saves it. These rules come from the Rust app:

| Rule | Reason in the reference |
| --- | --- |
| Dwindle splits the focused tile along its longer side, using the frame it shows, not the one requested | #410 |
| Splits that Dwindle chose are marked and may turn when their container changes shape. Splits the user made never turn | `auto_axis` |
| A tile left alone in a split that the user made keeps that direction for the next window | #611 |
| Columns and rows insert beside the focused tile as equal siblings | Columns layout |
| Removing a tile gives its space to its siblings and collapses single-child splits | `retain.rs` |
| A size the app refuses becomes the minimum of that window. Siblings give up what they can spare | #413, #492 |
| A minimum is capped at the usable area, or it could never fit | `minimums.rs` |

Frames are whole points and neighbors share exact seams. The sum of tiles and gaps equals the usable area. If minimums cannot all fit, windows stay reachable: every tile keeps its top-left corner on its display.

### Main layout

[MainLayout](../Sources/AzulejosCore/MainLayout.swift) decides how tiles come and go when one of them is large. The tree is an ordinary one, so [edits](#edits), [snapping](#snapping), gaps and [refused sizes](#refused-sizes) work as in every layout. `Tiling.main` has the slot of the main tile and its share beside the tree, because a tile docked across the top would otherwise look like the main one, and alone it has no share.

| Situation | Effect |
| --- | --- |
| The layout is chosen | The tile that had focus last on each desktop becomes the main one, with 3/4 along the longer side of the display. Tiles that are set aside do not count |
| A window opens | It joins the stack beside the focused tile there, or at its end. If a tile shares a split with the main one, it halves only its own space |
| The user resizes the main tile | The tree has the new share. It is noted when tiles come or go, so it survives the main tile being alone. A size changed inside the stack never writes a share that a refused size took |
| The main tile closes | Another tile in its part keeps that, such as after a snapped quarter. Otherwise the first of the stack gets its place |
| It is minimized, or waits for its app | The view on screen has the first of the stack in its place. The requested tree keeps it. Sizes changed meanwhile go to the places on screen |
| A tab changes | The slot is the same, so nothing happens |
| Two tiles change places | The one that is now in the main place is the main one. **Make Main** is this swap |
| A window is floated, or sent to another display | It is no longer the main one. It joins the stack when it returns by a command |
| The outermost split is turned | The main tile keeps its share of that split |

The stack is what shares a split with the main tile: the innermost one along the longer side of the display, or after a turn the innermost of all. `places.json` has the tile as `"main": {"slot": 7, "share": 0.75}` in `tiles`. A share outside 0 to 1 or a slot that is not in the tree makes the file invalid. See `MainLayoutTests.swift`, where `newWindowsNeverTouchMain` edits 100 random trees.

#### Main apps

[MainApps](../Sources/AzulejosCore/MainApps.swift) puts windows of listed apps in the main place. `LayoutSettings.mainApps` has the list. The command `mainApp` changes it, so a change takes the same way as a layout or a gap, also when a pass is discarded. While another window manager runs, the queue keeps every command for which `Command.isSetting` holds and drops the rest.

| Rule | How |
| --- | --- |
| Only a window that opens can take the place of an open one | `Arrangement.update` knows which slots had no home before. Moves between displays or Spaces, floats that return and windows that are shown again do not count |
| Only the first tile of an app on a desktop | Any other tile of that app there rules it out, also a minimized one. Floats do not count |
| Not if the main window is of a listed app | Unless that one is a place that waits for its app. A saved order survives a login where the apps start in turn |
| The place of an app that quit does not wait for it if a listed app has a window there | That window becomes main at once, so the other app returns to the stack. It does wait if the user chose it over the listed app |
| Several at once | The one with focus, then one that is visible, then the first in the tree |
| What the user chose goes first | `MainTile.over` has the apps that were listed when the user chose the main window. A window of these that returns to its place in the stack stays there. One added later is not in it |
| The share | `MainTile.rule` is the app and percent that were applied, and `usual` the share before that. Only a difference changes the tree. So a share changed by hand stays while the rule does, and `usual` returns when another app is main |

A window that fills in for a minimized main one keeps the share of that. `places.json` has these three in `main` if they are set. Earlier versions ignore them, and drop `mainApps` from `settings.json` when they save it. See `MainAppsTests.swift`.

Earlier versions refuse `settings.json` and `places.json` with the layout `main`. The first keeps tiling off there, and the second costs the remembered places. The recovery record is the same.

### Stacked layout

[Cascade](../Sources/AzulejosCore/StackedLayout.swift) computes the frames of the Stacked layout. All windows have the same size, and each place is a step further right and down than the one before it. The tree is one flat split that only has the order. `Tiling.isStacked` says so, and is set by `sync` from the layout of the display, so neither file has it.

The z-order is not ours. macOS raises whatever gets focus, and no public call orders windows of other apps without that. So the windows behind can be in any order, and the place of each has to work in all of them.

| Shape | For every order of 2 to 6 windows, the least that a window shows |
| --- | --- |
| **Same size on a diagonal (chosen)** | A square of 28 points, or 26 with six windows on 799 points of height. The windows before it end above and to the left of its bottom left and top right corners, and those after it start below and to the right. So these two corners always show, each one step wide and high. Rounded corners take a little of that |
| Steps in one direction only | Nothing. A window between two others is covered by them |
| Nested, with one corner in common and the first the largest | Nothing. The first covers all others |
| The window with focus gets the front place and the others are arranged behind it | The same as the diagonal, because it is one. In the usual order whole title bars would show. Not chosen: every click would move and resize windows that nobody touched, a write under way could meet the next change of focus, and two windows that take the focus from each other would move without end |

So the places depend only on which windows there are and in which order they were opened. A change of focus writes nothing and needs no pass, and Azulejos raises a window only for a command. `everyWindowShowsAPlaceToClickInEveryOrder` goes through all orders. With places straight below each other, or with one corner in common, a window is hidden completely in some order. `World.check` tests the steps after every pass of every test.

| Rule | Reason |
| --- | --- |
| A step is 28 points | About a title bar |
| All steps together take at most a sixth of the usable width and height. Each direction divides its own | The front window keeps at least five sixths in both |
| No step is below 10 points. Windows after that share the last place, where they cover each other | Less is hard to hit. It is also more than the 2 points by which a tab may differ from the window before it and the 8 of a [remembered place](#remembered-places) |
| A new window goes to the last place, not beside the one with focus | All others then show their title bars |
| All windows get the largest size that one of them needs, and the steps share what is left. A size up to half a step larger than asked is left alone | A larger one would cover the corners of others. A terminal that rounds up would otherwise resize every window. If the size does count, it is given exactly, so that the terminal does not round up again, and a few points at the right or bottom can stay free |
| A size that a window refused counts only for the same windows in the same space. When one comes or goes, or the gap or layout changes, all are asked again | What a terminal rounds up at one size is not its minimum. A stack of terminals would keep the size of the first and have no strips. A window that really needs more costs a second round of writes then |
| If a window needs all of one direction, the steps go only the other way | The limit above applies then: one between two others can be covered. If it needs all of both, they share one place |
| `Navigation.stacked` has the display, as with the Fullscreen layout. Directions go through the order, and so does a move, which swaps two places | Frames that lie on each other have no neighbors |
| Resizing, Balance and Turn are refused with a reason. **Make Main** is, because there is no main window | They change shares, which a stack does not have |
| Snapping to a half or a quarter and dropping on another window change nothing. The middle of the top edge is the Fullscreen layout. Another display takes the window to its last place | There are no parts or sides |

When a window comes or goes the steps can change, so each window is written once. A window that keeps a smaller size than asked has its bottom left and top right corners inside its neighbors. One before it can then hide it. Only the keys and the menu reach it.

Earlier versions refuse `settings.json` and `places.json` with the layout `stacked`, like `main`, and `settings.json` with `fullscreen`. See `StackedLayoutTests.swift`.

### Spaces

[Spaces](../Sources/Azulejos/Spaces.swift) asks the window server which Space each display shows and which one each window is on. It uses private calls that only read. If the connection, display list or window membership lookup is unavailable, Azulejos falls back to one Space. Losing only `SLSManagedDisplayIsAnimating` disables direct slide detection. Space notifications and the overview check still work independently.

| Situation | Effect |
| --- | --- |
| A Space is not shown | Its windows keep their slots, tiles and originals and are not written |
| A window is on another Space of its display | Its tile goes there |
| A window is on another display after Mission Control was open, or on a Space that is not shown | The user took it there, and its tile follows |
| A window is too large for its tile, so most of it is on the next display and macOS counts it on the Space there | It stays at home, as long as its corner is where its tile was shown last and its display still has its Space. Taking it to another Space in Mission Control still moves it |
| A window is on another display in any other case | It is put back, because tiles never change display by themselves |
| A Space is gone | Its tiles go where macOS put the windows |
| A display shows a fullscreen window | Nothing is placed, sent, docked or restored there. The other displays go on |

With "Displays have separate Spaces" off all displays have the same Spaces, and the same rules apply.

### Refused sizes

After each readback the session learns sizes larger than asked, arranges again and writes what changed. A pass does this at most `max(3, tiles + 1)` times, because each round can reveal the minimum of another window. Minimums are cleared when the displays change.

A window can also stay smaller than its tile, like System Settings. The other tiles of its split then share what it leaves, in proportion to their sizes. `Tiling.maximums` has these limits and `Split.lowered` applies them. As with minimums only the tree on screen changes, so the requested shares return with the next window.

| Rule | Reason |
| --- | --- |
| A window has a limit if it is more than 40 points short, twice for the same target and with the same size, at least 400 ms apart. Once it fits another target, the count starts again | A slow app or macOS can leave a window short for a moment, and terminals round down |
| A window that had its size and shrank within a second has a limit at once | Its app corrected it |
| A minimum counts more than a limit | An overlap is worse than empty space |
| Tiles above each other are as wide as the one that can fill the least, unless another needs more. The same goes for heights of tiles beside each other | Until 2026-12-26 the widest counted. System Settings above iTerm2 then left a strip, and Firefox beside them could have used it |
| If all tiles of a split have limits, the rest stays empty. So does the rest beside a lone tile | Nobody can use it |
| A limit is dropped when the user makes the tile larger, with Balance too, when the window grows past it within a second of a write, and when the displays change | It can be out of date. A window at its limit is never asked for more by itself |
| Fullscreen and Stacked have no limits | Tiles overlap there, so nobody would get the space |

See `LimitTests.swift` and `whatAWindowCannotFillGoesToTheOthers`.

`Answers` remembers what each window did with its last frame, so no window is written forever:

| Case | Answer |
| --- | --- |
| The app keeps another size | Accepted for this target. It is not written again until the target changes. If the window fits another target in between, it is asked again |
| A width or height stays exactly as it was, 3 to 15 points off | It may ignore small changes, like Firefox. In the same pass it gets a size 100 points smaller and the target again. If that does not help, the window is not asked that way again until the displays change, because a terminal would flicker at every change. Each step is a batch of its own. In one move the recovery record named only the last write, and a late one lost its original in `everyInterruptionOfAStackIsRecoverable` |
| A terminal rounds up to its character grid, by at most 40 points | Learned, but never a reason to stack tiles. A small overlap is better |
| The size changes within a second, at the same position | A late answer. It is learned and not fought |
| A window from another display arrives smaller than asked | macOS may have limited it to the old display's height (#428). It is asked again after 400 ms |
| A window leaves its frame again after three writes in quick succession | It is left alone until five seconds pass without a write |

### Snapping

[Snap](../Sources/AzulejosCore/Snap.swift) is a half, a quarter or the whole display. The pointer picks it: a side or the bottom gives that half, 40 points from a corner its quarter, the middle third of the top the whole display and the rest of the top the upper half.

A tile can get a part with nothing to fill the rest. Then the tree keeps an **empty place**, which is a leaf with a negative ID. It takes part in sizes and gaps like a tile, but has no window. Rules:

| Rule | Reason |
| --- | --- |
| A new window fills the largest empty place, in every layout | The user made room for it |
| Without empty places a snapped tile leaves its place to the others, and they share what it does not take. At a corner it shares its half with the outermost tile there | The display stays full as long as there are tiles for it |
| With empty places the others stay where they are if the part is free | The user is placing windows one by one |
| If the part is not free, the empty places go and the others share the rest | Nothing overlaps |
| An empty place goes with the last tile of its split, and all go when the layout is chosen again | No hole is left behind that nobody asked for |
| It gives way to a window that is too large for its part | The window would reach past the display |
| A minimized window, or a [place that waits](#remembered-places) for its app, that would change the result loses its place in the tree. It is placed like a new one when it returns, which fills the empty place. It is not saved meanwhile | The tile looks alone, so it has to be snapped like that |

Moving a tile by key and dropping it in an empty place treat that place like a neighbor.

### Edits

Commands and gestures change the arrangement in [Editing](../Sources/AzulejosCore/Editing.swift), always starting from what is on screen.

| Situation | What an edit changes |
| --- | --- |
| Every tile is on screen | The tree of the display |
| Some windows are minimized or hidden | Normally their places and shares stay in the tree. If a hidden slot would displace a requested vacancy, the visible edit wins and the displaced slot is placed afresh when it returns |
| Guests from a display that is away are shown | A copy beside the trees. When the displays change the guests return to the places they had, and the display keeps what was done to its own tiles |

**Fullscreen** is a layout in `LayoutSettings`, but it has no tree. The arrangement keeps the tree of the layout before (`LayoutSettings.beneath`) and `Arrangement.view` marks it as covered. New windows still get their places in it. So going back to that layout finds the same tiles and sizes, and only a different one rebuilds them. `before` and `usualBefore` have the layout to return to for each display and for the default, and are saved as `beforeFullscreen`.

⌃⌥↩ is resolved to a layout by a pass, like the other shortcuts for the display with focus. A tile that is dropped at the top or taken away from there changes the setting too. The pass reports that in `Report.dropped`, and the host takes it over only if the pass counts. After a discarded pass the gesture is followed again.

`Navigation` finds where a direction leads from the frames on screen:

| Rule | Reason in the reference |
| --- | --- |
| Neighbors on one side are chosen by shared edge, nearest first, then most recent focus | #525 |
| A direction with no tile left on this display goes to the nearest display that way, then its closest tile | #356, #396 |

### Floats

A [float](../Sources/AzulejosCore/Floating.swift) is a slot without a tile. The session reads it like any other window and follows where the user puts it. Its display is the one its center is on, also when the center is behind the menu bar or the Dock (#393). It is written in four cases only: a command sends it to another display, the user drags it to an edge or away from one, its display goes away, or its display returns (#405). Each time it is written until it arrives once, and then left alone. While its display is away its place there is kept, even if the user moves it meanwhile. When the displays change macOS moves windows itself, so frames seen then are not taken for a wish of the user.

A window that can be moved but not resized, like the one of Calculator, floats if its app is set to float. The adapter lists it as fixed and names it in `WindowConnection.fixedSizes`. `Evidence.admitting` makes it eligible only for a floating app, so About windows and installers of other apps stay alone. `Arrangement.fixed` remembers it: it never gets a tile, not with ⌃⌥⌘F and not when the rule ends, and is not snapped to edges. It is moved without a resize, which would fail. One that the user tiled while it could be resized floats again where it is. See `aFloatThatCannotBeResizedGoesToOtherDisplays` and `aTileThatCannotBeResizedAnyMoreFloats`.

A float that is dragged to an edge of a display is snapped to the same [parts](#snapping) as a tile. It has the gaps of the tiles and stays outside the tree. It remembers the size it had and gets it back when it is dragged away, unless the user resized it meanwhile. An app that keeps a larger size is moved back inside the display once.

A float keeps its first original, and stopping restores it. The next start puts it back as a float, see [remembered places](#remembered-places).

### Float rules

The user can set an app to float. It is known by its bundle identifier, so one without cannot have a [rule](../Sources/AzulejosCore/FloatRule.swift). The settings keep the rules, and every pass gets them.

| Situation | Effect |
| --- | --- |
| A window without a place opens | It floats at the size its app gave it. Like every [new window](#new-windows) it goes to the display with focus, to the same spot there |
| A window has a [remembered place](#remembered-places) | It gets that, so one that the user tiled stays a tile |
| A rule is made | The tiles of the app become floats where they are, also minimized ones and those on other Spaces. Its tiles that wait for its next launch are dropped |
| A rule is removed | Its floats get tiles on the desktop they are on, also those that the user floated one by one. Its floats that wait are dropped |
| The user floats or tiles a single window | That lasts until the rule changes |

`Arrangement.floating` has the rules that were applied last, and only a difference changes windows that are here. A discarded pass loses both together, so the next one applies the change again. `places.json` has them too. Otherwise a rule made while nothing is tiled could not be told from a window that the user tiled on purpose.

### Window kinds

Some windows float at the size they open with, while the other windows of their app are tiled. Accessibility calls them standard windows, and only the [identifier](macos-behavior.md#reading-windows) that their developers gave them tells them from others. [`WindowKind`](../Sources/AzulejosCore/WindowKind.swift) has them all:

| Kind | Window | Known by |
| --- | --- | --- |
| `finderCopy` | Finder shows the progress of a copy in it and asks whether to replace a file | `Progress`, only in `com.apple.finder` |
| `update`, saved as `appUpdate` | [Sparkle](https://sparkle-project.org), which many apps update themselves with, offers the update in it | `SUUpdateAlert`, in any app |

`WindowConnection.kinds` has these windows, also for the preview that a session starts from, and `Arrangement.floatNew` floats them. The user can tile one like any float, or all of a kind in the settings. `AppChoice.tiledKinds` and `tiledWindows` in `settings.json` list the kinds that are tiled, so one that a later version adds floats without a change of the file. A change of the setting acts like a [float rule](#float-rules) that is made or removed: it changes the open windows once. If the app has a float rule too, a window is tiled only if neither rule floats it. See `tilingAKindChangesItsOpenWindowsOnce` and `aTiledKindStillFloatsWithItsApp`.

Such a window leaves and takes no [remembered place](#remembered-places), also as a tile. It is gone once its app is back, for example because the app quit to install the update, and the next window would get its place.

### Remembered places

When an app exits, the places of its windows [wait](../Sources/AzulejosCore/Departed.swift) for its next launch. The app is known by its bundle identifier. A tile stays in the requested tree like that of a minimized window, so the others fill the space on screen and its split and size are still there. A float keeps its frame. Restarting Azulejos or the Mac uses the same thing: every saved place waits, and running windows take theirs.

| Rule | Reason |
| --- | --- |
| Each new window takes at most one place of its app: first at the same frame, then of the same size, then in the order the windows were opened | There is no title to tell windows apart. Frames differ by up to 8 points, as in the Rust app |
| The frame before tiling counts too | After a stop the windows are back there |
| Among equal places those on the display the window is on go first | A window should not change display by a guess |
| A place on a desktop that is not shown is not given away | No window can be moved there |
| A place on a display that is away can be taken. The window stays where it is, like others from that display, and goes there when the display returns | The rules for displays that are away |
| Once the app has windows it has 60 s to take a place on a desktop that is shown. What is left is dropped | Windows can appear one by one, but one opened much later is new |
| A window closed less than 10 s before its app exited is remembered. One closed earlier is not | Apps can close their windows one by one before they exit |
| At most 50 places wait. The oldest go first | Apps that never return. Each place can be nested in the one before it, and a debug build crashed when it saved 150 such levels, because a worker thread has a stack of only 512 KB |
| Excluding an app drops its places | It is not managed any more |

If the tiles of a desktop changed between such a late close and the exit, the window returns to that desktop and display but gets a new tile. A window that is still minimized when the 60 s end counts as new when it is shown. If an app starts again before its old process has exited, its windows are new. An app without a bundle identifier is not remembered.

`Automatic.places` holds the places of all windows, also of those that are here. It changes only with a pass that counts, and waits while a window has just closed. The host saves it when it differs from the last one, on the serial worker. The [file](../Sources/AzulejosCore/SavedPlaces.swift) is `places.json` beside the settings:

```json
{
  "version": 1,
  "displays": [
    {
      "uuid": "…",
      "area": [[0, 25], [1440, 815]],
      "layout": "dwindle",
      "desktops": [
        {
          "uuid": "…",
          "tiles": {},
          "floats": [7]
        }
      ]
    }
  ],
  "windows": [
    {
      "slot": 7,
      "app": "com.example.app",
      "frames": [
        [[80, 90], [600, 400]]
      ],
      "float": {
        "offset": [80, 65],
        "size": [600, 400]
      }
    }
  ]
}
```

`tiles` is the tree with its weights. `layout` is the one that the tree is made for, so it is never `fullscreen`. Files from before 2026-12-26 can have a `fullscreen` flag at `tiles`, which is ignored. `slot` is a number of our own, not a window ID. `floating`, if present, lists the apps with a [float rule](#float-rules) at that time. New slots are numbered after the saved ones. The file has no titles, document paths or process IDs. Display and Space IDs can change after a restart, so both are named by their UUIDs. Without UUIDs for desktops their order is used. A display that is not connected keeps its places.

Nothing depends on this file. If it is damaged, unreadable or from a newer version, the log says so, the file stays as it is and tiling works without it. A failed save is logged once and tried again with the next change. It is separate from the [recovery record](#recovery-record), which alone decides what is restored. A remembered place never causes a write by itself. It only gives a new window of an included app a tile or a float, which is written like any other.

### Pointer

[Gesture](../Sources/AzulejosCore/Gesture.swift) compares where a window was left with where it is now. There is no event tap, so no permission beyond Accessibility is needed. A change counts as the user's only if a mouse button was seen down within the last second and after our last write of that window. Otherwise it is the app's own correction, or macOS, and the rules under [refused sizes](#refused-sizes) apply. The host samples the button on every event and then every 20 ms until it is released. A drag is an event of its own, from a global `NSEvent` monitor that only listens. Without it the button was seen by chance while a tab or a file was dragged, because no window changes then.

| Change | Result |
| --- | --- |
| Both edges on one axis moved the same way by 6 points | A move, even if the size changed too (#429) |
| The size changed by 6 points | A resize. The moved edges are applied to the tile, so what the app rounded away does not count |
| Less | The window snaps back |

After a move the center of the window decides. In the outer quarter of another tile the tile docks to that side, and in the middle the two swap. On another display it moves there. If the pointer was at an edge of a display when the button was last seen down, that decides instead, and the tile is [snapped](#snapping) there. The edges are those of the whole display, and the menu bar counts as the top. The gesture keeps the pointer, so a snap survives a discarded pass. The host samples it with the button, so a tile thrown at an edge and released within about 20 ms can miss it. With the Fullscreen layout only an edge or another display counts (#392). In the [Stacked layout](#stacked-layout) only another display or the middle of the top counts. If several windows changed, the focused one was dragged.

The pointer counts only if it was at most 100 points from the window that moved. Otherwise the user held something else, such as a window that is not managed, and this one was moved by its app, by macOS or by a late write. Until 2026-12-31 it was then snapped to the edge where the other one was dropped. The distance allows for the menu bar, which no window covers, and for a pointer that is up to 20 ms older than the frame. The larger of the sizes before and after counts, because an app can make its window smaller on the way. A tile that moved without the pointer still follows the rule about its center. See `aFloatThatIsNotUnderThePointerIsNotSnapped`, `aWindowThatShrinksInADragIsStillSnapped` and `aFloatNearThePointerIsSnapped`.

While a window is dragged, an [outline](../Sources/Azulejos/LandingOutline.swift) shows where it will go. It fades in and out, and glides between places on the same display unless Reduce Motion is on. `Automatic.landing` carries out the drop on a copy of the session, using the same placement logic as the real drop. The pointer and window frames can change between samples. It takes the frames from the window server, because apps are not read during a drag. The moved window that is furthest in front counts. There is no outline for a resize, for a float that stays where it is dropped, during a Space change, in Mission Control, or after a display showed another Space, until the next pass. An app that refuses the size can still end up larger than the outline.

## Commands

The AX worker reads optional titles for eligible windows during previews and ordinary connections. It skips restoration. The menu keeps only single-line labels of at most 36 characters in memory, keyed by process launch and physical window ID so a tab replacement cannot inherit a label. It drops labels on reset and replaces each app’s labels on a fresh read. Labels stay outside core observations, the journal and the log. The menu checks launch identity before using an app icon.

The menu checks one row only when both the frontmost process launch and its observed focused window match. The most recent focus command cannot establish that an app accepted the request. App activation and window observations update the selection. Opening the menu requests a fresh focus read on the worker, including before tiling starts. If Azulejos comes to the front without a key window, the menu keeps the previous app. A focused Azulejos window clears the checkmark.

### Menu bar menu

[`StatusMenu`](../Sources/Azulejos/StatusMenu.swift) owns the status item and an ordinary `NSMenu`. It is built from `MenuContent`, a value with everything the menu shows, each time it opens. Its items then stay as they are until it closes, so nothing moves under the pointer and no submenu closes by itself. Only the checkmarks and float buttons follow the manager.

The items are standard ones except for the windows. [`WindowRow`](../Sources/Azulejos/WindowRow.swift) is the view of such an item. It looks like a standard item and has the button, for which that has no room. It draws the highlight itself, handles the click, Space and ↩, and offers the button to VoiceOver as an action. A panel with controls was tried first and did not look like a menu.

A click can still be out of date, so none acts on the content. A window row is checked as described below. A layout does nothing while a preview or a restore keeps it fixed. Other commands go through `Manager.perform`, which ignores window commands once tiling is off. **Stop Tiling** is never disabled.

The float button makes or removes the [float rule](#float-rules) of the app. If the app already has the wanted rule or cannot have one, it sends `floatWindow` for the window alone. Both name the wanted state, not a change, so a second click before the next pass does no harm. `floatWindow` is checked like a click on the title, never raises anything and does not depend on the focus.

A menu click identifies the session, the logical slot, the process launch and the physical window. Before tiling starts, the worker checks fresh eligibility and raises the window without arranging anything. During automatic tiling, the selection goes through the focus queue. A fresh read can transfer a slot to another tab. The queue drops a stale or unavailable selection without choosing another window. Titles and icons play no part in matching.

While tiling, shortcuts, the menu bar and the window all send a [Command](../Sources/AzulejosCore/Command.swift) through `Manager.perform`. `CommandQueue` keeps them in order until a pass that carried them out counts.

- A pass takes the whole queue. The commands change the arrangement one after another, then everything is written once and only the window that ends up with focus is raised. So `focus right, move right` acts on the window that gets focus.
- If the pass is discarded its layout is gone, and the commands are carried out again from the last committed one. A window that was raised is not raised again.
- A command that needs an app that does not answer waits, and holds back those after it. The pass notes for these too what has focus, up to the first one that changes focus: what that leads to is not known yet. A pass that loses its lease while it still reads notes the same, because another window can have the keyboard by the next one.
- The first pass that gets to a command settles which window it is about, because focus may move before it is repeated. If that window is closed, minimized, hidden or on another desktop by then, the command is refused and turns to no other window. Layout shortcuts still count while the window is minimized, because they are about its display. A choice in the window menu names its own window.
- An app that has never answered does not say which window has focus. The command then remembers the app and the window that the window server has in front. It is refused if either is another one once the app answers.
- While an app that answered before is silent, the window that had focus at its last read counts, or one that was raised since. `WindowTracker` keeps it with the slots, so it follows tabs and survives a discarded pass. If that read named a window without a slot, such as a dialog or one that has just opened, a command is about none of them. It waits like one to an app that has never answered.
- A window command is given up 5 s after it was given, because a late effect would surprise. Time in which no pass runs counts too, as in Mission Control, while a button is held or while locked. The clock stops during sleep, so going to sleep drops them.
- Window commands behind one that was given up or lost its window are dropped too, since nobody knows what they were meant for. Behind any other refusal they go on: `focus right` at the last window changes nothing, and the user sees which window the next key is about. Settings are never dropped.
- At most 32 wait, and 8 of the same in a row, so a held key builds no backlog.
- Explicit layout selections and gap changes update settings immediately. Layout shortcuts wait for a pass to identify the display with focus. Consecutive absolute gap values collapse to the last one. Stop and [Reload Settings](#reload-of-the-settings) are carried out by the host and never wait in the queue. A reload replaces the settings that wait.

Commands about the current window need a managed window with focus. If the app that has the keyboard is not managed, or a dialog has focus, they do nothing and the log says why. Directions then bring focus back to the last managed window. While this app is in front, commands are about the app before it.

### Shortcuts

`ShortcutSettings` holds the defaults and what the user changed. `resolve` turns them into keys for the current keyboard. A problem costs one command its shortcut and no other.

| Case | Effect | Reason in the reference |
| --- | --- | --- |
| A character is elsewhere on this layout, or needs Shift there | That key is used, with Shift added | #974 |
| The layout has no such letter, as in Cyrillic | The key of the ASCII-capable layout that macOS names | `keyboard_layout.rs` |
| Option, or Option and Shift, types a character with that key | Not registered, and reported | #783 |
| Two commands have the same key | The user's choice goes before a default | `hotkeys.rs` |
| macOS lists the key as its own | Registered, with a note, because macOS does not say what it is for | |
| Registration is refused | Reported. Tiling starts anyway | |

The input source is read again when macOS says it changed. Shortcuts are Carbon hot keys, which need no permission. They are not exclusive, so macOS can accept a key that another app holds too. Nothing tells either app.

Secure input is checked at every pass. While it is on, macOS may withhold keys, mostly those without ⌃ or ⌘. The menu bar item and the window say so, and the shortcuts are registered again when it ends.

## Activity Log

The manager sends events to a bounded main-actor log shared with a separate SwiftUI window. Failures name the app when known. A failing app is logged for its first four attempts and when it can be tiled again. AX failures retain the call name, requested attribute, symbolic status and raw code. A closed window is logged with its app, whether an event or only a poll noticed it, and how long after that it was certain. The next **Reflow** line shows when its neighbors were written. A failed move gives the wanted frame, the actual frame and the usable area of the display. The log excludes window titles, process and window IDs, paths and arbitrary error descriptions. An error of an unknown kind gives only its type and code. Restore attempts all remaining windows, saves unresolved entries and then reports each window that failed, with its reason. Only an explicit copy action writes to the clipboard.

## Automatic sessions

`Automatic` in the core is the session of any number of processes. `Automatic.run` is one pass. The host reads the included apps first. If the set of included process identities changed since then, it reads again instead of starting. It then registers the [shortcuts](#shortcuts). One that is refused is named and does not prevent the start, because the menu offers Stop Tiling. No Dock shortcuts are disabled. The [shortcut table](../README.md#shortcuts) lists the bindings.

The menu lists bound slots by display, including floats. See `menuListsManagedWindows`.

### Starting by itself

`Manager.begin` runs at launch and from **Start Tiling**. It records that the user wants tiling and takes one step at a time. Whatever ends an operation asks for the next step. **Stop Tiling** ends the wish, also while it waits.

| Step | If it cannot go on |
| --- | --- |
| Accessibility access is granted | Asks once, then looks every 2 s |
| No other app that arranges all windows runs, see `Desktop.rival` | Looks every 2 s |
| The session is unlocked, displays are present and no transition or overview is detected | Checks again after 2 s before attempting recovery. A session that ends then, such as by lost access, waits here too |
| Restoration of an earlier session was tried once, unless windows are to stay in place when the app quits. Entries of exited apps are dropped first | Goes on when the attempt ends. What could not be put back is [taken over](#take-over-an-earlier-session). A journal that cannot be read or written still blocks |
| Settings loaded successfully or no file existed | Stops automatic startup so defaults cannot override exclusions. Recovery above still runs. A [reload](#reload-of-the-settings) of a repaired file starts tiling, unless the user chose Stop meanwhile |
| The included apps were read | Reads them again after 2 s |

It then starts without confirmation. The Developer pane keeps the manual way, with a preview and explicit consent for its set of apps. Losing access during a session ends it but not the wish, so it goes on once access is back. A session that ends because its recovery record is gone or unusable also ends the wish. See `StartTests.swift`.

### Which apps

Every regular app can be included, except this app and other copies of it. `AppChoice` holds the user's decisions by bundle identifier and whether undecided apps are included. For an app without a bundle identifier, either choice lasts only for that process launch. Every pass compares the running apps with the managed ones:

| Change | Effect |
| --- | --- |
| Included app launches | It is read at once and its windows join the layout |
| Managed app exits | Its slots and saved originals are dropped at once, and its [places](#remembered-places) wait. Only a confirmed exit counts |
| Managed app is excluded | The session attempts restoration and stops managing the app. Unresolved entries remain available for later recovery, including after the session ends |
| App relaunches | A new process identity with new slots, which take the places that wait |

### One pass

1. Check that the record on disk names only apps of this session. Handle exits and released apps.
2. Read each due app through its own connection. A failure concerns only that app.
3. Save what the read says about originals before anything else, so that the tracker and the record always name the same windows.
4. Arrange, apply what the user did with the pointer and carry out the [commands](#commands). An app whose window has to move but that was not due is read now, and then everything is arranged again. No app is written without a read in the same pass.
5. Write one [move batch](#move-batches) for each app, all under one lease. Learn refused sizes and repeat from step 4.
6. Raise the window that commands gave focus to. Cycling skips windows of apps that do not answer.

### Failures

| Failure | Effect |
| --- | --- |
| A read fails, or a window changed before the first write | The app keeps its slots and tiles and is not written. It is tried again after 400 ms, then after twice as long each time, up to 30 s |
| A move fails, including its readback | The batch puts the windows of that app back. It is retried like a failed read. After three failed batches in a row the app is set aside: its windows are restored, the others take the space, and it is left alone until it is turned off and on or relaunched |
| A window is minimized or made fullscreen during the batch | The batch is undone and tried again. It does not count toward the three |
| Accessibility access is lost, or the recovery record cannot be read or saved | The session ends, because nothing may be moved any more |

One app must not end the session of the others, and it must not be written forever either. Three attempts cover an app that is busy for a moment. Setting it aside leaves its windows where the user had them.

### Originals

The journal keeps each window's first pre-tiling frame across reflows. A confirmed tab replacement carries the original frame to the new physical ID. A window that first appears exactly in a tile, such as the tab left behind when another is dragged out, takes that tile's original, because its own frame is one the manager wrote. [Windows and tabs](#windows-and-tabs) says how it is told from another window at the same frame. When a slot retires and the window server no longer knows the window, the pass proposes dropping its entry. Only after the schedule accepts the pass does the worker compare the journal with the expected record and save the removals. A discarded pass leaves those originals intact. After a failed release, entries without slots require two complete absences at least 400 ms apart before removal. A window that its app keeps after closing it, as many apps do, keeps its entry. Then restoration stays incomplete until the window is shown again or the app exits.

### Windows and tabs

Two windows of an app can have the same frame, so a frame alone does not make a tab. At every complete read `Automatic.look` notes which windows the window server has on a desktop:

- A window that is still in its place on any desktop, shown or not, gives its original to no other.
- Two windows that were open at the same time are not tabs of each other. A window is open if it is on a desktop, or if Accessibility lists it as excluded, for example minimized, even if macOS names no desktop for it. A tab that is left behind gets on a desktop in the same moment in which the other one leaves its place, so only the first read with both can tell, and only if the other one has not moved. Its place is where it was read last or where a move put it since. Where it was before that move does not count, because a tab goes with its window. The slot of a window that cannot be managed at the moment, such as one with a dialog, keeps an older frame, which does not count either (`aWindowAtAnEarlierPlaceOfAnotherIsNotItsTab`). This also holds after the other one closed, unless the window has come to the place of that one since, as when the user merged them into tabs. It is used for the originals of an earlier session too, from the first read that shows both.
- A tab that gets on a desktop where a window with an original just was inherits that original at once, even if it cannot be tiled yet. If the other one is in the background and can come back, that one keeps the only entry until the tab is tiled.
- All this is kept for an app that is no longer managed as long as one of its windows waits to be restored, together with what the read for the restore shows. Otherwise a tab that follows meanwhile would lose the original, and another window could be taken for that tab once the app is managed again.
- A window that was beside another one and has come to its place since, for example because the user merged them, can be a tab of it from then on. If it has no original of its own it gets that of the other one. One that has its own never does, also not after that was put back and dropped. Windows that cannot fill a tile often stand in the same place.
- A window that stands at the original of another one keeps its own frame as its original. It is in none of our tiles, so its own frame is right whether or not it is a tab.
- A background tab can report a desktop. On a desktop that is shown it is off screen and missing from Accessibility. On one that is not shown, a new window at the frame of a known one there may be a tab until the desktop is shown.

Without such evidence a window that appears exactly in a tile counts as a tab. At worst it is then restored to the position of the other one, but none of our frames is saved as an original. A tab and a window cannot be told apart if a new window opens in the place of another one between the same two reads in which that one leaves. Nor can they if a new window opens anywhere between the same two reads in which the other one moves, for example because a display leaves. Without the private calls for Spaces there is no such evidence at all and only frames count.

### Take over an earlier session

Stop and quit cannot reach a window on another Space, so its entry outlives the session. `Automatic.takeOver` starts the next one with that record. Entries belong to the exact launch of an app and keep the frame that was saved first. Nothing is written for them until their window can be read, and it is then tiled, kept and restored like any other.

When a physical ID disappears during a restart, a new tab inherits its original only if it is the one window in the remembered frame and no entry with another original claims it. Position and size must both match. A match that has the size of the original can be another window's own frame and proves nothing. If the window was last seen at its original, nothing is left for a tab to inherit. A unique match is still a heuristic: a different window with identical geometry can be indistinguishable from a tab, for example if a display change moves it there. So can one that stood exactly where a write was to put the window that closed, if that write timed out. The files do not say whether it arrived, so that window gets the original of the other one. See `aWindowWhereAnotherWasSentLooksLikeItsNextTab` and `TakeoverTests.swift`.

Each entry has the `place` of its window: where it was when it was saved, and since then where the last move left it. It is saved with the marker of the next move or in the save after the last one, so it costs the app no extra write. An entry of an earlier version gets it at the first read of its window. `places.json` is used beside it, because it knows where the user left a float. It alone is not enough: an app without a bundle identifier has no places there, and an app loses them while it is not tiled.

| A window with an entry closed, and | What happens |
| --- | --- |
| no other window has the position or size that it had | The entry is dropped and the app is tiled |
| exactly one window without an original is in its place | That one is its next tab and gets the original |
| several are in its place, or no place is known | The entry is dropped. These windows count as new and are tiled with their current frames as originals |

In the last case such a window may stand in one of our tiles, and Stop then puts it back there instead of where the user had it. The user preferred that to a window that is not tiled, see [design](design.md#remembered-places). The same happens to a tab that was moved after the last saved place, for example by a display change (seed 7624, `aPlaceWhoseEntryIsGoneTellsNothing`). Until 2026-12-27 the whole app was set aside instead, and since that dropped its places, so was every later start.

A window claims a place if it was there last, by its entry or the saved places, or if a write to it could still arrive. Preferring the first kind was considered and dropped on 2026-12-29: if the write did arrive, the tab is that of the other window, and the files look the same. See `aTabInAPlaceThatTwoClaimGetsNoOriginal`. If such a write leaves two places where one window can have been, and a window without an original stands in each, neither gets it. See `ofTwoWindowsWhereOneCanHaveBeenNoneGetsTheOriginal`.

Stop, quit and lost Accessibility access end the session and trigger restoration. Without access restoration fails, the journal stays, and the message asks for access before a retry. A refused focus change is logged and does not end the session.

## Observation loop

`ObservationSchedule` in the core decides when a pass runs and whether its result counts. It takes events, times and outcomes as values. `ObservationLoop` drives it on the main actor. `Manager` keeps consent, the choice of apps, the shortcuts, UI state and restoration. Passes, restores and previews share one serial worker queue.

Events only request a pass. They come from window notifications, app launch, exit, hide, unhide and activation, Space and display changes, and sleep and wake. All `AXObserver`s run on one thread, which owns every handle they use. It adds and removes them as apps come and go. An app that hangs during registration blocks that thread for its 500 ms timeout, so registration gives up at the first failure and is repeated after 500 ms, then after twice as long each time, up to a minute. Meanwhile that app is polled faster.

An event reads only its app. This is safe because no app is written without a read in the same pass, and because every app is read again after a while without any event. That poll is stretched so that polling costs at most four reads a second: with 40 idle apps each one is read about every 10 s, at most eight in a pass.

| Timing | Value | Reason |
| --- | --- | --- |
| Quiet period | 50 ms | Groups the events of one change |
| Burst limit | 200 ms | Constant events cannot postpone a pass |
| Rest after a pass | 200 ms | Constant events cause at most five passes a second |
| Rest after a write | 400 ms | Our own writes send events. They cause one confirming pass, and an app that resists its frame is written no faster than by polling |
| Settling or missing notifications | 400 ms | The settle period depends on it. Without notifications it grows by 250 ms for each such app after the first |
| A window that is gone from the screen | 75 ms, or 300 ms if a tab can take its place or it is the last one and still exists | The second read confirms that it closed. The rests do not delay it |
| Retry | 400 ms, doubling to 30 s | A hung app costs one timeout for each try |
| Fallback poll | 2 s, or 250 ms for each app if that is longer | Finds changes whose notification was lost, at a fifth of the previous idle cost |
| Display settling | 500 ms, at most 2 s | Displays disappear and return in steps |
| Space settling | 700 ms | Frames are not final while Spaces slide |
| Held mouse button or no display | 100 ms | Checks again soon after release |

The loop holds new passes during detected slides and overviews. It checks again when a pass returns and discards stale results. Detection can lag behind the desktop, so writes can already have occurred. Manual preview and standalone restoration run outside this loop. Shortcuts and settings changes skip the quiet period and both rests, but not display or Space settling. They do not bring forward the retry of an app that failed.

Each pass has a generation and a lease. Stop, a display change, sleep and wake make the pass stale and revoke its lease. The worker checks the lease before it saves the journal and before every move, so at most the move under way completes. A stale result is never committed. Frames it already changed keep their journal entries. The next pass starts from the last committed layout, plus the window identities, written frames, exits and released apps that the stale pass left behind. Without these, a tab change before the next pass would look like a new window whose original is our own tile. Commands and gestures are kept for the next pass. Missing windows get a new settle period. The host also compares displays when a pass returns, in case the change event is late. No pass runs during sleep. After wake the first pass waits for displays to settle, reads everything again and gives missing windows a new settle period.

No pass runs while the session is locked either, because reads then complete and list nothing. The host checks before and after every pass, and every 2 s while locked, so it also covers a session that starts or a Mac that wakes while locked, and a dark wake. After unlocking it waits like after a wake. `SessionState` treats any of these as locked:

| Signal | Status |
| --- | --- |
| `CGSessionCopyCurrentDictionary` returns nothing, or `kCGSessionOnConsoleKey` is false (another user is active) | Documented |
| Every online display is asleep (`CGDisplayIsAsleep`) | Documented |
| `CGSSessionScreenIsLocked` in the same dictionary | Undocumented key |
| `com.apple.loginwindow` is the frontmost app | Public call, undocumented meaning. The Rust app uses it |

The `com.apple.screenIsLocked` and `com.apple.screenIsUnlocked` distributed notifications are also undocumented. They stop a running pass and shorten the wait after unlocking. The session notifications for fast user switching are documented but not sent for a lock. If all undocumented signals disappear, an empty list still retires no window that the window server lists.

## Recovery and limitations

### Move batches

`MoveBatch` moves windows of any number of processes under one lease and one display snapshot. It handles placement writes. Releasing an app uses `Moves.restore` with a leased backend. A pass uses one batch for each process, because a batch is undone as a whole and a failing app should lose only its own changes. If windows of two apps swap places they overlap for a moment, which is harmless. Cross-process batches are exercised by the batch tests. Switching macOS Spaces does not initiate such a batch.

1. The record on disk must be the one the caller names, which holds what the session saved so far. Anything else is unresolved recovery.
2. Every process is opened by its exact launch. Every window must still be listed, eligible and at its planned frame. The target must be on a display of the snapshot, and so must that frame unless its original is already saved. A new original must pass the same title-bar and usable-area checks as restoration. Any mismatch cancels the batch before the first save.
3. The originals of all windows that will move are saved at once. A window that already has an entry keeps it. A window already at its target is neither saved nor written.
4. Immediately before each write, the batch reads the source frame again, checks exclusions and checks its lease. A changed frame cancels the batch and triggers rollback of earlier writes. Each successful write is read back.
5. Before each call that can queue a write, save its source and destination as `pendingSource` and `pendingTarget` with `awaitingWrite`. Advance the marker after readback and clear it at completion. A crash or failed cleanup leaves the in-flight call marked. Later windows still have their originals and no new marker. A subsequent batch defers only unresolved windows and reports them separately from refused sizes.

A size that the app refuses is a `MoveResult` with the actual frame. A window more than 2 points from its position, or one that cannot be read back, is a failure. The frame is read once, directly after the write, so an app that resizes with a delay can report a frame that is not final. [Refused sizes](#refused-sizes) covers that.

The lease also applies to the rollback. After a display change the old snapshot proves nothing, so the batch writes nothing more and keeps the entries. The host then restores with the current displays.

An app that hangs or exits fails the batch and keeps its own entries. The other apps' windows are still put back. Stop can restore an earlier tile immediately but retains its original while the write is uncertain. Seeing the requested destination or any frame other than the source and original counts as delivery. A frame that a restore accepts as the original, one point short or as tall as the display allows, counts as the original here (`Moves.isRestored`). This accommodates rounding, minimum sizes and user moves. A manual move or a partial AX update before delivery can look like completion, so a later write could still arrive after recovery clears. Older entries with a destination but no source require the destination to clear.

A crash between saving the marker and sending the call, or a write that never lands, can leave that window pending until closure or process exit. The next tab of it takes over the marker only while the window before still exists as a tab in the background. Once that has closed, the write can no longer move anything. There is no safe deadline for discarding its original. Per-call synchronization also adds disk writes.

A restore of a window that still waits can end half way too, by a crash or a call that fails. The window is then neither in its tile nor at its original, which looked as if the older write had arrived, and the original went before it did. So `putBack` saves `isReturning` with the marker before its first call and clears it at the end. While it is set, only the destination counts as delivery. Taking the source out of the marker instead was tried, but a takeover needs it to recognize the next tab of the window. If the write arrives while the restore is interrupted, and not exactly at its destination, nothing shows that, and the entry stays until the window closes. See `aRestoreThatEndsHalfWayIsNotTakenForTheLateWrite`.

A restore that sees the write has arrived clears the marker, also if the restore itself then fails. Its last call can fail with the window already at its original, and nothing there would show the arrival again. `Moves.putBack` changes the entry, and it is saved with the others at the end. A crash before that save still leaves the marker.

A restore can take a [detour](#refused-sizes) too, with a size that is not the one of the original. That write would do harm if it arrived late, so `putBack` saves its marker before it and takes it out after it. A marker of an older write is put back then. See `everyInterruptionOfADetourIsRecoverable`.

The other writes of a restore or an undo are not marked (B21). If one of these times out and a retry succeeds, the entry goes, and an app that changes a window after answering could still move it away. Marking them was tried and costs more than it saves. Swapping two windows of equal size starts with a resize that changes nothing. If the app stalls during the undo of that, the frame never shows that the write arrived, and the window is left out of every later layout. In stories with apps that answer in order, which are not affected by B21, it also left entries behind after Stop. Such a window would not be tiled in the next session either.

Each write resizes, positions and resizes the window again. See [macOS behavior](macos-behavior.md#moving-and-resizing) for what was measured. The second resize is needed because macOS limits the first to the space available at the old position. An original that reaches below the usable area would be cut off there too, so `putBack` passes that area, and the window gets its size at the top of it and is moved down last. Tiles never need this, because they are inside the area. Restoration accepts the original position and width with up to one point missing from the height. One that is taller than the area is restored as tall as macOS allows and logged with both sizes and its frame after each call, and its entry is dropped. Only a restore accepts that. The undo of a failed batch keeps the entry, so no original is lost without a log entry.

### Recovery record

An app inclusion change revokes the active pass before settings are saved. A competing manager detected on launch notification also revokes the pass. The loop polls for competitors before each pass and waits two seconds between checks while one runs. Window commands are discarded when a competing manager is detected, including commands received during the pause. Explicit layout and gap settings are kept. Stop and Quit remain available. During restoration the worker checks with the main actor before each window move. A lock, transition or change of displays or Spaces cancels the remaining writes.

The session compares the complete journal with its last successful save, including changes from discarded passes. If the record disappears during a session, the next pass or Stop rebuilds it from memory and ends tiling for restoration. Even an attempt that restores no windows checks the journal again. If it disappeared, the host rebuilds it conditionally from memory and blocks further moves. A different nonempty record blocks recovery and stays untouched. An interruption that also loses the in-memory copy cannot be repaired this way.

Azulejos holds an exclusive session lock in `~/.config/azulejos/`. The private `restore.json` contains only a format version, process identities, physical window IDs, original frames and where each window was last, and optional source frames, destinations and flags for writes that may arrive later and for restores under way. Entries are grouped by process launch (PID and launch time), so the same window ID can appear under two launches. Writes use a mode-0600 temporary file, synchronization and atomic rename. The file adapter locks the directory across the final comparison, rename or unlink and directory sync. This advisory lock serializes cooperating writers even when the file is absent or replaced. An external tool that ignores the lock can still overwrite a record. If a save fails, the old or the new record is whole on disk, and nothing that depends on it is written. Azulejos never touches the installed app's recovery data.

The files were in Application Support until 2026-12-24, in `Azulejos Swift Preview` and before that in `Spacegaucho Swift Preview`, the earlier name. At launch, [EarlierFolder](../Sources/AzulejosCore/EarlierFolder.swift) goes through both, the newest first. It creates each folder if needed, takes the lock there and moves over the files that the current folder does not have, `restore.json` first. The locks are kept until the app quits, so an earlier copy never manages windows at the same time. If a second folder has originals too, its record stays there and the app stays blocked. See `EarlierFolderTests.swift`.

```json
{
  "version": 2,
  "processes": [
    {
      "process": {
        "pid": 42,
        "launchedAt": 100
      },
      "originals": [
        {
          "id": 1,
          "frame": [[0, 0], [600, 400]]
        }
      ]
    }
  ]
}
```

A record without a version is the earlier format with one process at the top level. It is still read, and only the next ordinary save rewrites it. An earlier preview refuses the new format.

Azulejos keeps `settings.json` beside the recovery record. `places.json` has the [remembered places](#remembered-places). All three are written with indentation and sorted keys. A file from before 2026-12-26 with everything on one line is still read, and the next save formats it. Only the copy holding the session lock writes them, and an invalid file is never overwritten. The keys added for app choices are optional, so files of earlier previews still load. `included` and `excluded` hold decisions of the user. Changing `newApps` adds one only for a running app whose state would otherwise change, see `AppChoice.setDefault`. Without `floating`, the small utilities in `AppChoice.utilities` float. Once saved, the list is complete for the defaults in `knownFloats`, even if it is empty. So a default that the user turned off does not return. One that a later version adds is not in `knownFloats`. At launch it is added and the file is saved at once, unless the user decided about that app, so the file always says what is in force. Files without the key know `AppChoice.firstUtilities`. A reload takes the file as it is. See `aNewDefaultFloatReachesSavedSettingsOnce`. Unknown words in `tiledWindows` are reported and stay in the file. Other entries that mean nothing stay there as text until the user changes them.

### Reload of the settings

`Manager.loadSettings` reads the file at launch and for `Command.reload`. Both put it in force and follow it with the same code. At launch there is neither a preview nor a session to follow.

- A reload never saves. A launch does so only if this version adds a default float. `savesSettings` is off while the values are replaced, because some of them save when they change.
- A running session gets all changes in one step, `ObservationLoop.replace`. It replaces the layout settings of the session, drops the commands that wait to change the earlier ones, revokes the pass that runs and asks for another one. The host saves what a pass reports as wanted, so a value that stayed in the loop would come back and overwrite the file. `layout` and `nextLayout` are dropped too, although only a pass can resolve them. Window commands stay.
- That pass finds the ignored apps and float rules as it always does. It releases apps before it moves other windows, applies a rule once, and waits for the lock, displays, Spaces, Mission Control and the mouse button. No app has to answer first.
- If the file says what is in force already, nothing happens beyond a line in the log, and waiting commands stay.
- Shortcuts are not registered while the session ends or while the user records one. Either end registers what is right then.

Two flags keep a broken file and unknown settings apart:

| | `savesSettings` | `knowsSettings` |
| --- | --- | --- |
| Meaning | The file is the one in force as far as is known, or there is none, so it may be replaced | Valid settings are in force, so tiling may start |
| The file cannot be loaded at launch | Off | Off |
| It cannot be loaded by a reload | Off, so later changes cannot destroy what the user is repairing | Stays as it was |
| A save finds that someone else changed it | Off until a reload, so what the user typed stays | Stays as it was |
| It is missing at a reload | On. The next change writes it | On. What is in force stays, because defaults would tile apps that the user ignores |

A copy that could not open its files at launch reloads nothing. See `aReloadAppliesEveryKeyAndNeverWritesTheFile`, `aBrokenFileStaysAndSoDoTheSettingsInForce`, `reloadingAnUnchangedFileOnlySaysSo` and `aReloadReplacesEverySettingThatWaitsAndNoOtherCommand`.

`SettingsFile` keeps what it last read or wrote and compares it with the file before each save. If they differ, it throws `SettingsError.changed` and writes nothing. It compares the content and not the date, so a dotfile manager that writes the same file again costs nothing. A file that is gone is written again. An edit in the moment between the comparison and the write is not seen. See `anEditThatWasNotReloadedIsNeverOverwritten` and `aFileThatAppearedOrOnlyLooksNewIsToldApart`.

Both files are written through a link, because an atomic write would replace it and cut it off from a dotfile manager. `places.json` has mode 0600, since something else may have made `~/.config/azulejos` readable for others. The recovery record replaces a link, because it belongs to this Mac.

Azulejos does not move windows if it cannot use the record. It leaves the file unchanged, and even a save refuses to replace it. `RecoveryError` keeps the reasons apart, and the panel names each one:

| Reason | Meaning |
| --- | --- |
| `inUse` | Another or an earlier copy holds the session lock |
| `earlierRecord` | This folder and an earlier one both have originals |
| `unreadable` | The file or its folder cannot be opened |
| `damaged` | Not the expected JSON |
| `invalid` | An entry cannot be right: a repeated process or window, no windows, ID or PID zero, or an unusable frame |
| `unknownVersion` | Written by a version this copy does not know |

### Restoration

`Moves.restore` opens each process by its exact launch. An app that cannot be opened, a window that fails, or a saved frame whose top edge is off all displays or whose body misses the usable area of its title-bar display keeps its entries. The record has no display UUID. A different display occupying the same coordinates can qualify. The display with the longest overlap along the top edge determines the fullscreen check and sizing area. Everything else is still restored. Entries are removed in one save at the end, and only for windows whose frame was read back. Repeating it is safe, because a window that is already back is not written. Stop, quit and manual recovery check for a locked session, missing displays and desktop transitions before starting. A quit with no safe desktop leaves the journal in place. Standalone recovery still uses a single display snapshot without a pass lease. Restoration, rollback and clearing exited apps compare the journal again before retiring entries. The session locks exclude cooperating writers. The comparison and file replacement cannot exclude an external edit between those operations.

A normal quit attempts restoration of moves initiated in this run. With `QuitChoice.leave` it only lets the running pass end, keeps the journal, and the next launch takes the originals over without restoring first. A crash cannot be told from such a quit, so it goes on the same way. `Manager.leavesWindows` decides at the moment of the quit: once the user has stopped tiling, the windows are restored anyway. `Aftermath.leave` interrupts every kind of work and goes on like this. After an interruption the next launch restores once before it tiles. If that is incomplete, tiling starts anyway and [takes over](#take-over-an-earlier-session) the rest. To restore it without tiling, stop, reconnect missing displays and expose the original windows first. Restoration uses the original physical IDs. A minimized, hidden or fullscreen window keeps its entry until it is shown and restoration is repeated. A window on another Space also keeps it, and so does one whose original is on a display that shows a fullscreen window. If any failure was `.elsewhere` or `.displayCovered`, a Space change schedules a retry of the pending record after 700 ms. The retry waits out detected transitions. Other failures alone require a manual retry. If a window has closed or changed identity, its entry may remain until the original process exits. Azulejos does not infer a replacement during recovery. Once the process has exited, use **Clear exited apps**. It drops the entries of apps that certainly exited and keeps those of all others. Do not delete a pending journal.

## Verification and next steps

Run `scripts/test` for deterministic scenarios including display reconnects, tab replacement, stale frames, partial rollback, failed saves and private journal replay. `BatchTests.swift` numbers every connection, read, save and move of a batch and a restore, then fails each one before and after its effect, and in pairs. `everyFailurePointOfATwoAppPassIsRecoverable` does the same for a whole pass. `longRandomSessionsKeepEveryInvariant` runs 300 seeded sessions with apps and displays that come and go. In both random tests apps are relaunched, and with Spaces the session itself restarts from its saved places. A failure names its seed. Follow the [manual test](building.md#test-real-windows) for isolated live qualification. The tests use fake windows and shortcut registration. Validate native key delivery, app focus and frame changes on an isolated test desktop.

### Invariants

Four rules hold whatever is interrupted. The tests judge every fake native write, every save and every command by them.

- **A. Originals.** A window never gets the original of another one that was seen separately from it. That is two windows on screen at once, or on different Spaces. One of our frames becomes an original only if a window took it over between two sessions and [nothing tells whose it was](#take-over-an-earlier-session). `Truth.swift` allows that only if the other window is gone and neither the record nor the saved places name it alone. It also allows a window to get the original of one that closed between two sessions if a write that timed out was to put that one exactly there, or of one that closed if it came to exactly the place of that one before the next read.
- **B. Recovery.** Until a window is back, and no write that would move it away can still arrive, its first original stays on disk. This holds if any native write or save is lost, late, refused, unanswered or the last thing before the process dies.
- **C. Commands.** A command acts on the window it was given for or on none. That is the window that had the keyboard when a pass first got to its app. It is not carried out more than 5 s after it was given, and not without the command before it that led to its window. A choice of a setting is never dropped, unless a reload replaces all settings.
- **D. Lease.** After a lease is revoked, the move under way may end, and its original is already on disk. No other move starts.

[Truth.swift](../Tests/AzulejosCoreTests/Truth.swift) knows where every fake window came from, which writes have yet to arrive and which window had the keyboard at a key press. It never takes this from the state under test. [World.swift](../Tests/AzulejosCoreTests/World.swift) uses it in every test. Each fake move goes through `Moves.place`, so it consists of the same three or four calls as a real one, and each of these and each save has a number.

- `world.interruptions = [12: .queued]` makes the twelfth write or save go wrong. `Interruption` lists what can happen. `world.deliver()` lets late writes arrive, `world.deliverAt` lets them arrive just before a later one, and `world.relaunch()` starts again after a crash with what the files have.
- `App.answersInOrder` says how an app treats a request that timed out. Most tests use apps that answer in order, for which rule B has no exception. The others can change a window at any later time. That such apps exist is [assumed](macos-behavior.md#moving-and-resizing). Only for them the limits of [move batches](#move-batches) apply: a partial delivery and a change by the user look like a write that arrived.
- `world.press(command)` presses a shortcut at the current time. Any time and any number of passes can go by before it is carried out.

[InvariantTests.swift](../Tests/AzulejosCoreTests/InvariantTests.swift) goes through all short stories: every kind of work interrupted at every write and save, every short sequence of events between a shortcut and its pass, and every short sequence of windows that look alike. The interrupted [random sessions](#random-sessions) mix all of it, with Spaces, float rules and takeovers. `AZULEJOS_STRESS=1 scripts/test --filter "InvariantTests|interruptedRandom"` makes both longer.

A case that nothing can decide is added to `truth.limits` under the exact condition, with a link to where the docs describe it. An open bug that breaks a rule is a case of `KnownBug`, recognized by exactly what it does. The stories go on after it, and any other violation still fails. `everyKnownBugIsStillThere` finds each of them again within `withKnownIssue`. Once a bug is fixed that test fails with "Known issue was not recorded". Then remove its `KnownBug` case. The compiler names every place that made an exception for it, and from then on every test checks it.

Not covered: the leases that the host itself makes for a restore, windows of real apps, and `BatchTests.swift`, whose own fake makes a move in one step.

### Random sessions

The sessions in [MultiAppRandomTests.swift](../Tests/AzulejosCoreTests/MultiAppRandomTests.swift) run one simulation with other options. They differ in the layouts and commands they draw, and in whether there are Spaces, float rules, takeovers and interruptions. `scripts/test` runs four of them in full, those with [window kinds](#window-kinds) or with the pointer at the window that is dragged with a few seeds, and those with Spaces or float rules only with the seeds that once found a bug. `AZULEJOS_STRESS=1 scripts/test` runs all with more seeds. Use it after a change to layouts, commands, moves or recovery.

The four were chosen on 2026-12-26 by putting faults into a copy of the core. The random sessions caught 19 of 136, none of them with only one session. The four caught all 19. That is a small sample, so the others stay in the stress run.

A session repeats only while it draws from the same lists. A new layout or command gets a list and seeds of its own and does not go into `Choices.recorded`. The interrupted session that runs every time uses `Choices.current`. When a new list replaces that one, the session of the old list moves to the stress run.
