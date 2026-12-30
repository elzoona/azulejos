# macOS behavior

What macOS and apps actually do, as met while building Azulejos. Read it before changing code that reads, moves or focuses windows. [Architecture](architecture.md) describes what the manager does about it.

Add an entry whenever macOS or an app behaves in a way that the code must allow for, in the same change as the fix. Give the behavior, how it is known, what the code does and the test or source. Correct or remove an entry that turns out to be wrong. Say when a cause is only suspected. Never include window titles, document paths or native handles.

| Known by | Meaning |
| --- | --- |
| Measured | Reproduced with a disposable window or program. The macOS version is given |
| Seen | Happened in use. The cause fits but was not isolated |
| Rust app | Taken from the reference app, a fork of [Spaceman](https://github.com/anomalyco/spaceman/tree/be3ad967e62a3dee2e34f77c131dc6d9a55ddbfc), and its reported cases. Not repeated with the Swift app |
| Apple | Documented by Apple |
| Assumed | The code allows for it, but no live test or source has confirmed it |

The reference app handles more cases than are listed here. Add them when their behavior is moved to Swift.

## Moving and resizing

| Behavior | Known by | What the code does | Evidence |
| --- | --- | --- | --- |
| A delayed reflow can arrive after Stop reads the earlier tile | Simulated first moves and reflows, Stop before and after delivery, disk exhaustion and journal reopen | Restore the earlier tile but keep its original until delivery is evident | `timedOutWriteThatLandsAfterRollbackStillHasAnOriginal` |
| A delayed resize may land seven points short, hit a minimum size or be followed by a drag | Simulated AX timeouts and 64 seeded grid-size scenarios, without live AX timing measurements | Accept a changed frame outside the source and original as delivery. An intervening drag can give false evidence before delivery | `aLateWriteCanBeRoundedConstrainedOrMovedByTheUser`, `delayedGridWritesRestoreAcrossSessions` |
| An app that answers its requests one after another has done everything asked before when it answers. So once a read succeeds, no earlier write can still arrive | Assumed. Requests of one process arrive in one queue, but no app was measured | Does not rely on it. An entry waits for evidence in the frame | `World.App.answersInOrder`, `everyInterruptionIsRecoverable` |
| An app could answer at once and change its window later, so a write can arrive after a read that succeeded | Assumed, the worst case. Slow resizes point to it, see below | Keeps the entry until the frame shows that the write arrived. A partial delivery can look like that, see [move batches](architecture.md#move-batches) | `everyInterruptionIsRecoverable` with `inOrder` off, `aRestoreThatEndsOnePointShortKeepsTheOriginalWhileAWriteIsOutstanding`, B21 in the [roadmap](roadmap.md) |
| A move is three or four calls, and each can time out by itself. A late one arrives alone | Follows from `Moves.place`. The timing is simulated | Marks the whole move before its first call | `everyInterruptionIsRecoverable` |
| A crash can interrupt a batch before the next app receives its move | Replayed the journal captured inside the first write | Mark only the current write and defer only unresolved windows | `aCrashDuringTheFirstWriteLeavesLaterWindowsRestorable`, `anUndeliveredWriteDoesNotStopAnotherApp` |
| Same-size windows and several identical frames can coexist across Spaces | Simulated replacements during a restart | Require a unique match in both directions and reject size-only transfers | `TakeoverTests.swift` |
| An app launch can suspend observation while focus changes | Simulated a competing manager for a minute | Discard queued window actions instead of applying them at resume | `aCommandDuringARivalSessionCannotActOnLaterFocus` |
| An app can be ignored after a pass has read it but before it moves | Injected the rule change during another app’s move | Revoke the pass immediately | `ignoringAnAppStopsItsMovesInTheCurrentPass` |
| A second manager can start after login and rearrange a tiled window | Simulated a rival and a changed frame after startup | Suspend tiling passes until the rival exits | `aRivalStartingLaterSuspendsWritesUntilItExits` |
| A resize is cut off one point above the Dock, or above the bottom of a display without the Dock, measured from the window's position at that moment. The call still reports success | Measured, 27.2.1. With a 58 point Dock on a 982 point display every resize ended at 923 | Sizes, moves, then sizes again | `tallTargetSurvivesResizeClippingAtOldPosition` |
| Moving a window down past the Dock or the bottom does not shrink it. Only setting its size there does. So a window that reaches below that line loses height when its frame is set in the usual order. It gets there by dragging, or when the Dock appears on its display | Measured, 27.2.1. An iTerm2 window came back 517 points tall instead of 888. On a display with the Dock it came back 881 points tall. That was reproduced exactly with its frames | Gives it its size at the top of the usable area and moves it down last | `aWindowBelowTheUsableAreaIsRestoredWhole` |
| Accessibility cannot give a window the full height of the usable area, though zooming can. With 890 points usable, 889 was the most | Measured, 27.2.1 | Accepts a restored window that is one point short | `aWindowThatFilledItsDisplayIsRestoredOnePointShort` |
| A window cannot be made taller than the usable area. The Dock counts, so an original can become too tall when the Dock moves to its display | Measured, 27.2.1, in any order of calls | A restore makes it as tall as possible, logs both sizes and drops the entry | `aWindowTallerThanItsDisplayIsRestoredAsTallAsPossible` |
| A window that arrives from another display can be limited to the height of the old one | Rust app, #428 | Asks again once the window has arrived | `Automatic.isClipped` |
| Terminals round their size up to whole character cells | Rust app | Accepts up to 40 points without stacking tiles | [Refused sizes](architecture.md#refused-sizes) |
| Some apps refuse a size, or change it 40 to 100 ms after the call | Rust app | Reads the frame back, learns the size and stops asking | [Refused sizes](architecture.md#refused-sizes) |
| Firefox can keep its height if that should change by a few points only, also while its width changes | Seen on 27.2 on 2026-12-26 in the window list: 1399 points instead of 1393 at several widths, while another window went from 1409 to 1393. A layout with another height in between helped. The exact limit and the cause in Firefox are not known | Gives it a size 100 points smaller and then the right one, see `Moves.detour`. A restore does the same | `aWindowThatIgnoresSmallChangesGetsItsSize` |
| Calculator cannot be resized, and setting `AXSize` of such a window is an error | Reported on 2026-12-26: the shortcuts could not move it although it is set to float. The cause was found in our rule for fixed windows. The attribute was not read live | Lets windows of floating apps be moved without a resize. Never tiles them | `aFloatThatCannotBeResizedGoesToOtherDisplays`, `aFloatThatCannotBeResizedNeverGetsATile` |
| System Settings can be made taller but not wider. It is a standard, resizable window for Accessibility, so it was tiled and left the rest of its tile empty | Seen on 27.2 on 2026-12-26: 740 points wide in a tile of 1268, with the full height | Floats it by default. As a tile it keeps its width and its neighbors take the rest, see [refused sizes](architecture.md#refused-sizes) | `onlySmallUtilitiesFloatUntilTheUserDecides`, `theNeighborTakesWhatAWindowCannotFill` |
| A window that is leaving fullscreen can fail its readback during the animation | Assumed | Undoes the writes of that app and reads it again | P2 in the [roadmap](roadmap.md) |

## Reading windows

| Behavior | Known by | What the code does | Evidence |
| --- | --- | --- | --- |
| Accessibility lists only the windows on the current Space | Rust app | Asks the window server which windows still exist. Never takes one missing window for a closed one | [Excluded windows](architecture.md#excluded-windows) |
| The window server also lists background tabs and closed windows that an app keeps. Both are off screen | Measured on 2026-12-24 with disposable windows | Never uses that list as proof that a window is open. One that is off screen and missing from Accessibility is confirmed as closed by a second read | [Closed windows](architecture.md#closed-windows), `ClosingTests.swift` |
| The window server can still show a window for a moment after Accessibility has dropped it and the notification came. If it was the last one of its app, the empty list does not tell a close from windows on another Space | Assumed from the fade of closing windows. It fits a report of 2026-12-26 (B35), where a neighbor took several seconds to fill the space. The delay was simulated, not measured with real windows | Reads the app every 75 ms for a second. A last window that is off screen and on no Space has closed | `theNeighborFillsTheSpaceSoonAfterTheClose`, `theLastWindowStaysWhileItMayBeElsewhere` |
| When a native tab changes, the window server swaps the two windows at once and at the same place. The other tab exists off screen before | Measured on 2026-12-24 with disposable windows. Other apps may take longer | Waits 300 ms instead of 75 ms if such a window is at the same corner | `ClosingTests.swift` |
| Changing a native tab changes the window ID. For a moment the app can list both tabs or neither | Rust app | Keeps the slot for a settle period | [`ghosttyReplayPreservesSlot`](../Tests/AzulejosCoreTests/ReplayTests.swift) · [Swift walkthrough](swift-walkthrough.md#3-identify-the-window) |
| There is no public way to get the window ID of an Accessibility element | Apple offers none | Looks up the private `_AXUIElementGetWindow` and fails the AX connection with `AccessError.unsupported` if it is missing. Only denied or disabled access counts as permission loss | `withoutTheWindowCallAnAppCannotBeRead` |
| The update window of Sparkle is a standard window that is not modal, like the main window of its app. Its `AXIdentifier` is `SUUpdateAlert` in every language, from the name in Sparkle's nib file | Seen on 2026-12-27 with the copies of Sparkle in iTerm2 and Transmission, loaded into a test process. Those of Ghostty, Rectangle and Postgres have the same `NSWindow.identifier`. Sparkle 1.16 in VLC seems to have none. Not seen with a real update | Reads the identifier of every window that could be tiled and [floats](architecture.md#window-kinds) one with exactly this name. Update windows that an app made itself are tiled | `onlyTheNameThatSparkleGivesItsWindowMakesAnUpdateWindow` |
| The window in which Finder shows the progress of a copy also asks whether to replace a file. It is a standard window that is not modal, and its style lets it be resized and minimized but not closed. Its `AXIdentifier` is `Progress`. `NSWindow.identifier` does not have that name, because the nib file sets it for Accessibility only | Measured on 27.3.1 on 2026-12-30 with `ProgressWindow.nib` of Finder, loaded into a test process. No other of its 77 nib files has a window of this name. Seen on the same day with a real copy: the window that asks floats by this name | [Floats](architecture.md#window-kinds) a window of this name in Finder only, because the word is common. If Apple renames it, it is tiled like any other. Buttons are not used: a window with a sheet cannot be closed either | `onlyFinderHasACopyWindow` |
| AppKit calls a standard window a dialog as long as it is not on screen | Measured on 27.3.1 on 2026-12-30 with windows of a test process | Nothing. Only windows on screen are read as standard. Order a test window in before reading its subrole | None |
| A minimized standard window can be reported as a dialog | Assumed | Checks for minimized before the kind of window | `Exclusion.classify` |
| Some windows do not answer for every attribute | Rust app | Reads attributes only when needed and tells a missing one from a failed read | `Accessibility.lacking` |
| While the screen is locked, Accessibility reports every window as gone | Rust app | Runs no pass while locked. Startup also waits before restoration and retries after unlock, tested in `launchRecoveryWaitsThroughLockAndTransition` and `tilingComesBackAfterAccessIsLostWhileTheMacIsLocked` | [Observation loop](architecture.md#observation-loop) |
| An app that hangs blocks each call until its timeout | Apple | Uses a 500 ms timeout and reads that app less often | `ObservationSchedule` |

## Quitting and launching apps

| Behavior | Known by | What the code does | Evidence |
| --- | --- | --- | --- |
| `NSRunningApplication.launchDate` is `nil` for Finder, and for apps that Launch Services did not start. It does not get a value later. The kernel knows the start of every process, up to 55 ms after the launch date where there is one | Measured, 27.2, on 2026-12-27 with Finder, five other apps and a disposable app, started with `open` and directly | Uses the launch date and otherwise the start from the kernel. Before, such apps were left out without a word in the log. The launch date stays first, because saved originals are found by it | `anAppWithoutALaunchDateIsKnownByTheStartOfItsProcess` |
| An app that quits can close its windows one by one before its process exits | Rust app | Remembers windows that closed less than 10 s before the exit | `windowsClosedJustBeforeTheExitAreRemembered` |
| A relaunched app can open its windows at their last frames | Assumed. Depends on the app and on **Close windows when quitting an application** in System Settings | Prefers the place with the same frame, then the same size | `aRelaunchedAppGetsItsTilesBack` |
| Its windows can appear one by one over several seconds | Assumed | Keeps places for 60 s after the app has windows | `windowsThatAppearOneByOneEachGetAPlace` |
| iTerm2 opens a new window at a frame it chooses, which can be on another display than its focused window | Observed on 2026-12-24 with three displays. Its settings hold saved frames per window number, which are the likely source | Tiles the window on the display that had the [focus](architecture.md#new-windows) | `aNewWindowOpensOnTheDisplayWithFocus`. Real windows are part of P2 |
| Telling iTerm2 by AppleScript to create a window brings its windows on all displays to the front | Seen on 2026-12-24 with a Karabiner-Elements rule that runs `osascript` for ⌘↩. The likely cause is that the script activates iTerm2, not isolated. Azulejos raises nothing when a window opens | Nothing. If the focus was in another app, iTerm2's last used window can come to the front before the new one, and the new one would then open on that display. Tried with Firefox in front on 2026-12-24, it opened on the right display | None |
| `CGWindowListCopyWindowInfo` lists the windows of all displays in one front to back order, and the focused one is first | Observed once on 2026-12-24 with three displays. That the window before it comes second is assumed | Takes the window behind a new one as the one that had the focus | `focusInAnAppThatIsNotManagedCounts` |
| A Dock tool such as DockDoor can show a window at the normal level that never has the focus | Observed on 2026-12-24 | Counts only windows of apps with a Dock icon | `Desktop.windows`. No test |
| macOS or the app chooses the Space on which a window opens again | Assumed | Gives a window only places on a desktop that is shown, or on a display that is away | `aWindowIsNotSentToADesktopThatIsNotShown` |

## Focus

| Behavior | Known by | What the code does | Evidence |
| --- | --- | --- | --- |
| From macOS 14 an app in the background can be refused when it activates another app | Apple. The Rust app found that setting `AXFrontmost` still works | Raises the window, sets `AXFrontmost` and also activates the app through AppKit | `Accessibility.raise`. P2 tests it |
| Background apps can each report a focused window. The menu itself may become active | Modelled with two synthetic apps and Azulejos with and without a key window. Native tracking still needs P2 | Match the frontmost launch and focused window across all displays. Keep the previous app when only the menu is active | `menuChecksOnlyTheFrontAppsObservedWindowIncludingFloats` |
| macOS raises the window that gets focus. No public call puts a window of another app in front of or behind others without that, so the windows behind can be in any order | Apple documents `AXRaise` and activation only. That there is nothing else is what we know, not proven | The Stacked layout gives each window a place that shows a part of it in every order, and never tries to order them | `everyWindowShowsAPlaceToClickInEveryOrder` |
| The close, minimize and zoom buttons of a window behind others work with one click, without focus | Known from using macOS, not measured here | Nothing. In a stack they can be in the strip that shows, and the user guide says to click beside them | [Stacked](user-guide.md#stacked) |
| An app opens its next window a little further right and down, often with the same size. In a stack that can be exactly where another window of the app is | Assumed from the usual cascade of AppKit | Takes it for a window of its own, because the other one is still on screen, and saves its own frame as its original | `aNewWindowOnAnotherPlaceIsNoTabOfTheOneThere` |
| A tab can replace the window in a slot between opening the menu and acting on a click | Synthetic replay of tab replacement | Check the process launch, slot and physical window before raising. Ignore a stale selection | `menuFocusRaisesOnlyTheSelectedBindingIncludingFloats` |
| When a SwiftUI menu updates, each item gets its title, image and submenu again. The submenu is set to `nil` and then to the same object, also if nothing changed. If a submenu is open, it closes with all those inside it. The menu itself stays open and loses its highlight | Seen on 27.2.1 in a real `MenuBarExtra` menu of a small app of its own, driven by its own key events. Without an update, and with updates held back as here, the submenu stayed and clicks arrived. The same writes happened in Azulejos's own menu while SwiftUI made it | Builds the menu with AppKit when it opens and leaves its items alone until it closes | `theItemsOfAnOpenMenuStayWhileWindowsChange` |
| An `ObservableObject` announces an assignment also if the value is equal, so every view that observes the manager is evaluated at every pass | Counted in a test of the former SwiftUI menu | The menu listens only while it is open, and its icon never | `StatusMenu`, `SettingsRequests` |
| The view of a menu item gets clicks and, while its item is highlighted, key presses other than the arrows. Clicks in it leave the menu open. The menu does not draw its highlight. `menu(_:willHighlight:)` comes before `isHighlighted` changes | Measured on 27.2 in real menus with key events of the app itself. That clicks leave the menu open is documented by Apple | Draws the highlight as the delegate says and closes the menu itself | `WindowRow`, `aRowFloatsItsWindowWithTheButtonOrSpace` |
| A standard menu item with an image shows none | Seen on 27.2 in a real menu | Windows use a view of their own in every mode, so their icons show | `WindowRow` |
| A SwiftUI menu item that is not shown has no action to send, so a test cannot click it | Seen on 27.2.1 with `NSHostingMenu` | Tests call what the item calls | `stopWorksInAMenuThatIsOutOfDate` |
| Just after a focus change Accessibility can still name the window before | Rust app | Uses the tile that was raised last until Accessibility has caught up | `Automatic` |
| A request to raise a window that timed out can still be carried out later and take the focus then | Assumed, as for moves | Nothing. A command given meanwhile is about the window that has focus in the pass | `Truth.raising` |
| A shortcut says nothing about focus. Between the key press and the next read the user can click elsewhere | Follows from reading focus only in passes | A command is about the window that has focus in the first pass that reads its app | `Truth.Press.isSeen` |
| An app that has never answered does not say which window has focus. The window server lists the windows on screen front to back without asking it | Apple, `CGWindowListCopyWindowInfo`. That the first one has the focus is assumed | A waiting command remembers that window and is refused if another one has focus once the app answers | `aWaitingCommandDoesNotFollowTheFocusWithinASilentApp` |
| No pass can run in Mission Control, while a button is held or while the Mac is locked, but shortcuts can still arrive. During sleep `SuspendingClock` stops | Follows from the loop and from Apple's description of the clock | Counts the age of a command from the key press and drops window commands on sleep | `aCommandGivenInMissionControlIsCarriedOutOnlySoonAfter`, `sleepDropsWindowCommandsAndKeepsSettings` |

Some apps, such as Arc, accept a focus request and still stay behind. The Rust app repeats the request. The Swift app does not do this yet.

## Shortcuts and typing

| Behavior | Known by | What the code does | Evidence |
| --- | --- | --- | --- |
| macOS can accept a shortcut that another app already has. Both apps then get the key and neither is told | Assumed | Reports the refusals it does get and asks the user to quit Rectangle | `Shortcuts`. P2 tests it |
| The list of macOS's own shortcuts marks every arrow key as pressed with Globe, also Control-Left and Control-Right, which switch Spaces without it. So it does not show which ones need Globe. From macOS 15 window tiling uses Globe with Control-Option-Shift and an arrow, among others | Measured, 27.2.1, with `CopySymbolicHotKeys` | Registers such keys and shows a note, not an error. No default uses them | `ShortcutProblem.system` |
| Option, alone or with Shift, types characters on many keyboards, such as @ | Rust app, #783 | Does not take a key that types something | `aChordNeededForTypingIsReportedAndNotTaken` |
| A character can be on another key or need Shift, depending on the input source | Rust app, #974 | Looks up the key again when the input source changes | `characterKeysFollowTheInputSource` |
| While a password is typed, macOS can withhold keys from other apps | Rust app | Says so and registers the shortcuts again afterwards | `secureInputIsShownAndEnds` |
| VoiceOver uses Control-Option by default, like many of our shortcuts | Apple | Nothing. The user guide says to change one of them | [Shortcut problems](user-guide.md#shortcut-problems) |

## Dragging with the pointer

| Behavior | Known by | What the code does | Evidence |
| --- | --- | --- | --- |
| Nothing tells who changed a window's frame: the user, its app or macOS | Rust app | Counts it as the user's only if a mouse button was down within the last second and after our last write | `aLateCorrectionAfterADropIsNoGesture` |
| While a tab is dragged out of a window, no window changes, so no Accessibility notification arrives until the new window opens after the drop | Reported on 2026-12-26 with Firefox, whose new window went back to the display it came from in some of the drags. The cause was found in the code and simulated. How long Firefox takes to open the window was not measured | A global monitor for drags tells that the button is down. A new window under the pointer counts as dropped there for 3 s | `aTabThatIsDraggedOutBetweenTwoPollsStaysWhereItIsDropped`, `aDropCountsForThreeSeconds`. That the monitor hears the drag of a tab is not tested |
| An app can resize its window while it is dragged to another display | Rust app, #429 | Treats it as a move if both edges went the same way | `Gesture` |
| The window server knows the frames of all windows on screen, in the coordinates of Accessibility and from front to back. Reading them needs no permission and asks no app | Measured, 27.2: 0.2 ms for 13 windows. That they are current during a drag is assumed | Places the outline by them and reads no app during a drag | `theOutlineFollowsADragAndShowsWhatTheReleaseDoes`. P2 tests it |
| A window stops at the menu bar while the pointer goes on, and then it sends no events | Assumed | Samples the pointer every 20 ms while the button is down | `theOutlineFollowsADragAndShowsWhatTheReleaseDoes` |
| A panel hides when its app is not active, unless `hidesOnDeactivate` is off | Apple | Turns it off for the outline, since the app of the dragged window is active | [LandingOutline](../Sources/Azulejos/LandingOutline.swift) |
| A window with separate Spaces is cut off at the edge of its display | Apple | The outline glides only within one display and otherwise appears at the new place | `LandingOutline` |
| macOS moves windows itself when the displays change | Rust app, #405 | Does not take frames seen then for a wish of the user | `aFloatComesBackWithItsDisplay` |
| From macOS 15 dragging a window to a screen edge can tile it, if that is on in System Settings under Desktop & Dock | Apple. What it does together with our own snapping is assumed. The switch is for all windows, not for each one | Snaps tiles and floats itself. The README says to turn the one of macOS off | P2 tests it |
| Dragging a window to the top of a display and on can open Mission Control, unless that is off in System Settings under Desktop & Dock. The key is `enterMissionControlByTopWindowDrag` in `com.apple.dock` | Apple. What it does together with our own snapping is assumed | Nothing yet. The README says to turn it off | P2 tests it |
| The pointer stops at an outer edge of the displays, but passes over one that two displays share. So a snap is easy at the first and needs aim at the second | Assumed. The Rust app has no snapping | Counts 6 points at the sides and the bottom, and the whole menu bar at the top | `edgesAreThoseOfTheWholeDisplay` |

## Displays, Spaces and sleep

| Behavior | Known by | What the code does | Evidence |
| --- | --- | --- | --- |
| The session can lock between two restore writes | Simulated a lock during the first move and retried after unlock | Recheck the desktop before each move and keep untried originals | `lockingDuringRestoreStopsTheNextWrite` |
| A display can get another ID when it is connected again. Its UUID stays | Rust app | Uses the first ID seen for a UUID | `DisplayIdentities` |
| `CGSCopyManagedDisplaySpaces` gives each desktop a UUID. That of the first desktop ever made is an empty string. macOS also has them on disk, in `com.apple.spaces.plist` | Measured, 27.2.1, reading only | Names desktops by them in `places.json`, the empty one too. If they are missing or not unique it uses the order of the desktops | `desktopsAreNamedByTheUUIDsOfTheWindowServer` |
| The UUIDs of desktops stay the same when the Mac restarts, but the IDs of Spaces and displays can change | Assumed, because the UUIDs are on disk | Finds saved places by UUID only | `everythingReturnsAfterTheMacRestarts`. P2 tests it |
| macOS can reorder desktops by recent use, so their order does not name them | Apple, a setting under Desktop & Dock | Prefers the UUIDs | `Desktop` |
| Two monitors of the same model may be told apart only by their connector, so swapping the cables could swap their UUIDs | Assumed. Three displays, two of them the same model, have different UUIDs | Nothing. The layouts and remembered places of the two would be swapped | None |
| macOS may name no Space for a minimized window | Assumed | Accessibility still lists it, so it counts as a window of its own and not as a tab in the background | `aWindowThatWasMinimizedBesideAnotherIsNotItsNextTab` |
| Displays disappear and return in steps | Assumed | Waits 500 ms, at most 2 s | `ObservationSchedule` |
| An AX write can return `cannotComplete` before its effect is visible | Assumed, delayed fake backend in `timedOutWriteThatLandsAfterRollbackStillHasAnOriginal` | Keeps the original through rollback, even on immediate readback at the original frame |
| A previous app can launch after a fresh installation with no earlier folder | Simulated with two managers and temporary folders in `anEarlierCopyCannotStartAfterAFreshInstall` | Creates and locks the earlier folder at startup |
| A valid recovery file can change while a restore is running or while the user decides to clear exited apps | Simulated in `RecoveryBoundaryTests.swift` | Refuses to retire entries against a different record |
| A window may move between batch preflight and its turn to be written | Assumed, simulated by `aDragBetweenBatchWritesSurvivesRollbackAndStop` | Reads the frame again and rolls back earlier moves on a mismatch |
| AX can omit a window while the window server still reports it at the same frame as a focused neighbor | Assumed, simulated by `aVisibleWindowCannotGiveItsOriginalToAFocusedNeighbor` | Keeps the original with the visible window |
| A tab can change while the app is excluded after a failed restore | Assumed, simulated by `aTabSwitchDuringFailedReleaseKeepsTheOriginal` | Reconciles outstanding slots on the first complete read after rejoining |
| A tab can change while Azulejos is not running, or on a Space that is not shown. The new one stands exactly where the old one was tiled | Assumed from how tabs swap, simulated by `aTabThatChangedWhileNothingWasTiledGetsTheOriginal` and `aTabThatChangesOnAHiddenSpaceAfterTheTakeoverGetsTheOriginal` | Finds it by that frame and gives it the original of the old one |
| When displays change, macOS moves windows and can keep their size | Assumed, simulated by `longRandomSessionsWithTakeoversKeepEveryInvariant` | A size match alone proves nothing. A window that is no longer in its saved place and has another ID counts as a new one |
| A window can overlap a remaining display by a few points after the display above it disconnects | Assumed, simulated by `aSliverOnAnotherDisplayDoesNotPermitRestoration` | Leaves new windows like this alone and keeps existing originals until their top edge has a display again |
| Several windows of an app can stand at exactly the same frame, also on different Spaces | Simulated by the random sessions, where a window takes the remembered float place of another one | Does not take one for a tab of the other if both were on a desktop at the same time | `aWindowIsNoTabOfOneItWasOpenBeside` |
| A tab gets on a desktop in the same moment in which the tab in front of it is dragged away. It may not be ready for tiling at once | The swap at once was measured when a tab changes. That it is the same when one is dragged out, and the delay, are assumed. Simulated by `aTabLeftBehindWaitsWithTheOriginal` | Gives it the original of the other one at the first read |
| A background tab can report a Space, though most do not. On a desktop that is not shown nothing tells it from a window | Follows from the measurement below. Simulated by `theNextTabInFrontGetsTheOriginal` and `aTabOnAHiddenDesktopIsNotTakenForAWindow` | Does not count it as a window of its own until its desktop is shown |
| A window with a usable AX binding can belong to several Spaces or a fullscreen Space | Assumed, simulated by `writeChecksRespectSpaceMembershipEvenWithAnAXHandle` | Checks observed and fresh Space membership before writes, including rollback and restore |
| A transition may hide a window from both lists, including just after an app rejoins | Assumed, synthetic omissions in `RecoverySafetyTests.swift` | Discards uncommitted closure decisions and requires repeated complete misses for saved windows without slots |
| With **Displays have separate Spaces** off, a fullscreen window turns the other displays black. Changing the setting needs a new login | Seen | Recommends leaving it on, and is built for that | [Spaces and displays](user-guide.md#spaces-and-displays) |
| Nothing public tells which Space a window is on or which one a display shows. The private window server calls do, for windows on every Space, including those that Accessibility does not list | Measured, 27.2, reading only. 152 windows took about 6 ms. `CGSCopyManagedDisplaySpaces` names displays by UUID | Looks the calls up at launch and only reads. Without the connection or either Space lookup everything counts as one Space. Animation detection is independent | `Spaces`, `SpaceTests.swift` |
| A private call can be gone in another macOS. It is then not found at launch, and the app still starts | Assumed. All five are in 27.2.1. CI looks for them on every version it runs | Without `_AXUIElementGetWindow` no app is read or moved. Without the calls for Spaces everything counts as one Space. Without `SLSManagedDisplayIsAnimating` only the detection of slides is lost | `PrivateCallTests.swift` |
| A window across two displays belongs to the Space of the one that has most of it | Assumed. The test world does the same | Does not take that for a move by the user while the window is where its tile was | `aTileThatReachesOntoTheNextDisplayStaysAtHome` |
| Most closed windows that an app keeps, and most background tabs, are on no Space | Measured, 27.2 | Never takes a window without a Space for moved. It counts toward a close only if it is also off screen and missing from Accessibility | `WindowTracker`, `theLastWindowStaysWhileItsNextTabIsNotReady` |
| A fullscreen window has a Space of its own. While a display shows it, a window moved there would be behind it | The Space of its own is from the Rust app. The rest is assumed | Puts no tile, float or restored window on a display that shows one | `aRestoreWaitsForTheDesktopOfItsDisplay` |
| While Spaces slide, windows report frames on the way | Rust app | Holds automatic passes for 700 ms after a Space notification or the end of a detected transition | `ObservationSchedule.slide` |
| `SLSManagedDisplayIsAnimating` says whether a display is changing its Space | Rust app. On 27.2 the call exists and was false at rest. Its answer during a slide was not measured | Waits while it is true. The notification for a new Space starts the wait too | `Spaces.transition` |
| Mission Control, App Exposé and Show Desktop cover a display with a window of the Dock on layer 18. From macOS 27 it belongs to the window manager, on layer 18 or 19. Stage Manager has small ones there | Rust app | Holds automatic passes while detected. Standalone restoration also waits for a clear desktop. Manual preview can still read | `Spaces.isOverview` |
| No app but the user can take a window to another Space. An app can move its window to another display, as long as that Space is shown | Assumed | Follows a window to a new Space. After Mission Control it follows it to a new display too, and otherwise puts it back | `Arrangement.followSpaces` |
| The Spaces of a display that is disconnected move to another display, and macOS moves the windows of a Space that is removed | Assumed | Keeps the tiles under the display and Space they had. A Space with a new ID keeps its arrangement if all its windows went there | `Arrangement.followSpaces` |
| A window assigned to all desktops is on several Spaces at once | Assumed | Filters it from tiling when multiple memberships are reported. Restoration rechecks this filter even for a bound window | `Spaces.locate`, `Accessibility.exclusion` |
| No public API moves another app's window to a different Space | Apple offers none | Leaves that to Mission Control | None |
| Lock notifications are held back from an app that is not active, unless it asks for immediate delivery | Apple | Asks for immediate delivery | `ObservationSources` |

## Swift build tools

On macOS 15, [CI reached the 15-minute job limit](https://github.com/elzoona/azulejos/actions/runs/51704637558) while macOS 26 and 27 passed. Cancelling a local `Session.advance` at `e3db7ef` reproduced a spin lasting over 90 seconds. Cancellation ends the async stream in `ManualTime.idle()`, which returns zero. Treating zero as a deadline moved the test clock backwards and kept the main actor busy forever. The [regression](../Tests/AzulejosCoreTests/EnrollmentTests.swift) cancels a pending advance and checks that the clock stays put and releases its waiter. Polling helpers also stop on cancellation.

In an [earlier macOS 15 run](https://github.com/elzoona/azulejos/actions/runs/51704192250), two tests exceeded one minute and many finished together after 60–69 seconds. Time spent waiting for the main actor counts toward that limit. CPU contention from the randomized sessions is a suspected cause of the delay. The host tests share a limit below the job timeout. They take turns on the main actor, so the clock of each runs for almost as long as the whole suite. It took 152 to 247 s on macOS 15 for `main` on 2026-12-26 and 367 s in a [slower run](https://github.com/elzoona/azulejos/actions/runs/52010862788), where one test exceeded the limit of five minutes. The limit is ten minutes since then. All of this was measured before the tests were compiled with `-O` and most random sessions moved to the [stress run](architecture.md#random-sessions).

A clean `scripts/test` run at `16723a3` produced the Azulejos executable before running tests. The [test target](../Package.swift) depends on both Swift targets, so [the check script](../scripts/check) uses that build once. Recheck this if the test dependencies change. Bundling and signing still require `scripts/build`.

`scripts/test` compiles with `-O`, measured on 2026-12-26 on 27.2 with the 663 tests of that day. They took 14 s instead of 124 s, nearly all of it in the random sessions. `-O` also turns `assert` off, so the script turns it on again with `-assert-config Debug`. A release build (`-c release`) ran them just as fast. It was dropped because it took about two minutes to build, also after touching a single file, and it needs `-enable-testing`, which must not get into the app that `scripts/build` makes.

The SDK of the Command Line Tools declares `@State` of SwiftUI as a macro but has no plugin for it: `external macro implementation type 'SwiftUIMacros.StateMacro' could not be found`. Measured on 2026-12-24 on 27.2. State of a view is therefore a `@StateObject`, as in [SettingsView](../Sources/Azulejos/SettingsView.swift).

With `pipefail`, `ps | grep -q` can fail although it found a match. `grep` leaves at the first match, and `ps` then ends with SIGPIPE (141), which becomes the result of the pipe. Measured on 27.2 on 2026-12-25: the check of `scripts/install` missed the running app 40 times out of 40, and an installation started while Azulejos was open. [The shared check](../scripts/running) uses `awk`, which reads the whole list.

## Files

| Behavior | Known by | What the code does | Evidence |
| --- | --- | --- | --- |
| A file can disappear while a hidden app prevents all progress | Deleted a temporary journal during restore | Recheck even without a save, preserve memory and rebuild only if still absent | `failedRestoreCannotForgetAChangedJournal` |
| Atomic rename alone can replace a newer record, and unlink can delete it | Injected another save just before each operation on temporary files | Compare under a directory lock held through mutation and sync | `concurrentReplacementPreventsStaleJournalMutation` |
| `Data.write` with `.atomic` replaces a symbolic link by a file and leaves its target as it was | Measured, 27.2, with a temporary folder | Resolves the link before it saves the settings or places, so a file linked by a dotfile manager stays linked | `savingKeepsALinkToTheSettings` |
| `JSONDecoder` gives the byte at which JSON goes wrong as `NSJSONSerializationErrorIndex` of the underlying error, but not if the text ends too early. It accepts a comma after the last entry | Measured, 27.2 | The log names the line if there is an index, and otherwise says that the JSON is not complete. It never repeats the text of the system | `aFileThatCannotBeUsedSaysWhy` |

## Threads

| Behavior | Known by | What the code does | Evidence |
| --- | --- | --- | --- |
| A dispatch worker thread has a stack of 512 KB, and running over it ends the app. Our split trees are read by recursion, one step for each level. In a debug build, encoding one crashed between 140 and 150 levels and arranging one between 200 and 240 | Measured, 27.2.1, in the test process | At most 50 places wait. Open windows on one desktop have no limit | `onlySoManyPlacesWait` |

## Permission, signing and launching

A menu bar app without a Dock icon (`LSUIElement`) opens its first SwiftUI scene at launch, also if that is `Settings`. With `defaultLaunchBehavior(.suppressed)` on every scene no window opens, and each still opens on request. `openSettings` works from any SwiftUI view that exists, also one of zero size inside the button of a status item. The window gets the keyboard only after `NSApp.activate`. Measured on 27.2 with a small app of its own. [StatusMenu](../Sources/Azulejos/StatusMenu.swift) and [App](../Sources/Azulejos/App.swift) rely on it.

A `MenuBarExtra` with the window style has no way for the app to open it, and the button of its status item has no action. Measured on 27.2 with the same app. An `NSStatusItem` with an `NSMenu` opens from code with `performClick`.

| Behavior | Known by | What the code does | Evidence |
| --- | --- | --- | --- |
| `NSMenu.performActionForItem` does nothing in a process that never created `NSApplication.shared` | Seen in the test process, 27.2. The first clicks had no effect until another test created it | The menu helper of the tests creates it. The app always has one | `theMenuCanAlwaysReloadTheSettings` |
| `codesign --verify --strict` can report `CSSMERR_TP_NOT_TRUSTED` in a restricted sandbox | The same locally signed bundle verified on disk and met its designated requirement outside the sandbox | Verify with access to the user’s normal trust settings. Keep the pinned identity and signature checks | `scripts/build` |
| SwiftUI settings panes can render without bringing a window onscreen | Seen with `NSHostingView.cacheDisplay` for Apps at 560 × 680 and Shortcuts at 560 × 540 points. In a window that is never shown the text is as sharp as on a Retina display, and softer without one | Capture only the pane with an isolated settings folder, example rules and empty running-app and display lists. This avoids desktop content and does not test live input | [Apps](../site/apps.png), [Shortcuts](../site/shortcuts.png) |
| On a display that is not Retina the icon of a settings tab can jump by a pixel between redraws | Measured, 27.2, see [below](#icons-that-jump-by-a-pixel) | `TabIcon` aligns each symbol by its whole size | `theIconsOfTheSettingsTabsAreAlignedToWholePoints` |
| A menu template uses the shape’s opacity, so gaps between paths show through | Inspected AppKit renders at 18 and 36 pixels | The website tile would appear as a solid square. Use a transparent background and cut out each petal center so macOS can tint the mark | [MenuTile.svg](../Sources/Azulejos/MenuTile.svg) |
| `codesign --verify --strict` returned `CSSMERR_TP_NOT_TRUSTED` inside the sandbox for a locally signed build | The same bundle passed the same check with normal system access on 2026-12-24 | Verify with access to local trust settings before diagnosing a signing failure | Local app icon build |
| `iconutil` reported “Invalid Iconset” for a valid set of ten PNGs inside the build sandbox | The same files converted successfully with normal system access | Build the icon with the macOS tools before signing. A failed conversion stops the build before bundle replacement | `Tools/BuildIcon.swift`, `scripts/build` |
| AXTitle may be empty, unavailable or contain a document path | Defensive assumption, synthetic menu test | Skip titles containing a slash or backslash, use numbered app names as needed and stop asking that app for titles on a timeout | `menuListsManagedWindows`, `Accessibility.readMenuTitles` |
| An app can exit between the last observation and menu display | Assumed race | Check the launch before using its icon and fall back to a window symbol | `MenuBar.swift`, `Manager.swift` |
| Accessibility access follows the signature. With a stable certificate it survived a rebuild with another code hash. An ad hoc build can lose it | Measured with `scripts/check-accessibility` for the certificate | Uses a pinned identity when configured, otherwise selects Apple Development or falls back to ad hoc signing unless overridden | B8 in the [roadmap](roadmap.md) |
| macOS blocks a downloaded app that is not notarized. Since macOS 15 a Control-click no longer opens it, only **Open Anyway** in the system settings does | Documented by [Apple](https://support.apple.com/en-us/102445). Not tried with a download of Azulejos | Nothing. The README has the steps | [Download](../README.md#download) |
| `hdiutil create` can fail with “Resource busy” | Known from other projects, not seen here | Tries up to three times | `scripts/dmg` |
| `codesign -dv` does not list the certificates of a signature. `-dvv` does, as `Authority=` | Measured on 27.2 on 2026-12-25 with the same locally signed bundle | The build uses `-dvv` to see that the last build had a certificate. Without a pinned or Apple Development identity it then refuses an ad hoc build | `previous_signature` in `scripts/signing`, `scripts/test-signing` |
| After the bundle of a running app is replaced, Accessibility calls that involve it can fail with `kAXErrorAPIDisabled` (-25211), even though access is granted | Seen | The build and the installer stop while the app they would replace runs. The installer checks again after the build | `scripts/running`, `scripts/test-running` |
| A program without an app bundle runs as a background process and cannot be chosen as an app | Seen | The build leaves only app bundles in its output | B11 in the [roadmap](roadmap.md) |
| Accessibility access does not follow an app to a new bundle identifier, even with the same certificate | Measured, 27.2, on 2026-12-24: `scripts/check-accessibility` reported denied after the rename from `elzoona.spacegaucho.preview` to `elzoona.azulejos.preview`, and again with `ar.elzoona.azulejos` | Nothing. Grant access to the renamed app once | None |
| A program can use Accessibility on its own windows without permission, on its main thread. The same calls from a background thread hung | Measured, 27.2.1 | Nothing. Useful for trying things on a disposable window | None |
| Quitting by force skips restoration | Seen | Originals are on disk before the first move. The next launch reports `Azulejos started with pending restoration`, tries once to restore them and then tiles | [Restoration](architecture.md#restoration) |

### Icons that jump by a pixel

Found on 2026-12-26 in the gear of **Settings → General**, on macOS 27.2. Any app with a `TabView` in a SwiftUI `Settings` scene can have it. The same tabs in an app of their own, without any code of Azulejos, showed the same.

**What happens.** On a display with one pixel for each point, an icon stands now in one place and now one pixel further right and down. Its label stays. A click on another tab or a move of the window can change it. The selected tab does not decide it, because the same tab showed both. Photos of the window, 66 for each row, with 11 changes of tab at each of six window positions:

| Icon | `alignmentRect` at the large scale | Photos in the two places |
| --- | --- | --- |
| `gearshape` | 20.5 wide | 42 and 24 |
| `keyboard` | 24.5 wide | 37 and 29 |
| `hammer` | 24.5 wide | 33 and 33 |
| `rectangle.split.3x1` | 23.5 wide | 66 and 0 |
| `square.grid.2x2` | 19 wide | 66 and 0 |

On a Retina display the gear stood in one place in all 66.

**Why.** Suspected, not proven: AppKit centers the symbol by its alignment frame. With half points the icon falls between two pixels, and two ways of drawing it round differently. The half points alone do not explain it, because `rectangle.split.3x1` has them too and stays.

**What helps.** Copy the symbol and set its `alignmentRect` to its whole size. It stays a symbol, so macOS still picks its size and color. In 132 photos no icon moved. Each is drawn up to about two pixels larger or smaller than before on such a display.

**What does not.**

- Drawing the symbol into an image of a fixed size stops the jump and blurs the icon. The toolbar keeps the size of symbols, but scales any other image up or down to fill its button, which is 32 × 32 points. No size that was tried came out sharp: 26 × 24, 27 × 25, 27 × 27, 28 × 22, 28 × 24, 28 × 25, 28 × 27, 28 × 28, 29 × 23, 29 × 25 and 32 × 32.
- A symbol configuration is applied on top of the scale of the toolbar. `scale: .large` makes the icons much larger, and 13 points much smaller.

**How to see it.** `NSHostingView.cacheDisplay` draws no toolbar, so the real window has to be on screen. An app can photograph its own window with `CGWindowListCreateImage` and needs no permission for that. Compare the outermost dark pixels of each icon between photos. A single photo looks right.
