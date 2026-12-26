# Rust to Swift compatibility

This is a draft for roadmap item P3. It maps every user-facing feature in the Rust [controls](https://github.com/anomalyco/spaceman/blob/be3ad967e62a3dee2e34f77c131dc6d9a55ddbfc/docs/controls.md), [configuration](https://github.com/anomalyco/spaceman/blob/be3ad967e62a3dee2e34f77c131dc6d9a55ddbfc/docs/configuration.md) and [limitations](https://github.com/anomalyco/spaceman/blob/be3ad967e62a3dee2e34f77c131dc6d9a55ddbfc/docs/limitations.md) to the Swift code or a [roadmap](roadmap.md) ID. Swift behavior was reviewed on 2026-12-24. The links go to Spaceman at the commit the Rust app was forked from. What the fork added, such as one workspace per display, is only in its local copy. The [decisions](#decisions) section records the choices for 1.0. The unassigned features still need an answer.

| Status | Meaning |
| --- | --- |
| Supported | Works in the Swift app, with the source or test named. Live behavior on real apps still needs P2. |
| Partial | Some of the behavior works. The note gives the gap, and the roadmap ID owns the rest. |
| Planned | Not in the Swift app. The roadmap ID covers it. |
| Deferred | Not planned for 1.0. Rust Labs need D1 to accept them first. |
| Unassigned | Not in the Swift app, and no roadmap item covers it. See [features without a roadmap ID](#features-without-a-roadmap-id). |
| Dropped | Left out of Swift. See [decisions](#decisions). |
| Proposed drop | Recommended to leave out of Swift. Not confirmed yet. |

Azulejos tiles every included app on every display. It saves the layout, the gap, the choice of apps, the shortcuts and the places of windows between launches. "Settings" in the Rust column means the app's Settings window.

## Shortcuts and focus

Rust defaults are shown. Swift has its own [defaults](../README.md#shortcuts), and every shortcut can be changed.

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Cycle windows | Option-backtick and Shift go through tiles, then floats, on the workspace | Supported | T2 | Cycles the tiles of all displays, then the floats. No default shortcut. `focusCyclesAcrossAppsAndDisplays`, `aFloatLeavesTheTreeAndIsNotWrittenAnyMore` |
| Focus by direction | Option+H/J/K/L, including across displays | Supported | T2 | `directionalFocusFollowsFramesAcrossDisplays`. An empty display cannot take focus. Directions reach tiles, not floats |
| Last used window | `focus recent`, unbound, on the current workspace | Unassigned | None | The session keeps the order of focus. No command uses it for this yet |
| Focus one window only | Sibling windows of the app stay behind on other displays | Partial | T2 | [Accessibility](../Sources/Azulejos/Accessibility.swift) raises one window, then [Manager](../Sources/Azulejos/Manager.swift) activates the app. Sibling order is untested. |
| Move or nest a tile | Option+Shift+H/J/K/L, including across displays | Supported | T2 | `aTileMovesPastItsNeighborThenDocksThenLeavesForTheNextDisplay` |
| Toggle split axis | Option+/ flips the workspace's root split | Supported | T2 | ⌃⌥⌘T, for one display. `sizesBalanceTurnAndFullscreenLayout` |
| Resize a tile | Option+- and Option+= change it by 50 points. The CLI also sets an exact width or height. | Partial | T2 | By 50 points. An exact size needs a CLI. `sizesBalanceTurnAndFullscreenLayout` |
| Balance a split | `balance` equalizes the immediate split | Supported | T2 | `sizesBalanceTurnAndFullscreenLayout` |
| Fullscreen Layout | Option+Shift+F stacks all tiles at full size without native fullscreen | Supported | T2, T16 | A layout of the display here, not a switch beside it. `theFullscreenKeyChoosesThatLayoutAndGoesBackToTheOneBefore` |
| Float or retile | Option+Shift+Space. The state survives switches and restarts. | Supported | T2, W4 | `aFloatReturnsAsAFloat`, `aFloatLeavesTheTreeAndIsNotWrittenAnyMore`, `aFloatComesBackWithItsDisplay` |
| Pin | A float that shows on every workspace of its display | Dropped | None | A float leaves the tile tree and stays on its macOS Space. It does not follow Space switches. See [decisions](#decisions) |
| Switch or send to a workspace | Option+1 to 0 and named letters. Shift sends the window. A repeat cycles windows. | Deferred | None | See [decisions](#decisions) |
| Previous workspace | Option+Tab, across displays | Deferred | None | See [decisions](#decisions) |
| Step along workspaces | `switch next` or `prev`, and `move next` or `prev`, on one display | Deferred | None | See [decisions](#decisions) |
| Move window to another display | `move-display`, unbound, follows the window | Supported | T2 | Focus goes with the window. `sendingGoesAroundTheDisplaysWithFocus` |
| Move workspace to another display | Option+Shift+Tab | Deferred | None | See [decisions](#decisions) |
| Send tab to workspace | `move-tab` uses the app's Move Tab to New Window menu item | Deferred | None | See [decisions](#decisions) |
| Rebind or unbind | `[shortcuts.bindings]` or Settings, with a recorder | Supported | T3 | A Shortcuts pane with a recorder. `shortcutsFollowTheKeyboardAndTheSettings`, `shortcutsAreSavedWithMistakesInPlace` |
| Base modifier | `alt` by default. Settings offers ⌥, ⌃⌥ and ⌃⌥⌘. | Planned | U1 | Each shortcut can be changed on its own |
| Turn off default shortcuts | `defaults = false` keeps only custom bindings | Partial | U1 | Each can be cleared, not all at once |
| Shortcut conflict | Tiling pauses with `Hotkeys unavailable` | Supported | T3 | The shortcut is named and tiling starts without it. `aRefusedShortcutIsNamedAndTilingStillStartsAndStops`, `oneBadBindingCostsOnlyItself`. macOS does not report every conflict |
| Keyboard layouts | Character keys follow the input source. Chords needed for typing are skipped. | Supported | T3 | `characterKeysFollowTheInputSource`, `aChordNeededForTypingIsReportedAndNotTaken` |
| Secure Input | Plain Option chords pause and the holding app is named | Partial | T3 | Shown until it ends. The app that holds it is not named. `secureInputIsShownAndEnds` |
| Option-click keeps the app visible | `option_click_keep_visible`, on by default | Unassigned | None | |
| Input queue | Up to 64 commands and gestures run in order while busy | Supported | T3 | Up to 32 commands. `theQueueIsBounded`, `aCommandIsCarriedOutOnceHoweverOftenPassesAreDiscarded` |

## Gestures and pointer

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Trackpad swipe | `trackpad_swipe`, on by default. A horizontal swipe steps through workspaces. | Deferred | None | See [decisions](#decisions) |
| Swipe tuning | `trackpad_swipe_fingers` (3 or 4), `trackpad_swipe_threshold` (3 to 40%) and `trackpad_swipe_suppress_scroll` | Deferred | None | See [decisions](#decisions) |
| Drag a tile | Previews the landing slot, then swaps, splits or docks | Supported | T3, T5, T6, T10 | Swaps, docks to a side of a tile or moves to another display, decided by the center of the window. At an edge of a display it gets that half, at a corner a quarter and in the middle of the top all of it, also when it is alone. An outline shows the result during the drag. `aTileTakenToAnEdgeGetsThatHalf`, `aLoneTileGetsThePartItIsTakenTo`, `aDroppedTileSwapsOrDocks`, `aTileDroppedOnAnotherDisplayMovesThere`, `theLandingIsWhereTheWindowGoes` |
| Resize with the pointer | Updates split weights | Supported | T3 | `aDraggedEdgeResizesTheSplit`, `aDragIsReadOnceTheButtonIsReleased` |
| Drag a float to another display | The float joins that display's visible workspace | Supported | T3 | `aFloatBelongsToTheDisplayOfItsCenterAndIsRetiledThere` |
| Mouse follows focus | `mouse_follows_focus` is `off`, `display` or `window` | Unassigned | None | |

## Layout and window eligibility

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Automatic tiling | Tiles eligible windows of all apps | Supported | T1 | All regular apps that the user includes. `everyAppIsTiledOnItsOwnDisplay`, `longRandomSessionsKeepEveryInvariant` |
| Dwindle layout | Default. New windows split the focused tile along its longer side. | Supported | T2 | Also the default. [LayoutTree](../Sources/AzulejosCore/LayoutTree.swift), `aNewWindowGoesBesideTheFocusedTileOfItsDisplay` |
| Columns layout | New windows join the focused tile's split as equal siblings | Supported | T2 | [LayoutTree](../Sources/AzulejosCore/LayoutTree.swift), `aNewWindowGoesBesideTheFocusedTileOfItsDisplay`. Swift also has rows. |
| Inner gap | 0 to 48 points, default 0 | Partial | U1 | Same range, but one value sets both gaps, and defaults to 8. `settingsStartWithDefaultsAndSurviveRelaunch`, `automaticRequiresConsentAndStopsBeforeFirstTick` |
| Screen-edge gaps | `outer` plus a value per edge, 0 to 128 points | Partial | U1 | The edges use the inner gap. `displaysReconnectAndTabKeepsWeightedSlot` |
| Lone-window size limit | `single_window_max_width` and `single_window_max_height` center one tile on wide displays | Unassigned | None | T2 covers minimum sizes, not this limit |
| Open new windows floating | `float_new_windows` | Planned | U1 | T2 has floats |
| Reflow on close, minimize or hide | Immediate | Supported | B4, R2 | Minimize and hide reflow at once. A closed window needs a [second look](architecture.md#closed-windows) first, usually within half a second. `minimizedAndHiddenWindowsReturnAndSessionStaysQuiet`, `closingEveryWindowStillRetiresTheSlots` |
| Native fullscreen | The slot retires after 2 seconds and the window returns to its old position | Supported | R2 | Siblings fill the space and the window returns to its place. Live check in P2. `excludedSlotLastsAsLongAsItsWindow` |
| App refuses a size | The tile grows to its minimum and siblings shrink | Supported | T2 | Siblings also take what a window cannot fill. `refusedSizesSettleWithinOnePass`, `terminalsThatRoundTheirSizeSettle`, `aLateAnswerIsLearnedAndNotFought` |
| Native tabs | A tab change keeps the slot, order and weight. Unclear changes wait. | Supported | B2, R2 | `ghosttyReplayPreservesSlot`, `ambiguityCanResolveBeforeExpiry`, `reportedCaseReplay`, `tabSwitchAfterADiscardedPassKeepsSlotAndFirstOriginal` |
| Standard windows | Tiled by default | Supported | B4 | [Accessibility](../Sources/Azulejos/Accessibility.swift) requires a movable, resizable standard window |
| Dialogs and fixed-size windows | Float on their workspace | Partial | T2 | Swift leaves them alone, so they stay where the app puts them. Fixed-size windows of apps that are set to float can be moved with the shortcuts, see `aFloatThatCannotBeResizedGoesToOtherDisplays`. `reportedCaseReplay` |
| Built-in floating utilities | A list of 20 bundle IDs floats by default | Supported | U1 | Only Calculator, Digital Color Meter, Stickies and System Settings. The user decides about all others. `onlySmallUtilitiesFloatUntilTheUserDecides`, `aNewDefaultFloatReachesSavedSettingsOnce` |
| Overlays, sheets and popovers | Never managed | Partial | R2, U1 | [Exclusion](../Sources/AzulejosCore/Exclusion.swift) skips other subroles and raised window levels. Popups that present as standard windows are tiled until U1 adds rules. |

## Workspaces

Each display has one fixed workspace with a separate arrangement per macOS Space. Azulejos never parks windows. See [decisions](#decisions).

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Shared mode | Default. Workspaces 1 to 5 use the main display and 6 to 10 the secondary. | Deferred | None | See [decisions](#decisions) |
| Separate per display | `per_display_workspaces` gives each display its own 1 to 10 | Deferred | None | See [decisions](#decisions) |
| One per display | `single_workspace_per_display` merges each display's workspaces and suspends routes and launch lists | Supported | W1 | The only mode for now. `treesReturnAfterADisplayWasAway` |
| Named workspaces | A to Z, enabled by a rule or workspace entry | Deferred | None | See [decisions](#decisions) |
| Workspace order | `workspace_order` sets the listing and swipe order | Deferred | None | See [decisions](#decisions) |
| Display assignment | `monitor` takes `main`, `secondary`, a UUID or a name | Deferred | None | See [decisions](#decisions) |
| Parking and switch rollback | Shows incoming windows before hiding outgoing ones. A timeout rolls back. | Deferred | None | See [decisions](#decisions) |
| Remember focus per workspace | Restores the last tile or float. An empty workspace can be the target. | Deferred | None | See [decisions](#decisions) |
| Follow external activation | The Dock or ⌘Tab switches to the window's workspace | Deferred | None | See [decisions](#decisions) |
| Restore after restart | Order, splits, weights, floats and focus | Partial | W4 | Everything but focus, after tiling is started again. `aNewSessionPutsWindowsBackWhereTheyWere`, `everythingReturnsAfterTheMacRestarts` |
| Remembered placements | `window-memory.json` puts windows back after an app relaunch or reboot | Supported | W4 | `places.json`, without titles or document paths. `aRelaunchedAppGetsItsTilesBack`, `placesAreSavedOnChangesAndUsedByTheNextStart` |
| Launch on switch | `launch` opens up to a list of apps for a workspace | Deferred | None | See [decisions](#decisions) |
| Ghost Slots | Reserves and draws slots while those apps start | Deferred | None | See [decisions](#decisions) |
| Workspace HUD | `hud`, `hud_style` and `hud_position` show icons or layouts at the top or bottom of each display | Deferred | None | See [decisions](#decisions) |

## Displays and macOS Spaces

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Independent display layouts | Each display has its own tiles | Supported | B1, T7 | Also its own choice of dwindle, columns, rows, main, stacked or fullscreen. `displaysReconnectAndTabKeepsWeightedSlot`, `aLayoutCommandChangesOnlyTheDisplayWithFocus` |
| Unplug and reconnect | Windows fall back to the main display and return | Partial | T4 | Trees return unchanged. The fallback is the display with the best overlap instead of main. Live check in T4. `treesReturnAfterADisplayWasAway` |
| Pause on the built-in display | `pause_on_builtin_display` stops tiling without an external display | Unassigned | None | |
| macOS Spaces | Assumes one Space per display. Holds changes while Spaces move and restores layouts on return. | Supported | W3 | Each Space has its own tiles on every display. Not tried on a real desktop. `longRandomSessionsAcrossSpacesKeepEveryInvariant` |
| Mission Control | Holds changes while it is open. Parked windows can shrink its thumbnails. | Supported | W3 | The automatic loop waits while it detects an overview. Standalone restoration has no initial overview check. A window dragged to another Space or display there stays there. Not tried on a real desktop |

## Rules and configuration

The Rust schema is version 1 TOML and rejects unknown keys. Swift uses its own JSON file and imports nothing. See [decisions](#decisions).

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| `float` and `tile` rules | Force a matching window to float or tile | Partial | U1 | Whole apps can float. `windowsOfAFloatingAppAreNeverWritten`, `aRuleAppliesToOpenWindowsOnce`. Rules for single windows need U1 |
| `pin` rule | Pins a matching window | Dropped | None | Use `float` |
| `ignore` rule | Never manages the window | Partial | T1, U1 | Whole apps can be excluded in the window. `thePreviewShowsTheExactSetAndExcludedAppsAreNeverRead`. Rules for single windows need U1. |
| `route` rule | Sends an app's first or every new window to a workspace | Planned | U1 | |
| Rule matching | `bundle_id`, exact `title` or part of it with `title_contains`. The first match wins. | Planned | U1 | Titles must stay out of logs and saved state |
| No regex or app-space schemas | Left out on purpose | Proposed drop | None | Keep the Rust limit |
| Config file | `config.toml`, checked, with atomic edits that keep comments | Partial | U1 | A JSON file with the layout of each display, the gap, the choice of apps and the shortcuts. `invalidSettingsUseDefaultsAndStayUntouched`, `settingsOfEarlierPreviewsStillLoad` |
| Live reload | Applies edits and keeps the last valid file | Partial | U1 | **Reload Settings** in the menu or ⌃⌥⌘R. The file is not watched. `aReloadAppliesEveryKeyAndNeverWritesTheFile`. | In Rust, a new workspace letter gets its shortcuts at the next start |
| Config paths | `SPACEGAUCHO_CONFIG` and `SPACEGAUCHO_APPLICATION_SUPPORT` | Unassigned | None | Swift tests inject a folder. The app has no override. |
| Display scope | `SPACEGAUCHO_MANAGED_DISPLAY` limits test processes | Proposed drop | None | A Rust test aid |

## App, menu and recovery

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Menu-bar item | Shows layouts, workspaces and errors. `menu_bar_icon` is `full`, `compact` or `off`. | Partial | U2 | Monochrome tile icon, layouts by display, checked focus, clickable windows, commands, pause, resume and a link to recovery. No numbered workspaces or selectable icon styles |
| Settings window | General, Layout, Rules, Workspaces, Shortcuts, Activity and Labs panes | Partial | U2 | [Settings](../Sources/Azulejos/SettingsView.swift) has panes for the layout and gap, the rule of each app and the shortcuts |
| Setup tour | Guides permission, suggests an arrangement and offers practice | Planned | U2 | U2 covers onboarding, not the suggested arrangement |
| Launch at login | Off or on, with approval status | Planned | U2 | |
| Pause and resume | Pause restores parked windows. Tiling resumes at launch. | Supported | U2 | **Stop Tiling** attempts restoration and **Start Tiling** goes on with the saved places. Tiling starts at launch. `tilingStartsByItselfUntilTheUserStopsIt` |
| Restore on quit | Tries for 15 seconds, then keeps unrestored entries | Supported | B3 | Swift tries once and keeps failed entries. [App](../Sources/Azulejos/App.swift), `restoreRetainsOnlyUnconfirmedEntriesAndSurvivesWriteFailure` |
| Recover after a crash | The next launch restores or resumes from saved frames | Partial | R3, R4 | Swift waits for you to click Restore originals. `relaunchReadsPrivateJournalAndRefusesCorruption` |
| Single running copy | `control.lock` | Supported | B3 | `recoveryIsExclusiveAndWaitsForConfirmation` |
| Activity diagnostics | `journal.jsonl`, `agent.log`, `doctor`, `ctl wrong` and anomaly kinds | Partial | B9 | The Activity Log holds 200 events in memory. `activityIsBoundedAndDoesNotCopyErrorPayloads`. No item covers a saved journal or `doctor`. |
| Updates | `update_channel` is `stable` or `dev`. Installs after restoring windows | Planned | Q3 | Q3 makes automatic updates optional. Channels are not mentioned. |
| Playground | ⇧⌘D opens a preview of the Rune interface | Proposed drop | None | Specific to Rune |

## CLI and control interfaces

Azulejos has no user CLI, socket or URL scheme. Its `--check-accessibility` argument only serves [a script](../scripts/check-accessibility). The CLI is deferred, and U3 holds its place. See [decisions](#decisions).

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Control socket | A private `control.sock` takes one-line commands up to 4 KiB | Deferred | U3 | |
| `ctl` actions | Runs workspace, window, layout, pause and quit commands, plus `retile`, `switch-target` and `move-app` | Deferred | U3 | Each command also needs its feature |
| `ctl status`, `debug` and `settings` | Print title-free JSON state | Deferred | U3 | |
| `ctl open-*` and app commands | Open Settings or Accessibility, check for updates, toggle login or restart | Deferred | U3 | |
| `config`, `rules`, `workspaces` and `config-check` | Inspect, validate and edit the config file, with `--json` | Deferred | U3 | Depends on U1 |
| `displays` | Lists connected displays as JSON | Deferred | U3 | |
| `hud` | Draws live state in the terminal | Proposed drop | None | `status` can serve scripts |
| `snapshot`, `retile`, `watch`, `watch-window`, `run` and `replay` | Developer probes, some with `--apply` | Proposed drop | None | Swift replays fixtures in tests. `ghosttyReplayPreservesSlot`. `--apply` would bypass the app's consent. |
| `spacegaucho://` links | Open a Settings pane, feature or Lab and change nothing | Deferred | U3 | |
| Web links | `https://anoma.ly/spacegaucho/…` redirects to the app | Unassigned | None | Depends on who runs that domain and on the new website in Q5 |

## Labs

All eight are off by default in Rust.

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| Scratchpad (`scratchpad`) | Hides a window and summons it on the focused display | Deferred | D1 | Needs parking |
| Window Overlay (`window_overlay`) | Holding Option+Shift shows an action card on a window | Deferred | D1 | |
| ⌘Tab Switcher (`command_tab`) | Replaces the Dock's ⌘Tab across workspaces, with a watchdog | Deferred | D1 | `ctl restore-command-tab` goes with it |
| Interactive swipe picker (`swipe_scrub`) | The HUD marker follows the fingers | Deferred | D1 | Needs swipes and the HUD |
| Focus follows mouse (`focus_follows_mouse`) | Focuses the tile under a resting pointer | Deferred | D1 | |
| Focus border (`focus_border`) | Draws a ring around the focused window | Deferred | D1 | |
| Dim inactive displays (`dim_inactive_displays`) | Darkens the other displays | Deferred | D1 | |
| Activity pane (`activity`) | Shows the arrangement log, health and process vitals in Settings | Deferred | D1 | Swift's Activity Log is separate and always available |

## Platform limits

| Feature | Rust behavior | Swift status | Roadmap | Evidence or note |
| --- | --- | --- | --- | --- |
| macOS version | 14 or later, not checked on clean machines | Supported | Q1 | macOS 15 or later. [Package](../Package.swift) sets the minimum, and [CI](../.github/workflows/ci.yml) builds, tests and starts the app on macOS 15, 26 and 27. |
| Processor | Release downloads are Apple silicon only | Planned | Q3 | Azulejos builds for the Mac it runs on. See [decisions](#decisions). |
| Private window ID symbol | Needed to match windows. No SIP change. | Supported | Q1 | [Accessibility](../Sources/Azulejos/Accessibility.swift) fails the connection if it is missing. This does not itself end the session. See `withoutTheWindowCallAnAppCannotBeRead`. |
| Mac App Store | Not possible with private symbols | Proposed drop | None | Swift has the same limit |
| Self-moving windows | Windows that keep leaving the parking spot become `parking_exempt` | Deferred | None | See [decisions](#decisions) |

## Features without a roadmap ID

P3 still needs a decision on a shortcut for the last used window, the lone-window size limit, mouse follows focus, Option-click keeps the app visible, pause on the built-in display, config path overrides, web links, a saved journal with `doctor`, the suggested arrangement in the setup tour and update channels.

## Differences in the Rust sources

These affect how the Rust documents should be read.

- Controls says every shortcut can move to another base modifier. The two Scratchpad chords always use Option in [the hotkey code](https://github.com/anomalyco/spaceman/blob/be3ad967e62a3dee2e34f77c131dc6d9a55ddbfc/src/hotkeys.rs). They can be unbound, but `[shortcuts.bindings]` has no `scratchpad` command to bind elsewhere.
- Limitations lists the options that Settings lacks but leaves out `float_new_windows`, which only the file and the CLI can set.

## Decisions

Settled on 2026-12-22.

- **Settings:** Swift has its own settings file, written from scratch, and does not import the Rust configuration. See [settings](../README.md#settings).
- **CLI:** none for now. U3 is a placeholder, so no command, socket or format is promised.
- **Hardware:** Apple silicon Macs on macOS 15 or later. Support for macOS 14 was dropped on 2026-12-24. It was never tested, and GitHub no longer offers a machine with it. Test with a built-in display and one external display.

On 2026-12-23:

- **Workspaces:** each display has one fixed workspace. Workspaces that span all displays are macOS Spaces with "Displays have separate Spaces" turned off, so the app has no mode of its own. Windows are moved between Spaces by hand in Mission Control, since there is no public API for it (D2). Windows never change display on their own. Numbered workspaces are deferred and may never be needed. This replaces the choice of 2026-12-22.
- **Shortcuts:** all can be changed. The defaults are based on [Rectangle](design.md#shortcuts).
- **Focus:** it goes with a window that is sent to another display. The pointer stays.
- **Pinned windows:** removed later the same day, because the name was unclear. Float is the only way to take a window out of the layout. See [floats](design.md#floats).
- **Kept for 1.0:** remembered window positions, keyboards other than US and Mission Control. Trackpad swipes switch workspaces, so they are deferred with those.
- **Real windows:** everyday apps have been tried. P2 and T4 still need isolated qualification.
